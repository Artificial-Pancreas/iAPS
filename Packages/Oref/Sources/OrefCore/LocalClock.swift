import Foundation

/// The instant oref runs for, in an explicit time zone.
public struct LocalClock: Sendable, Equatable {
    public let now: Date
    public let timeZone: TimeZone

    public init(now: Date, timeZone: TimeZone) {
        self.now = now
        self.timeZone = timeZone
    }

    /// The instant of a JavaScript time value: milliseconds since 1970, a fraction cut towards zero as
    /// `new Date(milliseconds)` cuts it. `hour`, `minute` and `minutesOfDay` are then that date's
    /// `getHours()`, `getMinutes()` and the two combined.
    ///
    /// For a time already counted in milliseconds; a `Date` the app writes as JSON text goes through
    /// `init(now:timeZone:)`, and `milliseconds` is meant for that one (here it can come back 1 ms low).
    public init(milliseconds: Double, timeZone: TimeZone) {
        self.init(now: Date(timeIntervalSince1970: milliseconds.rounded(.towardZero) / 1000), timeZone: timeZone)
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    /// Wall-clock hour, 0…23.
    public var hour: Int {
        calendar.component(.hour, from: now)
    }

    /// Wall-clock minute of the hour, 0…59.
    public var minute: Int {
        calendar.component(.minute, from: now)
    }

    /// Wall-clock minutes of the day. Basal and ISF lookups use this.
    public var minutesOfDay: Int {
        let components = calendar.dateComponents([.hour, .minute], from: now)
        return (components.hour ?? 0) * 60 + (components.minute ?? 0)
    }

    /// Seconds since local midnight (oref0 `medtronic-clock`). BG-target and carb-ratio lookups use this.
    /// oref0: on a DST-change day this is not the wall-clock time, so these two schedules run an hour late
    /// (spring-forward) or early (fall-back) until midnight.
    public var secondsSinceStartOfDay: TimeInterval {
        now.timeIntervalSince(calendar.startOfDay(for: now))
    }

    /// Whole milliseconds since 1970, as a JavaScript `Date` read from the JSON date text holds them
    /// (`Date.millisecondsAsEncoded`, not a plain floor).
    var milliseconds: Double {
        now.millisecondsAsEncoded
    }
}

/// Wall-clock minutes of the day in one time zone, each instant worked out once.
struct WallClockMinutes {
    let timeZone: TimeZone
    private var known: [Double: Int] = [:]

    init(timeZone: TimeZone) {
        self.timeZone = timeZone
    }

    /// `LocalClock(milliseconds:timeZone:).minutesOfDay`.
    mutating func minutesOfDay(atMilliseconds milliseconds: Double) -> Int {
        if let minutes = known[milliseconds] { return minutes }
        let minutes = LocalClock(milliseconds: milliseconds, timeZone: timeZone).minutesOfDay
        known[milliseconds] = minutes
        return minutes
    }
}
