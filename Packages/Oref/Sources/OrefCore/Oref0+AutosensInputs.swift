import Foundation

public extension Oref0 {
    /// What `autosens` reads of the profile and of the pump's basal schedule.
    struct AutosensSettings: Equatable, Sendable {
        /// The insulin of the pump history, worked out as `iob` does: without a temp target set (no exercise
        /// ratio) and without an autosens ratio, whatever these settings say.
        public var insulin: IOBSettings
        /// In the schedule's order, not sorted.
        public var sensitivities: [SensitivityScheduleEntry]
        /// The pump's basal schedule, in its order: the scheduled basal at each reading, for the insulin rule
        /// of unannounced meals. Empty: an error once a reading is looked at; a rate under
        /// `ProfileLookup.minimumBasalRate` (or not a number): no scheduled basal.
        public var pumpBasalSchedule: [BasalScheduleEntry]
        /// mg/dL per U: the ISF the ratio adjusts.
        public var sens: Double
        /// U/h.
        public var maxDailyBasal: Double
        /// The ratio is held at least at `autosensMin`, then at most at `autosensMax`.
        public var autosensMin: Double
        public var autosensMax: Double
        /// g/U.
        public var carbRatio: Double
        /// mg/dL per 5 minutes: the least carbs on board are taken to be absorbing.
        public var min5mCarbImpact: Double
        /// Whether a rewind of the pump starts the readings looked at.
        public var rewindResetsAutosens: Bool
        /// Whether a temp target above 100 mg/dL adds a deviation of its own (high temp target raises
        /// sensitivity, or exercise mode).
        public var countsTempTargets: Bool

        public init(
            insulin: IOBSettings,
            sensitivities: [SensitivityScheduleEntry],
            pumpBasalSchedule: [BasalScheduleEntry],
            sens: Double,
            maxDailyBasal: Double,
            autosensMin: Double,
            autosensMax: Double,
            carbRatio: Double,
            min5mCarbImpact: Double,
            rewindResetsAutosens: Bool,
            countsTempTargets: Bool
        ) {
            self.insulin = insulin
            self.sensitivities = sensitivities
            self.pumpBasalSchedule = pumpBasalSchedule
            self.sens = sens
            self.maxDailyBasal = maxDailyBasal
            self.autosensMin = autosensMin
            self.autosensMax = autosensMax
            self.carbRatio = carbRatio
            self.min5mCarbImpact = min5mCarbImpact
            self.rewindResetsAutosens = rewindResetsAutosens
            self.countsTempTargets = countsTempTargets
        }
    }

    /// A temp target, or the cancel of one.
    struct TempTargetRecord: Equatable, Sendable {
        /// Counts in the whole milliseconds of its JSON text.
        public var start: Date
        /// Minutes; 0: a cancel.
        public var duration: Double
        /// mg/dL; nil for none.
        public var top: Double?
        public var bottom: Double?

        public init(start: Date, duration: Double, top: Double?, bottom: Double?) {
            self.start = start
            self.duration = duration
            self.top = top
            self.bottom = bottom
        }
    }

    /// Everything one sensitivity detection reads.
    struct AutosensInputs: Equatable, Sendable {
        public var settings: AutosensSettings
        /// In its order, newest first: the scan for a rewind leaves the first record out.
        public var pumpHistory: [PumpHistoryRecord]
        /// Each at the time it was created.
        public var carbs: [CarbRecord]
        /// Newest first, in their order: they are never sorted.
        public var glucose: [GlucoseReading]
        /// In any order.
        public var tempTargets: [TempTargetRecord]
        /// Counts in the whole milliseconds of its JSON text (`Date.millisecondsAsEncoded`).
        public var clock: Date
        /// Of the schedules and of the hours of the day.
        public var timeZone: TimeZone

        public init(
            settings: AutosensSettings,
            pumpHistory: [PumpHistoryRecord],
            carbs: [CarbRecord],
            glucose: [GlucoseReading],
            tempTargets: [TempTargetRecord],
            clock: Date,
            timeZone: TimeZone
        ) {
            self.settings = settings
            self.pumpHistory = pumpHistory
            self.carbs = carbs
            self.glucose = glucose
            self.tempTargets = tempTargets
            self.clock = clock
            self.timeZone = timeZone
        }
    }

    /// What one detection gives.
    struct AutosensResult: Equatable, Sendable {
        /// 2 decimals, within the limits; NaN for a `maxDailyBasal` of 0, or a `sens` of 0 with a median of 0.
        public var ratio: Double
        /// `sens / ratio`, whole; ±infinity for a ratio of 0, NaN for a ratio that is NaN.
        public var newisf: Double
        /// The deviations the ratio is taken from, before the zeros padding them.
        public var deviations: Int
        /// Zeros added to the deviations, for fewer than 96 of them.
        public var zerosAdded: Int
        /// The median of the deviations, padded: below 0 sensitive, above 0 resistant.
        public var median: Double
        /// Whether the ratio was held at a limit (always for a ratio that is NaN).
        public var isLimited: Bool

        public init(ratio: Double, newisf: Double, deviations: Int, zerosAdded: Int, median: Double, isLimited: Bool) {
            self.ratio = ratio
            self.newisf = newisf
            self.deviations = deviations
            self.zerosAdded = zerosAdded
            self.median = median
            self.isLimited = isLimited
        }
    }
}

/// Why a sensitivity detection has no answer.
public enum AutosensError: Error, Equatable, Sendable {
    /// The change between two readings is not a number (readings of infinite value).
    case deltaNotANumber
}
