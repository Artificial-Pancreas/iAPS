import BoostCore
import Foundation

/// AAPS's anticipatory pre-meal target (`OpenAPSBoostPlugin`, step 7b): from the lead time before a meal time the
/// learner trusts until 45 minutes before it, the targets Boost doses to are lowered to the pre-meal target. Lower
/// only. Not during exercise or post-exercise recovery, in the night window, while the detector reads pre-sleep or
/// asleep, under a temp target or an override's target, or in the post-rescue window.
public enum BoostPreMeal {
    public struct Context: Sendable {
        public var nowMinuteOfDay: Int
        public var localOffsetMs: Double
        public var inNightWindow: Bool
        public var sleepState: SleepState
        public var exercising: Bool
        public var inRecovery: Bool
        public var tempTargetActive: Bool
        public var overrideTargetActive: Bool
        public var postRescueWindow: Bool
        /// The target Boost would dose to, mg/dL.
        public var currentTargetMgdl: Double
    }

    public struct Result: Equatable, Sendable {
        /// The target to dose to, mg/dL; nil leaves the targets.
        public var target: Double?
        /// The learner's history after dropping sessions inside the night window.
        public var history: MealTimeHistory
        /// The loop reason's part; nil when no learned meal time is near.
        public var reason: String?
        /// For the decision record: "72 (meal ~12:40 in 55 min)", "suppressed: temp target"; nil as `reason`.
        public var recordText: String?
    }

    public static func evaluate(settings s: BoostSettings, history: MealTimeHistory, _ c: Context) -> Result {
        guard s.v6PreMealTarget else { return Result(target: nil, history: history, reason: nil, recordText: nil) }
        let filtered = MealTimeLearner.withoutNightEvents(
            history, nightStartMin: s.nightStartMinute, nightEndMin: s.nightEndMinute, localOffsetMs: c.localOffsetMs
        )
        guard let hit = MealTimeLearner.preMealWindow(
            filtered, nowMin: c.nowMinuteOfDay, localOffsetMs: c.localOffsetMs, leadMaxMin: s.v6PreMealLeadMin
        ) else {
            return Result(target: nil, history: filtered, reason: nil, recordText: nil)
        }
        func suppressed(_ why: String) -> Result {
            Result(target: nil, history: filtered, reason: "V6 pre-meal SUPPRESSED (\(why)); ", recordText: "suppressed: \(why)")
        }
        if c.exercising { return suppressed("exercise") }
        if c.inRecovery { return suppressed("recovery") }
        if let why = MealTimeLearner.preMealTargetBlock(
            inNightWindow: c.inNightWindow,
            sleepState: c.sleepState,
            tempTargetActive: c.tempTargetActive,
            overrideTargetActive: c.overrideTargetActive,
            postRescueWindow: c.postRescueWindow,
            inPostExerciseRecovery: false
        ) {
            return suppressed(why)
        }
        let target = s.v6PreMealTargetMgdl
        let clock = String(format: "%02d:%02d", hit.mode.centreMin / 60, hit.mode.centreMin % 60)
        guard target < c.currentTargetMgdl else {
            return Result(
                target: nil, history: filtered,
                reason: "V6 pre-meal skipped (target \(whole(target)) ≥ current \(whole(c.currentTargetMgdl))); ",
                recordText: "not lower than \(whole(c.currentTargetMgdl.rounded()))"
            )
        }
        return Result(
            target: target, history: filtered,
            reason: "V6 pre-meal ACTIVE target=\(whole(target)) (learned ~\(clock), \(hit.minutesBeforeMeal)min before, " +
                "\(hit.mode.distinctDays)d); ",
            recordText: "\(BoostCycle.fmt(target)) (meal ~\(clock) in \(hit.minutesBeforeMeal) min)"
        )
    }

    /// A meal time the learner trusts.
    public struct LearnedTime: Equatable, Sendable {
        /// Minute of the local day.
        public var minuteOfDay: Int
        public var sessions: Int
        public var days: Int

        /// "12:40 (9 meals on 6 days)"
        public var text: String {
            String(format: "%02d:%02d", minuteOfDay / 60, minuteOfDay % 60) + " (\(sessions) meals on \(days) days)"
        }
    }

    /// The meal times the learner trusts now, outside the night window, and the sessions it holds.
    public static func learned(
        _ history: MealTimeHistory,
        settings s: BoostSettings,
        localOffsetMs: Double
    ) -> (times: [LearnedTime], sessions: Int) {
        let filtered = MealTimeLearner.withoutNightEvents(
            history, nightStartMin: s.nightStartMinute, nightEndMin: s.nightEndMinute, localOffsetMs: localOffsetMs
        )
        let times = MealTimeLearner.modes(filtered, localOffsetMs: localOffsetMs)
            .map { LearnedTime(minuteOfDay: $0.centreMin, sessions: $0.eventCount, days: $0.distinctDays) }
            .sorted { $0.minuteOfDay < $1.minuteOfDay }
        return (times, filtered.events.count)
    }

    /// Truncated to a whole number as `Int(x)` gives it; a value `Int` cannot hold as `BoostCycle.fmt` gives it.
    static func whole(_ x: Double) -> String {
        x.isFinite && abs(x) < 1E15 ? String(Int(x)) : BoostCycle.fmt(x)
    }
}
