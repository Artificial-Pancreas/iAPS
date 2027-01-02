import Foundation
import OrefCore
import OrefModels

public extension IAPSAlgorithm {
    /// What iAPS hands the dosing decision before it runs, for an algorithm that runs beside it.
    struct DetermineBasalPreparation: Equatable, Sendable {
        /// The profile settings after the override (ISF, CR, SMB and UAM minutes, target, max IOB) and dynamic CR.
        public var settings: Oref0.DetermineBasalProfile
        /// The dynamic ISF ratio when it applies, else autosens; nil without autosens.
        public var autosensRatio: Double?
        /// False when the override's SMB schedule turns SMBs off.
        public var microBolusAllowed: Bool
        public var glucoseStatus: Oref0.GlucoseStatus
    }

    /// iAPS's changes to the profile before the dosing decision, as `determineBasal` makes them, without the
    /// Auto ISF hand-over: the override, then the dynamic ISF ratio whenever the profile asks for it. `glucose`
    /// newest first.
    ///
    /// Throws `DetermineBasalError.noGlucose` without a glucose value, and
    /// `IAPSDetermineBasalError.missingAutosens` when dynamic ISF applies without autosens.
    static func determineBasalPreparation(
        profile: Profile,
        glucose: [OrefGlucoseRecord],
        autosens: Autosens?,
        microBolusAllowed: Bool,
        clock: Date,
        timeZone: TimeZone
    ) throws -> DetermineBasalPreparation {
        var wrapper = DetermineBasalWrapper(
            profile: profile,
            settings: determineBasalProfile(profile),
            autosensRatio: autosens?.ratio.double,
            microBolusAllowed: microBolusAllowed,
            clock: LocalClock(now: clock, timeZone: timeZone),
            log: nil
        )
        wrapper.applyOverride()
        if profile.useNewFormula {
            try wrapper.applyDynamicISF(glucose: glucose)
        }
        let status = try Oref0.glucoseStatus(glucose.map(cgmReading), log: &wrapper.log)
        return DetermineBasalPreparation(
            settings: wrapper.settings,
            autosensRatio: wrapper.autosensRatio,
            microBolusAllowed: wrapper.microBolusAllowed,
            glucoseStatus: status
        )
    }
}
