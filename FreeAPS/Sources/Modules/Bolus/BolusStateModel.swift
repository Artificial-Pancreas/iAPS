import Foundation
import LoopKit
import SwiftUI
import Swinject

extension Bolus {
    final class StateModel: BaseStateModel<Provider> {
        @Injected() var unlockmanager: UnlockManager!
        @Injected() var deviceManager: DeviceDataManager!
        @Injected() var apsManager: APSManager!
        @Injected() var broadcaster: Broadcaster!
        // added for bolus calculator
        @Injected() var settings: SettingsManager!
        @Injected() var announcementStorage: AnnouncementsStorage!
        @Injected() var carbsStorage: CarbsStorage!

        @Published var suggestion: Suggestion?
        @Published var predictions: Predictions?
        @Published var amount: Decimal = 0
        @Published var insulinRecommended: Decimal = 0
        @Published var insulinRequired: Decimal = 0
        @Published var units: GlucoseUnits = .mmolL
        @Published var percentage: Decimal = 0
        @Published var threshold: Decimal = 0
        @Published var maxBolus: Decimal = 0
        @Published var errorString: String = ""
        @Published var evBG: Decimal = 0
        @Published var insulin: Decimal = 0
        @Published var isf: Decimal = 0
        @Published var error: Bool = false
        @Published var minPredBG: Decimal = 0
        @Published var minDelta: Decimal = 0
        @Published var expectedDelta: Decimal = 0
        @Published var waitForSuggestion: Bool = false
        @Published var carbRatio: Decimal = 0

        var waitForSuggestionInitial: Bool = false
        @Published var waitForCarbs: Bool = false

        // added for bolus calculator
        @Published var recentGlucose: BloodGlucose?
        @Published var target: Decimal = 100
        @Published var cob: Decimal = 0
        @Published var iob: Decimal = 0

        @Published var currentBG: Decimal = 0
        @Published var manualGlucose: Decimal = 0
        @Published var fifteenMinInsulin: Decimal = 0
        @Published var deltaBG: Decimal = 0
        @Published var targetDifferenceInsulin: Decimal = 0
        @Published var wholeCobInsulin: Decimal = 0
        @Published var iobInsulinReduction: Decimal = 0
        @Published var wholeCalc: Decimal = 0
        @Published var insulinCalculated: Decimal = 0
        @Published var roundedInsulinCalculated: Decimal = 0
        @Published var fraction: Decimal = 0
        @Published var useCalc: Bool = true
        @Published var fattyMeals: Bool = false
        @Published var fattyMealFactor: Decimal = 0
        @Published var useFattyMealCorrectionFactor: Bool = false
        @Published var displayPredictions: Bool = true

        @Published var meal: [CarbsEntry]?
        @Published var carbs: Decimal = 0
        @Published var fat: Decimal = 0
        @Published var protein: Decimal = 0
        @Published var note: String = ""
        @Published var data = [InsulinRequired(agent: "Something", amount: 0)]
        @Published var eventualBG: Bool = false
        @Published var minimumPrediction: Bool = false
        @Published var closedLoop: Bool = false
        @Published var loopDate: Date = .distantFuture
        @Published var now = Date.now
        @Published var bolus: Decimal = 0
        @Published var carbToStore = [CarbsEntry]()
        @Published var history: [PumpHistoryEvent]?
        @Published var disable15MinTrend: Bool = false
        @Published var minBolus: Decimal = 0.05

        var concentration: (concentration: Double, increment: Double) {
            CoreDataStorage().insulinConcentration()
        }

        let bolusIncrement: Decimal = 0.05
        let loopReminder: CGFloat = 4
        let oldGlucose: TimeInterval = -15
        let coreDataStorage = CoreDataStorage()

        private var loopFormatter: NumberFormatter {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.maximumFractionDigits = 0
            return formatter
        }

        private let processQueue = DispatchQueue(label: "setupBolusData.processQueue")

        override func subscribe() {
            broadcaster.register(SuggestionObserver.self, observer: self)
            units = settingsManager.settings.units
            minimumPrediction = settingsManager.settings.minumimPrediction
            threshold = settingsManager.preferences.threshold_setting
            maxBolus = provider.pumpSettings().maxBolus
            fraction = settings.settings.overrideFactor
            useCalc = settings.settings.useCalc
            fattyMeals = settings.settings.fattyMeals
            fattyMealFactor = settings.settings.fattyMealFactor
            eventualBG = settings.settings.eventualBG
            displayPredictions = settings.settings.displayPredictions
            closedLoop = settings.settings.closedLoop
            loopDate = apsManager.lastLoopDate
            disable15MinTrend = settings.settings.disable15MinTrend
            minBolus = Decimal(deviceManager.pumpManager?.supportedBolusVolumes.first ?? Double(bolusIncrement)) *
                Decimal(concentration.concentration)
        }

        func start() {
            if waitForSuggestionInitial {
                if waitForCarbs {
                    setupBolusData()
                } else {
                    apsManager.determineBasal()
                        .receive(on: DispatchQueue.main)
                        .sink { [weak self] ok in
                            guard let self = self else { return }
                            if !ok {
                                self.waitForSuggestion = false
                                self.insulinRequired = 0
                                self.insulinRecommended = 0
                            } else if let notNilSugguestion = provider.suggestion {
                                suggestion = notNilSugguestion
                                if let notNilPredictions = suggestion?.predictions {
                                    predictions = notNilPredictions
                                }
                            }

                        }.store(in: &lifetime)
                    setupPumpData()
                    loopDate = apsManager.lastLoopDate
                }
            }
            setupInsulinRequired()
        }

        func getDeltaBG() {
            let glucose = provider.fetchGlucose()
            guard let lastGlucose = glucose.first else { return }
            guard (lastGlucose.date ?? .distantPast).timeIntervalSinceNow.minutes > oldGlucose else {
                currentBG = 0
                print("BG time ago: \((lastGlucose.date ?? .distantPast).timeIntervalSinceNow.minutes)")
                return
            }
            currentBG = Decimal(lastGlucose.glucose) * conversion
            guard glucose.count >= 4 else { return }
            deltaBG = Decimal(lastGlucose.glucose + glucose[1].glucose) / 2 -
                (Decimal(glucose[3].glucose + glucose[2].glucose) / 2)
        }

        func calculateInsulin() -> Decimal {
            // The actual glucose threshold. Always derived from the stored setting (mg/dL): converting the
            // previous result again would shrink it on every recalculation when the display unit is mmol/L.
            threshold = max(
                target - 0.5 * (target - 40 * conversion),
                settingsManager.preferences.threshold_setting * conversion
            )
            // Use either the eventual glucose prediction or just the Swift code
            if eventualBG {
                if evBG > target {
                    // Use Oref0 predictions{
                    insulin = (evBG - target) / isf
                } else { insulin = 0 }
            } else if manualGlucose > 0 {
                let targetDifference = (units == .mmolL ? manualGlucose.asMmolL : manualGlucose) - target
                targetDifferenceInsulin = isf == 0 ? 0 : targetDifference / isf
            } else if currentBG > 0 {
                let targetDifference = currentBG - target
                print("BG: \(currentBG), target: \(target), isf: \(isf)")
                targetDifferenceInsulin = isf == 0 ? 0 : targetDifference / isf
            } else {
                targetDifferenceInsulin = 0
                print("BG: \(currentBG), target: \(target), isf: \(isf)")
            }

            // more or less insulin because of bg trend in the last 15 minutes
            fifteenMinInsulin = (isf == 0 || disable15MinTrend) ? 0 : (deltaBG * conversion) / isf
            print("fifteenMinInsulin isf: \(isf), deltaBG: \(deltaBG * conversion)")

            // determine whole COB for which we want to dose insulin for and then determine insulin for wholeCOB
            // If failed recent suggestion use recent carb entry
            wholeCobInsulin = carbRatio != 0 ? max(cob, recentCarbs) / carbRatio : 0

            // determine how much the calculator reduces/ increases the bolus because of IOB
            // If failed recent suggestion use recent IOB value
            iobInsulinReduction = (-1) * max(iob, recentIOB)

            // adding everything together
            // add a calc for the case that no fifteenMinInsulin is available
            if deltaBG != 0 {
                wholeCalc = (targetDifferenceInsulin + iobInsulinReduction + wholeCobInsulin + fifteenMinInsulin)
            } else if currentBG == 0, manualGlucose == 0 {
                wholeCalc = (iobInsulinReduction + wholeCobInsulin)
            } else {
                wholeCalc = (targetDifferenceInsulin + iobInsulinReduction + wholeCobInsulin)
            }

            // apply custom factor at the end of the calculations
            let result = !eventualBG ? wholeCalc * fraction : insulin * fraction

            // apply custom factor if fatty meal toggle in bolus calc config settings is on and the box for fatty meals is checked (in RootView)
            if useFattyMealCorrectionFactor {
                insulinCalculated = result * fattyMealFactor
            } else {
                insulinCalculated = result
            }

            // A blend of Oref0 predictions and the Swift calculator {
            if minimumPrediction, minPredBG < threshold {
                if eventualBG { insulin = 0 }
                return 0
            }

            // Account for increments (Don't use the apsManager function as that is much too slow)
            insulinCalculated = roundBolus(insulinCalculated)
            // 0 up to maxBolus
            insulinCalculated = min(max(insulinCalculated, 0), maxBolus)

            prepareData()
            return insulinCalculated
        }

        /// When COB module fail
        var recentCarbs: Decimal {
            var temporaryCarbs: Decimal = 0
            guard let temporary = carbToStore.first else { return 0 }
            let timeDifference = (temporary.actualDate ?? .distantPast).timeIntervalSinceNow
            if timeDifference <= 0, timeDifference > -15.minutes.timeInterval {
                temporaryCarbs = temporary.carbs
            }
            return temporaryCarbs
        }

        /// When IOB module fail
        var recentIOB: Decimal {
            guard iob == 0 else { return 0 }
            guard let recent = coreDataStorage.recentReason() else { return 0 }
            let timeDifference = (recent.date ?? .distantPast).timeIntervalSinceNow
            if timeDifference <= 0, timeDifference > -30.minutes.timeInterval {
                let recent = ((recent.iob ?? 0) as Decimal)
                let pumpHistory = history?
                    .filter({ $0.timestamp.timeIntervalSinceNow > timeDifference && $0.type == .bolus })
                    .compactMap(\.amount).reduce(0, +) ?? 0
                return recent + pumpHistory
            } else if let history = history {
                let total = history
                    .filter({ $0.timestamp.timeIntervalSinceNow > -360.minutes.timeInterval && $0.type == .bolus })
                    .compactMap(\.amount).reduce(0, +)
                return max(total, 0)
            }
            return 0
        }

        func setupPumpData() {
            DispatchQueue.main.async {
                self.history = self.provider.pumpHistory()
            }
        }

        func add() {
            guard amount > 0 else {
                showModal(for: nil)
                return
            }

            let maxAmount = Double(min(amount, provider.pumpSettings().maxBolus))

            unlockmanager.unlock()
                .sink { _ in } receiveValue: { [weak self] _ in
                    guard let self = self else { return }
                    self.save(bolusGiven: Decimal(maxAmount))
                    self.apsManager.enactBolus(amount: maxAmount, isSMB: false)
                    self.showModal(for: nil)
                }
                .store(in: &lifetime)
        }

        /// Called when the user commits from a calculator screen: from `add()` with the bolus that is
        /// about to be enacted, and from the "Save Meal / Continue without bolus" buttons with 0.
        func save(bolusGiven: Decimal = 0) {
            logCalculatorDecision(given: bolusGiven)
            guard !empty else { return }
            CoreDataStorage().updateLatestMeal(to: true)
            carbsStorage.storeCarbs(carbToStore)
        }

        /// One "Bolus calculator:" log line per commit, built from the values the calculator last used.
        /// Glucose, target, ISF, eventual glucose and delta are in `units` (the reason fields ISF/target are
        /// written by oref in the profile's out_units, and currentBG/evBG are converted on read). The
        /// recalculation on each keystroke or glucose update does not log.
        private func logCalculatorDecision(given: Decimal) {
            guard useCalc else { return }
            let carbsEntered = carbToStore.first?.carbs ?? 0
            // The "without bolus" exit only matters when there was something to decline.
            guard given > 0 || carbsEntered > 0 || insulinCalculated > 0 else { return }

            let mmol = units == .mmolL
            func num(_ value: Decimal, _ digits: Int) -> String {
                String(format: "%.\(digits)f", Double(value))
            }
            func bg(_ value: Decimal) -> String { num(value, mmol ? 1 : 0) }

            let glucoseSource: String
            let glucoseUsed: Decimal
            if manualGlucose > 0 {
                glucoseSource = "manual"
                glucoseUsed = mmol ? manualGlucose.asMmolL : manualGlucose
            } else if currentBG > 0 {
                glucoseSource = "cgm"
                glucoseUsed = currentBG
            } else {
                glucoseSource = "none"
                glucoseUsed = 0
            }

            let fattyFactor: Decimal = useFattyMealCorrectionFactor ? fattyMealFactor : 1
            let uncapped = (eventualBG ? insulin : wholeCalc) * fraction * fattyFactor
            let minPredGate = minimumPrediction && minPredBG < threshold
            let capped = !minPredGate && roundBolus(uncapped) > maxBolus

            let mode = eventualBG ? "eventual_bg" : "calculator"
            let trend = disable15MinTrend ? "off" : "on"
            let fields: [String] = [
                "recommended \(num(insulinCalculated, 2)) U",
                "given \(num(given, 2)) U",
                "mode: \(mode)",
                "glucose: \(bg(glucoseUsed))",
                "glucose_source: \(glucoseSource)",
                "eventual_bg: \(bg(evBG))",
                "target: \(bg(target))",
                "isf: \(num(isf, mmol ? 2 : 1))",
                "cr: \(num(carbRatio, 1))",
                "cob: \(num(cob, 0))",
                "iob: \(num(iob, 2))",
                "carbs: \(num(carbsEntered, 0))",
                "delta: \(num(deltaBG * conversion, mmol ? 2 : 1))",
                "trend: \(trend)",
                "glucose_insulin: \(num(targetDifferenceInsulin, 2))",
                "iob_insulin: \(num(iobInsulinReduction, 2))",
                "carb_insulin: \(num(wholeCobInsulin, 2))",
                "trend_insulin: \(num(fifteenMinInsulin, 2))",
                "fraction: \(num(fraction, 2))",
                "fatty: \(useFattyMealCorrectionFactor)",
                "fatty_factor: \(num(fattyMealFactor, 2))",
                "min_pred_gate: \(minPredGate)",
                "uncapped: \(num(uncapped, 2))",
                "max_bolus: \(num(maxBolus, 2))",
                "capped: \(capped)",
                "units: \(units.rawValue)"
            ]
            debug(.apsManager, "Bolus calculator: " + fields.joined(separator: ", "))
        }

        func saveMeal() {
            if let recent = coreDataStorage.recentMeal() {
                carbToStore = [CarbsEntry(
                    id: recent.id,
                    createdAt: (recent.createdAt ?? Date.now).addingTimeInterval(5.seconds.timeInterval),
                    actualDate: recent.actualDate,
                    carbs: (recent.carbs ?? 0) as Decimal,
                    fat: (recent.fat ?? 0) as Decimal,
                    protein: (recent.protein ?? 0) as Decimal,
                    fiber: (recent.protein ?? 0) as Decimal,
                    note: recent.note,
                    enteredBy: CarbsEntry.manual,
                    isFPU: false,
                    micronutrient: recent.micronutrientValues
                )]
            }

            guard !empty else { return }
            carbsStorage.storeCarbs(carbToStore)
            CoreDataStorage().saveMeal(carbToStore, now: Date.now, savedToFile: true)
        }

        func setupInsulinRequired() {
            let conversion: Decimal = units == .mmolL ? 0.0555 : 1
            DispatchQueue.main.async {
                if let suggestion = self.suggestion {
                    self.insulinRequired = suggestion.insulinReq ?? 0
                    self.evBG = Decimal(suggestion.eventualBG ?? 0) * conversion
                    self.iob = suggestion.iob ?? 0
                    self.cob = suggestion.cob ?? 0
                }
                // Unwrap. We can't have NaN values.
                if let reasons = CoreDataStorage().fetchReason(), let target = reasons.target, let isf = reasons.isf,
                   let carbRatio = reasons.cr, let minPredBG = reasons.minPredBG
                {
                    self.target = target as Decimal
                    self.isf = isf as Decimal
                    self.carbRatio = carbRatio as Decimal

                    self.minPredBG = minPredBG as Decimal
                }

                if self.useCalc {
                    self.getDeltaBG()
                    self.insulinCalculated = self.roundBolus(max(self.calculateInsulin(), 0))
                    self.prepareData()
                }
            }
        }

        func backToCarbsView(override: Bool, editMode: Bool) {
            showModal(for: .addCarbs(editMode: editMode, override: override, mode: .meal))
        }

        func carbsView(fetch: Bool, hasFatOrProtein _: Bool, mealSummary _: FetchedResults<Meals>) -> Bool {
            var keepForNextWiew = false
            if fetch {
                keepForNextWiew = true
                backToCarbsView(override: false, editMode: true)
            } else {
                backToCarbsView(override: true, editMode: false)
            }
            return keepForNextWiew
        }

        func remoteBolus() -> String? {
            if let enactedAnnouncement = announcementStorage.recentEnacted() {
                let components = enactedAnnouncement.notes.split(separator: ":")
                guard components.count == 2 else { return nil }
                let command = String(components[0]).lowercased()
                let eventual: String = units == .mmolL ? evBG.asMmolL
                    .formatted(.number.grouping(.never).rounded().precision(.fractionLength(1))) : evBG.formatted()

                if command == "bolus" {
                    return "\n" + NSLocalizedString("A Remote Bolus ", comment: "Remote Bolus Alert, part 1") +
                        NSLocalizedString("was delivered", comment: "Remote Bolus Alert, part 2") + (
                            -1 * enactedAnnouncement.createdAt
                                .timeIntervalSinceNow
                                .minutes
                        )
                        .formatted(.number.grouping(.never).rounded().precision(.fractionLength(0))) +
                        NSLocalizedString(
                            " minutes ago, triggered remotely from Nightscout, by a caregiver or a parent. Do you still want to bolus?\n\nPredicted eventual glucose, if you don't bolus, is: ",
                            comment: "Remote Bolus Alert, part 3"
                        ) + eventual + " " + units.rawValue
                }
            }
            return nil
        }

        /// The sheet is gone: stop listening for suggestions. Every dismissal path calls this
        /// (the three onDisappear blocks and the force close below). Without it a state model
        /// that outlives its sheet keeps receiving suggestionDidUpdate, and once its `now` is
        /// older than the auto-close window it closes whatever bolus sheet is on screen.
        func notActive() {
            let defaults = UserDefaults.standard
            defaults.set(false, forKey: IAPSconfig.inBolusView)
            broadcaster.unregister(SuggestionObserver.self, observer: self)
            // print("Active: NO") // For testing
        }

        /// The sheet is on screen: the auto-close and loop-reminder windows count from now, and
        /// the suggestion observer is (re)attached in case this instance was dismissed before.
        func viewActive() {
            let defaults = UserDefaults.standard
            defaults.set(true, forKey: IAPSconfig.inBolusView)
            now = Date()
            broadcaster.unregister(SuggestionObserver.self, observer: self)
            broadcaster.register(SuggestionObserver.self, observer: self)
            // print("Active: YES") // For testing
        }

        var conversion: Decimal {
            units == .mmolL ? 0.0555 : 1
        }

        func addManualGlucose() {
            let glucose = manualGlucose
            let now = Date()
            let id = UUID().uuidString

            let saveToJSON = BloodGlucose(
                _id: id,
                sgv: Int(glucose),
                date: Decimal(now.timeIntervalSince1970) * 1000,
                dateString: now,
                unfiltered: glucose,
                uncalibrated: glucose,
                glucose: Int(glucose),
                type: GlucoseType.manual.rawValue
            )
            provider.glucoseStorage.storeGlucose([saveToJSON])
            debug(.default, "Manual Glucose saved to glucose.json")
            // Save to Health
            var saveToHealth = [BloodGlucose]()
            saveToHealth.append(saveToJSON)
        }

        private func prepareData() {
            if !eventualBG {
                var prepareData = !disable15MinTrend ? [
                    InsulinRequired(agent: NSLocalizedString("Carbs", comment: ""), amount: wholeCobInsulin),
                    InsulinRequired(agent: NSLocalizedString("IOB", comment: ""), amount: iobInsulinReduction),
                    InsulinRequired(agent: NSLocalizedString("Glucose", comment: ""), amount: targetDifferenceInsulin),
                    InsulinRequired(agent: NSLocalizedString("Trend", comment: ""), amount: fifteenMinInsulin),
                    InsulinRequired(agent: NSLocalizedString("Factors", comment: ""), amount: 0),
                    InsulinRequired(agent: NSLocalizedString("Amount", comment: ""), amount: insulinCalculated)
                ] :
                    [
                        InsulinRequired(agent: NSLocalizedString("Carbs", comment: ""), amount: wholeCobInsulin),
                        InsulinRequired(agent: NSLocalizedString("IOB", comment: ""), amount: iobInsulinReduction),
                        InsulinRequired(agent: NSLocalizedString("Glucose", comment: ""), amount: targetDifferenceInsulin),
                        InsulinRequired(agent: NSLocalizedString("Factors", comment: ""), amount: 0),
                        InsulinRequired(agent: NSLocalizedString("Amount", comment: ""), amount: insulinCalculated)
                    ]
                let total = prepareData.dropLast().map(\.amount).reduce(0, +)
                if total > 0 {
                    let factor = -1 * (total - insulinCalculated)
                    prepareData[!disable15MinTrend ? 4 : 3]
                        .amount = abs(factor) >= minBolus ? factor : 0
                }
                data = prepareData
            }
        }

        func lastLoop() -> String? {
            guard closedLoop else { return nil }
            guard abs(now.timeIntervalSinceNow / 60) > loopReminder else { return nil }
            let minAgo = abs(loopDate.timeIntervalSinceNow / 60)

            let stringAgo = loopFormatter.string(from: minAgo as NSNumber) ?? ""
            return "Last loop \(stringAgo) minutes ago. Complete or cancel this meal/bolus transaction to allow for next loop cycle to run"
        }

        private func roundBolus(_ amount: Decimal) -> Decimal {
            // Account for increments (don't use the APSManager function as that gets too slow)
            let increment = minBolus
            return Decimal(round(Double(amount / increment))) * increment
        }

        func setupBolusData() {
            if let recent = coreDataStorage.recentMeal() {
                carbToStore = [CarbsEntry(
                    id: recent.id,
                    createdAt: (recent.createdAt ?? Date.now).addingTimeInterval(5.seconds.timeInterval),
                    actualDate: recent.actualDate,
                    carbs: (recent.carbs ?? 0) as Decimal,
                    fat: (recent.fat ?? 0) as Decimal,
                    protein: (recent.protein ?? 0) as Decimal,
                    fiber: (recent.fiber ?? 0) as Decimal,
                    note: recent.note,
                    enteredBy: CarbsEntry.manual,
                    isFPU: false,
                    micronutrient: recent.micronutrientValues
                )]

                // To Do: remove debug
                print("Meal Flow 2: retrieving from CoreData")
                for a in carbToStore {
                    guard let b = a.micronutrient else { continue }
                    for c in b {
                        print("Meal Flow 2: Micros: " + c.name + " " + c.formattedAmount)
                    }
                }

                if let passForward = carbToStore.first {
                    apsManager.temporaryData = TemporaryData(forBolusView: passForward)
                    apsManager.determineBasal()
                        .receive(on: DispatchQueue.main)
                        .sink { [weak self] ok in
                            guard let self = self else { return }
                            if !ok {
                                self.waitForSuggestion = false
                                self.waitForCarbs = false
                                self.insulinRequired = 0
                                self.insulinRecommended = 0
                            } else if let notNilSugguestion = provider.suggestion {
                                suggestion = notNilSugguestion
                                if let notNilPredictions = suggestion?.predictions {
                                    predictions = notNilPredictions
                                }
                            }

                        }.store(in: &lifetime)
                    setupPumpData()
                    loopDate = apsManager.lastLoopDate
                }
            }
        }

        private var empty: Bool {
            (carbToStore.first?.carbs ?? 0) == 0 && (carbToStore.first?.fat ?? 0) == 0 && (carbToStore.first?.protein ?? 0) ==
                0 && (carbToStore.first?.fiber ?? 0) == 0 &&
                ((carbToStore.first?.micronutrient?.first(where: { $0.amount != 0 })) != nil)
        }
    }
}

extension Bolus.StateModel: SuggestionObserver {
    func suggestionDidUpdate(_: Suggestion) {
        DispatchQueue.main.async {
            self.waitForSuggestion = false
        }
        setupInsulinRequired()
        loopDate = apsManager.lastLoopDate

        // Auto-close a calculator left open through a loop cycle (`now` is when the sheet appeared).
        if abs(now.timeIntervalSinceNow / 60) > loopReminder * 1.5 {
            hideModal()
            notActive()
            debug(.apsManager, "Force Closing Bolus View", printToConsole: true)
        }
    }
}

extension Decimal {
    /// Account for increments
    func roundBolusIncrements(increment: Double) -> Decimal {
        Decimal(round(Double(self) / increment)) * Decimal(increment)
    }
}
