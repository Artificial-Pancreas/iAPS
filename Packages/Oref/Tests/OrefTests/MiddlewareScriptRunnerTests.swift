#if canImport(JavaScriptCore)
    import Foundation
    @testable import OrefCore
    @testable import OrefIAPS
    import OrefModels
    import Testing

    /// `MiddlewareScriptRunner` between the built-in steps against the bundle's `prepare/middleware.js`, over
    /// scripts that change the profile, answer in every way, throw and fail; its time limit, its console and
    /// its virtual machine.
    @Suite(.serialized) struct MiddlewareScriptRunnerTests {
        /// What the app sends the runner: `MiddlewareInput` without the source.
        struct Input: Encodable {
            let glucose: [OrefGlucoseRecord]
            let current_temp: TempBasal
            let iob: [IOBEntry]
            let profile: Profile
            let autosens: Autosens?
            let meal: RecentCarbs
            let microbolus_allowed: Bool
            let reservoir: Decimal
            let clock: Date
        }

        final class Lines: @unchecked Sendable {
            private let lock = NSLock()
            private var lines: [String] = []
            func add(_ line: String) { lock.withLock { lines.append(line) } }
            var all: [String] { lock.withLock { lines } }
        }

        static func inputJSON(_ input: DetermineBasalCase, profile: Profile) throws -> String {
            let value = Input(
                glucose: input.glucose, current_temp: input.currentTemp, iob: input.iob, profile: profile,
                autosens: input.autosens, meal: input.meal, microbolus_allowed: input.microBolusAllowed,
                reservoir: input.reservoir, clock: input.clock
            )
            return try String(decoding: OracleJSON.encoder.encode(value), as: UTF8.self)
        }

        /// The built-in step before, the runner, the app's decoding of its profile, the built-in step after.
        static func applied(
            _ runner: MiddlewareScriptRunner,
            _ input: DetermineBasalCase,
            _ profile: Profile,
            source: String,
            timeLimit: Duration = .seconds(10)
        ) async throws -> Profile {
            let before = IAPSAlgorithm.middlewareBefore(profile).profile
            let output = try await runner.run(
                source: source, inputJSON: inputJSON(input, profile: before), timeLimit: timeLimit
            )
            let changed = try OracleJSON.decoder.decode(Profile.self, from: Data(output.profileJSON.utf8))
            return IAPSAlgorithm.middlewareAfter(
                changed, reason: output.reason, dynamicVariablesUseNewFormula: output.dynamicVariablesUseNewFormula
            ).profile
        }

        static let function = "function middleware(iob, currenttemp, glucose, profile, autosens, meal, reservoir, clock) {"

        /// Named scripts: change the profile, answer, throw, fail.
        static let scripts: [(name: String, source: String)] = [
            ("default", try! String(contentsOf: JavaScriptOracle.defaultMiddlewareURL, encoding: .utf8)),
            ("changes ratio, ISF and basal", """
            \(function)
                profile.carb_ratio = 8.5; profile.sens = 42; profile.current_basal = profile.current_basal * 1.1;
                return "changed";
            }
            """),
            ("sets a basal", "\(function) profile.set_basal = true; profile.basal_rate = 0.35; return \"basal\"; }"),
            ("throws after a change", "\(function) profile.carb_ratio = 9; throw new Error(\"boom\"); }"),
            ("throws a text", "\(function) profile.sens = 31; throw \"plain\"; }"),
            ("answers a number", "\(function) profile.sens = 44; return 42; }"),
            ("answers nothing", "\(function) profile.sens = 33; }"),
            ("answers empty", "\(function) return \"\"; }"),
            ("answers null", "\(function) return null; }"),
            ("syntax error", "function middleware( {"),
            ("no function", "const x = 1;"),
            ("empty source", ""),
            ("reads every input", """
            \(function)
                return "iob " + iob[0].iob + ", glucose " + glucose.length + " " + glucose[0].glucose +
                    ", temp " + currenttemp.rate + ", cob " + meal.mealCOB + ", ratio " + (autosens ? autosens.ratio : "none") +
                    ", reservoir " + reservoir + ", clock " + clock.getTime() + ", basal " + profile.current_basal +
                    ", old " + profile.old_basal;
            }
            """),
            ("writes to the console", """
            \(function)
                console.log("log", 1.5, [1, 2], {a: 1}); console.error("error"); printLog("print");
                process.stderr.write("stderr"); return "logged";
            }
            """),
            ("sets dynamicVariables.useNewFormula", """
            \(function) profile.dynamicVariables.useNewFormula = true; profile.temptargetSet = true;
                profile.min_bg = 130; profile.exercise_mode = true; profile.useNewFormula = true; return "exercise"; }
            """),
            ("has no window", "\(function) window.x = 1; return \"window\"; }"),
            ("has no setTimeout", "\(function) setTimeout(function () {}, 1); return \"timer\"; }"),
            ("sets a number to a text", "\(function) profile.carb_ratio = \"ten\"; return \"text\"; }"),
            ("removes dynamicVariables", "\(function) profile.dynamicVariables = null; return \"gone\"; }"),
            ("defines a function at the top", """
            const factor = 0.9;
            function helper(p) { p.sens = p.sens * factor; }
            \(function) helper(profile); return "helped"; }
            """)
        ]

        /// Each script with and without an override's basal, through the bundle and through the runner: the
        /// same profile, or a failure on both sides; the same console lines from the function.
        @Test func runnerIsTheBundle() async throws {
            let generator = DetermineBasalCaseGenerator(timeZone: try #require(TimeZone(identifier: MiddlewareOracleTests.zone)))
            var answered = 0
            var bothFailed = 0
            var consoleLines = 0
            for seed: UInt64 in [0, 7] {
                let input = generator.make(seed: seed)
                var base = try #require(input.notes.baseProfile)
                for withOverride in [false, true] {
                    base.dynamicVariables.useOverride = withOverride
                    base.dynamicVariables.overridePercentage = withOverride ? 80 : 100
                    base.dynamicVariables.basal = true
                    for (name, source) in Self.scripts {
                        let label = "seed \(seed), override \(withOverride), \(name)"
                        let expected = try JavaScriptOracle.withLocalTimeZone(MiddlewareOracleTests.zone) { oracle in
                            try MiddlewareOracleTests.bundle(oracle, input, base, source: source)
                        }
                        let lines = Lines()
                        let runner = MiddlewareScriptRunner(log: lines.add)
                        let actual: Result<Profile, any Error>
                        do {
                            actual = try await .success(Self.applied(runner, input, base, source: source))
                        } catch {
                            actual = .failure(error)
                        }
                        switch (expected, actual) {
                        case (nil, .failure):
                            bothFailed += 1
                        case let (nil, .success(profile)):
                            Issue.record("\(label): the bundle fails, the runner gives mw \(profile.mw ?? "nil")")
                        case let (.some, .failure(error)):
                            Issue.record("\(label): the bundle answers, the runner fails: \(error)")
                        case let (.some((bundleProfile, bundleLines)), .success(profile)):
                            let different = try MiddlewareOracleTests.differences(profile, bundleProfile)
                            #expect(different.isEmpty, "\(label): \(different.prefix(4))")
                            let builtIn = ["Override profile.current_basal", "Dynamic ISF disabled", "Middleware reason"]
                            let functionLines = bundleLines.filter { line in !builtIn.contains { line.hasPrefix($0) } }
                            #expect(lines.all == functionLines, "\(label)")
                            answered += 1
                            consoleLines += lines.all.count
                        }
                    }
                }
            }
            // a number set to a text and dynamicVariables removed fail; every other script answers
            #expect(bothFailed == 2 * 2 * 2)
            #expect(answered == (Self.scripts.count - 2) * 2 * 2)
            #expect(consoleLines > 0)
        }

        @Test func reasonsAndFailuresAreAsTheBundleGivesThem() async throws {
            let input = try MiddlewareOracleTests.baseCase().0
            let base = try MiddlewareOracleTests.baseCase().1
            let runner = MiddlewareScriptRunner()
            func reason(_ source: String) async throws -> String? {
                try await Self.applied(runner, input, base, source: source).mw
            }
            #expect(try await reason(Self.scripts[0].source) == "Nothing changed")
            #expect(try await reason("\(Self.function) profile.carb_ratio = 9; throw new Error(\"boom\"); }") == "Error: boom")
            #expect(try await reason("") == "Error: no middleware() function defined")
            #expect(try await reason("\(Self.function) return 42; }") == nil)
            #expect(
                try await reason("\(Self.function) window.x = 1; return \"x\"; }") ==
                    "ReferenceError: Can't find variable: window"
            )
            let thrown = try await Self.applied(
                runner,
                input,
                base,
                source: "\(Self.function) profile.carb_ratio = 9; throw new Error(\"boom\"); }"
            )
            #expect(thrown.carbRatio == 9)
            #expect(thrown.oldCR == 9)

            await #expect(throws: MiddlewareScriptRunner.Failure.self) {
                _ = try await Self.applied(runner, input, base, source: "\(Self.function) profile.dynamicVariables = null; }")
            }
            await #expect(throws: DecodingError.self) {
                _ = try await Self.applied(runner, input, base, source: "\(Self.function) profile.carb_ratio = \"ten\"; }")
            }
        }

        // MARK: Time limit, state, virtual machine

        /// A script that never ends: the call throws at its limit, and the next call does not wait for it.
        @Test func aRunawayScriptTimesOutAndTheNextCallRuns() async throws {
            let (input, base) = try MiddlewareOracleTests.baseCase()
            let runner = MiddlewareScriptRunner()
            let start = ContinuousClock.now
            await #expect(throws: MiddlewareScriptRunner.Failure.timedOut(.milliseconds(500))) {
                _ = try await Self.applied(
                    runner,
                    input,
                    base,
                    source: "\(Self.function) while (true) {} }",
                    timeLimit: .milliseconds(500)
                )
            }
            let timedOutAfter = ContinuousClock.now - start
            #expect(timedOutAfter >= .milliseconds(500) && timedOutAfter < .seconds(3), "\(timedOutAfter)")

            let next = ContinuousClock.now
            let profile = try await Self.applied(runner, input, base, source: Self.scripts[0].source, timeLimit: .seconds(5))
            #expect(profile.mw == "Nothing changed")
            #expect(ContinuousClock.now - next < .seconds(3))
            #expect(runner.virtualMachinesCreated == 2)
        }

        @Test func nothingAScriptSetsSurvivesTheCall() async throws {
            let (input, base) = try MiddlewareOracleTests.baseCase()
            let runner = MiddlewareScriptRunner()
            let source = """
            globalThis.calls = (globalThis.calls || 0) + 1;
            \(Self.function) return "calls " + calls; }
            """
            #expect(try await Self.applied(runner, input, base, source: source).mw == "calls 1")
            #expect(try await Self.applied(runner, input, base, source: source).mw == "calls 1")
            #expect(runner.virtualMachinesCreated == 1)
        }

        @Test func aVirtualMachineIsMadeOnTheFirstCallAndAfterDiscard() async throws {
            let (input, base) = try MiddlewareOracleTests.baseCase()
            let runner = MiddlewareScriptRunner()
            #expect(runner.virtualMachinesCreated == 0)
            _ = try await Self.applied(runner, input, base, source: Self.scripts[0].source)
            _ = try await Self.applied(runner, input, base, source: Self.scripts[0].source)
            #expect(runner.virtualMachinesCreated == 1)
            runner.discard()
            #expect(runner.virtualMachinesCreated == 1)
            _ = try await Self.applied(runner, input, base, source: Self.scripts[0].source)
            #expect(runner.virtualMachinesCreated == 2)
        }

        /// Called from the main actor, the script runs on the runner's queue.
        @Test @MainActor func runsOffTheMainThread() async throws {
            let (input, base) = try MiddlewareOracleTests.baseCase()
            let threads = Lines()
            let runner = MiddlewareScriptRunner(log: { _ in threads.add(Thread.isMainThread ? "main" : "other") })
            let source = "\(Self.function) console.log(\"where\"); return \"x\"; }"
            _ = try await Self.applied(runner, input, base, source: source)
            #expect(threads.all == ["other"])
        }
    }
#endif
