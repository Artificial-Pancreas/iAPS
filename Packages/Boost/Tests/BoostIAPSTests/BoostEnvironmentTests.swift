import BoostCore
@testable import BoostIAPS
import OrefModels
import XCTest

final class BoostEnvironmentTests: XCTestCase {
    private var stepsOn: BoostSettings {
        var s = BoostSettings()
        s.useSteps = true
        return s
    }

    private func counts(_ s5: Int = 0, _ s15: Int = 0, _ s30: Int = 0, _ s60: Int) -> BoostStepInput {
        .counts(BoostStepCounts(steps5: s5, steps15: s15, steps30: s30, steps60: s60, today: 3000))
    }

    private func rising(at clock: Date = BoostFixture.noon) -> BoostFixture {
        var f = BoostFixture()
        f.clock = clock
        f.glucose = [250, 240, 230, 220, 210, 200, 190, 180, 170, 160]
        f.iob = 0
        f.activity = 0
        f.lastBolusMinutesAgo = nil
        return f
    }

    /// The dosing fields; the reason and the tags may differ.
    private func assertSameDose(_ a: BoostDecision, _ b: BoostDecision, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.units, b.units, file: file, line: line)
        XCTAssertEqual(a.rate, b.rate, file: file, line: line)
        XCTAssertEqual(a.duration, b.duration, file: file, line: line)
        XCTAssertEqual(a.tier, b.tier, file: file, line: line)
        XCTAssertEqual(a.v1Units, b.v1Units, file: file, line: line)
        XCTAssertEqual(a.v6State, b.v6State, file: file, line: line)
        XCTAssertEqual(a.v6FinalDose, b.v6FinalDose, file: file, line: line)
        XCTAssertEqual(a.v6Drove, b.v6Drove, file: file, line: line)
        XCTAssertEqual(a.boostActive, b.boostActive, file: file, line: line)
        XCTAssertEqual(a.gateClosedBy, b.gateClosedBy, file: file, line: line)
        XCTAssertEqual(a.nightModeActive, b.nightModeActive, file: file, line: line)
        XCTAssertEqual(a.microBolusAllowed, b.microBolusAllowed, file: file, line: line)
        XCTAssertEqual(a.effectiveISF, b.effectiveISF, file: file, line: line)
        XCTAssertEqual(a.targetBG, b.targetBG, file: file, line: line)
        XCTAssertEqual(a.v1, b.v1, file: file, line: line)
    }

    private func fixtures() -> [BoostFixture] {
        var list = [BoostFixture(), rising(), rising(at: BoostFixture.at(hour: 23)), rising(at: BoostFixture.at(hour: 7))]
        var override = rising()
        override.dynamicVariables = BoostFixture.overrideVariables(percentage: 80)
        list.append(override)
        var tempTarget = rising()
        tempTarget.temptargetSet = true
        tempTarget.minBG = 140
        tempTarget.maxBG = 140
        list.append(tempTarget)
        var night = BoostFixture()
        night.clock = BoostFixture.at(hour: 2)
        night.glucose = Array(repeating: 120, count: 10)
        list.append(night)
        return list
    }

    // MARK: Off and unavailable

    func testStepsUnavailableDosesAsWithStepsOff() throws {
        var nightMode = BoostSettings()
        nightMode.nightModeEnabled = true
        for base in [BoostSettings(), nightMode] {
            var on = base
            on.useSteps = true
            for f in fixtures() {
                let off = try BoostCycle.run(f.inputs, settings: base, state: .initial).decision
                var g = f
                g.steps = .unavailable(reason: "timeout")
                let unavailable = try BoostCycle.run(g.inputs, settings: on, state: .initial).decision
                assertSameDose(off, unavailable)
                XCTAssertTrue(unavailable.environmentTags.contains("steps unavailable (timeout)"))
            }
        }
    }

    func testWithStepsOffCountsChangeNothingAndNothingAdvances() throws {
        for f in fixtures() {
            let plain = try BoostCycle.run(f.inputs, settings: BoostSettings(), state: .initial)
            var g = f
            g.steps = counts(500, 900, 1300, 2000)
            let withCounts = try BoostCycle.run(g.inputs, settings: BoostSettings(), state: .initial)
            XCTAssertEqual(plain.decision, withCounts.decision)
            XCTAssertEqual(withCounts.decision.environmentTags, [])
            XCTAssertEqual(withCounts.state.environment, BoostEnvironmentState())
        }
    }

    // MARK: Activity states

    func testStepCountsGiveEachState() throws {
        func state(_ steps: BoostStepInput, settings: BoostSettings? = nil, at clock: Date = BoostFixture.noon) throws
            -> BoostEnvironmentResult
        {
            var f = BoostFixture()
            f.clock = clock
            f.steps = steps
            return try BoostInputAssembly.assemble(f.inputs, settings: settings ?? stepsOn).environment
        }
        let active = try state(counts(0, 0, 0, 2000))
        XCTAssertEqual(active.profilePercent, 80)
        XCTAssertEqual(active.activityTarget, 150)
        XCTAssertTrue(active.v6ExerciseActive)
        XCTAssertTrue(active.tags.contains("activity active 80%"))
        XCTAssertEqual(try state(counts(500, 0, 0, 0)).profilePercent, 80) // any window
        let inactive = try state(counts(0, 0, 0, 100))
        XCTAssertEqual(inactive.profilePercent, 130)
        XCTAssertNil(inactive.activityTarget)
        XCTAssertFalse(inactive.v6ExerciseActive)
        XCTAssertEqual(try state(counts(0, 0, 0, 1000)).profilePercent, 100) // normal
        XCTAssertEqual(try state(.unavailable(reason: "denied")).profilePercent, 100)
        // no inactivity overnight, or with it switched off
        XCTAssertEqual(try state(counts(0, 0, 0, 100), at: BoostFixture.at(hour: 23)).profilePercent, 100)
        var noInactivity = stepsOn
        noInactivity.inactivityDetection = false
        XCTAssertEqual(try state(counts(0, 0, 0, 100), settings: noInactivity).profilePercent, 100)
    }

    func testTheProfilePercentScalesISFAndBasalNotCR() throws {
        var f = BoostFixture()
        let off = try BoostInputAssembly.assemble(f.inputs, settings: BoostSettings())
        f.steps = counts(0, 0, 0, 2000)
        let active = try BoostInputAssembly.assemble(f.inputs, settings: stepsOn)
        XCTAssertEqual(active.effectiveSens, BoostInputAssembly.roundHalfUp(off.effectiveSens / 0.8, 1))
        XCTAssertEqual(active.settings.currentBasal, off.settings.currentBasal * 0.8, accuracy: 1E-9)
        XCTAssertEqual(active.settings.carbRatio, off.settings.carbRatio)
        XCTAssertEqual(active.settings.sens, off.settings.sens)
        let p = BoostCycle.v1Profile(active, settings: stepsOn)
        XCTAssertEqual(p.profileSwitch, 80)
        XCTAssertEqual(p.variableSens, active.effectiveSens)
        XCTAssertEqual(p.minBg, 150)
        XCTAssertEqual(p.maxBg, 150)

        f.steps = counts(0, 0, 0, 100)
        let inactive = try BoostInputAssembly.assemble(f.inputs, settings: stepsOn)
        XCTAssertEqual(inactive.effectiveSens, BoostInputAssembly.roundHalfUp(off.effectiveSens / 1.3, 1))
        XCTAssertEqual(inactive.settings.currentBasal, off.settings.currentBasal * 1.3, accuracy: 1E-9)
        XCTAssertEqual(inactive.targetBG, off.targetBG)
    }

    func testTheChainBeforeTheProfilePercent() throws {
        var f = BoostFixture()
        f.steps = counts(0, 0, 0, 100)
        let a = try BoostInputAssembly.assemble(f.inputs, settings: stepsOn)
        XCTAssertEqual(a.environment.profilePercent, 130)
        XCTAssertEqual(a.environment.profileCause, "inactive")
        XCTAssertEqual(a.profileISF, 50)
        XCTAssertEqual(a.profileBasal, 1)
        XCTAssertEqual(a.sensitivitySource, .autosens)
        f.steps = counts(0, 0, 0, 1000)
        XCTAssertNil(try BoostInputAssembly.assemble(f.inputs, settings: stepsOn).environment.profileCause)
        XCTAssertNil(try BoostInputAssembly.assemble(f.inputs, settings: BoostSettings()).environment.profileCause)
    }

    func testWhereTheRatioCameFrom() throws {
        var f = BoostFixture()
        let s = try BoostInputAssembly.assemble(f.inputs, settings: BoostSettings()).settings
        func source(_ dynamic: Bool, _ autosens: Double?, _ prepared: Double?) -> BoostSensitivitySource {
            BoostInputAssembly.sensitivitySource(
                settings: s,
                dynamicISF: dynamic,
                autosensRatio: autosens,
                preparedRatio: prepared
            )
        }
        XCTAssertEqual(source(false, 1.1, 1.1), .autosens)
        XCTAssertEqual(source(true, 1, 1.12), .dynamicISF)
        // dynamic ISF on but the same value: it may have stood aside
        XCTAssertEqual(source(true, 1.1, 1.1), .unclear)
        // a temp target's ratio wins
        f.temptargetSet = true
        f.minBG = 140
        f.maxBG = 140
        f.highTemptargetRaisesSensitivity = true
        XCTAssertEqual(try BoostInputAssembly.assemble(f.inputs, settings: BoostSettings()).sensitivitySource, .tempTarget)
        // no autosens: no ratio
        var none = BoostFixture()
        none.autosensRatio = nil
        XCTAssertNil(try BoostInputAssembly.assemble(none.inputs, settings: BoostSettings()).sensitivitySource)
    }

    func testTheInactivityRaiseNeedsTheGateOpen() throws {
        var f = BoostFixture()
        f.temptargetSet = true
        f.minBG = 140
        f.maxBG = 140
        f.steps = counts(0, 0, 0, 100)
        let a = try BoostInputAssembly.assemble(f.inputs, settings: stepsOn)
        XCTAssertEqual(a.gateClosedBy, "high temp target")
        XCTAssertEqual(a.environment.profilePercent, 100)

        // an override's high target, at 100%, closes it the same way
        var o = BoostFixture()
        o.dynamicVariables = BoostFixture.overrideVariables(percentage: 100, target: 150)
        o.steps = counts(0, 0, 0, 100)
        let byOverride = try BoostInputAssembly.assemble(o.inputs, settings: stepsOn)
        XCTAssertEqual(byOverride.gateClosedBy, "high override target")
        XCTAssertEqual(byOverride.environment.profilePercent, 100)
        o.dynamicVariables = BoostFixture.overrideVariables(percentage: 100, target: 90)
        XCTAssertEqual(try BoostInputAssembly.assemble(o.inputs, settings: stepsOn).environment.profilePercent, 130)
    }

    func testNoInactivityRaiseInTheRecoveryWindowOrOnTheCycleABoutEnds() throws {
        var settings = stepsOn
        settings.postExerciseEnabled = true
        var f = BoostFixture()
        f.steps = counts(0, 0, 0, 100)
        let nowMs = Double(f.nowMs)
        func percent(_ recovery: RecoveryState, _ s: BoostSettings) throws -> Double {
            var env = BoostEnvironmentState()
            env.recovery = recovery
            return try BoostInputAssembly.assemble(f.inputs, settings: s, environment: env).environment.profilePercent
        }
        XCTAssertEqual(try percent(RecoveryState(), settings), 130)
        // inside the window
        XCTAssertEqual(try percent(RecoveryState(recoveryWindowEndMs: nowMs + 3_600_000), settings), 100)
        // the cycle a bout ends, too short to open a window
        let ended = RecoveryState(wasExerciseActive: true, exerciseStartMs: nowMs - 5 * 60000)
        var env = BoostEnvironmentState()
        env.recovery = ended
        XCTAssertFalse(
            try BoostInputAssembly.assemble(f.inputs, settings: settings, environment: env).environment
                .inPostExerciseWindow
        )
        XCTAssertEqual(try percent(ended, settings), 100)
        // after the window
        XCTAssertEqual(try percent(RecoveryState(recoveryWindowEndMs: nowMs - 1), settings), 130)
        // with recovery off the last window's state does not hold it
        XCTAssertEqual(try percent(RecoveryState(recoveryWindowEndMs: nowMs + 3_600_000), stepsOn), 130)
    }

    func testNoActivityPercentUnderAnOverridePercentage() throws {
        // With "Apply override percentage" off; on, the override's percentage takes its place (BoostOverridePercentTests).
        var notApplied = BoostSettings()
        notApplied.applyOverridePercent = false
        var stepsOn = stepsOn
        stepsOn.applyOverridePercent = false
        var f = BoostFixture()
        f.dynamicVariables = BoostFixture.overrideVariables(percentage: 80)
        let off = try BoostInputAssembly.assemble(f.inputs, settings: notApplied)

        f.steps = counts(0, 0, 0, 2000)
        let active = try BoostInputAssembly.assemble(f.inputs, settings: stepsOn)
        XCTAssertEqual(active.environment.profilePercent, 100)
        XCTAssertEqual(active.effectiveSens, off.effectiveSens)
        XCTAssertEqual(active.settings.currentBasal, off.settings.currentBasal)
        XCTAssertEqual(BoostCycle.v1Profile(active, settings: stepsOn).profileSwitch, 100)
        // the target still rises, as AAPS's does at any profile %
        XCTAssertEqual(active.targetBG, 150)
        XCTAssertTrue(active.environment.tags.contains("activity 80% held (override 80%)"))

        f.steps = counts(0, 0, 0, 100)
        let inactive = try BoostInputAssembly.assemble(f.inputs, settings: stepsOn)
        XCTAssertEqual(inactive.environment.profilePercent, 100)
        XCTAssertEqual(inactive.effectiveSens, off.effectiveSens)

        // an override at 100% does not hold it
        f.dynamicVariables = BoostFixture.overrideVariables(percentage: 100)
        XCTAssertEqual(try BoostInputAssembly.assemble(f.inputs, settings: stepsOn).environment.profilePercent, 130)
    }

    func testTheActivityTargetOnlyRaisesAndNeverOverATempTarget() throws {
        var f = BoostFixture()
        f.steps = counts(0, 0, 0, 2000)
        f.temptargetSet = true
        f.minBG = 120
        f.maxBG = 120
        XCTAssertEqual(try BoostInputAssembly.assemble(f.inputs, settings: stepsOn).targetBG, 120)
        f.temptargetSet = false
        f.minBG = 170
        f.maxBG = 170
        XCTAssertEqual(try BoostInputAssembly.assemble(f.inputs, settings: stepsOn).targetBG, 170)
    }

    // MARK: Lie-in

    func testTheLieInClosesTheGateUntilStepsClearIt() throws {
        var f = BoostFixture()
        f.clock = BoostFixture.at(hour: 8)
        f.steps = counts(0, 0, 0, 100)
        var a = try BoostInputAssembly.assemble(f.inputs, settings: stepsOn)
        XCTAssertTrue(a.environment.sleepInActive)
        XCTAssertFalse(a.boostActive)
        XCTAssertEqual(a.gateClosedBy, "lie-in")
        XCTAssertEqual(a.environment.profilePercent, 100) // no inactivity raise in a lie-in

        // steps unavailable: no lie-in, as today
        f.steps = .unavailable(reason: "timeout")
        XCTAssertTrue(try BoostInputAssembly.assemble(f.inputs, settings: stepsOn).boostActive)

        // off with 0 hours
        var noLieIn = stepsOn
        noLieIn.sleepInHours = 0
        f.steps = counts(0, 0, 0, 100)
        XCTAssertTrue(try BoostInputAssembly.assemble(f.inputs, settings: noLieIn).boostActive)

        // steps in the window clear it for the morning, for every reader: the gate, night mode and the inactivity hold
        f.steps = counts(0, 0, 0, 300)
        a = try BoostInputAssembly.assemble(f.inputs, settings: stepsOn)
        XCTAssertTrue(a.boostActive)
        XCTAssertEqual(a.environment.state.lastGenuineWakeMs, a.nowMs)
        f.clock = BoostFixture.at(hour: 8, minute: 30)
        f.steps = counts(0, 0, 0, 50)
        let later = try BoostInputAssembly.assemble(f.inputs, settings: stepsOn, environment: a.environment.state)
        XCTAssertFalse(later.environment.sleepInActive)
        XCTAssertTrue(later.boostActive)
        XCTAssertTrue(later.environment.tags.contains("lie-in (woke)"))
        XCTAssertEqual(later.environment.profilePercent, 130) // the inactivity raise may apply after the wake
        // later clearing steps do not move the wake time
        f.steps = counts(0, 0, 0, 300)
        let again = try BoostInputAssembly.assemble(f.inputs, settings: stepsOn, environment: a.environment.state)
        XCTAssertEqual(again.environment.state.lastGenuineWakeMs, a.nowMs)

        // after the window
        f.clock = BoostFixture.at(hour: 9, minute: 30)
        f.steps = counts(0, 0, 0, 50)
        XCTAssertFalse(try BoostInputAssembly.assemble(f.inputs, settings: stepsOn).environment.sleepInActive)
    }

    // MARK: Sleep

    func testANightOfNoStepsSleepsAndHoldsTheGateAfterTheBoundaryExit() throws {
        var settings = stepsOn
        settings.sleepInHours = 0
        var state = BoostCycleState.initial
        // flat glucose: the meal model's score stays under the detector's entry threshold
        var f = BoostFixture()
        f.clock = BoostFixture.at(hour: 21, minute: 30)
        f.glucose = Array(repeating: 110, count: 10)
        f.steps = counts(0, 0, 0, 0)
        var sleptAt: Date?
        var exitAt: Date?
        var openAfterExit: Date?
        while f.clock < BoostFixture.at(hour: 33) { // 09:00 the next day
            let (decision, next) = try BoostCycle.run(f.inputs, settings: settings, state: state)
            if sleptAt == nil, next.environment.sleep.state == .sleeping {
                sleptAt = f.clock
                XCTAssertTrue(decision.reason.contains("V6 suppressed (SLEEPING)"))
            }
            if exitAt == nil, sleptAt != nil, next.environment.lastBoundaryExitMs != nil { exitAt = f.clock }
            if exitAt != nil, openAfterExit == nil {
                if decision.boostActive {
                    openAfterExit = f.clock
                } else if f.clock >= BoostFixture.at(hour: 31) {
                    XCTAssertEqual(decision.gateClosedBy, "sleep")
                }
            }
            state = next
            f.clock = f.clock.addingTimeInterval(300)
        }
        let slept = try XCTUnwrap(sleptAt)
        XCTAssertGreaterThanOrEqual(slept, BoostFixture.at(hour: 22))
        let exit = try XCTUnwrap(exitAt)
        XCTAssertEqual(exit, BoostFixture.at(hour: 31))
        // held for the hysteresis plus one cycle
        XCTAssertEqual(try XCTUnwrap(openAfterExit), BoostFixture.at(hour: 31, minute: 15))
    }

    func testAutoBySleepExtendsNightModeWhileTheDetectorSleeps() throws {
        var settings = stepsOn
        settings.nightModeEnabled = true
        settings.nightModeAutoBySleep = true
        var f = BoostFixture()
        f.clock = BoostFixture.at(hour: 12)
        f.glucose = Array(repeating: 120, count: 10)
        f.steps = counts(0, 0, 0, 0)
        var env = BoostEnvironmentState()
        env.sleep = SleepDetectorState(state: .sleeping, enteredAtMs: Double(f.nowMs) - 3_600_000)
        let a = try BoostInputAssembly.assemble(f.inputs, settings: settings, environment: env)
        // a daytime sleep is ended by the boundary rule, then held
        XCTAssertEqual(a.environment.state.sleep.state, .awake)
        XCTAssertFalse(a.boostActive)
        XCTAssertEqual(a.gateClosedBy, "sleep")
        XCTAssertTrue(a.environment.tags.contains("sleep hold"))
    }

    // MARK: Post-exercise recovery

    func testRecoveryUsesTheEndedExercisesMultiplier() throws {
        var settings = stepsOn
        settings.postExerciseEnabled = true
        var f = BoostFixture()
        f.steps = counts(0, 0, 0, 1000) // normal: the exercise ended
        var env = BoostEnvironmentState()
        env.recovery = RecoveryState(wasExerciseActive: true, exerciseStartMs: Double(f.nowMs) - 30 * 60000)
        env.lastExerciseState = .vigorousAerobic
        let a = try BoostInputAssembly.assemble(f.inputs, settings: settings, environment: env)
        XCTAssertTrue(a.environment.inPostExerciseWindow)
        XCTAssertEqual(a.environment.recoveryScale, 0.4, accuracy: 1E-9) // 0.5 × 0.8, not the current state's 1×
        XCTAssertEqual(a.environment.state.recovery.recoveryWindowEndMs, a.nowMs + 2.5 * 3_600_000)
        let p = BoostCycle.v1Profile(a, settings: settings)
        XCTAssertEqual(p.boostBolus, settings.boostBolus * 0.4, accuracy: 1E-9)
        XCTAssertEqual(p.boostScale, settings.boostScale * 0.4, accuracy: 1E-9)
        let v5 = BoostCycle.v5Inputs(a, rT: V1Result(), settings: settings, profileSwitched: false) { _ in 0 }
        XCTAssertTrue(v5.inPostExerciseWindow)
        XCTAssertFalse(v5.exerciseActive)
        // the target is not changed: no recovery temp target
        XCTAssertEqual(a.targetBG, try BoostInputAssembly.assemble(f.inputs, settings: BoostSettings()).targetBG)
    }

    func testExerciseOfTheMinimumLengthOpensTheWindowAndBriefOneDoesNot() throws {
        var settings = stepsOn
        settings.postExerciseEnabled = true
        var state = BoostEnvironmentState()
        var f = BoostFixture()
        f.steps = counts(0, 0, 0, 2000)
        for _ in 0 ..< 3 { // 12:00, 12:05, 12:10 active
            let a = try BoostInputAssembly.assemble(f.inputs, settings: settings, environment: state)
            XCTAssertTrue(a.environment.v6ExerciseActive)
            state = a.environment.state
            f.clock = f.clock.addingTimeInterval(300)
        }
        XCTAssertEqual(state.lastExerciseState, .active)
        f.steps = counts(0, 0, 0, 1000)
        let ended = try BoostInputAssembly.assemble(f.inputs, settings: settings, environment: state)
        XCTAssertEqual(ended.environment.recoveryScale, 0.5, accuracy: 1E-9)

        settings.postExerciseMinDurationMin = 20
        let brief = try BoostInputAssembly.assemble(f.inputs, settings: settings, environment: state)
        XCTAssertFalse(brief.environment.inPostExerciseWindow)
        XCTAssertEqual(brief.environment.recoveryScale, 1)
    }

    // MARK: State

    func testTheEnvironmentAdvancesOnlyOnLoopCycles() throws {
        var f = BoostFixture()
        f.steps = counts(0, 0, 0, 2000)
        var settings = stepsOn
        settings.postExerciseEnabled = true
        let context = BoostSuggestionContext(reservoir: 100, totalDailyDose: nil, override: nil)
        let held = try BoostCycle.dose(f.inputs, settings: settings, state: .initial, context: context)
        XCTAssertEqual(held.state, .initial)
        let advanced = try BoostCycle.dose(
            f.inputs, settings: settings, state: .initial, context: context, advancesState: true
        )
        XCTAssertTrue(advanced.state.environment.recovery.wasExerciseActive)
        XCTAssertEqual(advanced.state.environment.lastExerciseState, .active)
    }

    func testTheEnvironmentRoundTripsAndAnOldStateDecodes() throws {
        var settings = stepsOn
        settings.postExerciseEnabled = true
        var f = BoostFixture()
        f.steps = .counts(BoostStepCounts(
            steps5: 0, steps15: 0, steps30: 0, steps60: 2000, today: 5000,
            dailyTotals: (1 ... 7)
                .map {
                    BoostDailySteps(dayIndex: BoostEnvironment.dayIndex(f.clock, timeZone: BoostFixture.utc) - $0, steps: 8000) }
        ))
        let state = try BoostCycle.run(f.inputs, settings: settings, state: .initial).state
        XCTAssertEqual(state.environment.stepHistory.days.count, 7)
        let decoded = try JSONDecoder().decode(BoostCycleState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(decoded.environment, state.environment)

        // a state file from before the environment
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
        object.removeValue(forKey: "environment")
        let old = try JSONDecoder().decode(BoostCycleState.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(old.environment, BoostEnvironmentState())
    }

    func testTheLoadShadowDoesNotDose() throws {
        var f = rising()
        let today = BoostEnvironment.dayIndex(f.clock, timeZone: BoostFixture.utc)
        f.steps = .counts(BoostStepCounts(
            steps5: 0, steps15: 0, steps30: 0, steps60: 1000, today: 500,
            dailyTotals: (1 ... 10).map { BoostDailySteps(dayIndex: today - $0, steps: $0 < 3 ? 20000 : 6000) }
        ))
        let withLoad = try BoostCycle.run(f.inputs, settings: stepsOn, state: .initial).decision
        XCTAssertTrue(withLoad.environmentTags.contains { $0.hasPrefix("load ") && $0.hasSuffix("(shadow)") })
        f.steps = counts(0, 0, 0, 1000)
        let without = try BoostCycle.run(f.inputs, settings: stepsOn, state: .initial).decision
        assertSameDose(withLoad, without)
    }

    // MARK: Settings

    func testActivitySettingsDefaultAndClamp() throws {
        let d = BoostSettings()
        XCTAssertFalse(d.useSteps)
        XCTAssertEqual([d.activitySteps5, d.activitySteps15, d.activitySteps30, d.activitySteps60], [420, 800, 1200, 1800])
        XCTAssertEqual(d.activityPct, 80)
        XCTAssertEqual(d.inactivityPct, 130)
        XCTAssertEqual(d.inactivitySteps, 500)
        XCTAssertFalse(d.postExerciseEnabled)

        let json = """
        {"useSteps":true,"activitySteps5":-5,"activitySteps15":20000,"activityPct":10,"inactivityPct":500,
        "inactivitySteps":5000,"sleepInHours":30,"sleepInSteps":-1,"postExerciseHours":0.1,"postExerciseScale":2,
        "postExerciseMinDurationMin":0,"preSleepLeadMin":500,"sleepHysteresisMin":1}
        """
        let s = try JSONDecoder().decode(BoostSettings.self, from: Data(json.utf8))
        XCTAssertTrue(s.useSteps)
        XCTAssertEqual(s.activitySteps5, 0)
        XCTAssertEqual(s.activitySteps15, 10000)
        XCTAssertEqual(s.activityPct, 30)
        XCTAssertEqual(s.inactivityPct, 200)
        XCTAssertEqual(s.inactivitySteps, 1000)
        XCTAssertEqual(s.sleepInHours, 18)
        XCTAssertEqual(s.sleepInSteps, 0)
        XCTAssertEqual(s.postExerciseHours, 0.5)
        XCTAssertEqual(s.postExerciseScale, 1)
        XCTAssertEqual(s.postExerciseMinDurationMin, 1)
        XCTAssertEqual(s.preSleepLeadMin, 180)
        XCTAssertEqual(s.sleepHysteresisMin, 5)

        var nan = BoostSettings()
        nan.activityPct = .nan
        XCTAssertEqual(nan.clamped().activityPct, 80)
    }
}
