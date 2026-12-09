import Foundation
import OrefModels

package extension Oref0 {
    /// What a categorised reading is used for.
    enum AutotuneCategory: String, Equatable, Sendable {
        /// Carbs absorbing: the carb sensitivity.
        case csf
        /// An unannounced meal: set aside, or used for basals or ISF when there are too many.
        case uam
        case basal
        case isf = "ISF"
    }

    /// The first and the last reading of a stretch of carb absorption.
    enum AutotuneMealAbsorption: Equatable, Sendable {
        case start
        case end
    }

    /// A categorised reading: a bucket of readings under 2 minutes apart, and what was worked out at it.
    struct AutotuneDatum: Equatable, Sendable {
        /// Milliseconds since 1970, of the bucket's first reading.
        package var date: Double
        /// mg/dL, the mean of the bucket.
        package var glucose: Double
        /// mg/dL per 5 minutes over the last 4 buckets, 2 decimals.
        package var avgDelta: Double
        /// mg/dL per 5 minutes of insulin activity, 2 decimals.
        package var bgi: Double
        /// `avgDelta - bgi`, 2 decimals; 0 instead of a rise below 80 mg/dL.
        package var deviation: Double
        /// Carb absorption only.
        package var mealAbsorption: AutotuneMealAbsorption?
        /// Grams; carb absorption only.
        package var mealCarbs: Double
    }

    /// A stretch from carbs on board until they and the insulin on board are used up: the carb ratio is
    /// worked out from it.
    struct AutotuneCarbRatioPeriod: Equatable, Sendable {
        /// Units on board, mg/dL, and milliseconds since 1970 at its first reading.
        package var initialIOB: Double
        package var initialBG: Double
        package var initialTime: Double
        /// The same at its last reading.
        package var endIOB: Double
        package var endBG: Double
        package var endTime: Double
        /// Grams added during it.
        package var carbs: Double
        /// Units given after its start up to its end, 3 decimals; temp basals count as their difference from
        /// the schedule.
        package var insulin: Double
    }

    /// What the categorisation worked out at one reading.
    struct AutotuneReadingTrace: Equatable, Sendable {
        package var absorbing: Int
        package var mealCOB: Double
        package var mealCarbs: Double
        package var bgi: Double
        package var iob: Double
        /// Milliseconds since 1970.
        package var date: Double
        /// `delta - bgi` of the last 5 minutes, 2 decimals.
        package var dev5m: Double
        package var deviation: Double
        package var avgDelta: Double
        package var category: AutotuneCategory
        package var glucose: Double
        /// Grams added at this reading.
        package var carbs: Double
        /// Whether a carb ratio period starts, and ends, at this reading.
        package var carbRatioStart: Bool
        package var carbRatioEnd: Bool
        /// Minutes of the period ending here when it is left out.
        package var ignoredPeriodMinutes: Double?
    }

    /// Where readings of one category were added to another, as they were.
    enum AutotuneFallback: String, Equatable, Sendable {
        case uamAsBasalOption = "uam as basal (option)"
        case uamAsBasalMeals = "uam as basal (meals)"
        case uamIntoBasal = "uam into basal"
        case uamIntoISF = "uam into ISF"
        case csfIntoISF = "csf into ISF"
    }

    /// The readings of one categorisation, by what they are used for.
    struct AutotuneCategorisation: Equatable, Sendable {
        package var carbRatioPeriods: [AutotuneCarbRatioPeriod] = []
        package var csf: [AutotuneDatum] = []
        package var isf: [AutotuneDatum] = []
        package var basal: [AutotuneDatum] = []
        /// Every reading categorised, oldest first.
        package var readings: [AutotuneReadingTrace] = []
        /// Minutes of each carb ratio period left out: under an hour, or carbs still on board at the end.
        package var ignoredPeriods: [Double] = []
        package var fallbacks: [AutotuneFallback] = []
    }

    /// The deviations of the basal readings with one insulin end time or peak tried.
    struct AutotuneCurveDeviation: Equatable, Sendable {
        /// Hours or minutes.
        package var value: Double
        /// Of the deviations' magnitudes, of their square roots squared, of their squares' root; 3 decimals.
        package var meanDeviation: Double
        package var smrDeviation: Double
        package var rmsDeviation: Double
    }

    /// The categorisation, and the insulin curves tried.
    struct AutotunePrep: Equatable, Sendable {
        package var categorisation: AutotuneCategorisation
        /// nil when the curve was not tuned.
        package var diaDeviations: [AutotuneCurveDeviation]?
        package var peakDeviations: [AutotuneCurveDeviation]?
    }

    /// The categorisation of the readings (oref0 `lib/autotune-prep`), and with `tuneInsulinCurve` on an
    /// exponential curve, the deviations of each insulin end time and peak tried.
    ///
    /// Throws `AutotuneError`, `ProfileLookupError.emptyISFSchedule` and `InsulinHistoryError`.
    static func autotunePrep(_ inputs: AutotuneInputs) throws -> AutotunePrep {
        var categorizer = try AutotuneCategorizer(inputs)
        var categorisation = try categorizer.categorize(insulin: inputs.settings.insulin)

        // the insulin given in each period, counted at the clock over the whole pump history
        let doses = try insulinHistory(
            settings: inputs.settings.insulin, pumpHistory: inputs.pumpHistory, clock: inputs.clock, timeZone: inputs.timeZone
        ).doses
        for index in categorisation.carbRatioPeriods.indices {
            let period = categorisation.carbRatioPeriods[index]
            var dosed = 0.0
            for dose in doses where dose.insulin != 0 && !dose.insulin.isNaN {
                if dose.date > period.initialTime, dose.date <= period.endTime {
                    dosed += dose.insulin
                }
            }
            categorisation.carbRatioPeriods[index].insulin = dosed.javaScriptRounded(3)
        }

        var prep = AutotunePrep(categorisation: categorisation, diaDeviations: nil, peakDeviations: nil)
        guard inputs.tuneInsulinCurve, inputs.settings.insulin.curve != .bilinear else { return prep }

        var insulin = inputs.settings.insulin
        let currentDIA = insulin.dia
        var diaDeviations: [AutotuneCurveDeviation] = []
        var dia = currentDIA - 2
        let lastDIA = currentDIA + 2
        while dia <= lastDIA {
            guard diaDeviations.count < maxCurveCandidates else { throw AutotuneError.endlessInsulinCurveCandidates }
            insulin.dia = dia
            let basal = try categorizer.categorize(insulin: insulin).basal
            diaDeviations.append(categorizer.curveDeviation(of: basal, value: dia, absoluteMean: true))
            dia += 1
        }
        if !diaDeviations.isEmpty {
            prep.diaDeviations = diaDeviations
        }

        insulin.dia = currentDIA
        if !insulin.useCustomPeakTime {
            insulin.insulinPeakTime = insulin.curve == .ultraRapid ? 55 : 75
        }
        insulin.useCustomPeakTime = true
        var peakDeviations: [AutotuneCurveDeviation] = []
        var peak = insulin.insulinPeakTime - 10
        let lastPeak = insulin.insulinPeakTime + 10
        while peak <= lastPeak {
            guard peakDeviations.count < maxCurveCandidates else { throw AutotuneError.endlessInsulinCurveCandidates }
            insulin.insulinPeakTime = peak
            let basal = try categorizer.categorize(insulin: insulin).basal
            peakDeviations.append(categorizer.curveDeviation(of: basal, value: peak, absoluteMean: false))
            peak += 5
        }
        prep.peakDeviations = peakDeviations
        return prep
    }
}

extension Oref0 {
    /// The most insulin end times or peaks tried: 5 for any end time and peak a `Double` adds 1 and 5 to
    /// exactly; past this the candidates have no end.
    static let maxCurveCandidates = 16

    /// One bucket of readings.
    struct AutotuneBucket {
        /// Milliseconds since 1970, of the first reading, as given.
        var date: Double
        /// mg/dL, the mean.
        var glucose: Double
    }

    /// The readings, carbs and pump history of one run, read once for any number of categorisations.
    struct AutotuneCategorizer {
        private let inputs: AutotuneInputs
        /// Newest first.
        private let buckets: [AutotuneBucket]
        /// Newest first, those older than the oldest bucket left out but for the newest.
        private let meals: AutosensMealQueue
        private let sensitivities: ProfileLookup.Sensitivities
        /// nil: a rate under the minimum.
        private let basalRates: ProfileLookup.BasalRates?
        /// The time of each pump history record, milliseconds since 1970.
        private let recordTimes: [Double]
        private var wallClock: WallClockMinutes
        /// The insulin given before each bucket's reading, by bucket: it does not depend on the curve.
        private var doses: [Int: (doses: [InsulinDose], inOrderOfTime: Bool)] = [:]

        /// Throws `AutotuneError.noReadings`.
        init(_ inputs: AutotuneInputs) throws {
            self.inputs = inputs
            buckets = try Self.buckets(inputs.glucose)
            meals = AutosensMealQueue(
                mealTreatments(carbs: inputs.carbs, pumpHistory: inputs.pumpHistory),
                firstBucketDate: buckets.last?.date
            )
            sensitivities = ProfileLookup.Sensitivities(inputs.settings.sensitivities)
            let schedule = inputs.settings.insulin.basalSchedule
            basalRates = try? ProfileLookup.BasalRates(minutes: schedule.map(\.minutes), rates: schedule.map(\.rate))
            recordTimes = inputs.pumpHistory.map(\.timestamp.millisecondsAsEncoded)
            wallClock = WallClockMinutes(timeZone: inputs.timeZone)
        }

        /// The readings with a date and a value of 39 or more, newest first, in buckets of readings under 2
        /// minutes from the bucket's first.
        private static func buckets(_ glucose: [GlucoseReading]) throws -> [AutotuneBucket] {
            let readings = glucose
                .compactMap { reading -> AutotuneBucket? in
                    var value = reading.glucose
                    if value == nil || value == 0 || value?.isNaN == true {
                        value = reading.sgv
                    }
                    guard let value, reading.date != 0, !reading.date.isNaN, value >= 39 else { return nil }
                    return AutotuneBucket(date: reading.date, glucose: value)
                }
                .javaScriptSorted { $1.date - $0.date < 0 }
            guard let newest = readings.first else { throw AutotuneError.noReadings }

            var buckets = [newest]
            var first = 0
            for index in readings.indices.dropFirst() {
                let elapsedMinutes = (readings[index].date - readings[first].date) / (60 * 1000)
                if abs(elapsedMinutes) >= 2 {
                    first = index
                    buckets.append(readings[index])
                } else {
                    var total = 0.0
                    for reading in readings[first ... index] {
                        total += reading.glucose
                    }
                    buckets[buckets.count - 1].glucose = total / Double(index - first + 1)
                }
            }
            return buckets
        }

        /// The readings by category with an insulin curve: all but the newest bucket and the oldest four,
        /// oldest first.
        ///
        /// Throws `AutotuneError`, `ProfileLookupError.emptyISFSchedule` and `InsulinHistoryError`.
        mutating func categorize(insulin: IOBSettings) throws -> AutotuneCategorisation {
            let curve = InsulinActionCurve(settings: insulin)
            let steps = StepContributions(curve: curve)
            let settings = inputs.settings

            var result = AutotuneCategorisation()
            var uamData: [AutotuneDatum] = []
            var meals = meals
            var calculatingCR = false
            var absorbing = 0
            var uam = 0
            var mealCOB = 0.0
            var mealCarbs = 0.0
            var crCarbs = 0.0
            var crInitial = (iob: 0.0, glucose: 0.0, time: 0.0)
            var previous: AutotuneCategory?
            var carbRatioStart = false
            var carbRatioEnd = false
            var ignoredPeriodMinutes: Double?

            // newest bucket and oldest four never categorised: the average change looks 4 buckets back
            for index in stride(from: buckets.count - 5, to: 0, by: -1) {
                let bucket = buckets[index]
                let time = bucket.date.timeClipped
                var myCarbs = 0.0
                carbRatioStart = false
                carbRatioEnd = false
                ignoredPeriodMinutes = nil
                // oref0: one meal record per reading, a bolus as well, also at a reading skipped next
                if let carbs = meals.pop(before: time) {
                    mealCOB += carbs
                    mealCarbs += carbs
                    myCarbs = carbs
                }

                let bg = bucket.glucose
                guard !(bg < 40 || buckets[index + 4].glucose < 40) else { continue }
                let delta = bg - buckets[index + 1].glucose
                let avgDelta = ((bg - buckets[index + 4].glucose) / 4).toFixed2

                let minutesOfDay = wallClock.minutesOfDay(atMilliseconds: time)
                let sens = try sensitivities.sensitivity(atMinutesOfDay: minutesOfDay)
                guard !inputs.pump.basalSchedule.isEmpty else { throw AutotuneError.emptyPumpBasalSchedule }
                guard !settings.insulin.basalSchedule.isEmpty else { throw AutotuneError.emptyBasalSchedule }
                guard let basalRates else { throw InsulinHistoryError.basalRateBelowMinimum }
                let currentBasal = basalRates.rate(atMinutesOfDay: minutesOfDay)
                let basalBGI = (currentBasal * sens / 60 * 5 * 100).roundHalfUpSigned / 100

                let given = try doses(at: index, time: time)
                let iob = iobTotal(of: given.doses, inOrderOfTime: given.inOrderOfTime, curve: curve, steps: steps, at: time)
                let bgi = (-iob.activity * sens * 5 * 100).roundHalfUpSigned / 100
                var deviation = avgDelta - bgi
                let dev5m = (delta - bgi).toFixed2
                if deviation > 0, bg < 80 {
                    deviation = 0
                }
                deviation = deviation.toFixed2

                if mealCOB > 0 {
                    let carbImpact = Double.propagatingMax(deviation, settings.min5mCarbImpact)
                    let absorbed = carbImpact * settings.carbRatio / sens
                    mealCOB = .propagatingMax(0, mealCOB - absorbed)
                }

                if mealCOB > 0 || calculatingCR {
                    crCarbs += myCarbs
                    if !calculatingCR {
                        crInitial = (iob.iob, bg, time)
                        carbRatioStart = true
                    }
                    if mealCOB > 0, index > 1 {
                        calculatingCR = true
                    } else if iob.iob > currentBasal / 2, index > 1 {
                        calculatingCR = true
                    } else {
                        carbRatioEnd = true
                        let elapsedMinutes = ((time - crInitial.time) / 1000 / 60).roundHalfUpSigned
                        if elapsedMinutes < 60 || (index == 1 && mealCOB > 0) {
                            result.ignoredPeriods.append(elapsedMinutes)
                            ignoredPeriodMinutes = elapsedMinutes
                        } else {
                            result.carbRatioPeriods.append(AutotuneCarbRatioPeriod(
                                initialIOB: crInitial.iob, initialBG: crInitial.glucose, initialTime: crInitial.time,
                                endIOB: iob.iob, endBG: bg, endTime: time, carbs: crCarbs, insulin: 0
                            ))
                        }
                        crCarbs = 0
                        calculatingCR = false
                    }
                }

                var datum = AutotuneDatum(
                    date: bucket.date, glucose: bg, avgDelta: avgDelta, bgi: bgi, deviation: deviation,
                    mealAbsorption: nil, mealCarbs: 0
                )
                let category: AutotuneCategory
                if mealCOB > 0 || absorbing != 0 || mealCarbs > 0 {
                    if iob.iob < currentBasal / 2 {
                        absorbing = 0
                    } else if deviation > 0 {
                        absorbing = 1
                    } else {
                        absorbing = 0
                    }
                    if absorbing == 0, mealCOB == 0 || mealCOB.isNaN {
                        mealCarbs = 0
                    }
                    if previous != .csf {
                        datum.mealAbsorption = .start
                    }
                    category = .csf
                    datum.mealCarbs = mealCarbs
                    result.csf.append(datum)
                } else {
                    // oref0: a stretch of one reading is marked as ending only
                    if previous == .csf {
                        result.csf[result.csf.count - 1].mealAbsorption = .end
                    }
                    if iob.iob > 2 * currentBasal || deviation > 6 || uam != 0 {
                        uam = deviation > 0 ? 1 : 0
                        category = .uam
                        uamData.append(datum)
                    } else if basalBGI > -4 * bgi {
                        category = .basal
                        result.basal.append(datum)
                    } else if avgDelta > 0, avgDelta > -2 * bgi {
                        category = .basal
                        result.basal.append(datum)
                    } else {
                        category = .isf
                        result.isf.append(datum)
                    }
                }
                previous = category

                result.readings.append(AutotuneReadingTrace(
                    absorbing: absorbing, mealCOB: mealCOB, mealCarbs: mealCarbs, bgi: bgi, iob: iob.iob, date: time,
                    dev5m: dev5m, deviation: deviation, avgDelta: avgDelta, category: category, glucose: bg, carbs: myCarbs,
                    carbRatioStart: carbRatioStart, carbRatioEnd: carbRatioEnd,
                    ignoredPeriodMinutes: ignoredPeriodMinutes
                ))
            }

            Self.applyFallbacks(to: &result, uam: uamData, categorizeUAMAsBasal: inputs.categorizeUAMAsBasal)
            return result
        }

        /// The insulin given in the 6 h before the reading of bucket `index` (`time`), as at that reading.
        private mutating func doses(at index: Int, time: Double) throws -> (doses: [InsulinDose], inOrderOfTime: Bool) {
            if let known = doses[index] { return known }
            let sixHours = 6.0 * 60 * 60 * 1000
            // oref0: records of the reading's own instant are left out, and insulin older than 6 h whatever
            // the duration of insulin action
            let window = inputs.pumpHistory.indices
                .filter { time - recordTimes[$0] < sixHours && time - recordTimes[$0] > 0 }
                .map { inputs.pumpHistory[$0] }
            let history = try insulinHistory(
                settings: inputs.settings.insulin,
                pumpHistory: window,
                clock: Date(millisecondsAsEncoded: time),
                timeZone: inputs.timeZone
            )
            let made = (history.doses, history.doses.isInOrderOfTime)
            doses[index] = made
            return made
        }

        /// Unannounced meals and carb absorption used for the basals or for ISF where there are too many of
        /// them; the highest half of a mixture is left out.
        private static func applyFallbacks(
            to result: inout AutotuneCategorisation,
            uam: [AutotuneDatum],
            categorizeUAMAsBasal: Bool
        ) {
            let csfCount = result.csf.count
            let isfCount = result.isf.count
            let basalCount = result.basal.count
            let byDeviation: (AutotuneDatum, AutotuneDatum) -> Bool = { $0.deviation - $1.deviation < 0 }
            if categorizeUAMAsBasal {
                result.fallbacks.append(.uamAsBasalOption)
                result.basal += uam
            } else if csfCount > 12 {
                result.fallbacks.append(.uamAsBasalMeals)
                result.basal += uam
            } else {
                if 2 * basalCount < uam.count {
                    result.fallbacks.append(.uamIntoBasal)
                    let mixed = (result.basal + uam).javaScriptSorted(by: byDeviation)
                    result.basal = Array(mixed.prefix(mixed.count / 2))
                }
                if 2 * isfCount < uam.count, isfCount < 10 {
                    result.fallbacks.append(.uamIntoISF)
                    let mixed = (result.isf + uam).javaScriptSorted(by: byDeviation)
                    result.isf = Array(mixed.prefix(mixed.count / 2))
                }
            }
            // oref0: the carb absorption count is the one before the fallbacks, the others after
            if 4 * result.basal.count + result.isf.count < csfCount, result.isf.count < 10 {
                result.fallbacks.append(.csfIntoISF)
                result.isf += result.csf
                result.csf = []
            }
        }

        /// The deviations of `basal` with one insulin end time or peak (`value`), summed hour by hour of the
        /// day; the mean of their magnitudes is taken as a magnitude itself with `absoluteMean`.
        mutating func curveDeviation(of basal: [AutotuneDatum], value: Double, absoluteMean: Bool) -> AutotuneCurveDeviation {
            let hours = basal.map { wallClock.minutesOfDay(atMilliseconds: $0.date.timeClipped) / 60 }
            var sqrtDeviations = 0.0
            var deviations = 0.0
            var deviationsSquared = 0.0
            for hour in 0 ..< 24 {
                for (index, datum) in basal.enumerated() where hours[index] == hour {
                    // the correctly rounded square root (`pow(x, 0.5)` can be an ulp off); squares as products
                    sqrtDeviations += abs(datum.deviation).squareRoot()
                    deviations += abs(datum.deviation)
                    deviationsSquared += datum.deviation * datum.deviation
                }
            }
            let count = Double(basal.count)
            let mean = absoluteMean ? abs(deviations / count) : deviations / count
            let smr = sqrtDeviations / count
            return AutotuneCurveDeviation(
                value: value,
                meanDeviation: mean.javaScriptRounded(3),
                smrDeviation: (smr * smr).javaScriptRounded(3),
                rmsDeviation: (deviationsSquared / count).squareRoot().javaScriptRounded(3)
            )
        }
    }
}

extension Double {
    /// `x * 10^digits` rounded half up, over `10^digits`, keeping the sign of a zero.
    func javaScriptRounded(_ digits: Int) -> Double {
        let scale = pow(10, Double(digits))
        return (self * scale).roundHalfUpSigned / scale
    }
}
