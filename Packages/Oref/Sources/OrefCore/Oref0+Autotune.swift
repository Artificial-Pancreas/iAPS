import Foundation
import OrefModels

public extension Oref0 {
    /// Autotune (oref0 `lib/autotune-prep` and `lib/autotune`): the previous result's hourly basals, first ISF
    /// and carb ratio moved a fifth of the way towards what a day of readings suggests, within the pump
    /// profile's limits; with `tuneInsulinCurve` the insulin end time and peak as well.
    ///
    /// The readings are categorised (`autotunePrep`) as carb absorption, unannounced meals, basal or ISF
    /// readings. Each hour's basal deviations raise or lower the three hours before it; the basals are held
    /// within `autosensMin`…`autosensMax` of the pump's, and an hour no reading changed is moved towards the
    /// nearest changed hours (hours 0 and 23 when none changed). The carb ratio comes from the carb ratio
    /// periods, ISF from the median of the ISF readings (10 at least), the carb sensitivity (`csf`) from the
    /// deviations while carbs absorb.
    ///
    /// Throws `AutotuneError`, `ProfileLookupError.emptyISFSchedule` and `InsulinHistoryError`.
    static func autotune(_ inputs: AutotuneInputs) throws -> AutotuneResult {
        try autotuneRun(inputs).result
    }
}

package extension Oref0 {
    /// A basal-less hour moved towards its tuned neighbours.
    struct AutotuneSmoothedHour: Equatable, Sendable {
        package var hour: Int
        /// U/h before tuning, and after.
        package var from: Double
        package var to: Double
        /// The changed hours (or 0 and 23) it was moved towards, and their rates then.
        package var lastHour: Int
        package var lastRate: Double
        package var nextHour: Int
        package var nextRate: Double
    }

    /// The numbers one run worked out on the way.
    struct AutotuneTrace: Equatable, Sendable {
        package var prep: AutotunePrep
        package var crTotalCarbs = 0.0
        package var crTotalInsulin = 0.0
        package var totalCR = 0.0
        /// mg/dL of the basal readings of each hour, 3 decimals, and the U/h needed for them, 2 decimals.
        package var hourDeviations: [Double] = []
        package var basalNeeded: [Double] = []
        /// Hours held at a limit of the pump's basal.
        package var hoursLimited = 0
        package var smoothedHours: [AutotuneSmoothedHour] = []
        package var totalMealCarbs = 0.0
        /// 3 decimals.
        package var totalDeviations = 0.0
        /// The carb sensitivity before, 3 decimals; the full new one; the new one, 3 decimals.
        package var oldCSF = 0.0
        package var fullNewCSF = 0.0
        package var newCSF = 0.0
        /// The carb ratio before; the full new one; the new one, 3 decimals.
        package var oldCR = 0.0
        package var fullNewCR = 0.0
        package var newCR = 0.0
        /// The median ratio of the ISF readings, 3 decimals; ISF before; the full new one, adjusted towards
        /// the pump's, and new, each 3 decimals.
        package var p50ratios = 0.0
        package var oldISF = 0.0
        package var fullNewISF = 0.0
        package var adjustedISF = 0.0
        package var newISF = 0.0
        /// Values held at a limit: `csf`, `fullCR`, `cr`, `adjustedISF`, `isf`.
        package var limits: [String] = []
    }

    struct AutotuneRun: Equatable, Sendable {
        package var result: AutotuneResult
        package var trace: AutotuneTrace
    }

    /// `autotune`, with the numbers worked out on the way.
    static func autotuneRun(_ inputs: AutotuneInputs) throws -> AutotuneRun {
        let prep = try autotunePrep(inputs)
        var trace = AutotuneTrace(prep: prep)
        let previous = inputs.previous
        let pump = inputs.pump
        let categorisation = prep.categorisation

        guard var isf = previous.sensitivity else { throw AutotuneError.emptyPreviousSensitivities }
        var carbRatio = previous.carbRatio
        var csf = isf / carbRatio
        var peak = previous.insulinPeakTime
        if !previous.useCustomPeakTime {
            peak = previous.curve == .ultraRapid ? 55 : 75
        }
        // missing: NaN, as an undefined value computes
        let pumpISF = pump.sensitivity
        let pumpCarbRatio = pumpISF == nil ? Double.nan : pump.carbRatio
        let pumpCSF = (pumpISF ?? .nan) / pumpCarbRatio
        // oref0: the carb sensitivity is taken from the previous ISF and carb ratio before either falls back
        if !carbRatio.isTruthy { carbRatio = pumpCarbRatio }
        if !csf.isTruthy { csf = pumpCSF }
        if !isf.isTruthy { isf = pumpISF ?? .nan }

        // MARK: insulin curve

        var newDIA = previous.dia
        if let deviations = prep.diaDeviations {
            guard deviations.count > 2 else { throw AutotuneError.tooFewInsulinEndTimes }
            newDIA = chosenCandidate(deviations, current: newDIA)
            if newDIA > 12 {
                newDIA = 12
            }
        }
        var newPeak = peak
        if let deviations = prep.peakDeviations, deviations.count > 2 {
            newPeak = chosenCandidate(deviations, current: newPeak)
        }

        // MARK: carb ratio periods

        var crTotalCarbs = 0.0
        var crTotalInsulin = 0.0
        for period in categorisation.carbRatioPeriods {
            let insulinRequired = (period.endBG - period.initialBG) / isf
            let insulinTotal = period.initialIOB + period.insulin + insulinRequired
            if insulinTotal > 0 {
                crTotalCarbs += period.carbs
                crTotalInsulin += insulinTotal
            }
        }
        crTotalInsulin = crTotalInsulin.javaScriptRounded(3)
        let totalCR = (crTotalCarbs / crTotalInsulin).javaScriptRounded(3)
        trace.crTotalCarbs = crTotalCarbs
        trace.crTotalInsulin = crTotalInsulin
        trace.totalCR = totalCR

        // MARK: basals

        let hourlyRates = try hourly(previous.basalSchedule, pump.basalSchedule)
        var newRates = hourlyRates.previous
        var wallClock = WallClockMinutes(timeZone: inputs.timeZone)
        let basalHours = categorisation.basal.map { wallClock.minutesOfDay(atMilliseconds: $0.date.timeClipped) / 60 }
        for hour in 0 ..< 24 {
            var deviations = 0.0
            for (index, datum) in categorisation.basal.enumerated() where basalHours[index] == hour {
                deviations += datum.deviation
            }
            deviations = deviations.javaScriptRounded(3)
            let needed = (0.2 * deviations / isf).javaScriptRounded(2)
            trace.hourDeviations.append(deviations)
            trace.basalNeeded.append(needed)
            let before = [(hour + 21) % 24, (hour + 22) % 24, (hour + 23) % 24]
            if needed > 0 {
                for offsetHour in before {
                    newRates[offsetHour] += needed / 3
                    newRates[offsetHour] = newRates[offsetHour].javaScriptRounded(3)
                }
            } else if needed < 0 {
                var threeHourBasal = 0.0
                for offsetHour in before {
                    threeHourBasal += newRates[offsetHour]
                }
                let ratio = 1.0 + needed / threeHourBasal
                for offsetHour in before {
                    newRates[offsetHour] = (newRates[offsetHour] * ratio).javaScriptRounded(3)
                }
            }
        }

        // oref0: with an empty pump schedule there are no limits, for the basals nor for anything after them
        var autotuneMax = Double.nan
        var autotuneMin = Double.nan
        if let pumpRates = hourlyRates.pump {
            autotuneMax = pump.autosensMax
            autotuneMin = pump.autosensMin
            for hour in 0 ..< 24 {
                let maxRate = pumpRates[hour] * autotuneMax
                let minRate = pumpRates[hour] * autotuneMin
                if newRates[hour] > maxRate {
                    newRates[hour] = maxRate
                    trace.hoursLimited += 1
                } else if newRates[hour] < minRate {
                    newRates[hour] = minRate
                    trace.hoursLimited += 1
                }
                newRates[hour] = newRates[hour].javaScriptRounded(3)
            }
        }

        // oref0: hours no reading changed are moved even when none changed
        var untuned = Array(repeating: false, count: 24)
        var lastAdjustedHour = 0
        for hour in 0 ..< 24 {
            guard hourlyRates.previous[hour] == newRates[hour] else {
                lastAdjustedHour = hour
                continue
            }
            let nextAdjustedHour = (hour ..< 24).first { hourlyRates.previous[$0] != newRates[$0] } ?? 23
            let smoothed = (
                0.8 * hourlyRates.previous[hour] + 0.1 * newRates[lastAdjustedHour] + 0.1 * newRates[nextAdjustedHour]
            ).javaScriptRounded(3)
            trace.smoothedHours.append(AutotuneSmoothedHour(
                hour: hour, from: hourlyRates.previous[hour], to: smoothed, lastHour: lastAdjustedHour,
                lastRate: hour == lastAdjustedHour ? smoothed : newRates[lastAdjustedHour], nextHour: nextAdjustedHour,
                nextRate: hour == nextAdjustedHour ? smoothed : newRates[nextAdjustedHour]
            ))
            newRates[hour] = smoothed
            untuned[hour] = true
        }

        // MARK: carb sensitivity

        var deviations = 0.0
        var mealCarbs = 0.0
        var totalMealCarbs = 0.0
        var totalDeviations = 0.0
        for datum in categorisation.csf {
            switch datum.mealAbsorption {
            case .start:
                deviations = 0
                mealCarbs = datum.mealCarbs.javaScriptParseInt
            case .end:
                deviations += datum.deviation
                totalMealCarbs += mealCarbs
                totalDeviations += deviations
            case nil:
                deviations += Double.propagatingMax(0 * previous.min5mCarbImpact, datum.deviation)
                mealCarbs = Double.propagatingMax(mealCarbs, datum.mealCarbs.javaScriptParseInt)
            }
        }
        // the meal still absorbing at the end of the readings, when none ended
        if totalMealCarbs == 0 { totalMealCarbs += mealCarbs }
        if totalDeviations == 0 { totalDeviations += deviations }
        let fullNewCSF = totalMealCarbs == 0 ? csf : (totalDeviations / totalMealCarbs).javaScriptRounded(2)
        var newCSF = 0.8 * csf + 0.2 * fullNewCSF
        if pumpISF != nil {
            let maxCSF = pumpCSF * autotuneMax
            let minCSF = pumpCSF * autotuneMin
            if newCSF > maxCSF {
                newCSF = maxCSF
                trace.limits.append("csf")
            } else if newCSF < minCSF {
                newCSF = minCSF
                trace.limits.append("csf")
            }
        }
        trace.oldCSF = csf.javaScriptRounded(3)
        newCSF = newCSF.javaScriptRounded(3)
        trace.totalMealCarbs = totalMealCarbs
        trace.totalDeviations = totalDeviations.javaScriptRounded(3)
        trace.fullNewCSF = fullNewCSF
        trace.newCSF = newCSF
        if newCSF.isTruthy {
            csf = newCSF
        }

        // MARK: carb ratio

        var fullNewCR = totalCR == 0 ? carbRatio : totalCR
        var maxCR = pumpCarbRatio * autotuneMax
        if maxCR > 150 { maxCR = 150 }
        var minCR = pumpCarbRatio * autotuneMin
        if minCR < 3 { minCR = 3 }
        // oref0: without periods the full new ratio is NaN, the new one too, and the previous one stays,
        // however far from the pump's
        if pumpISF != nil {
            if fullNewCR > maxCR {
                fullNewCR = maxCR
                trace.limits.append("fullCR")
            } else if fullNewCR < minCR {
                fullNewCR = minCR
                trace.limits.append("fullCR")
            }
        }
        var newCR = 0.8 * carbRatio + 0.2 * fullNewCR
        if pumpISF != nil {
            if newCR > maxCR {
                newCR = maxCR
                trace.limits.append("cr")
            } else if newCR < minCR {
                newCR = minCR
                trace.limits.append("cr")
            }
        }
        newCR = newCR.javaScriptRounded(3)
        trace.oldCR = carbRatio
        trace.fullNewCR = fullNewCR
        trace.newCR = newCR
        if newCR.isTruthy {
            carbRatio = newCR
        }

        // MARK: ISF

        // oref0: a BGI of ±0 gives a ratio of ±infinity or NaN, placed by the engine's sort
        let ratios = categorisation.isf
            .map { 1 + $0.deviation / ($0.bgi + 0) }
            .javaScriptSorted { $0 - $1 < 0 }
        let p50ratios = percentile(ratios, 0.5).javaScriptRounded(3)
        var fullNewISF = isf
        if categorisation.isf.count >= 10 {
            fullNewISF = isf * p50ratios
        }
        fullNewISF = fullNewISF.javaScriptRounded(3)
        let fraction = pump.isfAdjustmentFraction
        let maxISF = (pumpISF ?? .nan) / autotuneMin
        let minISF = (pumpISF ?? .nan) / autotuneMax
        var adjustedISF = Double.nan
        var newISF = Double.nan
        if let pumpISF {
            // oref0: with fewer than 10 readings the full new ISF is the old one, still moved towards the pump's
            adjustedISF = fullNewISF < 0 ? isf : fraction * fullNewISF + (1 - fraction) * pumpISF
            if adjustedISF > maxISF {
                adjustedISF = maxISF
                trace.limits.append("adjustedISF")
            } else if adjustedISF < minISF {
                adjustedISF = minISF
                trace.limits.append("adjustedISF")
            }
            newISF = 0.8 * isf + 0.2 * adjustedISF
            if newISF > maxISF {
                newISF = maxISF
                trace.limits.append("isf")
            } else if newISF < minISF {
                newISF = minISF
                trace.limits.append("isf")
            }
        }
        newISF = newISF.javaScriptRounded(3)
        trace.p50ratios = p50ratios
        trace.oldISF = isf
        trace.fullNewISF = fullNewISF
        trace.adjustedISF = adjustedISF.javaScriptRounded(3)
        trace.newISF = newISF
        if newISF.isTruthy {
            isf = newISF
        }

        let result = AutotuneResult(
            hourlyRates: newRates,
            untuned: untuned,
            sensitivity: isf,
            carbRatio: carbRatio.javaScriptRounded(3),
            csf: csf,
            dia: newDIA,
            insulinPeakTime: newPeak,
            tunedInsulinCurve: prep.diaDeviations != nil || prep.peakDeviations != nil
        )
        return AutotuneRun(result: result, trace: trace)
    }
}

extension Oref0 {
    /// The candidate one below or above the current one (index 1 or 3 of five) when both the mean and the
    /// RMS deviation are lowest on that side and that candidate's are under 99% of the current one's;
    /// otherwise `current`.
    static func chosenCandidate(_ deviations: [AutotuneCurveDeviation], current: Double) -> Double {
        let currentMean = deviations[2].meanDeviation
        let currentRMS = deviations[2].rmsDeviation
        var minMean = 1_000_000.0
        var minRMS = 1_000_000.0
        var meanBest = 2
        var rmsBest = 2
        for (index, deviation) in deviations.enumerated() {
            if deviation.meanDeviation < minMean {
                minMean = deviation.meanDeviation.javaScriptRounded(3)
                meanBest = index
            }
            if deviation.rmsDeviation < minRMS {
                minRMS = deviation.rmsDeviation.javaScriptRounded(3)
                rmsBest = index
            }
        }
        if meanBest < 2, rmsBest < 2 {
            let lower = deviations[1]
            if lower.meanDeviation < currentMean * 0.99, lower.rmsDeviation < currentRMS * 0.99 {
                return lower.value
            }
        } else if meanBest > 2, rmsBest > 2 {
            let higher = deviations[3]
            if higher.meanDeviation < currentMean * 0.99, higher.rmsDeviation < currentRMS * 0.99 {
                return higher.value
            }
        }
        return current
    }

    /// The previous result's and the pump's basal schedules hour by hour, 3 decimals: each hour the last entry
    /// in the schedule's order that starts at or before it. The pump's is nil when empty.
    ///
    /// Throws `AutotuneError` for a rate under the minimum (of the previous result's: of an entry an hour
    /// reaches; of the pump's: any), and for a schedule no entry of which starts at midnight.
    static func hourly(
        _ previous: [BasalScheduleEntry],
        _ pump: [BasalScheduleEntry]
    ) throws -> (previous: [Double], pump: [Double]?) {
        var previousRates: [Double] = []
        var pumpRates: [Double]? = pump.isEmpty ? nil : []
        for hour in 0 ..< 24 {
            var rate: Double?
            for entry in previous where entry.minutes <= hour * 60 {
                guard entry.rate >= ProfileLookup.minimumBasalRate else { throw AutotuneError.previousBasalRateBelowMinimum }
                rate = entry.rate
            }
            guard let rate else { throw AutotuneError.previousBasalNotFromMidnight }
            previousRates.append(rate.javaScriptRounded(3))

            guard pumpRates != nil else { continue }
            var pumpRate: Double?
            for entry in pump {
                guard entry.rate >= ProfileLookup.minimumBasalRate else { throw AutotuneError.pumpBasalRateBelowMinimum }
                if entry.minutes <= hour * 60 {
                    pumpRate = entry.rate
                }
            }
            guard let pumpRate else { throw AutotuneError.pumpBasalNotFromMidnight }
            pumpRates?.append(pumpRate.javaScriptRounded(3))
        }
        return (previousRates, pumpRates)
    }
}

extension Double {
    /// `parseInt(x)`: the whole number at the start of the number's text (`1.5e-7` gives 1); NaN for none.
    var javaScriptParseInt: Double {
        let text = javaScriptText
        var digits = text.drop { $0 == "-" }
        digits = digits.prefix { $0.isASCII && $0.isNumber }
        guard let value = Double(String(digits)) else { return .nan }
        return text.hasPrefix("-") ? -value : value
    }
}
