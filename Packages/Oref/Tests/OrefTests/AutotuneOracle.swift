#if canImport(JavaScriptCore)
    import Foundation
    import JavaScriptCore
    import OrefCore
    import OrefIAPS
    import OrefModels
    import Testing

    extension JavaScriptOracle {
        enum AutotuneOutcome: Sendable {
            /// what the app decodes, and the bundle's JSON text
            case profile(Profile, text: String)
            /// the bundle reported `script_error`
            case scriptError(String)
            /// the bundle returned something the app cannot decode as `Profile`
            case undecodable(String, text: String)
            /// `iaps.invoke` returned no text (the stage returned `undefined`): the app's executor reports an
            /// invalid return value
            case noResult

            var profile: Profile? {
                if case let .profile(profile, _) = self { return profile }
                return nil
            }
        }

        /// What the app makes of the bundle's `autotune` answer, with `Date.now` pinned to the case's clock.
        func autotune(for input: AutotuneCase) throws -> AutotuneOutcome {
            setNow(input.clock)
            context.exception = nil
            context.setObject(try input.javaScriptInput(), forKeyedSubscript: "__input" as NSString)
            let value = context.evaluateScript("iaps.invoke('autotune', JSON.parse(__input))")
            if let exception = context.exception {
                throw OracleError(message: "uncaught JavaScript exception: \(exception)")
            }
            guard let value, value.isString, let text = value.toString() else { return .noResult }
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

        /// `autotune(for:)`, and what the run wrote to the log (`AutotuneRunLog`), read in the context as it
        /// is written.
        func autotuneWithLog(for input: AutotuneCase) throws -> (AutotuneOutcome, AutotuneRunLog) {
            context.evaluateScript(AutotuneRunLog.collector)
            let outcome = try autotune(for: input)
            let run = try string("JSON.stringify(__autotuneRun)")
            context.evaluateScript("globalThis._consoleLog = function () {};")
            return try (outcome, JSONDecoder().decode(AutotuneRunLog.self, from: Data(run.utf8)))
        }
    }

    extension JavaScriptOracle {
        /// How `IAPSAlgorithm.autotune` in `timeZone` and the bundle's answer `javaScript` (with its log `log`)
        /// differ; nil when the app's model holds the same profile from both, exactly, and the numbers Swift
        /// worked out on the way are those the bundle wrote, or when both fail the same way (no result, an
        /// answer the app cannot decode, or a script error).
        static func autotuneMismatch(
            _ input: AutotuneCase,
            javaScript: AutotuneOutcome,
            log: AutotuneRunLog,
            timeZone: TimeZone
        ) throws -> String? {
            let swift = Result { try AutotuneComparison.swiftRun(input, timeZone: timeZone) }
            switch (javaScript, swift) {
            case let (.profile(expected, text), .success((actual, run))):
                var found = try AutotuneComparison.exact
                    .differences(OracleJSON.encoder.encode(actual), OracleJSON.encoder.encode(expected))
                    .map { "profile \($0)" }
                // the carb sensitivity is not in the model: from the bundle's text
                let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
                let csf = (object?["csf"] as? NSNumber)?.doubleValue
                if csf != (run.result.csf.isFinite ? run.result.csf : nil) {
                    found.append("csf: swift \(run.result.csf) ≠ js \(csf.map { "\($0)" } ?? "null")")
                }
                found += AutotuneComparison.lineDifferences(AutotuneComparison.lines(run, timeZone: timeZone), log.lines)
                let fallbacks = run.trace.prep.categorisation.fallbacks.map(\.rawValue)
                if fallbacks != log.fallbacks {
                    found.append("fallbacks: swift \(fallbacks) ≠ js \(log.fallbacks)")
                }
                if run.trace.limits != log.limits {
                    found.append("limits: swift \(run.trace.limits) ≠ js \(log.limits)")
                }
                if run.trace.hoursLimited != log.hoursLimited {
                    found.append("hours limited: swift \(run.trace.hoursLimited) ≠ js \(log.hoursLimited)")
                }
                if found.isEmpty { return nil }
                return "\(found.count) difference(s), swift ≠ js: " + found.prefix(6).joined(separator: "; ")
            case let (.noResult, .failure(error)):
                return isNoResult(error) ? nil : "JavaScript gives no result but Swift throws \(error)"
            case let (.undecodable(reason, _), .failure(error)):
                return isUndecodable(error) ? nil
                    : "the app cannot decode the JavaScript answer (\(reason)) but Swift throws \(error)"
            case let (.scriptError(reason), .failure(error)):
                return isNoResult(error) || isUndecodable(error) ? "JavaScript fails (\(reason)) but Swift throws \(error)" : nil
            case let (.scriptError(reason), .success):
                return "JavaScript fails (\(reason)) but Swift answers"
            case (.noResult, .success):
                return "JavaScript gives no result but Swift answers"
            case let (.undecodable(reason, _), .success):
                return "the app cannot decode the JavaScript answer (\(reason)) but Swift answers"
            case let (.profile, .failure(error)):
                return "JavaScript answers but Swift throws \(error)"
            }
        }

        /// What Swift throws where the bundle's stage returns nothing: a basal rate under the minimum.
        static func isNoResult(_ error: any Error) -> Bool {
            [AutotuneError.previousBasalRateBelowMinimum, .pumpBasalRateBelowMinimum].contains { $0 == error as? AutotuneError }
        }

        /// What Swift throws where the app cannot decode the bundle's answer.
        static func isUndecodable(_ error: any Error) -> Bool {
            if case .notANumber = error as? IAPSAutotuneError { return true }
            return false
        }
    }

    /// What one autotune run of the bundle wrote to the log. The readings are those of the first
    /// categorisation (the insulin curve passes write nothing of them).
    struct AutotuneRunLog: Equatable, Decodable, Sendable {
        /// Readings by category as first assigned: `csf`, `uam`, `basal`, `ISF`.
        var readings: [String: Int]
        /// Readings at which carbs of 1 g or more were added.
        var carbReadings: Int
        /// Carb ratio periods started, ended, and of those ended the ones left out (under an hour, or carbs
        /// still on board at the last reading).
        var crStarts: Int
        var crEnds: Int
        var crIgnored: Int
        /// `uam as basal (option)`, `uam as basal (meals)`, `uam into basal`, `uam into ISF`, `csf into ISF`.
        var fallbacks: [String]
        /// Insulin end times and peaks tried, and `dia changed`, `peak changed`, `dia capped`, `bilinear`.
        var diaCandidates: Int
        var peakCandidates: Int
        var curve: [String]
        /// Hours with a basal adjustment needed above 0 and below 0.
        var hoursRaised: Int
        var hoursLowered: Int
        /// Hours held at a limit of the pump's basal.
        var hoursLimited: Int
        /// Hours without data, moved towards their neighbours.
        var hoursSmoothed: Int
        /// `csf`, `fullCR`, `cr`, `adjustedISF`, `isf`: values held at a limit.
        var limits: [String]
        /// Fewer than 10 ISF readings: ISF taken as it was.
        var isfTooFew: Bool
        /// The numbers as written: the carb ratio from the periods, the new carb ratio, the median ratio of the
        /// ISF readings, the full new ISF, the new ISF, the meal carbs totalled for the carb sensitivity.
        var totalCR: String
        var newCR: String
        var p50ratios: String
        var fullNewISF: String
        var newISF: String
        var totalMealCarbs: String
        /// A basal schedule of the previous result or the pump with a rate under the minimum (no result).
        var badBasal: Bool
        /// The lines of numbers, as written: each categorised reading's, the start and end of each carb ratio
        /// period (its insulin on board and glucose), periods left out, insulin curves tried, the carb ratio
        /// totals, each hour's deviations and basal needed, hours moved, carb sensitivity, carb ratio and ISF
        /// (from the median ratio on).
        var lines: [String]

        /// Replaces the bundle's log with one that reads each line into `__autotuneRun`.
        static let collector = #"""
        (function () {
          const run = { readings: {}, carbReadings: 0, crStarts: 0, crEnds: 0, crIgnored: 0, fallbacks: [],
                        diaCandidates: 0, peakCandidates: 0, curve: [], hoursRaised: 0, hoursLowered: 0,
                        hoursLimited: 0, hoursSmoothed: 0, limits: [], isfTooFew: false, totalCR: '', newCR: '',
                        p50ratios: '', fullNewISF: '', newISF: '', totalMealCarbs: '', badBasal: false,
                        lines: [] };
          globalThis.__autotuneRun = run;
          const starts = [
            ['--categorize-uam-as-basal=true', r => r.fallbacks.push('uam as basal (option)')],
            ['Found at least 1h of carb absorption', r => r.fallbacks.push('uam as basal (meals)')],
            ['Warning: too many deviations categorized as UnAnnounced', r => r.fallbacks.push('uam into basal')],
            ['Warning: too many deviations categorized as meals', r => r.fallbacks.push('csf into ISF')],
            ['CRInitialIOB:', r => { r.crStarts += 1; }],
            ['CREndIOB:', r => { r.crEnds += 1; }],
            ['Ignoring', r => { r.crIgnored += 1; }],
            ['Adjusting insulinEndTime', r => r.curve.push('dia changed')],
            ['Adjusting insulinPeakTime', r => r.curve.push('peak changed')],
            ['insulinEndTime maximum is 12h', r => r.curve.push('dia capped')],
            ['--tune-insulin-curve is set but only valid', r => r.curve.push('bilinear')],
            ['Limiting hour', r => { r.hoursLimited += 1; }],
            ['Adjusting hour', r => { r.hoursSmoothed += 1; }],
            ['Limiting CSF', r => r.limits.push('csf')],
            ['Limiting fullNewCR', r => r.limits.push('fullCR')],
            ['Limiting CR', r => r.limits.push('cr')],
            ['Limiting adjusted ISF', r => r.limits.push('adjustedISF')],
            ['Limiting ISF', r => r.limits.push('isf')],
            ['Only found', r => { r.isfTooFew = true; }],
            ['ERROR: bad', r => { r.badBasal = true; }],
          ];
          globalThis._consoleLog = function (args) {
            // written for every insulin record at every step of every reading when the peak time is out of
            // its bounds: millions of lines a run
            if (args[0] === 'Setting maximum Insulin Peak Time of 120m for' ||
                args[0] === 'Setting maximum Insulin Peak Time of 100m for' ||
                args[0] === 'Setting minimum Insulin Peak Time of 50m for' ||
                args[0] === 'Setting minimum Insulin Peak Time of 35m for') { return; }
            const head = String(args[0]);
            if (args[1] === 'mealCOB:' || ['Ignoring', 'insulinEndTime', 'insulinPeakTime', 'CRTotalCarbs:', 'Hour',
                 'Adjusting hour', 'totalMealCarbs:', 'oldCR:'].includes(head)) {
              run.lines.push(args.map(String).join(' '));
            } else if (head === 'CRInitialIOB:' || head === 'CREndIOB:') {
              run.lines.push(args.slice(0, 4).map(String).join(' '));
            } else if (head === 'p50deviation:') {
              run.lines.push(args.slice(4).map(String).join(' '));
            }
            if (args[1] === 'mealCOB:') {
              const type = String(args[17]);
              run.readings[type] = (run.readings[type] || 0) + 1;
              if (Number(args[19]) >= 1) { run.carbReadings += 1; }
              return;
            }
            const first = String(args[0]);
            if (first === 'insulinEndTime') { run.diaCandidates += 1; return; }
            if (first === 'insulinPeakTime') { run.peakCandidates += 1; return; }
            if (first === 'Hour' && args[2] === 'basal adjustment needed:') {
              const needed = Number(args[3]);
              if (needed > 0) { run.hoursRaised += 1; }
              if (needed < 0) { run.hoursLowered += 1; }
              return;
            }
            if (first === 'Adding' && String(args[args.length - 1]) === 'ISF ones' && args[2] === 'UAM deviations to') {
              run.fallbacks.push('uam into ISF');
              return;
            }
            if (first === 'CRTotalCarbs:') { run.totalCR = String(args[5]); return; }
            if (first === 'oldCR:') { run.newCR = String(args[5]); return; }
            if (first === 'totalMealCarbs:') { run.totalMealCarbs = String(args[1]); return; }
            if (first === 'p50deviation:') {
              run.p50ratios = String(args[5]);
              run.fullNewISF = String(args[9]);
              run.newISF = String(args[13]);
              return;
            }
            const line = args.map(String).join(' ');
            for (const [start, record] of starts) {
              if (line.startsWith(start)) { record(run); return; }
            }
          };
        })();
        """#
    }
#endif
