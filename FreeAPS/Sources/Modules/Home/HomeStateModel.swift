import Combine
import CoreData
import LibreTransmitter
import LoopKit
import LoopKitUI
import SwiftDate
import SwiftUI
import UIKit

extension Home {
    final class StateModel: BaseStateModel<Provider>, LifetimeOwner, UIBindingOwner {
        @Injected() private var apsManager: APSManager!
        @Injected() private var storage: TempTargetsStorage!
        @Injected() private var deviceManager: DeviceDataManager!
        @Injected() private var overrideManager: OverrideManager!
        @Injected() private var appUIState: AppUIState!
        @Injected() private var databaseManager: DatabaseManager!

        private let coreDataStorage = CoreDataStorage()
        @Injected() private var overrideStorage: OverrideStorage!

        let uiBindings = UIBindings()
        private(set) var filteredHours = 24

        @Published private(set) var settings: FreeAPSSettings?

        private var preferences: Preferences!
        private var pumpSettings: PumpSettings!
        private var pumpHistory: [PumpHistoryEvent]!
        private var cgmSensorDays: Double?

        @Published var uploadStats = false
        @Published var enactedSuggestion: Suggestion?
        @Published var recentGlucose: BloodGlucose?
        @Published var glucoseDelta: Int?
        @Published var overrideUnit: Bool = false
        @Published var closedLoop = false
        @Published var pumpSuspended = false
        @Published var statusTitle = ""
        @Published var tempRate: Decimal?
        /// when the temp basal behind `tempRate` runs out; the view falls back to the scheduled rate from then on
        @Published var tempRateEndDate: Date?
        /// the pump manager's latest status; nil until it reports one, and without a pump
        private var pumpStatus: PumpDisplayStatus?
        /// the insulin concentration setting (1 = U100): the pump status reports its temp basal in device units
        private var insulinConcentration: Double = 1
        /// what the pump history says is running: shown only while there is no pump status
        private var historyTempBasal: TempBasalDisplay?
        private var historyPumpSuspended = false
        @Published var tempTarget: TempTarget?
        @Published var setupPump = false
        @Published var eventualBG: Int?
        @Published var carbsRequired: Decimal?
        @Published var allowManualTemp = false
        @Published var animatedBackground = false
        @Published var maxValue: Decimal = 1.2
        @Published var totalBolus: Decimal = 0
        @Published var isStatusPopupPresented: Bool = false
        /// A published release newer than this build (from the daily version check), if any.
        @Published var newerVersion: String?
        @Published var showVersionBanner = false
        @Published var showVersionAlert = false
        let versionNumber = Bundle.main.releaseVersionNumber ?? ""
        @Published var readings: [ReadingsSnapshot] = []
        @Published var loopStatistics: (loops: Int, readings: Int, percentage: Double, averageInterval: String) = (
            loops: 0,
            readings: 0,
            percentage: 0,
            averageInterval: ""
        )
        @Published var standing: Bool = false
        @Published var preview: Bool = true
        @Published var useTargetButton: Bool = false
        @Published var overrideHistory: [OverrideHistorySnapshot] = []
        @Published private(set) var latestOverride: OverrideSnapshot?
        // preset of the active override (nil when the override is not an existing named preset)
        @Published private(set) var overridePreset: OverridePresetsSnapshot?
        // preset scheduled to start when the active override runs to completion
        @Published private(set) var succeedingPreset: OverridePresetsSnapshot?
        // autoisf flag of the active override's Auto_ISF record (nil when no active override / no record)
        @Published private(set) var overrideAutoISF: Bool?
        @Published var alwaysUseColors: Bool = false
        @Published var useCalc: Bool = true
        @Published var hours: Int = 6
        @Published var iobData: [IOBData] = []
        @Published var showIOBChart: Bool = false
        @Published var showCOBChart: Bool = false
        @Published var insulinStatistics: InsulinStatistics = .empty
        @Published var skipGlucoseChart: Bool = false
        @Published var dontHideButtons: Bool = false
        @Published var glassButtonBar: Bool = false
        @Published var displayDelta: Bool = false
        @Published var maxIOB: Decimal = 0
        @Published var maxCOB: Decimal = 0
        @Published var autoisf = false
        @Published var displayExpiration = false
        @Published var displaySAGE = true
        @Published var sensorDays: Double = 10
        @Published var carbButton: Bool = true
        @Published var profileButton: Bool = true
        @Published var mealData = MealData()
        @Published var ai: Bool = false
        @Published var individual = Individual.default
        @Published var selectedMealInterval: DateFilter = .today

        // Chart data
        var data = ChartModel(
            suggestion: nil,
            glucose: [],
            rawGlucose: [],
            activity: [],
            cob: [],
            isManual: [],
            tempBasals: [],
            boluses: [],
            suspensions: [],
            announcement: [],
            loopEvents: [],
            loopGaps: [],
            loopEventsPlacement: .top,
            hours: 24,
            maxBasal: 4,
            autotunedBasalProfile: [],
            basalProfile: [],
            tempTargets: [],
            carbs: [],
            units: .mmolL,
            smooth: false,
            highGlucose: 200,
            lowGlucose: 60,
            displayXgridLines: true,
            displayYgridLines: true,
            thresholdLines: true,
            latestOverride: nil,
            overrideHistory: [],
            minimumSMB: 0,
            insulinDIA: 7,
            insulinPeak: 75,
            maxBolus: 0,
            maxBolusValue: 1,
            maxCarbsValue: 1,
            maxIOB: 0,
            useInsulinBars: true,
            screenHours: 6,
            fpus: true,
            fpuAmounts: false,
            showInsulinActivity: false,
            showCobChart: false,
            secondaryChartBackdrop: true,
            inRangeAreaFill: false,
            chartGlucosePeaks: false,
            insulinActivityGridLines: true,
            insulinActivityLabels: true,
            yGridLabels: true,
            showPredictionsLegend: true,
            hidePredictions: false,
            useCarbBars: false
        )

        override func subscribe() async {
            let fetchedSettings = await settingsManager.settings
            settings = fetchedSettings
            pumpSettings = await settingsManager.pumpSettings
            preferences = await settingsManager.preferences

            basalProfileUpdated(appCoordinator.basalProfile.value)
            autotuneUpdated(appCoordinator.autotune.value)

            pumpHistory = appCoordinator.pumpHistory.value.reversed()
            pumpStatus = appCoordinator.pumpStatus.value
            insulinConcentration = await coreDataStorage.insulinConcentration().concentration

            cgmSensorDays = appCoordinator.cgmStatus.value?.sensorDays

            tempTargetsUpdated(appCoordinator.tempTargets.value)

            await readFromSettings(fetchedSettings)
            readFromPreferences()
            readFromPumpSettings()

            setupBasals()
            setupBoluses()
            setupSuspensions()

            setupCarbs(appCoordinator.carbHistory.value)
            await setupAnnouncements()
            data.loopEvents = appCoordinator.loopEvents.value
            data.loopGaps = appCoordinator.loopGaps.value

            setupLoopStatsBackground()
            setupCob()
            setupMeals()

            data.suggestion = appCoordinator.suggested.value
            enactedSuggestion = appCoordinator.latestLoopOutcome.value?.enactedSuggestion

            carbsRequired = data.suggestion?.carbsReq

            setStatusTitle()
            refreshCurrentTempTarget()

            await setupOverrideHistory()
            await setupData()

            observeUI(appCoordinator.cgmStatus, map: { $0?.sensorDays }) { me, sensorDays in
                await me.cgmCensorDaysUpdated(sensorDays)
            }

            // refreshVersionNotice() runs from the view's onAppear, after the build-expiration check,
            // so on a cold launch the version alert is never flagged ahead of the expiration alert.
            // A check stored later (the loop path's daily slot) comes back through this subject.
            observeUI(appCoordinator.versionCheckStored, dropInitial: true) { me, _ in
                await me.versionCheckDidStore()
            }

            observeUI(
                appCoordinator.glucoseSmoothed,
                map: { $0.map { [$0.dateString.timeIntervalSince1970, Double($0.glucose)] } }
            ) { me, _ in
                await me.glucoseDidUpdate()
            }

            observeUI(appCoordinator.suggested) { me, suggestion in
                await me.suggestionDidUpdate(suggestion)
            }

            observeUI(appCoordinator.settings) { me, settings in
                await me.settingsUpdated(settings)
            }

            observeUI(appCoordinator.preferences) { me, preferences in
                await me.preferencesUpdated(preferences)
            }

            observeUI(appCoordinator.pumpSettings) { me, pumpSettings in
                await me.pumpSettingsUpdated(pumpSettings)
            }

            observeUI(appCoordinator.pumpHistory) { me, pumpHistory in
                await me.pumpHistoryDidUpdate(pumpHistory)
            }

            observeUI(appCoordinator.basalProfile) { me, basalProfile in
                me.basalProfileUpdated(basalProfile)
            }

            observeUI(appCoordinator.insulinActivity) { me, activity in
                me.data.activity = activity
            }

            observeUI(appCoordinator.autotune) { me, autotune in
                me.autotuneUpdated(autotune)
            }

            // not `==` (createdAt only): an edit in Nightscout keeps created_at and changes the duration
            observeUI(appCoordinator.tempTargets, isDuplicate: { TempTarget.identical($0, $1) }) { me, tempTargets in
                me.tempTargetsUpdated(tempTargets)
            }

            observeUI(appCoordinator.carbHistory) { me, carbHistory in
                await me.carbsUpdated(carbHistory)
            }

            observeUI(appCoordinator.loopEvents) { me, loopEvents in
                me.data.loopEvents = loopEvents
            }

            observeUI(appCoordinator.loopGaps) { me, loopGaps in
                me.data.loopGaps = loopGaps
            }

            observeUI(appCoordinator.latestLoopOutcome) { me, loopOutcome in
                guard let loopOutcome else { return }
                await me.loopCompleted(loopOutcome)
            }

            observeUI(appCoordinator.overridesChanged, dropInitial: true) { me, _ in
                await me.setupOverrideHistory()
            }

            subscribeSetting(\.hours, on: $hours) {
                let value = max(min($0, 24), 2)
                self.hours = value
                self.data.screenHours = value
            }

            observe(notification: UIApplication.didBecomeActiveNotification) { me in
                await me.refreshCurrentTempTarget()
            }

            observeUI(appCoordinator.pumpStatus) { me, pumpStatus in
                await me.pumpStatusUpdated(pumpStatus)
            }

            observeUI(appCoordinator.pumpInfo) { me, pumpInfo in
                await me.pumpInfoUpdated(pumpInfo)
            }

            $setupPump
                .sink { [weak self] show in
                    guard let self = self else { return }
                    guard show, let pumpInfo = appUIState.pumpInfo else {
                        self.router.mainSecondaryModalView.send(nil)
                        return
                    }
                    if pumpInfo.isOnboarded {
                        let view = PumpConfig.PumpSettingsView(
                            deviceManager: self.deviceManager,
                            completionDelegate: self,
                        ).asAny()
                        self.router.mainSecondaryModalView.send(view)
                    } else {
                        self.router.mainSecondaryModalView.send(nil)
                        self.showModal(for: .pumpConfig)
                    }
                }
                .store(in: lifetime)
        }

        private func settingsUpdated(_ settings: FreeAPSSettings) async {
            self.settings = settings
            await readFromSettings(settings)
            updateSensorDays()
            // TODO: are these needed here?
            await setupOverrideHistory()
            await setupData()
        }

        private func preferencesUpdated(_ preferences: Preferences) async {
            self.preferences = preferences
            readFromPreferences()
        }

        private func pumpSettingsUpdated(_ pumpSettings: PumpSettings) async {
            self.pumpSettings = pumpSettings
            readFromPumpSettings()
        }

        private func cgmCensorDaysUpdated(_ sensorDays: Double?) async {
            cgmSensorDays = sensorDays
            updateSensorDays()
        }

        private func pumpStatusUpdated(_ pumpStatus: PumpDisplayStatus?) async {
            if pumpStatus == nil {
                setupPump = false
            }
            // assigned before the await below, so that two updates in a row cannot land out of order
            self.pumpStatus = pumpStatus
            // no bus signal for a concentration change: re-read with every pump status
            insulinConcentration = await coreDataStorage.insulinConcentration().concentration
            updateBasalDisplay()
        }

        private func pumpInfoUpdated(_ pumpInfo: PumpDisplayInfo?) async {
            if pumpInfo == nil {
                setupPump = false
            }
        }

        private func updateSensorDays() {
            guard let settings else { return }
            // seconds: the CGM reports its lifetime in seconds, the setting is a number of days
            sensorDays = HomeCGMView.sensorLifetime(cgmLifetime: cgmSensorDays, settingsDays: settings.sensorDays)
        }

        func addCarbs() {
            showModal(for: .addCarbs(override: false, mode: .meal))
        }

        func runLoop() {
            provider.heartbeatNow()
        }

        func cancelBolus() {
            Task {
                await apsManager.cancelBolus()
            }
        }

        /// Asks the pump manager, not the published pump status: time-based pump managers (Omnipod, Minimed)
        /// don't report the end of a bolus, so the published status can stay "bolusing" until the next pump command.
        func pumpIsBolusing() -> Bool {
            deviceManager.currentPumpStatus()?.isBolusing ?? false
        }

        /// Recomputes the banner/alert from the stored version check. Called when Home comes up
        /// and when the app returns to the foreground; a check stored by the loop path arrives
        /// through `appCoordinator.versionCheckStored`, so nothing here runs on the loop path.
        ///
        /// A stored check older than 23 h is refreshed right away rather than waiting for the
        /// loop's slot; DatabaseManager.fetchVersion allows one attempt an hour, success or not.
        func refreshVersionNotice() {
            Task {
                let stored = await coreDataStorage.fetchVersion()
                applyVersionNotice(stored)
                if (stored?.date ?? .distantPast) < Date.now.subtractingTimeInterval(.hours(23)) {
                    // A new row, if the fetch succeeds, comes back through versionCheckStored.
                    await databaseManager.fetchVersion()
                }
            }
        }

        private func versionCheckDidStore() async {
            applyVersionNotice(await coreDataStorage.fetchVersion())
        }

        private func applyVersionNotice(_ stored: VNrSnapshot?) {
            let defaults = UserDefaults.standard
            guard let main = stored?.nr, !main.isEmpty else {
                newerVersion = nil
                showVersionBanner = false
                showVersionAlert = false
                return
            }
            let offered = Version(main: main, dev: stored?.dev ?? "")
                .offered(for: versionNumber, branch: Version.runningBranchName)
            newerVersion = offered
            showVersionBanner = offered != nil && defaults.string(forKey: IAPSconfig.versionBannerDismissed) != offered
            if let offered {
                if defaults.string(forKey: IAPSconfig.versionAlertShown) != offered {
                    showVersionAlert = true
                }
            } else {
                showVersionAlert = false
            }
        }

        func acknowledgeVersionAlert() {
            if let offered = newerVersion {
                UserDefaults.standard.set(offered, forKey: IAPSconfig.versionAlertShown)
            }
            showVersionAlert = false
        }

        func dismissVersionBanner() {
            if let offered = newerVersion {
                UserDefaults.standard.set(offered, forKey: IAPSconfig.versionBannerDismissed)
            }
            showVersionBanner = false
        }

        func cancelActiveOverride() {
            Task {
                await overrideManager.cancelActiveOverride()
                await setupOverrideHistory()
            }
        }

        func cancelTempTarget() {
            Task {
                await storage.cancelTempTarget()
            }
        }

        private func setupGlucose() async {
            let rawGlucose = provider.rawGlucose(hours: filteredHours)

            data.isManual = provider.manualGlucose(hours: filteredHours)
            // the chart draws the smoothed series + raw values on top
            data.glucose = provider.smoothedGlucose(hours: filteredHours)
            data.rawGlucose = rawGlucose
            readings = await coreDataStorage.fetchGlucose(interval: DateFilter.today.startDate)

            recentGlucose = rawGlucose.last
            if rawGlucose.count >= 2 {
                glucoseDelta = rawGlucose[rawGlucose.count - 1].glucose - rawGlucose[rawGlucose.count - 2].glucose
            } else {
                glucoseDelta = nil
            }
        }

        private func setupBasals() {
            data.tempBasals = pumpHistory.filter {
                $0.type == .tempBasal || $0.type == .tempBasalDuration
            }
            historyTempBasal = Self.runningTempBasal(in: data.tempBasals, at: Date())
            updateBasalDisplay()
        }

        /// the temp basal the pump history ends with, while it still runs at `date`
        private static func runningTempBasal(in tempBasals: [PumpHistoryEvent], at date: Date) -> TempBasalDisplay? {
            let lastTempBasal = Array(tempBasals.suffix(2))
            guard lastTempBasal.count == 2,
                  let lastRate = lastTempBasal[0].rate,
                  let lastDuration = lastTempBasal[1].durationMin
            else { return nil }
            let lastDate = lastTempBasal[0].timestamp
            let endDate = lastDate.addingTimeInterval(.minutes(lastDuration))
            guard date < endDate else { return nil }
            return TempBasalDisplay(rate: lastRate, startDate: lastDate, endDate: endDate)
        }

        /// The info panel's temp basal and "Pump suspended" are the pump manager's own state once it has reported one:
        /// the pump history arrives later and goes stale. The history's values stand in until the first status.
        private func updateBasalDisplay() {
            if let pumpStatus {
                // device units -> insulin units; the history's rate below is already converted
                let tempBasal = pumpStatus.tempBasal?.adjustedForConcentration(insulinConcentration)
                tempRate = tempBasal?.rate
                tempRateEndDate = tempBasal?.endDate
                pumpSuspended = pumpStatus.isSuspended
            } else {
                tempRate = historyTempBasal?.rate
                tempRateEndDate = historyTempBasal?.endDate
                pumpSuspended = historyPumpSuspended
            }
        }

        /// the basal profile's rate at `date`, nil while there is no profile
        func scheduledBasalRate(at date: Date) -> Decimal? {
            data.basalProfile.scheduledRate(at: date)
        }

        private func setupBoluses() {
            data.boluses = pumpHistory.filter {
                $0.type == .bolus
            }
            data.maxBolusValue = data.boluses.compactMap(\.amount).max() ?? 1
        }

        private func setupSuspensions() {
            data.suspensions = pumpHistory.filter {
                $0.type == .pumpSuspend || $0.type == .pumpResume
            }

            let last = data.suspensions.last
            let tbr = data.tempBasals.first { $0.timestamp > (last?.timestamp ?? .distantPast) }

            historyPumpSuspended = tbr == nil && last?.type == .pumpSuspend
            updateBasalDisplay()
        }

        private func setupCob() {
            data.cob = iobData
        }

        private func readFromPumpSettings() {
            data.maxBasal = pumpSettings.maxBasal
            data.maxBolus = pumpSettings.maxBolus
            data.insulinDIA = pumpSettings.insulinActionCurve
        }

        private func setupCarbs(_ carbHistory: [CarbsEntry]) {
            data.carbs = carbHistory.filter { $0.carbs > 0 }
            data.maxCarbsValue = data.carbs.compactMap(\.carbs).max() ?? 1
        }

        private func setupOverrideHistory() async {
            overrideHistory = await provider.overrideHistory()
            let latestOverride = await overrideStorage.fetchCurrentActiveOverride()
            self.latestOverride = latestOverride
            data.latestOverride = latestOverride
            data.overrideHistory = overrideHistory

            if let latestOverride {
                if latestOverride.isPreset {
                    // a nameless preset counts as not found (mimics the old `name != ""` fetch predicate)
                    let preset = await overrideStorage.fetchOverridePreset(id: latestOverride.id)
                    overridePreset = (preset?.name?.isEmpty ?? true) ? nil : preset
                } else {
                    overridePreset = nil
                }
                overrideAutoISF = latestOverride.overrideAutoISF ? latestOverride.aisf?.autoisf : nil
            } else {
                overridePreset = nil
                overrideAutoISF = nil
            }

            if let latestOverride, latestOverride.succeedingStart != nil, let id = latestOverride.succeeding {
                succeedingPreset = await overrideStorage.fetchOverridePreset(id: id)
            } else {
                succeedingPreset = nil
            }
            data.succeedingOverride = succeedingPreset
        }

        private func setupLoopStatsBackground() {
            Task {
                let todayStart = DateFilter.today.startDate
                let todayStartDate = DateFilter.today.startDate as Date
                let allowOneMinuteLoop = appCoordinator.settings.value.allowOneMinuteLoop
                let glucoseRaw = appCoordinator.glucoseRaw.value
                let glucoseFrequencyFiltered = appCoordinator.glucoseFrequencyFiltered.value
                let readings = appCoordinator.glucoseRaw.value.count { $0.dateString >= todayStartDate }
                let loopStats = await self.coreDataStorage.fetchLoopStats(interval: todayStart)

                let result = await Task.detached {
                    let expectedLoops = allowOneMinuteLoop ?
                        glucoseRaw.count { $0.dateString >= todayStartDate } :
                        glucoseFrequencyFiltered.count { $0.dateString >= todayStartDate }

                    let loops = loopStats.count { $0.loopStatus == "Success" }
                    let percentage = expectedLoops == 0 ? 0.0 : min(Double(loops) / Double(expectedLoops) * 100, 100)

                    let loopStarts = loopStats
                        .compactMap(\.start)
                        .sorted()

                    let intervals = zip(loopStarts, loopStarts.dropFirst()).map { previous, next in
                        next.timeIntervalSince(previous) / 60
                    }

                    let averageInterval = intervals.isEmpty
                        ? nil
                        : intervals.reduce(0, +) / Double(intervals.count)

                    return (
                        loops: loops,
                        readings: readings,
                        percentage: percentage,
                        averageInterval: averageInterval
                            .map { $0.formatted(.number.grouping(.never).rounded().precision(.fractionLength(1))) + " min" } ??
                            "-"
                    )
                }.value
                self.loopStatistics = result
            }
        }

        private func setupAnnouncements() async {
            data.announcement = await provider.announcement(filteredHours)
        }

        private static let dateFormatter = {
            let dateFormatter = DateFormatter()
            dateFormatter.timeStyle = .short
            return dateFormatter
        }()

        private func setStatusTitle() {
            guard let suggestion = data.suggestion else {
                statusTitle = NSLocalizedString("No suggestion", comment: "Status title when there is no suggestion")
                return
            }

            if closedLoop,
               let enactedSuggestion,
               let timestamp = enactedSuggestion.timestamp,
               enactedSuggestion.deliverAt == suggestion.deliverAt, enactedSuggestion.recieved == true
            {
                statusTitle = NSLocalizedString("Enacted at", comment: "Headline in enacted pop up") + " " + Self.dateFormatter
                    .string(from: timestamp)
            } else if let suggestedDate = suggestion.deliverAt {
                statusTitle = NSLocalizedString("Suggested at", comment: "Headline in suggested pop up") + " " + Self
                    .dateFormatter
                    .string(from: suggestedDate)
            } else {
                statusTitle = "Suggested"
            }

            eventualBG = suggestion.eventualBG
        }

        private var tempTargetBoundaryTask: Task<Void, Never>?

        func refreshCurrentTempTarget() {
            updateCurrentTempTarget(appCoordinator.tempTargets.value)
        }

        /// update the active temp target
        /// schedule an update on temp target activation/expiry
        /// `tempTargets`: newest->oldest (as published by the temp targets storage)
        private func updateCurrentTempTarget(_ tempTargets: [TempTarget]) {
            tempTargetBoundaryTask?.cancel()
            tempTargetBoundaryTask = nil

            let now = Date()
            let newest = tempTargets.first
            let current = newest.flatMap { $0.isActive(at: now) ? $0 : nil }
            // the header shows the end time: a changed duration must reach it, `!=` compares only createdAt
            if !TempTarget.identical(tempTarget, current) {
                tempTarget = current
            }

            guard let newest, newest.duration != 0 else { return }
            let boundary = now < newest.createdAt ? newest.createdAt : newest.endDate
            guard boundary > now else { return }

            tempTargetBoundaryTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(boundary.timeIntervalSinceNow))
                guard !Task.isCancelled else { return }
                self?.refreshCurrentTempTarget()
            }
        }

        private func setupData() async {
            if let data = await provider.reasons() {
                iobData = data
                showIOBChart = data.isNotEmpty
                showCOBChart = data.contains { $0.cob > 0 }
                insulinStatistics = await makeInsulinStatistics(reasons: data)
            }
        }

        private func makeInsulinStatistics(reasons: [IOBData]) async -> InsulinStatistics {
            let minutesWithNegativeIOB = reasons.filter { $0.iob < 0 }.count * 5

            let tdds = await coreDataStorage.fetchTDD(interval: DateFilter.tenDays.startDate)

            // Time-adjusted average daily TDD over the last ten days. The walk is shared with the dynamic-variables path; this one is post-loop.
            let actualAverage = tdds.averageDailyTDD

            let latestTDD = (tdds.first?.tdd ?? 0) as Decimal
            let yesterdayTDD = (tdds.first(where: {
                ($0.timestamp ?? .distantFuture) <= Date().subtractingTimeInterval(.hours(24))
            })?.tdd ?? 0) as Decimal

            let todayStart = DateFilter.today.startDate as Date
            let oneDayAgo = tdds.last(where: { ($0.timestamp ?? .distantPast) >= todayStart })
            let tdd2DaysAgo = (tdds.first(where: {
                ($0.timestamp ?? .distantFuture) <= (oneDayAgo?.timestamp ?? .distantPast)
                    .subtractingTimeInterval(.hours(24))
            })?.tdd ?? 0) as Decimal
            let tdd3DaysAgo = (tdds.first(where: {
                ($0.timestamp ?? .distantFuture) <= (oneDayAgo?.timestamp ?? .distantPast)
                    .subtractingTimeInterval(.days(2))
            })?.tdd ?? 0) as Decimal

            return InsulinStatistics(
                minutesWithNegativeIOB: minutesWithNegativeIOB,
                tddChange: latestTDD - yesterdayTDD,
                tddAverage: latestTDD - actualAverage,
                tddYesterday: (oneDayAgo?.tdd ?? 0) as Decimal,
                tdd2DaysAgo: tdd2DaysAgo,
                tdd3DaysAgo: tdd3DaysAgo,
                tddActualAverage: actualAverage
            )
        }

        func setupMeals() {
            Task {
                print("Meal Flow: update mealData")

                let meals = await provider.fetchedMeals(selectedMealInterval.startDate)

                mealData = MealData(
                    carbs: sum(\.carbs, in: meals),
                    fat: sum(\.fat, in: meals),
                    protein: sum(\.protein, in: meals),
                    fiber: sum(\.fiber, in: meals),
                    kcal: 0,
                    servings: meals.count,
                    micronutrients: microCount(meals),
                    intervalDays: DateFilter.interval(meals)
                )

                mealData.kcal =
                    4 * (mealData.carbs + mealData.protein) +
                    9 * mealData.fat

                debugPrintMealData()
            }
        }

        private func sum(
            _ keyPath: KeyPath<MealsSnapshot, Decimal?>,
            in meals: [MealsSnapshot]
        ) -> Decimal {
            meals
                .compactMap { $0[keyPath: keyPath] as Decimal? }
                .reduce(0, +)
        }

        private func microCount(_ meals: [MealsSnapshot]) -> [MicroNutrient: Decimal] {
            meals.reduce(into: [:]) { result, meal in
                for (nutrient, amount) in meal.micronutrientTotals {
                    result[nutrient, default: 0] += amount
                }
            }
        }

        private func debugPrintMealData() {
            print("Meal Flow Carbs: \(mealData.carbs)")
            print("Meal Flow Protein: \(mealData.protein)")
            print("Meal Flow Fat: \(mealData.fat)")

            for item in mealData.micronutrients {
                print(
                    "Meal Flow Micro \(item.key.rawValue) \(item.value)"
                )
            }
        }

        func openCGM() {
            if let cgmInfo = appUIState.cgmInfo {
                if let url = cgmInfo.appURL {
                    // if app url is provided (nightscout, xDrip) - open it
                    UIApplication.shared.open(url, options: [:], completionHandler: nil)
                } else if !cgmInfo.pumpIsCgm {
                    let view = CGM.CGMSettingsView(
                        deviceManager: deviceManager,
                        completionDelegate: self
                    ).asAny()
                    router.mainSecondaryModalView.send(view)
                }
            }
        }

        func infoPanelTTPercentage(_ hbt_: Double, _ target: Decimal) -> Decimal {
            guard hbt_ != 0 || target != 0 else {
                return 0
            }
            let c = Decimal(hbt_ - 100)
            let ratio = min(c / (target + c - 100), maxValue)
            return (ratio * 100)
        }
    }
}

extension Home.StateModel {
    private func glucoseDidUpdate() async {
        await setupGlucose()
        setupLoopStatsBackground()
    }

    private func suggestionDidUpdate(_ suggestion: Suggestion?) async {
        data.suggestion = suggestion
        carbsRequired = suggestion?.carbsReq
        setStatusTitle()
        await setupOverrideHistory()
        setupLoopStatsBackground()
        await setupData()
        setupCob()
    }

    private func readFromSettings(_ settings: FreeAPSSettings) async {
        data.smooth = settings.glucoseSmoothing.isEnabled

        data.lowGlucose = settings.low
        data.highGlucose = settings.high
        overrideUnit = settings.overrideHbA1cUnit
        data.displayXgridLines = settings.xGridLines
        data.displayYgridLines = settings.yGridLines
        data.thresholdLines = settings.rulerMarks
        data.showInsulinActivity = settings.showInsulinActivity
        data.showCobChart = settings.showCobChart
        data.secondaryChartBackdrop = settings.secondaryChartBackdrop
        data.inRangeAreaFill = settings.inRangeAreaFill
        data.chartGlucosePeaks = settings.chartGlucosePeaks
        data.insulinActivityGridLines = settings.insulinActivityGridLines
        data.insulinActivityLabels = settings.insulinActivityLabels
        data.yGridLabels = settings.yGridLabels
        data.showPredictionsLegend = settings.showPredictionsLegend
        data.loopEventsPlacement = settings.loopEventsPlacement
        useTargetButton = settings.useTargetButton

        alwaysUseColors = settings.alwaysUseColors
        useCalc = settings.useCalc
        data.minimumSMB = settings.minimumSMB
        data.useInsulinBars = settings.useInsulinBars
        data.fpus = settings.fpus
        data.fpuAmounts = settings.fpuAmounts
        data.hidePredictions = settings.hidePredictions
        data.useCarbBars = settings.useCarbBars
        skipGlucoseChart = settings.skipGlucoseChart
        dontHideButtons = settings.dontHideButtons
        glassButtonBar = settings.glassButtonBar
        displayDelta = settings.displayDelta
        autoisf = settings.autoisfEffective
        hours = max(min(settings.hours, 24), 2)
        data.screenHours = hours
        displayExpiration = settings.displayExpiration
        displaySAGE = settings.displaySAGE
        ai = settings.ai
        individual.sex = Sex.savedSettings(settings.sexSetting)
        individual.age = Int((settings.birthDate.timeIntervalSinceNow.hours / (365 * 24)).rounded(.towardZero))

        allowManualTemp = !settings.closedLoop
        uploadStats = settings.uploadStats
        closedLoop = settings.closedLoop
        data.units = settings.units
        animatedBackground = settings.animatedBackground

        carbButton = settings.carbButton
        profileButton = settings.profileButton

        await setupGlucose()
    }

    private func readFromPreferences() {
        maxValue = preferences.autosensMax
        maxIOB = preferences.maxIOB
        maxCOB = preferences.maxCOB
        data.maxIOB = preferences.maxIOB
        data.insulinPeak = preferences.useCustomPeakTime ? preferences.insulinPeakTime :
            (preferences.curve == .ultraRapid ? 55 : 75)
    }

    private func pumpHistoryDidUpdate(_ pumpHistory: [PumpHistoryEvent]) async {
        self.pumpHistory = pumpHistory.reversed() // pump history is expected to be reversed, oldest -> newest
        setupBasals()
        setupBoluses()
        setupSuspensions()
        await setupAnnouncements()
    }

    private func basalProfileUpdated(_ basalProfile: [BasalProfileEntry]) {
        data.basalProfile = basalProfile
        data.autotunedBasalProfile = appCoordinator.autotune.value?.basalProfile ?? basalProfile
    }

    private func autotuneUpdated(_ autotune: Profile?) {
        data.autotunedBasalProfile = autotune?.basalProfile ?? appCoordinator.basalProfile.value
    }

    private func tempTargetsUpdated(_ tempTargets: [TempTarget]) {
        let now = Date()

        // the chart expects oldest -> newest
        data.tempTargets = tempTargets.reversed().filter {
            $0.createdAt.addingTimeInterval(.hours(hours)) > now
        }
        updateCurrentTempTarget(tempTargets)
    }

    private func carbsUpdated(_ carbsHistory: [CarbsEntry]) async {
        setupCarbs(carbsHistory)
        await setupAnnouncements()
        setupMeals()
    }

    private func loopCompleted(_ loopOutcome: LoopOutcome) async {
        enactedSuggestion = loopOutcome.enactedSuggestion
        setStatusTitle()
        await setupOverrideHistory()
        setupLoopStatsBackground()
        await setupData()
    }
}

extension Home.StateModel: CompletionDelegate {
    func completionNotifyingDidComplete(_: CompletionNotifying) {
        setupPump = false
    }
}
