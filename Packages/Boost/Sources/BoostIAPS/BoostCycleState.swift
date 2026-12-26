import BoostCore
import Foundation

/// What Boost carries from one cycle to the next.
///
/// `v6.lastCycleScore` and `v6.scoreReadySinceMs` are not encoded (held in memory only, as upstream): after a
/// restart the sustained-score early confirm waits one more cycle. Nor is `tranche`: a restart drops a held
/// confirm remainder, as in AAPS.
public struct BoostCycleState: Codable, Equatable, Sendable {
    public var v6: V5PersistedState
    /// The hypo model's lookback buffer.
    public var mlRing: BoostMlFeatureBuilder.RingBuffer
    /// The hypo model's feature vector of the last cycle that scored it.
    public var lastHypoVector: [Double]?
    /// The identity of the override in use on the previous cycle; nil before the first cycle.
    public var lastOverrideKey: String?
    /// The sleep detector, the lie-in, post-exercise recovery and the step history; advanced only with "Use steps".
    public var environment: BoostEnvironmentState
    /// The meal-time learner's sessions (epoch ms, 60 days).
    public var mealTimes: MealTimeHistory
    /// The confirm tranche's hold; in memory only.
    public var tranche: BoostTrancheState

    public init(
        v6: V5PersistedState = V5PersistedState(),
        mlRing: BoostMlFeatureBuilder.RingBuffer = BoostMlFeatureBuilder.RingBuffer(),
        lastHypoVector: [Double]? = nil,
        lastOverrideKey: String? = nil,
        environment: BoostEnvironmentState = BoostEnvironmentState(),
        mealTimes: MealTimeHistory = MealTimeHistory(),
        tranche: BoostTrancheState = BoostTrancheState()
    ) {
        self.v6 = v6
        self.mlRing = mlRing
        self.lastHypoVector = lastHypoVector
        self.lastOverrideKey = lastOverrideKey
        self.environment = environment
        self.mealTimes = mealTimes
        self.tranche = tranche
    }

    enum CodingKeys: String, CodingKey {
        case v6
        case mlRing
        case lastHypoVector
        case lastOverrideKey
        case environment
        case mealTimes
    }

    /// A state saved before `environment` or `mealTimes` existed decodes with fresh ones.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        v6 = try c.decode(V5PersistedState.self, forKey: .v6)
        mlRing = try c.decode(BoostMlFeatureBuilder.RingBuffer.self, forKey: .mlRing)
        lastHypoVector = try c.decodeIfPresent([Double].self, forKey: .lastHypoVector)
        lastOverrideKey = try c.decodeIfPresent(String.self, forKey: .lastOverrideKey)
        environment = (try? c.decodeIfPresent(BoostEnvironmentState.self, forKey: .environment)) ?? BoostEnvironmentState()
        mealTimes = ((try? c.decodeIfPresent(MealTimeHistory.self, forKey: .mealTimes)) ?? nil) ?? MealTimeHistory()
        tranche = BoostTrancheState()
    }

    /// JSON has no NaN or infinity: a hypo vector holding one is left out, and so is a lookback snapshot.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(v6, forKey: .v6)
        var ring = mlRing
        ring.snapshots.removeAll { !$0.isFinite }
        try c.encode(ring, forKey: .mlRing)
        try c.encodeIfPresent(lastHypoVector.flatMap { $0.allSatisfy(\.isFinite) ? $0 : nil }, forKey: .lastHypoVector)
        try c.encodeIfPresent(lastOverrideKey, forKey: .lastOverrideKey)
        try c.encode(environment, forKey: .environment)
        try c.encode(mealTimes, forKey: .mealTimes)
    }

    public static let initial = BoostCycleState()

    /// Forget everything: the next cycle starts as the first.
    public mutating func clear() {
        self = .initial
    }
}

private extension BoostMlFeatureBuilder.CycleSnapshot {
    var isFinite: Bool {
        [ts, cgmMgdl, iobIob, iobActivity, sugEventualBG, recentSmbUnits60m, sugMinDelta].allSatisfy(\.isFinite)
    }
}

/// The step-driven rules' state between cycles. Epoch ms.
public struct BoostEnvironmentState: Codable, Equatable, Sendable {
    public var sleep: SleepDetectorState
    public var sleepHistory: SleepHistoryTracker.History
    /// The detector's last exit at the end of its hold window (the gate's boundary-exit hold).
    public var lastBoundaryExitMs: Double?
    /// The last wake on steps: the detector's step wakes and the lie-in's clearing steps.
    public var lastGenuineWakeMs: Double
    /// The meal model's score of the previous cycle: the detector runs before this cycle's.
    public var lastMlMealLikely: Double?
    public var recovery: RecoveryState
    /// The exercise state of the last exercising cycle: the type of an exercise that ends.
    public var lastExerciseState: ExerciseState
    /// Complete days' step totals (the activity-load shadow).
    public var stepHistory: ActivityLoadTracker.StepHistory
    /// The last cycle in a lie-in; nil once it ends. A cycle without counts carries it on.
    public var lieInMs: Double?
    /// When Boost last asked for its own recovery temp target (`BoostRecoveryTarget`); nil before the first.
    public var recoveryTtStartMs: Double?
    /// The previous cycle with steps on; nil before the first.
    public var lastCycleMs: Double?

    public init(
        sleep: SleepDetectorState = SleepDetectorState(),
        sleepHistory: SleepHistoryTracker.History = SleepHistoryTracker.History(),
        lastBoundaryExitMs: Double? = nil,
        lastGenuineWakeMs: Double = 0,
        lastMlMealLikely: Double? = nil,
        recovery: RecoveryState = RecoveryState(),
        lastExerciseState: ExerciseState = .active,
        stepHistory: ActivityLoadTracker.StepHistory = ActivityLoadTracker.StepHistory(),
        lieInMs: Double? = nil,
        recoveryTtStartMs: Double? = nil,
        lastCycleMs: Double? = nil
    ) {
        self.sleep = sleep
        self.sleepHistory = sleepHistory
        self.lastBoundaryExitMs = lastBoundaryExitMs
        self.lastGenuineWakeMs = lastGenuineWakeMs
        self.lastMlMealLikely = lastMlMealLikely
        self.recovery = recovery
        self.lastExerciseState = lastExerciseState
        self.stepHistory = stepHistory
        self.lieInMs = lieInMs
        self.recoveryTtStartMs = recoveryTtStartMs
        self.lastCycleMs = lastCycleMs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = BoostEnvironmentState()
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
        }
        sleep = value(.sleep, d.sleep)
        sleepHistory = value(.sleepHistory, d.sleepHistory)
        lastBoundaryExitMs = (try? c.decodeIfPresent(Double.self, forKey: .lastBoundaryExitMs)) ?? nil
        lastGenuineWakeMs = value(.lastGenuineWakeMs, d.lastGenuineWakeMs)
        lastMlMealLikely = (try? c.decodeIfPresent(Double.self, forKey: .lastMlMealLikely)) ?? nil
        recovery = value(.recovery, d.recovery)
        lastExerciseState = value(.lastExerciseState, d.lastExerciseState)
        stepHistory = value(.stepHistory, d.stepHistory)
        lieInMs = (try? c.decodeIfPresent(Double.self, forKey: .lieInMs)) ?? nil
        recoveryTtStartMs = (try? c.decodeIfPresent(Double.self, forKey: .recoveryTtStartMs)) ?? nil
        lastCycleMs = (try? c.decodeIfPresent(Double.self, forKey: .lastCycleMs)) ?? nil
    }
}
