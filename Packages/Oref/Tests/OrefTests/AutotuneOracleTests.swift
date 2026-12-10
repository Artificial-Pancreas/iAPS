#if canImport(JavaScriptCore)
    import Foundation
    import JavaScriptCore
    @testable import OrefCore
    import OrefIAPS
    import OrefModels
    import Testing

    /// The shipped JavaScript's `autotune` through the oracle, and what the app's model makes of its answer.
    /// Serialized: the JavaScript reads the process's time zone, which these tests switch. The generated cases
    /// are run once and shared by the tests that look at them (a run takes up to a few seconds).
    @Suite(.serialized) struct AutotuneOracleTests {
        /// The zones of the generated cases: a run takes up to a few seconds (JavaScriptCore runs without
        /// its JIT in the test process), so four of the oracle's zones.
        static let zones = ["UTC", "Australia/Lord_Howe", "Asia/Kathmandu", "America/Havana"]

        /// One round of the generator: each zone has every scenario once.
        static let casesPerZone = AutotuneCaseGenerator.Scenario.allCases.count

        static func seed(zoneIndex: Int, index: Int) -> UInt64 {
            UInt64(zoneIndex * casesPerZone + index)
        }

        struct Run: Sendable {
            let seed: UInt64
            let input: AutotuneCase
            let outcome: JavaScriptOracle.AutotuneOutcome
            let log: AutotuneRunLog
        }

        static func generated(zoneIndex: Int) throws -> [(seed: UInt64, input: AutotuneCase)] {
            let generator = AutotuneCaseGenerator(timeZone: try #require(TimeZone(identifier: zones[zoneIndex])))
            return (0 ..< casesPerZone).map { index in
                let seed = Self.seed(zoneIndex: zoneIndex, index: index)
                return (seed, generator.make(seed: seed))
            }
        }

        /// The bundle's answers to the generated cases of a zone, worked out once.
        static func runs(zoneIndex: Int) throws -> [Run] {
            try cache.value(zoneIndex) {
                let cases = try generated(zoneIndex: zoneIndex)
                return try JavaScriptOracle.withLocalTimeZone(zones[zoneIndex]) { oracle in
                    try cases.map { seed, input in
                        let (outcome, log) = try oracle.autotuneWithLog(for: input)
                        return Run(seed: seed, input: input, outcome: outcome, log: log)
                    }
                }
            }
        }

        private static let cache = RunCache()

        final class RunCache: @unchecked Sendable {
            private let lock = NSLock()
            private var runs: [Int: [Run]] = [:]

            func value(_ zoneIndex: Int, make: () throws -> [Run]) rethrows -> [Run] {
                lock.lock()
                defer { lock.unlock() }
                if let known = runs[zoneIndex] { return known }
                let made = try make()
                runs[zoneIndex] = made
                return made
            }
        }

        /// Numbers within the last digit (`Decimal` of a basal rate is the double's 17 digits); left out what
        /// the model has no place for: the carb sensitivity and the hour index and untuned count of each basal.
        static let fidelity = JSONComparison(
            tolerance: JSONComparison.Tolerance(relative: 1E-15, absolute: 0),
            ignoredPaths: ["csf", "basalprofile[*].i", "basalprofile[*].untuned"],
            dateTolerance: 0.0015
        )

        // MARK: Plain cases

        static let midnight = ProfileCase.instant("2026-06-10T00:10:00Z")

        static func at(_ minutesAgo: Double) -> Date {
            midnight.addingTimeInterval(-minutesAgo * 60)
        }

        /// Readings every 5 minutes back from the clock, newest first.
        static func readings(_ count: Int, value: (Int) -> Int = { _ in 110 }) -> [OrefGlucoseRecord] {
            (0 ..< count).map { MealCase.reading(at: at(Double($0) * 5), glucose: value($0)) }
        }

        /// 1 U/h all day, ISF 50, carb ratio 10, a day of flat readings, nothing else; the first run.
        static func plainCase(glucose: [OrefGlucoseRecord] = readings(288)) throws -> AutotuneCase {
            let profile = try IOBCase.plainProfile(clock: midnight, timeZone: .gmt)
            return AutotuneCase(
                profile: profile,
                pumpProfile: profile,
                glucose: glucose,
                previousAutotuneResult: profile,
                clock: midnight
            )
        }

        static func answer(_ input: AutotuneCase) throws -> (Profile, AutotuneRunLog) {
            let (outcome, log) = try JavaScriptOracle.withLocalTimeZone("UTC") { try $0.autotuneWithLog(for: input) }
            guard let profile = outcome.profile else {
                throw JavaScriptOracle.OracleError(message: "no answer: \(outcome)")
            }
            return (profile, log)
        }

        static func rates(_ profile: Profile) -> [Double] {
            profile.basalProfile.map(\.rate.double)
        }

        /// Without any data the hours are still moved towards hours 0 and 23 of the new schedule: a previous
        /// schedule of 1.15 and 0.75 U/h comes back as 1.11, 1.106 … and 0.786.
        @Test func hoursWithoutDataMoveTowardsTheEndsOfTheDay() throws {
            var input = try Self.plainCase()
            input.previousAutotuneResult.basalProfile = [
                BasalProfileEntry(start: "00:00:00", minutes: 0, rate: dec("1.15")),
                BasalProfileEntry(start: "12:00:00", minutes: 720, rate: dec("0.75"))
            ]
            let (result, log) = try Self.answer(input)
            #expect(log.hoursRaised == 0 && log.hoursLowered == 0)
            #expect(log.hoursSmoothed == 24)
            // the model holds a rate as the `Decimal` of the double's 17 digits: 0.786 comes back 0.7860000000000003
            let rates = Self.rates(result).map { ($0 * 1000).rounded() / 1000 }
            #expect(rates.count == 24)
            #expect(
                rates[0] == 1.11 && rates[1] == 1.106 && rates[11] == 1.106 && rates[12] == 0.786 && rates[23] == 0.786,
                "\(rates)"
            )
        }

        /// An `autosens_max` of 0 (the editor has no bounds) holds every hour at 0 U/h.
        @Test func anAutosensMaximumOfZeroGivesBasalsOfZero() throws {
            var input = try Self.plainCase()
            input.pumpProfile.autosensMax = 0
            let (result, _) = try Self.answer(input)
            #expect(Self.rates(result) == Array(repeating: 0, count: 24))
            #expect(ProfileLookup.hasBasalRateBelowMinimum(result.basalProfile))
        }

        /// A previous carb ratio far from the pump's stays as it is when no carb ratio period was found: the
        /// limits are not applied.
        @Test func theCarbRatioIsNotLimitedWithoutCarbRatioPeriods() throws {
            var input = try Self.plainCase()
            input.previousAutotuneResult.carbRatio = 30
            let (result, log) = try Self.answer(input)
            #expect(log.totalCR == "NaN")
            #expect(result.carbRatio == 30)
        }

        /// No readings at all: a script error from the bucketing (`JSON.parse(undefined)`).
        @Test func noReadingsFailTheScript() throws {
            let input = try Self.plainCase(glucose: [])
            let outcome = try JavaScriptOracle.withLocalTimeZone("UTC") { try $0.autotune(for: input) }
            guard case let .scriptError(reason) = outcome else {
                Issue.record("not a script error: \(outcome)")
                return
            }
            #expect(reason.contains("JSON Parse error"))
        }

        // MARK: Generated cases

        /// A seed gives the same input every time, and the next seed another one.
        @Test func generatorIsDeterministic() throws {
            // the encoder's key order is not fixed
            func input(_ generator: AutotuneCaseGenerator, _ seed: UInt64) throws -> Data {
                let text = try generator.make(seed: seed).javaScriptInput()
                let object = try JSONSerialization.jsonObject(with: Data(text.utf8))
                return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
            }
            for zoneIndex in Self.zones.indices {
                let generator = AutotuneCaseGenerator(timeZone: try #require(TimeZone(identifier: Self.zones[zoneIndex])))
                for index in 0 ..< Self.casesPerZone {
                    let seed = Self.seed(zoneIndex: zoneIndex, index: index)
                    let first = try input(generator, seed)
                    #expect(try input(AutotuneCaseGenerator(timeZone: generator.timeZone), seed) == first, "seed \(seed)")
                    #expect(try input(generator, seed + 1) != first, "seed \(seed)")
                }
            }
        }

        /// What the bundle fails with for each input it cannot run, by cause: the text the failure has.
        /// `noResult` stands for the stage returning nothing.
        static func failureCauses(_ input: AutotuneCase) -> [String: String] {
            var causes: [String: String] = [:]
            if input.profile.carbRatio < 0.1, input.pumpProfile.carbRatio < 0.1 {
                causes["carb ratios out of bounds"] = "CSFGlucoseData"
            }
            if !input.glucose.contains(where: { $0.date != 0 && ($0.glucose ?? $0.sgv ?? 0) >= 39 }) {
                causes["no readings"] = "JSON Parse error"
            }
            if ProfileLookup.hasBasalRateBelowMinimum(input.profile.basalProfile) {
                causes["profile basal schedule"] = "bad basal schedule"
            }
            if input.profile.basalProfile.isEmpty || input.pumpProfile.basalProfile.isEmpty {
                causes["empty basal schedule"] = ".rate"
            }
            func startsAtMidnight(_ schedule: [BasalProfileEntry]) -> Bool {
                schedule.contains { $0.minutes <= 0 }
            }
            if !startsAtMidnight(input.previousAutotuneResult.basalProfile) {
                causes["previous basal schedule not from midnight"] = "N[k].i"
            }
            if !input.pumpProfile.basalProfile.isEmpty, !startsAtMidnight(input.pumpProfile.basalProfile) {
                causes["pump basal schedule not from midnight"] = "z[k].i"
            }
            if ProfileLookup.hasBasalRateBelowMinimum(input.previousAutotuneResult.basalProfile) ||
                ProfileLookup.hasBasalRateBelowMinimum(input.pumpProfile.basalProfile)
            {
                causes["basal rate under the minimum"] = "noResult"
            }
            return causes
        }

        /// The bundle answers every generated case with a `Profile` the model holds whole, or fails as
        /// `failureCauses` says. An answer has 24 hourly basals of 3 decimals, the first ISF as `sens` and the
        /// others as before, the pump's curve, and an ISF and a carb ratio within the limits (the carb ratio
        /// otherwise as before).
        @Test(arguments: zones.indices) func generatedCasesDecodeOrFailAsEnumerated(zoneIndex: Int) throws {
            var answered = 0
            for run in try Self.runs(zoneIndex: zoneIndex) {
                let input = run.input
                let label = "seed \(run.seed), \(Self.zones[zoneIndex]), clock \(input.clock)"
                let causes = Self.failureCauses(input)
                switch run.outcome {
                case let .scriptError(reason):
                    #expect(causes.values.contains { reason.contains($0) }, "\(label): script_error \(reason)")
                case .noResult:
                    #expect(causes.values.contains("noResult"), "\(label): no result")
                case let .undecodable(reason, text):
                    Issue.record("\(label): the app cannot decode \(text.prefix(300)): \(reason)")
                case let .profile(result, text):
                    answered += 1
                    let different = try Self.fidelity.differences(OracleJSON.encoder.encode(result), Data(text.utf8))
                    if !different.isEmpty {
                        let shown = different.prefix(6).map(\.description).joined(separator: "; ")
                        Issue.record("\(label): \(different.count) value(s) change, model ≠ bundle: \(shown)")
                    }
                    Self.expectShape(result, input: input, label: label)
                }
            }
            #expect(answered >= Self.casesPerZone / 2)
        }

        static func expectShape(_ result: Profile, input: AutotuneCase, label: String) {
            func isRounded(_ value: Double) -> Bool {
                abs((value * 1000).rounded() / 1000 - value) < 1E-9
            }
            let basals = result.basalProfile
            #expect(basals.map(\.minutes) == (0 ..< 24).map { $0 * 60 }, "\(label)")
            #expect(basals.map(\.start) == (0 ..< 24).map { ProfileCaseGenerator.start($0 * 60) }, "\(label)")
            #expect(basals.allSatisfy { isRounded($0.rate.double) && $0.rate >= 0 }, "\(label): \(basals.map(\.rate))")

            let previous = input.previousAutotuneResult.isfProfile.sensitivities
            let sensitivities = result.isfProfile.sensitivities
            #expect(sensitivities.count == previous.count, "\(label)")
            #expect(sensitivities.first.map(\.sensitivity.double) == result.sens, "\(label)")
            #expect(zip(sensitivities, previous).dropFirst().allSatisfy { $0.sensitivity == $1.sensitivity }, "\(label)")
            #expect(isRounded(result.sens) && isRounded(result.carbRatio), "\(label)")
            #expect(result.curve == input.pumpProfile.curve, "\(label)")

            let low = input.pumpProfile.autosensMin
            let high = input.pumpProfile.autosensMax
            guard low > 0, low <= high, !input.pumpProfile.basalProfile.isEmpty else { return }
            if let pumpISF = input.pumpProfile.isfProfile.sensitivities.first?.sensitivity.double {
                #expect(
                    result.sens >= pumpISF / high - 0.0005 && result.sens <= pumpISF / low + 0.0005,
                    "\(label): sens \(result.sens)"
                )
            }
            let pumpCR = input.pumpProfile.carbRatio
            let lowCR = max(3, pumpCR * low)
            let highCR = min(150, pumpCR * high)
            // with the limits crossed (a pump carb ratio under 3 / autosens_max), one above the upper limit is
            // taken down to it and one below the lower limit up to it
            let previousCR = (input.previousAutotuneResult.carbRatio * 1000).roundHalfUp / 1000
            let limitsCR = (min(lowCR, highCR) - 0.0005) ... (max(lowCR, highCR) + 0.0005)
            #expect(
                result.carbRatio == previousCR || limitsCR.contains(result.carbRatio),
                "\(label): carb ratio \(result.carbRatio)"
            )
        }

        // MARK: Paths

        static func paths(of run: Run, timeZone: TimeZone) -> Set<String> {
            var paths: Set<String> = []
            func reach(_ path: String, _ reached: Bool) {
                if reached { paths.insert(path) }
            }
            let input = run.input
            let log = run.log
            let now = input.clock.timeIntervalSince1970 * 1000

            // glucose
            let dates = input.glucose.map { Double($0.date) }
            let gaps = zip(dates, dates.dropFirst()).map { ($0 - $1) / 60000 }
            reach("no readings", input.glucose.isEmpty)
            reach("fewer than 5 readings", !input.glucose.isEmpty && input.glucose.count < 5)
            reach("a day of readings", dates.last.map { now - $0 > 23 * 3_600_000 } == true)
            reach("a few hours of readings", input.glucose.count >= 5 && dates.last.map { now - $0 < 12 * 3_600_000 } == true)
            reach("reading of 39", input.glucose.contains { $0.glucose == 39 })
            reach("error code among the readings", input.glucose.contains { ($0.glucose ?? 0) < 39 })
            reach("manual reading", input.glucose.contains { $0.type == "Manual" })
            reach("gap over 30 minutes", gaps.contains { $0 > 30 })
            if let newest = dates.first, let oldest = dates.last {
                let offset = { timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: $0 / 1000)) }
                reach("readings across a DST change", offset(newest) != offset(oldest))
            }

            // carbs
            let carbs = input.carbs
            reach("no carbs", carbs.isEmpty)
            reach("meal entered after it was eaten", carbs.contains { ($0.actualDate ?? $0.createdAt) < $0.createdAt })
            reach("fat and protein equivalents", carbs.contains { $0.isFPU == true })
            reach("carbs under 1 g", carbs.contains { $0.carbs > 0 && $0.carbs < 1 })
            let eaten = carbs.map { MealCase.mealTime($0).timeIntervalSince1970 }
            reach(
                "carb entries under 2 s apart",
                eaten.indices.contains { index in eaten[..<index].contains { abs($0 - eaten[index]) < 2 } }
            )

            // insulin
            let history = input.pumpHistory
            let boluses = history.filter { $0.type == .bolus }.map(\.timestamp).sorted()
            reach("boluses under 5 minutes apart", zip(boluses, boluses.dropFirst()).contains { $1.timeIntervalSince($0) < 300 })
            reach("correction boluses", history.contains { $0.id.hasPrefix("correction") })
            reach("temp basals", history.contains { $0.type == .tempBasal })
            reach("suspensions", history.contains { $0.type == .pumpSuspend })
            reach("exercise mode with a temp target set", input.profile.exerciseMode && input.profile.temptargetSet == true)

            // previous result and options
            let previous = input.previousAutotuneResult
            let pumpRates = input.pumpProfile.basalProfile.map(\.rate)
            reach("first run", previous.createdAt == nil)
            reach(
                "previous equal to the pump profile",
                previous.createdAt != nil && previous.basalProfile.map(\.rate) == pumpRates
            )
            reach(
                "drifted previous in use",
                previous.basalProfile.count == 24 && input.profile.basalProfile.map(\.rate) == previous.basalProfile.map(\.rate)
            )
            reach(
                "drifted previous not in use",
                previous.basalProfile.count == 24 && input.profile.basalProfile.map(\.rate) == pumpRates && previous.basalProfile
                    .map(\.rate) != pumpRates
            )
            reach("previous with a custom peak time", previous.useCustomPeakTime)
            reach("categorize UAM as basal", input.categorizeUamAsBasal)
            reach("tune insulin curve", input.tuneInsulinCurve && input.pumpProfile.curve != .bilinear)
            reach("tune insulin curve, bilinear", input.tuneInsulinCurve && input.pumpProfile.curve == .bilinear)
            reach("autosens_min above autosens_max", input.pumpProfile.autosensMin > input.pumpProfile.autosensMax)
            reach("a limit of 0", input.pumpProfile.autosensMin == 0 || input.pumpProfile.autosensMax == 0)

            // what the bundle gives
            switch run.outcome {
            case let .scriptError(reason):
                reach("script error: no readings", reason.contains("JSON Parse error"))
                reach("script error: carb ratios out of bounds", reason.contains("CSFGlucoseData"))
                reach("script error: profile basal schedule", reason.contains("bad basal schedule"))
                reach("script error: previous schedule not from midnight", reason.contains("N[k].i"))
            case .noResult:
                reach("no result: basal rate under the minimum", log.badBasal)
            case .undecodable:
                break
            case .profile:
                reach("an answer", true)
            }
            reach("carb absorption readings", log.readings["csf"] ?? 0 > 0)
            reach("unannounced meal readings", log.readings["uam"] ?? 0 > 0)
            reach("basal readings", log.readings["basal"] ?? 0 > 0)
            reach("ISF readings", log.readings["ISF"] ?? 0 > 0)
            reach("carbs counted", log.carbReadings > 0)
            reach("carb ratio period", log.crEnds > log.crIgnored)
            reach("carb ratio period left out", log.crIgnored > 0)
            for fallback in ["uam as basal (option)", "uam as basal (meals)", "uam into basal", "uam into ISF", "csf into ISF"] {
                reach("fallback: \(fallback)", log.fallbacks.contains(fallback))
            }
            reach("insulin end times tried", log.diaCandidates == 5)
            reach("insulin peaks tried", log.peakCandidates == 5)
            reach("curve not tuned: bilinear", log.curve.contains("bilinear"))
            reach("insulin end time changed", log.curve.contains("dia changed"))
            reach("hour raised", log.hoursRaised > 0)
            reach("hour lowered", log.hoursLowered > 0)
            reach("hour limited", log.hoursLimited > 0)
            reach("hour without data moved", log.hoursSmoothed > 0)
            reach("no hour tuned", log.hoursSmoothed == 24)
            for limit in ["csf", "fullCR", "cr", "adjustedISF", "isf"] {
                reach("limited: \(limit)", log.limits.contains(limit))
            }
            reach("carb ratio from periods", !log.totalCR.isEmpty && Double(log.totalCR)?.isFinite == true && log.totalCR != "0")
            reach("carb ratio without periods", log.totalCR == "NaN")
            reach("ISF: too few readings", log.isfTooFew)
            reach("ISF from the readings", !log.isfTooFew && !log.newISF.isEmpty)
            return paths
        }

        static let pathNames = [
            "no readings", "fewer than 5 readings", "a day of readings", "a few hours of readings", "reading of 39",
            "error code among the readings", "manual reading", "gap over 30 minutes", "readings across a DST change",
            "no carbs", "meal entered after it was eaten", "fat and protein equivalents", "carbs under 1 g",
            "carb entries under 2 s apart",
            "boluses under 5 minutes apart", "correction boluses", "temp basals", "suspensions",
            "exercise mode with a temp target set",
            "first run", "previous equal to the pump profile", "drifted previous in use", "drifted previous not in use",
            "previous with a custom peak time", "categorize UAM as basal", "tune insulin curve",
            "tune insulin curve, bilinear", "autosens_min above autosens_max", "a limit of 0",
            "script error: no readings", "script error: carb ratios out of bounds", "script error: profile basal schedule",
            "script error: previous schedule not from midnight", "no result: basal rate under the minimum", "an answer",
            "carb absorption readings", "unannounced meal readings", "basal readings", "ISF readings", "carbs counted",
            "carb ratio period", "carb ratio period left out",
            "fallback: uam as basal (option)", "fallback: uam as basal (meals)", "fallback: uam into basal",
            "fallback: uam into ISF", "fallback: csf into ISF",
            "insulin end times tried", "insulin peaks tried", "curve not tuned: bilinear", "insulin end time changed",
            "hour raised", "hour lowered", "hour limited", "hour without data moved", "no hour tuned",
            "limited: csf", "limited: fullCR", "limited: cr", "limited: adjustedISF", "limited: isf",
            "carb ratio from periods", "carb ratio without periods", "ISF: too few readings", "ISF from the readings"
        ]

        /// The generated cases of all zones reach every path of the survey, the bundle's answers included.
        @Test func generatedCasesReachEveryPath() throws {
            var counts: [String: Int] = [:]
            for zoneIndex in Self.zones.indices {
                let timeZone = try #require(TimeZone(identifier: Self.zones[zoneIndex]))
                for run in try Self.runs(zoneIndex: zoneIndex) {
                    for path in Self.paths(of: run, timeZone: timeZone) {
                        counts[path, default: 0] += 1
                    }
                }
            }
            for path in Self.pathNames {
                #expect(counts[path] ?? 0 > 0, "\(path)")
            }
            #expect(Set(counts.keys).isSubset(of: Set(Self.pathNames)))
            let summary = Self.pathNames.map { "\($0): \(counts[$0] ?? 0)" }.joined(separator: ", ")
            print("autotune paths: \(summary)")
        }
    }
#endif
