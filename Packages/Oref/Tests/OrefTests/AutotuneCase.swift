import Foundation
import OrefModels

/// Everything an autotune run takes; the input of both sides of the comparison.
struct AutotuneCase: Sendable {
    /// The profile of the loop: with the stored autotune result when autotune is in use.
    var profile: Profile
    /// The profile made without autotune.
    var pumpProfile: Profile
    /// newest first, as the app sends it
    var pumpHistory: [PumpHistoryEvent] = []
    /// newest first, as the app sends it
    var glucose: [OrefGlucoseRecord] = []
    /// newest created first, as the app sends it
    var carbs: [CarbsEntry] = []
    var categorizeUamAsBasal = false
    var tuneInsulinCurve = false
    /// The stored result of the last run, else `profile`.
    var previousAutotuneResult: Profile
    /// When the app runs it: the bundle's `Date.now`, which the insulin dosed in each carb ratio period is
    /// worked out at.
    var clock: Date

    /// The input of `iaps.invoke('autotune', …)` as the app encodes it (`AutotuneInput`).
    func javaScriptInput() throws -> String {
        let input = Input(
            pump_history: pumpHistory,
            profile: profile,
            glucose: glucose,
            pump_profile: pumpProfile,
            carbs: carbs,
            categorize_uam_as_basal: categorizeUamAsBasal,
            tune_insulin_curve: tuneInsulinCurve,
            previous_autotune_result: previousAutotuneResult
        )
        return try String(decoding: OracleJSON.encoder.encode(input), as: UTF8.self)
    }

    private struct Input: Encodable {
        let pump_history: [PumpHistoryEvent]
        let profile: Profile
        let glucose: [OrefGlucoseRecord]
        let pump_profile: Profile
        let carbs: [CarbsEntry]
        let categorize_uam_as_basal: Bool
        let tune_insulin_curve: Bool
        let previous_autotune_result: Profile
    }

    /// The profile of the loop with `autotune` stored and in use, as the profile stage makes it: autotune's
    /// basal schedule, and unless only basals are taken, its ISF schedule and carb ratio.
    static func profile(_ pumpProfile: Profile, withAutotune autotune: Profile, onlyBasals: Bool) -> Profile {
        var profile = pumpProfile
        profile.basalProfile = autotune.basalProfile
        if !onlyBasals {
            profile.isfProfile = autotune.isfProfile
            profile.sens = autotune.sens
            if autotune.carbRatio != 0 {
                profile.carbRatio = autotune.carbRatio
            }
        }
        return profile
    }
}
