import Foundation

protocol OrefEngine: Sendable {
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
        settings: FreeAPSSettings, // TODO: two FreeAPSSettings
        clock: Date
    ) async throws -> Profile

    func iob(
        profile: Profile,
        pumpHistory: [PumpHistoryEvent],
        autosens: Autosens?,
        clock: Date,
    ) async throws -> [IOBEntry]

    func meal(
        profile: Profile,
        pumpHistory: [PumpHistoryEvent],
        basalProfile: [BasalProfileEntry],
        carbs: [CarbsEntry],
        glucose: [GlucoseEntry0],
        temporaryCarbs: CarbsEntry?,
        clock: Date,
    ) async throws -> RecentCarbs

    func autotune(
        profile: Profile,
        pumpProfile: Profile,
        pumpHistory: [PumpHistoryEvent],
        glucose: [GlucoseEntry0],

        carbs: [CarbsEntry],
        categorizeUamAsBasal: Bool,
        tuneInsulinCurve: Bool,
        previousAutotuneResult: Profile
    ) async throws -> Profile

    func determineBasal(
        profile: Profile,
        glucose: [GlucoseEntry0],
        pumpHistory: [PumpHistoryEvent], // TODO: pumpHistory not used in prepare
        currentTemp: TempBasal,
        iob: [IOBEntry],
        autosens: Autosens?,
        meal: RecentCarbs,
        microBolusAllowed: Bool,
        reservoir: Decimal,
        clock: Date
    ) async throws -> Suggestion

    func autosens(
        profile: Profile,
        glucose: [GlucoseEntry0],
        pumpHistory: [PumpHistoryEvent],
        basalProfile: [BasalProfileEntry],
        carbs: [CarbsEntry],
        tempTargets: [TempTarget]
    ) async throws -> Autosens

    func autosISF(
        profile: Profile,
        glucose: [GlucoseEntry0],
        glucoseFast: [GlucoseEntry0]?,
        iob: [IOBEntry],
        autosens: Autosens?,
        pumpHistory: [PumpHistoryEvent],
        clock: Date
    ) async throws -> Profile

    func middleware(
        middlewareFunction: String,
        glucose: [GlucoseEntry0],
        currentTemp: TempBasal,
        iob: [IOBEntry],
        profile: Profile,
        autosens: Autosens?,
        meal: RecentCarbs,
        microBolusAllowed: Bool, // not passed to the middleware function
        reservoir: Decimal,
        clock: Date
    ) async throws -> Profile
}
