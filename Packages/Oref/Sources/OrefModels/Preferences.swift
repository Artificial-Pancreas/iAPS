import Foundation

public struct Preferences: Codable, Equatable, Sendable {
    public var maxIOB: Decimal = 0
    public var maxDailySafetyMultiplier: Decimal = 3
    public var currentBasalSafetyMultiplier: Decimal = 4
    public var autosensMax: Decimal = 1.2
    public var autosensMin: Decimal = 0.7
    public var smbDeliveryRatio: Decimal = 0.5
    public var rewindResetsAutosens: Bool = true
    public var highTemptargetRaisesSensitivity: Bool = false
    public var lowTemptargetLowersSensitivity: Bool = false
    public var sensitivityRaisesTarget: Bool = false
    public var resistanceLowersTarget: Bool = false
    public var advTargetAdjustments: Bool = false
    public var exerciseMode: Bool = false
    public var halfBasalExerciseTarget: Decimal = 160
    public var maxCOB: Decimal = 120
    public var wideBGTargetRange: Bool = false
    public var skipNeutralTemps: Bool = false
    public var unsuspendIfNoTemp: Bool = false
    public var min5mCarbimpact: Decimal = 8
    /// Hours a carb entry counts in COB; the meal calculation holds it to 3...12.
    public var maxMealAbsorptionTime: Decimal = 6
    /// Half of the current deviation is the least each 5 minutes since a carb entry absorb.
    public var cobApplyCurrentDeviation: Bool = true
    public var autotuneISFAdjustmentFraction: Decimal = 1.0
    public var remainingCarbsFraction: Decimal = 1.0
    public var remainingCarbsCap: Decimal = 90
    public var enableUAM: Bool = false
    public var a52RiskEnable: Bool = false
    public var enableSMBWithCOB: Bool = false
    public var enableSMBWithTemptarget: Bool = false
    public var enableSMBAlways: Bool = false
    public var enableSMBAfterCarbs: Bool = false
    public var allowSMBWithHighTemptarget: Bool = false
    public var maxSMBBasalMinutes: Decimal = 30
    public var maxUAMSMBBasalMinutes: Decimal = 75
    public var smbInterval: Decimal = 3
    public var bolusIncrement: Decimal = 0.1
    public var curve: InsulinCurve = .rapidActing
    public var useCustomPeakTime: Bool = false
    public var insulinPeakTime: Decimal = 75
    public var carbsReqThreshold: Decimal = 1.0
    public var noisyCGMTargetMultiplier: Decimal = 1.3
    public var suspendZerosIOB: Bool = false
    public var timestamp: Date?
    public var maxDeltaBGthreshold: Decimal = 0.3
    public var adjustmentFactor: Decimal = 0.5
    public var sigmoid: Bool = false
    public var enableDynamicCR: Bool = false
    public var useNewFormula: Bool = false
    public var useWeightedAverage: Bool = false
    public var weightPercentage: Decimal = 0.65
    public var enableSMB_high_bg: Bool = false
    public var enableSMB_high_bg_target: Decimal = 110
    public var threshold_setting: Decimal = 65
    public var updateInterval: Decimal = 20

    public init(
        maxIOB: Decimal = 0,
        maxDailySafetyMultiplier: Decimal = 3,
        currentBasalSafetyMultiplier: Decimal = 4,
        autosensMax: Decimal = 1.2,
        autosensMin: Decimal = 0.7,
        smbDeliveryRatio: Decimal = 0.5,
        rewindResetsAutosens: Bool = true,
        highTemptargetRaisesSensitivity: Bool = false,
        lowTemptargetLowersSensitivity: Bool = false,
        sensitivityRaisesTarget: Bool = false,
        resistanceLowersTarget: Bool = false,
        advTargetAdjustments: Bool = false,
        exerciseMode: Bool = false,
        halfBasalExerciseTarget: Decimal = 160,
        maxCOB: Decimal = 120,
        wideBGTargetRange: Bool = false,
        skipNeutralTemps: Bool = false,
        unsuspendIfNoTemp: Bool = false,
        min5mCarbimpact: Decimal = 8,
        maxMealAbsorptionTime: Decimal = 6,
        cobApplyCurrentDeviation: Bool = true,
        autotuneISFAdjustmentFraction: Decimal = 1.0,
        remainingCarbsFraction: Decimal = 1.0,
        remainingCarbsCap: Decimal = 90,
        enableUAM: Bool = false,
        a52RiskEnable: Bool = false,
        enableSMBWithCOB: Bool = false,
        enableSMBWithTemptarget: Bool = false,
        enableSMBAlways: Bool = false,
        enableSMBAfterCarbs: Bool = false,
        allowSMBWithHighTemptarget: Bool = false,
        maxSMBBasalMinutes: Decimal = 30,
        maxUAMSMBBasalMinutes: Decimal = 75,
        smbInterval: Decimal = 3,
        bolusIncrement: Decimal = 0.1,
        curve: InsulinCurve = .rapidActing,
        useCustomPeakTime: Bool = false,
        insulinPeakTime: Decimal = 75,
        carbsReqThreshold: Decimal = 1.0,
        noisyCGMTargetMultiplier: Decimal = 1.3,
        suspendZerosIOB: Bool = false,
        timestamp: Date? = nil,
        maxDeltaBGthreshold: Decimal = 0.3,
        adjustmentFactor: Decimal = 0.5,
        sigmoid: Bool = false,
        enableDynamicCR: Bool = false,
        useNewFormula: Bool = false,
        useWeightedAverage: Bool = false,
        weightPercentage: Decimal = 0.65,
        enableSMB_high_bg: Bool = false,
        enableSMB_high_bg_target: Decimal = 110,
        threshold_setting: Decimal = 65,
        updateInterval: Decimal = 20
    ) {
        self.maxIOB = maxIOB
        self.maxDailySafetyMultiplier = maxDailySafetyMultiplier
        self.currentBasalSafetyMultiplier = currentBasalSafetyMultiplier
        self.autosensMax = autosensMax
        self.autosensMin = autosensMin
        self.smbDeliveryRatio = smbDeliveryRatio
        self.rewindResetsAutosens = rewindResetsAutosens
        self.highTemptargetRaisesSensitivity = highTemptargetRaisesSensitivity
        self.lowTemptargetLowersSensitivity = lowTemptargetLowersSensitivity
        self.sensitivityRaisesTarget = sensitivityRaisesTarget
        self.resistanceLowersTarget = resistanceLowersTarget
        self.advTargetAdjustments = advTargetAdjustments
        self.exerciseMode = exerciseMode
        self.halfBasalExerciseTarget = halfBasalExerciseTarget
        self.maxCOB = maxCOB
        self.wideBGTargetRange = wideBGTargetRange
        self.skipNeutralTemps = skipNeutralTemps
        self.unsuspendIfNoTemp = unsuspendIfNoTemp
        self.min5mCarbimpact = min5mCarbimpact
        self.maxMealAbsorptionTime = maxMealAbsorptionTime
        self.cobApplyCurrentDeviation = cobApplyCurrentDeviation
        self.autotuneISFAdjustmentFraction = autotuneISFAdjustmentFraction
        self.remainingCarbsFraction = remainingCarbsFraction
        self.remainingCarbsCap = remainingCarbsCap
        self.enableUAM = enableUAM
        self.a52RiskEnable = a52RiskEnable
        self.enableSMBWithCOB = enableSMBWithCOB
        self.enableSMBWithTemptarget = enableSMBWithTemptarget
        self.enableSMBAlways = enableSMBAlways
        self.enableSMBAfterCarbs = enableSMBAfterCarbs
        self.allowSMBWithHighTemptarget = allowSMBWithHighTemptarget
        self.maxSMBBasalMinutes = maxSMBBasalMinutes
        self.maxUAMSMBBasalMinutes = maxUAMSMBBasalMinutes
        self.smbInterval = smbInterval
        self.bolusIncrement = bolusIncrement
        self.curve = curve
        self.useCustomPeakTime = useCustomPeakTime
        self.insulinPeakTime = insulinPeakTime
        self.carbsReqThreshold = carbsReqThreshold
        self.noisyCGMTargetMultiplier = noisyCGMTargetMultiplier
        self.suspendZerosIOB = suspendZerosIOB
        self.timestamp = timestamp
        self.maxDeltaBGthreshold = maxDeltaBGthreshold
        self.adjustmentFactor = adjustmentFactor
        self.sigmoid = sigmoid
        self.enableDynamicCR = enableDynamicCR
        self.useNewFormula = useNewFormula
        self.useWeightedAverage = useWeightedAverage
        self.weightPercentage = weightPercentage
        self.enableSMB_high_bg = enableSMB_high_bg
        self.enableSMB_high_bg_target = enableSMB_high_bg_target
        self.threshold_setting = threshold_setting
        self.updateInterval = updateInterval
    }
}

extension Preferences {
    private enum CodingKeys: String, CodingKey {
        case maxIOB = "max_iob"
        case maxDailySafetyMultiplier = "max_daily_safety_multiplier"
        case currentBasalSafetyMultiplier = "current_basal_safety_multiplier"
        case autosensMax = "autosens_max"
        case autosensMin = "autosens_min"
        case smbDeliveryRatio = "smb_delivery_ratio"
        case rewindResetsAutosens = "rewind_resets_autosens"
        case highTemptargetRaisesSensitivity = "high_temptarget_raises_sensitivity"
        case lowTemptargetLowersSensitivity = "low_temptarget_lowers_sensitivity"
        case sensitivityRaisesTarget = "sensitivity_raises_target"
        case resistanceLowersTarget = "resistance_lowers_target"
        case advTargetAdjustments = "adv_target_adjustments"
        case exerciseMode = "exercise_mode"
        case halfBasalExerciseTarget = "half_basal_exercise_target"
        case maxCOB
        case wideBGTargetRange = "wide_bg_target_range"
        case skipNeutralTemps = "skip_neutral_temps"
        case unsuspendIfNoTemp = "unsuspend_if_no_temp"
        case min5mCarbimpact = "min_5m_carbimpact"
        case maxMealAbsorptionTime = "max_meal_absorption_time"
        case cobApplyCurrentDeviation = "cob_apply_current_deviation"
        case autotuneISFAdjustmentFraction = "autotune_isf_adjustmentFraction"
        case remainingCarbsFraction
        case remainingCarbsCap
        case enableUAM
        case a52RiskEnable = "A52_risk_enable"
        case enableSMBWithCOB = "enableSMB_with_COB"
        case enableSMBWithTemptarget = "enableSMB_with_temptarget"
        case enableSMBAlways = "enableSMB_always"
        case enableSMBAfterCarbs = "enableSMB_after_carbs"
        case allowSMBWithHighTemptarget = "allowSMB_with_high_temptarget"
        case maxSMBBasalMinutes
        case maxUAMSMBBasalMinutes
        case smbInterval = "SMBInterval"
        case bolusIncrement = "bolus_increment"
        case curve
        case useCustomPeakTime
        case insulinPeakTime
        case carbsReqThreshold
        case noisyCGMTargetMultiplier
        case suspendZerosIOB = "suspend_zeros_iob"
        case maxDeltaBGthreshold = "maxDelta_bg_threshold"
        case adjustmentFactor
        case sigmoid
        case enableDynamicCR
        case useNewFormula
        case useWeightedAverage
        case weightPercentage
        case enableSMB_high_bg
        case enableSMB_high_bg_target
        case threshold_setting
        case updateInterval
    }

    /// Every key is required, except those of settings added since: preferences saved without them have the defaults.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        maxIOB = try container.decode(Decimal.self, forKey: .maxIOB)
        maxDailySafetyMultiplier = try container.decode(Decimal.self, forKey: .maxDailySafetyMultiplier)
        currentBasalSafetyMultiplier = try container.decode(Decimal.self, forKey: .currentBasalSafetyMultiplier)
        autosensMax = try container.decode(Decimal.self, forKey: .autosensMax)
        autosensMin = try container.decode(Decimal.self, forKey: .autosensMin)
        smbDeliveryRatio = try container.decode(Decimal.self, forKey: .smbDeliveryRatio)
        rewindResetsAutosens = try container.decode(Bool.self, forKey: .rewindResetsAutosens)
        highTemptargetRaisesSensitivity = try container.decode(Bool.self, forKey: .highTemptargetRaisesSensitivity)
        lowTemptargetLowersSensitivity = try container.decode(Bool.self, forKey: .lowTemptargetLowersSensitivity)
        sensitivityRaisesTarget = try container.decode(Bool.self, forKey: .sensitivityRaisesTarget)
        resistanceLowersTarget = try container.decode(Bool.self, forKey: .resistanceLowersTarget)
        advTargetAdjustments = try container.decode(Bool.self, forKey: .advTargetAdjustments)
        exerciseMode = try container.decode(Bool.self, forKey: .exerciseMode)
        halfBasalExerciseTarget = try container.decode(Decimal.self, forKey: .halfBasalExerciseTarget)
        maxCOB = try container.decode(Decimal.self, forKey: .maxCOB)
        wideBGTargetRange = try container.decode(Bool.self, forKey: .wideBGTargetRange)
        skipNeutralTemps = try container.decode(Bool.self, forKey: .skipNeutralTemps)
        unsuspendIfNoTemp = try container.decode(Bool.self, forKey: .unsuspendIfNoTemp)
        min5mCarbimpact = try container.decode(Decimal.self, forKey: .min5mCarbimpact)
        maxMealAbsorptionTime = try container.decodeIfPresent(Decimal.self, forKey: .maxMealAbsorptionTime) ?? 6
        cobApplyCurrentDeviation = try container.decodeIfPresent(Bool.self, forKey: .cobApplyCurrentDeviation) ?? true
        autotuneISFAdjustmentFraction = try container.decode(Decimal.self, forKey: .autotuneISFAdjustmentFraction)
        remainingCarbsFraction = try container.decode(Decimal.self, forKey: .remainingCarbsFraction)
        remainingCarbsCap = try container.decode(Decimal.self, forKey: .remainingCarbsCap)
        enableUAM = try container.decode(Bool.self, forKey: .enableUAM)
        a52RiskEnable = try container.decode(Bool.self, forKey: .a52RiskEnable)
        enableSMBWithCOB = try container.decode(Bool.self, forKey: .enableSMBWithCOB)
        enableSMBWithTemptarget = try container.decode(Bool.self, forKey: .enableSMBWithTemptarget)
        enableSMBAlways = try container.decode(Bool.self, forKey: .enableSMBAlways)
        enableSMBAfterCarbs = try container.decode(Bool.self, forKey: .enableSMBAfterCarbs)
        allowSMBWithHighTemptarget = try container.decode(Bool.self, forKey: .allowSMBWithHighTemptarget)
        maxSMBBasalMinutes = try container.decode(Decimal.self, forKey: .maxSMBBasalMinutes)
        maxUAMSMBBasalMinutes = try container.decode(Decimal.self, forKey: .maxUAMSMBBasalMinutes)
        smbInterval = try container.decode(Decimal.self, forKey: .smbInterval)
        bolusIncrement = try container.decode(Decimal.self, forKey: .bolusIncrement)
        curve = try container.decode(InsulinCurve.self, forKey: .curve)
        useCustomPeakTime = try container.decode(Bool.self, forKey: .useCustomPeakTime)
        insulinPeakTime = try container.decode(Decimal.self, forKey: .insulinPeakTime)
        carbsReqThreshold = try container.decode(Decimal.self, forKey: .carbsReqThreshold)
        noisyCGMTargetMultiplier = try container.decode(Decimal.self, forKey: .noisyCGMTargetMultiplier)
        suspendZerosIOB = try container.decode(Bool.self, forKey: .suspendZerosIOB)
        maxDeltaBGthreshold = try container.decode(Decimal.self, forKey: .maxDeltaBGthreshold)
        adjustmentFactor = try container.decode(Decimal.self, forKey: .adjustmentFactor)
        sigmoid = try container.decode(Bool.self, forKey: .sigmoid)
        enableDynamicCR = try container.decode(Bool.self, forKey: .enableDynamicCR)
        useNewFormula = try container.decode(Bool.self, forKey: .useNewFormula)
        useWeightedAverage = try container.decode(Bool.self, forKey: .useWeightedAverage)
        weightPercentage = try container.decode(Decimal.self, forKey: .weightPercentage)
        enableSMB_high_bg = try container.decode(Bool.self, forKey: .enableSMB_high_bg)
        enableSMB_high_bg_target = try container.decode(Decimal.self, forKey: .enableSMB_high_bg_target)
        threshold_setting = try container.decode(Decimal.self, forKey: .threshold_setting)
        updateInterval = try container.decode(Decimal.self, forKey: .updateInterval)
    }
}

public enum InsulinCurve: String, Codable, Identifiable, CaseIterable, Sendable {
    case rapidActing = "rapid-acting"
    case ultraRapid = "ultra-rapid"
    case bilinear

    public var id: InsulinCurve { self }
}
