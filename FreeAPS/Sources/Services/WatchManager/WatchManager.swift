import Foundation
import Swinject
import WatchConnectivity

protocol WatchManager: Sendable {
    /// `remainingComplicationUserInfoTransfers`; nil while the session is not active
    func complicationTransfersRemaining() async -> Int?
    /// rebuilds and sends the watch state after a `WatchAppSettingsStore` change
    func watchAppSettingsChanged() async
}

private extension Error {
    /// the watch app left the foreground between the reachability check and the send; the next update resends
    var isWatchNotReachable: Bool {
        (self as? WCError)?.code == .notReachable
    }
}

/// Watch app display options, kept in UserDefaults and delivered in `WatchState`.
enum WatchAppSettingsStore {
    private static let showChartKey = "watchApp.showChart"

    /// on unless the user turned it off
    static func showsChart(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: showChartKey) as? Bool ?? true
    }

    static func setShowsChart(_ shows: Bool, in defaults: UserDefaults = .standard) {
        defaults.set(shows, forKey: showChartKey)
    }

    private static let secondDisplayKey = "watchApp.secondDisplay"

    /// the second item under the watch app's chart; none unless the user chose one
    static func secondDisplayItem(in defaults: UserDefaults = .standard) -> WatchDisplayItem {
        carryOverDeltaItem(in: defaults)
        return defaults.string(forKey: secondDisplayKey).flatMap(WatchDisplayItem.init(rawValue:)) ?? .empty
    }

    static func setSecondDisplayItem(_ item: WatchDisplayItem, in defaults: UserDefaults = .standard) {
        defaults.set(item.rawValue, forKey: secondDisplayKey)
    }

    private static let showDeltaKey = "watchApp.showDelta"
    /// the second item's raw value when the picker offered the delta
    private static let legacyDeltaItem = "delta"

    /// the delta in the watch app's glucose rows; off unless the user turned it on
    static func showsDelta(in defaults: UserDefaults = .standard) -> Bool {
        carryOverDeltaItem(in: defaults)
        return defaults.object(forKey: showDeltaKey) as? Bool ?? false
    }

    static func setShowsDelta(_ shows: Bool, in defaults: UserDefaults = .standard) {
        defaults.set(shows, forKey: showDeltaKey)
    }

    /// Once: a second item of "delta" becomes the delta setting on and no second item.
    private static func carryOverDeltaItem(in defaults: UserDefaults) {
        guard defaults.string(forKey: secondDisplayKey) == legacyDeltaItem else { return }
        defaults.set(true, forKey: showDeltaKey)
        defaults.set(WatchDisplayItem.empty.rawValue, forKey: secondDisplayKey)
    }

    private static let showEventualKey = "watchApp.showEventual"

    /// the eventual glucose over the watch app's chart; on unless the user turned it off
    static func showsEventual(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: showEventualKey) as? Bool ?? true
    }

    static func setShowsEventual(_ shows: Bool, in defaults: UserDefaults = .standard) {
        defaults.set(shows, forKey: showEventualKey)
    }

    private static let quickActionKey = "watchApp.quickAction"

    /// the button on the watch app's main page; none unless the user chose an action
    static func quickAction(in defaults: UserDefaults = .standard) -> WatchQuickAction {
        WatchQuickAction(stored: defaults.string(forKey: quickActionKey))
    }

    static func setQuickAction(_ action: WatchQuickAction, in defaults: UserDefaults = .standard) {
        defaults.set(action.rawValue, forKey: quickActionKey)
    }

    private static let quickActionTriggerKey = "watchApp.quickActionTrigger"

    /// a tap unless the user chose the long press
    static func quickActionTrigger(in defaults: UserDefaults = .standard) -> WatchQuickActionTrigger {
        WatchQuickActionTrigger(stored: defaults.string(forKey: quickActionTriggerKey))
    }

    static func setQuickActionTrigger(_ trigger: WatchQuickActionTrigger, in defaults: UserDefaults = .standard) {
        defaults.set(trigger.rawValue, forKey: quickActionTriggerKey)
    }

    /// The eventual glucose as the watch shows it: one decimal in mmol/L, none in mg/dL.
    static func eventualText(_ value: Decimal, mmol: Bool) -> String? {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = mmol ? 1 : 0
        formatter.maximumFractionDigits = mmol ? 1 : 0
        return formatter.string(from: value as NSNumber)
    }

    private static let saveWorkoutsKey = "watchApp.saveWorkouts"

    /// off unless the user turned it on
    static func savesWorkouts(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: saveWorkoutsKey) as? Bool ?? false
    }

    static func setSavesWorkouts(_ saves: Bool, in defaults: UserDefaults = .standard) {
        defaults.set(saves, forKey: saveWorkoutsKey)
    }

    static func apply(to state: inout WatchState, from defaults: UserDefaults = .standard) {
        state.showChart = showsChart(in: defaults)
        state.secondDisplayOnWatch = secondDisplayItem(in: defaults).rawValue
        state.showDelta = showsDelta(in: defaults)
        state.showEventual = showsEventual(in: defaults)
        state.quickAction = quickAction(in: defaults).rawValue
        state.quickActionTrigger = quickActionTrigger(in: defaults).rawValue
        state.saveWorkouts = savesWorkouts(in: defaults)
    }
}

extension WatchDosing {
    /// The basal as Home shows it: the pump manager's own state once it has reported one, the pump history's before
    /// that; the newest automatic bolus of the history within `bolusLookBack`. Insulin units throughout.
    /// - Parameters:
    ///   - statusTempBasal: the pump manager's running temp basal, already converted to insulin units; nil without one
    ///   - statusSuspended: the pump manager's suspension; nil before its first status, when the history decides
    ///   - pumpHistory: in any order
    static func current(
        statusTempBasal: TempBasalDisplay?,
        statusSuspended: Bool?,
        pumpHistory: [PumpHistoryEvent],
        basalProfile: [BasalProfileEntry],
        now: Date,
        calendar: Calendar = .current
    ) -> WatchDosing {
        let tempBasal: TempBasalDisplay?
        let isSuspended: Bool
        if let statusSuspended {
            tempBasal = statusTempBasal
            isSuspended = statusSuspended
        } else {
            tempBasal = historyTempBasal(pumpHistory)
            isSuspended = historySuspended(pumpHistory)
        }
        let running = tempBasal.flatMap { $0.endDate > now ? $0 : nil }
        let bolus = pumpHistory
            .filter {
                $0.type == .bolus && $0.isSMB == true && ($0.amount ?? 0) > 0 &&
                    $0.timestamp >= now.addingTimeInterval(-bolusLookBack)
            }
            .max { $0.timestamp < $1.timestamp }
        return WatchDosing(
            tempBasalRate: running?.rate,
            tempBasalEnd: running?.endDate,
            scheduledBasalRate: basalProfile.scheduledRate(at: now, calendar: calendar),
            isSuspended: isSuspended,
            bolusAmount: bolus?.amount,
            bolusDate: bolus?.timestamp
        )
    }

    /// the newest temp basal of the history with its duration, whether or not it still runs
    private static func historyTempBasal(_ history: [PumpHistoryEvent]) -> TempBasalDisplay? {
        guard let start = history.filter({ $0.type == .tempBasal && $0.rate != nil }).max(by: { $0.timestamp < $1.timestamp }),
              let rate = start.rate,
              let minutes = history.first(where: { $0.type == .tempBasalDuration && $0.timestamp == start.timestamp })?
              .durationMin
        else { return nil }
        return TempBasalDisplay(
            rate: rate,
            startDate: start.timestamp,
            endDate: start.timestamp.addingTimeInterval(.minutes(minutes))
        )
    }

    /// the newest suspension or resumption is a suspension, and no temp basal started after it
    private static func historySuspended(_ history: [PumpHistoryEvent]) -> Bool {
        guard let last = history.filter({ $0.type == .pumpSuspend || $0.type == .pumpResume })
            .max(by: { $0.timestamp < $1.timestamp }),
            last.type == .pumpSuspend
        else { return false }
        return !history.contains { $0.type == .tempBasal && $0.timestamp > last.timestamp }
    }
}

extension GlucoseChartTreatments {
    /// The boluses and temp basals of the last `lookBack` before `now`. A temp basal ends at its duration, at the next
    /// temp basal or at `now`, whichever comes first; one of zero length (a cancel) is dropped.
    /// - Parameter pumpHistory: in any order, insulin units
    static func recent(pumpHistory: [PumpHistoryEvent], now: Date) -> GlucoseChartTreatments {
        let start = now.addingTimeInterval(-lookBack)
        let boluses = pumpHistory
            .filter { $0.type == .bolus && $0.timestamp >= start && $0.timestamp <= now && ($0.amount ?? 0) > 0 }
            .map { Bolus(date: $0.timestamp, amount: Double($0.amount ?? 0), isAutomatic: $0.isSMB == true) }

        let durations = Dictionary(
            pumpHistory.filter { $0.type == .tempBasalDuration }.map { ($0.timestamp, $0.durationMin ?? 0) },
            uniquingKeysWith: { first, _ in first }
        )
        let starts = pumpHistory
            .filter { $0.type == .tempBasal && $0.rate != nil && $0.timestamp <= now }
            .sorted { $0.timestamp < $1.timestamp }
        var tempBasals: [TempBasal] = []
        for (index, event) in starts.enumerated() {
            guard let minutes = durations[event.timestamp], minutes > 0 else { continue }
            var end = min(event.timestamp.addingTimeInterval(.minutes(minutes)), now)
            if index + 1 < starts.count {
                end = min(end, starts[index + 1].timestamp)
            }
            guard end > start, end > event.timestamp else { continue }
            tempBasals.append(TempBasal(start: event.timestamp, end: end, rate: Double(event.rate ?? 0)))
        }
        return GlucoseChartTreatments(start: start, boluses: boluses, tempBasals: tempBasals)
    }
}

extension WatchRunningTempTarget {
    /// The temp target active at `now`, with its target in the phone's units; nil for none or a cancel record.
    init?(_ target: TempTarget?, mmol: Bool, now: Date) {
        guard let target, target.isActive(at: now) else { return nil }
        func text(_ mgdl: Decimal) -> String {
            mmol ? String(format: "%.1f", Double(mgdl.asMmolL)) : "\(Int(Double(mgdl).rounded()))"
        }
        let unit = mmol ? "mmol/L" : "mg/dL"
        let targetText: String?
        switch (target.targetBottom, target.targetTop) {
        case let (low?, high?) where text(low) != text(high):
            targetText = text(low) + "–" + text(high) + " " + unit
        case let (low?, _):
            targetText = text(low) + " " + unit
        case let (nil, high?):
            targetText = text(high) + " " + unit
        case (nil, nil):
            targetText = nil
        }
        self.init(name: target.displayName, until: target.endDate, targetText: targetText)
    }
}

extension OverridePresets_ {
    /// The whole percentage of a running override without a name of its own; nil with one. The placeholders are those
    /// the Home screen takes for no name.
    static func unnamedPercentage(_ percentage: Double, presetName: String?) -> Int? {
        let name = presetName?.trimmingCharacters(in: .whitespaces) ?? ""
        guard ["", "EMPTY", "\"\""].contains(name) else { return nil }
        return Int(exactly: percentage.rounded())
    }

    /// The entry of a running override that is not a stored preset.
    static func custom(id: String, until: Date, description: String, percentage: Double) -> OverridePresets_ {
        OverridePresets_(
            name: "custom",
            id: id,
            until: until,
            description: description,
            unnamedPercentage: unnamedPercentage(percentage, presetName: nil),
            isCustom: true
        )
    }

    /// The presets, then the running override unless it is one of them.
    static func list(presets: [OverridePresets_], running: OverridePresets_?) -> [OverridePresets_] {
        guard let running, !presets.contains(where: { $0.id == running.id }) else { return presets }
        return presets + [running]
    }
}

// TODO: integrating WatchConnectivity with async is tricky
// maybe worth converting to something like this eventually?
// https://github.com/ts95/WatchConnectivitySwift

actor BaseWatchManager: WatchManager, LifetimeOwner, AppService {
    private let session: WCSession
    private let delegate: WatchSessionDelegate
    private var state = WatchState()

    /// the state for Garmin, without the chart's treatments
    private var cachedStateData = Data()
    /// the state for the watch app
    private var cachedWatchStateData = Data()

    private let settingsManager: SettingsManager
    private let apsManager: APSManager
    private let storage: FileStorage
    private let carbsStorage: CarbsStorage
    private let tempTargetsStorage: TempTargetsStorage
    private let garmin: GarminManager
    private let appCoordinator: AppCoordinator

    private let overrideStorage: OverrideStorage
    private let coreDataStorage = CoreDataStorage()
    private let overrideManager: OverrideManager

    private var settings: FreeAPSSettings!
    private var preferences: Preferences!
    private var pumpSettings: PumpSettings!

    private var complicationPushState = ComplicationPushStore.load()
    /// what UserDefaults holds; may trail `complicationPushState` by a free send that only moved the clock
    private var persistedComplicationPushState = ComplicationPushStore.load()
    /// the last snapshot sent with `sendMessage`
    private var lastMessagedComplication: ComplicationSnapshot?
    /// the last suggestion a loop produced; a failed loop leaves it in place, as for the Live Activity
    private var complicationSuggestion: Suggestion?
    /// the budgeted pushes, for the statistics
    private var pushLog = ComplicationPushLogStore.load()

    let lifetime = Lifetime()

    init(
        settingsManager: SettingsManager,
        apsManager: APSManager,
        storage: FileStorage,
        carbsStorage: CarbsStorage,
        tempTargetsStorage: TempTargetsStorage,
        garmin: GarminManager,
        appCoordinator: AppCoordinator,
        overrideStorage: OverrideStorage,
        overrideManager: OverrideManager,
        workoutFeed: WorkoutFeed,
        activityFeed: WatchActivityFeed,
        session: WCSession = .default
    ) {
        self.settingsManager = settingsManager
        self.apsManager = apsManager
        self.storage = storage
        self.carbsStorage = carbsStorage
        self.tempTargetsStorage = tempTargetsStorage
        self.garmin = garmin
        self.appCoordinator = appCoordinator
        self.overrideStorage = overrideStorage
        self.overrideManager = overrideManager

        self.session = session
        self.delegate = WatchSessionDelegate(workoutFeed: workoutFeed, activityFeed: activityFeed)
    }

    // this is called at the start of the app
    func start() async {
        self.settings = await settingsManager.settings
        self.preferences = await settingsManager.preferences
        self.pumpSettings = await settingsManager.pumpSettings

        appCoordinator.watchContact.send(WatchContact(lastContact: complicationPushState.lastContactDate))

        if WCSession.isSupported() {
            delegate.manager = self
            session.delegate = delegate
            session.activate()
        }

        observe(appCoordinator.glucoseRaw.dropFirst()) { me, _ in
            await me.configureState()
        }
        observe(appCoordinator.preferences.dropFirst()) { me, preferences in
            await me.preferencesUpdated(preferences)
            await me.configureState()
        }
        observe(appCoordinator.settings.dropFirst()) { me, settings in
            await me.settingsUpdated(settings)
            await me.configureState()
        }
//        observe(appCoordinator.pumpHistory) { me, pumpHistory in
//            // TODO:
//        }
        observe(appCoordinator.pumpSettings.dropFirst()) { me, pumpSettings in
            await me.pumpSettingsUpdated(pumpSettings)
            await me.configureState()
        }
//        observe(appCoordinator.basalProfileUpdates) { me, basalProfile in
//            // TODO:
//        }
        observe(appCoordinator.tempTargets.dropFirst()) { me, _ in
            await me.configureState()
        }
        observe(appCoordinator.tempTargetPresetsChanged.dropFirst()) { me, _ in
            await me.configureState()
        }
        // an override started, cancelled or ended, from the phone or the watch, and changed presets
        observe(appCoordinator.overridesChanged.dropFirst()) { me, _ in
            await me.configureState()
        }
//        observe(appCoordinator.carbHistoryUpdates) { me, carbs in
//            // TODO:
//        }
        observe(appCoordinator.iobTicks.dropFirst()) { me, _ in
            await me.configureState()
        }
        observe(appCoordinator.loopCompleted) { me, _ in
            await me.configureState()
        }
//        observe(appCoordinator.pumpStatus) { me, pumpStatus in
//            // TODO:
//        }

        await garmin.setStateRequest({ [weak self] in
            await self?.cachedStateData ?? Data()
        })

        await configureState()
    }

    private func settingsUpdated(_ settings: FreeAPSSettings) {
        self.settings = settings
    }

    private func preferencesUpdated(_ preferences: Preferences) {
        self.preferences = preferences
    }

    private func pumpSettingsUpdated(_ pumpSettings: PumpSettings) {
        self.pumpSettings = pumpSettings
    }

    private func configureState() async {
        let suggestion = appCoordinator.latestLoopOutcome.value?.suggestion

        if let suggestion {
            self.state.isf = (suggestion.iaps?.isf ?? 15)
            self.state.target = (suggestion.targetBG ?? 100)
            self.state.carbRatio = (suggestion.iaps?.cr ?? 30)
            self.state.minPredBG = (suggestion.iaps?.minPredBG ?? 0)
        }

        self.state.eventualGlucose = Decimal(suggestion?.eventualBG ?? 0)

        let readings = await self.coreDataStorage.fetchGlucose(interval: DateFilter.twoHours.startDate)
        let glucoseValues = self.glucoseText(readings)
        self.state.glucose = glucoseValues.glucose
        self.state.trend = glucoseValues.trend
        self.state.delta = glucoseValues.delta
        self.state.trendRaw = self.convertTrendToDirectionText(trend: glucoseValues.trend)
        self.state.glucoseDate = readings.first?.date ?? .distantPast
        self.state.glucoseDateInterval = self.state.glucoseDate.map {
            guard $0.timeIntervalSince1970 > 0 else { return 0 }
            return UInt64($0.timeIntervalSince1970)
        }
        self.state.lastLoopDate = self.appCoordinator.lastLoopDate.value
        self.state.lastLoopDateInterval = self.state.lastLoopDate.map {
            guard $0.timeIntervalSince1970 > 0 else { return 0 }
            return UInt64($0.timeIntervalSince1970)
        }
        self.state.bolusIncrement = preferences.bolusIncrement
        self.state.maxCOB = preferences.maxCOB
        self.state.maxBolus = pumpSettings.maxBolus
        self.state.carbsRequired = suggestion?.carbsReq

        let useNewCalc = settings.useCalc
        self.state.useNewCalc = useNewCalc

        self.state.iob = appCoordinator.iobTicks.value?.first?.iob ?? suggestion?.iob
        self.state.cob = suggestion?.cob
        let currentTarget = await self.tempTargetsStorage.current()
        self.state.tempTargets = await self.tempTargetsStorage.presets()
            .map { target -> TempTargetWatchPreset in
                let untilDate = currentTarget.flatMap { currentTarget -> Date? in
                    guard currentTarget.id == target.id else { return nil }
                    return currentTarget.endDate > Date() ? currentTarget.endDate : nil
                }
                return TempTargetWatchPreset(
                    name: target.displayName,
                    id: target.id,
                    description: self.descriptionForTarget(target),
                    until: untilDate
                )
            }

        let currentOverride = await overrideStorage.fetchCurrentActiveOverride()
        let currentOverrideUntil = currentOverride.flatMap { currentOverride -> Date? in
            let duration = Double(currentOverride.duration ?? 0)
            let overrideDate: Date = currentOverride.date ?? Date.now

            let date = duration == 0 ? Date.distantFuture : overrideDate.addingTimeInterval(duration * 60)
            return date > Date.now ? date : nil
        }
        let overridePresets = await overrideStorage.fetchOverridePresets().map { preset -> OverridePresets_ in
            let running = currentOverride?.id == preset.id && currentOverrideUntil != nil ? currentOverride : nil
            return OverridePresets_(
                name: preset.name ?? "",
                id: preset.id,
                until: running == nil ? nil : currentOverrideUntil,
                description: self.description(preset),
                unnamedPercentage: running.flatMap {
                    OverridePresets_.unnamedPercentage($0.percentage, presetName: preset.name)
                }
            )
        }
        self.state.overrides = OverridePresets_.list(
            presets: overridePresets,
            running: currentOverride.flatMap { currentOverride in
                currentOverrideUntil.map { until in
                    OverridePresets_.custom(
                        id: currentOverride.id,
                        until: until,
                        description: self.description(currentOverride),
                        percentage: currentOverride.percentage
                    )
                }
            }
        )

        self.state.dosing = await self.currentDosing(now: Date.now)
        self.state.glucoseMmol = settings.units == .mmolL
        self.state.runningTempTarget = WatchRunningTempTarget(
            await tempTargetsStorage.current(),
            mmol: settings.units == .mmolL,
            now: Date.now
        )

        self.state.extendedOverrides = settings.extended_overrides
        self.state.bolusAfterCarbs = !settings.skipBolusScreenAfterCarbs
        self.state.displayOnWatch = settings.displayOnWatch
        self.state.displayFatAndProteinOnWatch = settings.displayFatAndProteinOnWatch
        self.state.confirmBolusFaster = settings.confirmBolusFaster
        self.state.profilesOrTempTargets = settings.profilesOrTempTargets
        WatchAppSettingsStore.apply(to: &self.state)

        let eBG = self.eventualBGString(suggestion: suggestion)
        self.state.eventualBG = eBG.map { "⇢ " + $0 }
        self.state.eventualBGRaw = eBG

        let activeOverride = await overrideStorage.fetchCurrentActiveOverride()

        if let activeOverride {
            let percentString = "\(activeOverride.percentage.formatted(.number)) %"
            self.state.override = percentString
        } else {
            self.state.override = "100 %"
        }

        if useNewCalc {
            self.state.deltaBG = self.getDeltaBG(readings)
            self.state.bolusRecommended = self.roundBolus(
                max(
                    self.roundBolus(
                        max(self.newBolusCalc(delta: readings), 0),
                    ),
                    0
                )
            )
        } else {
            self.state.bolusRecommended = 0
        }

        self.state.chartTreatments = GlucoseChartTreatments.recent(
            pumpHistory: appCoordinator.pumpHistory.value,
            now: Date.now
        )
        self.cachedWatchStateData = (try? JSONEncoder().encode(state)) ?? Data()
        // cache the serialized state to be used by `garmin.stateRequet`, without the chart's treatments
        var garminState = self.state
        garminState.chartTreatments = nil
        self.cachedStateData = (try? JSONEncoder().encode(garminState)) ?? Data()

        await self.sendState()
        self.updateComplication()
    }

    private func currentDosing(now: Date) async -> WatchDosing {
        let status = appCoordinator.pumpStatus.value
        var tempBasal = status?.tempBasal
        if let deviceUnits = tempBasal {
            // device units -> insulin units; the history's rates are already converted
            let concentration = await coreDataStorage.insulinConcentration().concentration
            tempBasal = deviceUnits.adjustedForConcentration(concentration)
        }
        return WatchDosing.current(
            statusTempBasal: tempBasal,
            statusSuspended: status?.isSuspended,
            pumpHistory: appCoordinator.pumpHistory.value,
            basalProfile: appCoordinator.basalProfile.value,
            now: now
        )
    }

    private func getDeltaBG(_ glucose: [ReadingsSnapshot]) -> Decimal? {
        guard let lastGlucose = glucose.first, glucose.count >= 4 else { return nil }
        return Decimal(lastGlucose.glucose + glucose[1].glucose) / 2 -
            (Decimal(glucose[3].glucose + glucose[2].glucose) / 2)
    }

    private func roundBolus(_ amount: Decimal) -> Decimal {
        // Account for increments (don't use the APSManager function as that gets too slow)
        let bolusIncrement = preferences.bolusIncrement
        return Decimal(round(Double(amount / bolusIncrement))) * bolusIncrement
    }

    /// The answer to the watch's state request. Sent as the reply to the watch's own message, which gets through
    /// when sends started by the phone do not.
    func requestedState() -> Data? {
        Self.requestedState(watch: cachedWatchStateData, garmin: cachedStateData)
    }

    /// The watch's copy, with the chart's treatments; the Garmin copy has none and would clear them on the watch.
    static func requestedState(watch: Data, garmin: Data) -> Data? {
        if !watch.isEmpty { return watch }
        return garmin.isEmpty ? nil : garmin
    }

    fileprivate func sendState() async {
        let data = cachedStateData
        guard !data.isEmpty else { return }

        await garmin.sendState(data)

        let watchData = cachedWatchStateData
        guard session.isReachable, !watchData.isEmpty else { return }
        session.sendMessageData(watchData, replyHandler: nil) { error in
            guard !error.isWatchNotReachable else { return }
            warning(.service, "Cannot send message to watch", error: error)
        }
    }

    private func glucoseText(_ glucose: [ReadingsSnapshot]) -> (glucose: String, trend: String, delta: String) {
        guard !glucose.isEmpty else { return ("--", "--", "--") }

        let glucoseValue = glucose.first?.glucose ?? 0

        let delta = glucose.count >= 2 ? glucoseValue - glucose[1].glucose : nil

        let units = settings.units
        let glucoseText = glucoseFormatter
            .string(from: (
                units == .mmolL ? Decimal(glucoseValue).asMmolL : Decimal(glucoseValue)
            ) as NSNumber)!

        let directionText = glucose.first?.direction ?? "↔︎"
        let deltaText = delta
            .map {
                Self.deltaFormatter
                    .string(from: (
                        units == .mmolL ? Decimal($0).asMmolL : Decimal($0)
                    ) as NSNumber)!
            } ?? "--"

        return (glucoseText, directionText, deltaText)
    }

    private func descriptionForTarget(_ target: TempTarget) -> String {
        let units = settings.units

        var low = target.targetBottom
        var high = target.targetTop
        if units == .mmolL {
            low = low?.asMmolL
            high = high?.asMmolL
        }

        let description =
            "\(Self.targetFormatter.string(from: (low ?? 0) as NSNumber)!) - \(Self.targetFormatter.string(from: (high ?? 0) as NSNumber)!)" +
            " for \(Self.targetFormatter.string(from: target.duration as NSNumber)!) min"

        return description
    }

    private func eventualBGString(suggestion: Suggestion?) -> String? {
        guard let eventualBG = suggestion?.eventualBG else {
            return nil
        }
        let units = settings.units
        return WatchAppSettingsStore.eventualText(
            units == .mmolL ? eventualBG.asMmolL : Decimal(eventualBG),
            mmol: units == .mmolL
        )
    }

    private func convertTrendToDirectionText(trend: String) -> String {
        switch trend {
        case "↑↑↑":
            return Direction.tripleUp.rawValue
        case "↑↑":
            return Direction.doubleUp.rawValue
        case "↑":
            return Direction.singleUp.rawValue
        case "↗︎":
            return Direction.fortyFiveUp.rawValue
        case "→":
            return Direction.flat.rawValue
        case "↘︎":
            return Direction.fortyFiveDown.rawValue
        case "↓":
            return Direction.singleDown.rawValue
        case "↓↓↓":
            return Direction.tripleDown.rawValue
        case "↓↓":
            return Direction.doubleDown.rawValue
        default:
            return Direction.notComputable.rawValue
        }
    }

    private func newBolusCalc(delta: [ReadingsSnapshot]) -> Decimal {
        var conversion: Decimal = 1
        // Settings etc
        if settings.units == .mmolL {
            conversion = 0.0555
        }
        let useEventual = settings.eventualBG
        let useMinPredBG = settings.minumimPrediction
        let isf = state.isf ?? 15
        let target = state.target ?? 100
        let carbRatio = state.carbRatio ?? 30
        let deltaBG = getDeltaBG(delta) ?? 0
        let eventualGlucose = (state.eventualGlucose ?? 0) * conversion

        let currentGlucose = delta.first != nil ? (delta.first?.glucose ?? 0) : 0
        let fraction = settings.overrideFactor
        let minPredBG = state.minPredBG ?? 0

        var threshold = preferences.threshold_setting
        threshold = max(target - 0.5 * (target - 40 * conversion), threshold * conversion)
        let bg = Decimal(delta.first?.glucose ?? 0) * conversion

        var targetDifferenceInsulin: Decimal = 0

        var insulinCalculated: Decimal = 0
        var insulin: Decimal = 0 // Oref0
        var wholeCalc: Decimal = 0

        // Use either the eventual glucose prediction or just the Swift code
        if useEventual {
            if eventualGlucose > target {
                // Use Oref0 predictions{
                insulin = (eventualGlucose - target) / isf
            } else { insulin = 0 }
        } else {
            let targetDifference = bg - target
            targetDifferenceInsulin = isf == 0 ? 0 : targetDifference / isf
        }

        // more or less insulin because of bg trend in the last 15 minutes
        let fifteenMinInsulin = isf == 0 ? 0 : (deltaBG * conversion) / isf

        let cob = state.cob ?? 0
        let iob = state.iob ?? 0
        let maxBolus = pumpSettings.maxBolus

        // determine whole COB for which we want to dose insulin for and then determine insulin for wholeCOB
        let wholeCobInsulin = carbRatio != 0 ? cob / carbRatio : 0

        // determine how much the calculator reduces/ increases the bolus because of IOB
        let iobInsulinReduction = (-1) * iob

        // adding everything together
        if deltaBG != 0 {
            wholeCalc = (targetDifferenceInsulin + iobInsulinReduction + wholeCobInsulin + fifteenMinInsulin)
        } else {
            if currentGlucose == 0 {
                wholeCalc = (iobInsulinReduction + wholeCobInsulin)
            } else {
                wholeCalc = (targetDifferenceInsulin + iobInsulinReduction + wholeCobInsulin)
            }
        }

        // apply custom factor at the end of the calculations
        insulinCalculated = !useEventual ? wholeCalc * fraction : insulin * fraction

        // A blend of Oref0 predictions and the Swift calculator {
        if useMinPredBG, minPredBG < threshold {
            if useEventual { insulinCalculated = 0 }
            return 0
        }

        // Account for increments (Don't use the apsManager function as that gets much too slow)
        insulinCalculated = roundBolus(insulinCalculated)
        // 0 up to maxBolus
        insulinCalculated = min(max(insulinCalculated, 0), maxBolus)
        return insulinCalculated
    }

    private func description(_ preset: OverridePresetsSnapshot) -> String {
        let rawtarget = (preset.target ?? 0)

        let targetValue = settings.units == .mmolL ? rawtarget.asMmolL : rawtarget
        let target: String = rawtarget > 6 ? glucoseFormatter.string(from: targetValue as NSNumber) ?? "" : ""

        let percentage = preset.percentage != 100 ? preset.percentage.formatted() + "%" : ""
        let string = (preset.target ?? 0) > 6 && !percentage.isEmpty ? target + " " + settings.units
            .rawValue + ", " + percentage : target + percentage
        return string
    }

    private func description(_ override: OverrideSnapshot) -> String {
        let rawtarget = (override.target ?? 0)

        let targetValue = settings.units == .mmolL ? rawtarget.asMmolL : rawtarget
        let target: String = rawtarget > 6 ? glucoseFormatter.string(from: targetValue as NSNumber) ?? "" : ""

        let percentage = override
            .percentage != 100 ? (Self.formatter.string(from: override.percentage as NSNumber) ?? "") + "%" : ""
        let string = (override.target ?? 0) > 6 && !percentage.isEmpty ? target + " " + settings.units
            .rawValue + ", " + percentage : target + percentage
        return string
    }

    private static let formatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 0
        return formatter
    }()

    private var glucoseFormatter: NumberFormatter {
        switch settings.units {
        case .mmolL: return Self.glucoseFormatterMmol
        case .mgdL: return Self.glucoseFormatterMgdl
        }
    }

    private static let glucoseFormatterMmol = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 1
        formatter.maximumFractionDigits = 1
        formatter.roundingMode = .halfUp
        return formatter
    }()

    private static let glucoseFormatterMgdl = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 0
        formatter.roundingMode = .halfUp
        return formatter
    }()

    private static let deltaFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 1
        formatter.positivePrefix = "+"
        return formatter
    }()

    private static let targetFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 1
        return formatter
    }()
}

extension BaseWatchManager {
    func complicationTransfersRemaining() -> Int? {
        guard session.activationState == .activated else { return nil }
        return session.remainingComplicationUserInfoTransfers
    }

    func watchAppSettingsChanged() async {
        // nil until `start()` has loaded them
        guard settings != nil, preferences != nil, pumpSettings != nil else { return }
        await configureState()
    }

    /// read at each decision, so the on/off flag applies without a restart
    private var complicationGate: ComplicationPushGate {
        .stored()
    }

    /// Free while the watch app is reachable (`sendMessage`), otherwise one of the daily complication transfers
    /// when the gate allows it. No `await` between the gate's decision and recording it.
    private func updateComplication() {
        let now = Date.now
        guard session.activationState == .activated, session.isWatchAppInstalled,
              var snapshot = makeComplicationSnapshot(now: now)
        else { return }

        let remaining = session.remainingComplicationUserInfoTransfers

        if session.isReachable {
            if let lastMessagedComplication, snapshot.hasSameContent(as: lastMessagedComplication) { return }
            sendComplicationMessage(snapshot, now: now)
            return
        }

        let gate = complicationGate
        let decision = gate.decide(snapshot, state: complicationPushState, remaining: remaining, now: now)
        guard case let .push(reason) = decision else { return }

        let pushState = complicationPushState.recordingPush(of: snapshot, at: now)
        snapshot.nextPlannedPush = gate.nextPlannedPush(state: pushState, now: now)
        guard let data = try? JSONEncoder().encode(snapshot) else { return }

        setComplicationPushState(pushState)
        session.transferCurrentComplicationUserInfo(["complication": data])
        pushLog.record(ComplicationPushRecord(
            at: now,
            reason: reason.rawValue,
            remainingAfter: remaining - 1,
            sinceContact: complicationPushState.lastContactDate.map { now.timeIntervalSince($0) }
        ))
        ComplicationPushLogStore.save(pushLog)
        debug(
            .service,
            "Complication push (\(reason.rawValue)), \(data.count) bytes, transfers remaining: \(remaining) -> \(session.remainingComplicationUserInfoTransfers)"
        )
    }

    /// an activity sample, state request or workout sample from the watch, taken at `date`
    func recordContact(at date: Date) {
        let now = Date.now
        let state = complicationPushState.recordingContact(at: min(date, now))
        if state != complicationPushState {
            setComplicationPushState(state)
        }
        appCoordinator.watchContact.send(WatchContact(lastContact: state.lastContactDate, arrivedAt: now))
    }

    /// The answer to a pull from the watch's background refresh: the current snapshot, delivered like a message.
    /// Nil before `start()` has loaded the settings, or without a snapshot to send.
    func pulledComplication(contactAt date: Date) -> Data? {
        recordContact(at: date)
        guard settings != nil else { return nil }
        let now = Date.now
        guard let snapshot = makeComplicationSnapshot(now: now) else { return nil }
        let pushState = complicationPushState.recordingFreeSend(ComplicationPushGate.FreeSend(snapshot, at: now))
        var planned = snapshot
        planned.nextPlannedPush = complicationGate.nextPlannedPush(state: pushState, now: now)
        guard let data = try? JSONEncoder().encode(planned) else { return nil }
        setComplicationPushState(pushState)
        return data
    }

    /// the watch asked for state: it may have lost its copy, so send regardless of the last one sent
    func complicationRequested() {
        let now = Date.now
        guard let snapshot = makeComplicationSnapshot(now: now) else { return }
        sendComplicationMessage(snapshot, now: now)
    }

    /// Free. The watch then has current data, which counts as delivered at once; a failed send is forgotten again.
    private func sendComplicationMessage(_ snapshot: ComplicationSnapshot, now: Date) {
        let send = ComplicationPushGate.FreeSend(snapshot, at: now)
        let pushState = complicationPushState.recordingFreeSend(send)
        var planned = snapshot
        planned.nextPlannedPush = complicationGate.nextPlannedPush(state: pushState, now: now)
        let sent = planned
        guard let data = try? JSONEncoder().encode(sent) else { return }

        lastMessagedComplication = sent
        setComplicationPushState(pushState)
        session.sendMessage(["complication": data], replyHandler: nil) { [weak self] error in
            if !error.isWatchNotReachable {
                warning(.service, "Cannot send complication to watch", error: error)
            }
            Task { await self?.complicationMessageFailed(sent, send: send) }
        }
    }

    private func complicationMessageFailed(_ snapshot: ComplicationSnapshot, send: ComplicationPushGate.FreeSend) {
        if lastMessagedComplication == snapshot {
            lastMessagedComplication = nil
        }
        let reverted = complicationPushState.revertingFreeSend(send)
        if reverted != complicationPushState {
            setComplicationPushState(reverted)
        }
    }

    private func setComplicationPushState(_ state: ComplicationPushGate.State) {
        complicationPushState = state
        guard ComplicationPushStore.needsSave(state, persisted: persistedComplicationPushState) else { return }
        ComplicationPushStore.save(state)
        persistedComplicationPushState = state
    }

    private func makeComplicationSnapshot(now: Date) -> ComplicationSnapshot? {
        if let suggestion = appCoordinator.latestLoopOutcome.value?.suggestion {
            complicationSuggestion = suggestion
        }
        guard let suggestion = complicationSuggestion else { return nil }

        let since = now.subtractingTimeInterval(.hours(3))
        let glucose = appCoordinator.glucoseRaw.value.filter { $0.dateString >= since }
        guard let newest = glucose.first,
              let content = LiveActivityAttributes.ContentState(
                  new: newest,
                  prev: glucose.count > 1 ? glucose[1] : newest,
                  mmol: settings.units == .mmolL,
                  suggestion: suggestion,
                  iob: appCoordinator.iobTicks.value?.first?.iob ?? suggestion.iob,
                  loopDate: appCoordinator.lastLoopDate.value ?? .distantPast,
                  readings: Self.thinnedForComplication(glucose),
                  predictions: suggestion.predictions,
                  showChart: true,
                  watchChart: true,
                  watchPredictions: true,
                  watchDelta: true,
                  watchEventual: true,
                  chartLowThreshold: Int(settings.low),
                  chartHighThreshold: Int(settings.high)
              )
        else { return nil }

        return ComplicationSnapshot(content: content, glucose: newest.glucose, sentAt: now)
    }

    /// Readings (newest first) at least about two minutes apart: the complication chart cannot show
    /// more, and one-minute sensors would otherwise send five times the payload.
    static func thinnedForComplication(_ glucose: [BloodGlucose], minimumGap: TimeInterval = 110) -> [BloodGlucose] {
        var kept: [BloodGlucose] = []
        for reading in glucose {
            if let last = kept.last, last.dateString.timeIntervalSince(reading.dateString) < minimumGap { continue }
            kept.append(reading)
        }
        return kept
    }
}

private extension BaseWatchManager {
    /// as the override form's; its Auto ISF settings only apply to an override that changes them, which the watch's
    /// does not
    func overrideFormContext(settings: FreeAPSSettings) async -> OverrideProfilesConfig.OverrideForm.Context {
        let preferences = await settingsManager.preferences
        return OverrideProfilesConfig.OverrideForm.Context(
            units: settings.units,
            extendedOverrides: settings.extended_overrides,
            defaultSmbMinutes: preferences.maxSMBBasalMinutes,
            defaultUamMinutes: preferences.maxUAMSMBBasalMinutes,
            defaultMaxIOB: preferences.maxIOB,
            currentAutoIsfSettings: AutoISFsettings()
        )
    }

    func handleMessage(_ message: WatchMessage) async -> WatchReply {
        debug(.service, "WCSession got message: \(message)")

        let settings = await settingsManager.settings

        if let carbs = message.carbs,
           let fat = message.fat,
           let protein = message.protein,
           carbs > 0 || fat > 0 || protein > 0
        {
            await carbsStorage.storeCarbs(
                [CarbsEntry(
                    id: UUID().uuidString,
                    createdAt: Date(),
                    actualDate: nil,
                    carbs: Decimal(carbs),
                    fat: Decimal(fat),
                    protein: Decimal(protein),
                    fiber: nil,
                    note: nil,
                    enteredBy: CarbsEntry.watch,
                    isFPU: false
                )]
            )

            if settings.skipBolusScreenAfterCarbs {
                Task {
                    _ = try? await apsManager.determineBasal(temporaryCarbs: nil)
                }
                return .confirmed
            } else {
                _ = try? await apsManager.determineBasal(temporaryCarbs: nil)
                return .confirmed
            }
        }

        if let custom = message.customTempTarget {
            // checked again here: an older or a modified watch app must not store anything else
            guard custom.isValid else { return WatchReply(confirmation: false, customTempTarget: true) }
            let target = Decimal(custom.mgdl)
            await tempTargetsStorage.enactTempTarget(
                TempTarget(
                    name: TempTarget.custom,
                    createdAt: Date(),
                    targetTop: target,
                    targetBottom: target,
                    duration: Decimal(custom.minutes),
                    enteredBy: TempTarget.manual,
                    reason: TempTarget.custom
                ),
                hbt: nil
            )
            return WatchReply(confirmation: true, customTempTarget: true)
        }

        if let tempTargetID = message.tempTarget {
            if tempTargetID == "cancel" {
                await tempTargetsStorage.cancelTempTarget()
                return .confirmed
            } else if await tempTargetsStorage.enactPreset(id: tempTargetID) != nil {
                return .confirmed
            }
        }

        if let custom = message.customOverride {
            // checked again here, against the phone's current settings
            guard let preset = await custom.preset(
                id: UUID().uuidString,
                context: overrideFormContext(settings: settings)
            ), await overrideManager.activateOverride(preset: preset, fromSavedPreset: false) != nil
            else { return WatchReply(confirmation: false, customOverride: true) }
            return WatchReply(confirmation: true, customOverride: true)
        }

        if let overrideID = message.override {
            if let preset = await overrideStorage.fetchOverridePreset(id: overrideID) {
                guard await overrideManager.activateOverride(preset: preset, fromSavedPreset: true) != nil
                else { return .denied }
                return .confirmed
            } else if overrideID == "cancel" {
                return await overrideManager.cancelActiveOverride() ? .confirmed : .denied
            }
        }

        if let bolus = message.bolus, bolus > 0 {
            Task {
                _ = await apsManager.enactBolus(amount: bolus, isSMB: false)
            }
            return .confirmed
        }

        return .denied
    }
}

final class WatchSessionDelegate: NSObject {
    weak var manager: BaseWatchManager?
    /// thread-safe: samples go in straight from the delegate queue
    private let workoutFeed: WorkoutFeed
    private let activityFeed: WatchActivityFeed

    init(workoutFeed: WorkoutFeed, activityFeed: WatchActivityFeed) {
        self.workoutFeed = workoutFeed
        self.activityFeed = activityFeed
        super.init()
    }
}

extension WatchSessionDelegate: WCSessionDelegate {
    func sessionDidBecomeInactive(_: WCSession) {}

    func sessionDidDeactivate(_: WCSession) {}

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error _: Error?) {
        debug(.service, "WCSession is activated: \(state == .activated)")
        guard state == .activated else { return }
        DirectSensorRelay.sessionActivated()
        // the watch's last context, possibly received while this app was not running; stale ones read as inactive
        receiveSamples(session.receivedApplicationContext, transport: .context)
    }

    /// the watch app's workout samples, with an activity sample; the latest of them while the phone was not reachable
    func session(_: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        receiveSamples(applicationContext, transport: .context)
    }

    /// activity samples queued while the phone was not reachable, and the direct sensor reader's status
    func session(_: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        if DirectSensorRelay.receive(userInfo, reply: nil, queued: true) { return }
        receiveSamples(userInfo, transport: .userInfo)
    }

    func session(_: WCSession, didReceiveMessage message: [String: Any]) {
        if DirectSensorRelay.receive(message, reply: nil) { return }
        // before the generic log line, which would print the payload
        if message[WorkoutSample.transferKey] != nil || message[WatchActivitySample.transferKey] != nil {
            receiveSamples(message, transport: .message)
            return
        }
        debug(.service, "WCSession got message: \(message)")
        guard (message["stateRequest"] as? Bool) ?? false else { return }
        guard let manager else { return }
        let now = Date()
        Task {
            await manager.recordContact(at: now)
            await manager.sendState()
            await manager.complicationRequested()
        }
    }

    /// Workout and activity samples into their feeds; each is a contact from the watch at its own time.
    @discardableResult private func receiveSamples(
        _ payload: [String: Any],
        transport: WatchActivityTransport
    ) -> Date? {
        let workout = workoutFeed.receive(payload)
        let activity = activityFeed.receive(payload, transport: transport)
        guard let date = [workout?.timestamp, activity?.timestamp].compactMap({ $0 }).max() else { return nil }
        if let manager {
            Task { await manager.recordContact(at: date) }
        }
        return date
    }

    private struct WatchReplyHandler: @unchecked Sendable {
        private let handler: ([String: Any]) -> Void

        init(_ handler: @escaping ([String: Any]) -> Void) {
            self.handler = handler
        }

        func callAsFunction(_ reply: WatchReply) {
            handler(reply.dict)
        }

        func callAsFunction(state: Data?, complication: Data?) {
            var reply: [String: Any] = [:]
            reply[WatchPullResult.stateKey] = state
            reply[WatchPullResult.complicationKey] = complication
            handler(reply)
        }

        func callAsFunction(complication data: Data?) {
            handler(data.map { [WatchPullResult.complicationKey: $0] } ?? [:])
        }
    }

    func session(_: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        if DirectSensorRelay.receive(message, reply: replyHandler) { return }
        // a pull from the watch's background refresh, with its activity sample; before the generic handling,
        // which would log the payload
        if message[WatchPullResult.requestKey] != nil {
            let contact = receiveSamples(message, transport: .message) ?? Date()
            let reply = WatchReplyHandler(replyHandler)
            guard let manager else {
                reply(complication: nil)
                return
            }
            Task {
                await reply(complication: manager.pulledComplication(contactAt: contact))
            }
            return
        }
        if (message["stateRequest"] as? Bool) ?? false {
            let reply = WatchReplyHandler(replyHandler)
            guard let manager else {
                reply(state: nil, complication: nil)
                return
            }
            let now = Date()
            Task {
                await reply(state: manager.requestedState(), complication: manager.pulledComplication(contactAt: now))
            }
            return
        }
        guard let manager else { return }
        let msg = WatchMessage(message)
        let safeReplyHandler = WatchReplyHandler(replyHandler)
        Task {
            let reply = await manager.handleMessage(msg)
            safeReplyHandler(reply)
        }
    }

    func session(_: WCSession, didReceiveMessageData _: Data) {}

    func sessionReachabilityDidChange(_ session: WCSession) {
        DirectSensorRelay.reachabilityChanged(session.isReachable)
        guard session.isReachable else { return }
        guard let manager else { return }
        Task {
            await manager.sendState()
        }
    }
}
