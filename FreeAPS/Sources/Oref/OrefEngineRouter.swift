import Foundation
import OrefIAPS

enum OrefImplementation: String, Sendable, CaseIterable {
    case javascript
    case swift
    /// JavaScript's result is used; Swift runs afterwards and the two are compared
    case both
}

/// The functions that have a Swift implementation to choose.
enum OrefFunction: String, Sendable, CaseIterable {
    case profile
    case iob
    case meal
    case autosens
    case autoISF
    case determineBasal
    case autotune

    var defaultsKey: String { "oref.implementation.\(rawValue)" }
}

/// An engine whose autotune can be given the current time: the instant the insulin of each carb ratio period is
/// counted up to.
protocol OrefAutotuneAtTime: Sendable {
    func autotune(
        profile: Profile,
        pumpProfile: Profile,
        pumpHistory: [PumpHistoryEvent],
        glucose: [OrefGlucoseRecord],
        carbs: [CarbsEntry],
        categorizeUamAsBasal: Bool,
        tuneInsulinCurve: Bool,
        previousAutotuneResult: Profile,
        now: Date
    ) async throws -> Profile
}

/// What running Swift next to JavaScript (`OrefImplementation.both`) found.
struct OrefShadowReport: Sendable {
    enum Outcome: String, Sendable {
        case match
        /// agreement
        case bothFailed
        case javascriptFailed
        case swiftFailed
        case mismatch
        /// the results could not be compared
        case notCompared
    }

    static let maxLoggedDifferences = 20

    let function: OrefFunction
    /// which of the function's calls it was, e.g. `pump` / `autotune` for the profile
    var detail: String?
    let outcome: Outcome
    /// javascript ≠ swift
    var differences: [JSONDifference] = []
    var javascriptError: String?
    var swiftError: String?
    var comparisonError: String?
    let javascriptDuration: Duration
    let swiftDuration: Duration

    var message: String {
        let label = detail.map { " [\($0)]" } ?? ""
        var parts = ["oref shadow \(function.rawValue)\(label): \(outcome.rawValue)"]
        parts.append("(javascript \(Self.milliseconds(javascriptDuration)) ms, swift \(Self.milliseconds(swiftDuration)) ms)")
        if let javascriptError { parts.append("javascript failed: \(javascriptError);") }
        if let swiftError { parts.append("swift failed: \(swiftError);") }
        if let comparisonError { parts.append("comparison failed: \(comparisonError);") }
        if differences.isNotEmpty {
            let shown = differences.prefix(Self.maxLoggedDifferences).map(\.description).joined(separator: "; ")
            parts.append("\(differences.count) difference(s), javascript ≠ swift: \(shown)")
        }
        return parts.joined(separator: " ")
    }

    func log() {
        switch outcome {
        case .bothFailed,
             .match:
            debug(.openAPS, message)
        case .javascriptFailed,
             .mismatch,
             .notCompared,
             .swiftFailed:
            warning(.openAPS, message)
        }
    }

    private static func milliseconds(_ duration: Duration) -> String {
        let (seconds, attoseconds) = duration.components
        return String(format: "%.1f", Double(seconds) * 1000 + Double(attoseconds) / 1E15)
    }
}

/// Sends each oref function to the implementation chosen in `UserDefaults` (`OrefFunction.defaultsKey`, an
/// `OrefImplementation` raw value, read on every call). Anything else there, and every function without a
/// Swift implementation, goes to JavaScript. The stored value alone decides: no other setting is consulted.
/// A call not served by JavaScript alone is logged, by function and implementation. Every routed call's run
/// time, and a shadow run's outcome, is recorded in `metrics`; a shadow run's mismatch or Swift failure is
/// written to `failedCases` with the stage's input and both results.
final class OrefEngineRouter: OrefEngine {
    typealias Reporter = @Sendable(OrefShadowReport) -> Void
    /// Takes the line of a call that Swift alone serves: `oref profile [pump]: swift`.
    typealias RouteLog = @Sendable(String) -> Void

    private let javascript: any OrefEngine
    private let swift: any OrefEngine
    private let defaults: Defaults
    private let reporter: Reporter
    private let routeLog: RouteLog
    private let metrics: OrefEngineMetrics
    private let failedCases: OrefFailedCases

    /// `UserDefaults` is thread-safe, but not marked `Sendable`
    private struct Defaults: @unchecked Sendable {
        let store: UserDefaults
    }

    init(
        javascript: any OrefEngine = WebKitOrefEngine(),
        swift: any OrefEngine = SwiftOrefEngine(),
        defaults: UserDefaults = .standard,
        reporter: @escaping Reporter = { $0.log() },
        routeLog: @escaping RouteLog = { debug(.openAPS, $0) },
        metrics: OrefEngineMetrics = .shared,
        failedCases: OrefFailedCases = .shared
    ) {
        self.javascript = javascript
        self.swift = swift
        self.defaults = Defaults(store: defaults)
        self.reporter = reporter
        self.routeLog = routeLog
        self.metrics = metrics
        self.failedCases = failedCases
    }

    func implementation(for function: OrefFunction) -> OrefImplementation {
        defaults.store.string(forKey: function.defaultsKey).flatMap(OrefImplementation.init(rawValue:)) ?? .javascript
    }

    // MARK: - Routing

    /// `swiftAsRead` gives Swift's result as the app holds a result it reads from JSON, as JavaScript's is; it is
    /// applied to the compared result only, never to the one returned. `input` gives the stage's input as the
    /// script receives it; it is called only to record a failed comparison. `autotuneNow` is the instant
    /// autotune's Swift run is given, recorded with it.
    private func route<Output: Encodable & Sendable>(
        _ function: OrefFunction,
        detail: String? = nil,
        comparison: JSONComparison = JSONComparison(),
        swiftAsRead: (@Sendable(Output) throws -> Output)? = nil,
        autotuneNow: Date? = nil,
        input: @escaping @Sendable() throws -> any Encodable,
        javascript: () async throws -> Output,
        swift: @escaping @Sendable() async throws -> Output
    ) async throws -> Output {
        let metrics = metrics
        let appState = metrics.appState()
        switch implementation(for: function) {
        case .javascript:
            let start = ContinuousClock.now
            defer { metrics.record(function, .javascript, duration: ContinuousClock.now - start, appState: appState) }
            return try await javascript()
        case .swift:
            routeLog("oref \(function.rawValue)\(detail.map { " [\($0)]" } ?? ""): swift")
            let start = ContinuousClock.now
            defer { metrics.record(function, .swift, duration: ContinuousClock.now - start, appState: appState) }
            return try await swift()
        case .both:
            let start = ContinuousClock.now
            let result: Result<Output, any Error>
            do {
                result = try await .success(javascript())
            } catch {
                result = .failure(error)
            }
            let duration = ContinuousClock.now - start
            let reporter = reporter
            let failedCases = failedCases
            Task.detached(priority: .utility) {
                let shadow = await Self.shadow(
                    function,
                    comparison: comparison,
                    swiftAsRead: swiftAsRead ?? { $0 },
                    javascript: result,
                    javascriptDuration: duration,
                    swift: swift
                )
                var report = shadow.report
                report.detail = detail
                metrics.record(report, appState: appState)
                failedCases.record(
                    report,
                    input: input,
                    javascript: try? result.get(),
                    swift: try? shadow.swift.get(),
                    swiftComparedAsRead: swiftAsRead != nil,
                    autotuneNow: autotuneNow
                )
                reporter(report)
            }
            return try result.get()
        }
    }

    private static func shadow<Output: Encodable>(
        _ function: OrefFunction,
        comparison: JSONComparison,
        swiftAsRead: (Output) throws -> Output,
        javascript: Result<Output, any Error>,
        javascriptDuration: Duration,
        swift: () async throws -> Output
    ) async -> (report: OrefShadowReport, swift: Result<Output, any Error>) {
        let start = ContinuousClock.now
        let result: Result<Output, any Error>
        do {
            result = try await .success(swift())
        } catch {
            result = .failure(error)
        }
        let swiftDuration = ContinuousClock.now - start

        let report = compare(
            function,
            comparison: comparison,
            swiftAsRead: swiftAsRead,
            javascript: javascript,
            javascriptDuration: javascriptDuration,
            swift: result,
            swiftDuration: swiftDuration
        )
        return (report, result)
    }

    private static func compare<Output: Encodable>(
        _ function: OrefFunction,
        comparison: JSONComparison,
        swiftAsRead: (Output) throws -> Output,
        javascript: Result<Output, any Error>,
        javascriptDuration: Duration,
        swift: Result<Output, any Error>,
        swiftDuration: Duration
    ) -> OrefShadowReport {
        var report: OrefShadowReport
        func make(_ outcome: OrefShadowReport.Outcome) -> OrefShadowReport {
            OrefShadowReport(
                function: function,
                outcome: outcome,
                javascriptDuration: javascriptDuration,
                swiftDuration: swiftDuration
            )
        }
        switch (javascript, swift) {
        case let (.success(expected), .success(actual)):
            do {
                let differences = try comparison.differences(expected, swiftAsRead(actual), encoder: JSONCoding.encoder)
                report = make(differences.isEmpty ? .match : .mismatch)
                report.differences = differences
            } catch {
                report = make(.notCompared)
                report.comparisonError = String(describing: error)
            }
        case let (.failure(javascriptError), .failure(swiftError)):
            report = make(.bothFailed)
            report.javascriptError = String(describing: javascriptError)
            report.swiftError = String(describing: swiftError)
        case let (.failure(javascriptError), .success):
            report = make(.javascriptFailed)
            report.javascriptError = String(describing: javascriptError)
        case let (.success, .failure(swiftError)):
            report = make(.swiftFailed)
            report.swiftError = String(describing: swiftError)
        }
        return report
    }

    // MARK: - Routed

    /// The two round a basal rate with a 5 in the 4th decimal differently, by one 0.001 step.
    static let profileComparison: JSONComparison = {
        // a step, and the doubles' error on top
        let basalStep = JSONComparison.Tolerance.absolute(0.001 + 1E-9)
        return JSONComparison(pathTolerances: ["basalprofile[*].rate": basalStep, "max_daily_basal": basalStep])
    }()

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
        try await route(
            .profile,
            // OpenAPS.makeProfiles: the pump profile without autotune, then the profile with it
            detail: autotune == nil ? "pump" : "autotune",
            comparison: Self.profileComparison,
            input: {
                PrepareProfileInput(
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
                )
            },
            javascript: {
                try await javascript.makeProfile(
                    preferences: preferences,
                    pumpSettings: pumpSettings,
                    bgTargets: bgTargets,
                    basalProfile: basalProfile,
                    isf: isf,
                    carbRatio: carbRatio,
                    tempTargets: tempTargets,
                    model: model,
                    autotune: autotune,
                    freeaps: freeaps,
                    dynamicVariables: dynamicVariables,
                    settings: settings,
                    clock: clock
                )
            },
            swift: { [swift] in
                try await swift.makeProfile(
                    preferences: preferences,
                    pumpSettings: pumpSettings,
                    bgTargets: bgTargets,
                    basalProfile: basalProfile,
                    isf: isf,
                    carbRatio: carbRatio,
                    tempTargets: tempTargets,
                    model: model,
                    autotune: autotune,
                    freeaps: freeaps,
                    dynamicVariables: dynamicVariables,
                    settings: settings,
                    clock: clock
                )
            }
        )
    }

    /// Numbers exactly, times within 1 ms: JavaScript's result, decoded and encoded again by the app, can come
    /// out a millisecond off. The ISO-8601 times (`time`, `iobWithZeroTemp.time`, `lastTemp.timestamp`,
    /// `lastTemp.started_at`) take it as `dateTolerance`, the two in epoch milliseconds by path.
    static let iobComparison: JSONComparison = {
        let millisecond = JSONComparison.Tolerance.absolute(1)
        return JSONComparison(
            tolerance: .absolute(0),
            pathTolerances: ["[*].lastBolusTime": millisecond, "[*].lastTemp.date": millisecond],
            dateTolerance: 0.001
        )
    }()

    func iob(
        profile: Profile,
        pumpHistory: [PumpHistoryEvent],
        autosens: Autosens?,
        clock: Date
    ) async throws -> [IOBEntry] {
        try await route(
            .iob,
            comparison: Self.iobComparison,
            input: { IobInput(pump_history: pumpHistory, profile: profile, clock: clock, autosens: autosens) },
            javascript: {
                try await javascript.iob(profile: profile, pumpHistory: pumpHistory, autosens: autosens, clock: clock)
            },
            swift: { [swift] in
                try await swift.iob(profile: profile, pumpHistory: pumpHistory, autosens: autosens, clock: clock)
            }
        )
    }

    /// Numbers exactly; `lastCarbTime`, a carb entry's time in epoch milliseconds, within 1 ms as the iob times:
    /// the milliseconds a time's encoded date text carries can be one off.
    static let mealComparison = JSONComparison(
        tolerance: .absolute(0),
        pathTolerances: ["lastCarbTime": .absolute(1)]
    )

    func meal(
        profile: Profile,
        pumpHistory: [PumpHistoryEvent],
        basalProfile: [BasalProfileEntry],
        carbs: [CarbsEntry],
        glucose: [OrefGlucoseRecord],
        temporaryCarbs: CarbsEntry?,
        clock: Date
    ) async throws -> RecentCarbs {
        try await route(
            .meal,
            comparison: Self.mealComparison,
            input: {
                MealInput(
                    pump_history: pumpHistory,
                    profile: profile,
                    basal_profile: basalProfile,
                    clock: clock,
                    carbs: carbs,
                    glucose: glucose,
                    temporaryCarbs: temporaryCarbs
                )
            },
            javascript: {
                try await javascript.meal(
                    profile: profile,
                    pumpHistory: pumpHistory,
                    basalProfile: basalProfile,
                    carbs: carbs,
                    glucose: glucose,
                    temporaryCarbs: temporaryCarbs,
                    clock: clock
                )
            },
            swift: { [swift] in
                try await swift.meal(
                    profile: profile,
                    pumpHistory: pumpHistory,
                    basalProfile: basalProfile,
                    carbs: carbs,
                    glucose: glucose,
                    temporaryCarbs: temporaryCarbs,
                    clock: clock
                )
            }
        )
    }

    /// Numbers exactly. Neither engine sets `timestamp`: the caller stamps the result.
    static let autosensComparison = JSONComparison(tolerance: .absolute(0))

    func autosens(
        profile: Profile,
        glucose: [OrefGlucoseRecord],
        pumpHistory: [PumpHistoryEvent],
        basalProfile: [BasalProfileEntry],
        carbs: [CarbsEntry],
        tempTargets: [TempTarget],
        clock: Date
    ) async throws -> Autosens {
        try await route(
            .autosens,
            comparison: Self.autosensComparison,
            input: {
                AutosensInput(
                    glucose: glucose,
                    pump_history: pumpHistory,
                    basal_profile: basalProfile,
                    profile: profile,
                    carbs: carbs,
                    temp_targets: tempTargets,
                    clock: clock
                )
            },
            javascript: {
                try await javascript.autosens(
                    profile: profile,
                    glucose: glucose,
                    pumpHistory: pumpHistory,
                    basalProfile: basalProfile,
                    carbs: carbs,
                    tempTargets: tempTargets,
                    clock: clock
                )
            },
            swift: { [swift] in
                try await swift.autosens(
                    profile: profile,
                    glucose: glucose,
                    pumpHistory: pumpHistory,
                    basalProfile: basalProfile,
                    carbs: carbs,
                    tempTargets: tempTargets,
                    clock: clock
                )
            }
        )
    }

    /// Numbers and texts exactly; dates (`created_at`, `dynamicVariables.date`) within the default 2 ms, as a
    /// JSON round trip of JavaScript's answer can move one. Swift's basal rates are compared as the app reads
    /// them from JSON (`autoISFAsRead`), as JavaScript's are.
    static let autoISFComparison = JSONComparison(tolerance: .absolute(0))

    /// The profile with its basal rates as the app reads them from JSON: `BasalProfileEntry` reads a rate
    /// through a `Double`, so JavaScript's `1.005` is held as `1.0049999999999997952`. Both pass the basal
    /// schedule through unchanged.
    static func autoISFAsRead(_ profile: Profile) throws -> Profile {
        var profile = profile
        profile.basalProfile = try JSONCoding.decoder.decode(
            [BasalProfileEntry].self,
            from: JSONCoding.encoder.encode(profile.basalProfile)
        )
        return profile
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
        try await route(
            .autoISF,
            comparison: Self.autoISFComparison,
            swiftAsRead: { try Self.autoISFAsRead($0) },
            input: {
                AutoIsfInput(
                    glucose: glucose,
                    glucose_fast: glucoseFast,
                    iob: iob,
                    profile: profile,
                    autosens: autosens,
                    pump_history: pumpHistory,
                    clock: clock
                )
            },
            javascript: {
                try await javascript.autosISF(
                    profile: profile,
                    glucose: glucose,
                    glucoseFast: glucoseFast,
                    iob: iob,
                    autosens: autosens,
                    pumpHistory: pumpHistory,
                    clock: clock
                )
            },
            swift: { [swift] in
                try await swift.autosISF(
                    profile: profile,
                    glucose: glucose,
                    glucoseFast: glucoseFast,
                    iob: iob,
                    autosens: autosens,
                    pumpHistory: pumpHistory,
                    clock: clock
                )
            }
        )
    }

    /// Numbers, texts and every prediction exactly; `deliverAt`, the clock's millisecond in both, within 1 ms
    /// (`dateTolerance`), as the other stages' times: a JSON round trip of JavaScript's answer can move it.
    /// Neither engine sets `timestamp`: the caller stamps the result. Swift's answer holds what the app reads
    /// from JavaScript's JSON (the same `Decimal` digits, whole numbers, nil for a number that is missing or
    /// null), and is compared as it is. `reservoir`, which the stage only hands back, may differ by a rounding
    /// step: on a device the web view receives the app's numbers as Foundation objects, and a number with more
    /// digits than a `Double` holds can arrive one step off the value its text reads as.
    static let determineBasalComparison = JSONComparison(
        tolerance: .absolute(0),
        pathTolerances: ["reservoir": .absolute(1E-9)],
        dateTolerance: 0.001
    )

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
    ) async throws -> Suggestion {
        try await route(
            .determineBasal,
            comparison: Self.determineBasalComparison,
            input: {
                DetermineBasalInput(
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
                )
            },
            javascript: {
                try await javascript.determineBasal(
                    profile: profile,
                    glucose: glucose,
                    pumpHistory: pumpHistory,
                    currentTemp: currentTemp,
                    iob: iob,
                    autosens: autosens,
                    meal: meal,
                    microBolusAllowed: microBolusAllowed,
                    reservoir: reservoir,
                    clock: clock
                )
            },
            swift: { [swift] in
                try await swift.determineBasal(
                    profile: profile,
                    glucose: glucose,
                    pumpHistory: pumpHistory,
                    currentTemp: currentTemp,
                    iob: iob,
                    autosens: autosens,
                    meal: meal,
                    microBolusAllowed: microBolusAllowed,
                    reservoir: reservoir,
                    clock: clock
                )
            }
        )
    }

    /// Numbers, texts and flags exactly; dates (`created_at`, `dynamicVariables.date`) within the default 2 ms, as
    /// a JSON round trip of JavaScript's answer can move one. Swift's answer holds what the app reads from
    /// JavaScript's JSON: each tuned basal rate is the `Decimal` of its `Double`, as `BasalProfileEntry` reads it,
    /// and the untuned fields come as they read back from JavaScript; it is compared as it is.
    ///
    /// The current time decides the insulin of each carb ratio period, and only that: a pump record later than it
    /// is left out, a running temp basal ends a minute past it and, with `suspend_zeros_iob`, a running suspension
    /// at it. Swift is given the instant taken just before JavaScript is called; JavaScript reads its own clock
    /// later, after categorising the readings. A pump record stamped between the two, or a 0.05 U step of the
    /// running temp basal that the later end adds, removes or moves across a period's end, changes that period's
    /// insulin and can make `carb_ratio` a mismatch that is no error.
    static let autotuneComparison = JSONComparison(tolerance: .absolute(0))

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
        // the instant Swift tunes at, taken before JavaScript reads its own
        let now = Date()
        return try await route(
            .autotune,
            comparison: Self.autotuneComparison,
            autotuneNow: now,
            input: {
                AutotuneInput(
                    pump_history: pumpHistory,
                    profile: profile,
                    glucose: glucose,
                    pump_profile: pumpProfile,
                    carbs: carbs,
                    categorize_uam_as_basal: categorizeUamAsBasal,
                    tune_insulin_curve: tuneInsulinCurve,
                    previous_autotune_result: previousAutotuneResult
                )
            },
            javascript: {
                try await javascript.autotune(
                    profile: profile,
                    pumpProfile: pumpProfile,
                    pumpHistory: pumpHistory,
                    glucose: glucose,
                    carbs: carbs,
                    categorizeUamAsBasal: categorizeUamAsBasal,
                    tuneInsulinCurve: tuneInsulinCurve,
                    previousAutotuneResult: previousAutotuneResult
                )
            },
            swift: { [swift] in
                guard let timed = swift as? any OrefAutotuneAtTime else {
                    return try await swift.autotune(
                        profile: profile,
                        pumpProfile: pumpProfile,
                        pumpHistory: pumpHistory,
                        glucose: glucose,
                        carbs: carbs,
                        categorizeUamAsBasal: categorizeUamAsBasal,
                        tuneInsulinCurve: tuneInsulinCurve,
                        previousAutotuneResult: previousAutotuneResult
                    )
                }
                return try await timed.autotune(
                    profile: profile,
                    pumpProfile: pumpProfile,
                    pumpHistory: pumpHistory,
                    glucose: glucose,
                    carbs: carbs,
                    categorizeUamAsBasal: categorizeUamAsBasal,
                    tuneInsulinCurve: tuneInsulinCurve,
                    previousAutotuneResult: previousAutotuneResult,
                    now: now
                )
            }
        )
    }

    // MARK: - JavaScript only

    func middleware(
        middlewareFunction: String,
        glucose: [OrefGlucoseRecord],
        currentTemp: TempBasal,
        iob: [IOBEntry],
        profile: Profile,
        autosens: Autosens?,
        meal: RecentCarbs,
        microBolusAllowed: Bool,
        reservoir: Decimal,
        clock: Date
    ) async throws -> Profile {
        try await javascript.middleware(
            middlewareFunction: middlewareFunction,
            glucose: glucose,
            currentTemp: currentTemp,
            iob: iob,
            profile: profile,
            autosens: autosens,
            meal: meal,
            microBolusAllowed: microBolusAllowed,
            reservoir: reservoir,
            clock: clock
        )
    }
}
