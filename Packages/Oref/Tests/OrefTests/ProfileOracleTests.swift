#if canImport(JavaScriptCore)
    import Foundation
    import JavaScriptCore
    @testable import OrefEngine
    import OrefModels
    import Testing

    /// Swift profile generation against the shipped JavaScript (`oref0-bridge.js` in JavaScriptCore), compared as
    /// the app sees it: the bundle's JSON decoded into `Profile` (see `differences`).
    /// Serialized: the JavaScript reads the process's time zone, which these tests switch.
    @Suite(.serialized) struct ProfileOracleTests {
        static let zones = [
            "UTC",
            "America/New_York", // DST at 02:00
            "Europe/Rome",
            "Australia/Lord_Howe", // half-hour DST, southern hemisphere
            "Asia/Kolkata", // +05:30, no DST
            "Asia/Kathmandu", // +05:45
            "Pacific/Kiritimati", // +14:00
            "America/Havana", // DST starts at midnight: 00:00 does not exist that day
            "America/Santiago", // DST changes at midnight
            "Africa/Cairo" // DST changes at midnight
        ]

        static let casesPerZone = 160

        // MARK: The harness itself

        @Test func bundleLoadsAndClockIsPinned() throws {
            let oracle = try JavaScriptOracle()
            oracle.setNow(Date(timeIntervalSince1970: 1_770_000_000.5))
            #expect(try oracle.number("new Date().getTime()") == 1_770_000_000_500)
            #expect(try oracle.number("Date.now()") == 1_770_000_000_500)
            #expect(try oracle.number("new Date('2026-01-01T00:00:00.250Z').getTime()") == 1_767_225_600_250)
            #expect(try oracle.number("Date.parse('2026-01-01T00:00:00Z')") == 1_767_225_600_000)
            #expect(try oracle.string("String(new Date() instanceof Date)") == "true")
        }

        @Test(arguments: zones) func timeZoneSwitchReachesJavaScript(zone: String) throws {
            let timeZone = try #require(TimeZone(identifier: zone))
            try JavaScriptOracle.withLocalTimeZone(zone) { oracle in
                for hours in stride(from: 0.0, to: 24 * 366, by: 24 * 7 + 5.25) {
                    let date = Date(timeIntervalSince1970: 1_767_225_600 + hours * 3600)
                    oracle.setNow(date)
                    let offset = try oracle.number("-new Date().getTimezoneOffset() * 60")
                    #expect(Int(offset) == timeZone.secondsFromGMT(for: date), "\(zone) at \(date)")
                }
            }
        }

        // MARK: The clock

        /// Wall-clock minutes and time since local midnight (as `medtronic-clock` computes it), every 7.5 minutes
        /// through the days around each zone's DST changes.
        @Test(arguments: zones) func localClockMatchesJavaScript(zone: String) throws {
            let timeZone = try #require(TimeZone(identifier: zone))
            try JavaScriptOracle.withLocalTimeZone(zone) { oracle in
                // lib/medtronic-clock.js (module 972 of the bundle), with offset 0
                oracle.context.evaluateScript("""
                function medtronicMidnight() {
                  var t = new Date; t.setHours("00"); t.setMinutes("00"); t.setSeconds("00"); return t.getTime();
                }
                """)
                var checked = 0
                for day in ProfileCaseGenerator.interestingDays(in: timeZone) {
                    for step in 0 ..< 400 {
                        let now = day.addingTimeInterval(-3 * 3600 + Double(step) * 450 + 0.5)
                        let clock = LocalClock(now: now, timeZone: timeZone)
                        oracle.setNow(now)
                        let minutes = try oracle.number("new Date().getHours() * 60 + new Date().getMinutes()")
                        let elapsed = try oracle.number("(new Date().getTime() - medtronicMidnight()) / 1000")
                        #expect(Double(clock.minutesOfDay) == minutes, "minutes of day, \(zone) at \(now)")
                        #expect(clock.secondsSinceStartOfDay.rounded(.down) == elapsed, "since midnight, \(zone) at \(now)")
                        checked += 1
                    }
                }
                #expect(checked >= 1600)
            }
        }

        // MARK: Numbers

        /// The two rounding helpers against `Math.round`: the same for every value except where `x + 0.5` is
        /// not exact — 0.49999999999999994 (the double below 0.5) and odd integers from 2^52.
        @Test func roundingHelpersMatchMathRound() throws {
            let oracle = try JavaScriptOracle()
            var rng = SeededGenerator(seed: 7)
            var values: [Double] = [
                0, -0.0, 1, -1, 0.5, 1.5, 2.5, -0.5, -1.5, -2.5, 0.1, 0.07, 1.005, 2.675, 1.0005, 0.5005, 0.0005,
                0.0004999, 1E-6, 9.9E-7, 1E-7, 123_456.789, 5E-324, 0.1 + 0.2, 100.0 / 3, 5.3 * 18, 94.5, -94.5,
                -0.49999999999999994, 0.5000000000000001, 1_099_511_627_775.4995
            ]
            for _ in 0 ..< 3000 {
                switch Int.random(in: 0 ..< 4, using: &rng) {
                case 0: values.append(Double(bitPattern: rng.next()))
                case 1: values.append(Double(Int.random(in: -40000 ... 40000, using: &rng)) / 8000)
                case 2: values.append(Double.random(in: -50 ... 50, using: &rng))
                default: values.append(Double(Int.random(in: 0 ... 100_000, using: &rng)) / 10000)
                }
            }
            oracle.context.evaluateScript("function probe(x) { return [Math.round(x), Math.round(x * 1000) / 1000]; }")
            let probe = try #require(oracle.context.objectForKeyedSubscript("probe"))
            var checked = 0
            for value in values where value.isFinite && abs(value) < 0x1P40 {
                let answer = try #require(probe.call(withArguments: [value]).toArray() as? [Double])
                #expect(value.roundHalfUp == answer[0], "Math.round(\(value))")
                #expect(value.roundToScale(3) == answer[1], "Math.round(\(value) * 1000) / 1000")
                checked += 1
            }
            #expect(checked > 2000)

            // the exception
            #expect(try oracle.number("Math.round(0.49999999999999994)") == 0)
            #expect(0.49999999999999994.roundHalfUp == 1)
        }

        // MARK: Profiles

        /// Generated inputs (`ProfileCaseGenerator`) in every zone: where JavaScript fails Swift must throw,
        /// elsewhere the profiles must be equal within `Tolerance`.
        @Test(arguments: zones.indices) func generatedCasesMatchJavaScript(zoneIndex: Int) throws {
            let zone = Self.zones[zoneIndex]
            let timeZone = try #require(TimeZone(identifier: zone))
            try JavaScriptOracle.withLocalTimeZone(zone) { oracle in
                let generator = ProfileCaseGenerator(timeZone: timeZone)
                var succeeded = 0
                var failed = 0
                var withTempTarget = 0
                for index in 0 ..< Self.casesPerZone {
                    let seed = UInt64(zoneIndex * 1_000_000 + index)
                    let input = generator.make(seed: seed)
                    #expect(!input.hasBasalRoundingEdge, "seed \(seed): the generator made a rounding-edge rate")
                    switch try oracle.compare(input, timeZone: timeZone) {
                    case let .mismatch(message):
                        Issue.record("seed \(seed), \(zone), clock \(input.clock): \(message)")
                    case let .bothSucceeded(profile):
                        succeeded += 1
                        withTempTarget += profile.temptargetSet == true ? 1 : 0
                    case let .bothFailed(_, error):
                        failed += 1
                        // the generator stays inside what Swift accepts up front
                        switch error {
                        case .carbRatiosInExchanges,
                             .inputOutOfRange:
                            Issue.record("seed \(seed): the generator made an input Swift rejects up front: \(error)")
                        default: break
                        }
                    }
                }
                // the sweep must not degenerate into all-failures or all-successes
                #expect(succeeded >= Self.casesPerZone * 2 / 5, "\(succeeded) of \(Self.casesPerZone) cases built a profile")
                #expect(failed >= Self.casesPerZone / 10, "\(failed) of \(Self.casesPerZone) cases failed")
                #expect(withTempTarget >= 5)
            }
        }
    }
#endif
