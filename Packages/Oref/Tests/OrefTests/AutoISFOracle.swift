#if canImport(JavaScriptCore)
    import Foundation
    import JavaScriptCore
    @testable import OrefCore
    @testable import OrefIAPS
    import OrefModels

    extension JavaScriptOracle {
        enum AutoISFOutcome {
            /// what the app decodes, and the bundle's JSON text
            case profile(Profile, text: String)
            /// the bundle reported `script_error`
            case scriptError(String)
            /// the bundle returned something the app cannot decode as `Profile`
            case undecodable(String, text: String)

            var profile: Profile? {
                if case let .profile(profile, _) = self { return profile }
                return nil
            }
        }

        /// What the app makes of the bundle's `autoisf` answer, with the clock pinned to the case's clock.
        func autoISF(for input: AutoISFCase) throws -> AutoISFOutcome {
            let text = try invoke(function: "autoisf", input: input.javaScriptInput(), now: input.clock)
            let data = Data(text.utf8)
            struct ScriptError: Decodable { let script_error: String }
            if let error = try? OracleJSON.decoder.decode(ScriptError.self, from: data) {
                return .scriptError(error.script_error)
            }
            do {
                return try .profile(OracleJSON.decoder.decode(Profile.self, from: data), text: text)
            } catch {
                return .undecodable("\(error)", text: text)
            }
        }

        /// How `IAPSAlgorithm.autoISF` and the bundle's answer differ; nil when both fail (a script error or an
        /// answer the app cannot decode), or both give the same profile and the same decisions.
        ///
        /// The same profile: the app's decoding of the bundle's answer equals Swift's profile field by field,
        /// exactly; the bundle's JSON equals Swift's encoded profile number by number, exactly (the keys
        /// `OrefSettings` has no place for left out). The same decisions: the decisions the bundle's log shows
        /// are those the core took; the glucose status line, the glucose level's ratio and the final factor are
        /// written alike.
        func autoISFMismatch(_ input: AutoISFCase, javaScript: AutoISFOutcome, log: AutoISFRunLog) throws -> String? {
            let swift = Result { try input.swiftProfile() }
            switch (javaScript, swift) {
            case let (.profile(expected, text), .success(actual)):
                let actualAsDecoded = try OracleJSON.decoder.decode(Profile.self, from: OracleJSON.encoder.encode(actual))
                var found = AutoISFComparison.profileDifferences(actual, expected, asDecoded: actualAsDecoded)
                found += try AutoISFComparison.text.differences(OracleJSON.encoder.encode(actual), Data(text.utf8))
                    .map { "json \($0)" }
                found += input.logDifferences(log)
                if found.isEmpty { return nil }
                return "\(found.count) difference(s), swift ≠ js: " + found.prefix(8).joined(separator: "; ")
            case (.scriptError, .failure),
                 (.undecodable, .failure):
                return nil
            case let (.scriptError(reason), .success):
                return "JavaScript fails (\(reason)) but Swift gave a profile"
            case let (.undecodable(reason, _), .success):
                return "the app cannot decode the JavaScript result (\(reason)) but Swift gave a profile"
            case let (.profile, .failure(error)):
                return "JavaScript gave a profile but Swift throws: \(error)"
            }
        }

        /// `autoISF(for:)`, and every line the bundle wrote to the log in the run.
        func autoISFWithLog(for input: AutoISFCase) throws -> (AutoISFOutcome, AutoISFRunLog) {
            context.evaluateScript("""
            globalThis.__lines = [];
            globalThis._consoleLog = function (args) { __lines.push(args.map(String).join(' ')); };
            """)
            let outcome = try autoISF(for: input)
            let lines = try string("JSON.stringify(__lines)")
            context.evaluateScript("globalThis._consoleLog = function () {};")
            return try (outcome, AutoISFRunLog(lines: JSONDecoder().decode([String].self, from: Data(lines.utf8))))
        }
    }

    /// How Swift's answer is compared with the bundle's.
    enum AutoISFComparison {
        /// The bundle's JSON against Swift's, numbers exactly; the keys of an override's Auto ISF settings the
        /// stage copies into `iaps` that `OrefSettings` has no place for are left out.
        static let text = JSONComparison(
            tolerance: .absolute(0),
            ignoredPaths: [
                "iaps.iTime_target", "iaps.ketoProtect", "iaps.variableKetoProtect", "iaps.ketoProtectBasalPercent",
                "iaps.ketoProtectAbsolut", "iaps.ketoProtectBasalAbsolut"
            ],
            dateTolerance: 0
        )

        /// Paths, with both values, at which Swift's profile and the app's decoding of the bundle's differ:
        /// every leaf exactly (`==`), but a `Decimal` against `asDecoded`'s.
        ///
        /// `asDecoded` is the app's decoding of Swift's own JSON. A model can read a `Decimal` through a
        /// `Double` (`BasalProfileEntry.rate`: `1.005` becomes `1.0049999999999997952`), so for a `Decimal` the
        /// app's reading of the same digits is compared; the JSON comparison (`text`) sees the digits
        /// themselves.
        static func profileDifferences(_ lhs: Any, _ rhs: Any, asDecoded: Any, path: String = "") -> [String] {
            func leaf(_ equal: Bool) -> [String] {
                equal ? [] : ["\(path.isEmpty ? "value" : path): swift \(lhs) ≠ js \(rhs)"]
            }
            switch (lhs, rhs) {
            case let (l as Double, r as Double): return leaf(l == r || l.isNaN && r.isNaN)
            case let (l as Decimal, r as Decimal): return leaf(l == r || (asDecoded as? Decimal) == r)
            case let (l as Bool, r as Bool): return leaf(l == r)
            case let (l as Int, r as Int): return leaf(l == r)
            case let (l as String, r as String): return leaf(l == r)
            case let (l as Date, r as Date): return leaf(l == r)
            default: break
            }
            let left = Mirror(reflecting: lhs)
            let right = Mirror(reflecting: rhs)
            let decoded = Mirror(reflecting: asDecoded)
            guard left.displayStyle == right.displayStyle, left.children.count == right.children.count,
                  decoded.children.count == left.children.count
            else {
                return leaf(false)
            }
            let children = zip(zip(left.children, right.children), decoded.children).map { ($0.0, $0.1, $1) }
            switch left.displayStyle {
            case .optional:
                guard let (l, r, d) = children.first else { return [] }
                return profileDifferences(l.value, r.value, asDecoded: d.value, path: path)
            case .collection:
                return children.enumerated().flatMap { index, child in
                    profileDifferences(child.0.value, child.1.value, asDecoded: child.2.value, path: "\(path)[\(index)]")
                }
            case .struct:
                return children.flatMap { l, r, d in
                    let label = l.label ?? "?"
                    return profileDifferences(
                        l.value,
                        r.value,
                        asDecoded: d.value,
                        path: path.isEmpty ? label : "\(path).\(label)"
                    )
                }
            case .enum where left.children.isEmpty:
                return leaf(String(describing: lhs) == String(describing: rhs))
            default:
                return ["\(path): the comparison does not know \(type(of: lhs))"]
            }
        }
    }

    extension AutoISFCase {
        /// What the core decides for this input, nil where the stage stops before it (Auto ISF off) or the
        /// core throws.
        func swiftCoreResult() -> Oref0.AutoISFResult? {
            var merged = profile
            if mergesOverride {
                merged.iaps = IAPSAlgorithm.mergedAutoISFSettings(merged.iaps, merged.dynamicVariables.autoISFoverrides)
            }
            guard merged.iaps.autoisf else { return nil }
            let inputs = IAPSAlgorithm.autoISFInputs(
                profile: merged, glucose: glucose, glucoseFast: glucoseFast, iob: iob, autosens: autosens,
                pumpHistory: pumpHistory, clock: clock
            )
            return try? Oref0.autoISF(inputs)
        }

        /// The decisions, as the bundle's log shows them, of Swift's run.
        func swiftDecisions() -> Set<AutoISFRunLog.Decision> {
            guard isEnabled else { return [.disabled] }
            guard case let .ran(run) = swiftCoreResult() else { return [] }
            let names = Set(run.decisions.map { String(describing: $0) })
            return Set(AutoISFRunLog.Decision.allCases.filter { names.contains(String(describing: $0)) })
        }

        /// Where the bundle's log and Swift's run differ: the decisions, the glucose status line, the glucose
        /// level's ratio (`BG_ISF adaptation: …`) and the final factor (`final ISF factor …`).
        func logDifferences(_ log: AutoISFRunLog) -> [String] {
            var found: [String] = []
            let decisions = swiftDecisions()
            if decisions != log.decisions {
                found.append(
                    "decisions: swift only \(decisions.subtracting(log.decisions)), js only \(log.decisions.subtracting(decisions))"
                )
            }
            var statusLine: String?
            var bgLine: String?
            var finalFactor: String?
            if case let .ran(run) = swiftCoreResult() {
                statusLine = AutoISFLog.glucoseStatusLine(run.glucoseStatus)
                bgLine = "BG_ISF adaptation: " + run.bg.javaScriptText
                finalFactor = run.final?.javaScriptText
            }
            if statusLine != log.glucoseStatus {
                found.append("glucose status: swift \(statusLine ?? "none") ≠ js \(log.glucoseStatus ?? "none")")
            }
            let jsBGLine = log.lines.first { $0.hasPrefix("BG_ISF adaptation: ") }
            if bgLine != jsBGLine {
                found.append("\(bgLine ?? "no BG_ISF line") ≠ js \(jsBGLine ?? "none")")
            }
            if finalFactor != log.finalFactor {
                found.append("final ISF factor: swift \(finalFactor ?? "none") ≠ js \(log.finalFactor ?? "none")")
            }
            return found
        }
    }

    /// What one run of the stage wrote to the log: every line, and the decisions they show.
    struct AutoISFRunLog: Equatable {
        /// A decision, and the start of the line (`contains`: a part of it) that shows it.
        enum Decision: String, CaseIterable {
            case disabled = "Auto ISF Disabled (by override or middleware)"
            case started = "Starting Auto ISF."
            case accelerationOff = "AutoISF BG acceleration adaption disabled in Preferences"
            case fitPredictsMax = "Parabolic fit: predicts a max"
            case fitPredictsMin = "Parabolic fit: predicts a min"
            case fitSawMax = "Parabolic fit: saw max"
            case fitSawMin = "Parabolic fit: saw min"
            case brake = "Parabolic fit: predicts BG below target soon"
            case accelerationBypassed = "Parabolic fit: acce_ISF bypassed"
            case accelerationApplied = "Parabolic fit, acce-ISF:"
            case lowBGLifted = "BG-ISF adaptation lifted to"
            case lowBGMinimal = "liftISF: "
            case highBG = "BG-ISF adaption ratio:"
            case postMealLow = "Post Prandial ISF adaptation bypassed as average glucose"
            case postMealNoRise = "Post Prandial ISF adaptation bypassed as no rise"
            case postMealApplied = "Post Prandial ISF adaptation is"
            case duraShort = "dura_ISF bypassed; BG is only"
            case duraBelowTarget = "dura_ISF bypassed. Avg. glucose"
            case duraApplied = "dura_ISF adaptation is"
            case weakened = "as bg decelerates already"
            case limitedByMin = "limited by autoISF_min"
            case limitedByMax = "limited by autoISF_max"
            case notModified = "autoISF does not modify"
            case smbRatioMinimum = "SMB delivery ratio limited by minimum value"
            case smbRatioMaximum = "SMB delivery ratio limited by maximum value"
            case smbRatioInterpolated = "SMB delivery ratio set to interpolated value"
            case b30 = "B30 is running."
            case smbsOffByThreshold = "SMBs disabled (threshold)"
            case smbMinutesLimited = "limiting maxSMBBasalMinutes"
            case uamMinutesLimited = "limiting maxUAMSMBBasalMinutes"
            case iobMissing = "IOB data missing"
            case ended = "End autoISF"

            /// Matched anywhere in a line rather than at its start.
            var isPart: Bool {
                switch self {
                case .limitedByMax,
                     .limitedByMin,
                     .weakened: true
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

        /// The glucose status as the stage writes it (`glucose: …, bg_acceleration: …`), rounded.
        var glucoseStatus: String? {
            lines.first { $0.hasPrefix("glucose: ") }
        }

        /// The ratio before it is rounded (`final ISF factor …`); the last such line.
        var finalFactor: String? {
            lines.last { $0.hasPrefix("final ISF factor ") }.map { String($0.dropFirst("final ISF factor ".count)) }
        }
    }
#endif
