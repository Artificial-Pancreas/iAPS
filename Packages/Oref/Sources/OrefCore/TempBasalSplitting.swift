import Foundation

package extension Oref0 {
    /// A temp basal, or a part of one: a rate from an instant on, for a number of minutes.
    struct TempBasalPiece: Equatable, Sendable {
        /// Start, milliseconds since 1970.
        package var date: Double
        /// U/h.
        package var rate: Double
        /// Minutes, possibly a fraction; nil when the pump history has none. Only a piece longer than nothing
        /// counts as insulin.
        package var duration: Double?

        package init(date: Double, rate: Double, duration: Double?) {
            self.date = date
            self.rate = rate
            self.duration = duration
        }
    }

    // MARK: Schedule

    /// `piece` cut into parts of 30 minutes at most, at the boundaries of the basal schedule (`boundaries`,
    /// minutes of the day, in the schedule's order) and at midnight; in order of time (oref0
    /// `lib/iob/history.js`, `splitTimespan`).
    ///
    /// A part starts where its wall-clock hour and minute in `timeZone` say, read again for every part: the
    /// seconds of the start carry over into each part, and a part can end up to a minute past a boundary.
    /// A piece without duration stays whole, and so does every piece when there are no boundaries.
    ///
    /// Every part is cut once per round, at the first boundary of the list that cuts it, until none is cut.
    /// oref0: midnight cuts only when a boundary lies before the part's end on the next day.
    ///
    /// Throws `InsulinHistoryError.endlessTempBasalSteps` for a piece longer than `longestSplitPiece` when
    /// there are boundaries.
    static func splitTimespan(
        _ piece: TempBasalPiece,
        atMinutes boundaries: [Int],
        timeZone: TimeZone
    ) throws -> [TempBasalPiece] {
        var wallClock = WallClockMinutes(timeZone: timeZone)
        return try splitTimespan(piece, atMinutes: boundaries, wallClock: &wallClock)
    }

    /// The longest piece `splitTimespan` cuts, minutes: 30 days, 1,440 parts of 30 minutes plus a cut per
    /// boundary and day.
    static let longestSplitPiece = 43200.0

    /// `splitTimespan` in the time zone of `wallClock`.
    internal static func splitTimespan(
        _ piece: TempBasalPiece,
        atMinutes boundaries: [Int],
        wallClock: inout WallClockMinutes
    ) throws -> [TempBasalPiece] {
        // without boundaries nothing is cut; a NaN duration is not over the limit
        if !boundaries.isEmpty, let duration = piece.duration, duration > longestSplitPiece {
            throw InsulinHistoryError.endlessTempBasalSteps
        }
        var parts = [piece]
        var anyWasCut = true
        while anyWasCut {
            var round: [TempBasalPiece] = []
            anyWasCut = false
            for part in parts {
                if let (first, second) = splitOnce(part, atMinutes: boundaries, wallClock: &wallClock) {
                    round.append(first)
                    round.append(second)
                    anyWasCut = true
                } else {
                    round.append(part)
                }
            }
            parts = round
        }
        return parts
    }

    /// The two parts of `piece` at the first boundary that cuts it; nil when none does.
    private static func splitOnce(
        _ piece: TempBasalPiece,
        atMinutes boundaries: [Int],
        wallClock: inout WallClockMinutes
    ) -> (TempBasalPiece, TempBasalPiece)? {
        guard let duration = piece.duration, !boundaries.isEmpty else { return nil }
        let start = Double(wallClock.minutesOfDay(atMilliseconds: piece.date))
        let end = start + duration

        for boundary in boundaries {
            let boundary = Double(boundary)
            let inside = start < boundary && end > boundary
            let overMidnight = end > 1440 && boundary < end - 1440
            guard duration > 30 || inside || overMidnight else { continue }

            let firstDuration: Double = if duration > 30 {
                30
            } else {
                (end > 1440 ? 1440 : boundary) - start
            }
            return (
                TempBasalPiece(date: piece.date, rate: piece.rate, duration: firstDuration),
                TempBasalPiece(date: piece.date + firstDuration * 60 * 1000, rate: piece.rate, duration: duration - firstDuration)
            )
        }
        return nil
    }

    // MARK: Suspensions

    /// `piece` without the time the pump was suspended for: shortened, moved later, or cut in parts, in
    /// oref0's order (oref0 `lib/iob/history.js`, `splitAroundSuspends`).
    ///
    /// Before the end of a suspension that began before the history, the piece is emptied or starts at that
    /// end. Past the start of the current suspension it is emptied or ends there, unless it starts after
    /// `now` (milliseconds since 1970): the zero temp ahead keeps its length. An emptied piece (0 minutes) is
    /// returned as it is. Each suspension then takes its time out of every part.
    ///
    /// A part that lies inside a suspension is emptied where it is. No duration comes out negative unless
    /// the piece's own is.
    /// A piece without duration can move and stays without duration. A suspension no longer than nothing
    /// cuts nothing (oref0 would not return).
    static func splitAroundSuspends(_ piece: TempBasalPiece, _ suspensions: PumpSuspensions, now: Double) -> [TempBasalPiece] {
        var date = piece.date
        // a missing duration takes part in the arithmetic as oref0's: every comparison fails
        var duration = piece.duration ?? .nan

        if let resume = suspensions.priorSuspensionEnd, date < resume {
            if date + duration * 60 * 1000 < resume {
                duration = 0
            } else {
                duration = (date + duration * 60 * 1000 - resume) / 60 / 1000
                date = resume
            }
        }

        let startsAhead = date > now
        if !startsAhead, let suspend = suspensions.currentSuspensionStart, date + duration * 60 * 1000 > suspend {
            if date > suspend {
                duration = 0
            } else {
                duration = (suspend - date) / 60 / 1000
            }
        }

        var parts = [(date: date, duration: duration)]

        if duration != 0 {
            for suspension in suspensions.suspensions {
                let suspendStart = suspension.date
                let suspendEnd = suspendStart + (suspension.duration ?? .nan) * 60 * 1000
                if suspendEnd <= suspendStart { continue }

                // a part added here is looked at as well
                var index = 0
                while index < parts.count {
                    let part = parts[index]
                    let end = part.date + part.duration * 60 * 1000
                    if part.date <= suspendStart, end > suspendStart {
                        // started before the suspend, ends after its start
                        if end > suspendEnd {
                            parts.append((date: suspendEnd, duration: (end - suspendEnd) / 60 / 1000))
                        }
                        parts[index].duration = (suspendStart - part.date) / 60 / 1000
                    } else if suspendStart <= part.date, suspendEnd > part.date {
                        // started while suspended
                        if end <= suspendEnd {
                            parts[index].duration = 0
                        } else {
                            parts[index].duration = (end - suspendEnd) / 60 / 1000
                            parts[index].date = suspendEnd
                        }
                    }
                    index += 1
                }
            }
        }

        return parts.map {
            TempBasalPiece(date: $0.date, rate: piece.rate, duration: $0.duration.isNaN ? nil : $0.duration)
        }
    }
}
