#if canImport(JavaScriptCore)
    import Foundation
    import JavaScriptCore
    @testable import OrefCore
    @testable import OrefIAPS
    import OrefModels
    import Testing

    /// The shipped JavaScript's `determine_basal` through the oracle, and what the app's model makes of its
    /// answer. Serialized: the oracle switches the process's time zone (the stage reads local hours and minutes).
    @Suite(.serialized) struct DetermineBasalOracleTests {
        static let zones = IOBOracleTests.zones

        static let casesPerZone = 200

        static func generated(zoneIndex: Int) throws -> [(seed: UInt64, input: DetermineBasalCase)] {
            let generator = DetermineBasalCaseGenerator(timeZone: try #require(TimeZone(identifier: zones[zoneIndex])))
            return (0 ..< casesPerZone).map { index in
                let seed = UInt64(zoneIndex * 1_000_000 + index)
                return (seed, generator.make(seed: seed))
            }
        }

        typealias Outcome = JavaScriptOracle.DetermineBasalOutcome

        struct Run {
            let seed: UInt64
            let zone: String
            let input: DetermineBasalCase
            let outcome: Outcome
            let log: DetermineBasalRunLog
        }

        /// Every generated case of every zone with the bundle's answer, worked out once for the tests below.
        static let runs: Result<[Run], any Error> = Result {
            var runs: [Run] = []
            for zoneIndex in zones.indices {
                let zone = zones[zoneIndex]
                let cases = try generated(zoneIndex: zoneIndex)
                try JavaScriptOracle.withLocalTimeZone(zone) { oracle in
                    for (seed, input) in cases {
                        let (outcome, log) = try oracle.determineBasalWithLog(for: input)
                        runs.append(Run(seed: seed, zone: zone, input: input, outcome: outcome, log: log))
                    }
                }
            }
            return runs
        }

        /// Numbers to the last digits of a double (the model's `Decimal` reads some a few units in the last
        /// place off); `deliverAt` to 1 ms (decoding and encoding it drifts it by 1 ms); `tick`, which the model
        /// has no place for, left out.
        static let fidelity = JSONComparison(
            tolerance: JSONComparison.Tolerance(relative: 1E-15, absolute: 0),
            ignoredPaths: ["tick"],
            dateTolerance: 0.0015
        )

        // MARK: Plain cases

        static let noon = ProfileCase.instant("2026-06-10T12:00:00Z")

        /// Readings every 5 minutes back from `clock`, newest first.
        static func readings(_ count: Int, clock: Date = noon, value: (Int) -> Int = { _ in 150 }) -> [OrefGlucoseRecord] {
            (0 ..< count).map { MealCase.reading(at: clock.addingTimeInterval(-Double($0) * 300), glucose: value($0)) }
        }

        /// 1 U/h, ISF 50, CR 10, target 100–110, max IOB 5, 2 h of readings at 150, a 1 U bolus 30 minutes
        /// before the clock, an autosens ratio of 1, no carbs, no temp running; the default middleware applied.
        static func plainCase(
            clock: Date = noon,
            glucose: [OrefGlucoseRecord]? = nil,
            timeZone: TimeZone = .gmt,
            change: (inout Profile) -> Void = { _ in }
        ) throws -> DetermineBasalCase {
            var profile = try IOBCase.plainProfile(clock: clock, timeZone: timeZone)
            profile.maxIOB = 5
            profile.enableUAM = true
            profile.dynamicVariables.weigthPercentage = 0.65
            change(&profile)
            let history = [PumpHistoryEvent(
                id: "bolus", type: .bolus, timestamp: clock.addingTimeInterval(-1800), isMutable: false, amount: 1,
                duration: 0.7, isSMB: false, isExternal: false
            )]
            let autosens = Autosens(ratio: 1, newisf: nil)
            let iob = try IAPSAlgorithm.iob(
                profile: profile, pumpHistory: history, autosens: autosens, clock: clock, timeZone: timeZone
            )
            return DetermineBasalCase(
                profile: DetermineBasalCaseGenerator.middleware(profile),
                glucose: glucose ?? readings(24, clock: clock),
                currentTemp: TempBasal(duration: 0, rate: 0, temp: .absolute, timestamp: clock),
                iob: iob,
                autosens: autosens,
                meal: DetermineBasalCaseGenerator.noMeal,
                pumpHistory: history,
                clock: clock
            )
        }

        /// The bundle's answer and log; records an issue unless `IAPSAlgorithm.determineBasal` gives the same
        /// (`determineBasalMismatch`).
        static func answer(
            _ input: DetermineBasalCase,
            zone: String = "UTC",
            sourceLocation: SourceLocation = #_sourceLocation
        ) throws -> (Outcome, DetermineBasalRunLog) {
            let (outcome, log) = try JavaScriptOracle.withLocalTimeZone(zone) { try $0.determineBasalWithLog(for: input) }
            let timeZone = try #require(TimeZone(identifier: zone))
            if let mismatch = try JavaScriptOracle.determineBasalMismatch(
                input,
                javaScript: outcome,
                log: log,
                timeZone: timeZone
            ) {
                Issue.record("Swift disagrees: \(mismatch)", sourceLocation: sourceLocation)
            }
            return (outcome, log)
        }

        static func suggestion(
            _ input: DetermineBasalCase,
            zone: String = "UTC",
            sourceLocation: SourceLocation = #_sourceLocation
        ) throws -> Suggestion {
            let (outcome, _) = try answer(input, zone: zone, sourceLocation: sourceLocation)
            return try #require(outcome.suggestion, "\(outcome)", sourceLocation: sourceLocation)
        }

        /// A CGM stop (here a newest reading of 38) appends to a reason that was never set: it starts with
        /// "undefined". With no temp running the answer has nothing but the reason.
        @Test func aCGMStopStartsTheReasonWithUndefined() throws {
            var glucose = Self.readings(24)
            glucose[0] = MealCase.reading(at: Self.noon, glucose: 38)
            let input = try Self.plainCase(glucose: glucose)
            let suggestion = try Self.suggestion(input)
            #expect(suggestion.reason == "undefined. Temp 0 <= current basal 1U/hr; doing nothing. ")
            #expect(suggestion.rate == nil && suggestion.deliverAt == nil && suggestion.predictions == nil)
        }

        /// Fewer than 2 IOB entries: an answer with `error` and no reason, which the app cannot decode.
        @Test func fewerThanTwoIOBEntriesCannotBeDecoded() throws {
            var input = try Self.plainCase()
            input.iob = Array(input.iob.prefix(1))
            guard case let .undecodable(_, text) = try Self.answer(input).0 else {
                Issue.record("decoded")
                return
            }
            #expect(text.contains("Error: iob_data missing some property. "))
        }

        /// Dynamic ISF writes its ratio into autosens: without autosens the run fails.
        @Test func dynamicISFWithoutAutosensFails() throws {
            var input = try Self.plainCase {
                $0.useNewFormula = true
                $0.dynamicVariables.weightedAverage = 40
                $0.dynamicVariables.average_total_data = 40
            }
            input.autosens = nil
            guard case let .scriptError(reason) = try Self.answer(input).0 else {
                Issue.record("no script error")
                return
            }
            #expect(reason.contains("t.ratio=w"))
            #expect(input.expectedScriptError(.gmt) == "t.ratio=w")
        }

        /// `skip_neutral_temps` cancels temps from minute 55 of the local hour: 12:56 UTC is 18:41 in Kathmandu.
        @Test func skipNeutralTempsReadsTheLocalMinute() throws {
            let clock = Self.noon.addingTimeInterval(56 * 60)
            let input = try Self.plainCase(clock: clock) { $0.skipNeutralTemps = true }
            #expect(try Self.suggestion(input).reason.contains("Canceling temp at 56m past the hour"))
            let kathmandu = try Self.suggestion(input, zone: "Asia/Kathmandu")
            #expect(!kathmandu.reason.contains("Canceling temp"))
        }

        /// An override's SMB schedule covers whole hours, the end hour included: start 22, end 6 turns SMBs
        /// off at 06:59 local time, not at 07:00.
        @Test func theSMBScheduleIncludesTheEndHour() throws {
            func decisions(_ clock: Date) throws -> Set<DetermineBasalRunLog.Decision> {
                let input = try Self.plainCase(clock: clock) {
                    $0.enableSMBAlways = true
                    $0.dynamicVariables.useOverride = true
                    $0.dynamicVariables.smbIsOff = true
                    $0.dynamicVariables.smbIsAlwaysOff = true
                    $0.dynamicVariables.start = 22
                    $0.dynamicVariables.end = 6
                }
                return try Self.answer(input).1.decisions
            }
            let morning = ProfileCase.instant("2026-06-10T06:59:00Z")
            #expect(try decisions(morning).contains(.smbsOffByOverride))
            #expect(try !decisions(morning.addingTimeInterval(60)).contains(.smbsOffByOverride))
        }

        /// A temp target's ratio replaces the dynamic ISF ratio (computed and written into autosens) for basal and ISF.
        @Test func aTempTargetRatioReplacesTheDynamicRatio() throws {
            let input = try Self.plainCase {
                $0.useNewFormula = true
                $0.sigmoid = true
                $0.dynamicVariables.weightedAverage = 40
                $0.dynamicVariables.average_total_data = 40
                $0.exerciseMode = true
                $0.temptargetSet = true
                $0.minBG = 110
                $0.maxBG = 110
            }
            let (outcome, log) = try Self.answer(input)
            #expect(log.decisions.isSuperset(of: [.dynamicSigmoid, .tempTargetRatio]))
            // 61 / (61 + 110 - 99)
            #expect(try #require(outcome.suggestion).sensitivityRatio == 0.85)
        }

        /// Without autosens a temp target's ratio scales the basal but not the ISF.
        @Test func withoutAutosensATempTargetRatioLeavesTheISF() throws {
            var input = try Self.plainCase {
                $0.exerciseMode = true
                $0.temptargetSet = true
                $0.minBG = 120
                $0.maxBG = 120
            }
            input.autosens = nil
            let suggestion = try Self.suggestion(input)
            #expect(suggestion.sensitivityRatio == 0.74 && suggestion.isf == 50)
            input.autosens = Autosens(ratio: 1, newisf: nil)
            #expect(try Self.suggestion(input).isf == 68)
        }

        /// The logarithmic formula's ratio is proportional to the ISF, so an override's ISF percentage cancels
        /// out unless the ratio is held at an autosens limit.
        @Test func logarithmicDynamicISFCancelsAnOverridesISF() throws {
            func answer(_ percentage: Decimal) throws -> Suggestion {
                try Self.suggestion(Self.plainCase {
                    $0.useNewFormula = true
                    $0.autosensMin = 0.3
                    $0.autosensMax = 3
                    $0.dynamicVariables.weightedAverage = 40
                    $0.dynamicVariables.average_total_data = 40
                    $0.dynamicVariables.useOverride = percentage != 100
                    $0.dynamicVariables.overridePercentage = percentage
                    $0.dynamicVariables.isfAndCr = true
                })
            }
            let plain = try answer(100)
            let override = try answer(150)
            // the ratio is rounded to 2 decimals and the ISF to 1 before it is written whole: 69 and 68, not 50 and 33
            let isf = try #require(plain.isf), overridden = try #require(override.isf)
            #expect(abs(isf - overridden) <= 1 && plain.sensitivityRatio != override.sensitivityRatio)
        }

        /// The Auto ISF stage's ratio replaces autosens', its carb ratio change applies with autocr, and its
        /// SMB decision turns SMBs off.
        @Test func theAutoISFAnswerIsHandedOver() throws {
            let input = try Self.plainCase(glucose: Self.readings(24) { _ in 180 }) {
                $0.enableSMBAlways = true
                $0.iaps.autoisf = true
                $0.iaps.autocr = true
                $0.aisf = 1.25
                $0.microbolusAllowed = false
            }
            let (outcome, log) = try Self.answer(input)
            let suggestion = try #require(outcome.suggestion)
            #expect(suggestion.sensitivityRatio == 1.25 && suggestion.cr == 8)
            #expect(log.decisions.isSuperset(of: [.autoISFRatio, .autoCR, .smbsOffByAutoISF, .smbOffNotAllowed]))
            #expect(suggestion.units == nil)
        }

        /// At night by the profile's window, an override whose Auto ISF settings are on keeps Auto ISF counted
        /// as on (the app did not run the stage): no dynamic ISF and no Auto ISF ratio.
        @Test func atNightAnOverridesAutoISFLeavesNoRatio() throws {
            let input = try Self.plainCase {
                $0.useNewFormula = true
                $0.dynamicVariables.weightedAverage = 40
                $0.dynamicVariables.average_total_data = 40
                $0.iaps.autoisf = true
                $0.iaps.nightTime = NightTimeConfiguration(
                    startHour: 11,
                    startMinute: 0,
                    endHour: 13,
                    endMinute: 0,
                    enabled: true
                )
                $0.dynamicVariables.useOverride = true
                $0.dynamicVariables.aisfOverridden = true
                $0.dynamicVariables.autoISFoverrides = AutoISFsettings(autoisf: true, id: "override")
            }
            #expect(input.autoISFEnabled(.gmt) && !input.runsDynamicISF(.gmt))
            let (outcome, log) = try Self.answer(input)
            #expect(!log.decisions.contains(.dynamicStarted) && !log.decisions.contains(.autoISFRatio))
            #expect(try #require(outcome.suggestion).sensitivityRatio == 1)
        }

        /// A newest reading of 39 (a sensor's LOW) or another code above 10 is used as glucose.
        @Test func aLowReadingIsTheGlucose() throws {
            var glucose = Self.readings(24)
            glucose[0] = MealCase.reading(at: Self.noon, glucose: 39)
            let suggestion = try Self.suggestion(Self.plainCase(glucose: glucose))
            #expect(suggestion.bg == 39 && suggestion.rate == 0 && suggestion.duration == 120)
        }

        /// IOB entries every 5 minutes from the clock: IOB and activity falling linearly to 0 over 4 hours.
        static func iobEntries(_ iob: Decimal, activity: Decimal, clock: Date = noon) -> [IOBEntry] {
            (0 ..< 48).map { index in
                let fraction = Decimal(48 - index) / 48
                let time = clock.addingTimeInterval(Double(index) * 300)
                return IOBEntry(
                    iob: iob * fraction, activity: activity * fraction, basaliob: 0, bolusiob: iob * fraction,
                    netbasalinsulin: 0, bolusinsulin: 0,
                    iobWithZeroTemp: IOBEntry.WithZeroTemp(
                        iob: iob, activity: activity * fraction, basaliob: 0, bolusiob: 0, netbasalinsulin: 0,
                        bolusinsulin: 0, time: time
                    ),
                    lastBolusTime: index == 0 ? UInt64(clock.millisecondsAsEncoded) - 1_800_000 : nil,
                    lastTemp: index == 0 ? IOBEntry
                        .LastTemp(rate: nil, timestamp: nil, started_at: nil, date: 0, duration: nil) : nil,
                    time: time
                )
            }
        }

        /// Below target and rising faster than expected, with a naive eventual BG under 40, the 30-minute zero
        /// temp is set only when the carbs required (a number of grams, often negative) round to exactly 0.
        /// The generated cases do not reach it.
        @Test func naiveEventualBGUnder40NeedsCarbsReqOfZero() throws {
            func reason(cob: Double) throws -> String {
                var input = try Self.plainCase(glucose: Self.readings(48) { 110 - $0 }) {
                    $0.currentBasal = 0.25
                    $0.maxDailyBasal = 0.25
                    $0.maxBG = 100
                    $0.enableSMBWithCOB = true
                }
                input.iob = Self.iobEntries(4, activity: 0.03)
                input.meal = RecentCarbs(
                    carbs: cob, nsCarbs: cob, bwCarbs: 0, journalCarbs: 0, mealCOB: cob, currentDeviation: 0,
                    maxDeviation: 0, minDeviation: 0, slopeFromMaxDeviation: 0, slopeFromMinDeviation: 0,
                    allDeviations: [0, 0, 0], lastCarbTime: Self.noon.millisecondsAsEncoded - 3_600_000, bwFound: false
                )
                return try Self.suggestion(input).reason
            }
            #expect(try reason(cob: 30).contains(", naive_eventualBG < 40. "))
            #expect(try !reason(cob: 40).contains(", naive_eventualBG < 40. "))
        }

        /// Math.exp, Math.log and Math.log10 of JavaScriptCore give the bits Swift's `exp`, `log` and `log10`
        /// give, over the arguments dynamic ISF passes them, after the JIT has compiled the loop.
        @Test func mathFunctionsMatchJavaScriptCore() throws {
            var rng = SeededGenerator(seed: 11)
            var values: [Double] = []
            for _ in 0 ..< 20000 {
                values.append(Double.random(in: -40 ..< 40, using: &rng))
            }
            for _ in 0 ..< 20000 {
                values.append(Double.random(in: 0 ..< 1, using: &rng) * pow(10, Double(Int.random(in: -6 ... 6, using: &rng))))
            }
            let context = try #require(JSContext())
            context.setObject(values, forKeyedSubscript: "values" as NSString)
            func bits(_ function: String) throws -> [UInt64] {
                let script = """
                (function () {
                  const out = new Float64Array(values.length);
                  for (let i = 0; i < values.length; i++) { out[i] = \(function)(values[i]); }
                  return Array.from(new Uint32Array(out.buffer)).join(',');
                })()
                """
                let words = try #require(context.evaluateScript(script)?.toString()).split(separator: ",").map { UInt64($0)! }
                return stride(from: 0, to: words.count, by: 2).map { words[$0] | words[$0 + 1] << 32 }
            }
            for (
                name,
                function
            ) in [("Math.exp", exp), ("Math.log", log), ("Math.log10", log10)] as [(String, (Double) -> Double)] {
                    let javaScript = try bits(name)
                    let wrong = zip(values, javaScript)
                        .filter { function($0).bitPattern != $1 && !(function($0).isNaN && Double(bitPattern: $1).isNaN) }
                    #expect(wrong.isEmpty, "\(name): \(wrong.count) differ, first \(wrong.first.map { "\($0.0)" } ?? "")")
                }
                let constant = try #require(context.evaluateScript("Math.log10(Math.E)")?.toDouble())
                #expect(constant.bitPattern == log10(M_E).bitPattern)
        }

        // MARK: Generated cases

        /// A seed gives the same input every time, and the next seed another one.
        @Test func generatorIsDeterministic() throws {
            // the encoder's key order is not fixed
            func input(_ generator: DetermineBasalCaseGenerator, _ seed: UInt64) throws -> Data {
                let text = try generator.make(seed: seed).javaScriptInput()
                let object = try JSONSerialization.jsonObject(with: Data(text.utf8))
                return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
            }
            for zoneIndex in Self.zones.indices {
                let generator = DetermineBasalCaseGenerator(timeZone: try #require(TimeZone(identifier: Self.zones[zoneIndex])))
                for index in 0 ..< 5 {
                    let seed = UInt64(zoneIndex * 1_000_000 + index)
                    let first = try input(generator, seed)
                    #expect(try input(DetermineBasalCaseGenerator(timeZone: generator.timeZone), seed) == first, "seed \(seed)")
                    #expect(try input(generator, seed + 1) != first, "seed \(seed)")
                }
            }
        }

        /// The generator's middleware (`DetermineBasalCaseGenerator.middleware`) gives the profile the bundle's
        /// `middleware` gives with the app's default middleware function, field by field.
        @Test func theGeneratorsMiddlewareIsTheBundles() throws {
            let cases = try Self.generated(zoneIndex: 0)
            try JavaScriptOracle.withLocalTimeZone(Self.zones[0]) { oracle in
                for (seed, input) in cases {
                    let base = try #require(input.notes.baseProfile)
                    let expected = DetermineBasalCaseGenerator.middleware(base)
                    guard let (actual, _) = try oracle.middlewareProfile(for: input, profile: base) else {
                        Issue.record("seed \(seed): the bundle's middleware failed")
                        continue
                    }
                    let asDecoded = try OracleJSON.decoder.decode(Profile.self, from: OracleJSON.encoder.encode(expected))
                    let different = AutoISFComparison.profileDifferences(expected, actual, asDecoded: asDecoded)
                    #expect(different.isEmpty, "seed \(seed): \(different.prefix(4))")
                }
            }
        }

        /// The bundle answers every generated case with a `Suggestion` the model holds whole (apart from `tick`),
        /// or fails as the case says it must (`expectedScriptError`, `expectedError`) or may (`mayGiveNaN`).
        @Test func generatedCasesDecodeOrFailAsEnumerated() throws {
            let runs = try Self.runs.get()
            var answered = 0
            for run in runs {
                let label = "seed \(run.seed), \(run.zone)"
                let zone = try #require(TimeZone(identifier: run.zone))
                let scriptError = run.input.expectedScriptError(zone)
                let error = run.input.expectedError(zone)
                switch run.outcome {
                case let .scriptError(reason):
                    #expect(scriptError.map { reason.contains($0) } == true, "\(label): script_error \(reason)")
                case let .undecodable(reason, text):
                    let expected = error.map { text.contains($0) } == true || run.input.mayGiveNaN(zone)
                    #expect(scriptError == nil && expected, "\(label): the app cannot decode \(text.prefix(300)): \(reason)")
                case let .suggestion(suggestion, text):
                    answered += 1
                    #expect(scriptError == nil && error == nil, "\(label): an answer, not \(scriptError ?? error ?? "")")
                    let different = try Self.fidelity.differences(OracleJSON.encoder.encode(suggestion), Data(text.utf8))
                    if !different.isEmpty {
                        let shown = different.prefix(6).map(\.description).joined(separator: "; ")
                        Issue.record("\(label): \(different.count) value(s) change, model ≠ bundle: \(shown)")
                    }
                    Self.expectConsistent(run.input, suggestion, run.log, label: label)
                }
            }
            #expect(answered >= runs.count * 9 / 10)
        }

        /// What every answer has: a reason; a rate of 0 or more; a duration of 0 to 120 minutes in steps of 30;
        /// a microbolus only with "Microbolusing", in whole increments. Past the CGM check and the check of the
        /// running temp against the history: the clock as `deliverAt`, IOB, COB, an eventual BG and predictions
        /// within 39–401, IOB always (and ZT, unless IOB entries lack `iobWithZeroTemp`).
        static func expectConsistent(
            _ input: DetermineBasalCase,
            _ suggestion: Suggestion,
            _: DetermineBasalRunLog,
            label: String
        ) {
            #expect(!suggestion.reason.isEmpty, "\(label)")
            if let rate = suggestion.rate {
                #expect(rate >= 0, "\(label): rate \(rate)")
            }
            if let duration = suggestion.duration {
                #expect([0, 30, 60, 90, 120].contains(duration), "\(label): duration \(duration)")
            }
            if let units = suggestion.units {
                #expect(suggestion.reason.contains("Microbolusing \(units)U"), "\(label)")
                let increment = input.profile.bolusIncrement > 0 ? input.profile.bolusIncrement : 0.1
                let steps = units.double / increment
                #expect(units > 0 && abs(steps - steps.rounded()) < 1E-6, "\(label): \(units) U")
            }
            if let deliverAt = suggestion.deliverAt {
                #expect(abs(deliverAt.timeIntervalSince(input.clock)) < 0.0015, "\(label)")
            }
            guard !input.stopsForCGM else {
                #expect(suggestion.reason.hasPrefix("undefined. "), "\(label)")
                return
            }
            guard !suggestion.reason.contains("from pumphistory") else { return }
            let predictions = suggestion.predictions
            let zeroTemp = !input.notes.notFromApp.contains("IOB entries without iobWithZeroTemp")
            #expect(predictions?.iob?.isEmpty == false && (predictions?.zt?.isEmpty == false || !zeroTemp), "\(label)")
            for values in [predictions?.iob, predictions?.zt, predictions?.cob, predictions?.uam].compactMap({ $0 }) {
                #expect(values.allSatisfy { (39 ... 401).contains($0) } && values.count <= 48, "\(label): \(values)")
            }
            #expect(suggestion.deliverAt != nil, "\(label)")
            #expect(suggestion.iob != nil && suggestion.cob != nil && suggestion.eventualBG != nil, "\(label)")
        }

        // MARK: Paths

        /// The paths a run takes, named as in the survey.
        static func paths(of run: Run) -> Set<String> {
            var paths: Set<String> = []
            func reach(_ path: String, _ reached: Bool) {
                if reached { paths.insert(path) }
            }
            let input = run.input
            let profile = input.profile
            let variables = profile.dynamicVariables
            let zone = TimeZone(identifier: run.zone) ?? .gmt

            // inputs
            reach("mmol/L", profile.outUnits == .mmolL)
            reach("override in use", variables.useOverride)
            reach("override percentage", variables.useOverride && variables.overridePercentage != 100)
            reach("low temp target", profile.temptargetSet == true && profile.minBG < 100)
            reach("high temp target", profile.temptargetSet == true && profile.minBG > 99)
            reach("Auto ISF stage ran", input.notes.autoISFStageRan)
            reach("Auto ISF skipped at night", input.notes.autoISFSkippedAtNight)
            reach("dynamic ISF logarithmic", input.dynamicISFStop(zone) == nil && !profile.sigmoid)
            reach("dynamic ISF sigmoid", input.dynamicISFStop(zone) == nil && profile.sigmoid)
            reach("no autosens", input.autosens == nil)
            reach("temp running", input.currentTemp.duration > 0)
            reach("negative IOB", (input.iob.first?.iob ?? 0) < 0)
            reach("carbs on board", input.meal.mealCOB > 0)
            reach("noise on the readings", (input.glucose.first?.noise ?? 0) > 0)
            reach("not from the app", !input.notes.notFromApp.isEmpty)

            switch run.outcome {
            case let .scriptError(reason):
                reach("script error: no readings", reason.contains("e.date"))
                reach("script error: dynamic ISF without autosens", reason.contains("t.ratio=w"))
            case let .undecodable(_, text):
                reach("error: IOB entries missing", text.contains("iob_data missing some property"))
                reach("error: no eventual BG", text.contains("could not calculate eventualBG"))
                reach("NaN answered as null", !text.contains("\"error\""))
            case let .suggestion(suggestion, _):
                let reason = suggestion.reason
                func has(_ part: String) -> Bool {
                    reason.contains(part)
                }
                func matches(_ pattern: String) -> Bool {
                    reason.range(of: pattern, options: .regularExpression) != nil
                }
                // CGM stop and the history check
                reach("CGM stop: nothing to do", has("; doing nothing. ") && reason.hasPrefix("undefined. "))
                reach("CGM stop: high temp replaced", has("Replacing high temp basal of"))
                reach("CGM stop: long zero temp shortened", has("long zero temp to 30m"))
                reach("temp rate differs from the history: cancel", has("from pumphistory; canceling temp"))
                reach("history's temp ended: cancel", has("from pumphistory ended"))
                // low glucose
                reach("low but rising with negative IOB", matches("IOB -?[0-9.]+ < -?[0-9.]+ and minDelta"))
                reach("low glucose suspend", matches("minGuardBG: -?[0-9.]+<"))
                reach("temps cancelled before the hour", has("m past the hour"))
                // eventual BG below the target
                reach("eventual BG below target", matches("Eventual BG -?[0-9.]+ < "))
                reach("naive eventual BG under 40", has("naive_eventualBG < 40"))
                reach("below target, rising faster than expected", has("> expectedDelta") || has("> Exp. Delta"))
                reach("low temp: running temp a lot lower than needed", has("is a lot less than needed"))
                reach("low temp: running temp close", has(" ~< req "))
                reach("low temp: zero temp for a duration", matches("setting [0-9]+m zero temp"))
                reach("low temp: rate", matches("Eventual BG -?[0-9.]+ < [^;]*setting [0-9.]+U/hr"))
                // above the target
                reach("above target, falling faster than expected", has("< Exp. Delta"))
                reach("in range: no temp required", has("in range: no temp required"))
                reach("eventual BG above max BG", matches("Eventual BG -?[0-9.]+ >= "))
                reach("IOB above max IOB", has(" > max_iob "))
                reach("insulinReq held at max IOB", has(", max_iob "))
                reach("SMB: insulinReq", has(" insulinReq "))
                reach("SMB: microbolus", suggestion.units != nil)
                reach("SMB: waiting for the interval", has("to microbolus again"))
                reach("SMB: maxBolus", has("; maxBolus "))
                reach("SMB: low temp", has("m low temp of "))
                reach("SMB: zero temp", matches("setting [0-9]+m low temp of 0U/h"))
                reach("high temp held at maxSafeBasal", has("to maxSafeBasal: "))
                reach("high temp: running temp over twice the need", has("> 2 * insulinReq"))
                reach("high temp: no temp", has("no temp, setting "))
                reach("high temp: running temp higher", has(" >~ req "))
                reach("high temp: running temp lower", matches("temp [0-9.]+<[0-9.]+U/hr"))
                reach("temp at basal kept", matches(", temp [0-9.]+ ~ req [0-9.]+U/hr"))
                reach("current basal as temp", has("setting current basal of"))
                reach("SMB off for maxDelta", has(": SMB disabled; "))
                reach("carbs required", suggestion.carbsReq != nil)
                // basal-set-temp
                reach("setTempBasal: running temp close enough", has("m left and "))
                reach("setTempBasal: neutral temp", has("Setting neutral temp basal of"))
                reach("setTempBasal: neutral, temp cancelled", has("a temp basal is active, canceling current temp"))
                reach("setTempBasal: neutral, nothing to do", has("no temp basal is active, doing nothing"))
                // predictions
                reach("COB predictions", suggestion.predictions?.cob != nil)
                reach("UAM predictions", suggestion.predictions?.uam != nil)
                reach(
                    "eventual BG from COB or UAM",
                    suggestion.eventualBG != nil && (suggestion.predictions?.cob != nil || suggestion.predictions?.uam != nil)
                )
            }
            for decision in run.log.decisions {
                paths.insert("log: \(decision)")
            }
            return paths
        }

        static let pathNames = [
            "mmol/L", "override in use", "override percentage", "low temp target", "high temp target",
            "Auto ISF stage ran", "Auto ISF skipped at night", "dynamic ISF logarithmic", "dynamic ISF sigmoid",
            "no autosens", "temp running", "negative IOB", "carbs on board", "noise on the readings", "not from the app",
            "script error: no readings", "script error: dynamic ISF without autosens", "error: IOB entries missing",
            "error: no eventual BG", "NaN answered as null",
            "CGM stop: nothing to do", "CGM stop: high temp replaced", "CGM stop: long zero temp shortened",
            "temp rate differs from the history: cancel", "history's temp ended: cancel",
            "low but rising with negative IOB", "low glucose suspend", "temps cancelled before the hour",
            "eventual BG below target", "naive eventual BG under 40", "below target, rising faster than expected",
            "low temp: running temp a lot lower than needed", "low temp: running temp close",
            "low temp: zero temp for a duration", "low temp: rate",
            "above target, falling faster than expected", "in range: no temp required", "eventual BG above max BG",
            "IOB above max IOB", "insulinReq held at max IOB", "SMB: insulinReq", "SMB: microbolus",
            "SMB: waiting for the interval", "SMB: maxBolus", "SMB: low temp", "SMB: zero temp",
            "high temp held at maxSafeBasal", "high temp: running temp over twice the need", "high temp: no temp",
            "high temp: running temp higher", "high temp: running temp lower", "temp at basal kept",
            "current basal as temp", "SMB off for maxDelta", "carbs required",
            "setTempBasal: running temp close enough", "setTempBasal: neutral temp",
            "setTempBasal: neutral, temp cancelled", "setTempBasal: neutral, nothing to do",
            "COB predictions", "UAM predictions", "eventual BG from COB or UAM"
        ] + DetermineBasalRunLog.Decision.allCases.map { "log: \($0)" }

        /// Paths only the hand-made cases above reach.
        static let handMadeOnly: Set = ["naive eventual BG under 40"]

        /// The generated cases of all zones reach every path of the survey: each stop, each temp branch, SMBs
        /// delivered and blocked by each condition, each prediction, carbs required, each dynamic ISF variant.
        @Test func generatedCasesReachEveryPath() throws {
            var counts: [String: Int] = [:]
            for run in try Self.runs.get() {
                for path in Self.paths(of: run) {
                    counts[path, default: 0] += 1
                }
            }
            for path in Self.pathNames where !Self.handMadeOnly.contains(path) {
                #expect(counts[path] ?? 0 > 0, "\(path)")
            }
            #expect(Set(counts.keys).isSubset(of: Set(Self.pathNames)), "\(Set(counts.keys).subtracting(Self.pathNames))")
            let report = Self.pathNames.map { "\($0): \(counts[$0] ?? 0)" }.joined(separator: "\n")
            print("PATH COUNTS\n\(report)")
        }
    }
#endif
