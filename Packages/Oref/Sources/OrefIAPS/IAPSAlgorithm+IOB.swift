import Foundation
import OrefCore
import OrefModels

public extension IAPSAlgorithm {
    /// One IOB calculation.
    typealias IOBCalculator = (
        _ profile: Profile,
        _ pumpHistory: [PumpHistoryEvent],
        _ autosens: Autosens?,
        _ clock: Date,
        _ timeZone: TimeZone
    ) throws -> [IOBEntry]

    /// IOB as iAPS runs it (iAPS `prepare/iob.js`): against the basal schedule an override has scaled.
    ///
    /// With an override in use that scales basal by a percentage other than 100, every rate of
    /// `profile.basalProfile` is multiplied by percentage / 100 for this calculation (`overrideScaled`); nothing
    /// else in the profile changes (`currentBasal` neither). The product is taken in `Double` and not rounded.
    static func iob(
        profile: Profile,
        pumpHistory: [PumpHistoryEvent],
        autosens: Autosens?,
        clock: Date,
        timeZone: TimeZone,
        calculate: IOBCalculator = Oref0.iob
    ) throws -> [IOBEntry] {
        var profile = profile
        let override = profile.dynamicVariables
        let percentage = override.overridePercentage.double

        if override.useOverride, percentage != 100, override.basal {
            let factor = percentage / 100
            profile.basalProfile = profile.basalProfile.map {
                BasalProfileEntry(
                    start: $0.start, minutes: $0.minutes, rate: overrideScaled($0.rate.double, by: factor).decimal
                )
            }
        }

        return try calculate(profile, pumpHistory, autosens, clock, timeZone)
    }

    /// A basal rate scaled by an override: `rate * factor` (iAPS `common/utils.js`, `scaleBasalRate`).
    ///
    /// A rate the lookup accepts (at least `ProfileLookup.minimumBasalRate`) is not taken under that minimum by
    /// the override: the lookup rejects a whole schedule with one rate under it, and no temp basal counts then.
    /// A rate that is already under the minimum, or not a number, is scaled as it is.
    internal static func overrideScaled(_ rate: Double, by factor: Double) -> Double {
        let scaled = rate * factor
        let minimum = ProfileLookup.minimumBasalRate
        return rate >= minimum && scaled < minimum ? minimum : scaled
    }
}
