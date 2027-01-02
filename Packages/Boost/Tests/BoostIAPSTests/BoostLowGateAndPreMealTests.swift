@testable import BoostCore
@testable import BoostIAPS
import OrefModels
import XCTest

final class BoostLowGateAndPreMealTests: XCTestCase {
    private let t0 = BoostFixture.noon

    private func gate(readings: Int, below63: Int, below70: Int, at date: Date? = nil) -> BoostLowExposureGate {
        BoostLowExposureGate(computedAt: date ?? t0, readings: readings, below63: below63, below70: below70)
    }

    // MARK: The 14-day low gate

    func testTheLimitsAreStrict() {
        XCTAssertTrue(gate(readings: 1000, below63: 19, below70: 34).isOpen(at: t0))
        XCTAssertFalse(gate(readings: 1000, below63: 20, below70: 34).isOpen(at: t0)) // 2.0%
        XCTAssertFalse(gate(readings: 1000, below63: 19, below70: 35).isOpen(at: t0)) // 3.5%
        XCTAssertEqual(
            gate(readings: 1000, below63: 20, below70: 35).status(at: t0),
            "closed: below 63 is 2.0% (2.0% or more), below 70 is 3.5% (3.5% or more)"
        )
        XCTAssertEqual(gate(readings: 1000, below63: 5, below70: 10).status(at: t0), "open (below 63: 0.5%, below 70: 1.0%)")
    }

    func testFewerThanAThousandReadingsIsClosed() {
        let thin = gate(readings: 999, below63: 0, below70: 0)
        XCTAssertFalse(thin.isOpen(at: t0))
        XCTAssertNil(thin.below63Pct)
        XCTAssertEqual(thin.status(at: t0), "closed: 999 readings in 14 days, 1000 needed")
    }

    func testReadingsAreCountedAsAAPSCountsThem() {
        // a value under 1 is a reading but not low
        let values = Array(repeating: 120.0, count: 990) + [0, 0.5, 62, 62.9, 63, 69.9, 70, 100, 100, 100]
        let g = BoostLowExposureGate(computedAt: t0, valuesMgdl: values)
        XCTAssertEqual(g.readings, 1000)
        XCTAssertEqual(g.below63Pct!, 0.2, accuracy: 1E-12)
        XCTAssertEqual(g.below70Pct!, 0.4, accuracy: 1E-12)
    }

    func testAnOldOrMissingOrFailedComputationIsClosed() {
        let g = gate(readings: 4000, below63: 0, below70: 0)
        XCTAssertFalse(g.isStale(at: t0.addingTimeInterval(3599)))
        XCTAssertTrue(g.isStale(at: t0.addingTimeInterval(3600)))
        XCTAssertTrue(g.isStale(at: t0.addingTimeInterval(-1)))
        XCTAssertTrue(g.isOpen(at: t0.addingTimeInterval(7200)))
        XCTAssertFalse(g.isOpen(at: t0.addingTimeInterval(7201)))
        XCTAssertTrue(g.status(at: t0.addingTimeInterval(7201)).hasPrefix("closed: computed over 2 h ago"))

        let failed = BoostLowExposureGate.unreadable(at: t0, "no store")
        XCTAssertFalse(failed.isOpen(at: t0))
        XCTAssertEqual(failed.status(at: t0), "closed: could not read the glucose history (no store)")

        var s = BoostSettings()
        s.v6ComposedFloor = true
        XCTAssertEqual(
            BoostLowExposureGate.effect(nil, settings: s, now: t0),
            .init(
                composedFloor: false,
                velocityBudgetFloor: false,
                aggressiveEarlyConfirm: false,
                open: false,
                status: "closed: not computed yet"
            )
        )
    }

    func testTheGateTurnsOnlyTheSwitchesThatAreOn() {
        var s = BoostSettings()
        let open = gate(readings: 4000, below63: 0, below70: 0)
        XCTAssertNil(BoostLowExposureGate.effect(open, settings: s, now: t0).status) // nothing reads it
        XCTAssertFalse(BoostLowExposureGate.isNeeded(s))
        s.v6VelocityBudgetFloor = true
        XCTAssertFalse(BoostLowExposureGate.isNeeded(s)) // Boost off
        s.logOnly = true
        XCTAssertTrue(BoostLowExposureGate.isNeeded(s))
        let e = BoostLowExposureGate.effect(open, settings: s, now: t0)
        XCTAssertTrue(e.velocityBudgetFloor)
        XCTAssertFalse(e.composedFloor)
        XCTAssertFalse(e.aggressiveEarlyConfirm)
        s.v6AggressiveEarlyConfirm = true
        s.v6ComposedFloor = true
        let closed = BoostLowExposureGate.effect(gate(readings: 4000, below63: 100, below70: 100), settings: s, now: t0)
        XCTAssertEqual([closed.composedFloor, closed.velocityBudgetFloor, closed.aggressiveEarlyConfirm], [false, false, false])
    }

    func testTheEngineGetsTheGatedSwitches() throws {
        var s = BoostSettings()
        s.enabled = true
        s.v6AggressiveEarlyConfirm = true
        s.v6ComposedFloor = true
        s.v6VelocityBudgetFloor = true
        let a = try BoostInputAssembly.assemble(BoostFixture().inputs, settings: s)
        let shut = BoostCycle.v5Inputs(a, rT: V1Result(), settings: s, profileSwitched: false) { _ in 0 }
        XCTAssertFalse(shut.aggressiveEarlyConfirmEnabled)
        XCTAssertFalse(shut.composedFloorActive)
        XCTAssertFalse(shut.velocityBudgetActive)
        let effect = BoostLowExposureGate.effect(gate(readings: 4000, below63: 0, below70: 0), settings: s, now: t0)
        let open = BoostCycle.v5Inputs(a, rT: V1Result(), settings: s, gate: effect, profileSwitched: false) { _ in 0 }
        XCTAssertTrue(open.aggressiveEarlyConfirmEnabled)
        XCTAssertTrue(open.composedFloorActive)
        XCTAssertTrue(open.velocityBudgetActive)
    }

    /// AAPS writes "brake-floor applied" whenever the setting is on, also while its gate holds the floor in shadow;
    /// here only a floor that ran says so.
    func testAFloorIsReportedOnlyWhereItRan() {
        func decide(composed: Bool, velocity: Bool, velocityCase: Bool) -> V5Decision {
            let inputs = velocityCase
                ? V5Inputs(
                    delta: 1, shortAvgDelta: 1, deltaAccl: 0, bg: 220, eventualBg: 210, targetBg: 100,
                    maxDelta: 1, minGuardBg: 200, minGuardThreshold: 80, deltaHistory: [1, 1, 1],
                    iob: 0.3, maxIob: 6, baseInsulinReq: 0, roundSmbTo: 0.05, enableSmbPreChecks: true,
                    mlHypoRisk: nil, mlMealLikely: 0.1, recentLowBg: 200, cumulativeRise30min: 3, hour: 13,
                    exerciseActive: false, inPostExerciseWindow: false, asleep: false,
                    postRescueWindow: false, v1WouldDoseU: 0.0, composedFloorActive: composed,
                    velocityBudgetActive: velocity, profileSwitched: false, pumpDisconnected: false, mealAnnounced: false
                )
                : V5Inputs(
                    delta: 1, shortAvgDelta: 1, deltaAccl: -8, bg: 270, eventualBg: 200, targetBg: 100,
                    maxDelta: 1, minGuardBg: 200, minGuardThreshold: 80, deltaHistory: [8, 5, 1],
                    iob: 0.3, maxIob: 6, baseInsulinReq: 0.8, roundSmbTo: 0.05, enableSmbPreChecks: true,
                    mlHypoRisk: nil, mlMealLikely: 0.5, recentLowBg: 200, cumulativeRise30min: 3, hour: 13,
                    exerciseActive: false, inPostExerciseWindow: false, asleep: false,
                    postRescueWindow: false, v1WouldDoseU: 2.0, composedFloorActive: composed,
                    velocityBudgetActive: velocity, profileSwitched: false, pumpDisconnected: false, mealAnnounced: false
                )
            let state = velocityCase ? V5PersistedState()
                : V5PersistedState(mealHypothesis: MealHypothesisState(state: .committed, committedInSession: true))
            return BoostV5Engine.decide(inputs, persisted: state)
        }
        func effect(_ on: Bool) -> BoostLowExposureGate.Effect {
            var s = BoostSettings()
            s.v6ComposedFloor = true
            s.v6VelocityBudgetFloor = true
            return BoostLowExposureGate.effect(
                on ? gate(readings: 4000, below63: 0, below70: 0) : nil, settings: s, now: t0
            )
        }

        // the gate closed: the engine runs the floor in shadow and reports what it would add
        let shadow = decide(composed: false, velocity: false, velocityCase: false)
        XCTAssertGreaterThan(shadow.floorWouldAdd ?? 0, 0)
        XCTAssertEqual(BoostCycle.floorNotes(shadow, gate: effect(false)).reason, "")
        XCTAssertEqual(BoostCycle.floorNotes(shadow, gate: effect(false)).applied, [])
        let live = decide(composed: true, velocity: false, velocityCase: false)
        let notes = BoostCycle.floorNotes(live, gate: effect(true))
        XCTAssertTrue(notes.reason.hasPrefix("brake-floor applied: "))
        XCTAssertEqual(notes.applied, ["brake floor +\(BoostCycle.fmt(live.floorWouldAdd!)) U"])
        XCTAssertGreaterThan(live.finalDose, shadow.finalDose)

        let vShadow = decide(composed: false, velocity: false, velocityCase: true)
        XCTAssertGreaterThan(vShadow.velocityBudgetWouldAdd ?? 0, 0)
        XCTAssertEqual(BoostCycle.floorNotes(vShadow, gate: effect(false)).applied, [])
        let vLive = decide(composed: false, velocity: true, velocityCase: true)
        XCTAssertEqual(
            BoostCycle.floorNotes(vLive, gate: effect(true)).applied,
            ["velocity floor +\(BoostCycle.fmt(vLive.velocityBudgetWouldAdd!)) U"]
        )
    }

    func testTheGateCountsAsBoostCoresForPositiveReadings() {
        for n in [0, 999, 1000, 1500, 4032] {
            for _ in 0 ..< 20 {
                let values = (0 ..< n).map { _ in Int.random(in: 1 ... 100) < 4 ? Int.random(in: 40 ... 75) : 120 }
                XCTAssertEqual(
                    BoostLowExposureGate(computedAt: t0, valuesMgdl: values.map(Double.init)).allows,
                    ComposedFloor.allowedFromGlucose(valuesMgdl: values)
                )
            }
        }
    }

    func testTheCycleReportsTheGate() throws {
        var s = BoostSettings.enabledDefaults
        s.v6ComposedFloor = true
        var inputs = BoostFixture().inputs
        let closed = try BoostCycle.run(inputs, settings: s, state: .initial)
        XCTAssertEqual(closed.decision.lowExposureGate, "closed: not computed yet")
        XCTAssertTrue(closed.decision.reason.contains("lowGate=closed: not computed yet; "))
        inputs.lowExposureGate = gate(readings: 4000, below63: 0, below70: 0)
        let open = try BoostCycle.run(inputs, settings: s, state: .initial)
        XCTAssertEqual(open.decision.lowExposureGate, "open (below 63: 0.0%, below 70: 0.0%)")
        XCTAssertFalse(open.decision.reason.contains("lowGate="), open.decision.reason)
        // allowing but computed over 2 h ago: closed, in the reason
        inputs.lowExposureGate = gate(readings: 4000, below63: 0, below70: 0, at: t0.addingTimeInterval(-3 * 3600))
        let stale = try BoostCycle.run(inputs, settings: s, state: .initial)
        XCTAssertTrue(
            stale.decision.reason.contains("lowGate=closed: computed over 2 h ago (below 63: 0.0%, below 70: 0.0%); "),
            stale.decision.reason
        )
        XCTAssertNil(try BoostCycle.run(inputs, settings: .enabledDefaults, state: .initial).decision.lowExposureGate)
    }

    // MARK: Pre-meal target

    /// Six sessions at 13:00 UTC on six days before the fixture day.
    private var lunches: MealTimeHistory {
        var h = MealTimeHistory()
        for day in 1 ... 6 {
            h = MealTimeLearner.record(h, tsMs: (BoostFixture.at(hour: 13).timeIntervalSince1970 - Double(day) * 86400) * 1000)
        }
        return h
    }

    private func context(
        minute: Int = 12 * 60,
        night: Bool = false,
        sleep: SleepState = .awake,
        exercising: Bool = false,
        recovery: Bool = false,
        tempTarget: Bool = false,
        overrideTarget: Bool = false,
        postRescue: Bool = false,
        target: Double = 100
    ) -> BoostPreMeal.Context {
        BoostPreMeal.Context(
            nowMinuteOfDay: minute, localOffsetMs: 0, inNightWindow: night, sleepState: sleep, exercising: exercising,
            inRecovery: recovery, tempTargetActive: tempTarget, overrideTargetActive: overrideTarget,
            postRescueWindow: postRescue, currentTargetMgdl: target
        )
    }

    private var preMealOn: BoostSettings {
        var s = BoostSettings()
        s.v6PreMealTarget = true
        return s
    }

    /// The learned time: the learner's circular mean truncates, so six sessions at 13:00 read as 12:59 (AAPS alike).
    private var centre: Int { MealTimeLearner.modes(lunches, localOffsetMs: 0)[0].centreMin }

    func testThePreMealTargetLowersBeforeALearnedMeal() {
        XCTAssertEqual(centre, 12 * 60 + 59)
        let r = BoostPreMeal.evaluate(settings: preMealOn, history: lunches, context(minute: centre - 60))
        XCTAssertEqual(r.target, 72)
        XCTAssertEqual(r.reason, "V6 pre-meal ACTIVE target=72 (learned ~12:59, 60min before, 6d); ")
        XCTAssertEqual(r.recordText, "72 (meal ~12:59 in 60 min)")
        // off by default
        XCTAssertNil(BoostPreMeal.evaluate(settings: BoostSettings(), history: lunches, context(minute: centre - 60)).target)
    }

    func testTheLeadWindow() {
        func target(before: Int, lead: Int = 60) -> Double? {
            var s = preMealOn
            s.v6PreMealLeadMin = lead
            return BoostPreMeal.evaluate(settings: s, history: lunches, context(minute: centre - before)).target
        }
        XCTAssertNil(target(before: 61))
        XCTAssertEqual(target(before: 60), 72)
        XCTAssertEqual(target(before: 45), 72) // the window's end, inclusive
        XCTAssertNil(target(before: 44))
        XCTAssertEqual(target(before: 90, lead: 90), 72)
        XCTAssertNil(target(before: 91, lead: 90))
        // a lead under 55 acts as 55
        XCTAssertEqual(target(before: 55, lead: 30), 72)
        XCTAssertNil(target(before: 56, lead: 30))
        // five sessions are not enough
        var few = MealTimeHistory()
        for day in 1 ... 5 {
            few = MealTimeLearner.record(
                few,
                tsMs: (BoostFixture.at(hour: 13).timeIntervalSince1970 - Double(day) * 86400) * 1000
            )
        }
        XCTAssertNil(BoostPreMeal.evaluate(settings: preMealOn, history: few, context(minute: centre - 60)).reason)
    }

    func testThePreMealTargetOnlyLowers() {
        let r = BoostPreMeal.evaluate(settings: preMealOn, history: lunches, context(minute: centre - 50, target: 72))
        XCTAssertNil(r.target)
        XCTAssertEqual(r.reason, "V6 pre-meal skipped (target 72 ≥ current 72); ")
    }

    func testThePreMealTargetIsSuppressed() {
        for (c, why) in [
            (context(exercising: true), "exercise"),
            (context(recovery: true), "recovery"),
            (context(night: true), "night window"),
            (context(sleep: .preSleep), "asleep"),
            (context(sleep: .sleeping), "asleep"),
            (context(tempTarget: true), "temp target"),
            (context(overrideTarget: true), "override target"),
            (context(postRescue: true), "post-rescue")
        ] {
            var c = c
            c.nowMinuteOfDay = centre - 50
            let r = BoostPreMeal.evaluate(settings: preMealOn, history: lunches, c)
            XCTAssertNil(r.target, why)
            XCTAssertEqual(r.reason, "V6 pre-meal SUPPRESSED (\(why)); ")
        }
    }

    func testNightSessionsAreDroppedFromTheHistory() {
        var h = lunches
        h = MealTimeLearner.record(h, tsMs: BoostFixture.at(hour: 2).timeIntervalSince1970 * 1000)
        XCTAssertEqual(BoostPreMeal.evaluate(settings: preMealOn, history: h, context()).history, lunches)
        XCTAssertEqual(BoostPreMeal.evaluate(settings: BoostSettings(), history: h, context()).history, h) // off: untouched
        // learned times for the screen
        let learned = BoostPreMeal.learned(h, settings: BoostSettings(), localOffsetMs: 0)
        XCTAssertEqual(learned.times, [BoostPreMeal.LearnedTime(minuteOfDay: centre, sessions: 6, days: 6)])
        XCTAssertEqual(learned.times.first?.text, "12:59 (6 meals on 6 days)")
        XCTAssertEqual(learned.sessions, 6)
    }

    func testTheCycleDosesToThePreMealTarget() throws {
        var s = preMealOn
        s.enabled = true
        var f = BoostFixture()
        f.clock = BoostFixture.at(hour: 11, minute: 59)
        let state = BoostCycleState(mealTimes: lunches)
        let r = try BoostCycle.run(f.inputs, settings: s, state: state)
        XCTAssertEqual(r.decision.preMealTarget, 72)
        XCTAssertEqual(r.decision.preMealNote, "72 (meal ~12:59 in 60 min)")
        XCTAssertTrue(r.decision.reason.contains("V6 pre-meal ACTIVE target=72"))
        // what the bolus calculator reads stays iAPS's
        XCTAssertEqual(r.decision.targetBG, 100)
        let plain = try BoostCycle.run(f.inputs, settings: BoostSettings.enabledDefaults, state: state)
        XCTAssertNil(plain.decision.preMealTarget)

        // an override's target suppresses it; an override without one does not
        f.dynamicVariables = BoostFixture.overrideVariables(percentage: 100, target: 110)
        XCTAssertEqual(
            try BoostCycle.run(f.inputs, settings: s, state: state).decision.preMealNote,
            "suppressed: override target"
        )
        f.dynamicVariables = BoostFixture.overrideVariables(percentage: 80)
        XCTAssertEqual(try BoostCycle.run(f.inputs, settings: s, state: state).decision.preMealTarget, 72)
        // a temp target suppresses it
        f.dynamicVariables = BoostFixture.neutralVariables
        f.temptargetSet = true
        XCTAssertEqual(try BoostCycle.run(f.inputs, settings: s, state: state).decision.preMealNote, "suppressed: temp target")
    }

    // MARK: Meal-time learner

    func testMealTimesPersistAndOldStatesDecode() throws {
        let state = BoostCycleState(mealTimes: lunches)
        let decoded = try JSONDecoder().decode(BoostCycleState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(decoded.mealTimes, lunches)

        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(BoostCycleState.initial)) as? [String: Any]
        )
        object.removeValue(forKey: "mealTimes")
        let old = try JSONDecoder().decode(BoostCycleState.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(old, .initial)
    }

    /// A session start is recorded awake outside the night window, with the pre-meal target off too.
    func testTheLearnerRecordsDaytimeSessions() throws {
        func sessions(startingAt hour: Int) throws -> Int {
            var f = BoostFixture()
            f.clock = BoostFixture.at(hour: hour)
            f.glucose = [250, 240, 230, 220, 210, 200, 190, 180, 170, 160]
            f.iob = 0
            f.activity = 0
            f.lastBolusMinutesAgo = nil
            var state = BoostCycleState.initial
            for _ in 0 ..< 12 {
                state = try BoostCycle.run(f.inputs, settings: BoostSettings.enabledDefaults, state: state).state
                f.clock = f.clock.addingTimeInterval(300)
                f.glucose = [f.glucose[0] + 10] + f.glucose.dropLast()
            }
            return state.mealTimes.events.count
        }
        XCTAssertEqual(try sessions(startingAt: 12), 1)
        XCTAssertEqual(try sessions(startingAt: 23), 0)
    }

    // MARK: Settings

    func testSettingsWithoutTheNewKeysDecodeWithTheirDefaults() throws {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(BoostSettings())) as? [String: Any])
        let added = [
            "v6ConfirmTranche", "v6TrancheFraction", "v6TrancheThreshold", "v6ComposedFloor", "v6VelocityBudgetFloor",
            "v6PreMealTarget", "v6PreMealTargetMgdl", "v6PreMealLeadMin"
        ]
        for key in added {
            XCTAssertNotNil(object.removeValue(forKey: key), key)
        }
        object["v6ConfirmedCapU"] = 3
        let old = try JSONDecoder().decode(BoostSettings.self, from: JSONSerialization.data(withJSONObject: object))
        var expected = BoostSettings()
        expected.v6ConfirmedCapU = 3
        XCTAssertEqual(old, expected)
        XCTAssertFalse(old.v6ConfirmTranche)
        XCTAssertEqual(old.v6TrancheFraction, 0.5)
        XCTAssertEqual(old.v6TrancheThreshold, 0.48)
        XCTAssertFalse(old.v6ComposedFloor)
        XCTAssertFalse(old.v6VelocityBudgetFloor)
        XCTAssertFalse(old.v6PreMealTarget)
        XCTAssertEqual(old.v6PreMealTargetMgdl, 72)
        XCTAssertEqual(old.v6PreMealLeadMin, 60)
    }

    func testTheNewSettingsClamp() {
        var s = BoostSettings()
        s.v6TrancheFraction = 0.1
        s.v6TrancheThreshold = 0.95
        s.v6PreMealTargetMgdl = 50
        s.v6PreMealLeadMin = 200
        let c = s.clamped()
        XCTAssertEqual(c.v6TrancheFraction, 0.3)
        XCTAssertEqual(c.v6TrancheThreshold, 0.8)
        XCTAssertEqual(c.v6PreMealTargetMgdl, 65)
        XCTAssertEqual(c.v6PreMealLeadMin, 90)
    }
}
