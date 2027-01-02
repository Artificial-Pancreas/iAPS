import Foundation
import OrefModels

public extension Oref0 {
    /// What the categorisation of the readings reads of the loop's profile.
    struct AutotuneSettings: Equatable, Sendable {
        /// The insulin of the pump history, with no autosens ratio. `insulin.basalSchedule` is also the basal
        /// each reading's categories are weighed against.
        public var insulin: IOBSettings
        /// In the schedule's order, not sorted.
        public var sensitivities: [SensitivityScheduleEntry]
        /// g/U: how fast the carbs on board are absorbed.
        public var carbRatio: Double
        /// mg/dL per 5 minutes: the least carbs on board are taken to be absorbing.
        public var min5mCarbImpact: Double

        public init(insulin: IOBSettings, sensitivities: [SensitivityScheduleEntry], carbRatio: Double, min5mCarbImpact: Double) {
            self.insulin = insulin
            self.sensitivities = sensitivities
            self.carbRatio = carbRatio
            self.min5mCarbImpact = min5mCarbImpact
        }
    }

    /// What tuning reads of the pump's profile: the limits the results are held within.
    struct AutotunePumpProfile: Equatable, Sendable {
        /// In the schedule's order. Empty: no basal limits, and no limits at all for what is tuned after
        /// the basals (an error once a reading is categorised).
        public var basalSchedule: [BasalScheduleEntry]
        /// mg/dL per U, of the first entry of the ISF schedule; nil when it has none (then neither ISF nor
        /// carb ratio is held within limits).
        public var sensitivity: Double?
        /// g/U.
        public var carbRatio: Double
        public var autosensMax: Double
        public var autosensMin: Double
        /// How much of the ISF the readings suggest is taken, the rest from `sensitivity`.
        public var isfAdjustmentFraction: Double

        public init(
            basalSchedule: [BasalScheduleEntry],
            sensitivity: Double?,
            carbRatio: Double,
            autosensMax: Double,
            autosensMin: Double,
            isfAdjustmentFraction: Double
        ) {
            self.basalSchedule = basalSchedule
            self.sensitivity = sensitivity
            self.carbRatio = carbRatio
            self.autosensMax = autosensMax
            self.autosensMin = autosensMin
            self.isfAdjustmentFraction = isfAdjustmentFraction
        }
    }

    /// The result tuning starts from: the last one, or the loop's profile the first time.
    struct AutotunePrevious: Equatable, Sendable {
        /// In its order: each hour takes the last entry starting at or before it.
        public var basalSchedule: [BasalScheduleEntry]
        /// mg/dL per U, of the first entry of the ISF schedule; nil when it has none (an error).
        public var sensitivity: Double?
        /// g/U.
        public var carbRatio: Double
        /// Hours.
        public var dia: Double
        /// Minutes; taken only with `useCustomPeakTime`, otherwise 75 (55 for ultra-rapid).
        public var insulinPeakTime: Double
        public var useCustomPeakTime: Bool
        public var curve: InsulinCurve
        public var min5mCarbImpact: Double

        public init(
            basalSchedule: [BasalScheduleEntry],
            sensitivity: Double?,
            carbRatio: Double,
            dia: Double,
            insulinPeakTime: Double,
            useCustomPeakTime: Bool,
            curve: InsulinCurve,
            min5mCarbImpact: Double
        ) {
            self.basalSchedule = basalSchedule
            self.sensitivity = sensitivity
            self.carbRatio = carbRatio
            self.dia = dia
            self.insulinPeakTime = insulinPeakTime
            self.useCustomPeakTime = useCustomPeakTime
            self.curve = curve
            self.min5mCarbImpact = min5mCarbImpact
        }
    }

    /// Everything one autotune run reads.
    struct AutotuneInputs: Equatable, Sendable {
        public var settings: AutotuneSettings
        public var pump: AutotunePumpProfile
        public var previous: AutotunePrevious
        /// In the order read: records of one instant keep it. Read in any order otherwise.
        public var pumpHistory: [PumpHistoryRecord]
        /// In their order: of entries under 2 s apart the first counts.
        public var carbs: [CarbRecord]
        /// In any order.
        public var glucose: [GlucoseReading]
        /// Whether readings of unannounced meals are always used for the basals.
        public var categorizeUAMAsBasal: Bool
        /// Whether the insulin end time and peak are tuned as well (exponential curves only).
        public var tuneInsulinCurve: Bool
        /// The insulin given in each carb ratio period is counted up to this instant; nothing else depends
        /// on it.
        public var clock: Date
        /// Of the schedules and of the hours of the day.
        public var timeZone: TimeZone

        public init(
            settings: AutotuneSettings,
            pump: AutotunePumpProfile,
            previous: AutotunePrevious,
            pumpHistory: [PumpHistoryRecord],
            carbs: [CarbRecord],
            glucose: [GlucoseReading],
            categorizeUAMAsBasal: Bool,
            tuneInsulinCurve: Bool,
            clock: Date,
            timeZone: TimeZone
        ) {
            self.settings = settings
            self.pump = pump
            self.previous = previous
            self.pumpHistory = pumpHistory
            self.carbs = carbs
            self.glucose = glucose
            self.categorizeUAMAsBasal = categorizeUAMAsBasal
            self.tuneInsulinCurve = tuneInsulinCurve
            self.clock = clock
            self.timeZone = timeZone
        }
    }

    /// What one autotune run gives.
    struct AutotuneResult: Equatable, Sendable {
        /// U/h for each hour of the day, from midnight.
        public var hourlyRates: [Double]
        /// For each hour, whether no reading tuned it and it was moved towards its tuned neighbours instead.
        public var untuned: [Bool]
        /// mg/dL per U: the first entry of the ISF schedule.
        public var sensitivity: Double
        /// g/U, 3 decimals.
        public var carbRatio: Double
        /// mg/dL per g.
        public var csf: Double
        /// Hours.
        public var dia: Double
        /// Minutes.
        public var insulinPeakTime: Double
        /// Whether the insulin curve was tuned: the peak time is then a custom one.
        public var tunedInsulinCurve: Bool

        public init(
            hourlyRates: [Double],
            untuned: [Bool],
            sensitivity: Double,
            carbRatio: Double,
            csf: Double,
            dia: Double,
            insulinPeakTime: Double,
            tunedInsulinCurve: Bool
        ) {
            self.hourlyRates = hourlyRates
            self.untuned = untuned
            self.sensitivity = sensitivity
            self.carbRatio = carbRatio
            self.csf = csf
            self.dia = dia
            self.insulinPeakTime = insulinPeakTime
            self.tunedInsulinCurve = tunedInsulinCurve
        }
    }
}

/// Why an autotune run has no result.
public enum AutotuneError: Error, Equatable, Sendable {
    /// No reading has a date and a value of 39 mg/dL or more.
    case noReadings
    /// The pump's basal schedule is empty and a reading is categorised.
    case emptyPumpBasalSchedule
    /// The loop's basal schedule is empty and a reading is categorised.
    case emptyBasalSchedule
    /// The previous result has no ISF entry.
    case emptyPreviousSensitivities
    /// The previous result's basal schedule has a rate under the minimum at or before an hour.
    case previousBasalRateBelowMinimum
    /// The pump's basal schedule has a rate under the minimum.
    case pumpBasalRateBelowMinimum
    /// No entry of the previous result's basal schedule starts at midnight.
    case previousBasalNotFromMidnight
    /// No entry of the pump's basal schedule starts at midnight.
    case pumpBasalNotFromMidnight
    /// The insulin end time or peak tuned is so large that adding to it changes nothing.
    case endlessInsulinCurveCandidates
    /// Fewer than three insulin end times were tried.
    case tooFewInsulinEndTimes
}
