import Foundation

public extension Oref0 {
    /// Sensitivity detection (oref0 `lib/determine-basal/autosens.js`): the ratio of the insulin needed to the
    /// insulin scheduled, from the median of the most recent `deviations` deviations of the glucose readings
    /// from what the insulin explains, those of carb absorption and unannounced meals left out, and the ISF
    /// adjusted by it.
    ///
    /// The readings looked at are those since the last rewind of the pump (with `rewindResetsAutosens`), else
    /// of the 24 h before the clock, with no limit ahead (`autosensPass`). Throws `InsulinHistoryError`,
    /// `ProfileLookupError.emptyISFSchedule` and `.emptyBasalSchedule` (the pump's schedule) once a reading
    /// needs them, and `AutosensError`.
    static func autosens(_ inputs: AutosensInputs, deviations: Int) throws -> AutosensResult {
        try autosensPass(inputs).result(deviations: deviations)
    }

    /// `autosens` for each number of deviations, from one pass over the readings.
    static func autosens(_ inputs: AutosensInputs, deviations: [Int]) throws -> [AutosensResult] {
        let pass = try autosensPass(inputs)
        return deviations.map(pass.result(deviations:))
    }

    /// The readings of a detection looked at once: the deviations each pushed, for any number of them kept.
    struct AutosensPass: Equatable, Sendable {
        /// The deviations pushed, oldest first: mg/dL per 5 minutes, 2 decimals; a high temp target's; 0 at
        /// the first reading of each even hour.
        public let pushed: [Double]
        /// For each reading counted, the end in `pushed` of what it pushed (it may be nothing).
        public let readingEnds: [Int]
        /// One mark per reading, as the oref0 log writes them: `+` `-` a deviation counted (`-` for 0 as
        /// well), `x` one left out, `(` carbs and `u(` an unannounced meal starting, `)` ending, `!` a reading
        /// without a valid value, `<n>g` the carbs on board, `<h>h` the hour, `=` a zero added at it; a space
        /// at the end.
        public let marks: String
        /// Whether a rewind set the start of the readings looked at.
        public let startsAtRewind: Bool
        let settings: AutosensSettings

        /// The ratio from the most recent `lookback` deviations (0: 96).
        ///
        /// oref0: after each reading one deviation is taken off the front when there are more than the
        /// lookback, though a reading can push up to three.
        public func result(deviations lookback: Int) -> AutosensResult {
            let lookback = lookback == 0 ? 96 : lookback
            var start = 0
            for end in readingEnds {
                if end - start > lookback, end > start {
                    start += 1
                }
            }
            return Oref0.autosensRatio(deviations: Array(pushed[start...]), settings: settings)
        }
    }

    /// The deviations of a detection, before any is taken off for the lookback.
    ///
    /// Throws as `autosens`.
    static func autosensPass(_ inputs: AutosensInputs) throws -> AutosensPass {
        let settings = inputs.settings
        let now = inputs.clock.millisecondsAsEncoded

        var siteChange = now - 24 * 60 * 60 * 1000
        var startsAtRewind = false
        // oref0: the first record of the history is not looked at
        if settings.rewindResetsAutosens, let rewind = inputs.pumpHistory.dropFirst().first(where: { $0.kind == .rewind }) {
            siteChange = rewind.timestamp.millisecondsAsEncoded
            startsAtRewind = true
        }

        var insulinSettings = settings.insulin
        insulinSettings.temptargetSet = false
        insulinSettings.autosensRatio = nil
        let history = try insulinHistory(
            settings: insulinSettings,
            pumpHistory: inputs.pumpHistory,
            clock: inputs.clock,
            zeroTempDuration: nil,
            timeZone: inputs.timeZone
        )
        var insulin = InsulinOnBoard(history: history, settings: insulinSettings)

        let buckets = autosensBuckets(inputs.glucose, since: siteChange)
        var meals = AutosensMealQueue(
            mealTreatments(carbs: inputs.carbs, pumpHistory: inputs.pumpHistory),
            firstBucketDate: buckets.first?.date
        )
        var exclusion = AutosensMealExclusion(carbRatio: settings.carbRatio, min5mCarbImpact: settings.min5mCarbImpact)
        var tempTargets = AutosensTempTargets(inputs.tempTargets)
        let sensitivities = ProfileLookup.Sensitivities(settings.sensitivities)
        let pumpBasal = ProfileLookup.LenientBasalRates(settings.pumpBasalSchedule)
        var wallClock = WallClockMinutes(timeZone: inputs.timeZone)

        var marks = ""
        var pushed: [Double] = []
        var readingEnds: [Int] = []
        for index in buckets.indices.dropFirst(3) {
            let time = buckets[index].date.timeClipped
            let minutesOfDay = wallClock.minutesOfDay(atMilliseconds: time)
            let sens = try sensitivities.sensitivity(atMinutesOfDay: minutesOfDay)
            guard let bg = buckets[index].glucose else { continue }
            // oref0: a bucket of 39 is kept, but voids the deviations of up to three readings
            guard let last = buckets[index - 1].glucose, let old = buckets[index - 3].glucose,
                  isValidReading(bg), isValidReading(last), isValidReading(old)
            else {
                marks += "!"
                continue
            }

            // oref0: one bucket apart, whatever the time between (no gap is filled)
            let delta = bg - last
            let currentBasal = try pumpBasal.rate(atMinutesOfDay: minutesOfDay)
            let iob = insulin.total(at: time)
            let insulinImpact = ((-iob.activity * sens * 5 * 100).roundHalfUpSigned / 100).toFixed2
            guard !delta.isNaN else { throw AutosensError.deltaNotANumber }
            var deviation = delta - insulinImpact
            if bg < 80, deviation > 0 {
                deviation = 0
            }
            deviation = deviation.toFixed2

            // oref0: one meal record per reading, a bolus as well, so carbs after many boluses count late
            if let carbs = meals.pop(before: time) {
                exclusion.add(carbs: carbs, marks: &marks)
            }
            let kind = exclusion.classify(
                deviation: deviation, sens: sens, iob: iob.iob, currentBasal: currentBasal, marks: &marks
            )
            if kind == .nonMeal {
                // oref0: a deviation of 0 is marked as negative
                marks += deviation > 0 ? "+" : "-"
                pushed.append(deviation)
            } else {
                marks += "x"
            }
            // oref0: counted for every reading, those left out for meals as well
            if settings.countsTempTargets, let target = tempTargets.target(at: time), target > 100 {
                marks += "-"
                pushed.append(-(target - 100) / 20)
            }
            let minute = minutesOfDay % 60
            let hour = minutesOfDay / 60
            if minute >= 0, minute < 5 {
                marks += "\(hour)h"
                if hour % 2 == 0 {
                    marks += "="
                    pushed.append(0)
                }
            }
            readingEnds.append(pushed.count)
        }
        marks += " "

        return AutosensPass(
            pushed: pushed, readingEnds: readingEnds, marks: marks, startsAtRewind: startsAtRewind, settings: settings
        )
    }
}

extension Oref0 {
    /// A bucket of readings: the time of its first, and the value, averaged.
    struct AutosensBucket: Equatable {
        /// Milliseconds since 1970.
        var date: Double
        /// mg/dL; nil for a reading without one.
        var glucose: Double?
    }

    /// The readings (newest first) in buckets, oldest first by their place in the list: a reading over 2
    /// minutes from the one before it in the list starts a bucket, else it is averaged into the last one.
    ///
    /// Left out: a reading without a finite date or after one without, one of an error code (under 39) or
    /// after one, and one before `siteChange` (milliseconds since 1970). The oldest reading is the first
    /// bucket, whatever it is, and is then dropped with what was averaged into it.
    static func autosensBuckets(_ glucose: [GlucoseReading], since siteChange: Double) -> [AutosensBucket] {
        let readings = Array(glucose.reversed())
        guard let oldest = readings.first else { return [] }
        let values = readings.map { reading -> Double? in
            if let glucose = reading.glucose, glucose != 0, !glucose.isNaN { return glucose }
            return reading.sgv
        }

        var buckets = [AutosensBucket(date: oldest.date, glucose: values[0])]
        for index in readings.indices.dropFirst() {
            guard readings[index].date.isFinite, readings[index - 1].date.isFinite else { continue }
            // oref0: the reading after an error code is left out too
            if let value = values[index], value < 39 { continue }
            if let value = values[index - 1], value < 39 { continue }
            let time = readings[index].date.timeClipped
            let lastTime = readings[index - 1].date.timeClipped
            if (time - siteChange) / (60 * 60 * 1000) < 0 { continue }

            // oref0: the time from the reading before it in the list, not from the bucket
            let elapsed = (time - lastTime) / (60 * 1000)
            if abs(elapsed) > 2 {
                buckets.append(AutosensBucket(date: time, glucose: values[index]))
            } else {
                // oref0: a running average of each reading with the average so far
                let last = buckets.count - 1
                buckets[last].glucose = ((buckets[last].glucose ?? .nan) + (values[index] ?? .nan)) / 2
            }
        }
        buckets.removeFirst()
        return buckets
    }

    /// A value a deviation can be taken from: a number, 40 mg/dL or more.
    static func isValidReading(_ value: Double) -> Bool {
        !value.isNaN && value != 0 && !(value < 40)
    }
}

extension Oref0 {
    /// The meal records (carb entries at their creation, boluses, journal and bolus wizard carbs) still to be
    /// reached by the readings: oldest last.
    struct AutosensMealQueue {
        private(set) var meals: [MealTreatment]

        /// `treatments` sorted newest first (those of one instant in their order), and those older than the
        /// first bucket left out, but for the newest.
        init(_ treatments: [MealTreatment], firstBucketDate: Double?) {
            var meals = treatments.enumerated()
                .sorted { $0.element.time != $1.element.time ? $0.element.time > $1.element.time : $0.offset < $1.offset }
                .map(\.element)
            if let date = firstBucketDate, date != 0, !date.isNaN, meals.count > 1 {
                let first = date.timeClipped
                // oref0: the newest record is kept, however old
                meals = [meals[0]] + meals.dropFirst().filter { !($0.time < first) }
            }
            self.meals = meals
        }

        /// Takes the oldest record off when it is before `time` (milliseconds since 1970): its carbs when they
        /// are 1 g or more, else nil. One record at most, a bolus as well.
        mutating func pop(before time: Double) -> Double? {
            guard let oldest = meals.last, oldest.time < time else { return nil }
            meals.removeLast()
            guard let carbs = oldest.carbs, carbs >= 1 else { return nil }
            return carbs
        }
    }

    /// Whether a reading is left out for carb absorption or an unannounced meal, from the carbs on board,
    /// absorbed by the deviations, and the insulin on board.
    struct AutosensMealExclusion: Equatable {
        enum Kind: Equatable {
            /// Carbs absorbing.
            case carbs
            /// An unannounced meal.
            case unannounced
            case nonMeal
        }

        let carbRatio: Double
        let min5mCarbImpact: Double
        /// Grams still to absorb.
        private(set) var mealCOB = 0.0
        /// Grams of the meal absorbing.
        private(set) var mealCarbs = 0.0
        private(set) var absorbing = false
        private(set) var unannounced = false
        private(set) var mealStartCounter = 999
        /// nil before the first reading.
        private(set) var kind: Kind?

        init(carbRatio: Double, min5mCarbImpact: Double) {
            self.carbRatio = carbRatio
            self.min5mCarbImpact = min5mCarbImpact
        }

        /// Adds the carbs of a meal record (1 g or more) to those on board.
        mutating func add(carbs: Double, marks: inout String) {
            mealCOB += carbs
            mealCarbs += carbs
            marks += "\(javaScriptInteger(mealCOB.roundHalfUp))g"
        }

        /// Absorbs the carbs of a reading with `deviation` and decides whether it is left out.
        ///
        /// Carbs absorbing (and the readings after them while the deviation is positive, for 5 h at most):
        /// left out; otherwise an unannounced meal (IOB above twice `currentBasal`, a positive deviation
        /// after one, or the first 9 readings after carbs): left out; else counted.
        mutating func classify(
            deviation: Double,
            sens: Double,
            iob: Double,
            currentBasal: Double?,
            marks: inout String
        ) -> Kind {
            if mealCOB > 0 {
                let impact = Double.propagatingMax(deviation, min5mCarbImpact)
                let absorbed = impact * carbRatio / sens
                if absorbed != 0, !absorbed.isNaN {
                    mealCOB = Double.propagatingMax(0, mealCOB - absorbed)
                }
            }

            if mealCOB > 0 || absorbing || mealCarbs > 0 {
                absorbing = deviation > 0
                if mealStartCounter > 60, mealCOB < 0.5 {
                    marks += "\(javaScriptInteger(mealCOB.roundHalfUp))g"
                    absorbing = false
                }
                if !absorbing, mealCOB < 0.5 {
                    mealCarbs = 0
                }
                if kind != .carbs {
                    marks += "("
                    mealStartCounter = 0
                }
                mealStartCounter += 1
                kind = .carbs
            } else {
                if kind == .carbs {
                    marks += ")"
                }
                // oref0: without a scheduled basal the insulin rule does not hold
                let highIOB = currentBasal.map { iob > 2 * $0 } ?? false
                if highIOB || unannounced || mealStartCounter < 9 {
                    mealStartCounter += 1
                    unannounced = deviation > 0
                    if kind != .unannounced {
                        marks += "u("
                    }
                    kind = .unannounced
                } else {
                    if kind == .unannounced {
                        marks += ")"
                    }
                    kind = .nonMeal
                }
            }
            return kind ?? .nonMeal
        }

        /// A whole number as JavaScript writes it, below 1e21.
        private func javaScriptInteger(_ value: Double) -> String {
            value == 0 ? "0" : abs(value) < 1E21 ? String(format: "%.0f", value) : "\(value)"
        }
    }

    /// The temp target running at an instant, as the detection looks it up: sorted newest first at every
    /// lookup, in place.
    ///
    /// oref0 sorts with a comparison that only tells whether one starts before the other; the engine then
    /// puts those of one start in reverse of their order before, so they swap at every lookup.
    struct AutosensTempTargets {
        struct Entry: Equatable {
            /// Milliseconds since 1970.
            var start: Double
            /// Minutes.
            var duration: Double
            /// The middle of the targets; NaN without them.
            var target: Double
        }

        /// Newest first; those of one start in reverse of the order given, then as given.
        private let orders: [[Entry]]
        private var lookups = 0

        init(_ targets: [TempTargetRecord]) {
            func newestFirst(_ entries: [Entry]) -> [Entry] {
                entries.enumerated()
                    .sorted { $0.element.start != $1.element.start ? $0.element.start > $1.element.start : $0.offset > $1.offset }
                    .map(\.element)
            }
            let entries = targets.map {
                Entry(
                    start: $0.start.millisecondsAsEncoded,
                    duration: $0.duration,
                    target: (($0.top ?? .nan) + ($0.bottom ?? .nan)) / 2
                )
            }
            let first = newestFirst(entries)
            orders = [first, newestFirst(first)]
        }

        /// The middle of the targets of the first one running at `time` (milliseconds since 1970), newest
        /// first; 0 for a cancel started by then; NaN for one without targets; nil for none.
        mutating func target(at time: Double) -> Double? {
            let order = orders[lookups % 2]
            lookups += 1
            for entry in order {
                let expires = (entry.start + entry.duration * 60 * 1000).timeClipped
                if time >= entry.start, entry.duration == 0 {
                    return 0
                } else if time >= entry.start, time < expires {
                    return entry.target
                }
            }
            return nil
        }
    }

    /// The ratio and adjusted ISF from the deviations kept: padded with up to 18 zeros when there are fewer
    /// than 96, the median, as basal off per hour against the maximum daily basal, held at the limits.
    static func autosensRatio(deviations: [Double], settings: AutosensSettings) -> AutosensResult {
        var padded = deviations
        var zeros = 0
        // oref0: padded to 96 whatever the lookback
        if deviations.count < 96 {
            zeros = Int(((1 - Double(deviations.count) / 96) * 18).roundHalfUp)
            padded += Array(repeating: 0, count: max(0, zeros))
        }
        padded.sort { $0 < $1 }
        let median = percentile(padded, 0.5)

        var basalOff = 0.0
        if median < 0 || median > 0 {
            basalOff = median * 12 / settings.sens
        }
        let raw = 1 + basalOff / settings.maxDailyBasal
        var ratio = Double.propagatingMax(raw, settings.autosensMin)
        // oref0: the maximum is applied last, so it wins over a minimum above it
        ratio = Double.propagatingMin(ratio, settings.autosensMax)
        let isLimited = !(ratio == raw)
        ratio = (ratio * 100).roundHalfUpSigned / 100
        return AutosensResult(
            ratio: ratio,
            newisf: (settings.sens / ratio).roundHalfUpSigned,
            deviations: deviations.count,
            zerosAdded: zeros,
            median: median,
            isLimited: isLimited
        )
    }

    /// The value at `fraction` of sorted `values`, interpolated between the two closest ranks (0 for none).
    static func percentile(_ values: [Double], _ fraction: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        if fraction <= 0 { return values[0] }
        if fraction >= 1 { return values[values.count - 1] }
        let index = Double(values.count) * fraction
        let lower = Int(index.rounded(.down))
        let weight = index.truncatingRemainder(dividingBy: 1)
        guard lower + 1 < values.count else { return values[lower] }
        return values[lower] * (1 - weight) + values[lower + 1] * weight
    }
}

extension Double {
    /// `new Date(milliseconds).getTime()`: cut towards zero; NaN beyond ±8.64e15 ms and for what is not finite.
    var timeClipped: Double {
        abs(self) <= 8.64E15 ? rounded(.towardZero) + 0 : .nan
    }
}
