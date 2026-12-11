#if canImport(JavaScriptCore)
    import Foundation
    import JavaScriptCore
    import OrefCore
    @testable import OrefIAPS
    import OrefModels

    extension JavaScriptOracle {
        enum DetermineBasalOutcome {
            /// what the app decodes, and the bundle's JSON text
            case suggestion(Suggestion, text: String)
            /// the bundle reported `script_error`
            case scriptError(String)
            /// the bundle returned something the app cannot decode as `Suggestion`
            case undecodable(String, text: String)

            var suggestion: Suggestion? {
                if case let .suggestion(suggestion, _) = self { return suggestion }
                return nil
            }
        }

        /// What the app makes of the bundle's `determine_basal` answer, with the clock pinned to the case's clock.
        func determineBasal(for input: DetermineBasalCase) throws -> DetermineBasalOutcome {
            let text = try invoke(function: "determine_basal", input: input.javaScriptInput(), now: input.clock)
            let data = Data(text.utf8)
            struct ScriptError: Decodable { let script_error: String }
            if let error = try? OracleJSON.decoder.decode(ScriptError.self, from: data) {
                return .scriptError(error.script_error)
            }
            do {
                return try .suggestion(OracleJSON.decoder.decode(Suggestion.self, from: data), text: text)
            } catch {
                return .undecodable("\(error)", text: text)
            }
        }

        /// `determineBasal(for:)`, and every line the bundle wrote to the log in the run.
        func determineBasalWithLog(for input: DetermineBasalCase) throws -> (DetermineBasalOutcome, DetermineBasalRunLog) {
            context.evaluateScript("""
            globalThis.__lines = [];
            globalThis._consoleLog = function (args) { __lines.push(args.map(String).join(' ')); };
            """)
            let outcome = try determineBasal(for: input)
            let lines = try string("JSON.stringify(__lines)")
            context.evaluateScript("globalThis._consoleLog = function () {};")
            return try (outcome, DetermineBasalRunLog(lines: JSONDecoder().decode([String].self, from: Data(lines.utf8))))
        }

        /// Swift against the bundle for one case, nil when they agree:
        /// - the bundle answers with a `Suggestion`: `IAPSAlgorithm.determineBasal` gives the one the app decodes,
        ///   field by field exactly (`deliverAt` too: Swift reads the clock's millisecond back as the app's date
        ///   decoding does), the reason byte for byte, every prediction;
        /// - the bundle fails (script error) or answers what the app cannot decode: Swift throws, of the same
        ///   class;
        /// - wherever the bundle answers: oref0's answer (`Oref0.DetermineBasalResult`) is the bundle's JSON
        ///   number for number exactly (`tick`, NaN as null, `deliverAt` as its text), and the log lines are the
        ///   bundle's, line for line.
        static func determineBasalMismatch(
            _ input: DetermineBasalCase,
            javaScript: DetermineBasalOutcome,
            log: DetermineBasalRunLog,
            timeZone: TimeZone
        ) throws -> String? {
            let swift = Result {
                try IAPSAlgorithm.determineBasalResult(
                    profile: input.profile, glucose: input.glucose, currentTemp: input.currentTemp, iob: input.iob,
                    autosens: input.autosens, meal: input.meal, microBolusAllowed: input.microBolusAllowed,
                    reservoir: input.reservoir, clock: input.clock, timeZone: timeZone, recordsLog: true
                )
            }
            let text: String
            switch (javaScript, swift) {
            case let (.scriptError(reason), .failure(error)):
                return DetermineBasalComparison.isScriptError(error) ? nil
                    : "JavaScript fails (\(reason)) but Swift throws \(error)"
            case let (.scriptError(reason), .success):
                return "JavaScript fails (\(reason)) but Swift answers"
            case let (_, .failure(error)):
                return "JavaScript answers but Swift throws \(error)"
            case let (.undecodable(_, answer), .success(result)):
                text = answer
                if let suggestion = try? IAPSAlgorithm.suggestion(result) {
                    return "the app cannot decode the JavaScript answer but Swift gives \(suggestion.reason)"
                }
            case let (.suggestion(expected, answer), .success(result)):
                text = answer
                do {
                    let actual = try IAPSAlgorithm.suggestion(result)
                    let found = DetermineBasalComparison.suggestionDifferences(actual, expected)
                    if !found.isEmpty {
                        return "\(found.count) difference(s), swift ≠ js: " + found.prefix(6).joined(separator: "; ")
                    }
                } catch {
                    return "JavaScript gives a suggestion but Swift's cannot be held: \(error)"
                }
            }
            guard case let .success(result) = swift else { return nil }
            var found = try DetermineBasalComparison.text.differences(DetermineBasalComparison.json(result), Data(text.utf8))
                .map { "json \($0)" }
            found += DetermineBasalComparison.logDifferences(result.log ?? [], log.lines)
            if found.isEmpty { return nil }
            return "\(found.count) difference(s), swift ≠ js: " + found.prefix(6).joined(separator: "; ")
        }

        /// The profile the bundle's `middleware` gives for the profile the profile stage gave, with `source` as the
        /// middleware function (nil: the app's default one); nil where it fails.
        func middlewareProfile(
            for input: DetermineBasalCase,
            profile: Profile,
            source: String? = nil
        ) throws -> (Profile, text: String)? {
            let source = try source ?? String(contentsOf: Self.defaultMiddlewareURL, encoding: .utf8)
            let middlewareInput = MiddlewareInput(
                middleware_fn: source, glucose: input.glucose, current_temp: input.currentTemp, iob: input.iob,
                profile: profile, autosens: input.autosens, meal: input.meal, microbolus_allowed: input.microBolusAllowed,
                reservoir: input.reservoir, clock: input.clock
            )
            let json = try String(decoding: OracleJSON.encoder.encode(middlewareInput), as: UTF8.self)
            let text = try invoke(function: "middleware", input: json, now: input.clock)
            guard let profile = try? OracleJSON.decoder.decode(Profile.self, from: Data(text.utf8)) else { return nil }
            return (profile, text)
        }

        /// The middleware the app ships (`javascript/middleware/determine_basal.js`), used when the user has none.
        static let defaultMiddlewareURL = bundleURL
            .deletingLastPathComponent() // bundle
            .deletingLastPathComponent() // javascript
            .appendingPathComponent("middleware/determine_basal.js")

        /// The input of `iaps.invoke('middleware', …)` as the app encodes it (`MiddlewareInput`).
        private struct MiddlewareInput: Encodable {
            let middleware_fn: String
            let glucose: [OrefGlucoseRecord]
            let current_temp: TempBasal
            let iob: [IOBEntry]
            let profile: Profile
            let autosens: Autosens?
            let meal: RecentCarbs
            let microbolus_allowed: Bool
            let reservoir: Decimal
            let clock: Date
        }
    }

    /// What one run of the stage wrote to the log: every line, and the decisions they show.
    struct DetermineBasalRunLog: Equatable {
        /// A decision, and the start of the line (`contains`: a part of it) that shows it.
        enum Decision: String, CaseIterable {
            // the wrapper
            case overrideFactor = "Override active ("
            case overrideTarget = "Override Active, new glucose target: "
            case overrideMaxIOB = "Override Active, new maxIOB: "
            case overrideSMBMinutes = "SMB Max Minutes - setting overriden"
            case overrideUAMMinutes = "UAM Max Minutes - setting overriden"
            case smbsOffByOverride = "SMBs disabled by Override"
            case halfBasalTarget = "Temp Target active, half_basal_exercise_target: "
            case dynamicStarted = "Starting dynamic ISF layer."
            case dynamicOffForExercise = "Dynamic ISF disabled due to a high temp target/exercise."
            case dynamicOffForAutosensSettings = "Dynamic ISF disabled due to current autosens settings"
            case dynamicOffForTDD = "Dynamic ISF disabled. Not enough TDD data."
            case dynamicLogarithmic = "Dynamic ISF enabled. Dynamic Ratio (Logarithmic formula): "
            case dynamicSigmoid = "Dynamic ISF enabled. Dynamic Ratio (Sigmoid function): "
            case dynamicLimitedByMax = ", Dynamic ISF limited by autosens_max setting"
            case dynamicLimitedByMin = ", Dynamic ISF limited by autosens_min setting"
            case dynamicCR = ". Dynamic CR enabled"
            case autoISFRatio = "Auto ISF ratio: "
            case autoCR = "Auto CR ratio: "
            case smbsOffByAutoISF = "SMBs disabled by Auto ISF layer"
            case basalSetByB30 = "Basal Rate set by middleware or B30"
            // determine-basal: sensitivity and targets
            case tempTargetRatio = "Sensitivity ratio set to "
            case autosensRatio = "Autosens ratio: "
            case targetAdjusted = "target_bg from "
            case targetUnchanged = "target_bg unchanged: "
            case noisyTarget = "Raising target_bg for noisy / raw CGM data"
            case iobArrayProblem = "Problem with iobArray."
            case carbImpactLimited = "Limiting carb impact from"
            // SMB enabling
            case smbOffNotAllowed = "SMB disabled (!microBolusAllowed)"
            case smbOffHighTempTarget = "SMB disabled due to high temptarget of"
            case smbAlways = "SMB enabled due to enableSMB_always"
            case smbWithCOB = "SMB enabled for COB of"
            case smbAfterCarbs = "SMB enabled for 6h after carb entry"
            case smbWithTempTarget = "SMB enabled for temptarget of"
            case smbHighBG = "High BG detected. Enabling SMB."
            case smbOffNoCondition = "SMB disabled (no enableSMB preferences active or no condition satisfied)"
            case smbOffMinGuard = "- disabling SMB"
            // SMB sizing
            case smbMaxUAMMinutes = "profile.maxUAMSMBBasalMinutes:"
            case smbMaxMinutes = "profile.maxSMBBasalMinutes:"
            case smbRatio = "SMB Ratio: "

            /// Matched anywhere in a line rather than at its start.
            var isPart: Bool {
                switch self {
                case .smbOffMinGuard: true
                default: false
                }
            }
        }

        var lines: [String]

        var decisions: Set<Decision> {
            var found: Set<Decision> = []
            for line in lines {
                for decision in Decision.allCases {
                    if decision.isPart ? line.contains(decision.rawValue) : line.hasPrefix(decision.rawValue) {
                        found.insert(decision)
                    }
                }
            }
            return found
        }
    }
#endif
