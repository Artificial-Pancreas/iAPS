#if canImport(JavaScriptCore)
    import Foundation
    import JavaScriptCore
    import OrefIAPS
    import OrefModels
    import Testing

    extension JavaScriptOracle {
        enum IOBOutcome {
            /// what the app decodes, and the bundle's JSON text
            case entries([IOBEntry], text: String)
            /// the bundle reported `script_error`
            case scriptError(String)
            /// the bundle returned something the app cannot decode as `[IOBEntry]`
            case undecodable(String, text: String)
        }

        /// What the app makes of the bundle's `iob` answer, with the clock pinned to the case's clock.
        func iob(for input: IOBCase) throws -> IOBOutcome {
            let text = try invoke(function: "iob", input: input.javaScriptInput(), now: input.clock)
            let data = Data(text.utf8)
            struct ScriptError: Decodable { let script_error: String }
            if let error = try? OracleJSON.decoder.decode(ScriptError.self, from: data) {
                return .scriptError(error.script_error)
            }
            do {
                return try .entries(OracleJSON.decoder.decode([IOBEntry].self, from: data), text: text)
            } catch {
                return .undecodable("\(error)", text: text)
            }
        }
    }

    /// Records an issue unless `IAPSAlgorithm.iob` and the shipped JavaScript, run in `zone`, give the same JSON
    /// under `comparison`, or both fail. Parked: its first caller comes with the port of `Oref0.iob`.
    func expectIOBMatchesJavaScript(
        _ input: IOBCase,
        zone: String,
        comparison: JSONComparison = JSONComparison(),
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        do {
            let timeZone = try #require(TimeZone(identifier: zone))
            let javaScript = try JavaScriptOracle.withLocalTimeZone(zone) { try $0.iob(for: input) }
            let swift = Result { try input.swiftIOB(timeZone: timeZone) }
            switch (javaScript, swift) {
            case let (.entries(_, text), .success(entries)):
                let different = try comparison.differences(OracleJSON.encoder.encode(entries), Data(text.utf8))
                if !different.isEmpty {
                    let shown = different.prefix(8).map(\.description).joined(separator: "; ")
                    Issue.record(
                        "\(different.count) value(s) differ, swift ≠ js: \(shown)",
                        sourceLocation: sourceLocation
                    )
                }
            case (.scriptError, .failure):
                break
            case let (.scriptError(reason), .success):
                Issue.record("JavaScript fails (\(reason)) but Swift gave a result", sourceLocation: sourceLocation)
            case let (.undecodable(reason, _), _):
                Issue.record("the app cannot decode the JavaScript result: \(reason)", sourceLocation: sourceLocation)
            case let (.entries, .failure(error)):
                Issue.record("JavaScript gave a result but Swift throws: \(error)", sourceLocation: sourceLocation)
            }
        } catch {
            Issue.record("the JavaScript oracle failed: \(error)", sourceLocation: sourceLocation)
        }
    }
#endif
