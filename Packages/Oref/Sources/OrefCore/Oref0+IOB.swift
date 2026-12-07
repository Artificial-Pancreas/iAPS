import Foundation
import OrefModels

public extension Oref0 {
    /// Insulin on board (oref0 `lib/iob/index.js`). Not ported yet: always throws
    /// `OrefCoreError.notImplemented`.
    ///
    /// It will give IOB and insulin activity at `clock` and every 5 minutes after it for 4 h, each also as it
    /// would be with a zero temp from now on, and with the first entry the last bolus time and the last temp
    /// basal. Boluses count whole; temp basals count as their difference from the scheduled basal (scaled by
    /// the `autosens` ratio, or by the exercise-mode ratio of a high temp target), cut where a later temp
    /// starts, split at the schedule's boundaries in `timeZone` and, with `suspendZerosIOB`, around pump
    /// suspensions.
    ///
    /// `pumpHistory` is newest first. `clock` counts in the whole milliseconds of its JSON text
    /// (`Date.millisecondsAsEncoded`).
    static func iob(
        profile _: Profile,
        pumpHistory _: [PumpHistoryEvent],
        autosens _: Autosens?,
        clock _: Date,
        timeZone _: TimeZone
    ) throws -> [IOBEntry] {
        throw OrefCoreError.notImplemented(function: "iob")
    }
}
