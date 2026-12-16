@testable import BoostCore
import XCTest

/// The lie-in failsafe's window and step clearance (AAPS 6.4.1, StepFeedTest). Field log of December
/// 2026: night end 07:00, learned wake held to 08:30 by the band, 4 h lie-in, threshold 30.
final class LieInTests: XCTestCase {
    private let minute = 60000.0
    /// Midnight on the test clock, whole minutes, so minute of day and ms agree.
    private let midnight = 1_000_000_000_000.0 - 1_000_000_000_000.0.truncatingRemainder(dividingBy: 86_400_000)

    func testTheWindowStartsAtTheConfiguredEndAndEndsAfterTheLearnedOne() {
        let w = LieIn.window(configuredEnd: 420, learnedEnd: 510, sleepInMin: 240)
        XCTAssertEqual(w?.start, 420)
        XCTAssertEqual(w?.end, 750)
        XCTAssertEqual(LieIn.window(configuredEnd: 420, learnedEnd: 420, sleepInMin: 240)?.end, 660)
        XCTAssertNil(LieIn.window(configuredEnd: 420, learnedEnd: 510, sleepInMin: 0))
    }

    private func cleared(_ nowMin: Int, _ counts: [LieIn.StepCount], available: Bool = true) -> Bool {
        LieIn.clearedBySteps(
            stepsAvailable: available, nowMs: midnight + Double(nowMin) * minute, nowMinuteOfDay: nowMin,
            window: LieIn.window(configuredEnd: 420, learnedEnd: 420, sleepInMin: 240), sleepInSteps: 30, counts: counts
        )
    }

    private func count(_ endMin: Int, _ s15: Double, _ s60: Double) -> LieIn.StepCount {
        LieIn.StepCount(endMs: midnight + Double(endMin) * minute, steps15: s15, steps60: s60)
    }

    func testOnlyStepsTakenInsideTheWindowClearIt() {
        // Up at 06:00 for 300 steps, asleep again by night end: the counts still hold those steps.
        XCTAssertFalse(cleared(420, [count(420, 0, 300)]))
        XCTAssertFalse(cleared(479, [count(479, 0, 300)]))
        // Up at 07:00, 300 steps by 07:14: the 15-min count at 07:15 lies inside the window.
        XCTAssertTrue(cleared(435, [count(435, 300, 300)]))
        XCTAssertFalse(cleared(434, [count(434, 300, 300)]))
        // Slow steps over the first hour: the 60-min count clears at 08:00.
        XCTAssertTrue(cleared(480, [count(480, 10, 30)]))
        XCTAssertFalse(cleared(480, [count(480, 10, 29)]))
        // A watch count is judged by its own end time: a 07:10 count read at 07:20 reaches back before 07:00.
        XCTAssertFalse(cleared(440, [count(440, 0, 0), count(430, 300, 300)]))
        XCTAssertTrue(cleared(440, [count(440, 0, 0), count(435, 300, 300)]))
        XCTAssertFalse(cleared(540, [count(540, 300, 300)], available: false))
        XCTAssertFalse(cleared(419, [count(419, 300, 300)])) // the core night
        XCTAssertFalse(cleared(660, [count(660, 300, 300)])) // the lie-in is over anyway
    }

    func testALieInMorningEndToEnd() throws {
        // Phone steps per 5 min: 69, 7, 48, 14 counted from 10:33, then none. The failsafe is the step
        // count inside the window less a wake kept from steps that cleared it.
        let bins = [633: 69.0, 638: 7, 643: 48, 648: 14]
        func steps(_ nowMin: Int, _ span: Int) -> Double {
            bins.filter { ((nowMin - span + 1) ... nowMin).contains($0.key) }.values.reduce(0, +)
        }
        let w = try XCTUnwrap(LieIn.window(configuredEnd: 420, learnedEnd: 510, sleepInMin: 240))
        var lastWakeMs = 0.0
        var off: [Int: Bool] = [:]
        for m in stride(from: 6 * 60 + 53, through: 12 * 60 + 38, by: 5) {
            let nowMs = midnight + Double(m) * minute
            if !LieIn.wokeThisMorning(nowMs: nowMs, nowMinuteOfDay: m, learnedEnd: 510, lastWakeMs: lastWakeMs),
               LieIn.clearedBySteps(
                   stepsAvailable: true, nowMs: nowMs, nowMinuteOfDay: m, window: w, sleepInSteps: 30,
                   counts: [LieIn.StepCount(endMs: nowMs, steps15: steps(m, 15), steps60: steps(m, 60))]
               ) { lastWakeMs = nowMs }
            off[m] = LieIn.active(
                stepsAvailable: true, nowMs: nowMs, nowMinuteOfDay: m, window: w, learnedEnd: 510,
                steps60: steps(m, 60), sleepInSteps: 30, lastWakeMs: lastWakeMs
            )
        }
        XCTAssertEqual(lastWakeMs, midnight + Double(10 * 60 + 33) * minute) // later steps do not move it
        XCTAssertEqual(off[6 * 60 + 58], false) // the clock night window covers this
        XCTAssertEqual(off[7 * 60 + 3], true) // 6.4.0 left Boost on until 08:30
        XCTAssertEqual(off[10 * 60 + 28], true)
        XCTAssertEqual(off[10 * 60 + 33], false) // 69 steps clear it
        XCTAssertEqual(off[11 * 60 + 43], false) // 60-min steps 14: 6.4.0 switched Boost off again here
        XCTAssertFalse(off.filter { $0.key >= 10 * 60 + 33 }.values.contains(true))
    }

    func testAGenuineWakeThisMorningEndsTheLieInForEveryReader() {
        // AAPS 6.4.3 (783adfa13c): night end 07:00, learned 08:30, 4 h lie-in, 10 steps in the last hour at 10:00.
        let w = LieIn.window(configuredEnd: 420, learnedEnd: 510, sleepInMin: 240)
        func active(lastWakeMin: Double, stepsAvailable: Bool = true) -> Bool {
            LieIn.active(
                stepsAvailable: stepsAvailable, nowMs: midnight + 600 * minute, nowMinuteOfDay: 600, window: w,
                learnedEnd: 510, steps60: 10, sleepInSteps: 30, lastWakeMs: midnight + lastWakeMin * minute
            )
        }
        XCTAssertTrue(active(lastWakeMin: -600)) // last wake yesterday
        XCTAssertTrue(active(lastWakeMin: 419)) // before 07:00, the learned end less 90 min
        XCTAssertFalse(active(lastWakeMin: 420)) // from 07:00 it counts
        XCTAssertFalse(active(lastWakeMin: 540)) // up at 09:00, back to bed: the lie-in stays off
        XCTAssertFalse(active(lastWakeMin: -600, stepsAvailable: false)) // unread steps are not a person in bed
    }
}
