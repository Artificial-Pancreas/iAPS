@testable import BoostCore
import XCTest

/// Safety rules checked over every combination of the settings and inputs that differ between people
/// (the Trio counterpart of AAPS BoostConfigurationMatrixTest).
///
/// The defects that reached AAPS users in 2026 (the case series C1, C7 to C18) were not found by the
/// tests written with each change. Most showed only for a setting or a sensor state the developer's
/// own phone did not have (night mode off, no heart-rate feed, a person's own target), or where two
/// features met (a sleep state and a new target, a running temp and the primer). Each block here checks
/// the rule itself over the grid of those inputs, and a failure lists every failing combination.
///
/// Blocks b to f are here because their functions are in the core. Block a, the settings read path,
/// is hosted (TrioTests BoostSettingsMatrixTests) because Preferences is in the app. The block letters
/// are the ones `trio_matrix_mutations.py` maps failures to, so a renamed test needs the map changed.
///
/// What this does not check: that the app passes these functions the right values. The pre-meal
/// inputs have their own hosted test (BoostPreMealTargetTests); the activity monitor's wiring has none.
final class BoostConfigurationMatrixTests: XCTestCase {
    private let minute = 60000.0
    private let exitAt = 1_000_000_000_000.0
    /// The detector's 10-minute sleep hysteresis plus one five-minute cycle, written out rather than
    /// taken from `BoostGate.boundaryExitHoldMin`, so a hold shortened in the code is not also
    /// shortened in the expectation.
    private let holdMin = 15
    private var boundaryExits: [Double?] { [nil, exitAt - 5 * minute, exitAt - 60 * minute] }
    private let states: [SleepState] = [.awake, .preSleep, .sleeping]
    private let bools = [false, true]

    /// The boundary-exit hold the rules expect, worked out here and not taken from sleepSignals, so a
    /// defect that drops the hold cannot also drop the expectation.
    private func expectHold(_ state: SleepState, _ exit: Double?) -> Bool {
        guard state != .sleeping, let exit else { return false }
        return exitAt - exit < Double(holdMin) * minute
    }

    private func report(_ bad: [String], _ rule: String) {
        XCTAssertTrue(bad.isEmpty, "\(rule): \(bad.count) failing combinations:\n" + bad.joined(separator: "\n"))
    }

    // MARK: - b. The Boost gate across sleep, night mode and the night window

    // Rule: inside the night window or the night-mode period the gate is closed, and the night-mode
    // period is held after a boundary exit when sleep drives it. With V6 active the gate is also
    // closed while the detector reads SLEEPING or holds sleep after a boundary exit (C12, C16).

    func testMatrixB_GateClosedOvernightAndWhileV6Sleeps() {
        var bad: [String] = []
        for state in states { for nightRaw in bools { for nightMode in bools { for autoBySleep in bools {
            for exit in boundaryExits { for inWindow in bools { for v6 in bools {
                let s = BoostGate.sleepSignals(
                    state: state, nightSleepPeriodRaw: nightRaw, nightModeEnabled: nightMode, autoBySleep: autoBySleep,
                    nowMs: exitAt, lastBoundaryExitMs: exit, holdMin: holdMin
                )
                let open = BoostGate.isOpen(
                    nightSleepPeriod: s.nightSleepPeriod, inNightWindow: inWindow, v6Active: v6,
                    detectorSleeping: s.detectorSleeping
                )
                let hold = expectHold(state, exit)
                let mustClose = inWindow || nightRaw || (hold && nightMode && autoBySleep)
                    || (v6 && (state == .sleeping || hold))
                if mustClose, open {
                    bad.append(
                        "state=\(state) nightRaw=\(nightRaw) nightMode=\(nightMode) autoBySleep=\(autoBySleep) "
                            + "exit=\(String(describing: exit)) window=\(inWindow) v6=\(v6)"
                    )
                }
            } } }
        } } } }
        report(bad, "gate open where it must be closed")
    }

    // MARK: - c. The inactivity raise, end to end

    // Rule: the raise adds insulin, so it never applies while asleep or holding sleep, inside the night
    // window, in a lie-in, without a step feed, with the gate closed, or with heart-rate integration on
    // and no heart-rate evidence of rest: a missing or stuck heart rate is not rest (C15, C16). Chains
    // the sleep signals, the gate, the frozen-HR check and the classification as BoostActivityMonitor
    // does.

    private enum Hr: String, CaseIterable {
        case missing
        case stuckResting
        case resting
        case zone2
        case zone3
    }

    /// Readings over the last 15 minutes. Resting is about 65 bpm, zone 2 about 102 and zone 3 about
    /// 120 with a resting HR of 60 and a maximum of 180; stuck is four identical readings.
    private func readings(_ hr: Hr) -> [SleepHrReading] {
        let bpm: [Double]
        switch hr {
        case .missing: bpm = []
        case .stuckResting: bpm = [65, 65, 65, 65]
        case .resting: bpm = [64, 66, 65, 67]
        case .zone2: bpm = [101, 103, 102, 104]
        case .zone3: bpm = [119, 121, 120, 122]
        }
        return bpm.enumerated().map {
            SleepHrReading(timestampMs: exitAt - Double($0.offset * 3 + 1) * minute, beatsPerMinute: $0.element, durationMs: 0)
        }
    }

    func testMatrixC_InactivityRaiseNeedsGateStepsWakefulnessAndRestingHr() {
        var bad: [String] = []
        var raisedCount = 0
        for state in states { for exit in boundaryExits { for inWindow in bools { for v6 in bools {
            for stepsAvailable in bools { for sleepIn in bools { for hrOn in bools {
                for hr in hrOn ? Hr.allCases : [.missing] {
                    let s = BoostGate.sleepSignals(
                        state: state, nightSleepPeriodRaw: false, nightModeEnabled: true, autoBySleep: true,
                        nowMs: exitAt, lastBoundaryExitMs: exit, holdMin: holdMin
                    )
                    let gate = BoostGate.isOpen(
                        nightSleepPeriod: s.nightSleepPeriod, inNightWindow: inWindow, v6Active: v6,
                        detectorSleeping: s.detectorSleeping
                    ) && !sleepIn
                    let r = readings(hr)
                    let frozen = ActivityClassifier.isHrWindowFrozen(readings: r, nowMs: exitAt, windowMinutes: 15)
                    let avg = r.isEmpty ? 0 : r.map(\.beatsPerMinute).reduce(0, +) / Double(r.count)
                    let result = ActivityClassifier.classify(ActivityInputs(
                        steps5: 0, steps15: 0, steps30: 0, steps60: 0,
                        avgHeartRate: frozen ? 0 : avg,
                        inNightWindow: inWindow, asleep: s.detectorAsleep, sleepInActive: sleepIn,
                        raiseGateOpen: gate, stepsAvailable: stepsAvailable,
                        thresholds: ActivityThresholds(hrMaxBpm: 180, hrRestingBpm: 60, hrIntegrationEnabled: hrOn)
                    ))
                    let raised = result.profilePercent > 100
                    if raised { raisedCount += 1 }
                    let asleep = state != .awake || expectHold(state, exit)
                    let allowed = stepsAvailable && !asleep && !inWindow && !sleepIn && (!hrOn || hr == .resting)
                    if raised, !allowed {
                        bad.append(
                            "state=\(state) exit=\(String(describing: exit)) window=\(inWindow) v6=\(v6) "
                                + "steps=\(stepsAvailable) sleepIn=\(sleepIn) hrOn=\(hrOn) hr=\(hr.rawValue)"
                        )
                    }
                }
            } } }
        } } } }
        // positive control: awake by day with steps and the gate open, the raise does apply
        XCTAssertGreaterThan(raisedCount, 0, "the raise never applied, so the check above cannot fail")
        report(bad, "inactivity raise applied where it must not")
    }

    // MARK: - d. The pre-meal target

    // Rule: the 72 mg/dL pre-meal target applies only when awake, outside the night window, with no
    // temp target and no override target, outside post-rescue and outside post-exercise recovery (C13).

    func testMatrixD_PreMealTargetOnlyAwakeByDayWithoutTargetsRescueOrRecovery() {
        var bad: [String] = []
        for state in states { for inWindow in bools { for tt in bools { for override in bools {
            for postRescue in bools { for recovery in bools {
                let applies = MealTimeLearner.preMealTargetBlock(
                    inNightWindow: inWindow, sleepState: state, tempTargetActive: tt, overrideTargetActive: override,
                    postRescueWindow: postRescue, inPostExerciseRecovery: recovery
                ) == nil
                let allowed = state == .awake && !inWindow && !tt && !override && !postRescue && !recovery
                if applies != allowed {
                    bad.append(
                        "state=\(state) window=\(inWindow) tt=\(tt) override=\(override) "
                            + "postRescue=\(postRescue) recovery=\(recovery) applies=\(applies)"
                    )
                }
            } }
        } } } }
        report(bad, "pre-meal target decision wrong")
    }

    // MARK: - e. The primer and a running temp

    // Rule: the primer never replaces a temp below the current basal, whether the base engine returned
    // it or left it running with no rate returned (C14). Walks returned rates, running temps and
    // durations.

    func testMatrixE_PrimerNeverReplacesAProtectiveTemp() {
        let curBasal: Decimal = 0.8
        let primerRate: Decimal = 2.0
        var bad: [String] = []
        var seen: Set<String> = []
        for returned in [nil, 0.0, 0.3, 0.8, 1.2, 2.0, 3.0] as [Decimal?] {
            for running in [0.0, 0.3, 0.8, 2.4] as [Decimal] { for duration in [0, 5, 30] {
                let base = PrimerTempBasal.effectiveBaseTempRate(returned, runningRate: running, runningDurationMin: duration)
                let action = PrimerTempBasal.action(effectiveBaseRate: base, currentBasal: curBasal, primerRate: primerRate)
                seen.insert("\(action)")
                let protective = (returned.map { $0 < curBasal } ?? false)
                    || (returned == nil && duration > 0 && running < curBasal)
                if protective, action != .skipProtective {
                    bad
                        .append(
                            "returned=\(String(describing: returned)) running=\(running) duration=\(duration) action=\(action)"
                        )
                }
            } }
        }
        // positive control: the grid also reaches the primer applying and being subsumed
        XCTAssertEqual(seen, ["skipProtective", "subsumed", "apply"])
        report(bad, "primer replaced a protective temp")
    }

    // MARK: - f. Sleep onset without a heart-rate feed

    // Rule: with no HR feed, sleep never starts before the configured night start, and it does start
    // once the meal gate allows it (meal likelihood below 0.30), so the check cannot pass with sleep
    // never reached (C17). Walks night starts and meal likelihoods from 150 minutes before night start.

    private func firstSleepingMinute(nightStart: Int, meal: Double?) -> Int? {
        var state = SleepDetectorState(state: .awake, enteredAtMs: exitAt)
        let startMin = nightStart - 150
        for c in 0 ..< 48 {
            let minuteOfDay = ((startMin + c * 5) % 1440 + 1440) % 1440
            state = SleepStateDetector.step(
                SleepDetectorInputs(
                    hrReadings: [], restingHeartRate: 60, steps15min: 0, nowMinuteOfDay: minuteOfDay,
                    nightStartMinute: nightStart % 1440, nightEndMinute: 7 * 60, preSleepLeadMin: 60,
                    sleepHysteresisMin: 10, wakeHrHysteresisMin: 5, mlMealLikely: meal,
                    nowMs: exitAt + Double(c * 5) * minute, autoBySleep: true, stepsToday: 3000,
                    hrFeedPresent: false, stepsAvailable: true
                ),
                state
            )
            if state.state == .sleeping { return startMin + c * 5 }
        }
        return nil
    }

    func testMatrixF_WithoutAnHrFeedSleepNeverStartsBeforeNightStart() {
        var bad: [String] = []
        for nightStart in [20 * 60, 22 * 60, 23 * 60 + 30] { for meal in [nil, 0.1, 0.9] as [Double?] {
            let first = firstSleepingMinute(nightStart: nightStart, meal: meal)
            let mealGateOpen = meal.map { $0 < 0.30 } ?? true
            if let first, first < nightStart {
                bad.append("early: nightStart=\(nightStart) meal=\(String(describing: meal)) first=\(first)")
            }
            if mealGateOpen, first == nil {
                bad.append("never slept: nightStart=\(nightStart) meal=\(String(describing: meal))")
            }
            if !mealGateOpen, first != nil {
                bad.append("slept through the meal gate: nightStart=\(nightStart) meal=\(String(describing: meal))")
            }
        } }
        report(bad, "sleep onset without an HR feed")
    }
}
