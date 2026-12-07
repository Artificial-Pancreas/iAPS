#if canImport(JavaScriptCore)
    import Foundation
    import JavaScriptCore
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
                    id: "_temp", type: .tempBasal, timestamp: clock.addingTimeInterval(-76 * 60), isMutable: false, rate: 2, temp: .absolute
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

        // MARK: Generated cases

        /// No generated case makes the bundle fail.
        @Test(arguments: zones.indices) func generatedCasesGiveNoScriptError(zoneIndex: Int) throws {
            let cases = try Self.generated(zoneIndex: zoneIndex)
            try JavaScriptOracle.withLocalTimeZone(Self.zones[zoneIndex]) { oracle in
                for (seed, input) in cases {
                    if case let .scriptError(reason) = try oracle.iob(for: input) {
                        Issue.record("seed \(seed), clock \(input.clock): script_error \(reason)")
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
                        Issue.record("\(label): script_error \(reason)")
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
