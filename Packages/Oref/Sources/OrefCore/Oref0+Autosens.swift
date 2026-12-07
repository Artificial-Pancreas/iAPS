import Foundation
import OrefModels

public extension Oref0 {
    /// Sensitivity detection (oref0 `lib/determine-basal/autosens.js`): the sensitivity ratio and the ISF
    /// adjusted by it, from the most recent `deviations` glucose deviations that meals do not explain,
    /// looking back from `clock` to the last site change or at most 24 h.
    ///
    /// `basalProfile` gives the scheduled rate at each glucose reading; insulin on board comes from
    /// `pumpHistory` and `profile`. Schedules and hours of the day are read in `timeZone`.
    static func autosens(
        profile _: Profile,
        glucose _: [OrefGlucoseRecord],
        pumpHistory _: [PumpHistoryEvent],
        basalProfile _: [BasalProfileEntry],
        carbs _: [CarbsEntry],
        tempTargets _: [TempTarget],
        deviations _: Int,
        clock _: Date,
        timeZone _: TimeZone
    ) throws -> Autosens {
        throw OrefCoreError.notImplemented(function: "autosens")
    }
}
