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

        // MARK: Pump history records

        static let noon = ProfileCase.instant("2026-06-10T12:00:00Z")

        static func record(
            _ type: EventType,
            minutesAgo: Double,
            amount: Decimal? = nil,
            minutes: Decimal? = nil,
            rate: Decimal? = nil,
            id: String? = nil
        ) -> PumpHistoryEvent {
            PumpHistoryEvent(
                id: id ?? "\(type.rawValue) \(minutesAgo)", type: type, timestamp: noon.addingTimeInterval(-minutesAgo * 60),
                amount: amount, durationMin: minutes, rate: rate, temp: type == .tempBasal ? .absolute : nil
            )
        }

        /// 1 U/h all day; the history newest first.
        static func plainCase(_ pumpHistory: [PumpHistoryEvent]) throws -> IOBCase {
            IOBCase(profile: try IOBCase.plainProfile(clock: noon, timeZone: .gmt), pumpHistory: pumpHistory, clock: noon)
        }

        static func temp(minutesAgo: Double, rate: Decimal, minutes: Decimal) -> [PumpHistoryEvent] {
            [
                record(.tempBasalDuration, minutesAgo: minutesAgo, minutes: minutes),
                record(.tempBasal, minutesAgo: minutesAgo, rate: rate)
            ]
        }

        /// A temp basal without duration record counts no insulin: only the 0.1 U of the later temp, which
        /// is the last temp.
        @Test func tempWithoutDurationRecordCountsNoInsulin() throws {
            let recorded = try Self.plainCase(Self.temp(minutesAgo: 10, rate: 2, minutes: 5))
            let withStray = try Self.plainCase(recorded.pumpHistory + [Self.record(.tempBasal, minutesAgo: 40, rate: 4)])
            expectIOBMatchesJavaScript(withStray, zone: "UTC")
            let entries = try withStray.swiftIOB(timeZone: .gmt)
            #expect(entries.first?.netbasalinsulin == dec("0.1"))
            #expect(entries.first?.lastTemp?.rate == 2)
            #expect(try entries == recorded.swiftIOB(timeZone: .gmt))
        }

        /// A temp basal without duration record still ends the temp before it: 10 of its 30 minutes count.
        @Test func tempWithoutDurationRecordEndsTheTempBeforeIt() throws {
            let input = try Self.plainCase(
                [Self.record(.tempBasal, minutesAgo: 30, rate: 4)] + Self.temp(minutesAgo: 40, rate: 2, minutes: 30)
            )
            expectIOBMatchesJavaScript(input, zone: "UTC")
            let entries = try input.swiftIOB(timeZone: .gmt)
            #expect(entries.first?.netbasalinsulin == dec("0.15"))
            #expect(entries.first?.lastTemp?.duration == 10)
        }

        /// A record repeated (same type and id) counts once; two boluses of one second are two.
        @Test func repeatedRecordCountsOnce() throws {
            let bolus = Self.record(.bolus, minutesAgo: 20, amount: 1)
            let other = Self.record(.bolus, minutesAgo: 20, amount: 1, id: "another")
            let filler = Self.record(.bolus, minutesAgo: 30, amount: dec("0.5"))
            for (history, expected) in [([bolus, bolus], 1), ([bolus, filler, bolus], dec("1.5")), ([bolus, other], 2)] {
                let input = try Self.plainCase(history)
                expectIOBMatchesJavaScript(input, zone: "UTC")
                #expect(try input.swiftIOB(timeZone: .gmt).first?.bolusinsulin == expected)
            }
        }

        /// Every record is read, in whatever order they come.
        @Test func recordsAreReadInAnyOrder() throws {
            let input = try Self.plainCase([
                Self.record(.pumpAlarm, minutesAgo: 50),
                Self.record(.bolus, minutesAgo: 40, amount: 1),
                Self.record(.bolus, minutesAgo: 60, amount: 3)
            ])
            expectIOBMatchesJavaScript(input, zone: "UTC")
            let first = try #require(try input.swiftIOB(timeZone: .gmt).first)
            #expect(first.bolusinsulin == 4)
            #expect(first.lastBolusTime == UInt64(Self.noon.addingTimeInterval(-40 * 60).timeIntervalSince1970 * 1000))
        }

        /// Records after now change nothing: a bolus, a temp basal, a suspend and a resume.
        @Test(arguments: [false, true]) func recordsAfterNowAreLeftOut(suspendZerosIOB: Bool) throws {
            let before = Self.temp(minutesAgo: 20, rate: 2, minutes: 10) + [Self.record(.bolus, minutesAgo: 30, amount: 1)]
            let ahead = [Self.record(.pumpResume, minutesAgo: -7), Self.record(.pumpSuspend, minutesAgo: -5)]
                + Self.temp(minutesAgo: -4, rate: 3, minutes: 30) + [Self.record(.bolus, minutesAgo: -3, amount: 1)]
            for history in [[], before] {
                var without = try Self.plainCase(history)
                without.profile.suspendZerosIOB = suspendZerosIOB
                var with = without
                with.pumpHistory = ahead + history
                expectIOBMatchesJavaScript(with, zone: "UTC")
                #expect(try with.swiftIOB(timeZone: .gmt) == without.swiftIOB(timeZone: .gmt))
            }
        }

        /// A resume after now does not end a suspension: the pump is still suspended.
        @Test func resumeAfterNowLeavesThePumpSuspended() throws {
            var suspended = try Self.plainCase([Self.record(.pumpSuspend, minutesAgo: 30)])
            suspended.profile.suspendZerosIOB = true
            var resumedAhead = suspended
            resumedAhead.pumpHistory.insert(Self.record(.pumpResume, minutesAgo: -5), at: 0)
            expectIOBMatchesJavaScript(resumedAhead, zone: "UTC")
            let entries = try resumedAhead.swiftIOB(timeZone: .gmt)
            #expect(entries.first?.netbasalinsulin == dec("-0.5"))
            #expect(try entries == suspended.swiftIOB(timeZone: .gmt))
        }

        /// A temp basal of a negative duration is not the last temp, one of 0 minutes neither.
        @Test(arguments: [-5, 0] as [Decimal]) func lastTempNeedsADurationAboveZero(minutes: Decimal) throws {
            let input = try Self.plainCase(Self.temp(minutesAgo: 10, rate: 2, minutes: minutes))
            expectIOBMatchesJavaScript(input, zone: "UTC")
            let first = try #require(try input.swiftIOB(timeZone: .gmt).first)
            #expect(first.lastTemp == IOBEntry.LastTemp(rate: nil, timestamp: nil, started_at: nil, date: 0, duration: nil))
            #expect(first.netbasalinsulin == 0)

            // the temp before it is the last one then
            let earlier = try Self.plainCase(input.pumpHistory + Self.temp(minutesAgo: 40, rate: 3, minutes: 20))
            expectIOBMatchesJavaScript(earlier, zone: "UTC")
            let lastTemp = try #require(try earlier.swiftIOB(timeZone: .gmt).first?.lastTemp)
            #expect(lastTemp.rate == 3)
            #expect(lastTemp.duration == 20)
        }

        /// 2 U/h for 30 minutes in exercise mode with a temp target of 120 mg/dL: against 1 U/h × the ratio.
        /// A half-basal target of 100 or less has no ratio of its own, or one above `autosens_max`.
        @Test(arguments: [
            // autosens_max
            (80, 1.2, "0.4"),
            (100, 1.2, "0.4"),
            (90, 1.2, "0.4"),
            (100, 0.7, "0.65"),
            (100, 2, "0"),
            // 50 / 30 held at autosens_max, and not held
            (50, 1.2, "0.4"),
            (50, 2, "0.15"),
            // 60 / 80, and held at autosens_max
            (160, 1.2, "0.65"),
            (0, 1.2, "0.65"),
            (160, 0.7, "0.65"),
            (160, 0.5, "0.75"),
            // 20 / 40
            (120, 1.2, "0.75"),
            // a ratio of 0 scales nothing
            (160, 0, "0.5"),
            (100, 0, "0.5")
        ] as [(Double, Double, String)])  func exerciseRatio(
            halfBasalTarget: Double,
            autosensMax: Double,
            netBasalInsulin: String
        ) throws {
            var input = try Self.plainCase(Self.temp(minutesAgo: 40, rate: 2, minutes: 30))
            input.profile.exerciseMode = true
            input.profile.temptargetSet = true
            input.profile.minBG = 120
            input.profile.maxBG = 120
            input.profile.halfBasalExerciseTarget = halfBasalTarget
            input.profile.autosensMax = autosensMax
            // not used in exercise mode
            input.autosens = Autosens(ratio: dec("0.9"), newisf: nil)
            expectIOBMatchesJavaScript(input, zone: "UTC")
            #expect(try input.swiftIOB(timeZone: .gmt).first?.netbasalinsulin == dec(netBasalInsulin))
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

        /// While the pump is still suspended (with `suspend_zeros_iob`) the zero temp ahead keeps its length:
        /// an hour on, an hour of it is missing on top of the 8 minutes suspended.
        @Test func zeroTempAheadKeepsItsLengthWhileSuspended() throws {
            var input = try Self.plainCase([Self.record(.pumpSuspend, minutesAgo: 8)])
            input.profile.suspendZerosIOB = true
            expectIOBMatchesJavaScript(input, zone: "UTC")
            let suspended = try input.swiftIOB(timeZone: .gmt)
            #expect(suspended[0].netbasalinsulin == dec("-0.15"))
            #expect(suspended[12].netbasalinsulin == dec("-0.15"))
            #expect(suspended[12].iobWithZeroTemp?.netbasalinsulin == dec("-1.15"))
            #expect(suspended.dropFirst().allSatisfy { ($0.iobWithZeroTemp?.iob ?? 0) < $0.iob })

            // under a running temp as well
            input.pumpHistory += Self.temp(minutesAgo: 20, rate: 2, minutes: 30)
            expectIOBMatchesJavaScript(input, zone: "UTC")
            let underTemp = try input.swiftIOB(timeZone: .gmt)
            #expect(underTemp.dropFirst().allSatisfy { ($0.iobWithZeroTemp?.iob ?? 0) < $0.iob })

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
            if profile.suspendZerosIOB, let suspend = suspends.filter({ $0 <= input.clock }).max() {
                reach("still suspended", resumes.allSatisfy { $0 < suspend || $0 > input.clock })
            }

            let target = (profile.minBG + profile.maxBG) / 2
            let exercise = profile.exerciseMode && profile.temptargetSet == true && target >= 105
            reach("exercise ratio", exercise)
            if exercise {
                let c = (profile.halfBasalExerciseTarget == 0 ? 160 : profile.halfBasalExerciseTarget) - 100
                let own = c * (c + target - 100) > 0
                reach("exercise ratio, half-basal target above 100", c > 0)
                reach("exercise ratio, half-basal target 100", c == 0)
                reach("exercise ratio, half-basal target below 100", c < 0)
                reach("exercise ratio is autosens_max", !own && profile.autosensMax != 0)
                reach("exercise ratio held at autosens_max", own && c / (c + target - 100) > profile.autosensMax)
                reach("exercise ratio under autosens_max", own && c / (c + target - 100) < profile.autosensMax)
                reach("exercise ratio, autosens_max 0", profile.autosensMax == 0)
            }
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
            reach("temp of a negative duration", durations.contains { ($0.durationMin ?? 0) < 0 })
            reach("running temp", zip(history, history.dropFirst()).contains {
                $0.type == .tempBasalDuration && $1.type == .tempBasal && $0.timestamp <= input.clock
                    && $0.timestamp.addingTimeInterval(($0.durationMin ?? 0).double * 60) > input.clock.addingTimeInterval(60)
            })
            reach("bolus of 0 U", history.contains { $0.type == .bolus && $0.amount == 0 })
            reach("bolus without amount", history.contains { $0.type == .bolus && $0.amount == nil })

            let upToNow = history.filter { $0.timestamp <= input.clock }
            var first: [String: PumpHistoryEvent] = [:]
            var repeated = false
            var repeatedWithOtherValues = false
            for event in upToNow {
                let key = "\(event.type.rawValue)|\(event.id)"
                if let earlier = first[key] {
                    repeated = repeated || earlier == event
                    repeatedWithOtherValues = repeatedWithOtherValues || earlier != event
                } else {
                    first[key] = event
                }
            }
            reach("repeated record", repeated)
            reach("repeated bolus", upToNow.contains { event in
                event.type == .bolus && (event.amount ?? 0) != 0 && upToNow.filter { $0 == event }.count > 1
            })
            reach("record under the id of another", repeatedWithOtherValues)
            reach("record after now", history.contains { $0.timestamp > input.clock })
            reach("suspend after now", suspends.contains { $0 > input.clock })
            reach("resume after now", resumes.contains { $0 > input.clock })
            if profile.suspendZerosIOB, let suspend = suspends.filter({ $0 <= input.clock }).max() {
                reach("still suspended, a resume after now", resumes.contains { $0 > input.clock } && resumes.allSatisfy {
                    $0 < suspend || $0 > input.clock
                })
            }
            reach("record later than the one before it", zip(upToNow, upToNow.dropFirst()).contains {
                $1.timestamp > $0.timestamp
            })
            reach("bolus later than the record before it", zip(upToNow, upToNow.dropFirst()).contains {
                $1.timestamp > $0.timestamp && $1.type == .bolus && ($1.amount ?? 0) != 0
            })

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
            "still suspended", "still suspended, a resume after now", "exercise ratio",
            "exercise ratio, half-basal target above 100", "exercise ratio, half-basal target 100",
            "exercise ratio, half-basal target below 100", "exercise ratio is autosens_max",
            "exercise ratio held at autosens_max", "exercise ratio under autosens_max", "exercise ratio, autosens_max 0",
            "temp of a negative duration", "repeated record", "repeated bolus", "record under the id of another",
            "suspend after now", "resume after now", "bolus later than the record before it", "autosens ratio other than 1",
            "no ratio", "percent temp",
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
