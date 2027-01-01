import Combine
import CoreData
import LibreTransmitter
import LoopKit
import LoopKitUI
import SwiftDate
import SwiftUI

extension Home {
    final class StateModel: BaseStateModel<Provider> {
        @Injected() var broadcaster: Broadcaster!
        @Injected() var appCoordinator: AppCoordinator!
        @Injected() var deviceDataManager: DeviceDataManager!
        @Injected() var apsManager: APSManager!
        @Injected() var nightscoutManager: NightscoutManager!
        @Injected() var storage: TempTargetsStorage!
        @Injected() var keychain: Keychain!
        let coredataContext = CoreDataStack.shared.persistentContainer.viewContext
        private let timer = DispatchTimer(timeInterval: 5)
        private(set) var filteredHours = 24

        @Published var dynamicVariables: DynamicVariables?
        @Published var uploadStats = false
        @Published var enactedSuggestion: Suggestion?
        @Published var recentGlucose: BloodGlucose?
        @Published var glucoseDelta: Int?
        @Published var overrideUnit: Bool = false
        @Published var closedLoop = false
        @Published var pumpSuspended = false
        @Published var isLooping = false
        @Published var statusTitle = ""
        @Published var lastLoopDate: Date = .distantPast
        @Published var tempRate: Decimal?
        @Published var battery: Battery?
        @Published var reservoir: Decimal?
        @Published var pumpName = ""
        @Published var pumpExpiresAtDate: Date?
        @Published var tempTarget: TempTarget?
        @Published var setupPump = false
        @Published var errorMessage: String? = nil
        @Published var errorDate: Date? = nil
        @Published var bolusProgress: Decimal?
        /// A published release newer than this build (from the daily version check), if any.
        @Published var newerVersion: String?
        @Published var showVersionBanner = false
        @Published var showVersionAlert = false
        let versionNumber = Bundle.main.releaseVersionNumber ?? ""
        @Published var bolusAmount: Decimal?
        @Published var eventualBG: Int?
        @Published var carbsRequired: Decimal?
        @Published var allowManualTemp = false
        @Published var pumpDisplayState: PumpDisplayState?
        @Published var alarm: GlucoseAlarm?
        @Published var animatedBackground = false
        @Published var manualTempBasal = false
        @Published var maxValue: Decimal = 1.2
        @Published var timeZone: TimeZone?
        @Published var totalBolus: Decimal = 0
        @Published var isStatusPopupPresented: Bool = false
        @Published var readings: [Readings] = []
        @Published var loopStatistics: (Int, Int, Double, String) = (0, 0, 0, "")
        @Published var standing: Bool = false
        @Published var preview: Bool = true
        @Published var useTargetButton: Bool = false
        @Published var overrideHistory: [OverrideHistory] = []
        @Published var alwaysUseColors: Bool = false
        @Published var useCalc: Bool = true
        @Published var hours: Int = 6
        @Published var iobData: [IOBData] = []
        @Published var carbData: Decimal = 0
        @Published var iobs: Decimal = 0
        @Published var neg: Int = 0
        @Published var tddChange: Decimal = 0
        @Published var tddAverage: Decimal = 0
        @Published var tddYesterday: Decimal = 0
        @Published var tdd2DaysAgo: Decimal = 0
        @Published var tdd3DaysAgo: Decimal = 0
        @Published var tddActualAverage: Decimal = 0
        @Published var skipGlucoseChart: Bool = false
        @Published var dontHideButtons: Bool = false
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
        /// The pod-change sheet and the request it is showing.
        @Published var showPodChangeSheet = false
        @Published private(set) var podChangeRequest: PodChangeRequest?

        // Chart data
        var data = ChartModel(
            suggestion: nil,
            glucose: [],
            activity: [],
            cob: [],
            isManual: [],
            tempBasals: [],
            boluses: [],
            suspensions: [],
            announcement: [],
            hours: 24,
            maxBasal: 4,
            autotunedBasalProfile: [],
            basalProfile: [],
            tempTargets: [],
            carbs: [],
            timerDate: Date(),
            units: .mmolL,
            smooth: false,
            highGlucose: 200,
            lowGlucose: 60,
            displayXgridLines: true,
            displayYgridLines: true,
            thresholdLines: true,
            latestOverride: nil,
            consecutiveOverride: nil,
            overrideHistory: [],
            minimumSMB: 0,
            insulinDIA: 7,
            insulinPeak: 75,
            maxBolus: 0,
            maxBolusValue: 1,
            maxCarbsValue: 1,
            maxIOB: 0,
            maxCOB: 1,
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
            iob: nil,
            hidePredictions: false,
            useCarbBars: false
        )

        func startTimer() {
            timer.resume()
        }

        func stopTimer() {
            timer.suspend()
        }

        /// Compare the stored version check against this build; a stale check is refreshed
        /// right away rather than waiting for the loop's daily slot.
        /// Recomputes the banner/alert from the stored version check. Called when Home comes
        /// up, when the app returns to the foreground and whenever a new check is stored (the
        /// view observes the VNr table), so it does not depend on a loop being enacted.
        ///
        /// A stored check older than 23 h is refreshed right away rather than waiting for the
        /// loop's slot; fetchVersion itself allows one attempt an hour, success or not.
        func refreshVersionNotice() {
            let defaults = UserDefaults.standard
            let stored = CoreDataStorage().fetchVNr()
            if (stored?.date ?? .distantPast) < Date.now.addingTimeInterval(-23.hours.timeInterval) {
                nightscoutManager.fetchVersion()
            }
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
            presentPodChangeSheetIfDue()
        }

        // MARK: - Pod change sheet

        var lastPodSite: PodSite? { deviceDataManager.lastPodSite }

        /// Shows the pod-change sheet for a pending request once nothing else is presented: the driver's
        /// pairing UI lives in Main's modal sheets (Settings → Pump, or the pump sheet from Home), and
        /// SwiftUI cannot present a second sheet over them. Re-checked when a request arrives, when those
        /// sheets close, when Home appears and when the app becomes active - no polling.
        func presentPodChangeSheetIfDue() {
            guard !showPodChangeSheet, let request = deviceDataManager.podChangeRequest.value else { return }
            guard settingsManager.settings.askPodSite, !request.isExpired(at: Date()) else {
                deviceDataManager.resolvePodChangeRequest(site: nil, reason: nil)
                return
            }
            let defaults = UserDefaults.standard
            // The driver reports the replacement when pairing starts. Ask only once the new pod is running,
            // so an abandoned pairing does not ask about a pod that is not there (the request then expires).
            guard deviceDataManager.pumpManager.flatMap({ KnownPlugins.pumpActivationDate($0) }) != nil,
                  router.mainModalScreen.value == nil,
                  router.mainSecondaryModalView.value == nil,
                  !showVersionAlert,
                  defaults.bool(forKey: IAPSconfig.hasSeenWelcome),
                  defaults.bool(forKey: IAPSconfig.hasSeenSharingSetup),
                  !defaults.bool(forKey: IAPSconfig.showUpgradeNotice)
            else { return }
            podChangeRequest = request
            showPodChangeSheet = true
        }

        func savePodChange(site: PodSite?, reason: PodEarlyRemovalReason?) {
            deviceDataManager.resolvePodChangeRequest(site: site, reason: reason)
            // `podChangeRequest` is cleared in `podChangeSheetDismissed`, so the sheet keeps its layout while it slides away.
            showPodChangeSheet = false
        }

        func skipPodChange() {
            deviceDataManager.resolvePodChangeRequest(site: nil, reason: nil)
            // `podChangeRequest` is cleared in `podChangeSheetDismissed`, so the sheet keeps its layout while it slides away.
            showPodChangeSheet = false
        }

        /// Swiping the sheet away counts as Skip. After Save / Skip the request is already resolved.
        func podChangeSheetDismissed() {
            if let shown = podChangeRequest, deviceDataManager.podChangeRequest.value == shown {
                deviceDataManager.resolvePodChangeRequest(site: nil, reason: nil)
            }
            podChangeRequest = nil
        }

        func dismissVersionBanner() {
            if let offered = newerVersion {
                UserDefaults.standard.set(offered, forKey: IAPSconfig.versionBannerDismissed)
            }
            showVersionBanner = false
        }

        override func subscribe() {
            setupGlucose()
            setupBasals()
            setupBoluses()
            setupActivity()
            setupSuspensions()
            setupPumpSettings()
            setupBasalProfile()
            setupTempTargets()
            setupCarbs()
            setupBattery()
            setupReservoir()
            setupAnnouncements()
            setupCurrentPumpTimezone()
            setupOverrideHistory()
            setupLoopStats()
            setupData()
            setupCob()
            setupMeals()

            data.suggestion = provider.suggestion
            dynamicVariables = provider.dynamicVariables
            overrideHistory = provider.overrideHistory()
            uploadStats = settingsManager.settings.uploadStats
            enactedSuggestion = provider.enactedSuggestion
            data.units = settingsManager.settings.units
            allowManualTemp = !settingsManager.settings.closedLoop
            closedLoop = settingsManager.settings.closedLoop
            lastLoopDate = apsManager.lastLoopDate
            carbsRequired = data.suggestion?.carbsReq
            alarm = provider.glucoseStorage.alarm
            manualTempBasal = apsManager.isManualTempBasal
            setStatusTitle()
            setupCurrentTempTarget()
            // refreshVersionNotice() runs from the view's onAppear, after the build-expiration check,
            // so on a cold launch the version alert is never flagged ahead of the expiration alert.
            data.smooth = settingsManager.settings.smoothGlucose
            maxValue = settingsManager.preferences.autosensMax
            data.lowGlucose = settingsManager.settings.low
            data.highGlucose = settingsManager.settings.high
            overrideUnit = settingsManager.settings.overrideHbA1cUnit
            data.displayXgridLines = settingsManager.settings.xGridLines
            data.displayYgridLines = settingsManager.settings.yGridLines
            data.thresholdLines = settingsManager.settings.rulerMarks
            data.showInsulinActivity = settingsManager.settings.showInsulinActivity
            data.showCobChart = settingsManager.settings.showCobChart
            data.secondaryChartBackdrop = settingsManager.settings.secondaryChartBackdrop
            data.inRangeAreaFill = settingsManager.settings.inRangeAreaFill
            data.chartGlucosePeaks = settingsManager.settings.chartGlucosePeaks
            data.insulinActivityGridLines = settingsManager.settings.insulinActivityGridLines
            data.insulinActivityLabels = settingsManager.settings.insulinActivityLabels
            data.yGridLabels = settingsManager.settings.yGridLabels
            data.showPredictionsLegend = settingsManager.settings.showPredictionsLegend
            useTargetButton = settingsManager.settings.useTargetButton
            data.screenHours = settingsManager.settings.hours
            alwaysUseColors = settingsManager.settings.alwaysUseColors
            useCalc = settingsManager.settings.useCalc
            data.minimumSMB = settingsManager.settings.minimumSMB
            data.insulinDIA = settingsManager.pumpSettings.insulinActionCurve
            data.insulinPeak = settingsManager.preferences.useCustomPeakTime ? settingsManager.preferences.insulinPeakTime :
                (settingsManager.preferences.curve == .ultraRapid ? 55 : 75)

            data.maxBolus = settingsManager.pumpSettings.maxBolus
            data.maxIOB = settingsManager.preferences.maxIOB
            data.maxCOB = settingsManager.preferences.maxCOB
            data.useInsulinBars = settingsManager.settings.useInsulinBars
            data.fpus = settingsManager.settings.fpus
            data.fpuAmounts = settingsManager.settings.fpuAmounts
            data.hidePredictions = settingsManager.settings.hidePredictions
            data.useCarbBars = settingsManager.settings.useCarbBars
            skipGlucoseChart = settingsManager.settings.skipGlucoseChart
            dontHideButtons = settingsManager.settings.dontHideButtons
            displayDelta = settingsManager.settings.displayDelta
            maxIOB = settingsManager.preferences.maxIOB
            maxCOB = settingsManager.preferences.maxCOB
            autoisf = settingsManager.settings.autoisfEffective
            hours = settingsManager.settings.hours
            displayExpiration = settingsManager.settings.displayExpiration
            displaySAGE = settingsManager.settings.displaySAGE
            ai = settingsManager.settings.ai
            individual.sex = Sex.savedSettings(settingsManager.settings.sexSetting)
            individual
                .age = Int((settingsManager.settings.birthDate.timeIntervalSinceNow.hours / (365 * 24)).rounded(.towardZero))

            updateSensorDays()

            appCoordinator.$sensorDays
                .receive(on: DispatchQueue.main)
                .sink { _ in self.updateSensorDays() }
                .store(in: &lifetime)

            carbButton = settingsManager.settings.carbButton
            profileButton = settingsManager.settings.profileButton

            broadcaster.register(GlucoseObserver.self, observer: self)
            broadcaster.register(SuggestionObserver.self, observer: self)
            broadcaster.register(SettingsObserver.self, observer: self)
            broadcaster.register(PumpHistoryObserver.self, observer: self)
            broadcaster.register(PumpSettingsObserver.self, observer: self)
            broadcaster.register(BasalProfileObserver.self, observer: self)
            broadcaster.register(TempTargetsObserver.self, observer: self)
            broadcaster.register(CarbsObserver.self, observer: self)
            broadcaster.register(EnactedSuggestionObserver.self, observer: self)
            broadcaster.register(PumpBatteryObserver.self, observer: self)
            broadcaster.register(PumpReservoirObserver.self, observer: self)
            broadcaster.register(PumpTimeZoneObserver.self, observer: self)
            animatedBackground = settingsManager.settings.animatedBackground

            subscribeSetting(
                \.hours,
                on: $hours,
                initial: {
                    let value = max(min($0, 24), 2)
                    hours = value
                },
                map: { $0 }
            )

            timer.eventHandler = {
                DispatchQueue.main.async { [weak self] in
                    self?.data.timerDate = Date()
                    self?.setupCurrentTempTarget()
                }
            }

            appCoordinator.isLooping
                .receive(on: DispatchQueue.main)
                .weakAssign(to: \.isLooping, on: self)
                .store(in: &lifetime)

            apsManager.lastLoopDateSubject
                .receive(on: DispatchQueue.main)
                .weakAssign(to: \.lastLoopDate, on: self)
                .store(in: &lifetime)

            apsManager.pumpName
                .receive(on: DispatchQueue.main)
                .weakAssign(to: \.pumpName, on: self)
                .store(in: &lifetime)

            apsManager.pumpExpiresAtDate
                .receive(on: DispatchQueue.main)
                .weakAssign(to: \.pumpExpiresAtDate, on: self)
                .store(in: &lifetime)

            apsManager.lastError
                .receive(on: DispatchQueue.main)
                .map { [weak self] error in
                    self?.errorDate = error == nil ? nil : Date()
                    /* if let error = error,
                        !error.localizedDescription.contains(NSLocalizedString("Pump is Busy.", comment: "Pump Error"))
                     {
                         info(.default, error.localizedDescription)
                     } */
                    return error?.localizedDescription
                }
                .weakAssign(to: \.errorMessage, on: self)
                .store(in: &lifetime)

            apsManager.bolusProgress
                .receive(on: DispatchQueue.main)
                .weakAssign(to: \.bolusProgress, on: self)
                .store(in: &lifetime)

            apsManager.bolusAmount
                .receive(on: DispatchQueue.main)
                .weakAssign(to: \.bolusAmount, on: self)
                .store(in: &lifetime)

            apsManager.pumpDisplayState
                .receive(on: DispatchQueue.main)
                .sink { [weak self] state in
                    guard let self = self else { return }
                    self.pumpDisplayState = state
                    if state == nil {
                        self.reservoir = nil
                        self.battery = nil
                        self.pumpName = ""
                        self.pumpExpiresAtDate = nil
                        self.setupPump = false
                    } else {
                        self.setupBattery()
                        self.setupReservoir()
                    }
                }
                .store(in: &lifetime)

            // The 1 s debounce lets a closing pump sheet finish its dismissal before ours is presented.
            Publishers.CombineLatest3(
                deviceDataManager.podChangeRequest,
                router.mainModalScreen.map { $0 != nil },
                router.mainSecondaryModalView.map { $0 != nil }
            )
            .receive(on: DispatchQueue.main)
            .debounce(for: .seconds(1), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.presentPodChangeSheetIfDue()
            }
            .store(in: &lifetime)

            $setupPump
                .sink { [weak self] show in
                    guard let self = self else { return }
                    if show, let pumpManager = self.provider.deviceManager.pumpManager
                    {
                        if pumpManager.isOnboarded {
                            let view = PumpConfig.PumpSettingsView(
                                pumpManager: pumpManager,
                                deviceManager: self.provider.deviceManager,
                                completionDelegate: self,
                            ).asAny()
                            self.router.mainSecondaryModalView.send(view)
                        } else {
                            self.router.mainSecondaryModalView.send(nil)
                            showModal(for: .pumpConfig)
                        }
                    } else {
                        self.router.mainSecondaryModalView.send(nil)
                    }
                }
                .store(in: &lifetime)
        }

        private func updateSensorDays() {
            sensorDays = appCoordinator.sensorDays ?? settingsManager.settings.sensorDays
        }

        func addCarbs() {
            showModal(for: .addCarbs(editMode: false, override: false, mode: .meal))
        }

        func runLoop() {
            provider.heartbeatNow()
        }

        func cancelBolus() {
            apsManager.cancelBolus()
        }

        func cancelProfile() {
            let os = OverrideStorage()
            // Is there a saved Override?
            if let activeOveride = os.fetchLatestOverride().first {
                let presetName = os.isPresetName()
                // Is the Override a Preset?
                if let preset = presetName {
                    if let duration = os.cancelProfile().duration {
                        // Update in Nightscout
                        nightscoutManager.editOverride(preset, duration, activeOveride.date ?? Date.now)
                    }
                } else if activeOveride.isPreset { // Because hard coded Hypo treatment isn't actually a preset
                    if let duration = os.cancelProfile().duration {
                        nightscoutManager.editOverride("📉", duration, activeOveride.date ?? Date.now)
                    }
                } else {
                    let nsString = activeOveride.percentage.formatted() != "100" ? activeOveride.percentage
                        .formatted() + " %" : "Custom"
                    if let duration = os.cancelProfile().duration {
                        nightscoutManager.editOverride(nsString, duration, activeOveride.date ?? Date.now)
                    }
                }
            }
            setupOverrideHistory()
        }

        func cancelTempTarget() {
            storage.storeTempTargets([TempTarget.cancel(at: Date())])
            coredataContext.performAndWait {
                let saveToCoreData = TempTargets(context: self.coredataContext)
                saveToCoreData.active = false
                saveToCoreData.date = Date()
                try? self.coredataContext.save()

                let setHBT = TempTargetsSlider(context: self.coredataContext)
                setHBT.enabled = false
                setHBT.date = Date()
                try? self.coredataContext.save()
            }
        }

        private func setupGlucose() {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.data.isManual = self.provider.manualGlucose(hours: self.filteredHours)
                self.data.glucose = self.provider.filteredGlucose(hours: self.filteredHours)
                self.readings = CoreDataStorage().fetchGlucose(interval: DateFilter.today.startDate)
                self.recentGlucose = self.data.glucose.last
                if self.data.glucose.count >= 2 {
                    self.glucoseDelta =
                        NSDecimalNumber(
                            decimal:
                            (self.recentGlucose?.unfiltered ?? 0) -
                                (self.data.glucose[self.data.glucose.count - 2].unfiltered ?? 0)
                        ).intValue
                } else {
                    self.glucoseDelta = nil
                }
                self.alarm = self.provider.glucoseStorage.alarm
            }
        }

        private func setupBasals() {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.manualTempBasal = self.apsManager.isManualTempBasal
                self.data.tempBasals = self.provider.pumpHistory(hours: self.filteredHours).filter {
                    $0.type == .tempBasal || $0.type == .tempBasalDuration
                }
                let lastTempBasal = Array(self.data.tempBasals.suffix(2))
                guard lastTempBasal.count == 2 else {
                    self.tempRate = nil
                    return
                }

                guard let lastRate = lastTempBasal[0].rate, let lastDuration = lastTempBasal[1].durationMin else {
                    self.tempRate = nil
                    return
                }
                let lastDate = lastTempBasal[0].timestamp
                guard Date().timeIntervalSince(lastDate.addingTimeInterval(lastDuration.minutes.timeInterval)) < 0 else {
                    self.tempRate = nil
                    return
                }
                self.tempRate = lastRate
            }
        }

        private func setupBoluses() {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.data.boluses = self.provider.pumpHistory(hours: self.filteredHours).filter {
                    $0.type == .bolus
                }
                self.data.maxBolusValue = self.data.boluses.compactMap(\.amount).max() ?? 1
            }
        }

        private func setupSuspensions() {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.data.suspensions = self.provider.pumpHistory(hours: self.filteredHours).filter {
                    $0.type == .pumpSuspend || $0.type == .pumpResume
                }

                let last = self.data.suspensions.last
                let tbr = self.data.tempBasals.first { $0.timestamp > (last?.timestamp ?? .distantPast) }

                self.pumpSuspended = tbr == nil && last?.type == .pumpSuspend
            }
        }

        private func setupActivity() {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.data.activity = CoreDataStorage().fetchInsulinData(interval: DateFilter.day.startDate)
            }
        }

        private func setupCob() {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.data.cob = self.iobData
            }
        }

        private func setupPumpSettings() {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.data.maxBasal = self.provider.pumpSettings().maxBasal
            }
        }

        private func setupBasalProfile() {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.data.autotunedBasalProfile = self.provider.autotunedBasalProfile()
                self.data.basalProfile = self.provider.basalProfile()
            }
        }

        private func setupTempTargets() {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.manualTempBasal = self.apsManager.isManualTempBasal
                self.data.tempTargets = self.provider.tempTargets(hours: self.filteredHours)
            }
        }

        private func setupCarbs() {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.data.carbs = self.provider.carbs(hours: self.filteredHours)
                self.data.maxCarbsValue = self.data.carbs.compactMap(\.carbs).max() ?? 1
            }
        }

        private func setupOverrideHistory() {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.data.latestOverride = self.provider.latestOverride()

                if let or = self.data.latestOverride, or.enabled, let id = or.succeeding {
                    self.data.consecutiveOverride = self.provider.consecutiveOverride(id)
                } else { self.data.consecutiveOverride = nil }

                self.data.overrideHistory = self.provider.overrideHistory()
            }
        }

        private func setupLoopStats() {
            let loopStats = CoreDataStorage().fetchLoopStats(interval: DateFilter.today.startDate)
            let loops = loopStats.compactMap({ each in each.loopStatus }).count
            let readings = CoreDataStorage().fetchGlucose(interval: DateFilter.today.startDate)
                .compactMap({ each in each.glucose }).count
            let percentage = min(readings != 0 ? (Double(loops) / Double(readings) * 100) : 0, 100)
            // First loop date
            let time = (loopStats.last?.start ?? Date.now).addingTimeInterval(-5.minutes.timeInterval)

            let average = -1 * (time.timeIntervalSinceNow / 60) / max(Double(loops), 1)

            loopStatistics = (
                loops,
                readings,
                percentage,
                average.formatted(.number.grouping(.never).rounded().precision(.fractionLength(1))) + " min"
            )
        }

        private func setupAnnouncements() {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.data.announcement = self.provider.announcement(self.filteredHours)
            }
        }

        private func setStatusTitle() {
            guard let suggestion = data.suggestion else {
                statusTitle = NSLocalizedString("No suggestion", comment: "Status title when there is no suggestion")
                return
            }

            let dateFormatter = DateFormatter()
            dateFormatter.timeStyle = .short
            if closedLoop,
               let enactedSuggestion = enactedSuggestion,
               let timestamp = enactedSuggestion.timestamp,
               enactedSuggestion.deliverAt == suggestion.deliverAt, enactedSuggestion.recieved == true
            {
                statusTitle = NSLocalizedString("Enacted at", comment: "Headline in enacted pop up") + " " + dateFormatter
                    .string(from: timestamp)
            } else if let suggestedDate = suggestion.deliverAt {
                statusTitle = NSLocalizedString("Suggested at", comment: "Headline in suggested pop up") + " " + dateFormatter
                    .string(from: suggestedDate)
            } else {
                statusTitle = "Suggested"
            }

            eventualBG = suggestion.eventualBG
        }

        private func setupReservoir() {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.reservoir = self.provider.pumpReservoir()
            }
        }

        private func setupBattery() {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.battery = self.provider.pumpBattery()
            }
        }

        private func setupCurrentTempTarget() {
            tempTarget = provider.tempTarget()
        }

        private func setupCurrentPumpTimezone() {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.timeZone = self.provider.pumpTimeZone()
            }
        }

        private func setupIOB() {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                Task {
                    do {
                        if let sync = try await self.provider.iob() {
                            self.data.iob = sync
                        }
                    } catch { debug(.apsManager, "Error - Couldn't update foreground IOB value.") }
                }
            }
        }

        private func setupData() {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                if let data = self.provider.reasons() {
                    self.iobData = data
                    self.carbData = data.map(\.cob).reduce(0, +)
                    self.iobs = data.map(\.iob).reduce(0, +)
                    neg = data.filter({ $0.iob < 0 }).count * 5
                    let tdds = CoreDataStorage().fetchTDD(interval: DateFilter.tenDays.startDate)
                    let yesterday = (tdds.first(where: {
                        ($0.timestamp ?? .distantFuture) <= Date().addingTimeInterval(-24.hours.timeInterval)
                    })?.tdd ?? 0) as Decimal
                    let oneDaysAgo = CoreDataStorage().fetchTDD(interval: DateFilter.today.startDate).last
                    tddChange = ((tdds.first?.tdd ?? 0) as Decimal) - yesterday
                    tddYesterday = (oneDaysAgo?.tdd ?? 0) as Decimal
                    tdd2DaysAgo = (tdds.first(where: {
                        ($0.timestamp ?? .distantFuture) <= (oneDaysAgo?.timestamp ?? .distantPast)
                            .addingTimeInterval(-1.days.timeInterval)
                    })?.tdd ?? 0) as Decimal
                    tdd3DaysAgo = (tdds.first(where: {
                        ($0.timestamp ?? .distantFuture) <= (oneDaysAgo?.timestamp ?? .distantPast)
                            .addingTimeInterval(-2.days.timeInterval)
                    })?.tdd ?? 0) as Decimal

                    if let tdds_ = self.provider.dynamicVariables {
                        tddAverage = ((tdds.first?.tdd ?? 0) as Decimal) - tdds_.average_total_data
                        tddActualAverage = tdds_.average_total_data
                    }
                }
            }
        }

        func setupMeals() {
            print("Meal Flow: update mealData")
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }

                let meals = self.provider.fetchedMeals(selectedMealInterval.startDate)

                self.mealData = MealData(
                    carbs: sum(\.carbs, in: meals),
                    fat: sum(\.fat, in: meals),
                    protein: sum(\.protein, in: meals),
                    fiber: sum(\.fiber, in: meals),
                    kcal: 0,
                    servings: meals.count,
                    micronutrients: self.microCount(meals),
                    intervalDays: DateFilter.interval(meals)
                )

                self.mealData.kcal =
                    4 * (self.mealData.carbs + self.mealData.protein) +
                    9 * self.mealData.fat

                debugPrintMealData()
            }
        }

        private func sum(
            _ keyPath: KeyPath<Meals, NSDecimalNumber?>,
            in meals: [Meals]
        ) -> Decimal {
            meals
                .compactMap { $0[keyPath: keyPath] as Decimal? }
                .reduce(0, +)
        }

        private func microCount(_ meals: [Meals]) -> [MicroNutrient: Decimal] {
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
            if let cgm = provider.deviceManager.cgmManager {
                if let url = cgm.appURL {
                    // if app url is provided (nightscout, xDrip) - open it
                    UIApplication.shared.open(url, options: [:], completionHandler: nil)
                } else if let cgm = cgm as? CGMManagerUI {
                    let view = CGM.CGMSettingsView(
                        cgmManager: cgm,
                        deviceManager: provider.deviceManager,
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

extension Home.StateModel:
    GlucoseObserver,
    SuggestionObserver,
    SettingsObserver,
    PumpHistoryObserver,
    PumpSettingsObserver,
    BasalProfileObserver,
    TempTargetsObserver,
    CarbsObserver,
    EnactedSuggestionObserver,
    PumpBatteryObserver,
    PumpReservoirObserver,
    PumpTimeZoneObserver
{
    func glucoseDidUpdate(_: [BloodGlucose]) {
        setupGlucose()
        setupLoopStats()
    }

    func suggestionDidUpdate(_ suggestion: Suggestion) {
        data.suggestion = suggestion
        data.iob = data.suggestion?.iob
        carbsRequired = suggestion.carbsReq
        setStatusTitle()
        setupOverrideHistory()
        setupLoopStats()
        setupData()
        setupActivity()
        setupCob()
    }

    func settingsDidChange(_ settings: FreeAPSSettings) {
        allowManualTemp = !settings.closedLoop
        uploadStats = settingsManager.settings.uploadStats
        closedLoop = settingsManager.settings.closedLoop
        data.units = settingsManager.settings.units
        animatedBackground = settingsManager.settings.animatedBackground
        manualTempBasal = apsManager.isManualTempBasal
        data.smooth = settingsManager.settings.smoothGlucose
        data.lowGlucose = settingsManager.settings.low
        data.highGlucose = settingsManager.settings.high
        overrideUnit = settingsManager.settings.overrideHbA1cUnit
        data.displayXgridLines = settingsManager.settings.xGridLines
        data.displayYgridLines = settingsManager.settings.yGridLines
        data.thresholdLines = settingsManager.settings.rulerMarks
        data.showInsulinActivity = settingsManager.settings.showInsulinActivity
        data.showCobChart = settingsManager.settings.showCobChart
        data.secondaryChartBackdrop = settingsManager.settings.secondaryChartBackdrop
        data.inRangeAreaFill = settingsManager.settings.inRangeAreaFill
        data.chartGlucosePeaks = settingsManager.settings.chartGlucosePeaks
        data.insulinActivityGridLines = settingsManager.settings.insulinActivityGridLines
        data.insulinActivityLabels = settingsManager.settings.insulinActivityLabels
        data.yGridLabels = settingsManager.settings.yGridLabels
        data.showPredictionsLegend = settingsManager.settings.showPredictionsLegend
        useTargetButton = settingsManager.settings.useTargetButton
        data.screenHours = settingsManager.settings.hours
        alwaysUseColors = settingsManager.settings.alwaysUseColors
        useCalc = settingsManager.settings.useCalc
        data.minimumSMB = settingsManager.settings.minimumSMB
        data.maxBolus = settingsManager.pumpSettings.maxBolus
        data.useInsulinBars = settingsManager.settings.useInsulinBars
        data.fpus = settingsManager.settings.fpus
        data.fpuAmounts = settingsManager.settings.fpuAmounts
        data.hidePredictions = settingsManager.settings.hidePredictions
        data.useCarbBars = settingsManager.settings.useCarbBars
        skipGlucoseChart = settingsManager.settings.skipGlucoseChart
        dontHideButtons = settingsManager.settings.dontHideButtons
        displayDelta = settingsManager.settings.displayDelta
        maxIOB = settingsManager.preferences.maxIOB
        maxCOB = settingsManager.preferences.maxCOB
        autoisf = settingsManager.settings.autoisfEffective
        hours = settingsManager.settings.hours
        displayExpiration = settingsManager.settings.displayExpiration
        displaySAGE = settingsManager.settings.displaySAGE
//        cgm = settingsManager.settings.cgm
        carbButton = settingsManager.settings.carbButton
        profileButton = settingsManager.settings.profileButton
        ai = settingsManager.settings.ai
        individual.sex = Sex.savedSettings(settingsManager.settings.sexSetting)
        individual.age = Int((settingsManager.settings.birthDate.timeIntervalSinceNow.hours / (365 * 24)).rounded(.towardZero))
        updateSensorDays()

        setupGlucose()
        setupOverrideHistory()
        setupData()
    }

    func pumpHistoryDidUpdate(_: [PumpHistoryEvent]) {
        setupBasals()
        setupBoluses()
        setupSuspensions()
        setupAnnouncements()
        setupIOB()
        setupActivity()
    }

    func pumpSettingsDidChange(_: PumpSettings) {
        setupPumpSettings()
    }

    func basalProfileDidChange(_: [BasalProfileEntry]) {
        setupBasalProfile()
    }

    func tempTargetsDidUpdate(_: [TempTarget]) {
        setupTempTargets()
    }

    func carbsDidUpdate(_: [CarbsEntry]) {
        setupCarbs()
        setupAnnouncements()
        setupMeals()
    }

    func enactedSuggestionDidUpdate(_ suggestion: Suggestion) {
        enactedSuggestion = suggestion
        setStatusTitle()
        setupOverrideHistory()
        setupLoopStats()
        setupData()
    }

    func pumpBatteryDidChange(_: Battery) {
        setupBattery()
    }

    func pumpReservoirDidChange(_: Decimal) {
        setupReservoir()
    }

    func pumpTimeZoneDidChange(_: TimeZone) {
        setupCurrentPumpTimezone()
    }
}

extension Home.StateModel: CompletionDelegate {
    func completionNotifyingDidComplete(_: CompletionNotifying) {
        setupPump = false
    }
}
