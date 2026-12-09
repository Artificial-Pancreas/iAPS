#if canImport(JavaScriptCore)
    import Foundation
    import JavaScriptCore
    import OrefModels
    import OrefIAPS
    import Testing

    extension JavaScriptOracle {
        enum MealOutcome {
            /// what the app decodes, and the bundle's JSON text
            case recentCarbs(RecentCarbs, text: String)
            /// the bundle reported `script_error`
            case scriptError(String)
            /// the bundle returned something the app cannot decode as `RecentCarbs`
            case undecodable(String, text: String)

            var recentCarbs: RecentCarbs? {
                if case let .recentCarbs(recentCarbs, _) = self { return recentCarbs }
                return nil
            }

            var text: String? {
                switch self {
                case let .recentCarbs(_, text),
                     let .undecodable(_, text):
                    text
                case .scriptError:
                    nil
                }
            }
        }

        /// What the app makes of the bundle's `meal` answer, with the clock pinned to the case's clock.
        func meal(for input: MealCase) throws -> MealOutcome {
            let text = try invoke(function: "meal", input: input.javaScriptInput(), now: input.clock)
            let data = Data(text.utf8)
            struct ScriptError: Decodable { let script_error: String }
            if let error = try? OracleJSON.decoder.decode(ScriptError.self, from: data) {
                return .scriptError(error.script_error)
            }
            do {
                return try .recentCarbs(OracleJSON.decoder.decode(RecentCarbs.self, from: data), text: text)
            } catch {
                return .undecodable("\(error)", text: text)
            }
        }

        /// How `IAPSAlgorithm.meal` in `timeZone` and the bundle's answer differ under `comparison`; nil when
        /// they give the same JSON, or both fail (a script error, or an answer the app cannot decode). The
        /// process must be in `timeZone` (`withLocalTimeZone`).
        func mealMismatch(_ input: MealCase, timeZone: TimeZone, comparison: JSONComparison) throws -> String? {
            let swift = Result { try input.swiftMeal(timeZone: timeZone) }
            switch (try meal(for: input), swift) {
            case let (.recentCarbs(_, text), .success(result)):
                let different = try comparison.differences(OracleJSON.encoder.encode(result), Data(text.utf8))
                if different.isEmpty { return nil }
                let shown = different.prefix(8).map(\.description).joined(separator: "; ")
                return "\(different.count) value(s) differ, swift ≠ js: \(shown)"
            case (.scriptError, .failure),
                 (.undecodable, .failure):
                return nil
            case let (.scriptError(reason), .success):
                return "JavaScript fails (\(reason)) but Swift gave a result"
            case let (.undecodable(reason, _), .success):
                return "the app cannot decode the JavaScript result (\(reason)) but Swift gave one"
            case let (.recentCarbs, .failure(error)):
                return "JavaScript gave a result but Swift throws: \(error)"
            }
        }
    }

    /// Records an issue unless `IAPSAlgorithm.meal` and the shipped JavaScript, run in `zone`, give the same JSON
    /// exactly, or both fail.
    func expectMealMatchesJavaScript(_ input: MealCase, zone: String = "UTC", sourceLocation: SourceLocation = #_sourceLocation) {
        do {
            let timeZone = try #require(TimeZone(identifier: zone))
            let mismatch = try JavaScriptOracle.withLocalTimeZone(zone) {
                try $0.mealMismatch(input, timeZone: timeZone, comparison: MealOracleTests.exact)
            }
            if let mismatch {
                Issue.record("\(mismatch)", sourceLocation: sourceLocation)
            }
        } catch {
            Issue.record("the JavaScript oracle failed: \(error)", sourceLocation: sourceLocation)
        }
    }
#endif
