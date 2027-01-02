@testable import FreeAPS
import XCTest

final class WatchHeaderTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000.5)
    private let locale = Locale(identifier: "en_US")

    private func minute(_ minute: Double) -> Date {
        start.addingTimeInterval(minute * 60)
    }

    /// a sample a minute over the hour to `minute(60)`: heart rate 70, 10 steps a minute
    private func hourOfSamples() -> WatchActivityHistory {
        var history = WatchActivityHistory()
        for minute in 0 ... 60 {
            history.insert(
                WatchActivitySample(
                    timestamp: self.minute(Double(minute)),
                    source: .foreground,
                    heartRate: 70.4,
                    heartRateDate: self.minute(Double(minute)),
                    steps: 1000 + 10 * minute,
                    stepsDate: self.minute(Double(minute)),
                    stepsDayStart: self.minute(-600)
                ),
                now: self.minute(60)
            )
        }
        return history
    }

    func testNothingBeforeTheFirstContact() {
        XCTAssertNil(WatchHeaderGlance(lastContact: nil, activity: hourOfSamples(), now: minute(60), locale: locale))
    }

    /// orange from 45 minutes without contact
    func testSilentAfterFortyFiveMinutes() {
        func contact(at now: Date) -> WatchHeaderGlance.Contact? {
            WatchHeaderGlance(lastContact: minute(0), activity: WatchActivityHistory(), now: now, locale: locale)?.contact
        }
        XCTAssertEqual(WatchHeaderGlance.silentAfter, 45 * 60)
        XCTAssertEqual(contact(at: minute(0)), .recent)
        XCTAssertEqual(contact(at: minute(45).addingTimeInterval(-1)), .recent)
        XCTAssertEqual(contact(at: minute(45)), .silent)
        XCTAssertEqual(contact(at: minute(300)), .silent)
        // another clock ahead
        XCTAssertEqual(contact(at: minute(-2)), .recent)
    }

    func testHeartRateAndStepsOfTheLastHourWhileFresh() {
        let history = hourOfSamples()
        let fresh = WatchHeaderGlance(lastContact: minute(60), activity: history, now: minute(60), locale: locale)
        XCTAssertEqual(fresh?.heartRate, "70")
        XCTAssertEqual(fresh?.stepsLastHour, "600")

        // the hour no longer covered, the heart rate still fresh
        let later = WatchHeaderGlance(lastContact: minute(60), activity: history, now: minute(68), locale: locale)
        XCTAssertEqual(later?.heartRate, "70")
        XCTAssertNil(later?.stepsLastHour)

        // both stale: the symbol alone
        let stale = WatchHeaderGlance(lastContact: minute(60), activity: history, now: minute(71), locale: locale)
        XCTAssertNotNil(stale)
        XCTAssertNil(stale?.heartRate)
        XCTAssertNil(stale?.stepsLastHour)
    }

    /// the watch's own count of the last hour, up to 45 minutes after it read it
    func testStepsAsTheWatchReportedThem() {
        var history = WatchActivityHistory()
        history.insert(
            WatchActivitySample(
                timestamp: minute(60),
                source: .background,
                lastHourSteps: WatchStepInterval(count: 1240, start: minute(0), end: minute(60))
            ),
            now: minute(60)
        )
        let fresh = WatchHeaderGlance(lastContact: minute(60), activity: history, now: minute(90), locale: locale)
        XCTAssertNil(fresh?.heartRate)
        XCTAssertEqual(fresh?.stepsLastHour, "1,240")

        let stale = WatchHeaderGlance(lastContact: minute(60), activity: history, now: minute(106), locale: locale)
        XCTAssertNotNil(stale)
        XCTAssertNil(stale?.stepsLastHour)
    }

    func testOneUnitStyle() {
        XCTAssertEqual(WatchHeaderGlance.heartRateText(71.5), "72")
        XCTAssertEqual(WatchHeaderGlance.stepsText(1240, locale: locale), "1,240")
        XCTAssertEqual(WatchHeaderGlance.stepsUnit, "/h")
    }

    /// One blink per new arrival; none for the same arrival again or while a blink runs, so a burst blinks once.
    func testAContactStartsOneBlink() {
        let first = minute(0)
        XCTAssertTrue(WatchContactBlink.starts(arrivedAt: first, previous: nil, lastStart: nil))
        XCTAssertFalse(WatchContactBlink.starts(arrivedAt: nil, previous: first, lastStart: first))
        XCTAssertFalse(WatchContactBlink.starts(arrivedAt: first, previous: first, lastStart: nil))
        // during the running blink: ignored
        let soon = first.addingTimeInterval(WatchContactBlink.duration - 0.05)
        XCTAssertFalse(WatchContactBlink.starts(arrivedAt: soon, previous: first, lastStart: first))
        // once it has played
        let later = first.addingTimeInterval(WatchContactBlink.duration)
        XCTAssertTrue(WatchContactBlink.starts(arrivedAt: later, previous: soon, lastStart: first))
        // an arrival before the last blink's start (the clock moved back)
        XCTAssertTrue(WatchContactBlink.starts(arrivedAt: minute(-1), previous: first, lastStart: first))
        XCTAssertEqual(WatchContactBlink.duration, 0.74, accuracy: 0.000_1)
        XCTAssertLessThan(WatchContactBlink.duration, 1)
    }
}
