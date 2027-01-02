import Foundation
import OrefCore
import OrefModels

/// The built-in part of iAPS's middleware stage (`prepare/middleware.js`), run before and after the user's
/// middleware function whether or not that function runs.
public extension IAPSAlgorithm {
    /// Before the user's function: `old_basal` is the basal before the override, and an override with basal on
    /// scales `current_basal` by its percentage (`overrideScaled`).
    static func middlewareBefore(_ profile: Profile) -> (profile: Profile, log: [String]) {
        var profile = profile
        var log: [String] = []
        profile.old_basal = profile.currentBasal

        let variables = profile.dynamicVariables
        let factor = variables.overridePercentage.double / 100
        if factor != 1, variables.useOverride, variables.basal {
            profile.currentBasal = overrideScaled(profile.currentBasal, by: factor)
            log.append("Override profile.current_basal to \(profile.currentBasal.javaScriptText)")
        }
        return (profile, log)
    }

    /// After the user's function: `old_cr` is the carb ratio as the function left it; dynamic ISF is turned off
    /// for an exercise temp target; a non-empty `reason` becomes `mw`.
    ///
    /// - Parameter dynamicVariablesUseNewFormula: whether `profile.dynamicVariables.useNewFormula` was truthy
    ///   after the user's function. The app's `DynamicVariables` has no such field, so only a user's function
    ///   that sets it makes the exercise rule apply.
    static func middlewareAfter(
        _ profile: Profile,
        reason: String?,
        dynamicVariablesUseNewFormula: Bool = false
    ) -> (profile: Profile, log: [String]) {
        var profile = profile
        var log: [String] = []
        profile.oldCR = profile.carbRatio

        if dynamicVariablesUseNewFormula, profile.temptargetSet == true,
           profile.highTemptargetRaisesSensitivity || profile.exerciseMode || profile.dynamicVariables.isEnabled,
           profile.minBG >= 118
        {
            profile.useNewFormula = false
            log.append("Dynamic ISF disabled due to an active exercise ")
        }

        if let reason, !reason.isEmpty {
            profile.mw = reason
            log.append("Middleware reason: \(reason)")
        }
        return (profile, log)
    }

    /// JSON text with every number written as JavaScript's `JSON.stringify` writes the double it reads: what a
    /// JSON round trip through JavaScript does to the numbers.
    static func jsonWithJavaScriptNumbers(_ json: String) -> String {
        javaScriptNumbers(json)
    }
}
