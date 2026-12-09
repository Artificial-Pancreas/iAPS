import Foundation
import OrefCore
import OrefIAPS

/// What is not ported throws `OrefCoreError.notImplemented`, here as in the package.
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

    /// The sensitivity ratio and adjusted ISF at the clock, the more sensitive of an 8 h and a 24 h detection,
    /// in the device's time zone.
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

    /// Insulin on board at the clock and every 5 minutes after it, in the device's time zone.
    func iob(
        profile: Profile,
        pumpHistory: [PumpHistoryEvent],
        autosens: Autosens?,
        clock: Date
    ) throws -> [IOBEntry] {
        try IAPSAlgorithm.iob(
            profile: profile,
            pumpHistory: pumpHistory,
            autosens: autosens,
            clock: clock,
            timeZone: .current
        )
    }

    /// Carbs on board and the recent carb totals and deviations at the clock, in the device's time zone.
    func meal(
        profile: Profile,
        pumpHistory: [PumpHistoryEvent],
        basalProfile: [BasalProfileEntry],
        carbs: [CarbsEntry],
        glucose: [OrefGlucoseRecord],
        temporaryCarbs: CarbsEntry?,
        clock: Date
    ) throws -> RecentCarbs {
        try IAPSAlgorithm.meal(
            profile: profile,
            pumpHistory: pumpHistory,
            basalProfile: basalProfile,
            carbs: carbs,
            glucose: glucose,
            temporaryCarbs: temporaryCarbs,
            clock: clock,
            timeZone: .current
        )
    }

    /// The profile with the Auto ISF stage applied at the clock: the ISF ratio, SMB delivery ratio, B30 basal
    /// and SMB minutes, with the stage's texts; or marked disabled when Auto ISF is off or exercise turns it off.
    func autosISF(
        profile: Profile,
        glucose: [OrefGlucoseRecord],
        glucoseFast: [OrefGlucoseRecord]?,
        iob: [IOBEntry],
        autosens: Autosens?,
        pumpHistory: [PumpHistoryEvent],
        clock: Date
    ) throws -> Profile {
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

    /// The dosing decision at the clock, in the device's time zone: the temp basal, the SMB, the predictions
    /// and the reason, as the app reads the JSON answer; `deliverAt` the clock, `timestamp` not set.
    func determineBasal(
        profile: Profile,
        glucose: [OrefGlucoseRecord],
        pumpHistory: [PumpHistoryEvent],
        currentTemp: TempBasal,
        iob: [IOBEntry],
        autosens: Autosens?,
        meal: RecentCarbs,
        microBolusAllowed: Bool,
        reservoir: Decimal,
        clock: Date
    ) throws -> Suggestion {
        try IAPSAlgorithm.determineBasal(
            profile: profile,
            glucose: glucose,
            pumpHistory: pumpHistory,
            currentTemp: currentTemp,
            iob: iob,
            autosens: autosens,
            meal: meal,
            microBolusAllowed: microBolusAllowed,
            reservoir: reservoir,
            clock: clock,
            timeZone: .current
        )
    }

    // MARK: - Not ported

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
        throw OrefCoreError.notImplemented(function: "autotune")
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
        throw OrefCoreError.notImplemented(function: "middleware")
    }
}
