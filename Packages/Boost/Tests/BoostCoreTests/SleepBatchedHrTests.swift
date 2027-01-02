@testable import BoostCore
import XCTest

/// A watch that sends one-minute HR samples in a batch every 5 min, 11 s after the loop runs (a Garmin in
/// an AAPS field log, December 2026). When the detector runs, the newest sample is 5 min 38 s old, so the
/// 5-min HR window is empty on every cycle while the feed still counts as live. Before 6.4.1 neither the
/// HR rule nor the drought rule could then start sleep. Port of AAPS SleepBatchedHrTest (62080e24d3).
/// Night 23:00 to 07:00, resting HR 60, no steps.
final class SleepBatchedHrTests: XCTestCase {
    private let minute = 60000.0
    private var t0: Double { 1_000_000_000_000.0 - 1_000_000_000_000.0.truncatingRemainder(dividingBy: minute) + 38000 }

    /// Samples every `spacingMin` min up to the last minute mark at least 5 min 38 s before `now`.
    private func stored(_ now: Double, spacingMin: Int, bpm: Double) -> [SleepHrReading] {
        let newest = ((now - 5 * minute - 38000) / minute).rounded(.down) * minute
        return (0 ..< 30 / spacingMin).map {
            SleepHrReading(timestampMs: newest - Double($0 * spacingMin) * minute, beatsPerMinute: bpm, durationMs: 60000)
        }
    }

    private func inputs(_ now: Double, minuteOfDay: Int, readings: [SleepHrReading]) -> SleepDetectorInputs {
        SleepDetectorInputs(
            hrReadings: readings, restingHeartRate: 60, steps15min: 0, nowMinuteOfDay: minuteOfDay,
            nightStartMinute: 23 * 60, nightEndMinute: 7 * 60, preSleepLeadMin: 60,
            sleepHysteresisMin: 10, wakeHrHysteresisMin: 5, mlMealLikely: nil, nowMs: now,
            autoBySleep: true, stepsToday: 3000, hrFeedPresent: true, stepsAvailable: true
        )
    }

    private func night(spacingMin: Int) -> SleepDetectorState {
        var state = SleepDetectorState(state: .awake, enteredAtMs: t0 - 120 * minute)
        for c in 0 ..< 36 {
            let now = t0 + Double(c * 5) * minute
            state = SleepStateDetector.step(
                inputs(now, minuteOfDay: (23 * 60 + c * 5) % 1440, readings: stored(now, spacingMin: spacingMin, bpm: 55)),
                state
            )
            if state.state == .sleeping { return state }
        }
        return state
    }

    func testABatchThatLandsAfterTheLoopStillConfirmsSleepOnHr() {
        let s = night(spacingMin: 1)
        XCTAssertEqual(s.state, .sleeping)
        XCTAssertEqual(s.sleepEntryReason, "hr")
    }

    func testASparseFeedIsNotAveragedBackToItsLastSample() {
        // One sample every 15 min is not a live feed, so the HR rule cannot start sleep; only the
        // drought rule can, as before 6.4.1.
        XCTAssertNotEqual(night(spacingMin: 15).sleepEntryReason, "hr")
    }

    func testABatchAlreadySeenIsNotAveragedAgain() {
        // HR 80 is above the wake floor (60 x 1.25), so each cycle that averages it adds to the high streak.
        let now = t0 + 500 * minute
        let readings = stored(now, spacingMin: 1, bpm: 80)
        let first = SleepStateDetector.step(
            inputs(now, minuteOfDay: 120, readings: readings),
            SleepDetectorState(state: .awake, enteredAtMs: now - 600 * minute)
        )
        XCTAssertEqual(first.hrHighStreak, 1)
        // Two minutes later with the same samples: the batch was seen, so there is no average.
        let second = SleepStateDetector.step(inputs(now + 2 * minute, minuteOfDay: 122, readings: readings), first)
        XCTAssertEqual(second.hrHighStreak, 0)
    }
}
