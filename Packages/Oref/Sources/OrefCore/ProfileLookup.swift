import Foundation
import OrefModels

/// oref0's schedule lookups (`lib/profile/{basal,isf,targets,carbs}.js`).
/// No unit conversion: schedules are expected in mg/dL.
public enum ProfileLookup {
    // MARK: Basal

    /// The smallest deliverable basal rate (U/h).
    public static let minimumBasalRate = 0.01

    /// Whether a schedule may have this rate (U/h): at least `minimumBasalRate`. Not a number: no.
    public static func isSupportedBasalRate(_ rate: Decimal) -> Bool {
        BasalRates.isSupported(rate.double)
    }

    /// Whether a rate of the schedule, before rounding, is not a supported one. An empty schedule: no.
    public static func hasBasalRateBelowMinimum(_ schedule: [BasalProfileEntry]) -> Bool {
        !schedule.allSatisfy { isSupportedBasalRate($0.rate) }
    }

    /// Scheduled basal rate (U/h) at the wall-clock time, rounded to 3 decimals. Every rate of the schedule,
    /// before rounding, must be at least `minimumBasalRate`.
    /// oref0: the schedule is not sorted.
    public static func basalRate(in schedule: [BasalProfileEntry], at clock: LocalClock) throws -> Double {
        try BasalRates(schedule).rate(atMinutesOfDay: clock.minutesOfDay)
    }

    /// A basal schedule that is not empty and has every rate, before rounding, at least `minimumBasalRate`:
    /// checked and its rates read once, for any number of lookups.
    struct BasalRates {
        /// Start of each entry, minutes of the day, in the schedule's order.
        let minutes: [Int]
        /// U/h, not rounded.
        private let rates: [Double]

        /// Whether a schedule may have this rate (U/h). Not a number: no.
        static func isSupported(_ rate: Double) -> Bool {
            rate >= minimumBasalRate
        }

        /// From the start of each entry (minutes of the day) and its rate (U/h), in the schedule's order.
        init(minutes: [Int], rates: [Double]) throws {
            guard !rates.isEmpty else { throw ProfileLookupError.emptyBasalSchedule }
            guard rates.allSatisfy(Self.isSupported) else { throw ProfileLookupError.basalRateBelowMinimum }
            self.minutes = minutes
            self.rates = rates
        }

        init(_ schedule: [BasalProfileEntry]) throws {
            try self.init(minutes: schedule.map(\.minutes), rates: schedule.map(\.rate.double))
        }

        /// The rate at the wall-clock minutes of the day, rounded to 3 decimals. oref0: the schedule is not sorted.
        func rate(atMinutesOfDay now: Int) -> Double {
            var rate = rates[rates.count - 1]
            for index in 0 ..< rates.count - 1 where now >= minutes[index] && now < minutes[index + 1] {
                rate = rates[index]
                break
            }
            return rate.roundToScale(3)
        }
    }

    /// A basal schedule looked up as `BasalRates` does, where a rate under `minimumBasalRate` (or not a
    /// number) leaves the whole schedule without a rate, and an empty one fails only when looked up.
    struct LenientBasalRates {
        private let rates: BasalRates?
        private let isEmpty: Bool

        init(_ schedule: [Oref0.BasalScheduleEntry]) {
            isEmpty = schedule.isEmpty
            rates = try? BasalRates(minutes: schedule.map(\.minutes), rates: schedule.map(\.rate))
        }

        /// `BasalRates.rate(atMinutesOfDay:)`; nil for a schedule with a rate under the minimum.
        ///
        /// Throws `ProfileLookupError.emptyBasalSchedule`.
        func rate(atMinutesOfDay now: Int) throws -> Double? {
            guard !isEmpty else { throw ProfileLookupError.emptyBasalSchedule }
            return rates?.rate(atMinutesOfDay: now)
        }
    }

    /// The highest rate; the minimum is not checked here. oref0: computed as `rate * 1000 / 1000` in doubles.
    public static func maxDailyBasal(in schedule: [BasalProfileEntry]) throws -> Double {
        let rates = schedule.map(\.rate.double)
        guard var max = rates.first else { throw ProfileLookupError.emptyBasalSchedule }
        for rate in rates.dropFirst() where rate > max {
            max = rate
        }
        return max * 1000 / 1000
    }

    // MARK: ISF

    public struct Sensitivity: Equatable, Sendable {
        /// In the schedule's units.
        public var sensitivity: Double
        /// Index in the schedule as given.
        public var index: Int
        /// Minute of the day the entry stops applying; 1440 for the last.
        public var endOffset: Int
    }

    /// ISF at the wall-clock time.
    /// oref0: entries are sorted by offset first (the other schedules are not); the earliest must start at 0.
    public static func sensitivity(in isf: InsulinSensitivities, at clock: LocalClock) throws -> Sensitivity {
        let sorted = isf.sensitivities.enumerated().sorted {
            ($0.element.offset, $0.offset) < ($1.element.offset, $1.offset)
        }
        guard let first = sorted.first, var chosen = sorted.last else { throw ProfileLookupError.emptyISFSchedule }
        guard first.element.offset == 0 else { throw ProfileLookupError.isfScheduleDoesNotStartAtMidnight }
        let now = clock.minutesOfDay
        var endOffset = 1440
        for index in 0 ..< sorted.count - 1
            where now >= sorted[index].element.offset && now < sorted[index + 1].element.offset
        {
            endOffset = sorted[index + 1].element.offset
            chosen = sorted[index]
            break
        }
        return Sensitivity(
            sensitivity: chosen.element.sensitivity.double,
            index: chosen.offset,
            endOffset: endOffset
        )
    }

    /// An ISF schedule read once for any number of lookups (oref0 `isfLookup`, numbers only): sorted by
    /// offset, entries of one offset in the schedule's order.
    struct Sensitivities {
        /// Start of each entry, minutes of the day, sorted.
        private let offsets: [Int]
        private let sensitivities: [Double]

        init(_ schedule: [Oref0.SensitivityScheduleEntry]) {
            let sorted = schedule.enumerated()
                .sorted { ($0.element.minutes, $0.offset) < ($1.element.minutes, $1.offset) }
                .map(\.element)
            offsets = sorted.map(\.minutes)
            sensitivities = sorted.map(\.sensitivity)
        }

        /// The ISF at the wall-clock minutes of the day: of the first entry whose span holds them, else the last.
        /// oref0: -1 for a schedule whose first entry does not start at 0.
        ///
        /// Throws `ProfileLookupError.emptyISFSchedule`.
        func sensitivity(atMinutesOfDay now: Int) throws -> Double {
            guard let first = offsets.first else { throw ProfileLookupError.emptyISFSchedule }
            guard first == 0 else { return -1 }
            for index in 0 ..< offsets.count - 1 where now >= offsets[index] && now < offsets[index + 1] {
                return sensitivities[index]
            }
            return sensitivities[sensitivities.count - 1]
        }
    }

    // MARK: BG targets

    public struct TargetRange: Equatable, Sendable {
        /// Index in the schedule as given.
        public var index: Int
        /// The entry's `low`, or the temp target's bottom; ×18 if below 20.
        public var low: Double
        /// Equal to `low` unless a temp target is active (then its top); ×18 if below 20.
        public var high: Double
        /// `low` clamped to 80…200, not rounded.
        public var minBG: Double
        /// `high` clamped to 80…200, not rounded.
        public var maxBG: Double
        public var temptargetSet: Bool
    }

    /// The target range in effect. Preserved oref0 behaviour:
    /// - the schedule is not sorted and is matched against the time since local midnight, not the wall clock;
    /// - the entry's `high` is ignored: `high = low`;
    /// - temp targets are tried newest first and the first to match a rule decides: started with duration 0 →
    ///   cancelled; missing or zero top/bottom → stop, no temp target (even if expired or not started);
    ///   started and not expired → used;
    /// - values below 20 are taken as mmol/L (×18), then both are clamped to 80…200.
    public static func targetRange(
        in targets: BGTargets,
        tempTargets: [TempTarget],
        at clock: LocalClock
    ) throws -> TargetRange {
        let entries = targets.targets
        guard !entries.isEmpty else { throw ProfileLookupError.emptyBGTargets }
        let index = scheduleIndex(offsets: entries.map(\.offset), at: clock)

        var low = entries[index].low.double
        var high = low
        var temptargetSet = false

        // now and each start as the JSON date text carries them (`Date.millisecondsAsEncoded`): a plain floor
        // can be 1 ms off, which moves a temp target's start and expiry at the boundary
        let now = clock.milliseconds
        let newestFirst = tempTargets.enumerated()
            .map { (order: $0.offset, start: $0.element.createdAt.millisecondsAsEncoded, target: $0.element) }
            .sorted { ($1.start, $0.order) < ($0.start, $1.order) }
        for (_, start, target) in newestFirst {
            let duration = target.duration.double
            // oref0: a JavaScript `Date` drops the fraction of a millisecond
            let expires = (start + 60 * duration * 1000).rounded(.towardZero)
            let bottom = target.targetBottom?.double ?? 0
            let top = target.targetTop?.double ?? 0
            if now >= start, duration == 0 {
                break
            } else if bottom == 0 || top == 0 {
                break
            } else if now >= start, now < expires {
                high = top
                low = bottom
                temptargetSet = true
                break
            }
        }

        if high < 20 { high *= 18 }
        if low < 20 { low *= 18 }
        return TargetRange(
            index: index,
            low: low,
            high: high,
            minBG: min(200, max(80, low)),
            maxBG: min(200, max(80, high)),
            temptargetSet: temptargetSet
        )
    }

    // MARK: Carb ratio

    public struct CarbRatio: Equatable, Sendable {
        /// g/U.
        public var ratio: Double
        /// Index in the schedule as given.
        public var index: Int
    }

    /// The carb ratio in effect (grams only), matched like `targetRange`: unsorted, against the time since
    /// local midnight. oref0: its 3…150 bounds check never fires, so there is none here.
    public static func carbRatio(in carbRatios: CarbRatios, at clock: LocalClock) throws -> CarbRatio {
        guard carbRatios.units == .grams else { throw ProfileLookupError.carbRatiosInExchanges }
        let schedule = carbRatios.schedule
        guard !schedule.isEmpty else { throw ProfileLookupError.emptyCarbRatioSchedule }
        let index = scheduleIndex(offsets: schedule.map(\.offset), at: clock)
        return CarbRatio(ratio: schedule[index].ratio.double, index: index)
    }

    /// A carb ratio schedule read once for any number of lookups (oref0 `carbRatioAtTime`): sorted by offset,
    /// entries of one offset in the schedule's order, and matched against the wall clock like `Sensitivities`.
    struct CarbRatioSchedule {
        private let entries: [Oref0.CarbRatioScheduleEntry]

        init(_ schedule: [Oref0.CarbRatioScheduleEntry]) {
            entries = schedule.enumerated()
                .sorted { ($0.element.minutes, $0.offset) < ($1.element.minutes, $1.offset) }
                .map(\.element)
        }

        /// The ratio at the wall-clock minutes of the day: of the first entry whose span holds them, else the
        /// last. Nil for a schedule that is empty or does not start at 0, and for a ratio under 0.1.
        func ratio(atMinutesOfDay now: Int) -> Double? {
            guard let last = entries.last, entries[0].minutes == 0 else { return nil }
            var ratio = last.ratio
            for index in 0 ..< entries.count - 1 where now >= entries[index].minutes && now < entries[index + 1].minutes {
                ratio = entries[index].ratio
                break
            }
            return ratio >= 0.1 ? ratio : nil
        }
    }

    // MARK: -

    /// oref0 `medtronic-clock` scan: the last entry unless `offset[k] <= elapsed < offset[k + 1]` (minutes),
    /// in the order given.
    static func scheduleIndex(offsets: [Int], at clock: LocalClock) -> Int {
        let elapsed = clock.secondsSinceStartOfDay
        for index in 0 ..< offsets.count - 1
            where elapsed >= Double(offsets[index]) * 60 && elapsed < Double(offsets[index + 1]) * 60
        {
            return index
        }
        return offsets.count - 1
    }
}
