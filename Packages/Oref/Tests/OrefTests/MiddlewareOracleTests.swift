#if canImport(JavaScriptCore)
    import Foundation
    @testable import OrefCore
    @testable import OrefIAPS
    import OrefModels
    import Testing

    /// The built-in middleware steps (`IAPSAlgorithm.middlewareBefore` / `middlewareAfter`) against the bundle's
    /// `prepare/middleware.js` around the same user function: the profile the app decodes, field by field.
    @Suite(.serialized) struct MiddlewareOracleTests {
        static let zone = DetermineBasalOracleTests.zones[0]

        /// A generated case: its input, and the profile before the middleware.
        static func baseCase() throws -> (DetermineBasalCase, Profile) {
            let generator = DetermineBasalCaseGenerator(timeZone: try #require(TimeZone(identifier: zone)))
            let input = generator.make(seed: 0)
            return (input, try #require(input.notes.baseProfile))
        }

        static func differences(_ expected: Profile, _ actual: Profile) throws -> [String] {
            let asDecoded = try OracleJSON.decoder.decode(Profile.self, from: OracleJSON.encoder.encode(expected))
            return AutoISFComparison.profileDifferences(expected, actual, asDecoded: asDecoded)
        }

        /// The bundle's profile and log lines for `profile` with `source` (nil: the app's default function).
        static func bundle(
            _ oracle: JavaScriptOracle,
            _ input: DetermineBasalCase,
            _ profile: Profile,
            source: String? = nil
        ) throws -> (Profile, [String])? {
            oracle.context.evaluateScript("""
            globalThis.__lines = [];
            globalThis._consoleLog = function (args) { __lines.push(args.map(String).join(' ')); };
            """)
            defer { oracle.context.evaluateScript("globalThis._consoleLog = function () {};") }
            guard let (result, _) = try oracle.middlewareProfile(for: input, profile: profile, source: source) else {
                return nil
            }
            let lines = try JSONDecoder().decode([String].self, from: Data(oracle.string("JSON.stringify(__lines)").utf8))
            return (result, lines)
        }

        // MARK: Override basal

        static let percentages: [Decimal] = [100, 50, 80, 120, 150, 33, 1, 0, Decimal(string: "66.6")!]
        static let basals: [Double] = [1, 0.85, 2.35, 0.015, 0.01, 0.005]

        /// Every override percentage, with and without the override and its basal switch, over basal rates up
        /// to and under the minimum: the profile and the override's log line.
        @Test func overrideBasalIsTheBundles() throws {
            let (input, base) = try Self.baseCase()
            try JavaScriptOracle.withLocalTimeZone(Self.zone) { oracle in
                for percentage in Self.percentages {
                    for basal in Self.basals {
                        for (useOverride, basalSwitch) in [(true, true), (true, false), (false, true), (false, false)] {
                            var profile = base
                            profile.currentBasal = basal
                            profile.dynamicVariables.overridePercentage = percentage
                            profile.dynamicVariables.useOverride = useOverride
                            profile.dynamicVariables.basal = basalSwitch
                            let label = "\(percentage)% of \(basal), override \(useOverride), basal \(basalSwitch)"

                            let before = IAPSAlgorithm.middlewareBefore(profile)
                            let after = IAPSAlgorithm.middlewareAfter(before.profile, reason: "Nothing changed")
                            guard let (actual, lines) = try Self.bundle(oracle, input, profile) else {
                                Issue.record("\(label): the bundle's middleware failed")
                                continue
                            }
                            let different = try Self.differences(after.profile, actual)
                            #expect(different.isEmpty, "\(label): \(different.prefix(4))")
                            let expectedLines = lines.filter { $0.hasPrefix("Override profile.current_basal") }
                            #expect(before.log == expectedLines, "\(label)")
                            #expect(after.log == ["Middleware reason: Nothing changed"], "\(label)")
                        }
                    }
                }
            }
        }

        @Test func overrideScalesTheBasalAndKeepsTheOldOne() {
            var profile = Self.minimalProfile
            profile.currentBasal = 1.2
            profile.dynamicVariables.overridePercentage = 50
            let before = IAPSAlgorithm.middlewareBefore(profile).profile
            #expect(before.old_basal == 1.2)
            #expect(before.currentBasal == 0.6)

            // not under the minimum a schedule accepts
            profile.currentBasal = 0.015
            #expect(IAPSAlgorithm.middlewareBefore(profile).profile.currentBasal == 0.01)

            profile.dynamicVariables.basal = false
            #expect(IAPSAlgorithm.middlewareBefore(profile).profile.currentBasal == 0.015)
        }

        // MARK: Carb ratio, exercise, answer

        /// The user's function changes the carb ratio and ISF: `old_cr` is the ratio it left.
        @Test func oldCarbRatioIsTheOneTheFunctionLeft() throws {
            let (input, base) = try Self.baseCase()
            let source = """
            function middleware(iob, currenttemp, glucose, profile, autosens, meal, reservoir, clock) {
                profile.carb_ratio = 7.5;
                profile.sens = 40;
                return "";
            }
            """
            try JavaScriptOracle.withLocalTimeZone(Self.zone) { oracle in
                var expected = IAPSAlgorithm.middlewareBefore(base).profile
                expected.carbRatio = 7.5
                expected.sens = 40
                expected = IAPSAlgorithm.middlewareAfter(expected, reason: "").profile
                let (actual, _) = try #require(try Self.bundle(oracle, input, base, source: source))
                #expect(try Self.differences(expected, actual).isEmpty)
                #expect(actual.oldCR == 7.5)
                #expect(actual.mw == nil)
            }
        }

        /// The exercise rule, over the temp target, minimum target and exercise settings, with a function that
        /// sets `dynamicVariables.useNewFormula` and with one that does not.
        @Test func exerciseRuleIsTheBundles() throws {
            let (input, base) = try Self.baseCase()
            let setting = """
            function middleware(iob, currenttemp, glucose, profile, autosens, meal, reservoir, clock) {
                profile.dynamicVariables.useNewFormula = true;
                return "exercise check";
            }
            """
            let notSetting = """
            function middleware(iob, currenttemp, glucose, profile, autosens, meal, reservoir, clock) {
                return "exercise check";
            }
            """
            var turnedOff = 0
            try JavaScriptOracle.withLocalTimeZone(Self.zone) { oracle in
                for (source, flag) in [(setting, true), (notSetting, false)] {
                    for temptargetSet: Bool? in [nil, false, true] {
                        for minBG in [100.0, 117.9, 118, 160] {
                            for switches in 0 ..< 8 {
                                var profile = base
                                profile.useNewFormula = true
                                profile.temptargetSet = temptargetSet
                                profile.minBG = minBG
                                profile.highTemptargetRaisesSensitivity = switches & 1 != 0
                                profile.exerciseMode = switches & 2 != 0
                                profile.dynamicVariables.isEnabled = switches & 4 != 0
                                let label =
                                    "flag \(flag), temp target \(String(describing: temptargetSet)), min \(minBG), switches \(switches)"

                                let before = IAPSAlgorithm.middlewareBefore(profile).profile
                                let after = IAPSAlgorithm.middlewareAfter(
                                    before, reason: "exercise check", dynamicVariablesUseNewFormula: flag
                                )
                                guard let (actual, lines) = try Self.bundle(oracle, input, profile, source: source) else {
                                    Issue.record("\(label): the bundle's middleware failed")
                                    continue
                                }
                                let different = try Self.differences(after.profile, actual)
                                #expect(different.isEmpty, "\(label): \(different.prefix(4))")
                                let expectedLines = lines.filter {
                                    $0.hasPrefix("Dynamic ISF disabled") || $0.hasPrefix("Middleware reason")
                                }
                                #expect(after.log == expectedLines, "\(label)")
                                if !actual.useNewFormula { turnedOff += 1 }
                            }
                        }
                    }
                }
            }
            // temp target set, min 118 or 160, any of the 7 switch combinations but none
            #expect(turnedOff == 2 * 7)
        }

        @Test func emptyOrMissingReasonLeavesTheAnswer() {
            var profile = Self.minimalProfile
            profile.mw = "set by the function"
            #expect(IAPSAlgorithm.middlewareAfter(profile, reason: nil).profile.mw == "set by the function")
            #expect(IAPSAlgorithm.middlewareAfter(profile, reason: "").profile.mw == "set by the function")
            #expect(IAPSAlgorithm.middlewareAfter(profile, reason: "changed").profile.mw == "changed")
            #expect(IAPSAlgorithm.middlewareAfter(profile, reason: nil).log == [])
        }

        // MARK: JSON numbers

        @Test func numbersAreWrittenAsJavaScriptWritesThem() {
            #expect(
                IAPSAlgorithm
                    .jsonWithJavaScriptNumbers(#"{"a":0.07000000000000001024,"b":"0.07000000000000001024","c":-0,"d":[1.50,2]}"#)
                    == #"{"a":0.07,"b":"0.07000000000000001024","c":0,"d":[1.5,2]}"#
            )
        }

        static var minimalProfile: Profile {
            Profile(
                curve: .rapidActing,
                carbRatios: CarbRatios(units: .grams, schedule: []),
                isfProfile: InsulinSensitivities(units: .mgdL, userPreferredUnits: .mgdL, sensitivities: []),
                bgTargets: BGTargets(units: .mgdL, userPreferredUnits: .mgdL, targets: []),
                carbRatio: 10,
                currentBasal: 1,
                iaps: OrefSettings(),
                dynamicVariables: DynamicVariables(
                    average_total_data: 0, weightedAverage: 0, weigthPercentage: 1, past2hoursAverage: 0,
                    date: Date(timeIntervalSince1970: 1_770_000_000), isEnabled: false, presetActive: false,
                    overridePercentage: 100, useOverride: true, duration: 0, unlimited: false, hbt: 160,
                    overrideTarget: 0, smbIsOff: false, advancedSettings: false, isfAndCr: true, isf: true, cr: true,
                    basal: true, smbIsAlwaysOff: false, start: 0, end: 0, smbMinutes: 30, uamMinutes: 30, maxIOB: 0,
                    overrideMaxIOB: false, preset: "", autoISFoverrides: AutoISFsettings(id: "fixed"), aisfOverridden: false
                )
            )
        }
    }
#endif
