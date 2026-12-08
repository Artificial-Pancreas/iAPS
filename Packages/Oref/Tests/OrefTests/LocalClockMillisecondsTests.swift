import Foundation
import OrefCore
import Testing
#if canImport(JavaScriptCore)
    import JavaScriptCore
#endif

/// `LocalClock` from a JavaScript time value (milliseconds since 1970, possibly fractional).
@Suite struct LocalClockMillisecondsTests {
    private static func zone(_ identifier: String) -> TimeZone {
        TimeZone(identifier: identifier)!
    }

    /// Milliseconds since 1970 of an ISO-8601 time on a whole second.
    private static func milliseconds(_ text: String) -> Double {
        ProfileCase.instant(text).timeIntervalSince1970 * 1000
    }

    private static func wallClock(_ milliseconds: Double, _ zone: String) -> String {
        let clock = LocalClock(milliseconds: milliseconds, timeZone: Self.zone(zone))
        return String(format: "%02d:%02d", clock.hour, clock.minute)
    }

    @Test func wholeMilliseconds() {
        let noon = Self.milliseconds("2026-06-10T12:00:00Z")
        let clock = LocalClock(milliseconds: noon, timeZone: .gmt)
        #expect(clock.hour == 12)
        #expect(clock.minute == 0)
        #expect(clock.minutesOfDay == 720)
        #expect(Self.wallClock(noon - 1, "UTC") == "11:59")
        #expect(Self.wallClock(noon + 59999, "UTC") == "12:00")
        #expect(Self.wallClock(noon + 60000, "UTC") == "12:01")
        #expect(Self.wallClock(noon, "Asia/Kathmandu") == "17:45")
        #expect(LocalClock(milliseconds: noon, timeZone: Self.zone("Asia/Kathmandu")).minutesOfDay == 17 * 60 + 45)
        #expect(Self.wallClock(noon + 43_199_999, "UTC") == "23:59")
        #expect(Self.wallClock(noon + 43_200_000, "UTC") == "00:00")
    }

    /// The fraction of a millisecond is cut, not rounded.
    @Test func fractionalMilliseconds() {
        let noon = Self.milliseconds("2026-06-10T12:00:00Z")
        #expect(Self.wallClock(noon - 0.5, "UTC") == "11:59")
        #expect(Self.wallClock(noon - 0.001, "UTC") == "11:59")
        #expect(Self.wallClock(noon + 0.999, "UTC") == "12:00")
        #expect(Self.wallClock(noon + 59999.999, "UTC") == "12:00")
        #expect(Self.wallClock(noon + 60000.25, "UTC") == "12:01")
        #expect(LocalClock(milliseconds: noon + 123.75, timeZone: .gmt) == LocalClock(milliseconds: noon + 123, timeZone: .gmt))
        #expect(LocalClock(milliseconds: noon + 123.75, timeZone: .gmt) != LocalClock(milliseconds: noon + 124, timeZone: .gmt))
        // towards zero: before 1970 that is upwards
        #expect(LocalClock(milliseconds: -0.5, timeZone: .gmt).now == Date(timeIntervalSince1970: 0))
    }

    @Test func daylightSavingChangesInNewYork() {
        // 2026-03-08: 02:00 EST becomes 03:00 EDT
        let spring = Self.milliseconds("2026-03-08T07:00:00Z")
        #expect(Self.wallClock(spring - 0.5, "America/New_York") == "01:59")
        #expect(Self.wallClock(spring, "America/New_York") == "03:00")
        #expect(Self.wallClock(spring + 1_800_000.5, "America/New_York") == "03:30")
        // 2026-11-01: 02:00 EDT becomes 01:00 EST
        let autumn = Self.milliseconds("2026-11-01T06:00:00Z")
        #expect(Self.wallClock(autumn - 1_800_000, "America/New_York") == "01:30")
        #expect(Self.wallClock(autumn - 1, "America/New_York") == "01:59")
        #expect(Self.wallClock(autumn + 0.5, "America/New_York") == "01:00")
        #expect(Self.wallClock(autumn + 3_600_000, "America/New_York") == "02:00")
    }

    /// A half-hour change.
    @Test func daylightSavingChangesOnLordHowe() {
        // 2026-10-04: 02:00 (+10:30) becomes 02:30 (+11:00)
        let spring = Self.milliseconds("2026-10-03T15:30:00Z")
        #expect(Self.wallClock(spring - 0.5, "Australia/Lord_Howe") == "01:59")
        #expect(Self.wallClock(spring, "Australia/Lord_Howe") == "02:30")
        // 2026-04-05: 02:00 (+11:00) becomes 01:30 (+10:30)
        let autumn = Self.milliseconds("2026-04-04T15:00:00Z")
        #expect(Self.wallClock(autumn - 1, "Australia/Lord_Howe") == "01:59")
        #expect(Self.wallClock(autumn + 0.5, "Australia/Lord_Howe") == "01:30")
        #expect(LocalClock(milliseconds: autumn, timeZone: Self.zone("Australia/Lord_Howe")).minutesOfDay == 90)
    }

    /// On whole milliseconds the clock is the one made from the `Date`.
    @Test func sameClockAsFromTheDate() {
        var rng = SeededGenerator(seed: 21)
        for identifier in ["UTC", "America/New_York", "Australia/Lord_Howe", "Asia/Kathmandu"] {
            let timeZone = Self.zone(identifier)
            for _ in 0 ..< 500 {
                let milliseconds = Double(Int.random(in: 1_760_000_000_000 ..< 1_830_000_000_000, using: &rng))
                let fromDate = LocalClock(now: Date(timeIntervalSince1970: milliseconds / 1000), timeZone: timeZone)
                let clock = LocalClock(milliseconds: milliseconds, timeZone: timeZone)
                #expect(clock == fromDate, "\(milliseconds)")
                #expect(clock.hour * 60 + clock.minute == fromDate.minutesOfDay, "\(milliseconds)")
                #expect(clock.secondsSinceStartOfDay == fromDate.secondsSinceStartOfDay, "\(milliseconds)")
                let fraction = Double.random(in: 0 ..< 1, using: &rng)
                #expect(
                    LocalClock(milliseconds: milliseconds + fraction, timeZone: timeZone) == fromDate,
                    "\(milliseconds) + \(fraction)"
                )
            }
        }
    }

    #if canImport(JavaScriptCore)
        /// `getHours()` and `getMinutes()` of `new Date(milliseconds)`, through the days around each zone's DST
        /// changes, on and next to whole minutes.
        @Test(arguments: [
            "America/New_York",
            "Australia/Lord_Howe",
            "Asia/Kathmandu",
            "America/Havana"
        ])  func matchesJavaScriptDate(zone: String) throws {
            let timeZone = Self.zone(zone)
            try JavaScriptOracle.withLocalTimeZone(zone) { oracle in
                oracle.context
                    .evaluateScript("function wallClock(x) { var d = new Date(x); return [d.getHours(), d.getMinutes()]; }")
                let probe = try #require(oracle.context.objectForKeyedSubscript("wallClock"))
                var rng = SeededGenerator(seed: 22)
                var checked = 0
                for day in ProfileCaseGenerator.interestingDays(in: timeZone) {
                    for step in 0 ..< 200 {
                        let minute = (day.timeIntervalSince1970 - 3 * 3600 + Double(step) * 900) * 1000
                        for offset in [0, -0.5, -1, 0.25, 59999.75, Double.random(in: 0 ..< 900_000, using: &rng)] {
                            let milliseconds = minute + offset
                            let answer = try #require(probe.call(withArguments: [milliseconds]).toArray() as? [Int])
                            let clock = LocalClock(milliseconds: milliseconds, timeZone: timeZone)
                            #expect([clock.hour, clock.minute] == answer, "\(zone), \(milliseconds)")
                            #expect(clock.minutesOfDay == answer[0] * 60 + answer[1], "\(zone), \(milliseconds)")
                            checked += 1
                        }
                    }
                }
                #expect(checked >= 4800)
            }
        }
    #endif
}
