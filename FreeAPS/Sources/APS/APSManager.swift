import CoreData
import Foundation
import LoopKit
import LoopKitUI
import SwiftDate
import Swinject

protocol APSManager: Sendable {
    func autotune() async -> Profile?
    func enactBolus(amount: Double, isSMB: Bool) async
    func enactTempBasal(rate: Double, duration: TimeInterval) async
    func makeProfiles() async throws -> (profile: Profile, pumpProfile: Profile)
    /// `loopCycle`: the loop's own cycle, the only call that advances Boost's state.
    func determineBasal(temporaryCarbs: CarbsEntry?, loopCycle: Bool) async throws -> Suggestion
    func cancelBolus() async
    func enactAnnouncement(_ announcement: Announcement) async
}

extension APSManager {
    /// A determine-basal run outside the loop's cycle: Boost's state stays as it is.
    func determineBasal(temporaryCarbs: CarbsEntry?) async throws -> Suggestion {
        try await determineBasal(temporaryCarbs: temporaryCarbs, loopCycle: false)
    }
}

enum APSError: LocalizedError {
    case pumpError(Error)
    case invalidPumpState(message: String)
    case pumpNotConfigured
    case bolusInProgress(message: String)
    case glucoseError(message: String)
    case apsError(message: String)
    case deviceSyncError(message: String)
    case manualBasalTemp(message: String)
    case activeBolusViewBolus
    case activeBolusViewBasal
    case activeBolusViewBasalandBolus

    var errorDescription: String? {
        switch self {
        case let .pumpError(error):
            return "Pump error: \(error.localizedDescription)"
        case let .invalidPumpState(message):
            return "Error: Invalid Pump State: \(message)"
        case .pumpNotConfigured:
            return "Pump not configured"
        case let .bolusInProgress(message):
            return "\(NSLocalizedString("Pump is Busy.", comment: "Pump Error")) \(NSLocalizedString(message, comment: "Pump Error Message"))"
        case let .glucoseError(message):
            return "Error: Invalid glucose: \(message)"
        case let .apsError(message):
            return "APS error: \(message)"
        case let .deviceSyncError(message):
            return "Sync error: \(message)"
        case let .manualBasalTemp(message):
            return "Manual Basal Temp : \(message)"
        case .activeBolusViewBolus:
            return "Suggested SMB not enacted while in Bolus View"
        case .activeBolusViewBasal:
            return "Suggested Temp Basal (when > 0) not enacted while in Bolus View"
        case .activeBolusViewBasalandBolus:
            return "Suggested Temp Basal (when > 0) and SMB not enacted while in Bolus View"
        }
    }
}

actor BaseAPSManager: APSManager, LifetimeOwner, AppService {
    private let processQueue = DispatchQueue(label: "BaseAPSManager.processQueue")
    private let appCoordinator: AppCoordinator
    private let storage: FileStorage
    private let pumpHistoryStorage: PumpHistoryStorage
    private let glucoseStorage: GlucoseStorage
    private let tempTargetsStorage: TempTargetsStorage
    private let carbsStorage: CarbsStorage
    private let announcementsStorage: AnnouncementsStorage
    private let deviceDataManager: DeviceDataManager
    private let settingsManager: SettingsManager
    private let autotuneStorage: AutotuneStorage
    private let dynamicStateManager: DynamicStateManager
    private let openAPS: OpenAPS

    private let overrideStorage: OverrideStorage
    private let overrideManager: OverrideManager
    private let loopEventsStorage: LoopEventsStorage
    private let loopStatRecordStorage: LoopStatRecordStorage

    @Persisted(key: "lastAutotuneDate") private var lastAutotuneDate = Date()
    @Persisted(key: "lastStartLoopDate") private var lastStartLoopDate: Date = .distantPast
    @Persisted(key: "lastLoopDate") var lastLoopDate: Date = .distantPast

    private let coreDataStorage = CoreDataStorage()

    let lifetime = Lifetime()

    private var wasManualTempBasal = false

    // one bolus cancel at a time: pump managers don't cope with overlapping cancels (DanaKit restores a captured
    // .canceling on failure), and a second cancel never buys anything while the first one is still running
    private var bolusCancelInFlight = false
    // numbers the cancels sent to the pump, so a late outcome can't override a newer cancel's
    private var bolusCancelNumber = 0

    private var concentration: (concentration: Double, increment: Double) {
        get async {
            await coreDataStorage.insulinConcentration()
        }
    }

    init(
        appCoordinator: AppCoordinator,
        storage: FileStorage,
        pumpHistoryStorage: PumpHistoryStorage,
        glucoseStorage: GlucoseStorage,
        tempTargetsStorage: TempTargetsStorage,
        carbsStorage: CarbsStorage,
        announcementsStorage: AnnouncementsStorage,
        deviceDataManager: DeviceDataManager,
        settingsManager: SettingsManager,
        autotuneStorage: AutotuneStorage,
        openAPS: OpenAPS,
        overrideStorage: OverrideStorage,
        overrideManager: OverrideManager,
        dynamicStateManager: DynamicStateManager,
        loopEventsStorage: LoopEventsStorage,
        loopStatRecordStorage: LoopStatRecordStorage,
    ) {
        self.appCoordinator = appCoordinator
        self.storage = storage
        self.pumpHistoryStorage = pumpHistoryStorage
        self.glucoseStorage = glucoseStorage
        self.tempTargetsStorage = tempTargetsStorage
        self.carbsStorage = carbsStorage
        self.announcementsStorage = announcementsStorage
        self.deviceDataManager = deviceDataManager
        self.settingsManager = settingsManager
        self.autotuneStorage = autotuneStorage
        self.openAPS = openAPS
        self.overrideStorage = overrideStorage
        self.overrideManager = overrideManager
        self.dynamicStateManager = dynamicStateManager
        self.loopEventsStorage = loopEventsStorage
        self.loopStatRecordStorage = loopStatRecordStorage
        debug(.apsManager, "BaseAPSManager created: \(ObjectIdentifier(self))")
    }

    // this is called at the app start
    func start() async {
        let lastSuggested = await storage.retrieve(OpenAPS.Enact.suggested, as: Suggestion.self)
        appCoordinator.setLatestSuggestion(lastSuggested)

        appCoordinator.setInsulinActivity(
            await coreDataStorage.fetchInsulinData(interval: DateFilter.day.startDate)
        )

        if let profiles = try? await makeProfiles() {
            _ = await autosens(profile: profiles.profile)
        }

        if let lastOutcome = await storage.retrieve(OpenAPS.Enact.outcome, as: LoopOutcome.self) {
            appCoordinator.restorePersistedLoopOutcome(lastOutcome)
        }

        observe(appCoordinator.recommendsLoop) { me, _ in
            await me.loopAfterBackfill()
        }

        observe(appCoordinator.deviceErrors) { me, error in
            await me.processError(APSError.pumpError(error))
        }

        // manage a manual Temp Basal from OmniPod - Force loop() after stop a temp basal or finished
        observe(appCoordinator.manualTempBasal) { me, manualBasal in
            await me.manualTempBasalUpdated(manualBasal)
        }

        appCoordinator.setLastLoopDate(lastLoopDate)

        observe(appCoordinator.pumpHistory) { me, pumpHistory in
            await withBackgroundTask("update iob") {
                await me.updateIOB(pumpHistory: pumpHistory)
            }
        }
    }

    private func loopAfterBackfill() async {
        if !GapDetection.isComplete(appCoordinator.glucoseRaw.value.lazy.map(\.dateString)) {
            debug(.apsManager, "waiting for a possible CGM backfill before looping")
            try? await Task.sleep(for: .seconds(1))
        }
        await loop()
    }

    private func manualTempBasalUpdated(_ manualBasal: Bool) async {
        if manualBasal {
            wasManualTempBasal = true
        } else if wasManualTempBasal {
            // manual temp basal turned off -> loop
            wasManualTempBasal = false
            await loop()
        }
    }

    // Loop entry point
    private func loop() async {
        // start background time extension
        await withBackgroundTask("loop", extend: .seconds(5)) {
            await appCoordinator.endLoopPendingBackgroundTask()

            let settings = appCoordinator.settings.value

            guard !appCoordinator.isLooping.value else {
                warning(.apsManager, "Loop already in progress. Skip recommendation.")
                return
            }

            // check the last start of looping is more the loopInterval but the previous loop was completed
            if lastLoopDate > lastStartLoopDate {
                let loopInterval = settings.allowOneMinuteLoop ? Config.loopIntervalOneMinute : Config.loopIntervalFiveMinutes
                guard Date().timeIntervalSince(lastStartLoopDate) >= loopInterval else {
                    debug(.apsManager, "too close to do a loop : \(lastStartLoopDate)")
                    return
                }
            }

            appCoordinator.setIsLooping(true)

            debug(.apsManager, "starting loop")
            FootprintLog.log("loop start")
            let loopSpan = Signpost.begin("loop", poi: true)

            let lastStartLoopDate = Date()
            self.lastStartLoopDate = lastStartLoopDate

            let interval = await fetchIntervalSinceLastLoop(thisLoopDate: lastStartLoopDate)

            var loopStatRecord = LoopStats(
                start: lastStartLoopDate,
                loopStatus: "Starting",
                interval: interval
            )

            let loopOutcome: LoopOutcome
            do {
                let suggestion = try await determineBasal(temporaryCarbs: nil, loopCycle: true)
                loopOutcome = await enactSuggestion(suggestion, closedLoop: settings.closedLoop)
            } catch {
                let now = Date.now
                if let event = LoopEvent.failure(error, timestamp: now) {
                    await loopEventsStorage.storeEvent(event)
                }
                loopOutcome = .failed(error: error.localizedDescription, timestamp: now)
            }

            loopStatRecord.end = Date()
            loopStatRecord.duration = Self.roundDouble(
                loopStatRecord.end!.timeIntervalSince(loopStatRecord.start) / 60, 2
            )

            await storage.save(loopOutcome, as: OpenAPS.Enact.outcome)

            switch loopOutcome {
            case let .enacted(_, timestamp):
                lastLoopDate = timestamp
                appCoordinator.setLastLoopDate(timestamp)
                appCoordinator.setLastLoopError(nil)

                loopStatRecord.loopStatus = "Success"

            case let .enactFailed(_, error, timestamp):
                appCoordinator.setLastLoopError((error, date: timestamp))

                loopStatRecord.loopStatus = error

            case let .suggested(_, timestamp):
                lastLoopDate = timestamp
                appCoordinator.setLastLoopDate(timestamp)
                appCoordinator.setLastLoopError(nil)

                loopStatRecord.loopStatus = "Success"

            case let .failed(error, timestamp):
                appCoordinator.setLastLoopError((error, date: timestamp))

                loopStatRecord.loopStatus = error
            }

            await self.loopStatRecordStorage.persistLoopStats(loopStatRecord: loopStatRecord, error: loopOutcome.error)

            await self.updateIOB(pumpHistory: appCoordinator.pumpHistory.value)

            FootprintLog.log("loop end")
            appCoordinator.setIsLooping(false)

            appCoordinator.sendLoopCompleted(loopOutcome)
            loopSpan.end(loopStatRecord.loopStatus)
        }
    }

    private func fetchIntervalSinceLastLoop(thisLoopDate: Date) async -> Double? {
        await CoreDataStack.shared.persistentContainer.performBackgroundTask { coredataContext in
            let requestStats = LoopStatRecord.fetchRequest() as NSFetchRequest<LoopStatRecord>
            let sortStats = NSSortDescriptor(key: "end", ascending: false)
            requestStats.sortDescriptors = [sortStats]
            requestStats.fetchLimit = 1
            let previousLoop = (try? coredataContext.fetch(requestStats)) ?? []

            if (previousLoop.first?.end ?? .distantFuture) < thisLoopDate {
                return Self.roundDouble(thisLoopDate.timeIntervalSince(previousLoop.first?.end ?? Date()) / 60, 1)
            }
            return nil
        }
    }

    private func enactSuggestion(_ suggestion: Suggestion, closedLoop: Bool) async -> LoopOutcome {
        var suggestion = suggestion
        guard closedLoop else {
            let now = Date.now
            suggestion.timestamp = now
            return .suggested(suggestion, timestamp: now)
        }
        do {
            try await self.enactSuggested(suggested: suggestion)

            let now = Date.now
            suggestion.timestamp = now
            suggestion.recieved = true

            return .enacted(suggestion, timestamp: now)
        } catch {
            let now = Date.now
            if let event = LoopEvent.failure(error, timestamp: now) {
                await loopEventsStorage.storeEvent(event)
            }
            suggestion.timestamp = now
            suggestion.recieved = false
            return .enactFailed(suggestion, error: error.localizedDescription, timestamp: now)
        }
    }

    private func verifyStatus() async -> Error? {
        Self.statusError(deviceDataManager.currentPumpStatus())
    }

    /// Why no command may go to a pump in this status; nil when one may.
    static func statusError(_ status: PumpDisplayStatus?) -> Error? {
        guard let status else {
            return APSError.invalidPumpState(message: "Pump not set")
        }

        if status.isInoperable {
            let message = NSLocalizedString("Pump inoperable", comment: "Pump error: the pump can't deliver insulin")
            return APSError.invalidPumpState(message: status.inoperableDescription.map { message + ": " + $0 } ?? message)
        }

        if status.isBolusing {
            return APSError.bolusInProgress(
                message: "Can't enact the new loop cycle recommendation, because a Bolus is in progress. Wait for next loop cycle"
            )
        }

        if status.isSuspended {
            return APSError.invalidPumpState(message: "Pump suspended")
        }

        return nil
    }

    private func autosens(
        profile: Profile
    ) async -> Autosens? {
        if let autosens = appCoordinator.autosens.value,
           (autosens.timestamp ?? .distantPast).addingTimeInterval(.minutes(30)) > Date()
        {
            return autosens
        }
        let autosens = try? await openAPS.autosens(profile: profile)
        appCoordinator.setAutosens(autosens)
        return autosens
    }

    func determineBasal(
        temporaryCarbs: CarbsEntry?,
        loopCycle: Bool
    ) async throws -> Suggestion {
        debug(.apsManager, "Start determine basal")
        do {
            guard appCoordinator.glucoseRaw.value.isNotEmpty
            else {
                debug(.apsManager, "Not enough glucose data")
                throw APSError.glucoseError(message: "Not enough glucose data")
            }

            let lastGlucoseDate = await glucoseStorage.latestDate() ?? .distantPast
            guard lastGlucoseDate > Date().subtractingTimeInterval(.minutes(12)) else {
                debug(.apsManager, "Glucose data is stale")
                throw APSError.glucoseError(message: "Glucose data is stale")
            }

            guard let pumpStatus = deviceDataManager.currentPumpStatus() else {
                throw APSError.invalidPumpState(message: "Pump not set")
            }

            let settings = appCoordinator.settings.value
            let preferences = appCoordinator.preferences.value

            let now = Date()
            let temp = try await currentTemp()

            if temp.duration == 0,
               settings.closedLoop,
               preferences.unsuspendIfNoTemp,
               pumpStatus.isSuspended
            {
                do {
                    try await deviceDataManager.resumeDelivery()
                } catch {
                    debug(.apsManager, "failed to resume delivery: \(error.localizedDescription)")
                    throw APSError.apsError(message: "failed to resume delivery: \(error.localizedDescription)")
                }
            }

            let profiles = try await makeProfiles()
            let autosens = await autosens(profile: profiles.profile)
            _ = await dailyAutotune()
            let override = await overrideStorage.fetchCurrentActiveOverride()
            let tdd = await coreDataStorage.fetchInsulinDistribution()

            let suggestion = try? await openAPS.determineBasal(
                profile: profiles.profile,
                autosens: autosens,
                currentTemp: temp,
                clock: now,
                temporaryCarbs: temporaryCarbs,
                loopCycle: loopCycle,
                override: override,
                tdd: tdd // TODO: this one is only used to pass through into "reasons"
            )
            guard let suggestion else {
                throw APSError.apsError(message: "Determine basal failed")
            }
            await storage.save(suggestion, as: OpenAPS.Enact.suggested)
            appCoordinator.setLatestSuggestion(suggestion)
            return suggestion
        } catch {
            processError(error)
            throw error
        }
    }

    private let updateIobTaskSerializer = TaskSerializer()

    private func updateIOB(pumpHistory: [PumpHistoryEvent]) async {
        await updateIobTaskSerializer.run {
            guard let profile = appCoordinator.profile.value else { return }
            let autosens = appCoordinator.autosens.value
            let iobEntries = try? await openAPS.iob(
                profile: profile,
                pumpHistory: pumpHistory,
                autosens: autosens,
                clock: Date.now
            )
            guard let iobEntries else { return }

            let history = await coreDataStorage.saveInsulinData(iobEntries: iobEntries)

            appCoordinator.setIobTicks(iobEntries)
            appCoordinator.setInsulinActivity(history)
        }
    }

    func makeProfiles() async throws -> (profile: Profile, pumpProfile: Profile) {
        let settings = appCoordinator.settings.value
        await overrideManager.autoCancelOverrideIfNeeded()
        // one read: the HBT decision in dynamicVariables must be about the temp target the profiles get
        let tempTargets = appCoordinator.tempTargets.value
        let dynamicVariables = await dynamicStateManager.dynamicVariables(tempTargets: tempTargets)
        let profiles = try await openAPS.makeProfiles(
            dynamicVariables: dynamicVariables,
            tempTargets: tempTargets,
            useAutotune: settings.useAutotune,
            settings: settings,
            insulinConcentration: await concentration.concentration
        )
        appCoordinator.setProfile(profiles.profile)
        appCoordinator.setPumpProfile(profiles.pumpProfile)
        return profiles
    }

    func enactBolus(amount: Double, isSMB: Bool) async {
        await withBackgroundTask("enact bolus") {
            if let error = await verifyStatus() {
                processError(error)
                if let event = LoopEvent.failure(error) {
                    await loopEventsStorage.storeEvent(event)
                }
                appCoordinator.sendBolusFailure()
                return
            }

            let concentration = await self.concentration
            do {
                _ = try await deviceDataManager.enactBolus(
                    units: Decimal(amount),
                    automatic: isSMB,
                    concentration: concentration.concentration
                )
                if !isSMB {
                    _ = try? await self.determineBasal(temporaryCarbs: nil)
                }
            } catch {
                warning(.apsManager, "Bolus failed with error: \(error.localizedDescription)")
                processError(APSError.pumpError(error))
                if !isSMB {
                    appCoordinator.sendBolusFailure()
                }
            }
        }
    }

    func cancelBolus() async {
        guard !bolusCancelInFlight else {
            debug(.apsManager, "Cancel bolus: already in flight")
            return
        }
        bolusCancelInFlight = true
        defer {
            bolusCancelInFlight = false
            appCoordinator.setBolusCancelInFlight(false)
        }

        await withBackgroundTask("cancel bolus") {
            // no pump, or nothing running: nothing to cancel, and nothing to tell
            guard let pumpStatus = deviceDataManager.currentPumpStatus(), pumpStatus.isBolusing else { return }
            debug(.apsManager, "Cancel bolus")
            // only now, going to the pump: "Cancelling" + a disabled stop button
            appCoordinator.setBolusCancelInFlight(true)
            bolusCancelNumber &+= 1
            let number = bolusCancelNumber
            let startedAt = Date.now
            // the "... - tap to retry" of an earlier cancel goes away
            deviceDataManager.bolusCancelStarted(number)
            let cancel = Task { [deviceDataManager] in try await deviceDataManager.cancelBolus() }
            do {
                // Bounded for the stop button only: a cancel can take longer (Medtrum waits up to 3 min for its
                // command lock, Omnipod/Minimed queue behind a running session), or never complete (DanaKit's
                // ensureConnected replaces a pending connection callback). The call keeps running; a late success
                // takes back the "not confirmed", a late failure is only logged - the bar and the pump state stay the
                // source of truth.
                try await withTimeout("Cancel bolus", Self.cancelBolusTimeout) { try await cancel.value }
                debug(.apsManager, "Bolus cancelled")
            } catch is TimeoutError {
                debug(.apsManager, "Bolus cancellation not confirmed after \(Self.cancelBolusTimeout)")
                deviceDataManager.showBolusCancelOutcome(.notConfirmed, cancel: number, cancelStartedAt: startedAt)
                Task { [deviceDataManager] in
                    let result = await cancel.result
                    debug(.apsManager, "Bolus cancellation finished after the timeout: \(result)")
                    if case .success = result {
                        // its "not confirmed" (or an earlier cancel's outcome) no longer holds
                        deviceDataManager.bolusCancelSucceeded(number)
                    }
                }
            } catch {
                debug(.apsManager, "Bolus cancellation failed with error: \(error.localizedDescription)")
                processError(APSError.pumpError(error))
                deviceDataManager.showBolusCancelOutcome(.failed, cancel: number, cancelStartedAt: startedAt)
            }
        }
    }

    private static let cancelBolusTimeout: Duration = .seconds(60)

    func enactTempBasal(rate: Double, duration: TimeInterval) async {
        await withBackgroundTask("enact temp basal") {
            if let error = await verifyStatus() {
                processError(error)
                if let event = LoopEvent.failure(error) {
                    await loopEventsStorage.storeEvent(event)
                }
                return
            }

            // unable to do temp basal during manual temp basal 😁
            if appCoordinator.manualTempBasal.value {
                let error = APSError.manualBasalTemp(message: "Loop not possible during the manual basal temp")
                processError(error)
                if let event = LoopEvent.failure(error) {
                    await loopEventsStorage.storeEvent(event)
                }
                return
            }

            let pumpSettings = await settingsManager.pumpSettings

            let maxBasal = Double(pumpSettings.maxBasal)
            let rate = duration > 0 ? min(rate, maxBasal) : rate

            debug(.apsManager, "Enact temp basal \(rate) - \(duration)")

            let concentration = await self.concentration

            do {
                try await deviceDataManager.enactTempBasal(
                    unitsPerHour: Decimal(rate),
                    for: duration,
                    concentration: concentration.concentration
                )
            } catch {
                debug(.apsManager, "Temp Basal failed with error: \(error.localizedDescription)")
                processError(APSError.pumpError(error))
            }
        }
    }

    func dailyAutotune() async -> Bool {
        let settings = await settingsManager.settings
        guard settings.useAutotune else {
            return false
        }

        let now = Date()

        guard lastAutotuneDate.isBeforeDate(now, granularity: .day) else {
            return false
        }
        lastAutotuneDate = now

        return await autotune() != nil
    }

    func autotune() async -> Profile? {
        FootprintLog.log("autotune start")
        defer { FootprintLog.log("autotune end") }
        guard let profiles = try? await makeProfiles() else { return nil }
        let autotune = try? await openAPS.autotune(
            profile: profiles.profile,
            pumpProfile: profiles.pumpProfile,
            previousAutotune: appCoordinator.autotune.value
        )
        guard let autotune else { return nil }

        await autotuneStorage.updateAutotune(autotune)

        return autotune
    }

    func enactAnnouncement(_ announcement: Announcement) async {
        guard let action = announcement.action else {
            warning(.apsManager, "Invalid Announcement action")
            return
        }

        debug(.apsManager, "Start enact announcement: \(action)")

        let insulinConcentration = await concentration
        let settings = await settingsManager.settings

        switch action {
        case let .bolus(amount):
            if let error = await verifyStatus() {
                processError(error)
                return
            }

            guard !activeBolusView() else {
                debug(.apsManager, "Not enacting while in Bolus View")
                processError(APSError.activeBolusViewBolus)
                return
            }

            do {
                _ = try await deviceDataManager.enactBolus(
                    units: amount,
                    automatic: false,
                    concentration: insulinConcentration.concentration
                )
                await self.announcementsStorage.storeAnnouncements([announcement], enacted: true)
            } catch {
                // warning(.apsManager, "Announcement Bolus failed with error: \(error.localizedDescription)")
                switch error {
                case APSError.pumpError(PumpManagerError.uncertainDelivery):
                    // Do not generate notification on uncertain delivery error
                    // TODO: need to handle this
                    break
                default:
                    // Do not generate notifications for automatic boluses that fail.
                    warning(.apsManager, "Announcement Bolus failed with error: \(error.localizedDescription)")
                }
            }

        case let .pump(pumpAction):
            switch pumpAction {
            case .suspend:
                if let error = await verifyStatus() {
                    processError(error)
                    return
                }
                do {
                    try await deviceDataManager.suspendDelivery()
                    debug(.apsManager, "Pump suspended by Announcement")
                    await self.announcementsStorage.storeAnnouncements([announcement], enacted: true)
                    // TODO: this should not be directly here
                } catch {
                    debug(.apsManager, "Pump not suspended by Announcement: \(error.localizedDescription)")
                }

            case .resume:
                do {
                    guard let pumpStatus = deviceDataManager.currentPumpStatus(), pumpStatus.isSuspended else {
                        return
                    }

                    try await deviceDataManager.resumeDelivery()
                    debug(.apsManager, "Pump resumed by Announcement")
                    await self.announcementsStorage.storeAnnouncements([announcement], enacted: true)
                    // TODO: this should not be directly here
                } catch {
                    warning(.apsManager, "Pump not resumed by Announcement: \(error.localizedDescription)")
                }
            }
        case let .looping(closedLoop):
            await settingsManager.updateSettings { settings in
                var updated = settings
                updated.closedLoop = closedLoop
                return updated
            }
            debug(.apsManager, "Closed loop \(closedLoop) by Announcement")
            await announcementsStorage.storeAnnouncements([announcement], enacted: true)
        case let .tempbasal(rate, duration):
            if let error = await verifyStatus() {
                processError(error)
                return
            }

            guard !activeBolusView() || (activeBolusView() && rate == 0) else {
                debug(.apsManager, "Not enacting while in Bolus View")
                processError(APSError.activeBolusViewBasal)
                return
            }

            // unable to do temp basal during manual temp basal 😁
            if appCoordinator.manualTempBasal.value {
                processError(APSError.manualBasalTemp(message: "Loop not possible during the manual basal temp"))
                return
            }
            guard !settings.closedLoop else {
                return
            }

            do {
                try await deviceDataManager.enactTempBasal(
                    unitsPerHour: rate,
                    for: TimeInterval(duration) * 60,
                    concentration: insulinConcentration.concentration
                )
                debug(.apsManager, "Announcement TempBasal succeeded.")
                await self.announcementsStorage.storeAnnouncements([announcement], enacted: true)
            } catch {
                warning(.apsManager, "Announcement TempBasal failed with error: \(error.localizedDescription)")
            }

        case let .meal(carbs, fat, protein, fiber):
            let date = announcement.createdAt.date
            let fibers = fiber ?? 0

            guard carbs > 0 || fat > 0 || protein > 0 || fibers > 0 else {
                return
            }

            let item = CarbsEntry(
                id: UUID().uuidString,
                createdAt: date,
                actualDate: date,
                carbs: carbs,
                fat: fat,
                protein: protein,
                fiber: fiber,
                note: "Remote",
                enteredBy: "Nightscout operator",
                isFPU: false
            )

            await carbsStorage.storeMeal(item)

            await announcementsStorage.storeAnnouncements([announcement], enacted: true)
            debug(
                .apsManager,
                "Remote Meal by Announcement succeeded. Carbs: \(carbs), fat: \(fat), protein: \(protein)."
            )
        case let .override(name):
            guard !name.isEmpty else { return }

            if name.lowercased() == "cancel" {
                if await overrideManager.cancelActiveOverride() {
                    debug(.apsManager, "ative override canceled by announcement")
                    await announcementsStorage.storeAnnouncements([announcement], enacted: true)
                } else {
                    debug(.apsManager, "active override not canceled by Announcement - not active override")
                }
                // nothing more to do here
                return
            }

            // an unknown preset name leaves the active override running
            guard let preset = await overrideStorage.fetchOverridePreset(name: name) else {
                debug(.apsManager, "Remote Override by Announcement: no preset named \(name)")
                return
            }
            // replaces the active override, if any
            guard await overrideManager.activateOverride(preset: preset, fromSavedPreset: true) != nil else { return }
            await announcementsStorage.storeAnnouncements([announcement], enacted: true)
            debug(.apsManager, "Remote Override by Announcement succeeded.")
        }
    }

    private func currentTemp() async throws -> TempBasal {
        let concentration = await self.concentration
        return try deviceDataManager.currentTempBasal(concentration: concentration.concentration)
    }

    private func enactSuggested(suggested: Suggestion) async throws {
        do {
            guard Date().timeIntervalSince(suggested.deliverAt ?? .distantPast) < Config.eхpirationInterval else {
                throw APSError.apsError(message: "Suggestion expired")
            }

            // unable to do temp basal during manual temp basal 😁
            if appCoordinator.manualTempBasal.value {
                throw APSError.manualBasalTemp(message: "Loop not possible during the manual basal temp")
            }

            let insulinSetting = await concentration

            func doBasal() async throws {
                guard let rate = suggested.rate, let duration = suggested.duration else {
                    // It is OK, no temp required
                    debug(.apsManager, "No temp required")
                    return
                }

                guard !self.activeBolusView() || (self.activeBolusView() && rate == 0) else {
                    if suggested.units != nil {
                        throw APSError.activeBolusViewBasalandBolus
                    }
                    throw APSError.activeBolusViewBasal
                }

                if let error = await self.verifyStatus() {
                    throw error
                }

                try await deviceDataManager.enactTempBasal(
                    unitsPerHour: rate,
                    for: TimeInterval(duration * 60),
                    concentration: insulinSetting.concentration
                )
            }

            func doBolus() async throws {
                guard let units = suggested.units else {
                    // It is OK, no bolus required
                    debug(.apsManager, "No bolus required")
                    return
                }

                guard !self.activeBolusView() else {
                    throw APSError.activeBolusViewBolus
                }

                if let error = await self.verifyStatus() {
                    throw error
                }

                _ = try await deviceDataManager.enactBolus(
                    units: units,
                    automatic: true,
                    concentration: insulinSetting.concentration
                )
            }

            try await doBasal()
            try await doBolus()
        } catch {
            warning(.apsManager, "Loop failed with error: \(error.localizedDescription)")
            throw error
        }
    }

    private static func roundDouble(_ double: Double, _ digits: Double) -> Double {
        let rounded = round(Double(double) * pow(10, digits)) / pow(10, digits)
        return rounded
    }

    private func activeBolusView() -> Bool {
        let defaults = UserDefaults.standard
        return defaults.bool(forKey: IAPSconfig.inBolusView)
    }

    private func processError(_ error: Error) {
        warning(.apsManager, "\(error.localizedDescription)")
    }
}
