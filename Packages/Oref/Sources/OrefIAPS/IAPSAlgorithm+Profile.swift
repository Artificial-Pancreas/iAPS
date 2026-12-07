import Foundation
import OrefCore
import OrefModels

public extension IAPSAlgorithm {
    /// The oref `Profile` at `clock` (iAPS `prepare/profile.js` and oref0 `lib/profile/index.js`), with schedules
    /// read in `timeZone`. `dynamicVariables` and `settings` (as `Profile.iaps`) are passed through.
    ///
    /// Differs from the JavaScript: inputs are validated first (`validateInputs`), carb ratios must be in grams,
    /// and basal rates are rounded in `Double` rather than through their decimal text — a rate with a 5 in the
    /// 4th decimal (0.5005) can land 0.001 away, and a non-zero rate below 1e-6 rounds to 0 instead of failing.
    /// By decision the validation covers numbers this run does not use: an expired temp target with an
    /// out-of-range value throws `ProfileError.inputOutOfRange`.
    static func makeProfile(
        preferences: Preferences,
        pumpSettings: PumpSettings,
        bgTargets: BGTargets,
        basalProfile: [BasalProfileEntry],
        isf: InsulinSensitivities,
        carbRatios: CarbRatios,
        tempTargets: [TempTarget],
        model: String,
        autotune: Profile?,
        onlyAutotuneBasals: Bool,
        dynamicVariables: DynamicVariables,
        settings: OrefSettings,
        clock: Date,
        timeZone: TimeZone
    ) throws -> Profile {
        let clock = LocalClock(now: clock, timeZone: timeZone)

        try validateInputs(
            preferences: preferences,
            pumpSettings: pumpSettings,
            bgTargets: bgTargets,
            basalProfile: basalProfile,
            isf: isf,
            carbRatios: carbRatios,
            tempTargets: tempTargets,
            autotune: autotune
        )
        guard carbRatios.units == .grams else { throw ProfileError.carbRatiosInExchanges }

        // MARK: prepare/profile.js

        guard let firstCarbRatio = carbRatios.schedule.first else { throw ProfileError.emptyCarbRatioSchedule }
        guard !firstCarbRatio.start.isEmpty, firstCarbRatio.ratio.double != 0 else {
            throw ProfileError.invalidFirstCarbRatioEntry
        }

        var targets = bgTargets.inMgdL()
        var isf = isf.inMgdL()
        var carbRatios = carbRatios

        let model = model.replacingOccurrences(of: "\"", with: "")

        var insulinPeakTime = preferences.insulinPeakTime.double
        switch preferences.curve {
        case .rapidActing:
            insulinPeakTime = preferences.useCustomPeakTime ? max(50, min(insulinPeakTime, 120)) : 75
        case .ultraRapid:
            insulinPeakTime = preferences.useCustomPeakTime ? max(35, min(insulinPeakTime, 100)) : 55
        case .bilinear:
            break
        }

        var basals = basalProfile
        if let autotune {
            basals = autotune.basalProfile
            if !onlyAutotuneBasals {
                // oref0: not unit-converted
                isf = autotune.isfProfile
            }
        }
        if let autotune, !onlyAutotuneBasals, autotune.carbRatio != 0 {
            // oref0: always the FIRST entry, whichever is in effect
            carbRatios = carbRatios.replacingRatio(at: 0, with: autotune.carbRatio)
        }

        // MARK: oref0 lib/profile/index.js — generate()

        let dia = pumpSettings.insulinActionCurve.double
        guard dia > 1 else { throw ProfileError.unsupportedDIA(dia) }

        // the lookup's zero-rate check sees the rates before rounding
        let currentBasal = try lookup { try ProfileLookup.basalRate(in: basals, at: clock) }

        let rates = basals.map { $0.rate.double.roundToScale(3) }
        let maxDailyBasal = try maxDailyBasal(rates: rates)
        let maxBasal = pumpSettings.maxBasal.double

        guard currentBasal != 0 else { throw ProfileError.unsupportedCurrentBasal(currentBasal) }
        guard maxDailyBasal != 0 else { throw ProfileError.unsupportedMaxDailyBasal(maxDailyBasal) }
        guard !(maxBasal < 0.1) else { throw ProfileError.unsupportedMaxBasal(maxBasal) }

        let range = try lookup { try ProfileLookup.targetRange(in: targets, tempTargets: tempTargets, at: clock) }
        // oref0: the entry in effect takes the range's values; then every entry is rounded
        targets = targets.replacingValues(with: targets.rounded(replacing: range))

        let sensitivity = try lookup { try ProfileLookup.sensitivity(in: isf, at: clock) }
        guard !(sensitivity.sensitivity < 5) else { throw ProfileError.unsupportedISF(sensitivity.sensitivity) }

        let carbRatio = try lookup { try ProfileLookup.carbRatio(in: carbRatios, at: clock) }

        return Profile(
            maxIOB: preferences.maxIOB.double,
            maxDailySafetyMultiplier: preferences.maxDailySafetyMultiplier.double,
            currentBasalSafetyMultiplier: preferences.currentBasalSafetyMultiplier.double,
            autosensMax: preferences.autosensMax.double,
            autosensMin: preferences.autosensMin.double,
            rewindResetsAutosens: preferences.rewindResetsAutosens,
            highTemptargetRaisesSensitivity: preferences.highTemptargetRaisesSensitivity,
            lowTemptargetLowersSensitivity: preferences.lowTemptargetLowersSensitivity,
            sensitivityRaisesTarget: preferences.sensitivityRaisesTarget,
            resistanceLowersTarget: preferences.resistanceLowersTarget,
            exerciseMode: preferences.exerciseMode,
            halfBasalExerciseTarget: preferences.halfBasalExerciseTarget.double,
            maxCOB: preferences.maxCOB.double,
            skipNeutralTemps: preferences.skipNeutralTemps,
            min5mCarbImpact: preferences.min5mCarbimpact.double,
            autotuneISFAdjustmentFraction: preferences.autotuneISFAdjustmentFraction.double,
            remainingCarbsFraction: preferences.remainingCarbsFraction.double,
            remainingCarbsCap: preferences.remainingCarbsCap.double,
            enableUAM: preferences.enableUAM,
            enableSMBWithCOB: preferences.enableSMBWithCOB,
            enableSMBWithTemptarget: preferences.enableSMBWithTemptarget,
            enableSMBAlways: preferences.enableSMBAlways,
            enableSMBAfterCarbs: preferences.enableSMBAfterCarbs,
            enableSMBHighBG: preferences.enableSMB_high_bg,
            enableSMBHighBGTarget: preferences.enableSMB_high_bg_target.double,
            allowSMBWithHighTemptarget: preferences.allowSMBWithHighTemptarget,
            maxSMBBasalMinutes: preferences.maxSMBBasalMinutes.double,
            maxUAMSMBBasalMinutes: preferences.maxUAMSMBBasalMinutes.double,
            smbInterval: preferences.smbInterval.double,
            bolusIncrement: preferences.bolusIncrement.double,
            maxDeltaBGThreshold: preferences.maxDeltaBGthreshold.double,
            curve: preferences.curve,
            useCustomPeakTime: preferences.useCustomPeakTime,
            insulinPeakTime: insulinPeakTime,
            carbsReqThreshold: preferences.carbsReqThreshold.double,
            noisyCGMTargetMultiplier: preferences.noisyCGMTargetMultiplier.double,
            suspendZerosIOB: preferences.suspendZerosIOB,
            model: model.isEmpty ? nil : model,
            basalProfile: zip(basals, rates).map { entry, rate in
                BasalProfileEntry(start: entry.start, minutes: entry.minutes, rate: rate.decimal)
            },
            carbRatios: carbRatios,
            isfProfile: isf,
            outUnits: targets.userPreferredUnits,
            dia: dia,
            maxDailyBasal: maxDailyBasal,
            maxBasal: maxBasal,
            minBG: range.minBG.roundHalfUp,
            maxBG: range.maxBG.roundHalfUp,
            temptargetSet: range.temptargetSet ? true : nil,
            bgTargets: targets,
            thresholdSetting: preferences.threshold_setting.double,
            sens: sensitivity.sensitivity,
            carbRatio: carbRatio.ratio,
            currentBasal: currentBasal,
            iaps: settings,
            dynamicVariables: dynamicVariables,
            smbDeliveryRatio: preferences.smbDeliveryRatio.double,
            useNewFormula: preferences.useNewFormula,
            enableDynamicCR: preferences.enableDynamicCR,
            sigmoid: preferences.sigmoid,
            adjustmentFactor: preferences.adjustmentFactor.double,
            weightPercentage: preferences.weightPercentage.double,
            type: "iAPS"
        )
    }

    /// `ProfileLookup.maxDailyBasal(in:)` over rates already rounded for the profile.
    private static func maxDailyBasal(rates: [Double]) throws -> Double {
        guard var max = rates.first else { throw ProfileError.emptyBasalSchedule }
        for rate in rates.dropFirst() where rate > max {
            max = rate
        }
        return max * 1000 / 1000
    }

    /// Rethrows a schedule lookup's error as the `ProfileError` of the same name.
    private static func lookup<Value>(_ body: () throws -> Value) throws -> Value {
        do {
            return try body()
        } catch let error as ProfileLookupError {
            throw ProfileError(error)
        }
    }
}

// MARK: - Numbers

extension Double {
    /// The double's shortest digits (`0.07`, not `0.07000000000000001024`).
    /// The `0` fallback is unreachable after `validateInputs`, except for a non-zero magnitude below 1e-112.
    var decimal: Decimal {
        guard isFinite, let decimal = Decimal(string: description, locale: posix), !decimal.isNaN else { return 0 }
        return decimal
    }
}

private let posix = Locale(identifier: "en_US_POSIX")

// MARK: - Schedule rewrites

private extension Decimal {
    var mmolInMgdL: Double {
        double * 18
    }
}

private extension BGTargets {
    func inMgdL() -> BGTargets {
        guard units == .mmolL else { return self }
        return BGTargets(
            units: .mgdL,
            userPreferredUnits: userPreferredUnits,
            targets: targets.map {
                BGTargetEntry(
                    low: $0.low.mmolInMgdL.decimal,
                    high: $0.high.mmolInMgdL.decimal,
                    start: $0.start,
                    offset: $0.offset
                )
            }
        )
    }

    /// Every entry's `low`/`high` rounded, the entry in effect taking the range's values first.
    func rounded(replacing range: ProfileLookup.TargetRange) -> [(low: Double, high: Double)] {
        targets.enumerated().map { index, entry in
            let low = index == range.index ? range.low : entry.low.double
            let high = index == range.index ? range.high : entry.high.double
            return (low.roundHalfUp, high.roundHalfUp)
        }
    }

    func replacingValues(with values: [(low: Double, high: Double)]) -> BGTargets {
        BGTargets(
            units: units,
            userPreferredUnits: userPreferredUnits,
            targets: zip(targets, values).map { entry, value in
                BGTargetEntry(low: value.low.decimal, high: value.high.decimal, start: entry.start, offset: entry.offset)
            }
        )
    }
}

private extension InsulinSensitivities {
    func inMgdL() -> InsulinSensitivities {
        guard units == .mmolL else { return self }
        return InsulinSensitivities(
            units: .mgdL,
            userPreferredUnits: userPreferredUnits,
            sensitivities: sensitivities.map {
                InsulinSensitivityEntry(sensitivity: $0.sensitivity.mmolInMgdL.decimal, offset: $0.offset, start: $0.start)
            }
        )
    }
}

private extension CarbRatios {
    func replacingRatio(at index: Int, with ratio: Double) -> CarbRatios {
        var schedule = schedule
        let entry = schedule[index]
        schedule[index] = CarbRatioEntry(start: entry.start, offset: entry.offset, ratio: ratio.decimal)
        return CarbRatios(units: units, schedule: schedule)
    }
}
