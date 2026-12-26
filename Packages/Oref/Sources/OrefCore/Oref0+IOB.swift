import Foundation

public extension Oref0 {
    /// Insulin on board (oref0 `lib/iob/index.js`): IOB and insulin activity at `clock` and every 5 minutes
    /// after it for 4 h (48 ticks), each also as it would be with a zero temp from a minute past the
    /// clock on (`withZeroTemp`, a temp of 240 minutes).
    ///
    /// The result also has the time of the last bolus (0 when there is none; a bolus of 0 U is none) and the
    /// last temp basal: the latest one of the history with a rate and a duration above 0, ending where the
    /// next temp starts or a minute past the clock at the latest, the duration rounded to 2 decimals.
    ///
    /// The doses are those of `insulinHistory`. `pumpHistory` is read in any order. `clock` counts in the whole
    /// milliseconds of its JSON text (`Date.millisecondsAsEncoded`), and so do the times of the ticks.
    ///
    /// Throws `InsulinHistoryError`: among them `basalRateBelowMinimum` for a basal schedule with a rate below
    /// the minimum, whatever the pump history. Nothing else of the settings is checked.
    static func iob(
        settings: IOBSettings,
        pumpHistory: [PumpHistoryRecord],
        clock: Date,
        timeZone: TimeZone
    ) throws -> IOBResult {
        var source = try InsulinHistorySource(settings: settings, pumpHistory: pumpHistory, clock: clock, timeZone: timeZone)
        let history = try source.history(zeroTempDuration: nil)
        let historyWithZeroTemp = try source.history(zeroTempDuration: 240)

        var lastBolusTime = 0.0
        for dose in history.doses where dose.kind == .bolus && dose.insulin != 0 && !dose.insulin.isNaN {
            lastBolusTime = max(lastBolusTime, dose.date)
        }

        var lastTemp: IOBResult.LastTemp?
        for tempBasal in history.tempBasals {
            guard !tempBasal.rate.isNaN, let duration = tempBasal.duration, duration > 0 else { continue }
            if tempBasal.date > lastTemp?.date ?? 0 {
                lastTemp = IOBResult.LastTemp(date: tempBasal.date, rate: tempBasal.rate, duration: duration.roundToScale(2))
            }
        }

        let curve = InsulinActionCurve(settings: settings)
        let steps = StepContributions(curve: curve)
        let inOrder = history.doses.isInOrderOfTime
        let inOrderWithZeroTemp = historyWithZeroTemp.doses.isInOrderOfTime
        let now = clock.millisecondsAsEncoded
        // 4 h, whatever the duration of insulin action
        let ticks = stride(from: 0.0, to: 4 * 60, by: 5).map { minutes in
            let time = now + minutes * 60000
            return IOBResult.Tick(
                time: time,
                total: iobTotal(of: history.doses, inOrderOfTime: inOrder, curve: curve, steps: steps, at: time),
                withZeroTemp: iobTotal(
                    of: historyWithZeroTemp.doses, inOrderOfTime: inOrderWithZeroTemp, curve: curve, steps: steps, at: time
                )
            )
        }
        return IOBResult(ticks: ticks, lastBolusTime: lastBolusTime, lastTemp: lastTemp)
    }
}
