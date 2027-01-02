#if canImport(JavaScriptCore)
    import Foundation
    @testable import OrefIAPS
    import OrefModels
    import Testing

    /// What the preferences and the carb ratio schedule do to the carb absorption: the shipped JavaScript's
    /// `profile` and `meal`, and the Swift port against both. Serialized: the JavaScript reads the process's
    /// time zone, which these tests switch.
    @Suite(.serialized) struct MealAbsorptionOracleTests {
        /// A meal calculation from the preferences on: 1 U/h as scheduled and no other insulin, a day of
        /// 5-minute readings (`glucose` by index, the newest first; 100 unless given).
        static func input(
            carbs: [(grams: Decimal, minutesAgo: Double)],
            clock: Date = MealOracleTests.noon,
            ratios: [(minutes: Int, ratio: Decimal)] = [(0, 10)],
            sensitivity: Decimal = 50,
            preferences: Preferences = Preferences(),
            readings: Int = 289,
            zone: String = "UTC",
            glucose: (Int) -> Int = { _ in 100 },
            change: (inout ProfileCase) -> Void = { _ in }
        ) throws -> MealCase {
            var profileCase = ProfileCase()
            profileCase.clock = clock
            profileCase.preferences = preferences
            profileCase.carbRatios = CarbRatios(units: .grams, schedule: ratios.map {
                CarbRatioEntry(start: ProfileCaseGenerator.start($0.minutes), offset: $0.minutes, ratio: $0.ratio)
            })
            profileCase.isf = InsulinSensitivities(units: .mgdL, userPreferredUnits: .mgdL, sensitivities: [
                InsulinSensitivityEntry(sensitivity: sensitivity, offset: 0, start: "00:00:00")
            ])
            change(&profileCase)
            return MealCase(
                profile: try profileCase.profile(zone: zone),
                basalProfile: profileCase.basalProfile,
                carbs: carbs.enumerated().map { index, entry in
                    let at = clock.addingTimeInterval(-entry.minutesAgo * 60)
                    return MealCase.carbs(entry.grams, at: at, createdAt: at, id: "meal-\(index)")
                },
                glucose: (0 ..< readings).map {
                    MealCase.reading(at: clock.addingTimeInterval(-Double($0) * 300), glucose: glucose($0))
                },
                clock: clock
            )
        }

        // MARK: Maximum absorption time

        /// 100 g absorbed slowly (4.8 g/h), with the absorption time in hours.
        static func slowMeal(minutesAgo: Double, hours: Decimal? = nil, readings: Int = 289) throws -> RecentCarbs {
            var preferences = Preferences()
            if let hours { preferences.maxMealAbsorptionTime = hours }
            return try MealOracleTests.recentCarbs(input(
                carbs: [(100, minutesAgo)], ratios: [(0, 5)], sensitivity: 100, preferences: preferences, readings: readings
            )).0
        }

        /// Hours (nil: not set), minutes since the meal, carbs counted, carbs on board.
        @Test(arguments: [
            (nil, 350, 100, 72), (nil, 358, 100, 72), (nil, 360, 0, 0), (nil, 361, 0, 0),
            (6, 350, 100, 72), (6, 358, 100, 72), (6, 360, 0, 0), (6, 361, 0, 0),
            (3, 179, 100, 86), (3, 180, 0, 0), (3, 181, 0, 0),
            (4.5, 269, 100, nil), (4.5, 270, 0, 0),
            (12, 361, 100, 72), (12, 400, 100, 68), (12, 719, 100, 43), (12, 720, 0, 0), (12, 721, 0, 0)
        ] as [(Decimal?, Double, Double, Double?)]) func anEntryCountsUntilTheAbsorptionTimeIsOver(
            hours: Decimal?, minutesAgo: Double, carbs: Double, onBoard: Double?
        ) throws {
            let result = try Self.slowMeal(minutesAgo: minutesAgo, hours: hours)
            #expect(result.carbs == carbs)
            if let onBoard {
                #expect(result.mealCOB == onBoard)
            }
        }

        /// A millisecond before the end an entry still counts.
        @Test(arguments: [3, 6, 12] as [Decimal]) func anEntryCountsToTheLastMillisecond(hours: Decimal) throws {
            #expect(try Self.slowMeal(minutesAgo: hours.double * 60 - 1.0 / 60000, hours: hours).carbs == 100)
        }

        /// Outside 3 to 12 hours the nearest limit counts, and a profile without the time has 6 hours.
        @Test func theAbsorptionTimeIsHeldToItsRange() throws {
            func text(_ hours: Decimal) throws -> String {
                var preferences = Preferences()
                preferences.maxMealAbsorptionTime = hours
                return try MealOracleTests.recentCarbs(Self.input(
                    carbs: [(10, 179), (20, 181), (30, 359), (40, 361), (50, 719), (60, 721)], preferences: preferences
                )).1
            }
            let limits = try [text(3), text(6), text(12)]
            #expect(Set(limits).count == 3)
            for hours in [2.99, 0, -1] as [Decimal] {
                #expect(try text(hours) == limits[0], "\(hours)")
            }
            for hours in [12.01, 100] as [Decimal] {
                #expect(try text(hours) == limits[2], "\(hours)")
            }
            var without = try Self.input(carbs: [(10, 179), (20, 181), (30, 359), (40, 361), (50, 719), (60, 721)])
            without.profile.maxMealAbsorptionTime = nil
            #expect(try MealOracleTests.recentCarbs(without).1 == limits[1])
        }

        /// The deviations of the last 45 minutes are the same with any absorption time.
        @Test(arguments: [3, 4.5, 8, 12] as [Double]) func theDeviationsDoNotDependOnTheAbsorptionTime(hours: Double) throws {
            var input = try MealOracleTests.plainCase(
                carbs: [MealOracleTests.meal(40, minutesAgo: 30, id: "meal")], glucose: MealOracleTests.readings(200)
            )
            let (usual, _) = try MealOracleTests.recentCarbs(input)
            input.profile.maxMealAbsorptionTime = hours
            let (result, _) = try MealOracleTests.recentCarbs(input)
            #expect(result.currentDeviation != nil)
            #expect(result.currentDeviation == usual.currentDeviation)
            #expect(result.allDeviations == usual.allDeviations)
            #expect(result.mealCOB == usual.mealCOB)
            #expect(result.mealCOB > 0)
        }

        /// Six hours of readings under an entry of eight: absorbed over the readings there are.
        @Test func anEntryOlderThanTheReadings() throws {
            let result = try Self.slowMeal(minutesAgo: 480, hours: 10, readings: 73)
            #expect(result.carbs == 100)
            #expect(result.mealCOB > 0 && result.mealCOB < 100)
        }

        // MARK: Current deviation

        static func preferences(applyingCurrentDeviation: Bool) -> Preferences {
            var preferences = Preferences()
            preferences.cobApplyCurrentDeviation = applyingCurrentDeviation
            return preferences
        }

        /// 60 g two hours ago, and glucose flat, rising by 25 every 5 minutes for the last 15, and flat again for
        /// 15 minutes after that rise: applied, the current deviation takes the carbs away and gives them back.
        @Test(arguments: [(true, [23, 0, 13]), (false, [23, 13, 13])]) func aRiseAndTheCarbsOnBoard(
            applied: Bool, expected: [Double]
        ) throws {
            let traces: [(Int) -> Int] = [
                { _ in 100 }, { 100 + 25 * max(0, 3 - $0) }, { 100 + 25 * max(0, 3 - max(0, $0 - 3)) }
            ]
            let onBoard = try traces.map { glucose in
                try MealOracleTests.recentCarbs(Self.input(
                    carbs: [(60, 120)], preferences: Self.preferences(applyingCurrentDeviation: applied), glucose: glucose
                )).0.mealCOB
            }
            #expect(onBoard == expected)
        }

        /// 15 g for a low 20 minutes ago, 2.5 hours after 50 g, rising since. The deviations are the same, and a
        /// profile without the setting has it on.
        @Test func aLowTreatedAfterAMeal() throws {
            func input(_ applied: Bool) throws -> MealCase {
                try Self.input(
                    carbs: [(50, 150), (15, 20)], preferences: Self.preferences(applyingCurrentDeviation: applied),
                    glucose: { 100 + 4 * max(0, 20 - 5 * $0) }
                )
            }
            let (on, text) = try MealOracleTests.recentCarbs(input(true))
            let (off, _) = try MealOracleTests.recentCarbs(input(false))
            #expect(on.carbs == 15 && on.mealCOB == 3)
            #expect(off.carbs == 65 && off.mealCOB == 9)
            #expect(on.currentDeviation == off.currentDeviation)
            #expect(on.allDeviations == off.allDeviations)
            var without = try input(true)
            without.profile.cobApplyCurrentDeviation = nil
            #expect(try MealOracleTests.recentCarbs(without).1 == text)
        }

        // MARK: Carb ratio schedule

        /// 10 g/U, from 11:00 on 12.5.
        static let twoRatios: [(minutes: Int, ratio: Decimal)] = [(0, 10), (660, 12.5)]

        /// 60 g at 10:00 in `zone`, glucose flat, at a time of that day.
        static func mealAtTen(
            _ hour: Int, _ minute: Int,
            ratios: [(minutes: Int, ratio: Decimal)],
            zone: String = "UTC",
            change: (inout ProfileCase) -> Void = { _ in }
        ) throws -> MealCase {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try #require(TimeZone(identifier: zone))
            let clock = try #require(
                calendar
                    .date(from: DateComponents(year: 2026, month: 6, day: 10, hour: hour, minute: minute))
            )
            return try input(
                carbs: [(60, Double((hour - 10) * 60 + minute))], clock: clock, ratios: ratios, zone: zone, change: change
            )
        }

        /// What was absorbed before the change of ratio keeps the ratio of its time.
        @Test(arguments: ["UTC", "America/New_York", "Asia/Kathmandu"]) func eachBucketHasTheRatioOfItsTime(zone: String) throws {
            func meal(_ hour: Int, _ minute: Int, _ ratios: [(minutes: Int, ratio: Decimal)]) throws -> (RecentCarbs, String) {
                try MealOracleTests.recentCarbs(Self.mealAtTen(hour, minute, ratios: ratios, zone: zone), zone: zone)
            }
            #expect(try meal(10, 59, Self.twoRatios).1 == meal(10, 59, [(0, 10)]).1)
            #expect(try meal(11, 5, [(0, 10)]).0.mealCOB == 41)
            #expect(try meal(11, 5, [(0, 12.5)]).0.mealCOB == 36)
            #expect(try meal(11, 5, Self.twoRatios).0.mealCOB == 40)
            // at 12:00, 8 mg/dL each: 10 buckets with 10 g/U and 13 with 12.5
            #expect(try meal(12, 0, Self.twoRatios).0.mealCOB == (60 - 8.0 / 50 * (10 * 10 + 13 * 12.5)).rounded())
        }

        /// One ratio all day in several entries is one ratio, and so is a schedule without a usable one.
        @Test func oneRatioAllDay() throws {
            func text(_ ratios: [(minutes: Int, ratio: Decimal)]) throws -> String {
                try MealOracleTests.recentCarbs(Self.mealAtTen(12, 0, ratios: ratios)).1
            }
            let single = try text([(0, 12.5)])
            #expect(try text([(0, 12.5), (480, 12.5), (660, 12.5), (1020, 12.5)]) == single)
            #expect(try text([(30, 12.5)]) == single)
            #expect(try text([(0, 0.05), (660, 12.5)]) == single)
        }

        /// An override that scales the carb ratio and the ISF changes nothing here: the schedule counts as set.
        @Test func anOverrideDoesNotScaleTheRatios() throws {
            let plain = try Self.mealAtTen(12, 0, ratios: Self.twoRatios)
            let overridden = try Self.mealAtTen(12, 0, ratios: Self.twoRatios) {
                $0.dynamicVariables.useOverride = true
                $0.dynamicVariables.overridePercentage = 150
            }
            #expect(overridden.profile.dynamicVariables.useOverride && overridden.profile.dynamicVariables.cr)
            #expect(overridden.profile.carbRatio == 12.5)
            #expect(IAPSAlgorithm.mealSettings(profile: overridden.profile).carbRatioSchedule.map(\.ratio) == [10, 12.5])
            #expect(try MealOracleTests.recentCarbs(overridden).1 == MealOracleTests.recentCarbs(plain).1)
        }

        /// Autotune's ratio takes the place of the first entry's: 10 buckets with 8 g/U, 13 with 12.5.
        @Test func autotunesRatioCountsInItsEntry() throws {
            let tuned = try Self.mealAtTen(12, 0, ratios: [(0, 8)]).profile
            let input = try Self.mealAtTen(12, 0, ratios: Self.twoRatios) { $0.autotune = tuned }
            #expect(IAPSAlgorithm.mealSettings(profile: input.profile).carbRatioSchedule.map(\.ratio) == [8, 12.5])
            let expected = (60 - 8.0 / 50 * (10 * 8 + 13 * 12.5)).rounded()
            #expect(try MealOracleTests.recentCarbs(input).0.mealCOB == expected)
        }

        /// A change of ratio next to a change of the clocks.
        @Test(arguments: [
            ("Europe/Rome", "2026-10-25T04:30:00+01:00"), ("America/New_York", "2026-03-08T05:00:00-04:00"),
            ("Australia/Lord_Howe", "2026-04-05T04:00:00+10:30")
        ]) func aRatioBoundaryOnADayTheClocksChange(zone: String, clock: String) throws {
            let input = try Self.input(
                carbs: [(80, 200)], clock: ProfileCase.instant(clock), ratios: [(0, 8), (120, 14), (180, 10)], zone: zone
            )
            #expect(try MealOracleTests.recentCarbs(input, zone: zone).0.mealCOB > 0)
        }
    }
#endif
