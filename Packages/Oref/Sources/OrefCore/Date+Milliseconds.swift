import Foundation

extension Date {
    /// Milliseconds since 1970 as `Date.ISO8601FormatStyle` with fractional seconds writes this date: it cuts
    /// the second counted from 2001 to milliseconds, which is not `floor(timeIntervalSince1970 * 1000)`.
    var millisecondsAsEncoded: Double {
        let seconds = timeIntervalSinceReferenceDate
        let whole = seconds.rounded(.down)
        return (whole + Date.timeIntervalBetween1970AndReferenceDate) * 1000 + ((seconds - whole) * 1000).rounded(.down)
    }
}
