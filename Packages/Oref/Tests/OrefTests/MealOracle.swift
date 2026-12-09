#if canImport(JavaScriptCore)
    import Foundation
    import JavaScriptCore
    import OrefModels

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
    }
#endif
