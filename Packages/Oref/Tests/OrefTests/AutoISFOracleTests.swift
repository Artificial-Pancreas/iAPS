#if canImport(JavaScriptCore)
    import Foundation
    import JavaScriptCore
    @testable import OrefCore
    import OrefIAPS
    import OrefModels
    import Testing

    /// The shipped JavaScript's `autoisf` through the oracle, and what the app's model makes of its answer.
    /// Serialized: the oracle switches the process's time zone (the stage itself reads no local time).
    @Suite(.serialized) struct AutoISFOracleTests {
        static let zones = IOBOracleTests.zones

        static let casesPerZone = 100

        static func generated(zoneIndex: Int) throws -> [(seed: UInt64, input: AutoISFCase)] {
            let generator = AutoISFCaseGenerator(timeZone: try #require(TimeZone(identifier: zones[zoneIndex])))
            return (0 ..< casesPerZone).map { index in
                let seed = UInt64(zoneIndex * 1_000_000 + index)
                return (seed, generator.make(seed: seed))
            }
        }

        /// Numbers to the last digits of a double (the model's `Decimal` reads some a few units in the last place
        /// off, `1.005` as `1.0049999999999997`); the keys of an override's Auto ISF settings the stage copies into
        /// `iaps` that `OrefSettings` has no place for are left out.
        static let fidelity = JSONComparison(
            tolerance: JSONComparison.Tolerance(relative: 1E-15, absolute: 0),
            ignoredPaths: [
                "iaps.iTime_target", "iaps.ketoProtect", "iaps.variableKetoProtect", "iaps.ketoProtectBasalPercent",
                "iaps.ketoProtectAbsolut", "iaps.ketoProtectBasalAbsolut"
            ],
            dateTolerance: 0
        )

        // MARK: Plain cases

        static let noon = ProfileCase.instant("2026-06-10T12:00:00Z")

        /// Readings every 5 minutes back from noon, newest first.
        static func readings(_ count: Int, value: (Int) -> Int = { _ in 150 }) -> [OrefGlucoseRecord] {
            (0 ..< count).map { MealCase.reading(at: noon.addingTimeInterval(-Double($0) * 300), glucose: value($0)) }
        }

        /// 1 U/h, ISF 50, target 100, Auto ISF on with its defaults, the loop closed, 2 h of readings at 150,
        /// 0.5 U on board, an autosens ratio of 1.
        static func plainCase(glucose: [OrefGlucoseRecord] = readings(24)) throws -> AutoISFCase {
            var profile = try IOBCase.plainProfile(clock: noon, timeZone: .gmt)
            profile.iaps.autoisf = true
            profile.iaps.closedLoop = true
            profile.maxIOB = 5
            return AutoISFCase(
                profile: profile,
                glucose: glucose,
                iob: [AutoISFCaseGenerator.entry(iob: 0.5, at: noon)],
                autosens: Autosens(ratio: 1, newisf: nil),
                clock: noon
            )
        }

        /// The bundle's answer and log; records an issue unless `IAPSAlgorithm.autoISF` gives the same
        /// (`autoISFMismatch`).
        static func answer(
            _ input: AutoISFCase,
            sourceLocation: SourceLocation = #_sourceLocation
        ) throws -> (AutoISFOutcome, AutoISFRunLog) {
            try JavaScriptOracle.withLocalTimeZone("UTC") { oracle in
                let (outcome, log) = try oracle.autoISFWithLog(for: input)
                if let mismatch = try oracle.autoISFMismatch(input, javaScript: outcome, log: log) {
                    Issue.record("Swift disagrees: \(mismatch)", sourceLocation: sourceLocation)
                }
                return (outcome, log)
            }
        }

        static func profile(_ input: AutoISFCase, sourceLocation: SourceLocation = #_sourceLocation) throws -> Profile {
            let (outcome, _) = try answer(input, sourceLocation: sourceLocation)
            return try #require(outcome.profile, "\(outcome)", sourceLocation: sourceLocation)
        }

        typealias AutoISFOutcome = JavaScriptOracle.AutoISFOutcome

        /// With Auto ISF off the profile comes back marked, without a ratio and without an SMB decision.
        @Test func offReturnsTheProfileMarked() throws {
            var input = try Self.plainCase()
            input.profile.iaps.autoisf = false
            let (outcome, log) = try Self.answer(input)
            let profile = try #require(outcome.profile)
            #expect(profile.autoISFReasons == "Auto ISF Disabled" && !profile.iaps.autoisf)
            #expect(profile.aisf == nil && profile.microbolusAllowed == nil && profile.autoISFString == nil)
            #expect(log.decisions == [.disabled])
        }

        /// An exercise setting with a high temp target (or override target) turns the stage off; SMBs are
        /// marked allowed.
        @Test func exerciseTurnsTheStageOff() throws {
            var input = try Self.plainCase()
            input.profile.exerciseMode = true
            input.profile.temptargetSet = true
            input.profile.minBG = 118
            var profile = try Self.profile(input)
            #expect(profile.autoISFReasons == "Auto ISF Disabled by Exercise" && !profile.iaps.autoisf)
            #expect(profile.microbolusAllowed == true && profile.aisf == nil)

            input.profile.minBG = 117
            profile = try Self.profile(input)
            #expect(profile.aisf != nil && profile.iaps.autoisf)

            // an override target counts whether a temp target is set or not
            input.profile.dynamicVariables.useOverride = true
            input.profile.dynamicVariables.overrideTarget = 118
            profile = try Self.profile(input)
            #expect(profile.autoISFReasons == "Auto ISF Disabled by Exercise")
        }

        /// Without autosens (the app sends none when the autosens stage failed) the run fails once it gets to
        /// the ratio; off or exercising it does not.
        @Test func withoutAutosensTheRunFails() throws {
            var input = try Self.plainCase()
            input.autosens = nil
            guard case let .scriptError(reason) = try Self.answer(input).0 else {
                Issue.record("an answer without autosens")
                return
            }
            #expect(reason.contains("ratio"))
            input.profile.iaps.autoisf = false
            #expect(try Self.answer(input).0.profile != nil)
        }

        /// The override's Auto ISF settings replace the profile's (all of them but `id`, the night window
        /// too) only with the override in use; the IOB threshold is the override's whenever its settings are
        /// marked in use.
        @Test func overrideSettingsAreMergedWithAnOverrideInUse() throws {
            var input = try Self.plainCase()
            var rng = SeededGenerator(seed: 1)
            var overrides = AutoISFCaseGenerator.autoISF(&rng, id: "override")
            overrides.autoisf_max = 2
            overrides.autoisf_min = 0.5
            overrides.iobThresholdPercent = 5
            overrides.nightTime = NightTimeConfiguration(startHour: 1, startMinute: 2, endHour: 3, endMinute: 4, enabled: true)
            input.profile.dynamicVariables.autoISFoverrides = overrides
            input.profile.dynamicVariables.aisfOverridden = true

            input.profile.dynamicVariables.useOverride = true
            var profile = try Self.profile(input)
            #expect(profile.iaps.autoisf_max == 2 && profile.iaps.nightTime == overrides.nightTime)
            #expect(profile.microbolusAllowed == false)

            // not from the app: marked in use without an override
            input.profile.dynamicVariables.useOverride = false
            profile = try Self.profile(input)
            #expect(profile.iaps.autoisf_max.double == 1.2 && profile.iaps.nightTime == .default)
            #expect(profile.microbolusAllowed == false)
            #expect(profile.autoISFReasons?.contains("SMBs disabled (threshold)") == true)
        }

        /// The stage does not read the night window: the app does not run it at night, and the window only
        /// comes back (from the override, when merged) in `iaps`.
        @Test func theNightWindowIsNotRead() throws {
            var input = try Self.plainCase()
            let day = try Self.answer(input)
            input.profile.iaps.nightTime = NightTimeConfiguration(
                startHour: 0,
                startMinute: 0,
                endHour: 23,
                endMinute: 59,
                enabled: true
            )
            let night = try Self.answer(input)
            #expect(day.1 == night.1)
            #expect(day.0.profile?.aisf == night.0.profile?.aisf && night.0.profile?.aisf != nil)
        }

        /// With an override target above 6 the ratio is worked out against it, a temp target set or not.
        @Test func anOverrideTargetIsUsedOverATempTarget() throws {
            var input = try Self.plainCase(glucose: Self.readings(24) { _ in 130 })
            input.profile.iaps.lowerISFrangeWeight = 0.5
            input.profile.iaps.higherISFrangeWeight = 0.3
            input.profile.temptargetSet = true
            input.profile.minBG = 80
            input.profile.maxBG = 80
            let tempTarget = try Self.profile(input)
            input.profile.dynamicVariables.useOverride = true
            input.profile.dynamicVariables.overrideTarget = 140
            let both = try Self.profile(input)
            #expect(try #require(tempTarget.aisf) > 1)
            #expect(try #require(both.aisf) < 1)
        }

        /// A range under 10 is read as mmol/L and divided by 0.0555; the app stores the range in mg/dL.
        @Test func anSMBRangeUnder10IsReadAsMmol() throws {
            var input = try Self.plainCase(glucose: Self.readings(24) { _ in 120 })
            input.profile.iaps.smbDeliveryRatioMin = 0.5
            input.profile.iaps.smbDeliveryRatioMax = 1
            input.profile.iaps.smbDeliveryRatioBGrange = 40
            #expect(try Self.profile(input).smbDeliveryRatio == 0.75)
            input.profile.iaps.smbDeliveryRatioBGrange = 9
            // 20 of 9 / 0.0555 = 162 mg/dL
            #expect(try Self.profile(input).smbDeliveryRatio == 0.56)
            input.profile.iaps.smbDeliveryRatioBGrange = 10
            #expect(try Self.profile(input).smbDeliveryRatio == 1)
        }

        /// B30 starts from the first manual bolus of the history at or before the clock (SMBs skipped,
        /// external ones counted): with a temp target under the level, the loop closed, a bolus at least the
        /// start amount within the duration. Its rate is the current basal times the factor, at most max_basal.
        @Test func b30StartsFromTheNewestManualBolus() throws {
            var input = try Self.plainCase(glucose: Self.readings(24) { _ in 120 })
            input.profile.iaps.use_B30 = true
            input.profile.temptargetSet = true
            input.profile.minBG = 90
            input.profile.maxBasal = 3
            func bolus(_ minutes: Double, _ amount: Decimal, smb: Bool = false) -> PumpHistoryEvent {
                PumpHistoryEvent(
                    id: "\(minutes)", type: .bolus, timestamp: Self.noon.addingTimeInterval((-minutes * 60).rounded()),
                    amount: amount,
                    isSMB: smb, isExternal: false
                )
            }
            input.pumpHistory = [bolus(5, 2, smb: true), bolus(10, 2)]
            var profile = try Self.profile(input)
            #expect(profile.setBasal == true && profile.basalRate == 3)
            #expect(profile.microbolusAllowed == false)

            input.pumpHistory = [bolus(5, 1), bolus(10, 2)]
            profile = try Self.profile(input)
            #expect(profile.setBasal == nil && profile.microbolusAllowed == true)

            // minutes rounded to 1 decimal: 30 min 2 s is 30.0, 30 min 4 s is 30.1
            input.pumpHistory = [bolus(30 + 2.0 / 60, 2)]
            #expect(try Self.profile(input).setBasal == true)
            input.pumpHistory = [bolus(30 + 4.0 / 60, 2)]
            #expect(try Self.profile(input).setBasal == nil)
        }

        /// `javaScriptText` writes doubles as JavaScriptCore's `String(x)` does: random bit patterns, hundredths,
        /// numbers of every magnitude and the edges of the plain notation.
        @Test func numberTextIsJavaScripts() throws {
            var rng = SeededGenerator(seed: 7)
            var values: [Double] = [0, -0.0, 1E21, 1E21.nextDown, 1E-6, 1E-6.nextDown, 1E-7, .ulpOfOne, .leastNonzeroMagnitude]
            for _ in 0 ..< 20000 {
                values.append(Double(bitPattern: rng.next()))
            }
            for _ in 0 ..< 5000 {
                values.append(Double(Int.random(in: -100_000 ... 100_000, using: &rng)) / 100)
            }
            for _ in 0 ..< 5000 {
                values.append(Double.random(in: -1 ..< 1, using: &rng) * pow(10, Double(Int.random(in: -12 ... 25, using: &rng))))
            }
            let context = try #require(JSContext())
            context.setObject(values, forKeyedSubscript: "values" as NSString)
            let text = try #require(context.evaluateScript("JSON.stringify(values.map(String))")?.toString())
            let expected = try JSONDecoder().decode([String].self, from: Data(text.utf8))
            #expect(expected.count == values.count)
            var wrong = 0
            for (value, javaScript) in zip(values, expected) where value.javaScriptText != javaScript {
                wrong += 1
                if wrong <= 5 {
                    Issue.record("\(value.bitPattern): swift \(value.javaScriptText) ≠ js \(javaScript)")
                }
            }
            #expect(wrong == 0)
        }

        /// The IOB threshold is a share of the preference's max IOB, not of an override's.
        @Test func theIOBThresholdIsAShareOfThePreferencesMaxIOB() throws {
            var input = try Self.plainCase()
            input.profile.iaps.iobThresholdPercent = 50
            input.iob = [AutoISFCaseGenerator.entry(iob: 2, at: Self.noon)]
            input.profile.dynamicVariables.useOverride = true
            input.profile.dynamicVariables.advancedSettings = true
            input.profile.dynamicVariables.overrideMaxIOB = true
            input.profile.dynamicVariables.maxIOB = 2
            let profile = try Self.profile(input)
            // 50 % of 5 U: SMBs allowed, limited to (3.25 − 2) U of 1 U/h basal
            #expect(profile.microbolusAllowed == true && profile.maxSMBBasalMinutes == 30)
            #expect(profile.dynamicVariables.smbMinutes == 30 && profile.autoISFReasons?.contains("Max SMB") == false)
            input.profile.dynamicVariables.smbMinutes = 90
            let limited = try Self.profile(input)
            #expect(limited.maxSMBBasalMinutes == 75 && limited.dynamicVariables.smbMinutes == 75)
        }

        /// An override's record without the newer fields (read as 0): no SMBs at any IOB of 0 or more, and a
        /// ratio held at 0.
        @Test func anOverrideRecordWithoutFieldsTurnsSMBsOff() throws {
            var input = try Self.plainCase(glucose: Self.readings(24) { _ in 200 })
            var rng = SeededGenerator(seed: 3)
            var record = AutoISFCaseGenerator.recordWithoutFields(&rng)
            record.autoisf = true
            input.profile.dynamicVariables.useOverride = true
            input.profile.dynamicVariables.aisfOverridden = true
            input.profile.dynamicVariables.autoISFoverrides = record
            let profile = try Self.profile(input)
            #expect(profile.aisf == 0 && profile.microbolusAllowed == false)
            #expect(profile.autoISFReasons?.hasSuffix("SMBs disabled (threshold)") == true)
        }

        /// Of two readings or more, none with a value: the run fails, whether Auto ISF would stop for exercise
        /// or not.
        @Test func readingsWithoutValuesFail() throws {
            let empty = [
                OrefGlucoseRecord(
                    date: Int(Self.noon.timeIntervalSince1970 * 1000),
                    dateString: nil,
                    sgv: 0,
                    glucose: 0,
                    type: "sgv",
                    noise: nil
                ),
                OrefGlucoseRecord(
                    date: Int(Self.noon.timeIntervalSince1970 * 1000) - 300_000,
                    dateString: nil,
                    sgv: nil,
                    glucose: nil,
                    type: "sgv",
                    noise: nil
                )
            ]
            var input = try Self.plainCase(glucose: empty)
            #expect(try Self.answer(input).0.profile == nil)
            #expect(throws: AutoISFError.noGlucoseValue) { try input.swiftProfile() }
            input.profile.exerciseMode = true
            input.profile.temptargetSet = true
            input.profile.minBG = 120
            #expect(try Self.answer(input).0.profile == nil)
        }

        /// A bolus from outside the pump starts B30 as well; one after the clock does not count.
        @Test func anExternalBolusStartsB30() throws {
            var input = try Self.plainCase(glucose: Self.readings(24) { _ in 120 })
            input.profile.iaps.use_B30 = true
            input.profile.temptargetSet = true
            input.profile.minBG = 90
            input.pumpHistory = [
                PumpHistoryEvent(
                    id: "later",
                    type: .bolus,
                    timestamp: Self.noon.addingTimeInterval(60),
                    amount: 0.5,
                    isSMB: false
                ),
                PumpHistoryEvent(
                    id: "external",
                    type: .bolus,
                    timestamp: Self.noon.addingTimeInterval(-600),
                    amount: 2,
                    isExternal: true
                )
            ]
            let profile = try Self.profile(input)
            #expect(profile.setBasal == true && profile.autoISFString?.contains("min remaining: 20") == true)
        }

        // MARK: Generated cases

        /// A seed gives the same input every time, and the next seed another one.
        @Test func generatorIsDeterministic() throws {
            // the encoder's key order is not fixed
            func input(_ generator: AutoISFCaseGenerator, _ seed: UInt64) throws -> Data {
                let text = try generator.make(seed: seed).javaScriptInput()
                let object = try JSONSerialization.jsonObject(with: Data(text.utf8))
                return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
            }
            for zoneIndex in Self.zones.indices {
                let generator = AutoISFCaseGenerator(timeZone: try #require(TimeZone(identifier: Self.zones[zoneIndex])))
                for index in 0 ..< 10 {
                    let seed = UInt64(zoneIndex * 1_000_000 + index)
                    let first = try input(generator, seed)
                    #expect(try input(AutoISFCaseGenerator(timeZone: generator.timeZone), seed) == first, "seed \(seed)")
                    #expect(try input(generator, seed + 1) != first, "seed \(seed)")
                }
            }
        }

        /// The script error the bundle reports for a case, nil for none: without autosens once the run gets
        /// to the ratio.
        static func expectedScriptError(_ input: AutoISFCase) -> String? {
            input.autosens == nil && input.computesRatio ? "ratio" : nil
        }

        /// The bundle answers every generated case with a `Profile` the model holds whole (apart from the keys
        /// `fidelity` leaves out), or fails as `expectedScriptError` says. Off or exercising, the profile is
        /// marked and has no ratio; otherwise the ratio is 1 or between the case's limits, 2 decimals, SMBs are
        /// decided, and a B30 rate is at most max_basal.
        @Test(arguments: zones.indices) func generatedCasesDecodeOrFailAsEnumerated(zoneIndex: Int) throws {
            let zone = Self.zones[zoneIndex]
            let cases = try Self.generated(zoneIndex: zoneIndex)
            try JavaScriptOracle.withLocalTimeZone(zone) { oracle in
                var answered = 0
                for (seed, input) in cases {
                    let label = "seed \(seed), \(zone)"
                    let expected = Self.expectedScriptError(input)
                    let (outcome, log) = try oracle.autoISFWithLog(for: input)
                    switch outcome {
                    case let .scriptError(reason):
                        #expect(expected.map { reason.contains($0) } == true, "\(label): script_error \(reason)")
                    case let .undecodable(reason, text):
                        Issue.record("\(label): the app cannot decode \(text.prefix(300)): \(reason)")
                    case let .profile(profile, text):
                        answered += 1
                        #expect(expected == nil, "\(label): an answer, not \(expected ?? "")")
                        let different = try Self.fidelity.differences(OracleJSON.encoder.encode(profile), Data(text.utf8))
                        if !different.isEmpty {
                            let shown = different.prefix(6).map(\.description).joined(separator: "; ")
                            Issue.record("\(label): \(different.count) value(s) change, model ≠ bundle: \(shown)")
                        }
                        Self.expectConsistent(input, profile, log, label: label)
                    }
                }
                #expect(answered >= Self.casesPerZone * 3 / 4)
            }
        }

        /// `IAPSAlgorithm.autoISF` gives every generated case the bundle's profile exactly, and fails where the
        /// bundle fails; its run takes the decisions the bundle's log shows (`autoISFMismatch`).
        @Test(arguments: zones.indices) func generatedCasesMatchTheBundle(zoneIndex: Int) throws {
            let zone = Self.zones[zoneIndex]
            let cases = try Self.generated(zoneIndex: zoneIndex)
            try JavaScriptOracle.withLocalTimeZone(zone) { oracle in
                for (seed, input) in cases {
                    let (outcome, log) = try oracle.autoISFWithLog(for: input)
                    if let mismatch = try oracle.autoISFMismatch(input, javaScript: outcome, log: log) {
                        Issue.record("seed \(seed), \(zone): \(mismatch)")
                    }
                }
            }
        }

        static func expectConsistent(_ input: AutoISFCase, _ profile: Profile, _ log: AutoISFRunLog, label: String) {
            guard input.computesRatio else {
                #expect(profile.aisf == nil && !profile.iaps.autoisf, "\(label)")
                let reason = input.isEnabled ? "Auto ISF Disabled by Exercise" : "Auto ISF Disabled"
                #expect(profile.autoISFReasons == reason, "\(label)")
                #expect(log.decisions.isSubset(of: [.disabled]), "\(label): \(log.decisions)")
                return
            }
            #expect(log.decisions.isSuperset(of: [.started, .ended]), "\(label)")
            guard let ratio = profile.aisf, profile.microbolusAllowed != nil else {
                Issue.record("\(label): no ratio or no SMB decision")
                return
            }
            let settings = input.mergesOverride ? input.profile.dynamicVariables.autoISFoverrides : nil
            let low = (settings?.autoisf_min ?? input.profile.iaps.autoisf_min).double
            let high = (settings?.autoisf_max ?? input.profile.iaps.autoisf_max).double
            #expect(ratio == 1 || (min(low, high) ... max(low, high)).contains(ratio), "\(label): ratio \(ratio)")
            #expect((ratio * 100).rounded() / 100 == ratio, "\(label): ratio \(ratio)")
            if profile.setBasal == true {
                #expect(profile.basalRate.map { $0 <= input.profile.maxBasal } == true, "\(label)")
                #expect(log.decisions.contains(.b30), "\(label)")
            }
        }

        // MARK: Paths

        static func paths(of input: AutoISFCase, outcome: AutoISFOutcome, log: AutoISFRunLog) -> Set<String> {
            var paths: Set<String> = []
            func reach(_ path: String, _ reached: Bool) {
                if reached { paths.insert(path) }
            }
            let profile = input.profile
            let variables = profile.dynamicVariables

            // settings and overrides
            reach("Auto ISF off in the settings", !profile.iaps.autoisf)
            reach("override in use", variables.useOverride)
            reach("override's Auto ISF settings merged", input.mergesOverride)
            reach("override's Auto ISF settings without an override", variables.aisfOverridden && !variables.useOverride)
            reach("override's record without fields", input.mergesOverride && variables.autoISFoverrides.id == "record")
            reach("override turns Auto ISF off", input.mergesOverride && !variables.autoISFoverrides.autoisf)
            reach("override target", variables.useOverride && variables.overrideTarget > 6)
            reach(
                "override target with a temp target",
                variables.useOverride && variables.overrideTarget > 6 && profile.temptargetSet == true
            )
            reach("override SMB minutes", variables.useOverride && variables.advancedSettings)
            reach("low temp target", profile.temptargetSet == true && profile.minBG < 100)
            reach("high temp target", profile.temptargetSet == true && profile.minBG >= 118)
            reach("mmol/L", profile.outUnits == .mmolL)
            reach("SMB range under 10", input.computesRatio && (1 ..< 10).contains(profile.iaps.smbDeliveryRatioBGrange))
            reach("autoisf_min above autoisf_max", input.computesRatio && profile.iaps.autoisf_min > profile.iaps.autoisf_max)

            // glucose, insulin
            let dates = input.glucose.map { Double($0.date) }
            let recent = dates.first.map { newest in dates.filter { newest - $0 <= 45 * 60000 } } ?? []
            reach("no readings", input.glucose.isEmpty)
            reach("fewer than 4 readings", (1 ..< 4).contains(input.glucose.count))
            reach("1-minute readings", (input.glucoseFast?.count ?? 0) > 3)
            reach("gap in the last 45 minutes", zip(recent, recent.dropFirst()).contains { ($0 - $1) > 11 * 60000 })
            reach("error code among the readings", input.glucose.contains { ($0.glucose ?? 0) <= 39 })
            reach("fingerstick", input.glucose.contains { $0.type == "Manual" })
            reach("no IOB entries", input.iob.isEmpty)
            reach("no autosens", input.autosens == nil)

            // what the bundle gives
            switch outcome {
            case let .scriptError(reason):
                reach("script error: no autosens", reason.contains("ratio"))
            case .undecodable:
                break
            case let .profile(result, _):
                reach("exercise", result.autoISFReasons == "Auto ISF Disabled by Exercise")
                reach("ratio equals autosens", result.autoISFString?.contains("Auto ISF = Autosens") == true)
                reach("B30, SMBs off", result.autoISFString?.contains("SMBs disabled (B30)") == true)
                reach("B30 rate held at max_basal", result.setBasal == true && result.basalRate == profile.maxBasal)
                reach("SMBs off", result.microbolusAllowed == false)
            }
            for decision in log.decisions {
                paths.insert("log: \(decision)")
            }
            reach("acceleration held at 0.1", log.lines.contains("Acceleration ISF adaptation is 0.1"))
            return paths
        }

        static let pathNames = [
            "Auto ISF off in the settings", "override in use", "override's Auto ISF settings merged",
            "override's Auto ISF settings without an override", "override's record without fields",
            "override turns Auto ISF off", "override target", "override target with a temp target",
            "override SMB minutes", "low temp target", "high temp target", "mmol/L", "SMB range under 10",
            "autoisf_min above autoisf_max",
            "no readings", "fewer than 4 readings", "1-minute readings", "gap in the last 45 minutes",
            "error code among the readings", "fingerstick", "no IOB entries", "no autosens",
            "script error: no autosens", "exercise", "ratio equals autosens", "B30, SMBs off",
            "B30 rate held at max_basal", "SMBs off", "acceleration held at 0.1"
        ] + AutoISFRunLog.Decision.allCases.map { "log: \($0)" }

        /// The generated cases of all zones reach every path of the survey: each early exit, each part of the
        /// ratio applied and bypassed, each limit, each SMB ratio branch, B30 and the IOB threshold.
        @Test func generatedCasesReachEveryPath() throws {
            var counts: [String: Int] = [:]
            for zoneIndex in Self.zones.indices {
                let cases = try Self.generated(zoneIndex: zoneIndex)
                try JavaScriptOracle.withLocalTimeZone(Self.zones[zoneIndex]) { oracle in
                    for (_, input) in cases {
                        let (outcome, log) = try oracle.autoISFWithLog(for: input)
                        for path in Self.paths(of: input, outcome: outcome, log: log) {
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
