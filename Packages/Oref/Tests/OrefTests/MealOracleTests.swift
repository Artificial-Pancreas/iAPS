#if canImport(JavaScriptCore)
    import Foundation
    import JavaScriptCore
    @testable import OrefCore
    @testable import OrefIAPS
    import OrefModels
    import Testing

    /// The shipped JavaScript's `meal` through the oracle, what the app's model makes of its answer, and
    /// `IAPSAlgorithm.meal` against it. Serialized: the JavaScript reads the process's time zone, which these
    /// tests switch.
    @Suite(.serialized) struct MealOracleTests {
        static let zones = IOBOracleTests.zones

        static let casesPerZone = 50

        static func generated(zoneIndex: Int) throws -> [(seed: UInt64, input: MealCase)] {
            let generator = MealCaseGenerator(timeZone: try #require(TimeZone(identifier: zones[zoneIndex])))
            return (0 ..< casesPerZone).map { index in
                let seed = UInt64(zoneIndex * 1_000_000 + index)
                return (seed, generator.make(seed: seed))
            }
        }

        // MARK: Plain cases

        static let noon = ProfileCase.instant("2026-06-10T12:00:00Z")

        /// Readings every `every` minutes back from `newestAge` minutes before noon, newest first.
        static func readings(
            _ count: Int,
            every minutes: Double = 5,
            newestAge: Double = 0,
            value: (Int) -> Int = { 180 - 2 * $0 + $0 % 3 }
        ) -> [OrefGlucoseRecord] {
            (0 ..< count).map { index in
                MealCase.reading(at: noon.addingTimeInterval(-(newestAge + Double(index) * minutes) * 60), glucose: value(index))
            }
        }

        static func meal(_ carbs: Decimal, minutesAgo: Double, id: String) -> CarbsEntry {
            let at = noon.addingTimeInterval(-minutesAgo * 60)
            return MealCase.carbs(carbs, at: at, createdAt: at, id: id)
        }

        /// 1 U/h all day, ISF 50, carb ratio 10, a 4 U bolus 50 minutes before noon, 6 h of readings.
        static func plainCase(carbs: [CarbsEntry], glucose: [OrefGlucoseRecord] = readings(72)) throws -> MealCase {
            let profile = try IOBCase.plainProfile(clock: noon, timeZone: .gmt)
            return MealCase(
                profile: profile,
                pumpHistory: [PumpHistoryEvent(
                    id: "bolus", type: .bolus, timestamp: noon.addingTimeInterval(-50 * 60), isMutable: false, amount: 4,
                    duration: 1, isSMB: false, isExternal: false
                )],
                basalProfile: profile.basalProfile,
                carbs: carbs,
                glucose: glucose,
                clock: noon
            )
        }

        /// The bundle's answer; an issue is recorded unless `IAPSAlgorithm.meal` gives the same.
        static func answer(
            _ input: MealCase,
            zone: String = "UTC",
            sourceLocation: SourceLocation = #_sourceLocation
        ) throws -> JavaScriptOracle.MealOutcome {
            expectMealMatchesJavaScript(input, zone: zone, sourceLocation: sourceLocation)
            return try JavaScriptOracle.withLocalTimeZone(zone) { try $0.meal(for: input) }
        }

        static func recentCarbs(
            _ input: MealCase,
            zone: String = "UTC",
            sourceLocation: SourceLocation = #_sourceLocation
        ) throws -> (RecentCarbs, String) {
            let outcome = try answer(input, zone: zone, sourceLocation: sourceLocation)
            guard case let .recentCarbs(recentCarbs, text) = outcome else {
                throw JavaScriptOracle.OracleError(message: "no answer: \(outcome)")
            }
            return (recentCarbs, text)
        }

        /// One meal of 40 g half an hour ago.
        @Test func oneMeal() throws {
            let input = try Self.plainCase(carbs: [Self.meal(40, minutesAgo: 30, id: "meal")])
            let (result, _) = try Self.recentCarbs(input)
            #expect(try input.swiftMeal(timeZone: .gmt).mealCOB == result.mealCOB)
            #expect(result.carbs == 40)
            #expect(result.nsCarbs == 40)
            #expect(result.bwCarbs == 0 && result.journalCarbs == 0 && !result.bwFound)
            #expect(result.mealCOB > 0 && result.mealCOB < 40)
            #expect(result.lastCarbTime == Self.noon.addingTimeInterval(-30 * 60).timeIntervalSince1970 * 1000)
            #expect(result.currentDeviation != nil)
            #expect(!result.allDeviations.isEmpty)
            #expect(result.allDeviations.allSatisfy { $0 == $0.rounded() })
        }

        // MARK: Numbers

        /// `toFixed2` gives what the bundle's engine writes with 2 decimals and reads back, for exact ties
        /// (eighths), values a few units of the last place from a tie (an eighth less a rounded hundredth), thirds
        /// of eighths and other numbers, signed.
        @Test func toFixed2MatchesTheEngine() throws {
            var values: [Double] = []
            for eighths in -4000 ... 4000 {
                let eighth = Double(eighths) / 8
                values.append(eighth)
                values.append(eighth / 3)
                for hundredths in [1, 3, 7, 13, 51, 99] {
                    values.append(eighth - Double(hundredths) / 100)
                    values.append(eighth + Double(hundredths) / 100)
                }
            }
            var rng = SeededGenerator(seed: 0x70F1)
            for _ in 0 ..< 20000 {
                values.append(Double.random(in: -500 ... 500, using: &rng))
                values.append(Double.random(in: -50000 ... 50000, using: &rng).rounded() / 1000)
            }
            let oracle = try JavaScriptOracle()
            let text = String(decoding: try JSONEncoder().encode(values), as: UTF8.self)
            let written = try oracle.string("JSON.stringify(\(text).map(x => x.toFixed(2)))")
            let expected = try JSONDecoder().decode([String].self, from: Data(written.utf8))
            try #require(expected.count == values.count)
            var differing = 0
            for (value, text) in zip(values, expected) {
                let number = try #require(Double(text))
                if value.toFixed2 != number || value.toFixed2.sign != number.sign {
                    differing += 1
                    if differing <= 5 { Issue.record("\(value): \(value.toFixed2) ≠ \(text)") }
                }
            }
            #expect(differing == 0)
        }

        // MARK: Carb order

        /// Of two entries under 2 s apart, the first in the list counts and the other is left out. The
        /// wrapper's sort by `created_at` keeps the list's order: sorted newest first, the later entry would
        /// count both times.
        @Test func ofEntriesUnder2SecondsApartTheFirstInTheListCounts() throws {
            let earlier = Self.meal(40, minutesAgo: 30, id: "earlier")
            let later = Self.meal(15, minutesAgo: 30 - 1.0 / 60, id: "later")
            let (earlierFirst, _) = try Self.recentCarbs(Self.plainCase(carbs: [earlier, later]))
            let (laterFirst, _) = try Self.recentCarbs(Self.plainCase(carbs: [later, earlier]))
            #expect(earlierFirst.carbs == 40)
            #expect(laterFirst.carbs == 15)
            #expect(try Self.plainCase(carbs: [later, earlier]).swiftMeal(timeZone: .gmt).carbs == 15)
            #expect(earlierFirst.lastCarbTime == Self.noon.addingTimeInterval(-30 * 60).timeIntervalSince1970 * 1000)
        }

        /// Entries 2 s apart or more: the answer is the same in any order.
        @Test func entriesApartGiveTheSameAnswerInAnyOrder() throws {
            let meals = [
                Self.meal(40, minutesAgo: 30, id: "a"), Self.meal(10, minutesAgo: 30 + 2.0 / 60, id: "b"),
                Self.meal(25, minutesAgo: 140, id: "c"), Self.meal(5, minutesAgo: -20, id: "ahead")
            ]
            let (_, text) = try Self.recentCarbs(Self.plainCase(carbs: meals))
            for order in [Array(meals.reversed()), [meals[2], meals[0], meals[3], meals[1]]] {
                #expect(try Self.recentCarbs(Self.plainCase(carbs: order)).1 == text)
            }
        }

        /// Generated cases with their carb entries reversed and shuffled: the same answer whenever no two
        /// entries of 1 g or more are under 2 s apart; some of the others differ.
        @Test func generatedCarbOrderMattersOnlyForEntriesUnder2SecondsApart() throws {
            var differing = 0
            for zoneIndex in [0, 2] {
                let cases = try Self.generated(zoneIndex: zoneIndex).filter { $0.input.carbs.count > 1 }
                try JavaScriptOracle.withLocalTimeZone(Self.zones[zoneIndex]) { oracle in
                    for (seed, input) in cases {
                        var rng = SeededGenerator(seed: seed)
                        let text = try oracle.meal(for: input).text
                        let close = Self.hasEntriesUnder2SecondsApart(input)
                        for carbs in [Array(input.carbs.reversed()), input.carbs.shuffled(using: &rng)] {
                            var reordered = input
                            reordered.carbs = carbs
                            let other = try oracle.meal(for: reordered).text
                            let timeZone = try #require(TimeZone(identifier: Self.zones[zoneIndex]))
                            if let mismatch = try oracle.mealMismatch(reordered, timeZone: timeZone, comparison: Self.exact) {
                                Issue.record("seed \(seed), reordered: \(mismatch)")
                            }
                            if close {
                                differing += other == text ? 0 : 1
                            } else {
                                #expect(other == text, "seed \(seed): the order changed the answer")
                            }
                        }
                    }
                }
            }
            #expect(differing > 0)
        }

        // MARK: Glucose

        /// The newest reading an error code: it is averaged with the first valid reading, in the input's own
        /// record, once per absorption pass. So the deviations change with the number of carb entries in the
        /// window (one pass each, then the last), not with entries outside it.
        @Test func anErrorCodeAsTheNewestReadingIsAveragedOncePerPass() throws {
            var glucose = Self.readings(72)
            glucose[0] = MealCase.reading(at: Self.noon, glucose: 38)
            let (none, _) = try Self.recentCarbs(Self.plainCase(carbs: [], glucose: glucose))
            let (ahead, _) = try Self
                .recentCarbs(Self.plainCase(carbs: [Self.meal(30, minutesAgo: -30, id: "ahead")], glucose: glucose))
            let (one, _) = try Self
                .recentCarbs(Self.plainCase(carbs: [Self.meal(30, minutesAgo: 30, id: "one")], glucose: glucose))
            let (two, _) = try Self.recentCarbs(Self.plainCase(
                carbs: [Self.meal(30, minutesAgo: 30, id: "one"), Self.meal(20, minutesAgo: 90, id: "two")], glucose: glucose
            ))
            #expect(none.allDeviations == ahead.allDeviations)
            #expect(none.currentDeviation == ahead.currentDeviation)
            #expect(none.allDeviations != one.allDeviations)
            #expect(none.currentDeviation != one.currentDeviation)
            // after one averaging the record is a valid reading
            #expect(one.allDeviations == two.allDeviations)
        }

        /// An error code of 0 as the newest reading, a low reading after it, no carbs: the average is still
        /// under 39, the current deviation is missing and the slopes are NaN, which the app cannot decode.
        /// With a carb entry in the window the record was averaged once before, and the answer decodes.
        @Test func anErrorCodeAndALowReadingLeaveTheSlopesNaN() throws {
            var glucose = Self.readings(72) { 60 + $0 }
            glucose[0] = MealCase.reading(at: Self.noon, glucose: 0)
            let outcome = try Self.answer(Self.plainCase(carbs: [], glucose: glucose))
            guard case let .undecodable(_, text) = outcome else {
                Issue.record("decoded: \(outcome)")
                return
            }
            #expect(text.contains("\"slopeFromMaxDeviation\":null"))
            #expect(text.contains("\"currentDeviation\":null"))
            #expect(throws: IAPSMealError.notANumber(field: "slopeFromMaxDeviation")) {
                try Self.plainCase(carbs: [], glucose: glucose).swiftMeal(timeZone: .gmt)
            }
            let (withMeal, _) = try Self
                .recentCarbs(Self.plainCase(carbs: [Self.meal(30, minutesAgo: 30, id: "meal")], glucose: glucose))
            #expect(withMeal.currentDeviation != nil)
        }

        /// Fewer than 4 readings: no carbs on board; the answer also has a `reason` the model drops.
        @Test func fewerThanFourReadingsHaveNoCarbsOnBoard() throws {
            let (result, text) = try Self.recentCarbs(Self.plainCase(
                carbs: [Self.meal(40, minutesAgo: 30, id: "meal")], glucose: Self.readings(3)
            ))
            #expect(result.mealCOB == 0)
            #expect(result.carbs == 40)
            #expect(text.contains("\"reason\":\"not enough glucose data to calculate carb absorption\""))
            let swift = try Self.plainCase(carbs: [Self.meal(40, minutesAgo: 30, id: "meal")], glucose: Self.readings(3))
                .swiftMeal(timeZone: .gmt)
            #expect(swift.mealCOB == 0 && swift.carbs == 40)
        }

        /// The newest reading more than 45 minutes old: no deviations, so no carbs on board.
        @Test func noReadingInTheLast45MinutesHasNoCarbsOnBoard() throws {
            let (result, _) = try Self.recentCarbs(Self.plainCase(
                carbs: [Self.meal(40, minutesAgo: 30, id: "meal")], glucose: Self.readings(72, newestAge: 50)
            ))
            #expect(result.mealCOB == 0)
            #expect(result.currentDeviation == nil)
            #expect(result.allDeviations.isEmpty)
        }

        // MARK: Insulin

        /// An override that scales basal changes nothing: the temp basals count against the schedule as set.
        @Test func anOverrideDoesNotScaleTheSchedule() throws {
            var input = try Self.plainCase(carbs: [Self.meal(40, minutesAgo: 30, id: "meal")])
            input.pumpHistory += [
                PumpHistoryEvent(
                    id: "temp", type: .tempBasalDuration, timestamp: Self.noon.addingTimeInterval(-100 * 60), durationMin: 90
                ),
                PumpHistoryEvent(
                    id: "_temp", type: .tempBasal, timestamp: Self.noon.addingTimeInterval(-100 * 60), rate: 3, temp: .absolute
                )
            ]
            let (_, plain) = try Self.recentCarbs(input)
            input.profile.dynamicVariables.useOverride = true
            input.profile.dynamicVariables.overridePercentage = 50
            input.profile.dynamicVariables.basal = true
            #expect(try Self.recentCarbs(input).1 == plain)
            #expect(IAPSAlgorithm.mealSettings(profile: input.profile).insulin.basalSchedule.map(\.rate) == [1])
        }

        // MARK: Generated cases

        /// A seed gives the same input every time, and the next seed another one.
        @Test func generatorIsDeterministic() throws {
            // the encoder's key order is not fixed
            func input(_ generator: MealCaseGenerator, _ seed: UInt64) throws -> Data {
                let text = try generator.make(seed: seed).javaScriptInput()
                let object = try JSONSerialization.jsonObject(with: Data(text.utf8))
                return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
            }
            for zoneIndex in Self.zones.indices {
                let generator = MealCaseGenerator(timeZone: try #require(TimeZone(identifier: Self.zones[zoneIndex])))
                for index in 0 ..< 10 {
                    let seed = UInt64(zoneIndex * 1_000_000 + index)
                    let first = try input(generator, seed)
                    #expect(try input(MealCaseGenerator(timeZone: generator.timeZone), seed) == first, "seed \(seed)")
                    #expect(try input(generator, seed + 1) != first, "seed \(seed)")
                }
            }
        }

        /// The script error the bundle reports for a case, nil for none: a carb ratio under 0.1, an empty
        /// pump schedule (the wrapper), a profile schedule with a rate under the minimum (the insulin history).
        static func expectedScriptError(_ input: MealCase) -> String? {
            if !(input.profile.carbRatio >= 0.1) { return "carb_ratio" }
            if input.basalProfile.isEmpty { return "bad basalprofile_data" }
            if ProfileLookup.hasBasalRateBelowMinimum(input.profile.basalProfile) { return "bad basal schedule" }
            return nil
        }

        /// Whether the answer may be one the app cannot decode: only with an error code as the newest reading
        /// (`anErrorCodeAndALowReadingLeaveTheSlopesNaN`).
        static func mayBeUndecodable(_ input: MealCase) -> Bool {
            (input.glucose.first?.glucose ?? 0) < 39
        }

        /// Numbers exactly; the `reason` the model has no place for is left out.
        static let fidelity = JSONComparison(tolerance: .absolute(0), ignoredPaths: ["reason"], dateTolerance: 0)

        /// Numbers exactly; the `reason` the model has no place for is left out.
        static let exact = fidelity

        /// Every field: `IAPSAlgorithm.meal` gives the bundle's JSON, and fails exactly where the bundle fails or
        /// gives what the app cannot decode.
        @Test(arguments: zones.indices) func generatedCasesMatchTheBundle(zoneIndex: Int) throws {
            let zone = Self.zones[zoneIndex]
            let timeZone = try #require(TimeZone(identifier: zone))
            let cases = try Self.generated(zoneIndex: zoneIndex)
            try JavaScriptOracle.withLocalTimeZone(zone) { oracle in
                for (seed, input) in cases {
                    if let mismatch = try oracle.mealMismatch(input, timeZone: timeZone, comparison: Self.exact) {
                        Issue.record("seed \(seed), \(zone), clock \(input.clock): \(mismatch)")
                    }
                }
            }
        }

        /// The bundle answers every generated case with a `RecentCarbs` the model holds whole, or fails as
        /// `expectedScriptError` / `mayBeUndecodable` say.
        @Test(arguments: zones.indices) func generatedCasesDecodeOrFailAsEnumerated(zoneIndex: Int) throws {
            let cases = try Self.generated(zoneIndex: zoneIndex)
            try JavaScriptOracle.withLocalTimeZone(Self.zones[zoneIndex]) { oracle in
                var answered = 0
                for (seed, input) in cases {
                    let label = "seed \(seed), \(Self.zones[zoneIndex]), clock \(input.clock)"
                    let expected = Self.expectedScriptError(input)
                    switch try oracle.meal(for: input) {
                    case let .scriptError(reason):
                        #expect(expected.map { reason.contains($0) } == true, "\(label): script_error \(reason)")
                    case let .undecodable(reason, text):
                        #expect(expected == nil, "\(label): an answer, not the script error")
                        #expect(Self.mayBeUndecodable(input) && reason.contains("slopeFrom"), "\(label): \(reason) \(text)")
                    case let .recentCarbs(result, text):
                        answered += 1
                        #expect(expected == nil, "\(label): an answer, not the script error \(expected ?? "")")
                        let different = try Self.fidelity.differences(OracleJSON.encoder.encode(result), Data(text.utf8))
                        if !different.isEmpty {
                            let shown = different.prefix(6).map(\.description).joined(separator: "; ")
                            Issue.record("\(label): \(different.count) value(s) change, model ≠ bundle: \(shown)")
                        }
                        #expect(Self.keepsScale(result), "\(label): more digits than the bundle rounds to")
                        #expect(result.mealCOB <= input.profile.maxCOB.rounded(), "\(label): COB above maxCOB")
                    }
                }
                #expect(answered >= Self.casesPerZone * 3 / 4)
            }
        }

        /// The bundle rounds carbs and slopes to 3 decimals, deviations to 2, COB and each of
        /// `allDeviations` to whole numbers.
        static func keepsScale(_ result: RecentCarbs) -> Bool {
            func scale(_ value: Double, _ digits: Double) -> Bool {
                let factor = pow(10, digits)
                return (value * factor).rounded() / factor == value
            }
            return [result.carbs, result.nsCarbs, result.bwCarbs, result.journalCarbs].allSatisfy { scale($0, 3) }
                && scale(result.mealCOB, 0)
                && [result.currentDeviation ?? 0, result.maxDeviation, result.minDeviation].allSatisfy { scale($0, 2) }
                && [result.slopeFromMaxDeviation, result.slopeFromMinDeviation].allSatisfy { scale($0, 3) }
                && result.allDeviations.allSatisfy { scale($0, 0) }
        }

        // MARK: Paths

        /// Milliseconds since 1970 as the bundle reads the instant from its JSON text.
        static func milliseconds(_ date: Date) -> Double {
            date.millisecondsAsEncoded
        }

        /// The entries of 1 g or more the bundle reads, temporary carbs first: meal time and grams.
        static func carbEntries(_ input: MealCase) -> [(time: Double, carbs: Decimal)] {
            guard !input.profile.iaps.noCarbs else { return [] }
            var entries = input.carbs
            if let temporary = input.temporaryCarbs, temporary.carbs > 0 {
                entries.insert(temporary, at: 0)
            }
            return entries.filter { $0.carbs >= 1 }.map { (Self.milliseconds(MealCase.mealTime($0)), $0.carbs) }
        }

        static func hasEntriesUnder2SecondsApart(_ input: MealCase) -> Bool {
            let times = carbEntries(input).map(\.time)
            return times.indices.contains { index in times[..<index].contains { abs($0 - times[index]) < 2000 } }
        }

        /// How long an entry counts, milliseconds: 3 to 12 hours, 6 unless set.
        static func absorptionTime(_ input: MealCase) -> Double {
            min(12, max(3, input.profile.maxMealAbsorptionTime ?? 6)) * 3_600_000
        }

        /// Grams in the window, of the entries not dropped as under 2 s from an earlier one in the list.
        static func carbsInWindow(_ input: MealCase) -> Decimal {
            let now = milliseconds(input.clock)
            var kept: [Double] = []
            var total: Decimal = 0
            for entry in carbEntries(input) where !kept.contains(where: { abs($0 - entry.time) < 2000 }) {
                kept.append(entry.time)
                if entry.time > now - absorptionTime(input), entry.time <= now { total += entry.carbs }
            }
            return total
        }

        static func paths(of input: MealCase, outcome: JavaScriptOracle.MealOutcome, timeZone: TimeZone) -> Set<String> {
            var paths: Set<String> = []
            func reach(_ path: String, _ reached: Bool) {
                if reached { paths.insert(path) }
            }
            let now = milliseconds(input.clock)
            let entries = carbEntries(input)
            let absorptionTime = absorptionTime(input)
            let inWindow = entries.filter { $0.time > now - absorptionTime && $0.time <= now }

            // carbs
            reach("noCarbs", input.profile.iaps.noCarbs && input.carbs.contains { $0.carbs >= 1 })
            reach("no carb entry in the window", inWindow.isEmpty)
            reach("one carb entry in the window", inWindow.count == 1)
            reach("several carb entries in the window", inWindow.count > 2)
            reach("carb entry ahead of the clock", entries.contains { $0.time > now })
            reach("carb entry at the clock", entries.contains { $0.time == now })
            let windowStart = now - 6 * 3_600_000
            reach("carb entry counted past 6 h", inWindow.contains { $0.time <= windowStart })
            reach("carb entry left out within 6 h", entries.contains { $0.time > windowStart && $0.time <= now - absorptionTime })
            reach("absorption time under 3 h", (input.profile.maxMealAbsorptionTime ?? 6) < 3)
            reach("absorption time over 12 h", (input.profile.maxMealAbsorptionTime ?? 6) > 12)
            reach(
                "carb entry 6 h before the clock",
                absorptionTime == 6 * 3_600_000 && entries.contains { $0.time <= windowStart && $0.time >= windowStart - 1 }
            )
            reach(
                "carb entry 1 ms inside 6 h",
                absorptionTime == 6 * 3_600_000 && entries.contains { $0.time > windowStart && $0.time <= windowStart + 2 }
            )
            reach("carb entry older than 6 h", entries.contains { $0.time < now - 6 * 3_600_000 })
            reach("carbs under 1 g", input.carbs.contains { $0.carbs > 0 && $0.carbs < 1 })
            reach("carbs of 0 g", input.carbs.contains { $0.carbs == 0 })
            reach("fractional carbs", entries.contains { $0.carbs.double != $0.carbs.double.rounded() })
            reach("carb entry without actualDate", input.carbs.contains { $0.actualDate == nil })
            reach(
                "carb entry eaten before it was created",
                input.carbs.contains { ($0.actualDate ?? $0.createdAt) < $0.createdAt }
            )
            reach("fat and protein equivalents", input.carbs.contains { $0.isFPU == true })
            reach("carb entries under 2 s apart", hasEntriesUnder2SecondsApart(input))
            reach("carb entries of one instant", Set(entries.map(\.time)).count < entries.count)
            reach(
                "carb entries exactly 2 s apart",
                entries.contains { entry in entries.contains { $0.time - entry.time == 2000 } }
            )
            reach(
                "carb entries not in creation order",
                zip(input.carbs, input.carbs.dropFirst()).contains { $0.createdAt < $1.createdAt }
            )
            reach("temporary carbs", (input.temporaryCarbs?.carbs ?? 0) >= 1)
            reach("temporary carbs of 0 g", input.temporaryCarbs?.carbs == 0)

            // glucose
            let glucose = input.glucose
            let dates = glucose.map { Double($0.date) }
            let gaps = zip(dates, dates.dropFirst()).map { ($0 - $1) / 60000 }
            reach("fewer than 4 readings", glucose.count < 4)
            reach("readings 4.5 to 8 minutes apart", gaps.contains { $0 >= 4.5 && $0 <= 8 })
            reach("gap over 8 minutes", gaps.contains { $0 > 8 && $0 <= 240 })
            reach("gap over 4 hours", gaps.contains { $0 > 240 })
            reach("readings under 2 minutes apart", gaps.contains { $0 >= 0 && $0 <= 2 })
            reach("readings out of order", gaps.contains { $0 < 0 })
            reach("newest reading ahead of the clock", (dates.first ?? 0) > now)
            reach("newest reading over 45 minutes old", dates.first.map { now - $0 > 45 * 60000 } == true)
            reach("newest reading an error code", (glucose.first?.glucose ?? 100) < 39)
            reach("error code among the readings", glucose.dropFirst().contains { ($0.glucose ?? 0) < 39 })
            reach("reading of 39", glucose.contains { $0.glucose == 39 })
            reach("manual reading", glucose.contains { $0.type == "Manual" })
            reach("calibration record", glucose.contains { $0.type == "cal" })
            if let newest = dates.first, let oldest = dates.last {
                let offset = { timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: $0 / 1000)) }
                reach("readings across a DST change", offset(newest) != offset(oldest))
            }
            let sensitivities = (0 ... 12).compactMap { step in
                try? ProfileLookup.sensitivity(
                    in: input.profile.isfProfile,
                    at: LocalClock(now: input.clock.addingTimeInterval(-Double(step) * 1800), timeZone: timeZone)
                ).sensitivity
            }
            reach("ISF changes within 6 h", Set(sensitivities).count > 1)

            let ratios = ProfileLookup.CarbRatioSchedule(IAPSAlgorithm.mealSettings(profile: input.profile).carbRatioSchedule)
            let inEffect = (0 ... 12).map { step in
                ratios.ratio(
                    atMinutesOfDay: LocalClock(now: input.clock.addingTimeInterval(-Double(step) * 1800), timeZone: timeZone)
                        .minutesOfDay
                )
            }
            reach("carb ratio changes within 6 h", !inWindow.isEmpty && Set(inEffect.compactMap { $0 }).count > 1)
            reach("no usable carb ratio in the schedule", !inWindow.isEmpty && inEffect.contains(nil))

            // insulin
            let history = input.pumpHistory
            reach("temp basals", history.contains { $0.type == .tempBasal })
            reach("meal boluses", history.contains { $0.id.hasPrefix("meal-Bolus") })
            reach(
                "suspensions, suspend_zeros_iob on",
                input.profile.suspendZerosIOB && history.contains { $0.type == .pumpSuspend }
            )
            let profile = input.profile
            reach(
                "exercise ratio",
                profile.exerciseMode && profile.temptargetSet == true && (profile.minBG + profile.maxBG) / 2 >= 105
            )
            let override = profile.dynamicVariables
            reach("override scales basal", override.useOverride && override.overridePercentage != 100 && override.basal)
            reach("empty profile schedule", profile.basalProfile.isEmpty)
            reach(
                "pump schedule other than the profile's",
                !input.basalProfile.isEmpty && input.basalProfile.map(\.rate) != profile.basalProfile.map(\.rate)
            )
            reach("bolus wizard record", history.contains { $0.type == .bolusWizard })
            reach("journal carb record", history.contains { $0.type == .journalCarbs })

            // what the bundle gives
            switch outcome {
            case let .scriptError(reason):
                reach("script error: carb ratio", reason.contains("carb_ratio"))
                reach("script error: pump schedule", reason.contains("bad basalprofile_data"))
                reach("script error: profile schedule", reason.contains("bad basal schedule"))
            case .undecodable:
                reach("slopes NaN", true)
            case let .recentCarbs(result, _):
                reach("carbs on board", result.mealCOB > 0)
                reach("carbs on board held at maxCOB", result.mealCOB > 0 && result.mealCOB == profile.maxCOB.rounded())
                reach("older carbs left out of the total", Decimal(result.carbs) < carbsInWindow(input))
                reach("no current deviation", result.currentDeviation == nil)
                reach("no deviations", result.allDeviations.isEmpty)
                reach("deviations", result.allDeviations.count >= 3)
                reach(
                    "current deviation over the least absorption, not applied",
                    profile.cobApplyCurrentDeviation == false && !inWindow.isEmpty
                        && (result.currentDeviation ?? 0) / 2 > profile.min5mCarbImpact
                )
                reach("bolus wizard carbs", result.bwFound)
                reach("journal carbs", result.journalCarbs > 0)
            }
            return paths
        }

        static let pathNames = [
            "noCarbs", "no carb entry in the window", "one carb entry in the window", "several carb entries in the window",
            "carb entry ahead of the clock", "carb entry at the clock", "carb entry 6 h before the clock",
            "carb entry counted past 6 h", "carb entry left out within 6 h", "absorption time under 3 h",
            "absorption time over 12 h", "carb entry 1 ms inside 6 h", "carb entry older than 6 h", "carbs under 1 g",
            "carbs of 0 g", "fractional carbs",
            "carb entry without actualDate", "carb entry eaten before it was created", "fat and protein equivalents",
            "carb entries under 2 s apart", "carb entries of one instant", "carb entries exactly 2 s apart",
            "carb entries not in creation order", "temporary carbs", "temporary carbs of 0 g",
            "fewer than 4 readings", "readings 4.5 to 8 minutes apart", "gap over 8 minutes", "gap over 4 hours",
            "readings under 2 minutes apart", "readings out of order", "newest reading ahead of the clock",
            "newest reading over 45 minutes old", "newest reading an error code", "error code among the readings",
            "reading of 39", "manual reading", "calibration record", "readings across a DST change", "ISF changes within 6 h",
            "carb ratio changes within 6 h", "no usable carb ratio in the schedule",
            "temp basals", "meal boluses", "suspensions, suspend_zeros_iob on", "exercise ratio", "override scales basal",
            "empty profile schedule", "pump schedule other than the profile's", "bolus wizard record", "journal carb record",
            "script error: carb ratio", "script error: pump schedule", "script error: profile schedule", "slopes NaN",
            "carbs on board", "carbs on board held at maxCOB", "older carbs left out of the total", "no current deviation",
            "no deviations", "deviations", "bolus wizard carbs", "journal carbs",
            "current deviation over the least absorption, not applied"
        ]

        /// The generated cases of all zones reach every path of the survey, the bundle's answers included.
        @Test func generatedCasesReachEveryPath() throws {
            var counts: [String: Int] = [:]
            for zoneIndex in Self.zones.indices {
                let timeZone = try #require(TimeZone(identifier: Self.zones[zoneIndex]))
                let cases = try Self.generated(zoneIndex: zoneIndex)
                try JavaScriptOracle.withLocalTimeZone(Self.zones[zoneIndex]) { oracle in
                    for (_, input) in cases {
                        for path in try Self.paths(of: input, outcome: oracle.meal(for: input), timeZone: timeZone) {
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
