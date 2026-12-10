import Foundation
import OrefModels

public extension Oref0 {
    /// What `iob` reads of the profile and of autosens.
    struct IOBSettings: Equatable, Sendable {
        /// Hours a dose acts for, as set: `InsulinActionCurve` raises it to the least its curve takes.
        public var dia: Double
        public var curve: InsulinCurve
        public var useCustomPeakTime: Bool
        /// Minutes; used only with `useCustomPeakTime`.
        public var insulinPeakTime: Double
        /// U/h; the scheduled basal when `basalSchedule` is empty.
        public var currentBasal: Double
        /// In the schedule's order, not sorted. Every rate must be at least `ProfileLookup.minimumBasalRate`.
        public var basalSchedule: [BasalScheduleEntry]
        /// Whether a suspension counts as a temp basal of 0 U/h.
        public var suspendZerosIOB: Bool
        public var exerciseMode: Bool
        public var temptargetSet: Bool
        /// mg/dL; the target is the middle of the two.
        public var minBG: Double
        public var maxBG: Double
        /// mg/dL; 0 stands for 160.
        public var halfBasalExerciseTarget: Double
        public var autosensMax: Double
        /// nil: no autosens.
        public var autosensRatio: Double?

        public init(
            dia: Double,
            curve: InsulinCurve,
            useCustomPeakTime: Bool = false,
            insulinPeakTime: Double = 0,
            currentBasal: Double,
            basalSchedule: [BasalScheduleEntry],
            suspendZerosIOB: Bool = false,
            exerciseMode: Bool = false,
            temptargetSet: Bool = false,
            minBG: Double,
            maxBG: Double,
            halfBasalExerciseTarget: Double = 0,
            autosensMax: Double = 0,
            autosensRatio: Double? = nil
        ) {
            self.dia = dia
            self.curve = curve
            self.useCustomPeakTime = useCustomPeakTime
            self.insulinPeakTime = insulinPeakTime
            self.currentBasal = currentBasal
            self.basalSchedule = basalSchedule
            self.suspendZerosIOB = suspendZerosIOB
            self.exerciseMode = exerciseMode
            self.temptargetSet = temptargetSet
            self.minBG = minBG
            self.maxBG = maxBG
            self.halfBasalExerciseTarget = halfBasalExerciseTarget
            self.autosensMax = autosensMax
            self.autosensRatio = autosensRatio
        }
    }

    /// A rate of the basal schedule, from its start until the next entry's.
    struct BasalScheduleEntry: Equatable, Sendable {
        /// Start, minutes of the day.
        public var minutes: Int
        /// U/h.
        public var rate: Double

        public init(minutes: Int, rate: Double) {
            self.minutes = minutes
            self.rate = rate
        }
    }

    /// A record of the pump history: what `iob` and `meal` read of it.
    struct PumpHistoryRecord: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            case bolus
            case tempBasal
            /// The duration of the temp basal of the same instant.
            case tempBasalDuration
            case pumpSuspend
            case pumpResume
            /// Carbs of a bolus wizard: read by `meal` only.
            case bolusWizard
            /// Carbs of a journal meal marker: read by `meal` only.
            case journalCarbs
            /// A rewind of the pump (a reservoir or site change): read by `autosens` only.
            case rewind
            /// Not read; it still has its place in the history.
            case other
        }

        public var kind: Kind
        /// Records of one kind and id are one record.
        public var id: String
        public var timestamp: Date
        /// Units, of a bolus.
        public var amount: Double?
        /// U/h, of a temp basal.
        public var rate: Double?
        /// Whether a temp basal is a percentage of the schedule and not a rate: not read then.
        public var isPercentTemp: Bool
        /// Minutes, of a temp basal duration.
        public var duration: Double?
        /// Grams, of a bolus wizard or a journal meal marker.
        public var carbInput: Double?

        public init(
            kind: Kind,
            id: String,
            timestamp: Date,
            amount: Double? = nil,
            rate: Double? = nil,
            isPercentTemp: Bool = false,
            duration: Double? = nil,
            carbInput: Double? = nil
        ) {
            self.kind = kind
            self.id = id
            self.timestamp = timestamp
            self.amount = amount
            self.rate = rate
            self.isPercentTemp = isPercentTemp
            self.duration = duration
            self.carbInput = carbInput
        }
    }

    /// What `iob` gives.
    struct IOBResult: Equatable, Sendable {
        /// Insulin on board at one instant.
        public struct Tick: Equatable, Sendable {
            /// Whole milliseconds since 1970.
            public var time: Double
            public var total: IOBTotal
            /// With a zero temp from a minute past the clock on.
            public var withZeroTemp: IOBTotal

            public init(time: Double, total: IOBTotal, withZeroTemp: IOBTotal) {
                self.time = time
                self.total = total
                self.withZeroTemp = withZeroTemp
            }
        }

        public struct LastTemp: Equatable, Sendable {
            /// Start, whole milliseconds since 1970.
            public var date: Double
            /// U/h.
            public var rate: Double
            /// Minutes, rounded to 2 decimals.
            public var duration: Double

            public init(date: Double, rate: Double, duration: Double) {
                self.date = date
                self.rate = rate
                self.duration = duration
            }
        }

        /// At the clock and every 5 minutes after it.
        public var ticks: [Tick]
        /// Milliseconds since 1970; 0 when there is none.
        public var lastBolusTime: Double
        public var lastTemp: LastTemp?

        public init(ticks: [Tick], lastBolusTime: Double, lastTemp: LastTemp?) {
            self.ticks = ticks
            self.lastBolusTime = lastBolusTime
            self.lastTemp = lastTemp
        }
    }
}
