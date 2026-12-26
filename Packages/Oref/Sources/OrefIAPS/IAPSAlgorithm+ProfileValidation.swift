import Foundation
import OrefModels

extension IAPSAlgorithm {
    /// Sanity bound on the magnitude of every input number; not a medical limit.
    static let inputMagnitudeLimit = 1_000_000

    /// Every number profile generation computes with must be finite and below `inputMagnitudeLimit` in
    /// magnitude, whether or not this run uses it. Not checked (passed through or unread): `settings`,
    /// `dynamicVariables`, `pumpSettings.maxBolus`, `preferences.updateInterval`.
    ///
    /// Checking unused numbers too is a decision: an out-of-range value fails the run even in an expired temp
    /// target or a schedule entry not in effect.
    static func validateInputs(
        preferences: Preferences,
        pumpSettings: PumpSettings,
        bgTargets: BGTargets,
        basalProfile: [BasalProfileEntry],
        isf: InsulinSensitivities,
        carbRatios: CarbRatios,
        tempTargets: [TempTarget],
        autotune: Profile?
    ) throws {
        let limit = Decimal(inputMagnitudeLimit)
        func require(_ field: String, _ values: [Decimal]) throws {
            guard values.allSatisfy({ !$0.isNaN && $0.magnitude < limit }) else {
                throw ProfileError.inputOutOfRange(field: field)
            }
        }

        try require("basalProfile.rate", basalProfile.map(\.rate))
        try require("bgTargets.low", bgTargets.targets.map(\.low))
        try require("bgTargets.high", bgTargets.targets.map(\.high))
        try require("isf.sensitivity", isf.sensitivities.map(\.sensitivity))
        try require("carbRatios.ratio", carbRatios.schedule.map(\.ratio))
        try require("tempTargets.targetTop", tempTargets.compactMap(\.targetTop))
        try require("tempTargets.targetBottom", tempTargets.compactMap(\.targetBottom))
        try require("tempTargets.duration", tempTargets.map(\.duration))
        try require("pumpSettings.insulinActionCurve", [pumpSettings.insulinActionCurve])
        try require("pumpSettings.maxBasal", [pumpSettings.maxBasal])

        if let autotune {
            try require("autotune.basalProfile.rate", autotune.basalProfile.map(\.rate))
            try require("autotune.isfProfile.sensitivity", autotune.isfProfile.sensitivities.map(\.sensitivity))
            guard autotune.carbRatio.isFinite, autotune.carbRatio.magnitude < Double(inputMagnitudeLimit) else {
                throw ProfileError.inputOutOfRange(field: "autotune.carbRatio")
            }
        }

        let preferenceNumbers: [(String, Decimal)] = [
            ("maxIOB", preferences.maxIOB),
            ("maxDailySafetyMultiplier", preferences.maxDailySafetyMultiplier),
            ("currentBasalSafetyMultiplier", preferences.currentBasalSafetyMultiplier),
            ("autosensMax", preferences.autosensMax),
            ("autosensMin", preferences.autosensMin),
            ("smbDeliveryRatio", preferences.smbDeliveryRatio),
            ("halfBasalExerciseTarget", preferences.halfBasalExerciseTarget),
            ("maxCOB", preferences.maxCOB),
            ("min5mCarbimpact", preferences.min5mCarbimpact),
            ("maxMealAbsorptionTime", preferences.maxMealAbsorptionTime),
            ("autotuneISFAdjustmentFraction", preferences.autotuneISFAdjustmentFraction),
            ("remainingCarbsFraction", preferences.remainingCarbsFraction),
            ("remainingCarbsCap", preferences.remainingCarbsCap),
            ("maxSMBBasalMinutes", preferences.maxSMBBasalMinutes),
            ("maxUAMSMBBasalMinutes", preferences.maxUAMSMBBasalMinutes),
            ("smbInterval", preferences.smbInterval),
            ("bolusIncrement", preferences.bolusIncrement),
            ("insulinPeakTime", preferences.insulinPeakTime),
            ("carbsReqThreshold", preferences.carbsReqThreshold),
            ("noisyCGMTargetMultiplier", preferences.noisyCGMTargetMultiplier),
            ("maxDeltaBGthreshold", preferences.maxDeltaBGthreshold),
            ("adjustmentFactor", preferences.adjustmentFactor),
            ("weightPercentage", preferences.weightPercentage),
            ("enableSMB_high_bg_target", preferences.enableSMB_high_bg_target),
            ("threshold_setting", preferences.threshold_setting)
        ]
        for (name, value) in preferenceNumbers {
            try require("preferences.\(name)", [value])
        }
    }
}
