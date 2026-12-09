import Foundation

extension Date {
    /// Milliseconds since 1970 as the JSON date text carries them, which is not
    /// `floor(timeIntervalSince1970 * 1000)`.
    ///
    /// oref0 is given its dates as ISO 8601 text with fractional seconds, and the encoder
    /// (`Date.ISO8601FormatStyle`) cuts the fraction of the second counted from the 2001 reference date. The
    /// two can be 1 ms apart, so `LocalClock.milliseconds` and a temp target's start in
    /// `ProfileLookup.targetRange` are taken here: otherwise a temp target starts and expires 1 ms off at
    /// the boundary.
    package var millisecondsAsEncoded: Double {
        let seconds = timeIntervalSinceReferenceDate
        let whole = seconds.rounded(.down)
        return (whole + Date.timeIntervalBetween1970AndReferenceDate) * 1000 + ((seconds - whole) * 1000).rounded(.down)
    }
}

extension Date {
    /// The instant whose JSON date text carries `milliseconds` since 1970 (a fraction is cut):
    /// `millisecondsAsEncoded` gives them back.
    package init(millisecondsAsEncoded milliseconds: Double) {
        let milliseconds = milliseconds.rounded(.down)
        let whole = (milliseconds / 1000).rounded(.down)
        let fraction = milliseconds - whole * 1000
        var seconds = whole - Date.timeIntervalBetween1970AndReferenceDate + fraction / 1000
        // the nearest double can lie just below the millisecond
        if ((seconds - seconds.rounded(.down)) * 1000).rounded(.down) < fraction {
            seconds = seconds.nextUp
        }
        self.init(timeIntervalSinceReferenceDate: seconds)
    }
}
