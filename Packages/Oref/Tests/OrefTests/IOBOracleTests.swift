#if canImport(JavaScriptCore)
    import Foundation
    import JavaScriptCore
    import OrefCore
    import OrefIAPS
    import OrefModels
    import Testing

    /// The shipped JavaScript's `iob` through the oracle, and what the app's model makes of its answer.
    /// Serialized: the JavaScript reads the process's time zone, which these tests switch.
    @Suite(.serialized) struct IOBOracleTests {
        static let zones = [
            "UTC",
            "America/New_York",
            "Europe/Rome",
            "Australia/Lord_Howe", // half-hour DST
            "Asia/Kathmandu", // +05:45
            "America/Havana" // DST changes at midnight
        ]

        static let casesPerZone = 50

        static func generated(zoneIndex: Int) throws -> [(seed: UInt64, input: IOBCase)] {
            let generator = IOBCaseGenerator(timeZone: try #require(TimeZone(identifier: zones[zoneIndex])))
            return (0 ..< casesPerZone).map { index in
                let seed = UInt64(zoneIndex * 1_000_000 + index)
                return (seed, generator.make(seed: seed))
            }
        }

        // MARK: A plain case

        /// One 1 U bolus half an hour before the clock, no temp basals.
        @Test func oneBolus() throws {
            let clock = ProfileCase.instant("2026-06-10T12:00:00Z")
            let bolusTime = clock.addingTimeInterval(-1800)
            let input = IOBCase(
                profile: try IOBCase.plainProfile(clock: clock, timeZone: .gmt),
                pumpHistory: [PumpHistoryEvent(
                    id: "bolus", type: .bolus, timestamp: bolusTime, isMutable: false, amount: 1, duration: 0.7,
                    isSMB: false, isExternal: false
                )],
                clock: clock
            )
            let outcome = try JavaScriptOracle.withLocalTimeZone("UTC") { try $0.iob(for: input) }
            guard case let .entries(entries, _) = outcome else {
                Issue.record("no entries: \(outcome)")
                return
            }
            try #require(entries.count == 48)
            for (index, entry) in entries.enumerated() {
                #expect(entry.time == clock.addingTimeInterval(Double(index) * 300), "entry \(index)")
                #expect(entry.iobWithZeroTemp?.time == entry.time, "entry \(index)")
                #expect(entry.bolusinsulin == 1, "entry \(index)")
                #expect(entry.bolusiob == entry.iob, "entry \(index)")
                #expect(entry.basaliob == 0 && entry.netbasalinsulin == 0, "entry \(index)")
                #expect((entry.lastBolusTime == nil) == (index > 0), "entry \(index)")
                #expect((entry.lastTemp == nil) == (index > 0), "entry \(index)")
            }
            for (earlier, later) in zip(entries, entries.dropFirst()) {
                #expect(later.iob < earlier.iob)
                // the zero temp from the clock on takes the scheduled basal away
                #expect((later.iobWithZeroTemp?.iob ?? 0) < later.iob)
            }
            #expect(entries[0].iob < 1)
            #expect(entries[0].iob > Decimal(string: "0.8")!)
            #expect(entries[0].activity > 0)
            #expect(entries[0].lastBolusTime == UInt64(bolusTime.timeIntervalSince1970 * 1000))
            // no temp basal: `{ "date": 0 }`
            #expect(entries[0].lastTemp == IOBEntry.LastTemp(rate: nil, timestamp: nil, started_at: nil, date: 0, duration: nil))
        }

        /// A suspend recorded twice at the same instant, under a temp basal: the same answer as with one suspend.
        @Test func suspendRepeatedAtTheSameInstant() throws {
            let clock = ProfileCase.instant("2026-06-10T12:00:00Z")
            var profile = try IOBCase.plainProfile(clock: clock, timeZone: .gmt)
            profile.suspendZerosIOB = true
            func event(_ id: String, _ type: EventType, _ minutesAgo: Double) -> PumpHistoryEvent {
                PumpHistoryEvent(id: id, type: type, timestamp: clock.addingTimeInterval(-minutesAgo * 60))
            }
            let tempBasal = [
                PumpHistoryEvent(
                    id: "temp", type: .tempBasalDuration, timestamp: clock.addingTimeInterval(-76 * 60), isMutable: false,
                    durationMin: 45
                ),
                PumpHistoryEvent(
                    id: "_temp", type: .tempBasal, timestamp: clock.addingTimeInterval(-76 * 60), isMutable: false, rate: 2,
                    temp: .absolute
                )
            ]
            let resume = event("resume", .pumpResume, 27)
            let once = [resume, event("suspend", .pumpSuspend, 62)] + tempBasal
            let twice = [resume, event("again", .pumpSuspend, 62), event("suspend", .pumpSuspend, 62)] + tempBasal

            let answers = try [once, twice].map { history in
                let input = IOBCase(profile: profile, pumpHistory: history, clock: clock)
                let outcome = try JavaScriptOracle.withLocalTimeZone("UTC") { try $0.iob(for: input) }
                guard case let .entries(entries, _) = outcome else {
                    throw JavaScriptOracle.OracleError(message: "no entries: \(outcome)")
                }
                return entries
            }
            #expect(answers[0] == answers[1])
            #expect(answers[0].first.map { $0.basaliob < 0 } == true)
        }

        // MARK: oref0 behaviour kept

        static let noon = ProfileCase.instant("2026-06-10T12:00:00Z")

        static func record(
            _ type: EventType,
            minutesAgo: Double,
            amount: Decimal? = nil,
            minutes: Decimal? = nil,
            rate: Decimal? = nil
        ) -> PumpHistoryEvent {
            PumpHistoryEvent(
                id: "\(type.rawValue) \(minutesAgo)", type: type, timestamp: noon.addingTimeInterval(-minutesAgo * 60),
                amount: amount, durationMin: minutes, rate: rate, temp: type == .tempBasal ? .absolute : nil
            )
        }

        /// 1 U/h all day; the history newest first.
        static func plainCase(_ pumpHistory: [PumpHistoryEvent]) throws -> IOBCase {
            IOBCase(profile: try IOBCase.plainProfile(clock: noon, timeZone: .gmt), pumpHistory: pumpHistory, clock: noon)
        }

        /// A temp basal without duration record counts for the minutes of the temp read before it: 5 here,
        /// 0.25 U over the schedule, and 0.1 U from the later temp.
        @Test func tempWithoutDurationRecordTakesTheDurationReadBefore() throws {
            let input = try Self.plainCase([
                Self.record(.tempBasalDuration, minutesAgo: 10, minutes: 5),
                Self.record(.tempBasal, minutesAgo: 10, rate: 2),
                Self.record(.tempBasal, minutesAgo: 40, rate: 4)
            ])
            expectIOBMatchesJavaScript(input, zone: "UTC")
            let entries = try input.swiftIOB(timeZone: .gmt)
            #expect(entries.first?.netbasalinsulin == dec("0.35"))
            #expect(entries.first?.lastTemp?.rate == 2)
        }

        /// The same bolus record twice counts twice.
        @Test func repeatedBolusCountsTwice() throws {
            let bolus = Self.record(.bolus, minutesAgo: 20, amount: 1)
            let input = try Self.plainCase([bolus, bolus])
            expectIOBMatchesJavaScript(input, zone: "UTC")
            #expect(try input.swiftIOB(timeZone: .gmt).first?.bolusinsulin == 2)
        }

        /// A record out of order hides the later ones after it, whatever its type.
        @Test func recordOutOfOrderHidesLaterOnes() throws {
            let input = try Self.plainCase([
                Self.record(.pumpAlarm, minutesAgo: 50),
                Self.record(.bolus, minutesAgo: 40, amount: 1),
                Self.record(.bolus, minutesAgo: 60, amount: 3)
            ])
            expectIOBMatchesJavaScript(input, zone: "UTC")
            #expect(try input.swiftIOB(timeZone: .gmt).first?.bolusinsulin == 3)
        }

        /// With a rate of the schedule below 0.01 U/h, in effect or not, there is no answer: the bundle reports
        /// the schedule and Swift throws, whatever the pump history.
        @Test(arguments: ["0", "0.005"]) func scheduleRateBelowTheMinimumFails(rate: String) throws {
            let histories = [
                [
                    Self.record(.tempBasalDuration, minutesAgo: 40, minutes: 30),
                    Self.record(.tempBasal, minutesAgo: 40, rate: 3)
                ],
                [Self.record(.bolus, minutesAgo: 20, amount: 1)],
                []
            ]
            for history in histories {
                var input = try Self.plainCase(history)
                input.profile.basalProfile = [
                    BasalProfileEntry(start: "00:00:00", minutes: 0, rate: 1),
                    BasalProfileEntry(start: "20:00:00", minutes: 1200, rate: dec(rate))
                ]
                let label = "\(history.count) record(s)"
                switch try JavaScriptOracle.withLocalTimeZone("UTC", { try $0.iob(for: input) }) {
                case let .scriptError(reason):
                    #expect(reason.contains("bad basal schedule: a rate is below the minimum of 0.01 U/h"), "\(label): \(reason)")
                case .entries,
                     .undecodable:
                    Issue.record("\(label): the bundle gave an answer")
                }
                #expect(throws: InsulinHistoryError.basalRateBelowMinimum, "\(label)") { try input.swiftIOB(timeZone: .gmt) }
            }
        }

        /// While the pump is still suspended (with `suspend_zeros_iob`) the zero temp changes nothing.
        @Test func zeroTempCountsForNothingWhileSuspended() throws {
            var input = try Self.plainCase([
                Self.record(.pumpSuspend, minutesAgo: 8),
                Self.record(.tempBasalDuration, minutesAgo: 20, minutes: 30),
                Self.record(.tempBasal, minutesAgo: 20, rate: 2)
            ])
            input.profile.suspendZerosIOB = true
            expectIOBMatchesJavaScript(input, zone: "UTC")
            let suspended = try input.swiftIOB(timeZone: .gmt)
            #expect(suspended.allSatisfy { $0.iobWithZeroTemp?.iob == $0.iob })

            input.profile.suspendZerosIOB = false
            expectIOBMatchesJavaScript(input, zone: "UTC")
            let running = try input.swiftIOB(timeZone: .gmt)
            #expect(running.dropFirst().allSatisfy { ($0.iobWithZeroTemp?.iob ?? 0) < $0.iob })
        }

        // MARK: Generated cases

        /// Whether the case's schedule has a rate below the minimum (the generator's only one is 0, which no
        /// override lifts).
        static func scheduleIsRejected(_ input: IOBCase) -> Bool {
            ProfileLookup.hasBasalRateBelowMinimum(input.profile.basalProfile)
        }

        /// The bundle fails for the generated cases with a schedule rate below the minimum, and for no other.
        @Test(arguments: zones.indices) func generatedCasesFailOnlyOnARejectedSchedule(zoneIndex: Int) throws {
            let cases = try Self.generated(zoneIndex: zoneIndex)
            try JavaScriptOracle.withLocalTimeZone(Self.zones[zoneIndex]) { oracle in
                for (seed, input) in cases {
                    let label = "seed \(seed), clock \(input.clock)"
                    if case let .scriptError(reason) = try oracle.iob(for: input) {
                        #expect(Self.scheduleIsRejected(input), "\(label): script_error \(reason)")
                    } else {
                        #expect(!Self.scheduleIsRejected(input), "\(label): an answer for a rejected schedule")
                    }
                }
            }
        }

        /// The model holds everything the bundle returns: its JSON text decodes into `[IOBEntry]`, and encoding
        /// that again gives the same JSON (see `fidelity`).
        @Test(arguments: zones.indices) func modelHoldsTheBundlesAnswer(zoneIndex: Int) throws {
            let cases = try Self.generated(zoneIndex: zoneIndex)
            try JavaScriptOracle.withLocalTimeZone(Self.zones[zoneIndex]) { oracle in
                var withLastTemp = 0
                var withBolus = 0
                for (seed, input) in cases {
                    let label = "seed \(seed), \(Self.zones[zoneIndex]), clock \(input.clock)"
                    switch try oracle.iob(for: input) {
                    case let .scriptError(reason):
                        // a rejected schedule has no answer to hold
                        #expect(Self.scheduleIsRejected(input), "\(label): script_error \(reason)")
                    case let .undecodable(reason, _):
                        Issue.record("\(label): the model cannot decode the answer: \(reason)")
                    case let .entries(entries, text):
                        let encoded = try OracleJSON.encoder.encode(entries)
                        let different = try Self.fidelity.differences(encoded, Data(text.utf8))
                        if !different.isEmpty {
                            let shown = different.prefix(6).map(\.description).joined(separator: "; ")
                            Issue.record("\(label): \(different.count) value(s) change, model ≠ bundle: \(shown)")
                        }
                        #expect(entries.count == 48, "\(label)")
                        for (index, entry) in entries.enumerated() {
                            #expect(Self.keepsScale(entry), "\(label): entry \(index) has more digits than the bundle rounds to")
                        }
                        withLastTemp += entries.first?.lastTemp?.rate == nil ? 0 : 1
                        withBolus += (entries.first?.lastBolusTime ?? 0) > 0 ? 1 : 0
                    }
                }
                // the sweep reaches both first-entry extras
                #expect(withLastTemp >= Self.casesPerZone / 2)
                #expect(withBolus >= Self.casesPerZone / 2)
            }
        }

        /// Every field of every entry: `IAPSAlgorithm.iob` gives the bundle's JSON.
        @Test(arguments: zones.indices) func generatedCasesMatchTheBundle(zoneIndex: Int) throws {
            let zone = Self.zones[zoneIndex]
            let timeZone = try #require(TimeZone(identifier: zone))
            let cases = try Self.generated(zoneIndex: zoneIndex)
            try JavaScriptOracle.withLocalTimeZone(zone) { oracle in
                for (seed, input) in cases {
                    if let mismatch = try oracle.iobMismatch(input, timeZone: timeZone, comparison: Self.exact) {
                        Issue.record("seed \(seed), \(zone), clock \(input.clock): \(mismatch)")
                    }
                }
            }
        }

        /// What the generated cases of all zones reach, by number of cases.
        static func pathCounts() throws -> [String: Int] {
            var counts: [String: Int] = [:]
            for zoneIndex in zones.indices {
                for (_, input) in try generated(zoneIndex: zoneIndex) {
                    for path in paths(of: input) {
                        counts[path, default: 0] += 1
                    }
                }
            }
            return counts
        }

        static func paths(of input: IOBCase) -> Set<String> {
            var paths: Set<String> = []
            func reach(_ path: String, _ reached: Bool) {
                if reached { paths.insert(path) }
            }
            let history = input.pumpHistory
            let profile = input.profile
            let tempBasals = history.filter { $0.type == .tempBasal }
            let durations = history.filter { $0.type == .tempBasalDuration }
            let suspends = history.filter { $0.type == .pumpSuspend }.map(\.timestamp)
            let resumes = history.filter { $0.type == .pumpResume }.map(\.timestamp)

            reach("suspensions, suspend_zeros_iob on", profile.suspendZerosIOB && !suspends.isEmpty && !resumes.isEmpty)
            reach("suspensions, suspend_zeros_iob off", !profile.suspendZerosIOB && !suspends.isEmpty && !resumes.isEmpty)
            if profile.suspendZerosIOB, let resume = resumes.min() {
                reach("suspended before the history", suspends.allSatisfy { $0 > resume })
            }
            if profile.suspendZerosIOB, let suspend = suspends.max() {
                reach("still suspended", resumes.allSatisfy { $0 < suspend })
            }

            let exercise = profile.exerciseMode && profile.temptargetSet == true && (profile.minBG + profile.maxBG) / 2 >= 105
            reach("exercise ratio", exercise)
            reach("autosens ratio other than 1", !exercise && input.autosens.map { $0.ratio != 1 } == true)
            reach("no ratio", !exercise && input.autosens == nil)

            reach("percent temp", tempBasals.contains { $0.temp == .percent })
            reach("temp without rate", tempBasals.contains { $0.rate == nil })
            reach(
                "temp without duration record",
                tempBasals.contains { temp in !durations.contains { $0.timestamp == temp.timestamp } }
            )
            reach(
                "duration record without temp",
                durations.contains { duration in !tempBasals.contains { $0.timestamp == duration.timestamp } }
            )
            reach("temp stored before its duration", zip(history, history.dropFirst()).contains {
                $0.type == .tempBasal && $1.type == .tempBasalDuration && $0.timestamp == $1.timestamp
            })
            reach("the same temp twice", Set(tempBasals.map(\.timestamp)).count < tempBasals.count)
            reach("running temp", zip(history, history.dropFirst()).contains {
                $0.type == .tempBasalDuration && $1.type == .tempBasal && $0.timestamp <= input.clock
                    && $0.timestamp.addingTimeInterval(($0.durationMin ?? 0).double * 60) > input.clock.addingTimeInterval(60)
            })
            reach("bolus of 0 U", history.contains { $0.type == .bolus && $0.amount == 0 })
            reach("bolus without amount", history.contains { $0.type == .bolus && $0.amount == nil })

            var limit = input.clock
            var leftOut = false
            for event in history {
                if event.timestamp > limit {
                    leftOut = true
                } else {
                    limit = event.timestamp
                }
            }
            reach("record after now", history.contains { $0.timestamp > input.clock })
            reach("record later than the one before it", leftOut)

            let override = profile.dynamicVariables
            let scaled = override.useOverride && override.overridePercentage != 100 && override.basal
            let factor = scaled ? override.overridePercentage.double / 100 : 1
            reach("override scales the schedule", scaled)
            reach("override holds a rate at the minimum", profile.basalProfile.contains {
                $0.rate.double >= 0.01 && $0.rate.double * factor < 0.01
            })
            reach("schedule rate below the minimum", scheduleIsRejected(input))
            reach("empty schedule", profile.basalProfile.isEmpty)
            return paths
        }

        static let pathNames = [
            "suspensions, suspend_zeros_iob on", "suspensions, suspend_zeros_iob off", "suspended before the history",
            "still suspended", "exercise ratio", "autosens ratio other than 1", "no ratio", "percent temp",
            "temp without rate", "temp without duration record", "duration record without temp",
            "temp stored before its duration", "the same temp twice", "running temp", "bolus of 0 U",
            "bolus without amount", "record after now", "record later than the one before it",
            "override scales the schedule", "override holds a rate at the minimum",
            "schedule rate below the minimum", "empty schedule"
        ]

        /// The generated cases reach every path of the history the comparison is meant to cover.
        @Test func generatedCasesReachEveryPath() throws {
            let counts = try Self.pathCounts()
            for path in Self.pathNames {
                #expect(counts[path] ?? 0 > 0, "\(path)")
            }
        }

        /// Numbers and date texts exactly.
        static let exact = JSONComparison(tolerance: .absolute(0), dateTolerance: 0)

        /// Numbers exactly. Dates within 1 ms: a `Date` decoded from millisecond text can be written back one
        /// millisecond earlier (the encoder cuts the double's fraction, it does not round it).
        static let fidelity = JSONComparison(tolerance: .absolute(0), dateTolerance: 0.001)

        /// The bundle rounds activity to 4 decimals, the other amounts to 3 and a temp's duration to 2; the
        /// decoded `Decimal`s carry no digits beyond that.
        static func keepsScale(_ entry: IOBEntry) -> Bool {
            func scale(_ value: Decimal, _ digits: Int) -> Bool {
                var value = value
                var rounded = Decimal()
                NSDecimalRound(&rounded, &value, digits, .plain)
                return rounded == value
            }
            var result = scale(entry.activity, 4)
            for value in [entry.iob, entry.basaliob, entry.bolusiob, entry.netbasalinsulin, entry.bolusinsulin] {
                result = result && scale(value, 3)
            }
            if let zero = entry.iobWithZeroTemp {
                result = result && scale(zero.activity, 4)
                for value in [zero.iob, zero.basaliob, zero.bolusiob, zero.netbasalinsulin, zero.bolusinsulin] {
                    result = result && scale(value, 3)
                }
            }
            if let temp = entry.lastTemp {
                result = result && scale(temp.date, 0) && scale(temp.duration ?? 0, 2)
            }
            return result
        }
    }
#endif
