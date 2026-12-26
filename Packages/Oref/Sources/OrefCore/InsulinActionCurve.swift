import Foundation
import OrefModels

/// How a dose of insulin acts over time (oref0 `lib/iob/calculate.js`), with the duration and the peak
/// `lib/iob/total.js` settles on. Built once per run, then evaluated for every dose.
///
/// All arithmetic is in `Double`, in oref0's order of operations.
package struct InsulinActionCurve: Equatable, Sendable {
    package enum Shape: Equatable, Sendable {
        /// A triangle of activity: 3 h with the peak at 75 min, stretched to the duration.
        case bilinear
        /// Exponential, peaking `peak` minutes after the dose.
        case exponential(peak: Double)
    }

    package let shape: Shape
    /// Hours a dose acts for: at least 3, and at least 5 for the exponential curves.
    package let dia: Double

    /// Time constant of the exponential decay (minutes), rise time factor and scale factor; unused by
    /// `bilinear`.
    private let tau: Double
    private let a: Double
    private let s: Double

    /// `insulinPeakTime` (minutes) is used only with `useCustomPeakTime`, and only by the exponential curves:
    /// kept within 50…120 for rapid-acting and 35…100 for ultra-rapid. Without it the peaks are 75 and 55.
    package init(curve: InsulinCurve, dia: Double, useCustomPeakTime: Bool = false, insulinPeakTime: Double = 0) {
        var dia = dia
        if dia < 3 { dia = 3 }

        let peak: Double
        switch curve {
        case .bilinear:
            self.dia = dia
            shape = .bilinear
            (tau, a, s) = (0, 0, 0)
            return
        case .rapidActing:
            peak = useCustomPeakTime ? Self.clamped(insulinPeakTime, 50, 120) : 75
        case .ultraRapid:
            peak = useCustomPeakTime ? Self.clamped(insulinPeakTime, 35, 100) : 55
        }
        if dia < 5 { dia = 5 }
        self.dia = dia
        shape = .exponential(peak: peak)

        // https://github.com/LoopKit/Loop/issues/388#issuecomment-317938473
        let end = dia * 60
        let tau = peak * (1 - peak / end) / (1 - 2 * peak / end)
        let a = 2 * tau / end
        self.tau = tau
        self.a = a
        s = 1 / (1 - a + (1 + a) * exp(-end / tau))
    }

    package init(settings: Oref0.IOBSettings) {
        self.init(
            curve: settings.curve,
            dia: settings.dia,
            useCustomPeakTime: settings.useCustomPeakTime,
            insulinPeakTime: settings.insulinPeakTime
        )
    }

    private static func clamped(_ peak: Double, _ lowest: Double, _ highest: Double) -> Double {
        if peak > highest { return highest }
        if peak < lowest { return lowest }
        return peak
    }

    /// What one dose adds to the totals at an instant.
    package struct Contribution: Equatable, Sendable {
        /// Units used in the last minute.
        package var activity: Double
        /// Units still to act.
        package var iob: Double
    }

    /// The contribution of `insulin` units given `minutesAgo`; zero from the end of the duration on.
    package func contribution(of insulin: Double, minutesAgo: Double) -> Contribution {
        switch shape {
        case .bilinear: bilinear(insulin, minutesAgo)
        case .exponential: exponential(insulin, minutesAgo)
        }
    }

    private func bilinear(_ insulin: Double, _ minutesAgo: Double) -> Contribution {
        let peak = 75.0
        let end = 180.0
        // the 3 h curve, with the minutes scaled to it
        let scaledMinutesAgo = 3.0 / dia * minutesAgo

        // the area under the triangle is 1
        let activityPeak = 2 / (dia * 60)
        let slopeUp = activityPeak / peak
        let slopeDown = -1 * (activityPeak / (end - peak))

        if scaledMinutesAgo < peak {
            // oref0: the IOB polynomials are fitted in 5-minute steps
            let x = scaledMinutesAgo / 5 + 1
            return Contribution(
                activity: insulin * (slopeUp * scaledMinutesAgo),
                iob: insulin * (-0.001852 * x * x + 0.001852 * x + 1.000000)
            )
        } else if scaledMinutesAgo < end {
            let x = (scaledMinutesAgo - peak) / 5
            return Contribution(
                activity: insulin * (activityPeak + slopeDown * (scaledMinutesAgo - peak)),
                iob: insulin * (0.001323 * x * x + -0.054233 * x + 0.555560)
            )
        }
        return Contribution(activity: 0, iob: 0)
    }

    private func exponential(_ insulin: Double, _ minutesAgo: Double) -> Contribution {
        let end = dia * 60
        guard minutesAgo < end else { return Contribution(activity: 0, iob: 0) }
        let decay = exp(-minutesAgo / tau)
        return Contribution(
            activity: insulin * (s / pow(tau, 2)) * minutesAgo * (1 - minutesAgo / end) * decay,
            iob: insulin * (1 - s * (1 - a) * ((pow(minutesAgo, 2) / (tau * end * (1 - a)) - minutesAgo / tau - 1) * decay + 1))
        )
    }
}
