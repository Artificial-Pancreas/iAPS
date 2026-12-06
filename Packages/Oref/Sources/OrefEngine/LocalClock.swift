import Foundation

/// The instant oref runs for, in an explicit time zone.
public struct LocalClock: Sendable, Equatable {
    public let now: Date
    public let timeZone: TimeZone

    public init(now: Date, timeZone: TimeZone) {
        self.now = now
        self.timeZone = timeZone
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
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

    /// Whole milliseconds since 1970, as a JavaScript `Date` holds them.
    var milliseconds: Double {
        Self.milliseconds(now)
    }

    static func milliseconds(_ date: Date) -> Double {
        (date.timeIntervalSince1970 * 1000).rounded(.down)
    }
}
