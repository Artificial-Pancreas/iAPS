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

    var defaultsKey: String { "oref.implementation.\(rawValue)" }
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
        /// a disagreement that is gone when Swift runs again at the instant the JavaScript call returned
        case clockBoundary
        /// the results could not be compared
        case notCompared
    }

    static let maxLoggedDifferences = 20

    let function: OrefFunction
    /// which of the function's calls it was, e.g. `pump` / `autotune` for the profile
    var detail: String?
    let outcome: Outcome
    /// javascript ≠ swift; of the first Swift run
    var differences: [JSONDifference] = []
    var javascriptError: String?
    /// of the first Swift run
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
             .clockBoundary,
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
/// A call not served by JavaScript alone is logged, by function and implementation.
final class OrefEngineRouter: OrefEngine {
    typealias Reporter = @Sendable(OrefShadowReport) -> Void
    /// Takes the line of a call that Swift alone serves: `oref profile [pump]: swift`.
    typealias RouteLog = @Sendable(String) -> Void

    private let javascript: any OrefEngine
    private let swift: any OrefEngine
    private let defaults: Defaults
    private let reporter: Reporter
    private let routeLog: RouteLog

    /// `UserDefaults` is thread-safe, but not marked `Sendable`
    private struct Defaults: @unchecked Sendable {
        let store: UserDefaults
    }

    init(
        javascript: any OrefEngine = WebKitOrefEngine(),
        swift: any OrefEngine = SwiftOrefEngine(),
        defaults: UserDefaults = .standard,
        reporter: @escaping Reporter = { $0.log() },
        routeLog: @escaping RouteLog = { debug(.openAPS, $0) }
    ) {
        self.javascript = javascript
        self.swift = swift
        self.defaults = Defaults(store: defaults)
        self.reporter = reporter
        self.routeLog = routeLog
    }

    func implementation(for function: OrefFunction) -> OrefImplementation {
        defaults.store.string(forKey: function.defaultsKey).flatMap(OrefImplementation.init(rawValue:)) ?? .javascript
    }

    // MARK: - Routing

    /// - Parameter swift: called with `clock`, and in a shadow run possibly once more with the instant the
    ///   JavaScript call returned
    private func route<Output: Encodable & Sendable>(
        _ function: OrefFunction,
        detail: String? = nil,
        clock: Date,
        comparison: JSONComparison = JSONComparison(),
        javascript: () async throws -> Output,
        swift: @escaping @Sendable(_ clock: Date) async throws -> Output
    ) async throws -> Output {
        switch implementation(for: function) {
        case .javascript:
            return try await javascript()
        case .swift:
            routeLog("oref \(function.rawValue)\(detail.map { " [\($0)]" } ?? ""): swift")
            return try await swift(clock)
        case .both:
            let start = ContinuousClock.now
            let result: Result<Output, any Error>
            do {
                result = try await .success(javascript())
            } catch {
                result = .failure(error)
            }
            let duration = ContinuousClock.now - start
            // taken here, not in the shadow task: that may start much later
            let javascriptReturned = Date.now
            let reporter = reporter
            Task.detached(priority: .utility) {
                var report = await Self.shadow(
                    function,
                    clock: clock,
                    javascriptReturned: javascriptReturned,
                    comparison: comparison,
                    javascript: result,
                    javascriptDuration: duration,
                    swift: swift
                )
                report.detail = detail
                reporter(report)
            }
            return try result.get()
        }
    }

    private static func shadow<Output: Encodable>(
        _ function: OrefFunction,
        clock: Date,
        javascriptReturned: Date,
        comparison: JSONComparison,
        javascript: Result<Output, any Error>,
        javascriptDuration: Duration,
        swift: (_ clock: Date) async throws -> Output
    ) async -> OrefShadowReport {
        func run(_ clock: Date) async -> Result<Output, any Error> {
            do {
                return try await .success(swift(clock))
            } catch {
                return .failure(error)
            }
        }

        let start = ContinuousClock.now
        let first = await run(clock)
        let swiftDuration = ContinuousClock.now - start

        var report = compare(
            function,
            comparison: comparison,
            javascript: javascript,
            javascriptDuration: javascriptDuration,
            swift: first,
            swiftDuration: swiftDuration
        )
        switch report.outcome {
        case .javascriptFailed,
             .mismatch,
             .swiftFailed:
            // JavaScript reads the time when it runs, not `clock`: its latest possible time is its return
            let second = await compare(
                function,
                comparison: comparison,
                javascript: javascript,
                javascriptDuration: javascriptDuration,
                swift: run(javascriptReturned),
                swiftDuration: swiftDuration
            )
            if second.outcome == .match || second.outcome == .bothFailed {
                report = OrefShadowReport(
                    function: function,
                    outcome: .clockBoundary,
                    differences: report.differences,
                    javascriptError: report.javascriptError,
                    swiftError: report.swiftError,
                    javascriptDuration: javascriptDuration,
                    swiftDuration: swiftDuration
                )
            }
        case .bothFailed,
             .clockBoundary,
             .match,
             .notCompared:
            break
        }
        return report
    }

    private static func compare<Output: Encodable>(
        _ function: OrefFunction,
        comparison: JSONComparison,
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
                let differences = try comparison.differences(expected, actual, encoder: JSONCoding.encoder)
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
            clock: clock,
            comparison: Self.profileComparison,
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
            swift: { [swift] clock in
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

    // MARK: - JavaScript only

    func iob(
        profile: Profile,
        pumpHistory: [PumpHistoryEvent],
        autosens: Autosens?,
        clock: Date
    ) async throws -> [IOBEntry] {
        try await javascript.iob(profile: profile, pumpHistory: pumpHistory, autosens: autosens, clock: clock)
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
        try await javascript.meal(
            profile: profile,
            pumpHistory: pumpHistory,
            basalProfile: basalProfile,
            carbs: carbs,
            glucose: glucose,
            temporaryCarbs: temporaryCarbs,
            clock: clock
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
    }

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
        try await javascript.autosens(
            profile: profile,
            glucose: glucose,
            pumpHistory: pumpHistory,
            basalProfile: basalProfile,
            carbs: carbs,
            tempTargets: tempTargets,
            clock: clock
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
        try await javascript.autosISF(
            profile: profile,
            glucose: glucose,
            glucoseFast: glucoseFast,
            iob: iob,
            autosens: autosens,
            pumpHistory: pumpHistory,
            clock: clock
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
