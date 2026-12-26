import Foundation
import OrefIAPS
import OrefModels
import Testing

@Suite struct NightTimeConfigurationTests {
    private static let newYork = TimeZone(identifier: "America/New_York")!
    private static let utc = TimeZone(identifier: "UTC")!

    /// 2026-03-04 (no DST change near it) at `hour:minute:second` in New York.
    private func at(_ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Self.newYork
        return calendar.date(from: DateComponents(year: 2026, month: 3, day: 4, hour: hour, minute: minute, second: second))!
    }

    private func night(_ startHour: Int, _ startMinute: Int, _ endHour: Int, _ endMinute: Int, enabled: Bool = true)
        -> NightTimeConfiguration
    {
        NightTimeConfiguration(
            startHour: startHour,
            startMinute: startMinute,
            endHour: endHour,
            endMinute: endMinute,
            enabled: enabled
        )
    }

    private func isNight(_ config: NightTimeConfiguration, _ date: Date) -> Bool {
        config.isNight(at: date, timeZone: Self.newYork)
    }

    // MARK: - Interval wrapping midnight

    @Test func overnightIntervalStartIsInclusive() {
        let config = night(22, 0, 6, 0)
        #expect(!isNight(config, at(21, 59, 59)))
        #expect(isNight(config, at(22, 0)))
    }

    @Test func overnightIntervalEndIsExclusive() {
        let config = night(22, 0, 6, 0)
        #expect(isNight(config, at(5, 59, 59)))
        #expect(!isNight(config, at(6, 0)))
    }

    @Test func overnightIntervalAtMidnightAndMidday() {
        let config = night(22, 0, 6, 0)
        #expect(isNight(config, at(0, 0)))
        #expect(isNight(config, at(23, 59, 59)))
        #expect(!isNight(config, at(12, 0)))
    }

    @Test func overnightIntervalWithMinutes() {
        let config = night(23, 30, 7, 15)
        #expect(!isNight(config, at(23, 29)))
        #expect(isNight(config, at(23, 30)))
        #expect(isNight(config, at(7, 14)))
        #expect(!isNight(config, at(7, 15)))
    }

    // MARK: - Same-day interval

    @Test func sameDayInterval() {
        let config = night(1, 0, 5, 30)
        #expect(!isNight(config, at(0, 59, 59)))
        #expect(isNight(config, at(1, 0)))
        #expect(isNight(config, at(5, 29, 59)))
        #expect(!isNight(config, at(5, 30)))
        #expect(!isNight(config, at(12, 0)))
        #expect(!isNight(config, at(23, 0)))
    }

    // MARK: - Degenerate cases

    @Test func disabledIsNeverNight() {
        let config = night(22, 0, 6, 0, enabled: false)
        #expect(!isNight(config, at(22, 0)))
        #expect(!isNight(config, at(0, 0)))
        #expect(!isNight(config, at(5, 59)))
    }

    @Test func equalStartAndEndIsNeverNight() {
        let config = night(22, 0, 22, 0)
        #expect(!isNight(config, at(21, 59)))
        #expect(!isNight(config, at(22, 0)))
        #expect(!isNight(config, at(0, 0)))
        #expect(!isNight(config, at(12, 0)))
    }

    // MARK: - Time zone

    @Test func evaluatesInTheGivenTimeZone() {
        // 23:00 in New York is 04:00 UTC the next day
        let config = night(22, 0, 23, 30)
        #expect(config.isNight(at: at(23, 0), timeZone: Self.newYork))
        #expect(!config.isNight(at: at(23, 0), timeZone: Self.utc))
    }
}
