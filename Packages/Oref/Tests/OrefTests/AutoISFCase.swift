import Foundation
import OrefCore
import OrefIAPS
import OrefModels

/// Everything the Auto ISF stage takes; the input of the bundle's `autoisf`.
struct AutoISFCase {
    /// The profile after the middleware, as the app passes it on.
    var profile: Profile
    /// The 5-minute readings (thinned to 4.5 minutes), newest first, as the app sends them.
    var glucose: [OrefGlucoseRecord] = []
    /// The 1-minute readings of the last hour, newest first: only when the CGM gives them and the user asked
    /// Auto ISF to use them.
    var glucoseFast: [OrefGlucoseRecord]?
    /// The IOB stage's answer, the first entry at the clock.
    var iob: [IOBEntry] = []
    /// nil when the autosens stage failed.
    var autosens: Autosens?
    /// newest first, as the app sends it
    var pumpHistory: [PumpHistoryEvent] = []
    var clock: Date

    /// The input of `iaps.invoke('autoisf', …)` as the app encodes it (`AutoIsfInput`).
    func javaScriptInput() throws -> String {
        let input = Input(
            glucose: glucose,
            glucose_fast: glucoseFast,
            iob: iob,
            profile: profile,
            autosens: autosens,
            pump_history: pumpHistory,
            clock: clock
        )
        return try String(decoding: OracleJSON.encoder.encode(input), as: UTF8.self)
    }

    /// `IAPSAlgorithm.autoISF` for this input.
    func swiftProfile() throws -> Profile {
        try IAPSAlgorithm.autoISF(
            profile: profile,
            glucose: glucose,
            glucoseFast: glucoseFast,
            iob: iob,
            autosens: autosens,
            pumpHistory: pumpHistory,
            clock: clock
        )
    }

    private struct Input: Encodable {
        let glucose: [OrefGlucoseRecord]
        /// left out when nil
        let glucose_fast: [OrefGlucoseRecord]?
        let iob: [IOBEntry]
        let profile: Profile
        /// left out when nil
        let autosens: Autosens?
        let pump_history: [PumpHistoryEvent]
        let clock: Date
    }

    // MARK: What the stage reads

    /// Whether the stage merges the override's Auto ISF settings into `profile.iaps`.
    var mergesOverride: Bool {
        profile.dynamicVariables.useOverride && profile.dynamicVariables.aisfOverridden
    }

    /// The Auto ISF switch the stage reads, after the merge.
    var isEnabled: Bool {
        mergesOverride ? profile.dynamicVariables.autoISFoverrides.autoisf : profile.iaps.autoisf
    }

    /// Whether an exercise setting with a high temp target or override target turns the stage off.
    var isExercising: Bool {
        let variables = profile.dynamicVariables
        guard profile.highTemptargetRaisesSensitivity || profile.exerciseMode || variables.isEnabled else { return false }
        return profile.temptargetSet == true && profile.minBG >= 118
            || variables.useOverride && variables.overrideTarget >= 118
    }

    /// Whether the stage gets as far as the ratio (and reads `autosens`).
    var computesRatio: Bool {
        isEnabled && !isExercising
    }

    /// The target the ratio is worked out against: the override's target when one is in use and above 6,
    /// the temp target or the profile's otherwise.
    var ratioTarget: Double {
        let variables = profile.dynamicVariables
        return variables.useOverride && variables.overrideTarget > 6 ? variables.overrideTarget.double : profile.minBG
    }
}

