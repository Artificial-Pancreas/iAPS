import Foundation
import OrefIAPS

enum OrefEngineError: Error, Equatable, CustomStringConvertible, LocalizedError {
    case notImplemented(function: String)

    var description: String {
        switch self {
        case let .notImplemented(function):
            return "\(function) is not implemented in Swift"
        }
    }

    var errorDescription: String? { description }
}

struct SwiftOrefEngine: OrefEngine {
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
        try IAPSAlgorithm.makeProfile(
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

    /// Not routable yet: the detection itself is not ported and throws.
    func autosens(
        profile: Profile,
        glucose: [OrefGlucoseRecord],
        pumpHistory: [PumpHistoryEvent],
        basalProfile: [BasalProfileEntry],
        carbs: [CarbsEntry],
        tempTargets: [TempTarget],
        clock: Date
    ) throws -> Autosens {
        try IAPSAlgorithm.autosens(
            profile: profile,
            glucose: glucose,
            pumpHistory: pumpHistory,
            basalProfile: basalProfile,
            carbs: carbs,
            tempTargets: tempTargets,
            clock: clock,
            timeZone: .current
        )
    }

    // MARK: - Not ported

    func iob(
        profile _: Profile,
        pumpHistory _: [PumpHistoryEvent],
        autosens _: Autosens?,
        clock _: Date
    ) throws -> [IOBEntry] {
        throw OrefEngineError.notImplemented(function: "iob")
    }

    func meal(
        profile _: Profile,
        pumpHistory _: [PumpHistoryEvent],
        basalProfile _: [BasalProfileEntry],
        carbs _: [CarbsEntry],
        glucose _: [OrefGlucoseRecord],
        temporaryCarbs _: CarbsEntry?,
        clock _: Date
    ) throws -> RecentCarbs {
        throw OrefEngineError.notImplemented(function: "meal")
    }

    func autotune(
        profile _: Profile,
        pumpProfile _: Profile,
        pumpHistory _: [PumpHistoryEvent],
        glucose _: [OrefGlucoseRecord],
        carbs _: [CarbsEntry],
        categorizeUamAsBasal _: Bool,
        tuneInsulinCurve _: Bool,
        previousAutotuneResult _: Profile
    ) throws -> Profile {
        throw OrefEngineError.notImplemented(function: "autotune")
    }

    func determineBasal(
        profile _: Profile,
        glucose _: [OrefGlucoseRecord],
        pumpHistory _: [PumpHistoryEvent],
        currentTemp _: TempBasal,
        iob _: [IOBEntry],
        autosens _: Autosens?,
        meal _: RecentCarbs,
        microBolusAllowed _: Bool,
        reservoir _: Decimal,
        clock _: Date
    ) throws -> Suggestion {
        throw OrefEngineError.notImplemented(function: "determineBasal")
    }

    func autosISF(
        profile _: Profile,
        glucose _: [OrefGlucoseRecord],
        glucoseFast _: [OrefGlucoseRecord]?,
        iob _: [IOBEntry],
        autosens _: Autosens?,
        pumpHistory _: [PumpHistoryEvent],
        clock _: Date
    ) throws -> Profile {
        throw OrefEngineError.notImplemented(function: "autosISF")
    }

    func middleware(
        middlewareFunction _: String,
        glucose _: [OrefGlucoseRecord],
        currentTemp _: TempBasal,
        iob _: [IOBEntry],
        profile _: Profile,
        autosens _: Autosens?,
        meal _: RecentCarbs,
        microBolusAllowed _: Bool,
        reservoir _: Decimal,
        clock _: Date
    ) throws -> Profile {
        throw OrefEngineError.notImplemented(function: "middleware")
    }
}
