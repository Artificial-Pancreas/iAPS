import Foundation
import OrefCore
import OrefModels

public extension NightTimeConfiguration {
    /// Whether `date`, read as wall-clock time in `timeZone`, falls in the night-time interval: start inclusive,
    /// end exclusive, minute granularity; a start later than the end wraps midnight. Always false when not enabled.
    func isNight(at date: Date, timeZone: TimeZone) -> Bool {
        guard enabled else { return false }

        let now = LocalClock(now: date, timeZone: timeZone).minutesOfDay
        let start = startHour * 60 + startMinute
        let end = endHour * 60 + endMinute

        if start > end {
            return now >= start || now < end
        }
        return now >= start && now < end
    }
}
