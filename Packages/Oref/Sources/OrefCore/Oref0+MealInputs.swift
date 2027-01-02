import Foundation

public extension Oref0 {
    /// What `meal` reads of the profile.
    struct MealSettings: Equatable, Sendable {
        /// The insulin of the pump history, worked out as `iob` does.
        public var insulin: IOBSettings
        /// The current one, g/U: stands in where `carbRatioSchedule` has no usable ratio.
        public var carbRatio: Double
        /// mg/dL per 5 minutes: the least a carb entry is taken to be absorbing.
        public var min5mCarbImpact: Double
        /// g; NaN for none.
        public var maxCOB: Double
        /// In the schedule's order, not sorted.
        public var sensitivities: [SensitivityScheduleEntry]
        /// Hours a carb entry counts in the carbs on board: held to 3...12; nil or NaN for 6.
        public var maxMealAbsorptionTime: Double?
        /// Whether half of the current deviation is the least each bucket after a meal absorbs.
        public var applyCurrentDeviation: Bool
        /// The carb ratios of the day, in the schedule's order, not sorted.
        public var carbRatioSchedule: [CarbRatioScheduleEntry]

        public init(
            insulin: IOBSettings,
            carbRatio: Double,
            min5mCarbImpact: Double,
            maxCOB: Double,
            sensitivities: [SensitivityScheduleEntry],
            maxMealAbsorptionTime: Double? = nil,
            applyCurrentDeviation: Bool = true,
            carbRatioSchedule: [CarbRatioScheduleEntry] = []
        ) {
            self.insulin = insulin
            self.carbRatio = carbRatio
            self.min5mCarbImpact = min5mCarbImpact
            self.maxCOB = maxCOB
            self.sensitivities = sensitivities
            self.maxMealAbsorptionTime = maxMealAbsorptionTime
            self.applyCurrentDeviation = applyCurrentDeviation
            self.carbRatioSchedule = carbRatioSchedule
        }

        /// `maxMealAbsorptionTime` as the calculation uses it, in whole milliseconds.
        var maxMealAbsorptionMilliseconds: Double {
            var hours = maxMealAbsorptionTime ?? 6
            if hours.isNaN { hours = 6 }
            hours = min(12, max(3, hours))
            return (hours * 60 * 60 * 1000).roundHalfUpSigned
        }
    }

    /// An ISF, from its start until the next entry's.
    struct SensitivityScheduleEntry: Equatable, Sendable {
        /// Start, minutes of the day.
        public var minutes: Int
        /// mg/dL per U.
        public var sensitivity: Double

        public init(minutes: Int, sensitivity: Double) {
            self.minutes = minutes
            self.sensitivity = sensitivity
        }
    }

    /// A carb ratio, from its start until the next entry's.
    struct CarbRatioScheduleEntry: Equatable, Sendable {
        /// Start, minutes of the day.
        public var minutes: Int
        /// g/U.
        public var ratio: Double

        public init(minutes: Int, ratio: Double) {
            self.minutes = minutes
            self.ratio = ratio
        }
    }

    /// A glucose reading.
    struct GlucoseReading: Equatable, Sendable {
        /// Milliseconds since 1970.
        public var date: Double
        /// mg/dL; `sgv` stands in for a value that is missing, 0 or NaN.
        public var glucose: Double?
        public var sgv: Double?
        /// Whether the reading is a calibration (`type` `cal`): only Auto ISF's glucose status reads it.
        public var isCalibration: Bool

        public init(date: Double, glucose: Double?, sgv: Double?, isCalibration: Bool = false) {
            self.date = date
            self.glucose = glucose
            self.sgv = sgv
            self.isCalibration = isCalibration
        }
    }

    /// A carb entry.
    struct CarbRecord: Equatable, Sendable {
        /// The meal's time; counts in the whole milliseconds of its JSON text.
        public var date: Date
        /// Grams.
        public var carbs: Double

        public init(date: Date, carbs: Double) {
            self.date = date
            self.carbs = carbs
        }
    }

    /// What `meal` gives.
    struct MealResult: Equatable, Sendable {
        /// Grams of the carb entries counted, 3 decimals; by source: entered, bolus wizard, journal.
        public var carbs: Double
        public var nsCarbs: Double
        public var bwCarbs: Double
        public var journalCarbs: Double
        /// Grams still to absorb, whole.
        public var mealCOB: Double
        /// mg/dL per 5 minutes, 2 decimals: the newest reading's deviation; nil when it has none. Can be NaN.
        public var currentDeviation: Double?
        /// Over the last 45 minutes, 2 decimals: the highest deviation, 0 or more, and the lowest, 999 or less.
        public var maxDeviation: Double
        public var minDeviation: Double
        /// 3 decimals: how fast the deviation fell since the highest (0 or less), rose since the lowest (0 or
        /// more, 999 without). NaN without a current deviation.
        public var slopeFromMaxDeviation: Double
        public var slopeFromMinDeviation: Double
        /// Whole numbers, newest first, of the last 45 minutes.
        public var allDeviations: [Double]
        /// Milliseconds since 1970 of the newest carb entry counted; 0 for none.
        public var lastCarbTime: Double
        /// Whether a bolus wizard's carbs were counted.
        public var bwFound: Bool

        public init(
            carbs: Double,
            nsCarbs: Double,
            bwCarbs: Double,
            journalCarbs: Double,
            mealCOB: Double,
            currentDeviation: Double?,
            maxDeviation: Double,
            minDeviation: Double,
            slopeFromMaxDeviation: Double,
            slopeFromMinDeviation: Double,
            allDeviations: [Double],
            lastCarbTime: Double,
            bwFound: Bool
        ) {
            self.carbs = carbs
            self.nsCarbs = nsCarbs
            self.bwCarbs = bwCarbs
            self.journalCarbs = journalCarbs
            self.mealCOB = mealCOB
            self.currentDeviation = currentDeviation
            self.maxDeviation = maxDeviation
            self.minDeviation = minDeviation
            self.slopeFromMaxDeviation = slopeFromMaxDeviation
            self.slopeFromMinDeviation = slopeFromMinDeviation
            self.allDeviations = allDeviations
            self.lastCarbTime = lastCarbTime
            self.bwFound = bwFound
        }
    }
}

/// Why the carbs on board could not be worked out.
public enum MealError: Error, Equatable, Sendable {
    /// There is no glucose reading.
    case noGlucose
    /// A reading the deviations need has no value.
    case readingWithoutValue
}
