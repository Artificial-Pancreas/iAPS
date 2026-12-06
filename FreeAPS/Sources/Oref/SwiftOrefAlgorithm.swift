import Foundation
import OrefEngine

/// The oref functions that have a Swift implementation; parameter lists as in `OrefAlgorithm`.
protocol SwiftOrefFunctions: Sendable {
    func makeProfile(
        preferences: Preferences,
        pumpSettings: PumpSettings,
        bgTargets: BGTargets,
        basalProfile: [BasalProfileEntry],
        isf: InsulinSensitivities,
        carbRatio: CarbRatios,
        tempTargets: [TempTarget],
        model: String,
        autotune: Profile?,
        freeaps: FreeAPSSettings,
        dynamicVariables: DynamicVariables,
        settings: OrefSettings,
        clock: Date
    ) throws -> Profile
}

struct SwiftOrefAlgorithm: SwiftOrefFunctions {
    func makeProfile(
        preferences: Preferences,
        pumpSettings: PumpSettings,
        bgTargets: BGTargets,
        basalProfile: [BasalProfileEntry],
        isf: InsulinSensitivities,
        carbRatio: CarbRatios,
        tempTargets: [TempTarget],
        model: String,
        autotune: Profile?,
        freeaps: FreeAPSSettings,
        dynamicVariables: DynamicVariables,
        settings: OrefSettings,
        clock: Date
    ) throws -> Profile {
        try ProfileGenerator.makeProfile(
            preferences: preferences,
            pumpSettings: pumpSettings,
            bgTargets: bgTargets,
            basalProfile: basalProfile,
            isf: isf,
            carbRatios: carbRatio,
            tempTargets: tempTargets,
            model: model,
            autotune: autotune,
            onlyAutotuneBasals: freeaps.onlyAutotuneBasals,
            dynamicVariables: dynamicVariables,
            settings: settings,
            clock: clock,
            timeZone: .current
        )
    }
}
