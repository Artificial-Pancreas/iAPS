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
    /// `profile.basalProfile` is multiplied by percentage / 100 for this calculation; nothing else in the
    /// profile changes (`currentBasal` neither). The product is taken in `Double` and not rounded.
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
                BasalProfileEntry(start: $0.start, minutes: $0.minutes, rate: ($0.rate.double * factor).decimal)
            }
        }

        return try calculate(profile, pumpHistory, autosens, clock, timeZone)
    }
}
