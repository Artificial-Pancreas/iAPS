import Foundation

extension Oref0 {
    /// The carb absorption of one `meal` (oref0 `lib/determine-basal/cob.js`): the glucose readings put in
    /// 5-minute buckets, and the deviation of each bucket from what the insulin explains, for any number of
    /// passes.
    ///
    /// oref0: a pass changes the readings' values (averaging writes into a reading), and the next pass reads
    /// them changed.
    struct CarbAbsorption {
        /// What one pass gives.
        struct Pass: Equatable {
            /// Grams absorbed since the meal time.
            var carbsAbsorbed: Double
            /// The newest bucket's deviation, 3 decimals; nil when it has none.
            var currentDeviation: Double?
            var maxDeviation: Double
            var minDeviation: Double
            var slopeFromMaxDeviation: Double
            var slopeFromMinDeviation: Double
            /// Whole numbers, newest first.
            var allDeviations: [Double]
        }

        /// A reading, or a value worked out between two.
        struct Bucket: Equatable {
            /// Milliseconds since 1970.
            var date: Double
            /// The reading's index; nil for a value worked out.
            var reading: Int?
            /// The value worked out; the reading's own is in `values`.
            var glucose: Double?
        }

        /// Milliseconds since 1970, of each reading.
        private let dates: [Double]
        /// What stands in for a value that is missing, 0 or NaN.
        private let sgv: [Double?]
        /// The readings' values, as the passes so far left them.
        private(set) var values: [Double?]

        /// Insulin activity by instant: the buckets of the passes share most of their instants.
        private var insulin: InsulinOnBoard
        private let sensitivities: ProfileLookup.Sensitivities
        private let carbRatios: ProfileLookup.CarbRatioSchedule
        /// Where the schedule has no usable ratio.
        private let currentCarbRatio: Double
        private let min5mCarbImpact: Double
        /// Hours after a meal whose readings count for it.
        private let maxAbsorptionHours: Double
        private let applyCurrentDeviation: Bool
        private var wallClock: WallClockMinutes

        /// `history` is the insulin of the pump history up to the meal's clock, without a zero temp ahead.
        init(settings: MealSettings, readings: [GlucoseReading], history: InsulinHistory, timeZone: TimeZone) {
            dates = readings.map(\.date)
            sgv = readings.map(\.sgv)
            values = readings.map(\.glucose)
            insulin = InsulinOnBoard(history: history, settings: settings.insulin)
            sensitivities = ProfileLookup.Sensitivities(settings.sensitivities)
            carbRatios = ProfileLookup.CarbRatioSchedule(settings.carbRatioSchedule)
            currentCarbRatio = settings.carbRatio
            min5mCarbImpact = settings.min5mCarbImpact
            maxAbsorptionHours = settings.maxMealAbsorptionMilliseconds / (60 * 60 * 1000)
            applyCurrentDeviation = settings.applyCurrentDeviation
            wallClock = WallClockMinutes(timeZone: timeZone)
        }

        /// The carbs absorbed since `mealTime`, and the deviations of the 45 minutes before `ciTime` (NaN: none),
        /// both milliseconds since 1970.
        ///
        /// Throws `MealError` and `ProfileLookupError.emptyISFSchedule`.
        mutating func pass(mealTime: Double, ciTime: Double) throws -> Pass {
            try absorption(of: buckets(mealTime: mealTime, ciTime: ciTime), mealTime: mealTime, ciTime: ciTime)
        }

        /// The readings in buckets, newest first: the newest reading whatever it is, then the readings of up to
        /// the maximum absorption time after `mealTime` (and one before it) and, with a `ciTime`, of the 45
        /// minutes before that. A gap of more than 8 minutes is filled at 5-minute steps back from the reading
        /// before it (240 minutes at the most); a reading under 2 minutes from the one before it is averaged
        /// into the last bucket.
        ///
        /// Throws `MealError.noGlucose`.
        mutating func buckets(mealTime: Double, ciTime: Double) throws -> [Bucket] {
            for index in values.indices where !Self.isTruthy(values[index]) {
                values[index] = sgv[index]
            }
            guard !dates.isEmpty else { throw MealError.noGlucose }

            // oref0: the newest reading is the first bucket, whatever its value and age
            var buckets = [Bucket(date: dates[0], reading: 0)]
            var foundPreMealReading = false
            var last = Self.isValid(values[0]) ? 0 : -1
            for index in dates.indices.dropFirst() {
                let time = dates[index]
                guard let value = values[index], Self.isValid(value) else { continue }
                let hoursAfterMeal = (time - mealTime) / (60 * 60 * 1000)
                if hoursAfterMeal > maxAbsorptionHours || foundPreMealReading { continue }
                if hoursAfterMeal < 0 { foundPreMealReading = true }
                // NaN without a `ciTime`: nothing left out
                let ciAge = (ciTime - time) / (45 * 60 * 1000)
                if ciAge > 1 || ciAge < 0 { continue }

                // oref0: without a valid newest reading the first gap is NaN, so the reading is averaged into it
                let lastTime = last >= 0 ? dates[last] : .nan
                var elapsed = (time - lastTime) / (60 * 1000)
                if abs(elapsed) > 8 {
                    // oref0: the reading ending the gap is not a bucket itself
                    var lastValue = values[last] ?? .nan
                    var bucketTime = lastTime
                    // oref0: a longer gap is filled for 240 minutes only, at its own slope; at most 47 steps
                    elapsed = min(240, abs(elapsed))
                    while elapsed > 5 {
                        bucketTime -= 5 * 60 * 1000
                        let previous = lastValue + 5 / elapsed * (value - lastValue)
                        buckets.append(Bucket(date: bucketTime, glucose: previous.roundHalfUpSigned))
                        elapsed -= 5
                        lastValue = previous
                    }
                } else if abs(elapsed) > 2 {
                    buckets.append(Bucket(date: time, reading: index))
                } else {
                    // oref0: written into the reading of the bucket, kept for the next pass
                    let bucket = buckets.count - 1
                    setGlucose(((glucose(of: buckets[bucket]) ?? .nan) + value) / 2, of: &buckets[bucket])
                }
                last = index
            }
            return buckets
        }

        /// The deviations of `buckets` and the carbs they absorbed after `mealTime`.
        ///
        /// Throws `MealError.readingWithoutValue` and `ProfileLookupError.emptyISFSchedule`.
        mutating func absorption(of buckets: [Bucket], mealTime: Double, ciTime: Double) throws -> Pass {
            var pass = Pass(
                carbsAbsorbed: 0, currentDeviation: nil, maxDeviation: 0, minDeviation: 999, slopeFromMaxDeviation: 0,
                slopeFromMinDeviation: 999, allDeviations: []
            )
            for index in 0 ..< max(0, buckets.count - 3) {
                let time = buckets[index].date
                let minutesOfDay = wallClock.minutesOfDay(atMilliseconds: time)
                let sensitivity = try sensitivities.sensitivity(atMinutesOfDay: minutesOfDay)
                guard let value = glucose(of: buckets[index]) else { throw MealError.readingWithoutValue }
                let later = glucose(of: buckets[index + 3]) ?? .nan
                if value < 39 || later < 39 { continue }

                let averageDelta = ((value - later) / 3).toFixed2
                let delta = value - (glucose(of: buckets[index + 1]) ?? .nan)
                let insulinImpact = ((-insulin.total(at: time).activity * sensitivity * 5 * 100).roundHalfUpSigned / 100).toFixed2
                let deviation = (delta - insulinImpact).toFixed2

                if index == 0 {
                    let current = ((averageDelta - insulinImpact) * 1000).roundHalfUpSigned / 1000
                    pass.currentDeviation = current
                    if ciTime > time { pass.allDeviations.append(current.roundHalfUpSigned) }
                } else if ciTime > time {
                    let average = ((averageDelta - insulinImpact) * 1000).roundHalfUpSigned / 1000
                    let slope = (average - (pass.currentDeviation ?? .nan)) / (time - ciTime) * 1000 * 60 * 5
                    if average > pass.maxDeviation {
                        pass.slopeFromMaxDeviation = Double.propagatingMin(0, slope)
                        pass.maxDeviation = average
                    }
                    if average < pass.minDeviation {
                        pass.slopeFromMinDeviation = Double.propagatingMax(0, slope)
                        pass.minDeviation = average
                    }
                    pass.allDeviations.append(average.roundHalfUpSigned)
                }

                if time > mealTime {
                    var impact = Double.propagatingMax(deviation, min5mCarbImpact)
                    if applyCurrentDeviation {
                        // oref0: NaN without a current deviation, and so are the carbs absorbed then
                        impact = Double.propagatingMax(impact, (pass.currentDeviation ?? .nan) / 2)
                    }
                    let carbRatio = carbRatios.ratio(atMinutesOfDay: minutesOfDay) ?? currentCarbRatio
                    pass.carbsAbsorbed += impact * carbRatio / sensitivity
                }
            }
            return pass
        }

        /// The bucket's value: its reading's as it is now, or the one worked out.
        func glucose(of bucket: Bucket) -> Double? {
            if let reading = bucket.reading { return values[reading] }
            return bucket.glucose
        }

        private mutating func setGlucose(_ glucose: Double, of bucket: inout Bucket) {
            if let reading = bucket.reading {
                values[reading] = glucose
            } else {
                bucket.glucose = glucose
            }
        }

        /// A value that is there and neither 0 nor NaN.
        private static func isTruthy(_ value: Double?) -> Bool {
            guard let value else { return false }
            return value != 0 && !value.isNaN
        }

        /// A reading's value the buckets take: 39 mg/dL or more.
        /// oref0: 39 (a sensor's LOW) counts as a reading here.
        private static func isValid(_ value: Double?) -> Bool {
            guard let value else { return false }
            return isTruthy(value) && value >= 39
        }
    }
}
