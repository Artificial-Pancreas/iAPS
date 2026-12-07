import Foundation
import OrefModels

public extension Oref0 {
    /// Sensitivity detection (oref0 `lib/determine-basal/autosens.js`). Not ported yet: always throws
    /// `OrefCoreError.notImplemented`.
    ///
    /// It will give the sensitivity ratio and the ISF adjusted by it, from the most recent `deviations`
    /// glucose deviations that meals do not explain, looking back from `clock` to the last site change or at
    /// most 24 h, with schedules and hours of the day read in `timeZone`.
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
