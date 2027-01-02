@testable import BoostCore
import XCTest

/// The lie-in hold keeps SLEEPING past nightEnd until 60-minute step growth reaches the sleep-in
/// steps. A feed that cannot be read (a locked iPhone, no watch or pedometer feed) can never reach
/// it, so the hold would run to its end however the person had got up: user R on 27 November 2026
/// stayed SLEEPING to 09:00 after a 07:16 breakfast. Unread steps stand the hold down, so SLEEPING
/// ends at nightEnd. Night 22:00 to 07:00, lie-in 2 h, no HR feed, no steps.
final class SleepLieInStepFeedTests: XCTestCase {
    private let minute = 60000.0
    private let t0 = 1_000_000_000_000.0 // 07:30 on the test clock

    private func step(stepsAvailable: Bool) -> SleepDetectorState {
        SleepStateDetector.step(
            SleepDetectorInputs(
                hrReadings: [], restingHeartRate: 60, steps15min: 0, nowMinuteOfDay: 7 * 60 + 30,
                nightStartMinute: 22 * 60, nightEndMinute: 7 * 60, preSleepLeadMin: 60,
                sleepHysteresisMin: 10, wakeHrHysteresisMin: 5, mlMealLikely: nil, nowMs: t0,
                autoBySleep: true, stepsToday: -1, sleepInStepsThreshold: 250, sleepInWindowMin: 120,
                hrFeedPresent: false, stepsAvailable: stepsAvailable
            ),
            SleepDetectorState(state: .sleeping, enteredAtMs: t0 - 9 * 60 * minute)
        )
    }

    func testReadStepsHoldSleepingThroughTheLieIn() {
        XCTAssertEqual(step(stepsAvailable: true).state, .sleeping)
    }

    func testUnreadStepsEndSleepingAtNightEndAsABoundaryExit() {
        let state = step(stepsAvailable: false)
        XCTAssertEqual(state.state, .awake)
        XCTAssertEqual(state.wakeReason, "boundary") // not a genuine wake, so nothing is learned from it
    }
}

/// The phone's day total is a series of its own (AAPS 6.2.0 `36a81e3f0f`), so a walk with the phone
/// wakes the detector when the watch total stands still, and a step on either counts as it lands.
final class SleepPhoneStepSeriesTests: XCTestCase {
    func testPhoneStepsAloneWakeInTheLieIn() {
        let minute = 60000.0, t0 = 1_000_000_000_000.0
        var state = SleepDetectorState(state: .sleeping, enteredAtMs: t0 - 9 * 60 * minute)
        // 07:20 to 07:40, no HR feed, the watch total flat at 4000, the phone total rising 0 to 400.
        for c in 0 ... 4 {
            state = SleepStateDetector.step(
                SleepDetectorInputs(
                    hrReadings: [], restingHeartRate: 60, steps15min: 0, nowMinuteOfDay: 7 * 60 + 20 + c * 5,
                    nightStartMinute: 22 * 60, nightEndMinute: 7 * 60, preSleepLeadMin: 60,
                    sleepHysteresisMin: 10, wakeHrHysteresisMin: 5, mlMealLikely: nil,
                    nowMs: t0 + Double(c * 5) * minute, autoBySleep: true,
                    stepsToday: 4000, stepsTodayPhone: c * 100, sleepInStepsThreshold: 250,
                    sleepInWindowMin: 120, hrFeedPresent: false, stepsAvailable: true
                ),
                state
            )
        }
        XCTAssertEqual(state.state, .awake)
        XCTAssertEqual(state.wakeReason, "steps")
    }
}
