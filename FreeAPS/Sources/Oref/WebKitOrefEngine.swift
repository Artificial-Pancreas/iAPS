import Foundation
import OrefCore
import OrefIAPS

final class WebKitOrefEngine: OrefEngine, Sendable {
    private let scriptExecutor = WebViewScriptExecutor()

    /// Throws `ProfileError.basalRateBelowMinimum` for a basal schedule the profile cannot be made from: the
    /// script has no error of its own to show for it. With autotune it is autotune's schedule that is used.
    static func checkBasalRates(basalProfile: [BasalProfileEntry], autotune: Profile?) throws {
        if ProfileLookup.hasBasalRateBelowMinimum(autotune?.basalProfile ?? basalProfile) {
            throw ProfileError.basalRateBelowMinimum
        }
    }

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
    ) async throws -> Profile {
        try Self.checkBasalRates(basalProfile: basalProfile, autotune: autotune)
        return try await scriptExecutor.invoke(
            function: "profile",
            with: PrepareProfileInput(
                preferences: preferences,
                pump_settings: pumpSettings,
                bg_targets: bgTargets,
                basal_profile: basalProfile,
                isf: isf,
                carb_ratio: carbRatio,
                temp_targets: tempTargets,
                model: model,
                autotune: autotune,
                freeaps: freeaps,
                dynamic_variables: dynamicVariables,
                settings: settings,
                clock: clock
            ),
            as: Profile.self
        )
    }

    func iob(
        profile: Profile,
        pumpHistory: [PumpHistoryEvent],
        autosens: Autosens?,
        clock: Date
    ) async throws -> [IOBEntry] {
        try await scriptExecutor.invoke(
            function: "iob",
            with: IobInput(
                pump_history: pumpHistory, // TODO: ensure it's newest -> oldest
                profile: profile,
                clock: clock,
                autosens: autosens,
            ),
            as: [IOBEntry].self
        )
    }

    func meal(
        profile: Profile,
        pumpHistory: [PumpHistoryEvent],
        basalProfile: [BasalProfileEntry],
        carbs: [CarbsEntry],
        glucose: [OrefGlucoseRecord],
        temporaryCarbs: CarbsEntry?,
        clock: Date
    ) async throws -> RecentCarbs {
        try await scriptExecutor.invoke(
            function: "meal",
            with: MealInput(
                pump_history: pumpHistory,
                profile: profile,
                basal_profile: basalProfile,
                clock: clock,
                carbs: carbs,
                glucose: glucose,
                temporaryCarbs: temporaryCarbs
            ),
            as: RecentCarbs.self
        )
    }

    func autotune(
        profile: Profile,
        pumpProfile: Profile,
        pumpHistory: [PumpHistoryEvent],
        glucose: [OrefGlucoseRecord],
        carbs: [CarbsEntry],
        categorizeUamAsBasal: Bool,
        tuneInsulinCurve: Bool,
        previousAutotuneResult: Profile
    ) async throws -> Profile {
        try await scriptExecutor.invoke(
            function: "autotune",
            with: AutotuneInput(
                pump_history: pumpHistory,
                profile: profile,
                glucose: glucose,
                pump_profile: pumpProfile,
                carbs: carbs,
                categorize_uam_as_basal: categorizeUamAsBasal,
                tune_insulin_curve: tuneInsulinCurve,
                previous_autotune_result: previousAutotuneResult
            ),
            as: Profile.self
        )
    }

    func determineBasal(
        profile: Profile,
        glucose: [OrefGlucoseRecord],
        pumpHistory: [PumpHistoryEvent], // TODO: pumpHistory not used in prepare
        currentTemp: TempBasal,
        iob: [IOBEntry],
        autosens: Autosens?,
        meal: RecentCarbs,
        microBolusAllowed: Bool,
        reservoir: Decimal,
        clock: Date
    ) async throws -> Suggestion {
        try await scriptExecutor.invoke(
            function: "determine_basal",
            with: DetermineBasalInput(
                glucose: glucose,
                current_temp: currentTemp,
                iob: iob,
                profile: profile,
                autosens: autosens,
                meal: meal,
                microbolus_allowed: microBolusAllowed,
                reservoir: reservoir,
                pump_history: pumpHistory,
                clock: clock
            ),
            as: Suggestion.self
        )
    }

    func autosens(
        profile: Profile,
        glucose: [OrefGlucoseRecord],
        pumpHistory: [PumpHistoryEvent],
        basalProfile: [BasalProfileEntry],
        carbs: [CarbsEntry],
        tempTargets: [TempTarget],
        clock: Date
    ) async throws -> Autosens {
        try await scriptExecutor.invoke(
            function: "autosens",
            with: AutosensInput(
                glucose: glucose,
                pump_history: pumpHistory,
                basal_profile: basalProfile,
                profile: profile,
                carbs: carbs,
                temp_targets: tempTargets,
                clock: clock
            ),
            as: Autosens.self
        )
    }

    func autosISF(
        profile: Profile,
        glucose: [OrefGlucoseRecord],
        glucoseFast: [OrefGlucoseRecord]?,
        iob: [IOBEntry],
        autosens: Autosens?,
        pumpHistory: [PumpHistoryEvent],
        clock: Date
    ) async throws -> Profile {
        try await scriptExecutor.invoke(
            function: "autoisf",
            with: AutoIsfInput(
                glucose: glucose,
                glucose_fast: glucoseFast,
                iob: iob,
                profile: profile,
                autosens: autosens,
                pump_history: pumpHistory,
                clock: clock,
            ),
            as: Profile.self
        )
    }

    func middleware(
        middlewareFunction: String,
        glucose: [OrefGlucoseRecord],
        currentTemp: TempBasal,
        iob: [IOBEntry],
        profile: Profile,
        autosens: Autosens?,
        meal: RecentCarbs,
        microBolusAllowed: Bool, // not passed to the middleware function
        reservoir: Decimal,
        clock: Date
    ) async throws -> Profile {
        try await scriptExecutor.invoke(
            function: "middleware",
            with: MiddlewareInput(
                middleware_fn: middlewareFunction,
                glucose: glucose,
                current_temp: currentTemp,
                iob: iob,
                profile: profile,
                autosens: autosens,
                meal: meal,
                microbolus_allowed: microBolusAllowed,
                reservoir: reservoir,
                clock: clock
            ),
            as: Profile.self
        )
    }
}
