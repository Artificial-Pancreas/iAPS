import Foundation

package extension Oref0 {
    /// An amount of insulin given at an instant: a bolus, or one 0.05 U step of a temp basal's difference
    /// from the scheduled basal (negative below it).
    struct InsulinDose: Equatable, Sendable {
        /// Milliseconds since 1970. A temp basal step's can carry a fraction of a millisecond.
        package var date: Double
        /// Units.
        package var insulin: Double
        /// Decides which sums the dose goes to: `basaliob` and `netbasalinsulin`, or `bolusiob` and `bolusinsulin`.
        package var kind: Kind

        package enum Kind: Equatable, Sendable {
            case bolus
            /// A step of a temp basal.
            case basal
        }

        package init(date: Double, insulin: Double, kind: Kind) {
            self.date = date
            self.insulin = insulin
            self.kind = kind
        }
    }

    /// Insulin on board at an instant, as oref0 rounds it: `activity` to 4 decimals, the rest to 3.
    /// `Double.decimal` gives each number as oref0's JSON writes it.
    struct IOBTotal: Equatable, Sendable {
        /// Units still to act, of all doses.
        package var iob: Double
        /// Units used in the last minute.
        package var activity: Double
        /// The part of `iob` from temp basal steps.
        package var basaliob: Double
        /// The part of `iob` from boluses.
        package var bolusiob: Double
        /// The temp basal steps still acting, summed.
        package var netbasalinsulin: Double
        /// The boluses still acting, summed.
        package var bolusinsulin: Double
    }

    /// Insulin on board `now` (whole milliseconds since 1970), summed over `doses` in the order given
    /// (oref0 `lib/iob/total.js`).
    ///
    /// A dose counts from its own instant until `curve.dia` hours later, that end excluded. Its age is taken
    /// in whole minutes, halves up. The dose's kind splits the sums into basal and bolus.
    static func iobTotal(of doses: [InsulinDose], curve: InsulinActionCurve, at now: Double) -> IOBTotal {
        var iob = 0.0
        var activity = 0.0
        var basaliob = 0.0
        var bolusiob = 0.0
        var netbasalinsulin = 0.0
        var bolusinsulin = 0.0

        let diaAgo = now - curve.dia * 60 * 60 * 1000
        for dose in doses {
            // on the date as given, fraction included
            guard now >= dose.date, dose.date > diaAgo, dose.insulin.counts else { continue }
            // oref0: the age is counted from the date's whole milliseconds
            let minutesAgo = ((now - dose.date.rounded(.towardZero)) / 1000 / 60).roundHalfUp
            let contribution = curve.contribution(of: dose.insulin, minutesAgo: minutesAgo)

            if contribution.activity.counts { activity += contribution.activity }
            // oref0: a dose with nothing left on board is in neither insulin sum
            guard contribution.iob.counts else { continue }
            iob += contribution.iob
            if dose.kind == .basal {
                basaliob += contribution.iob
                netbasalinsulin += dose.insulin
            } else {
                bolusiob += contribution.iob
                bolusinsulin += dose.insulin
            }
        }

        return IOBTotal(
            iob: iob.roundToScale(3),
            activity: activity.roundToScale(4),
            basaliob: basaliob.roundToScale(3),
            bolusiob: bolusiob.roundToScale(3),
            netbasalinsulin: netbasalinsulin.roundToScale(3),
            bolusinsulin: bolusinsulin.roundToScale(3)
        )
    }
}

private extension Double {
    /// oref0 adds a number only when it is neither zero nor NaN.
    var counts: Bool {
        self != 0 && !isNaN
    }
}
