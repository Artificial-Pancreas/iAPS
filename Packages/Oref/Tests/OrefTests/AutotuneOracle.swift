#if canImport(JavaScriptCore)
    import Foundation
    import JavaScriptCore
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

        /// Replaces the bundle's log with one that reads each line into `__autotuneRun`.
        static let collector = #"""
        (function () {
          const run = { readings: {}, carbReadings: 0, crStarts: 0, crEnds: 0, crIgnored: 0, fallbacks: [],
                        diaCandidates: 0, peakCandidates: 0, curve: [], hoursRaised: 0, hoursLowered: 0,
                        hoursLimited: 0, hoursSmoothed: 0, limits: [], isfTooFew: false, totalCR: '', newCR: '',
                        p50ratios: '', fullNewISF: '', newISF: '', totalMealCarbs: '', badBasal: false };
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
