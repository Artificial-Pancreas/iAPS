import Foundation
import OrefModels

/// One cycle's inputs, as iAPS hands them to its own determine-basal.
public struct BoostCycleInputs: Sendable {
    /// The profile before iAPS's middleware stage (override and temp target in it). Boost takes the stage's
    /// built-in steps itself (`BoostInputAssembly.middlewareBuiltIns`), not the user's function.
    public var profile: Profile
    /// Newest first.
    public var glucose: [OrefGlucoseRecord]
    public var pumpHistory: [PumpHistoryEvent]
    public var currentTemp: TempBasal
    /// iAPS's IOB stage: the current tick first, one per 5 minutes.
    public var iob: [IOBEntry]
    public var autosens: Autosens?
    public var meal: RecentCarbs
    /// What iAPS passes its determine-basal (before the override's SMB schedule and night mode).
    public var microBolusAllowed: Bool
    public var pumpSettings: PumpSettings
    /// Identity of the override in use, nil without one.
    public var overrideKey: String?
    /// Auto ISF ran this cycle. Boost and Auto ISF exclude each other, so the decision is labelled.
    public var autoISFActive: Bool
    public var steps: BoostStepInput
    /// When the step counter last answered all four windows; nil before its first answer since launch. Lets the sleep
    /// detector's lie-in and a running lie-in ride out a missed read; it never stands in for this cycle's counts.
    public var lastStepRead: Date?
    /// The 14-day low gate, computed off the dosing path; nil (not computed) is closed.
    public var lowExposureGate: BoostLowExposureGate?
    /// The temp target running now, if any: Boost tells its own recovery target from one the person set.
    public var activeTempTarget: TempTarget?
    /// The newest manual glucose entry at or before `clock`, from the stored readings; nil without one. `glucose`
    /// loses a manual entry once a CGM reading follows it within the 5-minute spacing.
    public var lastManualGlucose: Date?
    public var clock: Date
    public var timeZone: TimeZone

    public init(
        profile: Profile,
        glucose: [OrefGlucoseRecord],
        pumpHistory: [PumpHistoryEvent],
        currentTemp: TempBasal,
        iob: [IOBEntry],
        autosens: Autosens?,
        meal: RecentCarbs,
        microBolusAllowed: Bool,
        pumpSettings: PumpSettings,
        overrideKey: String?,
        autoISFActive: Bool,
        steps: BoostStepInput = .off,
        lastStepRead: Date? = nil,
        lowExposureGate: BoostLowExposureGate? = nil,
        activeTempTarget: TempTarget? = nil,
        lastManualGlucose: Date? = nil,
        clock: Date,
        timeZone: TimeZone
    ) {
        self.profile = profile
        self.glucose = glucose
        self.pumpHistory = pumpHistory
        self.currentTemp = currentTemp
        self.iob = iob
        self.autosens = autosens
        self.meal = meal
        self.microBolusAllowed = microBolusAllowed
        self.pumpSettings = pumpSettings
        self.overrideKey = overrideKey
        self.autoISFActive = autoISFActive
        self.steps = steps
        self.lastStepRead = lastStepRead
        self.lowExposureGate = lowExposureGate
        self.activeTempTarget = activeTempTarget
        self.lastManualGlucose = lastManualGlucose
        self.clock = clock
        self.timeZone = timeZone
    }

    /// A finger-stick reading as iAPS stores it: a manual entry, or a meter entry downloaded from Nightscout.
    public static func isManualGlucoseType(_ type: String?) -> Bool {
        type == "Manual" || type == "mbg"
    }
}

/// The phone's step counts for the activity, sleep and lie-in rules. `unavailable` is a feed that did not answer,
/// where 0 steps is not evidence of rest.
public enum BoostStepInput: Equatable, Sendable {
    case unavailable(reason: String)
    case counts(BoostStepCounts)

    /// "Use steps" is off.
    public static let off = BoostStepInput.unavailable(reason: "off")

    public var isAvailable: Bool {
        if case .counts = self { return true }
        return false
    }

    public var counts: BoostStepCounts? {
        if case let .counts(counts) = self { return counts }
        return nil
    }
}

public struct BoostStepCounts: Equatable, Sendable {
    /// Steps in the last 5, 15, 30 and 60 minutes, up to the read.
    public var steps5: Int
    public var steps15: Int
    public var steps30: Int
    public var steps60: Int
    /// Since local midnight; nil when that query failed.
    public var today: Int?
    /// Complete local days, by `BoostEnvironment.dayIndex`.
    public var dailyTotals: [BoostDailySteps]

    public init(steps5: Int, steps15: Int, steps30: Int, steps60: Int, today: Int?, dailyTotals: [BoostDailySteps] = []) {
        self.steps5 = steps5
        self.steps15 = steps15
        self.steps30 = steps30
        self.steps60 = steps60
        self.today = today
        self.dailyTotals = dailyTotals
    }
}

public struct BoostDailySteps: Codable, Equatable, Sendable {
    public var dayIndex: Int
    public var steps: Int

    public init(dayIndex: Int, steps: Int) {
        self.dayIndex = dayIndex
        self.steps = steps
    }
}
