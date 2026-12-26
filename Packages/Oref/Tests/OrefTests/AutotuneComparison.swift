import Foundation
@testable import OrefCore
@testable import OrefIAPS
import OrefModels

/// How Swift's autotune is compared with the bundle's.
enum AutotuneComparison {
    /// Every number and date exactly.
    static let exact = JSONComparison(tolerance: .absolute(0), ignoredPaths: [], dateTolerance: 0)

    /// The run `IAPSAlgorithm.autotune` makes of a case, with what it worked out on the way.
    static func swiftRun(_ input: AutotuneCase, timeZone: TimeZone) throws -> (profile: Profile, run: Oref0.AutotuneRun) {
        let (inputs, previous) = try IAPSAlgorithm.autotuneInputs(
            profile: input.profile,
            pumpProfile: input.pumpProfile,
            pumpHistory: input.pumpHistory,
            glucose: input.glucose,
            carbs: input.carbs,
            categorizeUamAsBasal: input.categorizeUamAsBasal,
            tuneInsulinCurve: input.tuneInsulinCurve,
            previousAutotuneResult: input.previousAutotuneResult,
            now: input.clock,
            timeZone: timeZone
        )
        let run = try Oref0.autotuneRun(inputs)
        let profile = try IAPSAlgorithm.autotuneProfile(run.result, previous: previous)
        return (profile, run)
    }

    /// `x.toFixed(digits)`: the double's exact value rounded, halves away from zero, a `-` for any value below
    /// 0; as `String(x)` from 1e21 on and for what is not finite.
    static func toFixed(_ value: Double, _ digits: Int) -> String {
        guard value.isFinite, abs(value) < 1E21 else { return value.javaScriptText }
        var exact = Decimal(string: String(format: "%.40f", abs(value)), locale: Locale(identifier: "en_US_POSIX")) ?? 0
        var rounded = Decimal()
        NSDecimalRound(&rounded, &exact, digits, .plain)
        var text = NSDecimalNumber(decimal: rounded).stringValue
        if digits > 0 {
            if !text.contains(".") { text += "." }
            let decimals = text.split(separator: ".", omittingEmptySubsequences: false)[1].count
            text += String(repeating: "0", count: digits - decimals)
        }
        return (value < 0 ? "-" : "") + text
    }

    /// The text of a number read back from its `toFixed(2)`: `-0` stands for a negative that rounded to 0.
    static func fixed2(_ value: Double) -> String {
        value == 0 && value.sign == .minus ? "-0.00" : toFixed(value, 2)
    }

    /// The lines of `AutotuneRunLog.lines` as a run writes them, from what Swift worked out.
    static func lines(_ run: Oref0.AutotuneRun, timeZone: TimeZone) -> [String] {
        let trace = run.trace
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "HH:mm:ss"
        func text(_ value: Double) -> String {
            value.javaScriptText
        }

        var lines: [String] = []
        for reading in trace.prep.categorisation.readings {
            if reading.carbRatioStart {
                lines.append("CRInitialIOB: \(text(reading.iob)) CRInitialBG: \(text(reading.glucose))")
            }
            if reading.carbRatioEnd {
                lines.append("CREndIOB: \(text(reading.iob)) CREndBG: \(text(reading.glucose))")
                if let minutes = reading.ignoredPeriodMinutes {
                    lines.append("Ignoring \(text(minutes)) m CR period.")
                }
            }
            lines.append([
                String(reading.absorbing), "mealCOB:", toFixed(reading.mealCOB, 1), "mealCarbs:", text(reading.mealCarbs),
                "BGI:", toFixed(reading.bgi, 1), "IOB:", toFixed(reading.iob, 1), "at",
                formatter.string(from: Date(timeIntervalSince1970: reading.date / 1000)), "dev:", fixed2(reading.dev5m),
                "avgDev:", fixed2(reading.deviation), "avgDelta:", fixed2(reading.avgDelta), reading.category.rawValue,
                text(reading.glucose), text(reading.carbs)
            ].joined(separator: " "))
        }
        for (name, deviations) in [("insulinEndTime", trace.prep.diaDeviations), ("insulinPeakTime", trace.prep.peakDeviations)] {
            for deviation in deviations ?? [] {
                lines.append(
                    "\(name) \(text(deviation.value)) meanDeviation: \(text(deviation.meanDeviation)) SMRDeviation: " +
                        "\(text(deviation.smrDeviation)) RMSDeviation: \(text(deviation.rmsDeviation)) (mg/dL)"
                )
            }
        }
        lines.append(
            "CRTotalCarbs: \(text(trace.crTotalCarbs)) CRTotalInsulin: \(text(trace.crTotalInsulin)) totalCR: \(text(trace.totalCR))"
        )
        for hour in trace.hourDeviations.indices {
            lines.append("Hour \(hour) total deviations: \(text(trace.hourDeviations[hour])) mg/dL")
            lines.append("Hour \(hour) basal adjustment needed: \(text(trace.basalNeeded[hour])) U/hr")
        }
        for hour in trace.smoothedHours {
            lines.append(
                "Adjusting hour \(hour.hour) basal from \(text(hour.from)) to \(text(hour.to)) based on hour " +
                    "\(hour.lastHour) = \(text(hour.lastRate)) and hour \(hour.nextHour) = \(text(hour.nextRate))"
            )
        }
        lines.append(
            "totalMealCarbs: \(text(trace.totalMealCarbs)) totalDeviations: \(text(trace.totalDeviations)) " +
                "oldCSF \(text(trace.oldCSF)) fullNewCSF: \(text(trace.fullNewCSF)) newCSF: \(text(trace.newCSF))"
        )
        lines.append("oldCR: \(text(trace.oldCR)) fullNewCR: \(text(trace.fullNewCR)) newCR: \(text(trace.newCR))")
        lines.append(
            "p50ratios: \(text(trace.p50ratios)) Old ISF: \(text(trace.oldISF)) fullNewISF: \(text(trace.fullNewISF)) " +
                "adjustedISF: \(text(trace.adjustedISF)) newISF: \(text(trace.newISF)) newDIA: \(text(run.result.dia)) " +
                "newPeak: \(text(run.result.insulinPeakTime))"
        )
        return lines
    }

    /// The first line at which two logs differ, and a difference in their length.
    static func lineDifferences(_ swift: [String], _ javaScript: [String]) -> [String] {
        DetermineBasalComparison.logDifferences(swift, javaScript)
    }
}
