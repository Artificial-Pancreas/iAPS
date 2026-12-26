import Foundation

/// Boost's own settings, kept in their own file. Defaults are the AAPS Boost 6.4.5 defaults; glucose in mg/dL.
public struct BoostSettings: Codable, Equatable, Sendable {
    /// Boost doses: its decision replaces iAPS's determine-basal on every cycle Auto ISF is not in effect.
    public var enabled: Bool = false
    /// Run Boost after every loop cycle and log its decision next to the enacted one. Never doses.
    public var logOnly: Bool = false
    /// Keep the model log (the models' inputs and scores per cycle, 120 days) while Boost runs.
    public var keepModelLog: Bool = true

    // V1 tiers
    /// Largest Boost tier SMB, U.
    public var boostBolus: Double = 2.5
    /// Boost's IOB limit, U; the lower of this and max IOB applies.
    public var boostMaxIOB: Double = 12
    /// Share of insulin required a regular SMB delivers, %.
    public var boostInsulinReqPct: Double = 50
    public var boostScale: Double = 1
    /// Insulin required share at 108 mg/dL when the percent scale is on, %.
    public var boostPercentScale: Double = 200
    public var enableBoostPercentScale: Bool = true
    /// A temp target above `normalTargetMgdl`, or an override's target above it without one, closes the Boost gate
    /// unless this is on. Boost's own recovery target does not (`BoostRecoveryTarget`).
    public var allowBoostWithHighTempTarget: Bool = false
    public var normalTargetMgdl: Double = 99
    /// Sum of SMBs in the last 60 minutes at which further SMBs stop, U; 0 turns the cap off.
    public var cumulativeSmbCap60Min: Double = 10
    /// An override's percentage other than 100 is applied again inside Boost, as AAPS Boost applies a profile switch
    /// percentage: on ISF and basal (already scaled by iAPS's override, whichever parts it scales), Standard dose scale and
    /// the percent scale. Off, Boost's own percentage is 100 under an override.
    public var applyOverridePercent: Bool = true

    // Night window and night mode
    /// Minutes of the local day. The window closes the Boost gate whatever `nightModeEnabled` says; equal ends
    /// are an empty window.
    public var nightStartMinute: Int = 22 * 60
    public var nightEndMinute: Int = 7 * 60
    /// Inside the night window, SMBs off while glucose is below the profile target plus `nightModeBgOffsetMgdl`.
    public var nightModeEnabled: Bool = false
    public var nightModeBgOffsetMgdl: Double = 27
    public var nightModeDisableWithCob: Bool = false
    public var nightModeDisableWithLowTempTarget: Bool = false

    // V6 meal engine
    public var v6Aggression: Double = 1
    public var v6HypoCaution: Double = 1
    public var v6Sensitivity: Double = 1
    /// Largest CONFIRMED dose, U.
    public var v6ConfirmedCapU: Double = 2.5
    /// Largest COMMITTED and RECOVERING dose, U.
    public var v6CommittedCapU: Double = 0.5
    public var v6FastCarbConfirm: Bool = true
    public var v6AggressiveEarlyConfirm: Bool = false
    /// Early primer ceiling, U; 0 turns the primer off.
    public var v6PrimerCapU: Double = 0
    /// Route the primer as a temp basal, unless `v6PrimerBolusMode` forces the bolus.
    public var v6PrimerTempBasalFallback: Bool = false
    public var v6PrimerBolusMode: Bool = false
    /// Hold part of the confirmed dose back; one release test 7.5 to 30 minutes later decides on the rest.
    public var v6ConfirmTranche: Bool = false
    /// Share of the confirmed dose given at once.
    public var v6TrancheFraction: Double = 0.5
    /// The held part is released when the release probability is above this.
    public var v6TrancheThreshold: Double = 0.48
    /// The composed brake floor and the velocity-budget floor; each runs only while the 14-day low gate is open.
    public var v6ComposedFloor: Bool = false
    public var v6VelocityBudgetFloor: Bool = false
    /// Lower the target before a learned meal time.
    public var v6PreMealTarget: Bool = false
    public var v6PreMealTargetMgdl: Double = 72
    /// Minutes before a learned meal time the pre-meal window opens; it closes 45 minutes before.
    public var v6PreMealLeadMin: Int = 60

    // Activity (steps)
    /// Read the phone's step counter. Off: every activity, sleep and lie-in rule reads "steps unavailable" and
    /// the sleep detector does not run.
    public var useSteps: Bool = false
    /// Steps in the last 5, 15, 30 and 60 minutes above which the cycle is active; 0 turns a window off.
    public var activitySteps5: Int = 420
    public var activitySteps15: Int = 800
    public var activitySteps30: Int = 1200
    public var activitySteps60: Int = 1800
    /// Profile % while active (divides ISF, multiplies the current basal), %.
    public var activityPct: Double = 80
    public var inactivityDetection: Bool = true
    /// 60-minute steps below which the cycle is inactive.
    public var inactivitySteps: Int = 500
    /// Profile % while inactive, %.
    public var inactivityPct: Double = 130
    /// The morning lie-in: hours after the night end, and the 60-minute steps that end it; 0 hours is off.
    public var sleepInHours: Double = 2
    public var sleepInSteps: Int = 250
    public var postExerciseEnabled: Bool = false
    public var postExerciseHours: Double = 2
    /// SMB scale in the recovery window.
    public var postExerciseScale: Double = 0.5
    /// Minutes of exercise before its end opens a recovery window.
    public var postExerciseMinDurationMin: Int = 10
    /// The temp target Boost sets for a recovery window, mg/dL (`BoostRecoveryTarget`).
    public var postExerciseTargetMgdl: Double = 144
    /// Night mode also while the sleep detector reads asleep.
    public var nightModeAutoBySleep: Bool = false
    public var preSleepLeadMin: Int = 60
    public var sleepHysteresisMin: Int = 10

    // Derive from history on a schedule
    public var autoConfigSchedule: BoostAutoConfigSchedule.Kind = .off
    /// Minute of the local day the scheduled run is due.
    public var autoConfigMinute: Int = 4 * 60
    /// `Calendar` weekday, 1 = Sunday, for the weekly schedule.
    public var autoConfigWeekday: Int = 2
    /// A scheduled run applies AAPS's re-derivation rules unattended; off, it leaves a proposal for review.
    public var autoConfigApplyAutomatically: Bool = false

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = BoostSettings()
        // a missing key, or one that is not of its type, takes the default
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) throws -> T {
            ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
        }
        enabled = try value(.enabled, d.enabled)
        logOnly = try value(.logOnly, d.logOnly)
        keepModelLog = try value(.keepModelLog, d.keepModelLog)
        boostBolus = try value(.boostBolus, d.boostBolus)
        boostMaxIOB = try value(.boostMaxIOB, d.boostMaxIOB)
        boostInsulinReqPct = try value(.boostInsulinReqPct, d.boostInsulinReqPct)
        boostScale = try value(.boostScale, d.boostScale)
        boostPercentScale = try value(.boostPercentScale, d.boostPercentScale)
        enableBoostPercentScale = try value(.enableBoostPercentScale, d.enableBoostPercentScale)
        allowBoostWithHighTempTarget = try value(.allowBoostWithHighTempTarget, d.allowBoostWithHighTempTarget)
        normalTargetMgdl = try value(.normalTargetMgdl, d.normalTargetMgdl)
        cumulativeSmbCap60Min = try value(.cumulativeSmbCap60Min, d.cumulativeSmbCap60Min)
        applyOverridePercent = try value(.applyOverridePercent, d.applyOverridePercent)
        nightStartMinute = try value(.nightStartMinute, d.nightStartMinute)
        nightEndMinute = try value(.nightEndMinute, d.nightEndMinute)
        nightModeEnabled = try value(.nightModeEnabled, d.nightModeEnabled)
        nightModeBgOffsetMgdl = try value(.nightModeBgOffsetMgdl, d.nightModeBgOffsetMgdl)
        nightModeDisableWithCob = try value(.nightModeDisableWithCob, d.nightModeDisableWithCob)
        nightModeDisableWithLowTempTarget = try value(.nightModeDisableWithLowTempTarget, d.nightModeDisableWithLowTempTarget)
        v6Aggression = try value(.v6Aggression, d.v6Aggression)
        v6HypoCaution = try value(.v6HypoCaution, d.v6HypoCaution)
        v6Sensitivity = try value(.v6Sensitivity, d.v6Sensitivity)
        v6ConfirmedCapU = try value(.v6ConfirmedCapU, d.v6ConfirmedCapU)
        v6CommittedCapU = try value(.v6CommittedCapU, d.v6CommittedCapU)
        v6FastCarbConfirm = try value(.v6FastCarbConfirm, d.v6FastCarbConfirm)
        v6AggressiveEarlyConfirm = try value(.v6AggressiveEarlyConfirm, d.v6AggressiveEarlyConfirm)
        v6PrimerCapU = try value(.v6PrimerCapU, d.v6PrimerCapU)
        v6PrimerTempBasalFallback = try value(.v6PrimerTempBasalFallback, d.v6PrimerTempBasalFallback)
        v6PrimerBolusMode = try value(.v6PrimerBolusMode, d.v6PrimerBolusMode)
        v6ConfirmTranche = try value(.v6ConfirmTranche, d.v6ConfirmTranche)
        v6TrancheFraction = try value(.v6TrancheFraction, d.v6TrancheFraction)
        v6TrancheThreshold = try value(.v6TrancheThreshold, d.v6TrancheThreshold)
        v6ComposedFloor = try value(.v6ComposedFloor, d.v6ComposedFloor)
        v6VelocityBudgetFloor = try value(.v6VelocityBudgetFloor, d.v6VelocityBudgetFloor)
        v6PreMealTarget = try value(.v6PreMealTarget, d.v6PreMealTarget)
        v6PreMealTargetMgdl = try value(.v6PreMealTargetMgdl, d.v6PreMealTargetMgdl)
        v6PreMealLeadMin = try value(.v6PreMealLeadMin, d.v6PreMealLeadMin)
        useSteps = try value(.useSteps, d.useSteps)
        activitySteps5 = try value(.activitySteps5, d.activitySteps5)
        activitySteps15 = try value(.activitySteps15, d.activitySteps15)
        activitySteps30 = try value(.activitySteps30, d.activitySteps30)
        activitySteps60 = try value(.activitySteps60, d.activitySteps60)
        activityPct = try value(.activityPct, d.activityPct)
        inactivityDetection = try value(.inactivityDetection, d.inactivityDetection)
        inactivitySteps = try value(.inactivitySteps, d.inactivitySteps)
        inactivityPct = try value(.inactivityPct, d.inactivityPct)
        sleepInHours = try value(.sleepInHours, d.sleepInHours)
        sleepInSteps = try value(.sleepInSteps, d.sleepInSteps)
        postExerciseEnabled = try value(.postExerciseEnabled, d.postExerciseEnabled)
        postExerciseHours = try value(.postExerciseHours, d.postExerciseHours)
        postExerciseScale = try value(.postExerciseScale, d.postExerciseScale)
        postExerciseMinDurationMin = try value(.postExerciseMinDurationMin, d.postExerciseMinDurationMin)
        postExerciseTargetMgdl = try value(.postExerciseTargetMgdl, d.postExerciseTargetMgdl)
        nightModeAutoBySleep = try value(.nightModeAutoBySleep, d.nightModeAutoBySleep)
        preSleepLeadMin = try value(.preSleepLeadMin, d.preSleepLeadMin)
        sleepHysteresisMin = try value(.sleepHysteresisMin, d.sleepHysteresisMin)
        autoConfigSchedule = try value(.autoConfigSchedule, d.autoConfigSchedule)
        autoConfigMinute = try value(.autoConfigMinute, d.autoConfigMinute)
        autoConfigWeekday = try value(.autoConfigWeekday, d.autoConfigWeekday)
        autoConfigApplyAutomatically = try value(.autoConfigApplyAutomatically, d.autoConfigApplyAutomatically)
        self = clamped()
    }
}

/// The ranges Boost's settings are held to: AAPS Boost 6.4.5's preference limits. Glucose in mg/dL, times in
/// minutes of the local day.
public enum BoostSettingsLimits {
    public static let boostBolus = 0.1 ... 10.0
    public static let boostMaxIOB = 0.1 ... 12.0
    public static let boostInsulinReqPct = 30.0 ... 100.0
    public static let boostScale = 0.1 ... 3.0
    public static let boostPercentScale = 50.0 ... 500.0
    public static let normalTargetMgdl = 70.0 ... 120.0
    public static let cumulativeSmbCap60Min = 0.0 ... 10.0
    public static let minuteOfDay = 0 ... 1439
    public static let nightModeBgOffsetMgdl = 0.0 ... 90.0
    public static let v6Aggression = 0.7 ... 1.6
    public static let v6HypoCaution = 1.0 ... 2.0
    public static let v6Sensitivity = 0.8 ... 1.2
    public static let v6ConfirmedCapU = 0.0 ... 7.5
    public static let v6CommittedCapU = 0.0 ... 5.0
    public static let v6PrimerCapU = 0.0 ... 2.5
    public static let v6TrancheFraction = 0.3 ... 1.0
    public static let v6TrancheThreshold = 0.2 ... 0.8
    public static let v6PreMealTargetMgdl = 65.0 ... 90.0
    public static let v6PreMealLeadMin = 30 ... 90
    public static let activitySteps5 = 0 ... 5000
    public static let activitySteps = 0 ... 10000
    public static let activityPct = 30.0 ... 150.0
    public static let inactivitySteps = 0 ... 1000
    public static let inactivityPct = 100.0 ... 200.0
    public static let sleepInHours = 0.0 ... 18.0
    public static let sleepInSteps = 0 ... 1000
    public static let postExerciseHours = 0.5 ... 8.0
    public static let postExerciseScale = 0.0 ... 1.0
    public static let postExerciseMinDurationMin = 1 ... 120
    public static let postExerciseTargetMgdl = 90.0 ... 200.0
    public static let preSleepLeadMin = 0 ... 180
    public static let sleepHysteresisMin = 5 ... 30
    public static let weekday = 1 ... 7
}

public extension BoostSettings {
    /// Every value within `BoostSettingsLimits`; a value that is not finite takes the default.
    func clamped() -> BoostSettings {
        let d = BoostSettings()
        func clamp(_ value: Double, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
            value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : fallback
        }
        func clamp(_ value: Int, _ range: ClosedRange<Int>) -> Int {
            min(max(value, range.lowerBound), range.upperBound)
        }
        typealias L = BoostSettingsLimits
        var s = self
        s.boostBolus = clamp(boostBolus, L.boostBolus, d.boostBolus)
        s.boostMaxIOB = clamp(boostMaxIOB, L.boostMaxIOB, d.boostMaxIOB)
        s.boostInsulinReqPct = clamp(boostInsulinReqPct, L.boostInsulinReqPct, d.boostInsulinReqPct)
        s.boostScale = clamp(boostScale, L.boostScale, d.boostScale)
        s.boostPercentScale = clamp(boostPercentScale, L.boostPercentScale, d.boostPercentScale)
        s.normalTargetMgdl = clamp(normalTargetMgdl, L.normalTargetMgdl, d.normalTargetMgdl)
        s.cumulativeSmbCap60Min = clamp(cumulativeSmbCap60Min, L.cumulativeSmbCap60Min, d.cumulativeSmbCap60Min)
        s.nightStartMinute = clamp(nightStartMinute, L.minuteOfDay)
        s.nightEndMinute = clamp(nightEndMinute, L.minuteOfDay)
        s.nightModeBgOffsetMgdl = clamp(nightModeBgOffsetMgdl, L.nightModeBgOffsetMgdl, d.nightModeBgOffsetMgdl)
        s.v6Aggression = clamp(v6Aggression, L.v6Aggression, d.v6Aggression)
        s.v6HypoCaution = clamp(v6HypoCaution, L.v6HypoCaution, d.v6HypoCaution)
        s.v6Sensitivity = clamp(v6Sensitivity, L.v6Sensitivity, d.v6Sensitivity)
        s.v6ConfirmedCapU = clamp(v6ConfirmedCapU, L.v6ConfirmedCapU, d.v6ConfirmedCapU)
        s.v6CommittedCapU = clamp(v6CommittedCapU, L.v6CommittedCapU, d.v6CommittedCapU)
        s.v6PrimerCapU = clamp(v6PrimerCapU, L.v6PrimerCapU, d.v6PrimerCapU)
        s.v6TrancheFraction = clamp(v6TrancheFraction, L.v6TrancheFraction, d.v6TrancheFraction)
        s.v6TrancheThreshold = clamp(v6TrancheThreshold, L.v6TrancheThreshold, d.v6TrancheThreshold)
        s.v6PreMealTargetMgdl = clamp(v6PreMealTargetMgdl, L.v6PreMealTargetMgdl, d.v6PreMealTargetMgdl)
        s.v6PreMealLeadMin = clamp(v6PreMealLeadMin, L.v6PreMealLeadMin)
        s.activitySteps5 = clamp(activitySteps5, L.activitySteps5)
        s.activitySteps15 = clamp(activitySteps15, L.activitySteps)
        s.activitySteps30 = clamp(activitySteps30, L.activitySteps)
        s.activitySteps60 = clamp(activitySteps60, L.activitySteps)
        s.activityPct = clamp(activityPct, L.activityPct, d.activityPct)
        s.inactivitySteps = clamp(inactivitySteps, L.inactivitySteps)
        s.inactivityPct = clamp(inactivityPct, L.inactivityPct, d.inactivityPct)
        s.sleepInHours = clamp(sleepInHours, L.sleepInHours, d.sleepInHours)
        s.sleepInSteps = clamp(sleepInSteps, L.sleepInSteps)
        s.postExerciseHours = clamp(postExerciseHours, L.postExerciseHours, d.postExerciseHours)
        s.postExerciseScale = clamp(postExerciseScale, L.postExerciseScale, d.postExerciseScale)
        s.postExerciseMinDurationMin = clamp(postExerciseMinDurationMin, L.postExerciseMinDurationMin)
        s.postExerciseTargetMgdl = clamp(postExerciseTargetMgdl, L.postExerciseTargetMgdl, d.postExerciseTargetMgdl)
        s.preSleepLeadMin = clamp(preSleepLeadMin, L.preSleepLeadMin)
        s.sleepHysteresisMin = clamp(sleepHysteresisMin, L.sleepHysteresisMin)
        s.autoConfigMinute = clamp(autoConfigMinute, L.minuteOfDay)
        s.autoConfigWeekday = clamp(autoConfigWeekday, L.weekday)
        return s
    }

    /// The primer goes as a temp basal (else as an SMB).
    var primerAsTempBasal: Bool {
        get { v6PrimerTempBasalFallback && !v6PrimerBolusMode }
        set {
            v6PrimerTempBasalFallback = newValue
            v6PrimerBolusMode = !newValue
        }
    }

    /// The defaults, keeping whether Boost is enabled and whether it logs.
    func resetToDefaults() -> BoostSettings {
        var s = BoostSettings()
        s.enabled = enabled
        s.logOnly = logOnly
        s.keepModelLog = keepModelLog
        s.useSteps = useSteps
        s.autoConfigSchedule = autoConfigSchedule
        s.autoConfigMinute = autoConfigMinute
        s.autoConfigWeekday = autoConfigWeekday
        s.autoConfigApplyAutomatically = autoConfigApplyAutomatically
        return s
    }
}
