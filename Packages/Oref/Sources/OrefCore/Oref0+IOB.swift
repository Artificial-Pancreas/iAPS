import Foundation
import OrefModels

public extension Oref0 {
    /// Insulin on board (oref0 `lib/iob/index.js`): IOB and insulin activity at `clock` and every 5 minutes
    /// after it for 4 h (48 entries), each also as it would be with a zero temp from a minute past the
    /// clock on (`iobWithZeroTemp`, a temp of 240 minutes).
    ///
    /// The first entry also has the time of the last bolus (0 when there is none; a bolus of 0 U is none)
    /// and the last temp basal: the latest one of the history with a rate and a duration above 0,
    /// ending where the next temp starts or a minute past the clock at the latest, the duration rounded to
    /// 2 decimals. Without one only its `date` is set, to 0.
    ///
    /// The doses are those of `insulinHistory`. `pumpHistory` is read in any order. `clock` counts in the whole
    /// milliseconds of its JSON text (`Date.millisecondsAsEncoded`), and so do the times of the entries.
    ///
    /// Throws `InsulinHistoryError`: among them `basalRateBelowMinimum` for a basal schedule with a rate below
    /// the minimum, whatever the pump history. Nothing else of the profile is checked.
    static func iob(
        profile: Profile,
        pumpHistory: [PumpHistoryEvent],
        autosens: Autosens?,
        clock: Date,
        timeZone: TimeZone
    ) throws -> [IOBEntry] {
        var source = try InsulinHistorySource(
            profile: profile, pumpHistory: pumpHistory, autosens: autosens, clock: clock, timeZone: timeZone
        )
        let history = try source.history(zeroTempDuration: nil)
        let historyWithZeroTemp = try source.history(zeroTempDuration: 240)

        var lastBolusTime = 0.0
        for dose in history.doses where dose.kind == .bolus && dose.insulin != 0 && !dose.insulin.isNaN {
            lastBolusTime = max(lastBolusTime, dose.date)
        }

        var lastTemp: TempBasalPiece?
        for tempBasal in history.tempBasals {
            guard !tempBasal.rate.isNaN, let duration = tempBasal.duration, duration > 0 else { continue }
            if tempBasal.date > lastTemp?.date ?? 0 {
                lastTemp = tempBasal
            }
        }

        let curve = InsulinActionCurve(profile: profile)
        let steps = StepContributions(curve: curve)
        let inOrder = history.doses.isInOrderOfTime
        let inOrderWithZeroTemp = historyWithZeroTemp.doses.isInOrderOfTime
        let now = clock.millisecondsAsEncoded
        // 4 h, whatever the duration of insulin action
        return stride(from: 0.0, to: 4 * 60, by: 5).map { minutes in
            let time = now + minutes * 60000
            let total = iobTotal(of: history.doses, inOrderOfTime: inOrder, curve: curve, steps: steps, at: time)
            let withZeroTemp = iobTotal(
                of: historyWithZeroTemp.doses, inOrderOfTime: inOrderWithZeroTemp, curve: curve, steps: steps, at: time
            )
            let date = Date(millisecondsAsEncoded: time)
            let first = minutes == 0
            return IOBEntry(
                iob: total.iob.decimal,
                activity: total.activity.decimal,
                basaliob: total.basaliob.decimal,
                bolusiob: total.bolusiob.decimal,
                netbasalinsulin: total.netbasalinsulin.decimal,
                bolusinsulin: total.bolusinsulin.decimal,
                iobWithZeroTemp: IOBEntry.WithZeroTemp(
                    iob: withZeroTemp.iob.decimal,
                    activity: withZeroTemp.activity.decimal,
                    basaliob: withZeroTemp.basaliob.decimal,
                    bolusiob: withZeroTemp.bolusiob.decimal,
                    netbasalinsulin: withZeroTemp.netbasalinsulin.decimal,
                    bolusinsulin: withZeroTemp.bolusinsulin.decimal,
                    time: date
                ),
                lastBolusTime: first ? UInt64(lastBolusTime) : nil,
                lastTemp: first ? lastTempEntry(lastTemp) : nil,
                time: date
            )
        }
    }

    private static func lastTempEntry(_ tempBasal: TempBasalPiece?) -> IOBEntry.LastTemp {
        guard let tempBasal else {
            return IOBEntry.LastTemp(rate: nil, timestamp: nil, started_at: nil, date: 0, duration: nil)
        }
        let start = Date(millisecondsAsEncoded: tempBasal.date)
        return IOBEntry.LastTemp(
            rate: tempBasal.rate.decimal,
            timestamp: start,
            started_at: start,
            date: tempBasal.date.decimal,
            duration: tempBasal.duration?.roundToScale(2).decimal
        )
    }
}
