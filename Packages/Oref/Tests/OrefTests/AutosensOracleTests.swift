#if canImport(JavaScriptCore)
    import Foundation
    import JavaScriptCore
    @testable import OrefCore
    @testable import OrefIAPS
    import OrefModels
    import Testing

    /// The shipped JavaScript's `autosens` through the oracle, and what the app's model makes of its answer.
    /// Serialized: the JavaScript reads the process's time zone, which these tests switch.
    @Suite(.serialized) struct AutosensOracleTests {
        static let zones = IOBOracleTests.zones

        static let casesPerZone = 50

        static func generated(zoneIndex: Int) throws -> [(seed: UInt64, input: AutosensCase)] {
            let generator = AutosensCaseGenerator(timeZone: try #require(TimeZone(identifier: zones[zoneIndex])))
            return (0 ..< casesPerZone).map { index in
                let seed = UInt64(zoneIndex * 1_000_000 + index)
                return (seed, generator.make(seed: seed))
            }
        }

        /// Numbers exactly; the `error` the model has no place for is left out.
        static let fidelity = JSONComparison(tolerance: .absolute(0), ignoredPaths: ["error"], dateTolerance: 0)

        /// Numbers exactly; the `error` the model has no place for is left out.
        static let exact = fidelity

        // MARK: Plain cases

        static let noon = ProfileCase.instant("2026-06-10T12:00:00Z")

        static func at(_ minutesAgo: Double) -> Date {
            noon.addingTimeInterval(-minutesAgo * 60)
        }

        /// Readings every 5 minutes back from noon, newest first.
        static func readings(_ count: Int, value: (Int) -> Int = { _ in 110 }) -> [OrefGlucoseRecord] {
            (0 ..< count).map { MealCase.reading(at: at(Double($0) * 5), glucose: value($0)) }
        }

        /// 1 U/h all day, ISF 50, carb ratio 10, a day of flat readings, nothing else.
        static func plainCase(glucose: [OrefGlucoseRecord] = readings(288)) throws -> AutosensCase {
            let profile = try IOBCase.plainProfile(clock: noon, timeZone: .gmt)
            return AutosensCase(profile: profile, glucose: glucose, basalProfile: profile.basalProfile, clock: noon)
        }

        /// The bundle's answer and log; records an issue unless `IAPSAlgorithm.autosens` gives the same and
        /// writes the same log.
        static func answer(
            _ input: AutosensCase,
            zone: String = "UTC",
            sourceLocation: SourceLocation = #_sourceLocation
        ) throws -> (Autosens, [AutosensRunLog]) {
            let (outcome, runs) = try JavaScriptOracle.withLocalTimeZone(zone) { try $0.autosensWithLog(for: input) }
            expectAutosensMatchesJavaScript(input, zone: zone, sourceLocation: sourceLocation)
            let swiftRuns = try swiftRunLogs(input, timeZone: #require(TimeZone(identifier: zone)))
            #expect(swiftRuns == runs, sourceLocation: sourceLocation)
            guard let autosens = outcome.autosens else {
                throw JavaScriptOracle.OracleError(message: "no answer: \(outcome)")
            }
            return (autosens, runs)
        }

        static func rewind(_ minutesAgo: Double, id: String) -> PumpHistoryEvent {
            PumpHistoryEvent(id: id, type: .rewind, timestamp: at(minutesAgo), isMutable: false)
        }

        static func prime(_ minutesAgo: Double, id: String) -> PumpHistoryEvent {
            PumpHistoryEvent(id: id, type: .prime, timestamp: at(minutesAgo), isMutable: false)
        }

        /// Fewer than 72 readings: a ratio of 1 without an adjusted ISF and without a detection, as the
        /// Swift wrapper gives it.
        @Test func fewerThan72ReadingsGiveRatioOne() throws {
            let input = try Self.plainCase(glucose: Self.readings(71) { 300 - $0 })
            let (result, runs) = try Self.answer(input)
            #expect(result.ratio == 1 && result.newisf == nil)
            #expect(runs.isEmpty)
            expectAutosensMatchesJavaScript(input)
            #expect(try Self.answer(Self.plainCase(glucose: Self.readings(72) { 300 - $0 })).1.count == 2)
        }

        /// Each detection works on its own copy of the inputs at the same clock: both look at the same
        /// readings with the same marks, although a reading under 2 minutes from another is averaged into it
        /// in place and the temp targets are sorted in place.
        @Test func bothDetectionsSeeTheSameInputs() throws {
            var glucose = Self.readings(288) { 110 + $0 % 5 }
            glucose.insert(MealCase.reading(at: Self.at(100 * 5 - 1), glucose: 160), at: 100)
            var input = try Self.plainCase(glucose: glucose)
            input.profile.exerciseMode = true
            input.tempTargets = [
                AutosensCase.tempTarget(120, at: Self.at(300), minutes: 120, id: "a"),
                AutosensCase.tempTarget(160, at: Self.at(600), minutes: 240, id: "b")
            ]
            let (_, runs) = try Self.answer(input)
            try #require(runs.count == 2)
            #expect(runs[0].marks == runs[1].marks)
            #expect(runs[0].marks.contains("+"))
        }

        /// The engine sorts the temp targets newest first (its sort works with the boolean comparison): the
        /// newer of two overlapping temp targets counts in either order.
        @Test func overlappingTempTargetsCountNewestFirstInAnyOrder() throws {
            var input = try Self.plainCase()
            input.profile.exerciseMode = true
            input.profile.autosensMin = 0.1
            // excluded readings only: the ratio is taken from the temp targets' deviations
            input.carbs = [MealCase.carbs(300, at: nil, createdAt: Self.at(541), id: "meal")]
            let older = AutosensCase.tempTarget(160, at: Self.at(540), minutes: 600, id: "older")
            let newer = AutosensCase.tempTarget(120, at: Self.at(360), minutes: 360, id: "newer")

            input.tempTargets = [newer, older]
            let newestFirst = try Self.answer(input).0
            input.tempTargets = [older, newer]
            let oldestFirst = try Self.answer(input).0
            input.tempTargets = [older]
            let olderOnly = try Self.answer(input).0
            #expect(newestFirst.ratio == dec("0.76") && oldestFirst.ratio == dec("0.76"))
            #expect(olderOnly.ratio == dec("0.28"))
        }

        /// Two temp targets of one start count by turns, one at each reading, in either order: the engine's
        /// sort swaps them at every lookup.
        @Test func tempTargetsOfOneStartCountByTurns() throws {
            var input = try Self.plainCase()
            input.profile.exerciseMode = true
            input.profile.autosensMin = 0.1
            // excluded readings only: the ratio is taken from the temp targets' deviations
            input.carbs = [MealCase.carbs(300, at: nil, createdAt: Self.at(541), id: "meal")]
            let higher = AutosensCase.tempTarget(160, at: Self.at(540), minutes: 600, id: "higher")
            let lower = AutosensCase.tempTarget(120, at: Self.at(540), minutes: 600, id: "lower")
            input.tempTargets = [higher, lower]
            let both = try Self.answer(input).0
            input.tempTargets = [lower, higher]
            let swapped = try Self.answer(input).0
            input.tempTargets = [higher]
            let higherOnly = try Self.answer(input).0
            // half the readings count the lower one: the median is its deviation
            #expect(higherOnly.ratio < both.ratio)
            #expect(swapped.ratio == both.ratio)

            // after an older, higher one: half the readings count the higher of the two, the median is its deviation
            let older = AutosensCase.tempTarget(200, at: Self.at(540), minutes: 240, id: "older")
            input.tempTargets = [
                AutosensCase.tempTarget(160, at: Self.at(300), minutes: 240, id: "higher"),
                AutosensCase.tempTarget(120, at: Self.at(300), minutes: 240, id: "lower"),
                older
            ]
            let afterOlder = try Self.answer(input).0
            input.tempTargets = [AutosensCase.tempTarget(120, at: Self.at(300), minutes: 240, id: "lower"), older]
            let lowerAfterOlder = try Self.answer(input).0
            #expect(afterOlder.ratio < lowerAfterOlder.ratio)
        }

        /// Carbs count from the time the entry was created: the meal time (`actualDate`) is not read, and
        /// fat-and-protein equivalents, created with their meal, are one entry with it (the first listed).
        @Test func carbsCountFromTheirCreation() throws {
            let rise: (Int) -> Int = { index in
                let age = index * 5
                return age > 480 && age <= 600 ? 110 + 600 - age : age <= 480 ? 230 - min(120, 480 - age) : 110
            }
            var input = try Self.plainCase(glucose: Self.readings(288, value: rise))
            input.carbs = [MealCase.carbs(60, at: Self.at(600), createdAt: Self.at(600), id: "meal")]
            let atCreation = try Self.answer(input).1
            input.carbs = [MealCase.carbs(60, at: Self.at(60), createdAt: Self.at(600), id: "meal")]
            #expect(try Self.answer(input).1 == atCreation)
            input.carbs = [MealCase.carbs(60, at: Self.at(600), createdAt: Self.at(60), id: "meal")]
            #expect(try Self.answer(input).1 != atCreation)

            let equivalents = (1 ... 3).map {
                MealCase.carbs(5, at: Self.at(600 - 60 * Double($0)), createdAt: Self.at(600), id: "fpu-\($0)", isFPU: true)
            }
            let meal = MealCase.carbs(60, at: Self.at(600), createdAt: Self.at(600), id: "meal")
            input.carbs = [meal] + equivalents
            #expect(try Self.answer(input).1 == atCreation)
            input.carbs = equivalents + [meal]
            let equivalentFirst = try Self.answer(input).1
            #expect(equivalentFirst[0].marks.contains("5g(") && !equivalentFirst[0].marks.contains("60g"))
        }

        /// The last rewind starts the readings looked at, unless it is the newest record of the history.
        @Test func aRewindStartsTheReadingsUnlessItIsTheNewestRecord() throws {
            var input = try Self.plainCase(glucose: Self.readings(288) { 100 + $0 })
            input.pumpHistory = [Self.prime(119, id: "prime"), Self.rewind(120, id: "rewind")]
            let afterRewind = try Self.answer(input).1
            #expect(afterRewind.allSatisfy { $0.startsAtRewind && $0.deviations < 30 })

            input.pumpHistory = [Self.rewind(120, id: "rewind"), Self.prime(130, id: "prime")]
            let rewindNewest = try Self.answer(input).1
            #expect(rewindNewest.allSatisfy { !$0.startsAtRewind })
            #expect(rewindNewest.last.map { $0.deviations > 280 } == true)

            input.pumpHistory = [Self.prime(119, id: "prime"), Self.rewind(120, id: "rewind")]
            input.profile.rewindResetsAutosens = false
            #expect(try Self.answer(input).1.allSatisfy { !$0.startsAtRewind })
        }

        /// A minimum and maximum of 0 give a ratio of 0, and no adjusted ISF (`null`).
        @Test func aRatioOfZeroHasNoAdjustedISF() throws {
            var input = try Self.plainCase(glucose: Self.readings(144) { 100 + 2 * $0 })
            input.profile.autosensMin = 0
            input.profile.autosensMax = 0
            let (result, runs) = try Self.answer(input)
            #expect(result.ratio == 0 && result.newisf == nil)
            #expect(runs.map(\.newisf) == ["Infinity", "Infinity"])
        }

        /// With a high temp target counted, a reading can add two deviations and the oldest one only is taken
        /// off: the deviations outgrow the lookback.
        @Test func deviationsOutgrowTheLookbackWithAHighTempTarget() throws {
            var input = try Self.plainCase()
            input.profile.highTemptargetRaisesSensitivity = true
            input.tempTargets = [AutosensCase.tempTarget(140, at: Self.at(480), minutes: 480, id: "target")]
            let runs = try Self.answer(input).1
            try #require(runs.count == 2)
            #expect(runs[0].deviations > 96 + 48 && runs[1].deviations > 288 + 48)
        }

        // MARK: Generated cases

        /// A seed gives the same input every time, and the next seed another one.
        @Test func generatorIsDeterministic() throws {
            // the encoder's key order is not fixed
            func input(_ generator: AutosensCaseGenerator, _ seed: UInt64) throws -> Data {
                let text = try generator.make(seed: seed).javaScriptInput()
                let object = try JSONSerialization.jsonObject(with: Data(text.utf8))
                return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
            }
            for zoneIndex in Self.zones.indices {
                let generator = AutosensCaseGenerator(timeZone: try #require(TimeZone(identifier: Self.zones[zoneIndex])))
                for index in 0 ..< 10 {
                    let seed = UInt64(zoneIndex * 1_000_000 + index)
                    let first = try input(generator, seed)
                    #expect(try input(AutosensCaseGenerator(timeZone: generator.timeZone), seed) == first, "seed \(seed)")
                    #expect(try input(generator, seed + 1) != first, "seed \(seed)")
                }
            }
        }

        /// What `IAPSAlgorithm.autosens` in `timeZone` works out for each detection, as the bundle writes it to
        /// the log (`AutosensRunLog`); none when it does not detect or throws.
        static func swiftRunLogs(_ input: AutosensCase, timeZone: TimeZone) -> [AutosensRunLog] {
            var pass: Oref0.AutosensPass?
            _ = try? IAPSAlgorithm.autosens(
                profile: input.profile, glucose: input.glucose, pumpHistory: input.pumpHistory,
                basalProfile: input.basalProfile, carbs: input.carbs, tempTargets: input.tempTargets,
                clock: input.clock, timeZone: timeZone,
                detect: { inputs in
                    let made = try Oref0.autosensPass(inputs)
                    pass = made
                    return made.result(deviations:)
                }
            )
            guard let pass else { return [] }
            return [96, 288].map { lookback in
                let result = pass.result(deviations: lookback)
                return AutosensRunLog(
                    marks: pass.marks,
                    countsCarbs: countsCarbs(pass.marks),
                    deviations: result.deviations,
                    zerosAdded: result.zerosAdded,
                    startsAtRewind: pass.startsAtRewind,
                    verdict: result.median < 0 ? .sensitive : result.median > 0 ? .resistant : .normal,
                    limited: result.isLimited,
                    newisf: javaScriptText(result.newisf)
                )
            }
        }

        /// Whether the marks have one of carbs on board of 1 g or more (`<n>g`).
        static func countsCarbs(_ marks: String) -> Bool {
            // every mark ends in a character other than a digit, so a run of digits is one mark's number
            var digits = ""
            for character in marks {
                if character.isASCII, character.isNumber {
                    digits.append(character)
                    continue
                }
                if character == "g", let first = digits.first, first != "0" { return true }
                digits = ""
            }
            return false
        }

        /// A number as JavaScript writes it, for a whole number below 1e21 or one that is not finite.
        static func javaScriptText(_ value: Double) -> String {
            if value.isNaN { return "NaN" }
            if value.isInfinite { return value < 0 ? "-Infinity" : "Infinity" }
            if value == 0 { return "0" }
            return value == value.rounded() && abs(value) < 1E21 ? String(format: "%.0f", value) : "\(value)"
        }

        /// `IAPSAlgorithm.autosens` gives every generated case the bundle's answer exactly, or fails where the
        /// bundle fails or gives what the app cannot decode; with an answer, both detections write the same
        /// log: the marks of each reading, the deviations counted and the zeros added, the verdict, the limit
        /// and the adjusted ISF.
        @Test(arguments: zones.indices) func generatedCasesMatchTheBundle(zoneIndex: Int) throws {
            let zone = Self.zones[zoneIndex]
            let timeZone = try #require(TimeZone(identifier: zone))
            let cases = try Self.generated(zoneIndex: zoneIndex)
            try JavaScriptOracle.withLocalTimeZone(zone) { oracle in
                for (seed, input) in cases {
                    let label = "seed \(seed), \(zone), clock \(input.clock)"
                    let (outcome, runs) = try oracle.autosensWithLog(for: input)
                    if let mismatch = try oracle.autosensMismatch(
                        input,
                        javaScript: outcome,
                        timeZone: timeZone,
                        comparison: Self.exact
                    ) {
                        Issue.record("\(label): \(mismatch)")
                    }
                    guard outcome.autosens != nil, input.glucose.count >= 72 else { continue }
                    let swift = Self.swiftRunLogs(input, timeZone: timeZone)
                    #expect(swift.count == runs.count, "\(label)")
                    for (swiftRun, run) in zip(swift, runs) where swiftRun != run {
                        Issue.record("\(label): log differs, swift ≠ js:\n\(swiftRun)\n\(run)")
                    }
                }
            }
        }

        /// The script error the bundle reports for a case, nil for none: with 72 readings or more, a profile
        /// schedule with a rate under the minimum (the insulin history), or an empty pump schedule (its
        /// lookup, once a reading is looked at).
        static func expectedScriptError(_ input: AutosensCase) -> String? {
            guard input.glucose.count >= 72 else { return nil }
            if ProfileLookup.hasBasalRateBelowMinimum(input.profile.basalProfile) { return "bad basal schedule" }
            if input.basalProfile.isEmpty { return "rate" }
            return nil
        }

        /// The ratio as the bundle limits and rounds it, and the ISF adjusted by it.
        static func expectedRange(_ input: AutosensCase) -> ClosedRange<Double> {
            func rounded(_ value: Double) -> Double {
                (value * 100).roundHalfUp / 100
            }
            let low = rounded(input.profile.autosensMin)
            let high = rounded(input.profile.autosensMax)
            // the maximum is applied last
            return min(low, high) ... high
        }

        /// The bundle answers every generated case with an `Autosens` the model holds whole, or fails as
        /// `expectedScriptError` says (an empty pump schedule may still give an answer). The ratio is within
        /// the limits, 2 decimals, the adjusted ISF the profile's divided by it, whole; with fewer than 72
        /// readings the Swift wrapper gives the same answer.
        @Test(arguments: zones.indices) func generatedCasesDecodeOrFailAsEnumerated(zoneIndex: Int) throws {
            let zone = Self.zones[zoneIndex]
            let timeZone = try #require(TimeZone(identifier: zone))
            let cases = try Self.generated(zoneIndex: zoneIndex)
            try JavaScriptOracle.withLocalTimeZone(zone) { oracle in
                var answered = 0
                for (seed, input) in cases {
                    let label = "seed \(seed), \(zone), clock \(input.clock)"
                    let expected = Self.expectedScriptError(input)
                    switch try oracle.autosens(for: input) {
                    case let .scriptError(reason):
                        #expect(expected.map { reason.contains($0) } == true, "\(label): script_error \(reason)")
                    case let .undecodable(reason, text):
                        Issue.record("\(label): the app cannot decode \(text): \(reason)")
                    case let .autosens(result, text):
                        answered += 1
                        #expect(expected == nil || expected == "rate", "\(label): an answer, not \(expected ?? "")")
                        let different = try Self.fidelity.differences(OracleJSON.encoder.encode(result), Data(text.utf8))
                        if !different.isEmpty {
                            let shown = different.prefix(6).map(\.description).joined(separator: "; ")
                            Issue.record("\(label): \(different.count) value(s) change, model ≠ bundle: \(shown)")
                        }
                        let ratio = result.ratio.double
                        if input.glucose.count < 72 {
                            #expect(ratio == 1 && result.newisf == nil, "\(label)")
                            if let mismatch = try oracle.autosensMismatch(input, timeZone: timeZone, comparison: Self.exact) {
                                Issue.record("\(label): \(mismatch)")
                            }
                            continue
                        }
                        #expect(Self.expectedRange(input).contains(ratio), "\(label): ratio \(ratio)")
                        #expect((ratio * 100).rounded() / 100 == ratio, "\(label): ratio \(ratio)")
                        let newisf = ratio == 0 ? nil : (input.profile.sens / ratio).roundHalfUp
                        #expect(result.newisf.map(\.double) == newisf, "\(label): newisf \(String(describing: result.newisf))")
                    }
                }
                #expect(answered >= Self.casesPerZone * 3 / 4)
            }
        }

        // MARK: Paths

        /// Milliseconds since 1970 as the bundle reads the instant from its JSON text.
        static func milliseconds(_ date: Date) -> Double {
            date.millisecondsAsEncoded
        }

        /// Whether a temp target above 100 mg/dL counts at some reading, the newest started first.
        static func hasHighTempTarget(_ input: AutosensCase) -> Bool {
            let newestFirst = input.tempTargets.enumerated()
                .sorted { ($1.element.createdAt, $0.offset) < ($0.element.createdAt, $1.offset) }
                .map(\.element)
            return input.glucose.contains { reading in
                let time = Double(reading.date)
                for target in newestFirst {
                    let start = milliseconds(target.createdAt)
                    guard time >= start else { continue }
                    if target.duration == 0 { return false }
                    if time < start + target.duration.double * 60000 {
                        let average = ((target.targetTop?.double ?? .nan) + (target.targetBottom?.double ?? .nan)) / 2
                        return average > 100
                    }
                }
                return false
            }
        }

        static func paths(
            of input: AutosensCase,
            outcome: JavaScriptOracle.AutosensOutcome,
            runs: [AutosensRunLog],
            timeZone: TimeZone
        ) -> Set<String>
        {
            var paths: Set<String> = []
            func reach(_ path: String, _ reached: Bool) {
                if reached { paths.insert(path) }
            }
            let now = milliseconds(input.clock)
            let profile = input.profile

            // glucose
            let glucose = input.glucose
            let dates = glucose.map { Double($0.date) }
            let gaps = zip(dates, dates.dropFirst()).map { ($0 - $1) / 60000 }
            reach("fewer than 72 readings", glucose.count < 72)
            reach("a day of readings", dates.last.map { now - $0 > 23 * 3_600_000 } == true)
            reach("a few hours of readings", glucose.count >= 72 && dates.last.map { now - $0 < 21 * 3_600_000 } == true)
            reach("error code among the readings", glucose.dropFirst().contains { ($0.glucose ?? 0) < 39 })
            reach("reading of 39", glucose.contains { $0.glucose == 39 })
            reach("manual reading", glucose.contains { $0.type == "Manual" })
            reach("readings under 2 minutes apart", gaps.contains { $0 >= 0 && $0 <= 2 })
            reach("readings out of order", gaps.contains { $0 < 0 })
            reach("gap over 30 minutes", gaps.contains { $0 > 30 })
            reach("newest reading ahead of the clock", (dates.first ?? 0) > now)
            if let newest = dates.first, let oldest = dates.last {
                let offset = { timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: $0 / 1000)) }
                reach("readings across a DST change", offset(newest) != offset(oldest))
            }

            // carbs
            let carbs = input.carbs
            reach("carb entries", carbs.contains { $0.carbs >= 1 })
            reach("carb entry eaten before it was created", carbs.contains { ($0.actualDate ?? $0.createdAt) < $0.createdAt })
            reach("fat and protein equivalents", carbs.contains { $0.isFPU == true })
            reach("carbs under 1 g", carbs.contains { $0.carbs > 0 && $0.carbs < 1 })
            let created = carbs.map { milliseconds($0.createdAt) }
            reach(
                "carb entries created under 2 s apart",
                created.indices.contains { index in created[..<index].contains { abs($0 - created[index]) < 2000 } }
            )
            reach("noCarbs", profile.iaps.noCarbs && carbs.contains { $0.carbs >= 1 })

            // insulin
            let history = input.pumpHistory
            let boluses = history.filter { $0.type == .bolus }.map(\.timestamp).sorted()
            reach("boluses under 5 minutes apart", zip(boluses, boluses.dropFirst()).contains { $1.timeIntervalSince($0) < 300 })
            reach("temp basals", history.contains { $0.type == .tempBasal })
            reach("suspensions, suspend_zeros_iob on", profile.suspendZerosIOB && history.contains { $0.type == .pumpSuspend })
            let rewinds = history.dropFirst().contains { $0.type == .rewind }
            reach("rewind, resets autosens", profile.rewindResetsAutosens && rewinds)
            reach("rewind as the newest record", profile.rewindResetsAutosens && history.first?.type == .rewind)
            reach("rewind, rewind_resets_autosens off", !profile.rewindResetsAutosens && rewinds)
            reach("exercise mode with a temp target set", profile.exerciseMode && profile.temptargetSet == true)
            let override = profile.dynamicVariables
            reach("override scales basal", override.useOverride && override.overridePercentage != 100 && override.basal)
            reach(
                "pump schedule other than the profile's",
                !input.basalProfile.isEmpty && input.basalProfile.map(\.rate) != profile.basalProfile.map(\.rate)
            )
            reach("pump schedule with a rate under the minimum", ProfileLookup.hasBasalRateBelowMinimum(input.basalProfile))

            // temp targets
            let targets = input.tempTargets
            let countsTargets = profile.highTemptargetRaisesSensitivity || profile.exerciseMode
            reach("temp targets counted", countsTargets && !targets.isEmpty)
            reach("high temp target counted", countsTargets && hasHighTempTarget(input))
            reach("low temp target", targets.contains { ($0.targetBottom ?? 100) < 100 && $0.duration > 0 })
            reach("cancel marker", targets.contains { $0.duration == 0 })
            reach("temp target ahead of the clock", targets.contains { $0.createdAt > input.clock })
            reach("temp target without targets", targets.contains { $0.targetTop == nil })
            reach("temp targets not newest first", zip(targets, targets.dropFirst()).contains { $0.createdAt < $1.createdAt })
            let enacted = targets.filter { $0.duration > 0 }.sorted { $0.createdAt < $1.createdAt }
            reach(
                "overlapping temp targets without a cancel marker",
                enacted.indices.dropFirst().contains { index in
                    let start = enacted[index].createdAt
                    let running = enacted[..<index].contains { $0.createdAt.addingTimeInterval($0.duration.double * 60) > start }
                    let cancelled = targets
                        .contains { $0.duration == 0 && $0.createdAt < start && start.timeIntervalSince($0.createdAt) < 2 }
                    return running && !cancelled
                }
            )

            // limits
            reach("autosens_min above autosens_max", profile.autosensMin > profile.autosensMax)
            reach("autosens_min 0", profile.autosensMin == 0)

            // what the bundle gives
            switch outcome {
            case let .scriptError(reason):
                reach("script error: profile schedule", reason.contains("bad basal schedule"))
                reach("script error: empty pump schedule", reason.contains("rate"))
            case .undecodable:
                break
            case let .autosens(result, _):
                reach("ratio 0, no adjusted ISF", result.ratio == 0 && result.newisf == nil)
            }
            let marks = runs.map(\.marks).joined()
            reach("carbs counted", runs.contains(where: \.countsCarbs))
            reach("carb absorption excluded", marks.contains("("))
            reach("unannounced meal excluded", marks.contains("u("))
            reach("reading without a valid value", marks.contains("!"))
            reach("deviations beyond the lookback", runs.count == 2 && (runs[0].deviations > 96 || runs[1].deviations > 288))
            reach("zeros added", runs.contains { $0.zerosAdded > 0 })
            reach("no deviations", runs.contains { $0.deviations == 0 })
            reach("ratio limited", runs.contains(where: \.limited))
            reach("sensitivity detected", runs.contains { $0.verdict == .sensitive })
            reach("resistance detected", runs.contains { $0.verdict == .resistant })
            reach("sensitivity normal", runs.contains { $0.verdict == .normal })
            reach("the two detections differ", runs.count == 2 && runs[0].newisf != runs[1].newisf)
            return paths
        }

        static let pathNames = [
            "fewer than 72 readings", "a day of readings", "a few hours of readings", "error code among the readings",
            "reading of 39", "manual reading", "readings under 2 minutes apart", "readings out of order",
            "gap over 30 minutes", "newest reading ahead of the clock", "readings across a DST change",
            "carb entries", "carb entry eaten before it was created", "fat and protein equivalents", "carbs under 1 g",
            "carb entries created under 2 s apart", "noCarbs",
            "boluses under 5 minutes apart", "temp basals", "suspensions, suspend_zeros_iob on", "rewind, resets autosens",
            "rewind as the newest record", "rewind, rewind_resets_autosens off", "exercise mode with a temp target set",
            "override scales basal", "pump schedule other than the profile's", "pump schedule with a rate under the minimum",
            "temp targets counted", "high temp target counted", "low temp target", "cancel marker",
            "temp target ahead of the clock", "temp target without targets", "temp targets not newest first",
            "overlapping temp targets without a cancel marker",
            "autosens_min above autosens_max", "autosens_min 0",
            "script error: profile schedule", "script error: empty pump schedule", "ratio 0, no adjusted ISF",
            "carbs counted", "carb absorption excluded", "unannounced meal excluded", "reading without a valid value",
            "deviations beyond the lookback", "zeros added", "no deviations", "ratio limited", "sensitivity detected",
            "resistance detected", "sensitivity normal", "the two detections differ"
        ]

        /// The generated cases of all zones reach every path of the survey, the bundle's answers included; both
        /// detections of every answer look at the readings alike.
        @Test func generatedCasesReachEveryPath() throws {
            var counts: [String: Int] = [:]
            for zoneIndex in Self.zones.indices {
                let timeZone = try #require(TimeZone(identifier: Self.zones[zoneIndex]))
                let cases = try Self.generated(zoneIndex: zoneIndex)
                try JavaScriptOracle.withLocalTimeZone(Self.zones[zoneIndex]) { oracle in
                    for (seed, input) in cases {
                        let (outcome, runs) = try oracle.autosensWithLog(for: input)
                        if runs.count == 2 {
                            #expect(runs[0].marks == runs[1].marks, "seed \(seed)")
                        }
                        for path in Self.paths(of: input, outcome: outcome, runs: runs, timeZone: timeZone) {
                            counts[path, default: 0] += 1
                        }
                    }
                }
            }
            for path in Self.pathNames {
                #expect(counts[path] ?? 0 > 0, "\(path)")
            }
            #expect(Set(counts.keys).isSubset(of: Set(Self.pathNames)))
        }
    }
#endif
