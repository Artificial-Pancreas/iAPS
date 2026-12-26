import Foundation
import OrefCore
import OrefIAPS

/// The oref bundle in a WebKit web view (`WebKitRuntime`), made by the first call.
final class WebKitOrefEngine: OrefEngine, Sendable {
    let runtime: WebKitRuntime

    init(runtime: WebKitRuntime = WebKitRuntime()) {
        self.runtime = runtime
    }

    private func invoke<I: Encodable & Sendable, T: Decodable & Sendable>(
        function: String,
        with input: I,
        as type: T.Type
    ) async throws -> T {
        let executor = runtime.acquire()
        defer { runtime.release() }
        return try await executor.invoke(function: function, with: input, as: type)
    }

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
        return try await invoke(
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
        try await invoke(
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
        try await invoke(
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
        try await invoke(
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
        try await invoke(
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
        try await invoke(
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
        try await invoke(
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
}

/// What runs the oref bundle: `WebViewScriptExecutor`, or a test's stand-in.
protocol OrefScriptExecutor: AnyObject, Sendable {
    func invoke<I: Encodable & Sendable, T: Decodable & Sendable>(
        function: String,
        with input: I,
        as _: T.Type
    ) async throws -> T

    /// Releases the executor's resources; it is not used again.
    @MainActor func shutdown()
}

extension WebViewScriptExecutor: OrefScriptExecutor {}

/// The WebKit executor: made by the first JavaScript call, shut down on request once no call is using it.
///
/// Nothing waits for the shutdown: it is handed to the main actor. A call that starts while a shutdown is
/// pending cancels it; a call that starts after one gets a new executor.
final class WebKitRuntime: @unchecked Sendable {
    private let lock = NSLock()
    private let makeExecutor: @Sendable() -> any OrefScriptExecutor
    private var executor: (any OrefScriptExecutor)?
    private var callsInProgress = 0
    private var shutdownPending = false

    init(makeExecutor: @escaping @Sendable() -> any OrefScriptExecutor = { WebViewScriptExecutor() }) {
        self.makeExecutor = makeExecutor
    }

    var isRunning: Bool {
        lock.withLock { executor != nil }
    }

    /// The executor for one call, made if there is none; `release()` when the call is over.
    func acquire() -> any OrefScriptExecutor {
        lock.withLock {
            shutdownPending = false
            callsInProgress += 1
            if let executor { return executor }
            debug(.openAPS, "starting the WebKit JavaScript runtime")
            let made = makeExecutor()
            executor = made
            return made
        }
    }

    func release() {
        let idle: (any OrefScriptExecutor)? = lock.withLock {
            callsInProgress -= 1
            guard callsInProgress == 0, shutdownPending else { return nil }
            return takeExecutor()
        }
        idle.map(Self.shutDown)
    }

    /// Shuts the executor down now if no call is using it, else when the last one is over.
    func shutDownWhenIdle() {
        let idle: (any OrefScriptExecutor)? = lock.withLock {
            guard executor != nil else { return nil }
            guard callsInProgress == 0 else {
                shutdownPending = true
                return nil
            }
            return takeExecutor()
        }
        idle.map(Self.shutDown)
    }

    private func takeExecutor() -> (any OrefScriptExecutor)? {
        defer {
            executor = nil
            shutdownPending = false
        }
        return executor
    }

    private static func shutDown(_ executor: any OrefScriptExecutor) {
        debug(.openAPS, "no oref function is routed to JavaScript: shutting down the WebKit JavaScript runtime")
        Task { @MainActor in executor.shutdown() }
    }
}
