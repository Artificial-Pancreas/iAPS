import BoostCore
import Foundation

/// The gate, the sleep detector, the lie-in, the activity classification, post-exercise recovery and the
/// activity-load shadow for one cycle, from the phone's steps and the clock (no heart rate).
struct BoostEnvironmentResult {
    var inNightWindow: Bool
    var boostActive: Bool
    var gateClosedBy: String?
    /// Night mode's sleep input: the detector reads PRE_SLEEP or SLEEPING.
    var detectorAsleep: Bool
    /// Inside the lie-in window with fewer steps than the threshold, and no genuine wake this morning.
    var sleepInActive: Bool
    var autoBySleep: Bool
    /// V6's `asleep`: the detector reads SLEEPING.
    var v6Asleep: Bool
    /// The detector's state; awake without steps, when it does not run.
    var sleepState: SleepState
    var v6ExerciseActive: Bool
    var inPostExerciseWindow: Bool
    /// Multiplies the Standard dose cap and the Standard dose scale; 1 outside a recovery window.
    var recoveryScale: Double
    /// The profile % applied (100: none).
    var profilePercent: Double
    /// The activity state behind a profile % other than 100 ("inactive", "active"); nil at 100.
    var profileCause: String?
    /// The activity target, mg/dL; nil without one.
    var activityTarget: Double?
    var tags: [String]
    var state: BoostEnvironmentState
}

public enum BoostEnvironment {
    /// Detector wakes that count as getting up for the lie-in.
    static let genuineStepWakes: Set<String> = ["steps", "hr_steps", "pw_steps", "pw_hr_steps"]
    /// The detector's HR rules need a resting HR; without an HR feed they never apply.
    static let restingHrBpm = 60.0
    static let wakeHrHysteresisMin = 5
    static let hourMs = 3_600_000.0
    static let minuteMs = 60000.0
    /// How long after the last full step read the sleep detector's lie-in still counts steps as available: AAPS's
    /// `availableForLieIn` grace for its pulled step source (`WearStepSource.RESOLVE_GRACE_MS`).
    static let lieInStepGrace: TimeInterval = 30 * 60
    /// What closed the gate when a high target did: a temp target, or an override's target without one.
    static let highTempTargetCause = "high temp target"
    static let highOverrideTargetCause = "high override target"

    /// Days since 1970-01-01 in local time: the step history's day.
    public static func dayIndex(_ date: Date, timeZone: TimeZone) -> Int {
        let localMs = date.timeIntervalSince1970 * 1000 + Double(timeZone.secondsFromGMT(for: date)) * 1000
        return Int((localMs / 86_400_000).rounded(.down))
    }

    struct Inputs {
        var settings: BoostSettings
        var steps: BoostStepInput
        var lastStepRead: Date?
        var nowMs: Double
        var minuteOfDay: Int
        var clock: Date
        var timeZone: TimeZone
        /// The cause when a high temp or override target closes the gate (`BoostGate.highTargetClosesBoost`); nil when
        /// none does.
        var highTarget: String?
        /// Boost's own recovery temp target is running (`BoostRecoveryTarget.active`).
        var boostRecoveryTt = false
        /// 100 without an override percentage.
        var overridePercent: Double
    }

    static func evaluate(_ i: Inputs, state: BoostEnvironmentState) -> BoostEnvironmentResult {
        let s = i.settings
        let inNightWindow = BoostGate.inNightWindow(
            nowMinuteOfDay: i.minuteOfDay, startMinute: s.nightStartMinute, endMinute: s.nightEndMinute
        )

        guard s.useSteps else {
            // Steps off: the clock-window gate alone, and nothing advances.
            var open = BoostGate.isOpen(
                nightSleepPeriod: s.nightModeEnabled && inNightWindow, inNightWindow: inNightWindow,
                v6Active: true, detectorSleeping: false
            )
            var closedBy: String? = open ? nil : "night window"
            if open, let cause = i.highTarget {
                open = false
                closedBy = cause
            }
            return BoostEnvironmentResult(
                inNightWindow: inNightWindow, boostActive: open, gateClosedBy: closedBy, detectorAsleep: false,
                sleepInActive: false, autoBySleep: false, v6Asleep: false, sleepState: .awake, v6ExerciseActive: false,
                inPostExerciseWindow: false, recoveryScale: 1, profilePercent: 100, profileCause: nil, activityTarget: nil,
                tags: [],
                state: state
            )
        }

        var next = state
        next.lastCycleMs = i.nowMs
        var tags: [String] = []
        let counts = i.steps.counts
        // A lie-in's start and clearing and the activity rules decide only on this cycle's counts (AAPS `available`).
        let available = counts != nil
        // The detector's lie-in rides out a missed read shortly after a full one (AAPS `availableForLieIn`): sleep
        // cannot start again after night end, so one failed query would end it for the morning. A running lie-in
        // rides it out the same way.
        let lastReadAge = i.lastStepRead.map { i.clock.timeIntervalSince($0) }
        let lieInStepsAvailable = available || lastReadAge.map { abs($0) <= lieInStepGrace } ?? false
        switch i.steps {
        case let .counts(c): tags.append("steps \(c.steps5)/\(c.steps15)/\(c.steps30)/\(c.steps60)")
        case let .unavailable(reason): tags.append("steps unavailable (\(reason))")
        }
        if !available, lieInStepsAvailable, let age = lastReadAge {
            tags.append("last step read \(Int((max(age, 0) / 60).rounded(.down))) min ago")
        }
        let steps5 = counts?.steps5 ?? 0
        let steps15 = counts?.steps15 ?? 0
        let steps30 = counts?.steps30 ?? 0
        let steps60 = counts?.steps60 ?? 0

        // The sleep detector, on the learned window (start no earlier without HR, end only later)
        let learned = SleepHistoryTracker.aggregate(state.sleepHistory) { ms in
            Double(i.timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: ms / 1000))) * 1000
        }
        let nightStart = SleepHistoryTracker.effectiveNightStartMin(
            learned: learned.sleepStartMinAvg, configured: s.nightStartMinute, hrFeedPresent: false
        )
        let nightEnd = SleepHistoryTracker.clampToConfiguredBand(
            learned: learned.wakeMinAvg, configured: s.nightEndMinute, allowEarlier: false
        )
        let sleepInMin = Int(s.sleepInHours * 60)
        var sleep = SleepStateDetector.step(
            SleepDetectorInputs(
                hrReadings: [],
                restingHeartRate: restingHrBpm,
                steps15min: steps15,
                nowMinuteOfDay: i.minuteOfDay,
                nightStartMinute: nightStart,
                nightEndMinute: nightEnd,
                preSleepLeadMin: s.preSleepLeadMin,
                sleepHysteresisMin: s.sleepHysteresisMin,
                wakeHrHysteresisMin: wakeHrHysteresisMin,
                mlMealLikely: state.lastMlMealLikely,
                nowMs: i.nowMs,
                autoBySleep: s.nightModeAutoBySleep,
                stepsToday: -1,
                stepsTodayPhone: counts?.today ?? -1,
                sleepInStepsThreshold: s.sleepInSteps,
                sleepInWindowMin: sleepInMin,
                hrFeedPresent: false,
                stepsAvailable: lieInStepsAvailable
            ),
            state.sleep
        )
        if sleep.wakeReason == "boundary" { next.lastBoundaryExitMs = i.nowMs }
        if let reason = sleep.wakeReason, genuineStepWakes.contains(reason) { next.lastGenuineWakeMs = i.nowMs }
        if state.sleep.state != .sleeping, sleep.state == .sleeping {
            next.sleepHistory = SleepHistoryTracker.onSleepStart(next.sleepHistory, sleepStartMs: i.nowMs)
        } else if state.sleep.state == .sleeping, sleep.state != .sleeping {
            next.sleepHistory = SleepHistoryTracker.onWake(next.sleepHistory, wakeMs: i.nowMs, wakeReason: sleep.wakeReason)
        }
        // transient fields are not kept
        sleep.wakeReason = nil
        sleep.resumeBurstIgnored = false
        next.sleep = sleep

        // The night/sleep period and the boundary-exit hold
        let detectorAwake = sleep.state == .awake
        let nightSleepPeriodRaw: Bool
        if !s.nightModeEnabled {
            nightSleepPeriodRaw = false
        } else if s.nightStartMinute == s.nightEndMinute {
            nightSleepPeriodRaw = s.nightModeAutoBySleep && !detectorAwake
        } else {
            nightSleepPeriodRaw = inNightWindow || (s.nightModeAutoBySleep && !detectorAwake)
        }
        let signals = BoostGate.sleepSignals(
            state: sleep.state, nightSleepPeriodRaw: nightSleepPeriodRaw, nightModeEnabled: s.nightModeEnabled,
            autoBySleep: s.nightModeAutoBySleep, nowMs: i.nowMs, lastBoundaryExitMs: next.lastBoundaryExitMs,
            holdMin: BoostGate.boundaryExitHoldMin(sleepHysteresisMin: s.sleepHysteresisMin)
        )
        if !detectorAwake { tags.append("sleep \(sleep.state.rawValue)") }
        if signals.boundaryHold { tags.append("sleep hold") }

        var open = BoostGate.isOpen(
            nightSleepPeriod: signals.nightSleepPeriod, inNightWindow: inNightWindow, v6Active: true,
            detectorSleeping: signals.detectorSleeping
        )
        var closedBy: String? = open ? nil : (inNightWindow ? "night window" : "sleep")
        if open, let cause = i.highTarget {
            open = false
            closedBy = cause
        }

        // The lie-in, from the configured night end to the learned end plus the lie-in hours
        let window = LieIn.window(configuredEnd: s.nightEndMinute, learnedEnd: nightEnd, sleepInMin: sleepInMin)
        let inLieInWindow = window.map {
            BoostGate.inNightWindow(nowMinuteOfDay: i.minuteOfDay, startMinute: $0.start, endMinute: $0.end)
        } ?? false
        let measuredSleepIn = available && inLieInWindow && steps60 < s.sleepInSteps
        func wokeThisMorning() -> Bool {
            LieIn.wokeThisMorning(
                nowMs: i.nowMs, nowMinuteOfDay: i.minuteOfDay, learnedEnd: nightEnd, lastWakeMs: next.lastGenuineWakeMs
            )
        }
        // The first steps that clear the lie-in set the wake time; later steps do not move it.
        if !wokeThisMorning(), LieIn.clearedBySteps(
            stepsAvailable: available, nowMs: i.nowMs, nowMinuteOfDay: i.minuteOfDay, window: window,
            sleepInSteps: Double(s.sleepInSteps),
            counts: [LieIn.StepCount(endMs: i.nowMs, steps15: Double(steps15), steps60: Double(steps60))]
        ) {
            next.lastGenuineWakeMs = i.nowMs
        }
        let genuineWake = wokeThisMorning()
        // Without counts, a lie-in the previous cycle had, before or after getting up, carries on inside the window.
        let lieInHeld = !available && lieInStepsAvailable && inLieInWindow
            && state.lieInMs.map { abs(i.nowMs - $0) <= lieInStepGrace * 1000 } ?? false
        let stepLieIn = measuredSleepIn || lieInHeld
        next.lieInMs = stepLieIn ? i.nowMs : nil
        // A genuine wake this morning ends the lie-in for every reader: the gate, night mode and the inactivity hold.
        let sleepInActive = stepLieIn && !genuineWake
        let lieInEngages = sleepInActive && !(s.nightModeEnabled && s.nightModeAutoBySleep && signals.detectorSleeping)
        if open, lieInEngages {
            open = false
            closedBy = "lie-in"
        }
        if stepLieIn { tags.append(lieInEngages ? "lie-in" : "lie-in (woke)") }

        // Activity. A profile % only without an override percentage, as AAPS's only at a 100% profile.
        let activity = ActivityClassifier.classify(ActivityInputs(
            steps5: steps5, steps15: steps15, steps30: steps30, steps60: steps60,
            avgHeartRate: 0,
            inNightWindow: inNightWindow,
            asleep: signals.detectorAsleep,
            sleepInActive: sleepInActive,
            // The inactivity raise adds insulin: closed with the gate, and for the whole recovery window and on the cycle
            // a bout ends, read from the last cycle's recovery state.
            raiseGateOpen: RecoveryTarget.inactivityRaiseGateOpen(
                boostActive: open, boostRecoveryTt: i.boostRecoveryTt, recoveryEnabled: s.postExerciseEnabled,
                recoveryWindowEndMs: state.recovery.recoveryWindowEndMs, boutRunning: state.recovery.wasExerciseActive,
                nowMs: i.nowMs
            ),
            stepsAvailable: available,
            thresholds: ActivityThresholds(
                steps5: s.activitySteps5, steps15: s.activitySteps15, steps30: s.activitySteps30,
                steps60: s.activitySteps60, activityPct: s.activityPct,
                inactivitySteps: s.inactivityDetection ? s.inactivitySteps : 0, inactivityPct: s.inactivityPct
            )
        ))
        var activityState = activity.state
        var percent = activity.profilePercent
        if i.overridePercent != 100, percent != 100 {
            tags.append("activity \(percent.boostTag)% held (override \(i.overridePercent.boostTag)%)")
            percent = 100
            if activityState == .inactive { activityState = .normal }
        } else if percent != 100 {
            tags.append("activity \(activityState.rawValue) \(percent.boostTag)%")
        } else if activityState != .normal, activityState != .stepsUnknown {
            tags.append("activity \(activityState.rawValue)")
        }
        if let target = activity.targetBgMgdl { tags.append("activity target \(target.boostTag)") }

        // Post-exercise recovery, with the type of the exercise that ended
        let exercising = activity.exerciseActive
        let recovery = PostExerciseRecovery.step(
            nowMs: i.nowMs,
            exerciseActive: exercising,
            exerciseType: exercising ? activityState.rawValue : state.lastExerciseState.rawValue,
            config: PostExerciseConfig(
                recoveryHours: s.postExerciseHours,
                recoveryScale: s.postExerciseScale,
                minDurationMin: s.postExerciseMinDurationMin,
                enabled: s.postExerciseEnabled
            ),
            state: state.recovery
        )
        next.recovery = recovery.newState
        if s.postExerciseEnabled, exercising { next.lastExerciseState = activityState }
        if recovery.inRecoveryWindow { tags.append("recovery ×\(recovery.smbScale.boostTag)") }

        // The activity-load shadow: logged, never dosed
        let todayIndex = dayIndex(i.clock, timeZone: i.timeZone)
        if let totals = counts?.dailyTotals, !totals.isEmpty {
            next.stepHistory = ActivityLoadTracker.merge(
                next.stepHistory,
                totals: totals.map { .init(dayIndex: $0.dayIndex, steps: $0.steps, source: StepSourceResolver.iphone) },
                todayIndex: todayIndex
            )
        }
        let load = ActivityLoadTracker.compute(next.stepHistory, todayIndex: todayIndex)
        if let delta = load.wouldDeltaIsfPct { tags.append("load \(delta >= 0 ? "+" : "")\(delta.boostTag)% (shadow)") }

        return BoostEnvironmentResult(
            inNightWindow: inNightWindow,
            boostActive: open,
            gateClosedBy: closedBy,
            detectorAsleep: !detectorAwake,
            sleepInActive: sleepInActive,
            autoBySleep: s.nightModeAutoBySleep,
            v6Asleep: sleep.state == .sleeping,
            sleepState: sleep.state,
            v6ExerciseActive: exercising || activityState == .stress,
            inPostExerciseWindow: recovery.inRecoveryWindow,
            recoveryScale: recovery.smbScale,
            profilePercent: percent,
            profileCause: percent != 100 ? activityState.rawValue : nil,
            activityTarget: activity.targetBgMgdl,
            tags: tags,
            state: next
        )
    }
}

extension Double {
    /// Up to 2 decimals, no trailing zeros.
    var boostTag: String {
        String(format: "%.2f", self).replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
    }
}
