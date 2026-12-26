#if canImport(JavaScriptCore)
    import Foundation
    import JavaScriptCore
    import OrefIAPS
    import OrefModels
    import Testing

    extension JavaScriptOracle {
        enum AutosensOutcome {
            /// what the app decodes, and the bundle's JSON text
            case autosens(Autosens, text: String)
            /// the bundle reported `script_error`
            case scriptError(String)
            /// the bundle returned something the app cannot decode as `Autosens`
            case undecodable(String, text: String)

            var autosens: Autosens? {
                if case let .autosens(autosens, _) = self { return autosens }
                return nil
            }

            var text: String? {
                switch self {
                case let .autosens(_, text),
                     let .undecodable(_, text):
                    text
                case .scriptError:
                    nil
                }
            }
        }

        /// What the app makes of the bundle's `autosens` answer, with the clock pinned to the case's clock.
        func autosens(for input: AutosensCase) throws -> AutosensOutcome {
            let text = try invoke(function: "autosens", input: input.javaScriptInput(), now: input.clock)
            let data = Data(text.utf8)
            struct ScriptError: Decodable { let script_error: String }
            if let error = try? OracleJSON.decoder.decode(ScriptError.self, from: data) {
                return .scriptError(error.script_error)
            }
            do {
                return try .autosens(OracleJSON.decoder.decode(Autosens.self, from: data), text: text)
            } catch {
                return .undecodable("\(error)", text: text)
            }
        }

        /// `autosens(for:)`, and what each of the bundle's detections wrote to the log, in the order run: the
        /// log is read in the context as it is written (`AutosensRunLog`).
        func autosensWithLog(for input: AutosensCase) throws -> (AutosensOutcome, [AutosensRunLog]) {
            context.evaluateScript(AutosensRunLog.collector)
            let outcome = try autosens(for: input)
            let runs = try string("JSON.stringify(__runs)")
            context.evaluateScript("globalThis._consoleLog = function () {};")
            return try (outcome, JSONDecoder().decode([AutosensRunLog].self, from: Data(runs.utf8)))
        }

        /// How `IAPSAlgorithm.autosens` in `timeZone` and the bundle's answer differ under `comparison`; nil
        /// when they give the same JSON, or both fail (a script error, or an answer the app cannot decode). The
        /// process must be in `timeZone` (`withLocalTimeZone`).
        func autosensMismatch(_ input: AutosensCase, timeZone: TimeZone, comparison: JSONComparison) throws -> String? {
            try autosensMismatch(input, javaScript: autosens(for: input), timeZone: timeZone, comparison: comparison)
        }

        /// `autosensMismatch` against the bundle's answer `javaScript`, already worked out.
        func autosensMismatch(
            _ input: AutosensCase,
            javaScript: AutosensOutcome,
            timeZone: TimeZone,
            comparison: JSONComparison
        ) throws -> String? {
            let swift = Result { try input.swiftAutosens(timeZone: timeZone) }
            switch (javaScript, swift) {
            case let (.autosens(_, text), .success(result)):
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
            case let (.autosens, .failure(error)):
                return "JavaScript gave a result but Swift throws: \(error)"
            }
        }
    }

    /// What one detection of the bundle wrote to the log.
    struct AutosensRunLog: Equatable, Decodable {
        enum Verdict: String, Equatable, Decodable { case sensitive, resistant, normal }

        /// One mark per reading looked at, in order: `+` `-` `=` a deviation counted (`-` for 0 as well),
        /// `x` one left out, `(` carbs and `u(` an unannounced meal starting, `)` ending, `!` a reading without
        /// a valid value, `<n>g` the carbs on board, `<h>h` the hour; then `=` for a zero added every 2 hours.
        var marks: String
        /// Whether carbs of 1 g or more were counted (a mark `<n>g`, n at least 1).
        var countsCarbs: Bool
        /// The deviations the ratio is taken from, before the zeros padding them.
        var deviations: Int
        var zerosAdded: Int
        /// Whether a rewind set the start of the readings looked at.
        var startsAtRewind: Bool
        var verdict: Verdict
        /// Whether the ratio was held at a limit.
        var limited: Bool
        /// The adjusted ISF as written (`NaN`, `Infinity` for what the answer has as `null`).
        var newisf: String

        /// Replaces the bundle's log with one that reads each line into the run it belongs to (`__runs`): a run
        /// ends with the line of its adjusted ISF.
        static let collector = #"""
        (function () {
          const fresh = () => ({ marks: '', countsCarbs: false, deviations: -1, zerosAdded: 0, startsAtRewind: false,
                                 verdict: 'normal', limited: false, newisf: '' });
          globalThis.__runs = [];
          let run = fresh();
          globalThis._consoleLog = function (args) {
            const line = args.map(String).join(' ');
            let match;
            if (/^([-+=x()! ]|u\(|\d+[hg])$/.test(line)) {
              run.marks += line;
              if (/^[1-9]\d*g$/.test(line)) { run.countsCarbs = true; }
            } else if (line.startsWith('Setting lastSiteChange')) {
              run.startsAtRewind = true;
            } else if ((match = /^Using most recent (\d+) deviations/.exec(line))) {
              run.deviations = Number(match[1]);
            } else if ((match = /^Adding (\d+) more zero deviations/.exec(line))) {
              run.zerosAdded = Number(match[1]);
            } else if (line.startsWith('Insulin sensitivity detected')) {
              run.verdict = 'sensitive';
            } else if (line.startsWith('Insulin resistance detected')) {
              run.verdict = 'resistant';
            } else if (line.startsWith('Ratio limited from')) {
              run.limited = true;
            } else if ((match = /^ISF adjusted from \S+ to (\S+)/.exec(line))) {
              run.newisf = match[1];
              __runs.push(run);
              run = fresh();
            }
          };
        })();
        """#
    }

    /// Records an issue unless `IAPSAlgorithm.autosens` and the shipped JavaScript, run in `zone`, give the
    /// same JSON exactly, or both fail.
    func expectAutosensMatchesJavaScript(
        _ input: AutosensCase,
        zone: String = "UTC",
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        do {
            let timeZone = try #require(TimeZone(identifier: zone))
            let mismatch = try JavaScriptOracle.withLocalTimeZone(zone) {
                try $0.autosensMismatch(input, timeZone: timeZone, comparison: AutosensOracleTests.exact)
            }
            if let mismatch {
                Issue.record("\(mismatch)", sourceLocation: sourceLocation)
            }
        } catch {
            Issue.record("the JavaScript oracle failed: \(error)", sourceLocation: sourceLocation)
        }
    }
#endif
