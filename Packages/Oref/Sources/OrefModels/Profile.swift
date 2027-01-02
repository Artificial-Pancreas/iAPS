import Foundation

/// The oref profile: built by profile generation and passed to every later oref call.
public struct Profile: Codable, Sendable {
    public var maxIOB: Double = 0
    public var maxDailySafetyMultiplier: Double = 0
    public var currentBasalSafetyMultiplier: Double = 0
    public var autosensMax: Double = 0
    public var autosensMin: Double = 0
    public var rewindResetsAutosens: Bool = false
    public var highTemptargetRaisesSensitivity: Bool = false
    public var lowTemptargetLowersSensitivity: Bool = false
    public var sensitivityRaisesTarget: Bool = false
    public var resistanceLowersTarget: Bool = false
    public var exerciseMode: Bool = false
    public var halfBasalExerciseTarget: Double = 0
    public var maxCOB: Double = 0
    public var skipNeutralTemps: Bool = false
    public var min5mCarbImpact: Double = 0
    /// Hours a carb entry counts in COB; nil for the default (6).
    public var maxMealAbsorptionTime: Double?
    /// Half of the current deviation is the least each 5 minutes since a carb entry absorb; nil for true.
    public var cobApplyCurrentDeviation: Bool?
    public var autotuneISFAdjustmentFraction: Double = 0
    public var remainingCarbsFraction: Double = 0
    public var remainingCarbsCap: Double = 0
    public var enableUAM: Bool = false
    public var enableSMBWithCOB: Bool = false
    public var enableSMBWithTemptarget: Bool = false
    public var enableSMBAlways: Bool = false
    public var enableSMBAfterCarbs: Bool = false
    public var enableSMBHighBG: Bool = false
    public var enableSMBHighBGTarget: Double = 0
    public var allowSMBWithHighTemptarget: Bool = false
    public var maxSMBBasalMinutes: Double = 0
    public var maxUAMSMBBasalMinutes: Double = 0
    public var smbInterval: Double = 0
    public var bolusIncrement: Double = 0
    public var maxDeltaBGThreshold: Double = 0
    public var curve: InsulinCurve
    public var useCustomPeakTime: Bool = false
    public var insulinPeakTime: Double = 0
    public var carbsReqThreshold: Double = 0
    public var noisyCGMTargetMultiplier: Double = 0
    public var suspendZerosIOB: Bool = false
    public var model: String?
    public var basalProfile: [BasalProfileEntry] = []
    public var carbRatios: CarbRatios
    public var isfProfile: InsulinSensitivities
    public var outUnits: GlucoseUnits?
    public var dia: Double = 0
    public var maxDailyBasal: Double = 0
    public var maxBasal: Double = 0
    public var minBG: Double = 0
    public var maxBG: Double = 0
    public var temptargetSet: Bool?
    public var bgTargets: BGTargets
    public var thresholdSetting: Double = 0
    public var sens: Double = 0
    public var carbRatio: Double = 0
    public var currentBasal: Double = 0
    public var iaps: OrefSettings
    public var dynamicVariables: DynamicVariables
    public var oldCR: Double?
    public var oldISF: Double?
    public var old_basal: Double?
    public var setBasal: Bool?
    public var basalRate: Double?
    public var smbDeliveryRatio: Double = 0
    public var autoISFReasons: String?
    public var autoISFString: String?
    public var aisf: Double?
    public var microbolusAllowed: Bool?
    public var useNewFormula: Bool = false
    public var enableDynamicCR: Bool = false
    public var sigmoid: Bool = false
    public var adjustmentFactor: Double = 0
    public var weightPercentage: Double = 0
    public var type: String?
    public var mw: String? // middleware return string

    public var createdAt: Date? // for autotune

    public init(
        maxIOB: Double = 0,
        maxDailySafetyMultiplier: Double = 0,
        currentBasalSafetyMultiplier: Double = 0,
        autosensMax: Double = 0,
        autosensMin: Double = 0,
        rewindResetsAutosens: Bool = false,
        highTemptargetRaisesSensitivity: Bool = false,
        lowTemptargetLowersSensitivity: Bool = false,
        sensitivityRaisesTarget: Bool = false,
        resistanceLowersTarget: Bool = false,
        exerciseMode: Bool = false,
        halfBasalExerciseTarget: Double = 0,
        maxCOB: Double = 0,
        skipNeutralTemps: Bool = false,
        min5mCarbImpact: Double = 0,
        maxMealAbsorptionTime: Double? = nil,
        cobApplyCurrentDeviation: Bool? = nil,
        autotuneISFAdjustmentFraction: Double = 0,
        remainingCarbsFraction: Double = 0,
        remainingCarbsCap: Double = 0,
        enableUAM: Bool = false,
        enableSMBWithCOB: Bool = false,
        enableSMBWithTemptarget: Bool = false,
        enableSMBAlways: Bool = false,
        enableSMBAfterCarbs: Bool = false,
        enableSMBHighBG: Bool = false,
        enableSMBHighBGTarget: Double = 0,
        allowSMBWithHighTemptarget: Bool = false,
        maxSMBBasalMinutes: Double = 0,
        maxUAMSMBBasalMinutes: Double = 0,
        smbInterval: Double = 0,
        bolusIncrement: Double = 0,
        maxDeltaBGThreshold: Double = 0,
        curve: InsulinCurve,
        useCustomPeakTime: Bool = false,
        insulinPeakTime: Double = 0,
        carbsReqThreshold: Double = 0,
        noisyCGMTargetMultiplier: Double = 0,
        suspendZerosIOB: Bool = false,
        model: String? = nil,
        basalProfile: [BasalProfileEntry] = [],
        carbRatios: CarbRatios,
        isfProfile: InsulinSensitivities,
        outUnits: GlucoseUnits? = nil,
        dia: Double = 0,
        maxDailyBasal: Double = 0,
        maxBasal: Double = 0,
        minBG: Double = 0,
        maxBG: Double = 0,
        temptargetSet: Bool? = nil,
        bgTargets: BGTargets,
        thresholdSetting: Double = 0,
        sens: Double = 0,
        carbRatio: Double = 0,
        currentBasal: Double = 0,
        iaps: OrefSettings,
        dynamicVariables: DynamicVariables,
        oldCR: Double? = nil,
        oldISF: Double? = nil,
        old_basal: Double? = nil,
        setBasal: Bool? = nil,
        basalRate: Double? = nil,
        smbDeliveryRatio: Double = 0,
        autoISFReasons: String? = nil,
        autoISFString: String? = nil,
        aisf: Double? = nil,
        microbolusAllowed: Bool? = nil,
        useNewFormula: Bool = false,
        enableDynamicCR: Bool = false,
        sigmoid: Bool = false,
        adjustmentFactor: Double = 0,
        weightPercentage: Double = 0,
        type: String? = nil,
        mw: String? = nil,
        createdAt: Date? = nil
    ) {
        self.maxIOB = maxIOB
        self.maxDailySafetyMultiplier = maxDailySafetyMultiplier
        self.currentBasalSafetyMultiplier = currentBasalSafetyMultiplier
        self.autosensMax = autosensMax
        self.autosensMin = autosensMin
        self.rewindResetsAutosens = rewindResetsAutosens
        self.highTemptargetRaisesSensitivity = highTemptargetRaisesSensitivity
        self.lowTemptargetLowersSensitivity = lowTemptargetLowersSensitivity
        self.sensitivityRaisesTarget = sensitivityRaisesTarget
        self.resistanceLowersTarget = resistanceLowersTarget
        self.exerciseMode = exerciseMode
        self.halfBasalExerciseTarget = halfBasalExerciseTarget
        self.maxCOB = maxCOB
        self.skipNeutralTemps = skipNeutralTemps
        self.min5mCarbImpact = min5mCarbImpact
        self.maxMealAbsorptionTime = maxMealAbsorptionTime
        self.cobApplyCurrentDeviation = cobApplyCurrentDeviation
        self.autotuneISFAdjustmentFraction = autotuneISFAdjustmentFraction
        self.remainingCarbsFraction = remainingCarbsFraction
        self.remainingCarbsCap = remainingCarbsCap
        self.enableUAM = enableUAM
        self.enableSMBWithCOB = enableSMBWithCOB
        self.enableSMBWithTemptarget = enableSMBWithTemptarget
        self.enableSMBAlways = enableSMBAlways
        self.enableSMBAfterCarbs = enableSMBAfterCarbs
        self.enableSMBHighBG = enableSMBHighBG
        self.enableSMBHighBGTarget = enableSMBHighBGTarget
        self.allowSMBWithHighTemptarget = allowSMBWithHighTemptarget
        self.maxSMBBasalMinutes = maxSMBBasalMinutes
        self.maxUAMSMBBasalMinutes = maxUAMSMBBasalMinutes
        self.smbInterval = smbInterval
        self.bolusIncrement = bolusIncrement
        self.maxDeltaBGThreshold = maxDeltaBGThreshold
        self.curve = curve
        self.useCustomPeakTime = useCustomPeakTime
        self.insulinPeakTime = insulinPeakTime
        self.carbsReqThreshold = carbsReqThreshold
        self.noisyCGMTargetMultiplier = noisyCGMTargetMultiplier
        self.suspendZerosIOB = suspendZerosIOB
        self.model = model
        self.basalProfile = basalProfile
        self.carbRatios = carbRatios
        self.isfProfile = isfProfile
        self.outUnits = outUnits
        self.dia = dia
        self.maxDailyBasal = maxDailyBasal
        self.maxBasal = maxBasal
        self.minBG = minBG
        self.maxBG = maxBG
        self.temptargetSet = temptargetSet
        self.bgTargets = bgTargets
        self.thresholdSetting = thresholdSetting
        self.sens = sens
        self.carbRatio = carbRatio
        self.currentBasal = currentBasal
        self.iaps = iaps
        self.dynamicVariables = dynamicVariables
        self.oldCR = oldCR
        self.oldISF = oldISF
        self.old_basal = old_basal
        self.setBasal = setBasal
        self.basalRate = basalRate
        self.smbDeliveryRatio = smbDeliveryRatio
        self.autoISFReasons = autoISFReasons
        self.autoISFString = autoISFString
        self.aisf = aisf
        self.microbolusAllowed = microbolusAllowed
        self.useNewFormula = useNewFormula
        self.enableDynamicCR = enableDynamicCR
        self.sigmoid = sigmoid
        self.adjustmentFactor = adjustmentFactor
        self.weightPercentage = weightPercentage
        self.type = type
        self.mw = mw
        self.createdAt = createdAt
    }
}

extension Profile {
    private enum CodingKeys: String, CodingKey {
        case maxIOB = "max_iob"
        case maxDailySafetyMultiplier = "max_daily_safety_multiplier"
        case currentBasalSafetyMultiplier = "current_basal_safety_multiplier"
        case autosensMax = "autosens_max"
        case autosensMin = "autosens_min"
        case rewindResetsAutosens = "rewind_resets_autosens"
        case highTemptargetRaisesSensitivity = "high_temptarget_raises_sensitivity"
        case lowTemptargetLowersSensitivity = "low_temptarget_lowers_sensitivity"
        case sensitivityRaisesTarget = "sensitivity_raises_target"
        case resistanceLowersTarget = "resistance_lowers_target"
        case exerciseMode = "exercise_mode"
        case halfBasalExerciseTarget = "half_basal_exercise_target"
        case maxCOB
        case skipNeutralTemps = "skip_neutral_temps"
        case min5mCarbImpact = "min_5m_carbimpact"
        case maxMealAbsorptionTime = "max_meal_absorption_time"
        case cobApplyCurrentDeviation = "cob_apply_current_deviation"
        case autotuneISFAdjustmentFraction = "autotune_isf_adjustmentFraction"
        case remainingCarbsFraction
        case remainingCarbsCap
        case enableUAM
        case enableSMBWithCOB = "enableSMB_with_COB"
        case enableSMBWithTemptarget = "enableSMB_with_temptarget"
        case enableSMBAlways = "enableSMB_always"
        case enableSMBAfterCarbs = "enableSMB_after_carbs"
        case enableSMBHighBG = "enableSMB_high_bg"
        case enableSMBHighBGTarget = "enableSMB_high_bg_target"
        case allowSMBWithHighTemptarget = "allowSMB_with_high_temptarget"
        case maxSMBBasalMinutes
        case maxUAMSMBBasalMinutes
        case smbInterval = "SMBInterval"
        case bolusIncrement = "bolus_increment"
        case maxDeltaBGThreshold = "maxDelta_bg_threshold"
        case curve
        case useCustomPeakTime
        case insulinPeakTime
        case carbsReqThreshold
        case noisyCGMTargetMultiplier
        case suspendZerosIOB = "suspend_zeros_iob"
        case model
        case basalProfile = "basalprofile"
        case carbRatios = "carb_ratios"
        case isfProfile
        case outUnits = "out_units"
        case dia
        case maxDailyBasal = "max_daily_basal"
        case maxBasal = "max_basal"
        case minBG = "min_bg"
        case maxBG = "max_bg"
        case temptargetSet
        case bgTargets = "bg_targets"
        case thresholdSetting = "threshold_setting"
        case sens
        case carbRatio = "carb_ratio"
        case currentBasal = "current_basal"
        case iaps
        case dynamicVariables
        case oldCR = "old_cr"
        case oldISF = "old_isf"
        case old_basal
        case setBasal = "set_basal"
        case basalRate = "basal_rate"
        case smbDeliveryRatio = "smb_delivery_ratio"
        case autoISFReasons = "autoISFreasons"
        case autoISFString = "autoISFstring"
        case aisf
        case microbolusAllowed
        case useNewFormula
        case enableDynamicCR
        case sigmoid
        case adjustmentFactor
        case weightPercentage
        case type
        case mw
        case createdAt = "created_at"
    }
}
