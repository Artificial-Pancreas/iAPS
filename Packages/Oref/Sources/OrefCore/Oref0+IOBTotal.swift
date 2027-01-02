import Foundation

public extension Oref0 {
    /// Insulin on board at an instant, as oref0 rounds it: `activity` to 4 decimals, the rest to 3.
    struct IOBTotal: Equatable, Sendable {
        /// Units still to act, of all doses.
        public var iob: Double
        /// Units used in the last minute.
        public var activity: Double
        /// The part of `iob` from temp basal steps.
        public var basaliob: Double
        /// The part of `iob` from boluses.
        public var bolusiob: Double
        /// The temp basal steps still acting, summed.
        public var netbasalinsulin: Double
        /// The boluses still acting, summed.
        public var bolusinsulin: Double

        public init(
            iob: Double,
            activity: Double,
            basaliob: Double,
            bolusiob: Double,
            netbasalinsulin: Double,
            bolusinsulin: Double
        ) {
            self.iob = iob
            self.activity = activity
            self.basaliob = basaliob
            self.bolusiob = bolusiob
            self.netbasalinsulin = netbasalinsulin
            self.bolusinsulin = bolusinsulin
        }
    }
}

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

    /// Insulin on board `now` (whole milliseconds since 1970), summed over `doses` in the order given
    /// (oref0 `lib/iob/total.js`).
    ///
    /// A dose counts from its own instant until `curve.dia` hours later, that end excluded. Its age is taken
    /// in whole minutes, halves up. The dose's kind splits the sums into basal and bolus.
    static func iobTotal(of doses: [InsulinDose], curve: InsulinActionCurve, at now: Double) -> IOBTotal {
        iobTotal(of: doses, inOrderOfTime: false, curve: curve, steps: nil, at: now)
    }

    /// `iobTotal` with the contributions of the temp basal steps taken from `steps`, made of the same `curve`.
    /// With `inOrderOfTime` (`doses.isInOrderOfTime`), only the doses that can count are read.
    internal static func iobTotal(
        of doses: [InsulinDose],
        inOrderOfTime: Bool,
        curve: InsulinActionCurve,
        steps: StepContributions?,
        at now: Double
    ) -> IOBTotal {
        var iob = 0.0
        var activity = 0.0
        var basaliob = 0.0
        var bolusiob = 0.0
        var netbasalinsulin = 0.0
        var bolusinsulin = 0.0

        let diaAgo = now - curve.dia * 60 * 60 * 1000
        var candidates = doses[...]
        if inOrderOfTime {
            // before these every dose is `diaAgo` or older, after them later than `now`
            let first = doses.partitionPoint { $0.date > diaAgo }
            candidates = doses[first ..< max(first, doses.partitionPoint { $0.date > now })]
        }
        for dose in candidates {
            // on the date as given, fraction included
            guard now >= dose.date, dose.date > diaAgo, dose.insulin.counts else { continue }
            // oref0: the age is counted from the date's whole milliseconds
            let minutesAgo = ((now - dose.date.rounded(.towardZero)) / 1000 / 60).roundHalfUp
            let contribution = steps?.contribution(of: dose.insulin, minutesAgo: minutesAgo)
                ?? curve.contribution(of: dose.insulin, minutesAgo: minutesAgo)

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

extension [Oref0.InsulinDose] {
    /// Whether no dose is earlier than the one before it, and each has a date.
    var isInOrderOfTime: Bool {
        allSatisfy { !$0.date.isNaN } && zip(self, dropFirst()).allSatisfy { $0.date <= $1.date }
    }

    /// The index of the first dose `isPast` holds for, when it holds from one dose on and for none before;
    /// `count` when for none.
    func partitionPoint(where isPast: (Element) -> Bool) -> Int {
        var low = 0
        var high = count
        while low < high {
            let middle = (low + high) / 2
            if isPast(self[middle]) {
                high = middle
            } else {
                low = middle + 1
            }
        }
        return low
    }
}

extension Oref0 {
    /// `iobTotal` of the doses of one insulin history at any number of instants, each instant worked out once.
    struct InsulinOnBoard {
        private let doses: [InsulinDose]
        private let dosesInOrderOfTime: Bool
        private let curve: InsulinActionCurve
        private let steps: StepContributions
        private var totals: [Double: IOBTotal] = [:]

        init(history: InsulinHistory, settings: IOBSettings) {
            doses = history.doses
            dosesInOrderOfTime = history.doses.isInOrderOfTime
            curve = InsulinActionCurve(settings: settings)
            steps = StepContributions(curve: curve)
        }

        /// Insulin on board at `time`, whole milliseconds since 1970.
        mutating func total(at time: Double) -> IOBTotal {
            if let total = totals[time] { return total }
            let total = iobTotal(of: doses, inOrderOfTime: dosesInOrderOfTime, curve: curve, steps: steps, at: time)
            totals[time] = total
            return total
        }
    }

    /// What a dose the size of a temp basal step, above the schedule or below it, adds to the totals at each
    /// whole minute of its age: `InsulinActionCurve.contribution` of each, worked out once.
    struct StepContributions {
        /// By minutes since the dose, from 0 to the end of the duration.
        private let above: [InsulinActionCurve.Contribution]
        private let below: [InsulinActionCurve.Contribution]

        /// Nothing is kept for a duration of more than 2 days, or not a number.
        init(curve: InsulinActionCurve) {
            let end = curve.dia * 60
            let minutes = 0 ..< (end >= 0 && end <= 2880 ? Int(end.rounded(.up)) + 1 : 0)
            above = minutes.map { curve.contribution(of: tempBasalStep, minutesAgo: Double($0)) }
            below = minutes.map { curve.contribution(of: -tempBasalStep, minutesAgo: Double($0)) }
        }

        /// The curve's contribution of `insulin` units given `minutesAgo`; nil when it is not kept here.
        func contribution(of insulin: Double, minutesAgo: Double) -> InsulinActionCurve.Contribution? {
            guard insulin == Oref0.tempBasalStep || insulin == -Oref0.tempBasalStep else { return nil }
            // -0 is not 0 to the curve
            guard minutesAgo.sign == .plus, minutesAgo < Double(above.count) else { return nil }
            let minute = Int(minutesAgo)
            guard Double(minute) == minutesAgo else { return nil }
            return insulin > 0 ? above[minute] : below[minute]
        }
    }
}

private extension Double {
    /// oref0 adds a number only when it is neither zero nor NaN.
    var counts: Bool {
        self != 0 && !isNaN
    }
}
