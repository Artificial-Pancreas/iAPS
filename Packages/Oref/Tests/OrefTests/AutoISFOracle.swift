#if canImport(JavaScriptCore)
    import Foundation
    import JavaScriptCore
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
                case .weakened,
                     .limitedByMin,
                     .limitedByMax: true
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
