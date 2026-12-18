import BoostIAPS
import CoreData
import Foundation
import JavaScriptCore
import OrefIAPS
import Swinject

actor OpenAPS: Sendable {
    private let storage: FileStorage
    private let glucoseStorage: GlucoseStorage
    private let pumpStorage: PumpHistoryStorage
    private let settingsManager: SettingsManager
    private let appCoordinator: AppCoordinator
    private let boostRunner: BoostRunner

    private let orefEngine: OrefEngine = OrefEngineRouter()

    init(
        storage: FileStorage,
        glucoseStorage: GlucoseStorage,
        pumpStorage: PumpHistoryStorage,
        settingsManager: SettingsManager,
        appCoordinator: AppCoordinator,
        boostRunner: BoostRunner
    ) {
        self.storage = storage
        self.glucoseStorage = glucoseStorage
        self.pumpStorage = pumpStorage
        self.settingsManager = settingsManager
        self.appCoordinator = appCoordinator
        self.boostRunner = boostRunner
    }

    /// override - current active (enabled=true) override
    /// loopCycle - the loop's own cycle: only then does Boost advance and save its state, or log
    func determineBasal(
        profile: Profile,
        autosens: Autosens?,
        currentTemp: TempBasal,
        clock: Date = Date(),
        temporaryCarbs: CarbsEntry?,
        loopCycle: Bool = false,
        override: OverrideSnapshot?,
        tdd: InsulinDistributionSnapshot? // TODO: this one is only here to put into the "reasons"
    ) async throws -> Suggestion {
        // For debugging
        let start = Date.now
        var now = Date.now

        debug(.openAPS, "Start determineBasal")
        await storage.save(clock, as: Monitor.clock)

        let pumpHistory = appCoordinator.pumpHistory.value
        let carbs = appCoordinator.carbHistory.value
        let settings = appCoordinator.settings.value
        let (glucose, glucoseFast) = readGlucoseHistoryWithFast(settings: settings)
        let preferences = appCoordinator.preferences.value
        let basalProfile = appCoordinator.basalProfile.value
        let pumpSettings = appCoordinator.pumpSettings.value
        let reservoir = readReservoir()

        var profile = profile
        print("Time for Loading files \(-1 * now.timeIntervalSinceNow) seconds")

        now = Date.now
        let meal = try await self.meal(
            profile: profile,
            pumpHistory: pumpHistory,
            basalProfile: basalProfile,
            carbs: carbs,
            glucose: glucose,
            temporaryCarbs: temporaryCarbs,
            clock: clock,
        )
        let iob = try await self.iob(
            profile: profile,
            pumpHistory: pumpHistory,
            autosens: autosens,
            clock: clock,
        )

        await storage.save(meal, as: Monitor.meal)
        await storage.save(iob, as: Monitor.iob)

        print(
            "Time for Meal and IOB module \(-1 * now.timeIntervalSinceNow) seconds, total: \(-1 * start.timeIntervalSinceNow)"
        )

        // Auto ISF in effect this cycle
        let aisfOverride = aisfOverrideSetting(override: override)
        var aisfDisabledByNightTime = false
        var aisfActive = ((settings.autoisf && aisfOverride ?? true) || (aisfOverride ?? false))
        if aisfActive {
            if settings.nightTime.isNight(at: clock, timeZone: .current) {
                aisfDisabledByNightTime = true
                aisfActive = false
            }
        }

        // MARK: Boost doses

        // Enabled, and Auto ISF not in effect: Boost's decision is the suggestion. Nothing below runs (no
        // middleware, determine-basal, keto protection, B30 basal or reason additions). A Boost error fails the
        // cycle. Only the loop's own cycle advances Boost's state.
        let boostInputs = BoostCycleInputs(
            profile: profile, glucose: glucose, pumpHistory: pumpHistory, currentTemp: currentTemp, iob: iob,
            autosens: autosens, meal: meal, microBolusAllowed: true, pumpSettings: pumpSettings,
            overrideKey: override?.boostKey, autoISFActive: aisfActive, clock: clock, timeZone: .current
        )
        if !aisfActive, let suggestion = try await boostRunner.dose(
            boostInputs,
            context: BoostSuggestionContext(
                reservoir: reservoir,
                totalDailyDose: tdd.map { ($0.bolus ?? 0) + ($0.tempBasal ?? 0) },
                override: override.flatMap {
                    $0.enabled ? BoostSuggestionContext.Override(percentage: $0.percentage, smbIsOff: $0.smbIsOff) : nil
                }
            ),
            advancesState: loopCycle && temporaryCarbs == nil
        ) {
            return suggestion
        }

        // The Middleware layer.
        now = Date.now
        let alteredProfile = try await middleware(
            glucose: glucose,
            currentTemp: currentTemp,
            iob: iob,
            profile: profile,
            autosens: autosens,
            meal: meal,
            microBolusAllowed: true,
            reservoir: reservoir,
            clock: clock
        )

        // Auto ISF Layer
        if aisfActive {
            now = Date.now
            profile = try await autosisf(
                profile: alteredProfile,
                glucose: glucose,
                glucoseFast: glucoseFast,
                iob: iob,
                autosens: autosens,
                pumpHistory: pumpHistory,
                clock: clock
            )
            print(
                "Time for AutoISF module \(-1 * now.timeIntervalSinceNow) seconds, total: \(-1 * start.timeIntervalSinceNow)"
            )
        } else { profile = alteredProfile }

        now = Date.now
        // The OpenAPS layer
        var suggestion = try await determineBasal(
            profile: profile,
            glucose: glucose,
            pumpHistory: pumpHistory, // TODO: not used
            currentTemp: currentTemp,
            iob: iob,
            autosens: autosens,
            meal: meal,
            microBolusAllowed: true,
            reservoir: reservoir,
            clock: clock
        )
        print(
            "Time for Determine Basal module \(-1 * now.timeIntervalSinceNow) seconds, total: \(-1 * start.timeIntervalSinceNow)"
        )
        debug(.openAPS, "SUGGESTED: \(suggestion.rawJSON())")

        // Update Suggestion, when applicable (middleware / dynamic ISF / Auto ISF)

        // Auto ISF - keto protect
        if aisfActive {
            let ketoSettings = effectiveKetoSettings(settings: settings, override: override)

            if ketoSettings.ketoProtect {
                // If IOB < one hour of negative insulin and keto protection is active, then enact a small keto protection basal rate
                let basal = Decimal(alteredProfile.currentBasal)
                if let iob = suggestion.iob,
                   iob < -basal,
                   let rate = suggestion.rate,
                   rate <= 0,
                   (suggestion.units ?? 0) <= 0,
                   let suggestionWithKetoProtect = aisfBasal(
                       ketoProtectSettings: ketoSettings,
                       settings: settings,
                       pumpSettings: pumpSettings,
                       basal: basal,
                       oref0Suggestion: suggestion
                   )
                {
                    suggestion = suggestionWithKetoProtect
                }
            }
        }

        // Process any eventual middleware/B30 basal rate
        if let newSuggestion = overrideBasal(alteredProfile: profile, oref0Suggestion: suggestion) {
            suggestion = newSuggestion
        }
        // Add reasons and other fields, when needed
        updateSuggestion(
            suggestion: &suggestion,
            preferences: preferences,
            profile: profile,
            currentTemp: currentTemp,
            tdd: tdd,
            settings: settings,
            override: override,
            aisfActive: aisfActive,
            aisfDisabledByNightTime: aisfDisabledByNightTime
        )
        // Update time
        suggestion.timestamp = suggestion.deliverAt ?? clock

        // Boost, log only (or stood down for Auto ISF): runs detached and never changes this suggestion; the
        // loop's own cycles only
        if loopCycle, temporaryCarbs == nil {
            boostRunner.record(boostInputs, enacted: suggestion)
        }

        return suggestion
    }

    func autosens(
        profile: Profile
    ) async throws -> Autosens {
        debug(.openAPS, "Start autosens")
        let clock = Date.now
        let pumpHistory = appCoordinator.pumpHistory.value
        let carbs = appCoordinator.carbHistory.value
        let glucose = readGlucoseHistory()
        let basalProfile = appCoordinator.basalProfile.value
        let tempTargets = appCoordinator.tempTargets.value

        let autosensResult = try await autosens(
            profile: profile,
            glucose: glucose,
            pumpHistory: pumpHistory,
            basalProfile: basalProfile,
            carbs: carbs,
            tempTargets: tempTargets,
            clock: clock
        )

        debug(.openAPS, "AUTOSENS: \(autosensResult)")
        var autosens = autosensResult
        autosens.timestamp = Date()
        return autosens
    }

    func autotune(
        profile: Profile,
        pumpProfile: Profile,
        previousAutotune: Profile?,
        categorizeUamAsBasal: Bool = false,
        tuneInsulinCurve: Bool = false
    ) async throws -> Profile? {
        debug(.openAPS, "Start autotune")
        let pumpHistory = appCoordinator.pumpHistory.value
        let carbs = appCoordinator.carbHistory.value
        let glucose = readGlucoseHistory()

        var autotuneResult = try await self.autotuneFull(
            profile: profile,
            pumpProfile: pumpProfile,
            pumpHistory: pumpHistory,
            glucose: glucose,
            carbs: carbs,
            categorizeUamAsBasal: categorizeUamAsBasal,
            tuneInsulinCurve: tuneInsulinCurve,
            previousAutotuneResult: previousAutotune ?? profile,
        )
        autotuneResult.createdAt = Date.now
        debug(.openAPS, "AUTOTUNE RESULT: \(autotuneResult.rawJSON())")

        return autotuneResult
    }

    /// The SMB step in insulin units: the pump's step is in device units, so it scales with the concentration.
    static func smbIncrement(preference: Decimal, concentration: Double) -> Decimal {
        guard concentration > 0, concentration != 1 else { return preference }
        return (preference * Decimal(concentration)).rounded(to: 4)
    }

    func makeProfiles(
        dynamicVariables: DynamicVariables,
        tempTargets: [TempTarget],
        useAutotune: Bool,
        settings: FreeAPSSettings,
        insulinConcentration: Double
    ) async throws -> (profile: Profile, pumpProfile: Profile) {
        debug(.openAPS, "Start makeProfiles")

        var preferences = appCoordinator.preferences.value
        preferences.bolusIncrement = Self.smbIncrement(
            preference: preferences.bolusIncrement,
            concentration: insulinConcentration
        )
        let pumpSettings = appCoordinator.pumpSettings.value
        let bgTargets = appCoordinator.bgTargetsSchedule.value
        let basalProfile = appCoordinator.basalProfile.value
        let isf = appCoordinator.isfSchedule.value
        let cr = appCoordinator.crSchedule.value
        let model = appCoordinator.pumpStatus.value?.model ?? "722"
        let autotune = getAutotune(useAutotune: useAutotune)

        let clock = Date.now

        let start = Date.now
        let pumpProfile = try await makeProfile(
            preferences: preferences,
            pumpSettings: pumpSettings,
            bgTargets: bgTargets,
            basalProfile: basalProfile,
            isf: isf,
            carbRatio: cr,
            tempTargets: tempTargets,
            model: model,
            autotune: nil,
            freeaps: settings,
            dynamicVariables: dynamicVariables,
            settings: OrefSettings(settings),
            clock: clock
        )

        let profile: Profile
        if autotune == nil {
            profile = pumpProfile
        } else {
            profile = try await makeProfile(
                preferences: preferences,
                pumpSettings: pumpSettings,
                bgTargets: bgTargets,
                basalProfile: basalProfile,
                isf: isf,
                carbRatio: cr,
                tempTargets: tempTargets,
                model: model,
                autotune: autotune,
                freeaps: settings,
                dynamicVariables: dynamicVariables,
                settings: OrefSettings(settings),
                clock: clock
            )
        }

        print(
            "MakeProfiles: Time for profile and pumpProfile \(-1 * start.timeIntervalSinceNow) seconds"
        )

        return (profile: profile, pumpProfile: pumpProfile)
    }

    // MARK: - Private

    private func aisfOverrideSetting(override: OverrideSnapshot?) -> Bool? {
        guard let override, override.overrideAutoISF, let aisfOverride = override.aisf else { return nil }
        return aisfOverride.autoisf
    }

    private func effectiveKetoSettings(settings: FreeAPSSettings, override: OverrideSnapshot?) -> KetoProtectSettings {
        if let override, override.overrideAutoISF, let aisf = override.aisf {
            return aisf.ketoProtectSettings
        }
        return settings.ketoProtectSettings
    }

    private func readGlucoseHistory() -> [OrefGlucoseRecord] {
        // frequency-filtered is derived from the smoothed glucose
        // with smoothing enabled it contains smoothed values,
        // otherwise it contains raw (unsmoothed) values
        // newest->oldest
        glucoseEntries(from: appCoordinator.glucoseFrequencyFiltered.value)
    }

    /// Readings older than this are not sent as `glucose_fast`: autoISF's parabola fit, its only user,
    /// looks back at most 47.5 minutes.
    private static let fastGlucoseHistory: TimeInterval = .minutes(60)

    /// `glucose`, plus autoISF's `glucose_fast` when it is on and the CGM is currently providing 1-minute readings.
    ///
    /// Both come from one read of the smoothed readings. They are separate subjects, sent one after
    /// the other from the glucose storage, so reading each could pair two different updates - a
    /// `glucose_fast` newer than `glucose`, or the same reading smoothed differently.
    private func readGlucoseHistoryWithFast(settings: FreeAPSSettings) -> ([OrefGlucoseRecord], [OrefGlucoseRecord]?) {
        guard settings.autoisfOneMinuteReadings, appCoordinator.cgmStatus.value?.oneMinuteReadings == true else {
            return (readGlucoseHistory(), nil)
        }

        // newest -> oldest
        let smoothed = appCoordinator.glucoseSmoothed.value
        let frequencyFiltered = FrequentGlucoseFiltering.filterFrequentGlucose(
            smoothed,
            interval: FrequentGlucoseFiltering.fiveMinuteInterval
        )

        guard let newest = smoothed.first?.dateString else { return ([], nil) }
        // The fit takes every entry it is given, so only CGM readings: no fingersticks, no error codes.
        let fast = smoothed
            .prefix(while: { newest.timeIntervalSince($0.dateString) <= Self.fastGlucoseHistory })
            .filter { $0.type == GlucoseType.sgv.rawValue && Double($0.glucose) > GlucoseSmoothing.errorCodeLimit }

        return (glucoseEntries(from: frequencyFiltered), glucoseEntries(from: fast))
    }

    /// - Parameter glucose: newest -> oldest
    private func glucoseEntries(from glucose: [BloodGlucose]) -> [OrefGlucoseRecord] {
        glucose.map { g in
            OrefGlucoseRecord(
                date: Int(g.dateString.timeIntervalSince1970 * 1000),
                dateString: g.dateString.ISO8601Format(),
                sgv: g.glucose,
                glucose: g.glucose,
                type: g.type,
                noise: g.noise,
            )
        }
    }

    private func readReservoir() -> Decimal {
        let reservoir: Decimal
        switch appCoordinator.pumpStatus.value?.reservoir {
        case let .units(units): reservoir = units
        case .aboveThreshold: reservoir = 100.0
        case nil: reservoir = 100.0
        }
        return reservoir
    }

    private func getAutotune(useAutotune: Bool) -> Profile? {
        useAutotune ? appCoordinator.autotune.value : nil
    }

    private func updateSuggestion(
        suggestion: inout Suggestion,
        preferences: Preferences,
        profile: Profile,
        currentTemp _: TempBasal,
        tdd: InsulinDistributionSnapshot?,
        settings: FreeAPSSettings,
        override: OverrideSnapshot?,
        aisfActive: Bool,
        aisfDisabledByNightTime: Bool
    ) {
        var reasonString = suggestion.reason
        let startIndex = reasonString.startIndex
        var aisf = false
        var totalDailyDose: Decimal?

        let parsedReason = parseReason(suggestion.reason)

        // Autosens.ratio / Dynamic Ratios
        if let isf = suggestion.sensitivityRatio {
            // TDD
            var tddString = ""
            if let tdd = tdd {
                let total = ((tdd.bolus ?? 0) as Decimal) + ((tdd.tempBasal ?? 0) as Decimal)
                totalDailyDose = total
                let round = round(Double(total * 10)) / 10
                let bolus = Int(((tdd.bolus ?? 0) as Decimal) * 100 / (total != 0 ? total : 1))
                tddString = ", Insulin 24h: \(round) U, \(bolus) % Bolus"
            }
            // Auto ISF
            if aisfActive {
                let reasons = profile.autoISFReasons ?? ""
                // if Auto ISF is not active...
                if !profile.iaps.autoisf
                {
                    reasonString.insert(
                        contentsOf: "Autosens Ratio: \(isf)" + tddString + ", \(reasons), ",
                        at: startIndex
                    )
                } else {
                    let insertedResons = "Auto ISF Ratio: \(isf)"
                    reasonString.insert(contentsOf: insertedResons + tddString + ", \(reasons), ", at: startIndex)
                }
                aisf = true
            } else {
                // Dynamic
                if preferences.useNewFormula {
                    var insertedResons = "Dynamic Ratio: \(isf)"
                    if preferences.sigmoid {
                        insertedResons += ", Sigmoid function"
                    } else {
                        insertedResons += ", Logarithmic function"
                    }
                    insertedResons += ", AF: \(preferences.adjustmentFactor)"
                    if preferences.enableDynamicCR {
                        insertedResons += ", Dynamic ISF/CR is: On/On"
                    } else {
                        insertedResons += ", Dynamic ISF/CR is: On/Off"
                    }

                    insertedResons += tddString + ", "

                    if aisfDisabledByNightTime {
                        debugAutoISF(settings: settings)
                        insertedResons += "Auto ISF disabled during nighttime" + ", "
                    }

                    reasonString.insert(contentsOf: insertedResons, at: startIndex)
                } else {
                    // Autosens
                    var comment = ""
                    if aisfDisabledByNightTime {
                        debugAutoISF(settings: settings)
                        comment = "Auto ISF disabled during nighttime" + ", "
                    }
                    reasonString.insert(contentsOf: "Autosens ratio: \(isf)" + tddString + ", " + comment, at: startIndex)
                }
            }

            // Include ISF before eventual adjustment
            if let old = profile.oldISF, let oldISF = "\(old)".toDecimal,
               let newISF = parsedReason["ISF"]?.toDecimal,
               oldISF != newISF
            {
                reasonString = reasonString.replacingOccurrences(of: "ISF:", with: "ISF: \(oldISF) →")
            }

            // Include CR before eventual adjustment
            if let old = profile.oldCR, let oldCR = "\(old)".toDecimal,
               let newCR = parsedReason["CR"]?.toDecimal,
               oldCR != newCR
            {
                reasonString = reasonString.replacingOccurrences(of: "CR:", with: "CR: \(oldCR) →")
            }

            // Before and after eventual Basal adjustment
            if let index = reasonString.firstIndex(of: ";"),
               let basalAdjustment = basalAdjustment(profile: profile, ratio: isf)
            {
                reasonString.insert(
                    contentsOf: basalAdjustment,
                    at: index
                )
            }
        }

        // Display either Target or Override (where target is included).

        if let targetGlucose = suggestion.targetBG, let override = override, override.enabled {
            var orString = ", Override: "
            if override.percentage != 100 {
                orString += (Self.formatter.string(from: override.percentage as NSNumber) ?? "")
            }
            if override.smbIsOff {
                orString += ". SMBs off"
            }
            orString += ". Target \(targetGlucose)"

            if let index = reasonString.firstIndex(of: ";") {
                reasonString.insert(contentsOf: orString, at: index)
            }
        } else if let target = suggestion.targetBG {
            if let index = reasonString.firstIndex(of: ";") {
                reasonString.insert(contentsOf: ", Target: \(target)", at: index)
            }
        }

        // SMB Delivery ratio
        if profile.smbDeliveryRatio != 0.5
        {
            let index = reasonString.firstIndex(of: ";") ?? reasonString.index(reasonString.startIndex, offsetBy: 0)
            reasonString.insert(contentsOf: ", SMB Ratio: \(profile.smbDeliveryRatio)", at: index)
        }

        // Middleware
        if let mw = profile.mw, mw != "Nothing changed"
        {
            let index = reasonString.firstIndex(of: ";") ?? reasonString.index(reasonString.startIndex, offsetBy: 0)
            reasonString.insert(contentsOf: ", Middleware: \(mw)", at: index)
        }

        // Auto ISF additional comments
        if aisf {
            let index = reasonString.endIndex
            reasonString.insert(contentsOf: "\n\nAuto ISF { \(profile.autoISFString ?? "") }", at: index)
        }

        suggestion.reason = reasonString

        let aisfReasons: String? = aisf ? "\(profile.autoISFReasons ?? "")" : nil
        suggestion.iaps = SuggestionExtraFields(
            aisfReasons: aisfReasons,
            maxSafeBasal: parsedReason["maxSafeBasal"]?.toDecimal,
            units: profile.outUnits,
            overrideActive: override?.enabled ?? false,
            totalDailyDose: totalDailyDose,
            isf: parsedReason["ISF"]?.toDecimal,
            cr: parsedReason["CR"]?.toDecimal,
            minPredBG: parsedReason["minPredBG"]?.toDecimal
        )
    }

    private func debugAutoISF(settings: FreeAPSSettings) {
        debug(
            .openAPS,
            "Auto ISF disabled during nighttime \(settings.nightTime.startHour):\(settings.nightTime.startMinute) - \(settings.nightTime.endHour):\(settings.nightTime.endMinute) ."
        )
    }

    private static let formatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 0
        return formatter
    }()

    private func overrideBasal(
        alteredProfile: Profile,
        oref0Suggestion: Suggestion
    ) -> Suggestion? {
        guard alteredProfile.setBasal ?? false,
              let basal_rate_is = alteredProfile.basalRate
        else { return nil }

        var returnSuggestion = oref0Suggestion
        let basal_rate = Decimal(basal_rate_is)

        returnSuggestion.rate = basal_rate
        returnSuggestion.duration = 30
        var reasonString = oref0Suggestion.reason
        let endIndex = reasonString.endIndex
        let insertedResons: String = reasonString + ". Basal Rate overridden to: \(basal_rate) U/h"
        reasonString.insert(contentsOf: insertedResons, at: endIndex)
        returnSuggestion.reason = reasonString

        return returnSuggestion
    }

    private func basalAdjustment(profile: Profile, ratio: Decimal) -> String? {
        let new = Decimal(profile.currentBasal)
        guard let old = profile.old_basal else { return nil }

        let adjusted = (new * ratio)
        let oldValue = Decimal(old).roundBolusIncrements(increment: 0.05)
        let newValue = adjusted.roundBolusIncrements(increment: 0.05)
        guard oldValue != newValue else { return nil }

        return ", Basal: \(oldValue) → \(newValue)"
    }

    /// If iob is less than one hour of negative insulin and keto protection active, then enact a small keto protection basal rate
    private func aisfBasal(
        ketoProtectSettings: KetoProtectSettings,
        settings: FreeAPSSettings,
        pumpSettings: PumpSettings,
        basal: Decimal,
        oref0Suggestion: Suggestion
    ) -> Suggestion? {
        guard settings.closedLoop else {
            return nil
        }

        guard basal > 0 else {
            return nil
        }

        var rate = basal
        var factor: Decimal = 1

        if ketoProtectSettings.variableKetoProtect {
            factor = min(
                Swift.max(ketoProtectSettings.ketoProtectBasalPercent, 5),
                50 // protectBasal as percentage can be between 5 and 50%
            )
            rate *= (factor / 100)
        }
        if ketoProtectSettings.ketoProtectAbsolut {
            // Protect Basal as absolute rate can be between 0 and 2 U/hr, but never more than max basal setting
            rate = min(Swift.max(ketoProtectSettings.ketoProtectBasalAbsolut, 0), 2)
        }

        var returnSuggestion = oref0Suggestion
        returnSuggestion.rate = min(rate, pumpSettings.maxBasal)
        returnSuggestion.duration = 30

        var reasonString = oref0Suggestion.reason
        let endIndex = reasonString.endIndex
        let insertedResons = reasonString + "\n\nKeto Protection Basal Rate Set: \(rate) U/h"
        debug(.openAPS, "Auto ISF Keto Protection: Basal rate \(rate) U/h set for 30 minutes.")
        reasonString.insert(contentsOf: insertedResons, at: endIndex)
        returnSuggestion.reason = reasonString

        return returnSuggestion
    }

    private func parseReason(_ reason: String) -> [String: String] {
        reason
            .split(separator: ",")
            .flatMap { part in part.split(separator: ";") }
            .reduce(into: [String: String]()) { acc, pair in
                let parts = pair.split(separator: ":", maxSplits: 1).map { String($0) }
                if parts.count == 2 {
                    acc[parts[0].trimmingCharacters(in: .whitespaces)] =
                        parts[1].trimmingCharacters(in: .whitespaces)
                }
            }
    }

    func iob(
        profile: Profile,
        pumpHistory: [PumpHistoryEvent],
        autosens: Autosens?,
        clock: Date,
    ) async throws -> [IOBEntry] {
        try await orefEngine.iob(
            profile: profile,
            pumpHistory: pumpHistory,
            autosens: autosens,
            clock: clock
        )
    }

    private func meal(
        profile: Profile,
        pumpHistory: [PumpHistoryEvent],
        basalProfile: [BasalProfileEntry],
        carbs: [CarbsEntry],
        glucose: [OrefGlucoseRecord],
        temporaryCarbs: CarbsEntry?,
        clock: Date
    ) async throws -> RecentCarbs {
        try await orefEngine.meal(
            profile: profile,
            pumpHistory: pumpHistory,
            basalProfile: basalProfile,
            carbs: carbs,
            glucose: glucose,
            temporaryCarbs: temporaryCarbs,
            clock: clock,
        )
    }

    private func autotuneFull(
        profile: Profile,
        pumpProfile: Profile,
        pumpHistory: [PumpHistoryEvent],
        glucose: [OrefGlucoseRecord],
        carbs: [CarbsEntry],
        categorizeUamAsBasal: Bool,
        tuneInsulinCurve: Bool,
        previousAutotuneResult: Profile
    ) async throws -> Profile {
        try await orefEngine.autotune(
            profile: profile,
            pumpProfile: pumpProfile,
            pumpHistory: pumpHistory,
            glucose: glucose,
            carbs: carbs,
            categorizeUamAsBasal: categorizeUamAsBasal,
            tuneInsulinCurve: tuneInsulinCurve,
            previousAutotuneResult: previousAutotuneResult
        )
    }

    private func determineBasal(
        profile: Profile,
        glucose: [OrefGlucoseRecord],
        pumpHistory: [PumpHistoryEvent], // TODO: pumpHistory not used in prepare
        currentTemp: TempBasal,
        iob: [IOBEntry],
        autosens: Autosens?,
        meal: RecentCarbs,
        microBolusAllowed: Bool,
        reservoir: Decimal,
        clock: Date
    ) async throws -> Suggestion {
        try await orefEngine.determineBasal(
            profile: profile,
            glucose: glucose,
            pumpHistory: pumpHistory,
            currentTemp: currentTemp,
            iob: iob,
            autosens: autosens,
            meal: meal,
            microBolusAllowed: microBolusAllowed,
            reservoir: reservoir,
            clock: clock
        )
    }

    private func autosens(
        profile: Profile,
        glucose: [OrefGlucoseRecord],
        pumpHistory: [PumpHistoryEvent],
        basalProfile: [BasalProfileEntry],
        carbs: [CarbsEntry],
        tempTargets: [TempTarget],
        clock: Date
    ) async throws -> Autosens {
        try await orefEngine.autosens(
            profile: profile,
            glucose: glucose,
            pumpHistory: pumpHistory,
            basalProfile: basalProfile,
            carbs: carbs,
            tempTargets: tempTargets,
            clock: clock
        )
    }

    private func makeProfile(
        preferences: Preferences,
        pumpSettings: PumpSettings,
        bgTargets: BGTargets,
        basalProfile: [BasalProfileEntry],
        isf: InsulinSensitivities,
        carbRatio: CarbRatios,
        tempTargets: [TempTarget],
        model: String,
        autotune: Profile?,
        freeaps: FreeAPSSettings,
        dynamicVariables: DynamicVariables,
        settings: OrefSettings,
        clock: Date
    ) async throws -> Profile {
        try await orefEngine.makeProfile(
            preferences: preferences,
            pumpSettings: pumpSettings,
            bgTargets: bgTargets,
            basalProfile: basalProfile,
            isf: isf,
            carbRatio: carbRatio,
            tempTargets: tempTargets,
            model: model,
            autotune: autotune,
            freeaps: freeaps,
            dynamicVariables: dynamicVariables,
            settings: settings,
            clock: clock
        )
    }

    /// The middleware stage (`OrefMiddleware`), for every engine path alike.
    private func middleware(
        glucose: [OrefGlucoseRecord],
        currentTemp: TempBasal,
        iob: [IOBEntry],
        profile: Profile,
        autosens: Autosens?,
        meal: RecentCarbs,
        microBolusAllowed: Bool, // not passed to the middleware function
        reservoir: Decimal,
        clock: Date
    ) async throws -> Profile {
        try await OrefMiddleware.shared.apply(
            profile: profile,
            script: { [storage] in await Self.middlewareScript(storage: storage) },
            input: { profile in
                try MiddlewareInput(
                    glucose: glucose,
                    current_temp: currentTemp,
                    iob: iob,
                    profile: profile,
                    autosens: autosens,
                    meal: meal,
                    microbolus_allowed: microBolusAllowed,
                    reservoir: reservoir,
                    clock: clock
                ).jsonText()
            },
            stuck: { [appCoordinator] in
                info(.openAPS, OrefMiddleware.stuckMessage, type: .warning)
                appCoordinator.sendMiddlewareStuck()
            }
        )
    }

    private func autosisf(
        profile: Profile,
        glucose: [OrefGlucoseRecord],
        glucoseFast: [OrefGlucoseRecord]?,
        iob: [IOBEntry],
        autosens: Autosens?,
        pumpHistory: [PumpHistoryEvent],
        clock: Date
    ) async throws -> Profile {
        try await orefEngine.autosISF(
            profile: profile,
            glucose: glucose,
            glucoseFast: glucoseFast,
            iob: iob,
            autosens: autosens,
            pumpHistory: pumpHistory,
            clock: clock
        )
    }

    /// The user's saved middleware, else the one the app ships (which changes nothing).
    private static func middlewareScript(storage: FileStorage) async -> String? {
        if let body = await storage.retrieveRaw(OpenAPS.Middleware.determineBasal) {
            return body
        }
        return OrefMiddleware.bundledScript
    }
}

/// The middleware stage (`prepare/middleware.js`): the built-in steps (`IAPSAlgorithm.middlewareBefore` /
/// `middlewareAfter`) always, and between them the user's middleware function in JavaScriptCore
/// (`MiddlewareScriptRunner`) when it is on (`OpenAPS.Middleware.enabledKey`, missing: on).
///
/// Off, the script is not read and no runner or virtual machine is made; the profile goes through a JSON round
/// trip as it does through JavaScript, so the stages after it get the same values either way.
///
/// A function that throws gives its error as the reason, as in the bundle. A call that times out, fails outside
/// the function, or leaves a profile the app cannot read throws: the loop fails this cycle. A timeout also turns
/// middleware off (`stuck` is called once, by the call that turned it off), and the stuck runner is dropped.
final class OrefMiddleware: @unchecked Sendable {
    static let shared = OrefMiddleware()

    static let defaultTimeLimit: Duration = .seconds(10)

    static let stuckMessage = NSLocalizedString(
        "Your middleware script got stuck and has been turned off. Restart iAPS: the script may keep running in the background until then. You can turn it on again in the middleware editor.",
        comment: "Alert when the middleware script timed out"
    )

    /// The middleware the app ships (`javascript/middleware/determine_basal.js`), which changes nothing.
    static let bundledScript: String? = Foundation.Bundle.main
        .url(forResource: "javascript/\(OpenAPS.Middleware.determineBasal)", withExtension: "")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

    private let lock = NSLock()
    private let defaults: UserDefaults
    private let timeLimit: Duration
    private let makeRunner: @Sendable() -> MiddlewareScriptRunner
    private var runner: MiddlewareScriptRunner?

    init(
        defaults: UserDefaults = .standard,
        timeLimit: Duration = OrefMiddleware.defaultTimeLimit,
        makeRunner: @escaping @Sendable() -> MiddlewareScriptRunner = {
            MiddlewareScriptRunner(log: { line in
                if line.count > 3 { debug(.openAPS, "JavaScript log: \(line)") }
            })
        }
    ) {
        self.defaults = defaults
        self.timeLimit = timeLimit
        self.makeRunner = makeRunner
    }

    var isEnabled: Bool {
        defaults.object(forKey: OpenAPS.Middleware.enabledKey) as? Bool ?? true
    }

    /// Whether a runner is held (and with it, possibly, a virtual machine).
    var hasRunner: Bool {
        lock.withLock { runner != nil }
    }

    /// Drops the runner; the next call that needs one makes a new one.
    func discard() {
        lock.withLock { runner = nil }
    }

    /// - Parameters:
    ///   - script: the user's function's source; read only when middleware is on
    ///   - input: the `MiddlewareInput` JSON for the profile the step before gave
    ///   - stuck: tells the user middleware was turned off for a timeout
    func apply(
        profile: Profile,
        script: @Sendable() async -> String?,
        input: @Sendable(Profile) throws -> String,
        stuck: @Sendable() -> Void
    ) async throws -> Profile {
        let (before, beforeLog) = IAPSAlgorithm.middlewareBefore(profile)
        beforeLog.forEach { debug(.openAPS, $0) }

        guard isEnabled, let source = await script() else {
            discard()
            return try finish(Self.asReadFromJavaScript(before), reason: nil, dynamicVariablesUseNewFormula: false)
        }

        let runner = currentRunner()
        let output: MiddlewareScriptRunner.Output
        do {
            output = try await runner.run(source: source, inputJSON: input(before), timeLimit: timeLimit)
        } catch {
            warning(.openAPS, "middleware failed: \(error)")
            if case MiddlewareScriptRunner.Failure.timedOut = error, turnOffAfterTimeout(runner) {
                stuck()
            }
            throw error
        }
        let changed = try Profile.decodeFrom(jsonData: Data(output.profileJSON.utf8))
        return finish(changed, reason: output.reason, dynamicVariablesUseNewFormula: output.dynamicVariablesUseNewFormula)
    }

    private func finish(_ profile: Profile, reason: String?, dynamicVariablesUseNewFormula: Bool) -> Profile {
        let (after, afterLog) = IAPSAlgorithm.middlewareAfter(
            profile,
            reason: reason,
            dynamicVariablesUseNewFormula: dynamicVariablesUseNewFormula
        )
        afterLog.forEach { debug(.openAPS, $0) }
        return after
    }

    /// The profile as the app reads it back from JavaScript's `JSON.stringify`.
    static func asReadFromJavaScript(_ profile: Profile) throws -> Profile {
        let text = String(decoding: try JSONCoding.encoder.encode(profile), as: UTF8.self)
        return try JSONCoding.decoder.decode(
            Profile.self,
            from: Data(IAPSAlgorithm.jsonWithJavaScriptNumbers(text).utf8)
        )
    }

    private func currentRunner() -> MiddlewareScriptRunner {
        lock.withLock {
            if let runner { return runner }
            let made = makeRunner()
            runner = made
            return made
        }
    }

    /// Turns middleware off and drops `stuck`, which may still be running the script. True when this call
    /// turned it off: only the first of the calls stuck behind the same script tells the user.
    private func turnOffAfterTimeout(_ stuck: MiddlewareScriptRunner) -> Bool {
        lock.withLock {
            stuck.discard()
            if runner === stuck { runner = nil }
            guard defaults.object(forKey: OpenAPS.Middleware.enabledKey) as? Bool ?? true else { return false }
            defaults.set(false, forKey: OpenAPS.Middleware.enabledKey)
            return true
        }
    }
}
