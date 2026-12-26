import BoostCore
@testable import BoostIAPS
import OrefModels
import XCTest

final class BoostRecoveryTargetTests: XCTestCase {
    private var settings: BoostSettings {
        var s = BoostSettings()
        s.useSteps = true
        s.postExerciseEnabled = true
        return s
    }

    private let hourMs = 3_600_000.0

    private func ms(_ date: Date) -> Double { date.timeIntervalSince1970 * 1000 }

    private func target(_ start: Date, name: String = BoostRecoveryTarget.name, mgdl: Decimal = 144) -> TempTarget {
        TempTarget(
            name: name, createdAt: start, targetTop: mgdl, targetBottom: mgdl, duration: 120, enteredBy: "iAPS",
            reason: name
        )
    }

    /// Rising with nothing on board, under a 144 temp target, steps low.
    private func fixture(at clock: Date = BoostFixture.noon) -> BoostFixture {
        var f = BoostFixture()
        f.clock = clock
        f.glucose = [250, 240, 230, 220, 210, 200, 190, 180, 170, 160]
        f.iob = 0
        f.activity = 0
        f.lastBolusMinutesAgo = nil
        f.temptargetSet = true
        f.minBG = 144
        f.maxBG = 144
        f.steps = .counts(BoostStepCounts(steps5: 0, steps15: 0, steps30: 0, steps60: 100, today: 3000))
        return f
    }

    /// In a recovery window that opened 30 minutes ago with Boost's target started then.
    private func inWindow(_ f: BoostFixture, ttStartMs: Double? = nil) -> BoostCycleState {
        var state = BoostCycleState.initial
        let started = ttStartMs ?? (Double(f.nowMs) - 30 * 60000)
        state.environment.recovery = RecoveryState(recoveryWindowEndMs: started + 2 * hourMs)
        state.environment.recoveryTtStartMs = started
        state.environment.lastCycleMs = Double(f.nowMs) - 5 * 60000
        return state
    }

    private func run(
        _ f: BoostFixture, _ tt: TempTarget?, settings: BoostSettings? = nil, state: BoostCycleState
    ) throws -> (decision: BoostDecision, state: BoostCycleState) {
        var inputs = f.inputs
        inputs.activeTempTarget = tt
        return try BoostCycle.run(inputs, settings: settings ?? self.settings, state: state)
    }

    // MARK: Which target is Boost's

    func testBoostsOwnTargetKeepsTheGateOpenAndAnyOtherClosesIt() throws {
        let f = fixture()
        let state = inWindow(f)
        let start = Date(timeIntervalSince1970: state.environment.recoveryTtStartMs! / 1000)

        let own = try run(f, target(start), state: state).decision
        XCTAssertTrue(own.recoveryTarget)
        XCTAssertTrue(own.boostActive)
        XCTAssertNil(own.gateClosedBy)
        XCTAssertTrue(own.reason.contains("Boost recovery target ×0.5"))

        // set a minute later: the person's
        let later = try run(f, target(start.addingTimeInterval(60)), state: state).decision
        XCTAssertFalse(later.recoveryTarget)
        XCTAssertFalse(later.boostActive)
        XCTAssertEqual(later.gateClosedBy, "high temp target")
        // the same start under another name
        XCTAssertEqual(try run(f, target(start, name: "Activity"), state: state).decision.gateClosedBy, "high temp target")
        // Boost has not asked for one
        var none = state
        none.environment.recoveryTtStartMs = nil
        XCTAssertEqual(try run(f, target(start), state: none).decision.gateClosedBy, "high temp target")
        // recovery switched off
        var off = settings
        off.postExerciseEnabled = false
        XCTAssertEqual(try run(f, target(start), settings: off, state: state).decision.gateClosedBy, "high temp target")
        // past the window
        var ended = state
        ended.environment.recovery.recoveryWindowEndMs = Double(f.nowMs) - 1
        XCTAssertEqual(try run(f, target(start), state: ended).decision.gateClosedBy, "high temp target")
        // the profile reads no temp target
        var unset = f
        unset.temptargetSet = false
        unset.minBG = 100
        unset.maxBG = 100
        XCTAssertFalse(try run(unset, target(start), state: state).decision.recoveryTarget)
        // a start within the second matches: the file keeps whole seconds
        XCTAssertTrue(try run(f, target(start.addingTimeInterval(0.4)), state: state).decision.recoveryTarget)
    }

    func testSmbsAreAllowedUnderItOnlyWhileTheGateIsOpen() throws {
        let f = fixture()
        let state = inWindow(f)
        let start = Date(timeIntervalSince1970: state.environment.recoveryTtStartMs! / 1000)
        func allowed(_ f: BoostFixture, _ tt: TempTarget, _ s: BoostSettings) throws -> Bool {
            var inputs = f.inputs
            inputs.activeTempTarget = tt
            let a = try BoostInputAssembly.assemble(inputs, settings: s, environment: state.environment)
            return BoostCycle.v1Profile(a, settings: s).allowSMBWithHighTemptarget
        }
        XCTAssertTrue(try allowed(f, target(start), settings))
        XCTAssertFalse(try allowed(f, target(start.addingTimeInterval(60)), settings))
        // the night window closes the gate
        var night = settings
        night.nightStartMinute = 11 * 60
        night.nightEndMinute = 13 * 60
        XCTAssertFalse(try allowed(f, target(start), night))
    }

    func testTheInactivityRaiseStaysClosedUnderIt() throws {
        let f = fixture()
        let state = inWindow(f)
        let start = Date(timeIntervalSince1970: state.environment.recoveryTtStartMs! / 1000)
        var inputs = f.inputs
        inputs.activeTempTarget = target(start)
        let a = try BoostInputAssembly.assemble(inputs, settings: settings, environment: state.environment)
        XCTAssertTrue(a.recoveryTt)
        XCTAssertEqual(a.environment.profilePercent, 100)
    }

    // MARK: The caps

    func testTheCapsHoldTheSmbAndThePartOfATempAboveTheBasal() {
        let held = BoostCycle.recoveryTargetCaps(
            units: 2.0, rate: 4.0, currentBasal: 0.8, boostBolus: 2.5, scale: 0.5, increment: 0.05
        )
        XCTAssertEqual(held.units, 1.25)
        XCTAssertEqual(held.rate ?? 0, 2.4, accuracy: 1E-9)
        XCTAssertTrue(held.limited)
        XCTAssertTrue(held.reason.contains("recovery target: SMB 2U to 1.25U"))

        // floored to the increment
        XCTAssertEqual(
            BoostCycle.recoveryTargetCaps(units: 2, rate: nil, currentBasal: 1, boostBolus: 2.5, scale: 0.3, increment: 0.1)
                .units ?? 0,
            0.7,
            accuracy: 1E-9
        )
        // under the cap and at or below the basal: unchanged
        let kept = BoostCycle.recoveryTargetCaps(
            units: 0.4, rate: 0.3, currentBasal: 0.8, boostBolus: 2.5, scale: 0.5, increment: 0.05
        )
        XCTAssertEqual(kept.units, 0.4)
        XCTAssertEqual(kept.rate, 0.3)
        XCTAssertFalse(kept.limited)
        // a capped temp without an SMB names the cap; with an SMB under the cap it does not
        XCTAssertTrue(
            BoostCycle.recoveryTargetCaps(units: 0, rate: 3, currentBasal: 1, boostBolus: 2.5, scale: 0.5, increment: 0.05)
                .limited
        )
        XCTAssertFalse(
            BoostCycle.recoveryTargetCaps(units: 0.2, rate: 3, currentBasal: 1, boostBolus: 2.5, scale: 0.5, increment: 0.05)
                .limited
        )
        XCTAssertNil(
            BoostCycle.recoveryTargetCaps(units: nil, rate: nil, currentBasal: 1, boostBolus: 2.5, scale: 0.5, increment: 0.05)
                .units
        )
    }

    func testACycleUnderItIsHeldToTheCaps() throws {
        let f = fixture()
        let state = inWindow(f)
        let start = Date(timeIntervalSince1970: state.environment.recoveryTtStartMs! / 1000)
        let d = try run(f, target(start), state: state).decision
        let scale = state.environment.recovery.activeRecoveryScale
        XCTAssertLessThanOrEqual(d.units ?? 0, settings.boostBolus * scale + 1E-9)
        if let rate = d.rate, let v1Rate = d.v1.rate, v1Rate > d.dosingBasal {
            XCTAssertEqual(rate, min(d.dosingBasal + (v1Rate - d.dosingBasal) * scale, d.maxSafeBasal), accuracy: 1E-9)
        }
        // the same cycle without it: the person's target closes the gate
        XCTAssertFalse(try run(f, target(start.addingTimeInterval(60)), state: state).decision.recoveryTarget)
    }

    // MARK: Asking for it

    /// The bout ran 30 minutes and ends on this cycle.
    private func boutEnding(_ f: BoostFixture, lastCycleMinutesAgo: Double? = 5) -> BoostCycleState {
        var state = BoostCycleState.initial
        state.environment.recovery = RecoveryState(wasExerciseActive: true, exerciseStartMs: Double(f.nowMs) - 30 * 60000)
        state.environment.lastCycleMs = lastCycleMinutesAgo.map { Double(f.nowMs) - $0 * 60000 }
        return state
    }

    private func noTempTarget(at clock: Date = BoostFixture.noon.addingTimeInterval(0.7)) -> BoostFixture {
        var f = fixture(at: clock)
        f.temptargetSet = false
        f.minBG = 100
        f.maxBG = 100
        return f
    }

    func testTheWindowOpeningAsksForTheTarget() throws {
        let f = noTempTarget()
        let (d, next) = try run(f, nil, state: boutEnding(f))
        let request = try XCTUnwrap(d.recoveryTargetRequest)
        XCTAssertEqual(request.start, BoostFixture.noon)
        XCTAssertEqual(request.durationMin, 120)
        XCTAssertEqual(request.targetMgdl, 144)
        XCTAssertEqual(next.environment.recoveryTtStartMs, ms(BoostFixture.noon))
        XCTAssertEqual(next.environment.lastCycleMs, Double(f.nowMs))
        XCTAssertTrue(d.reason.contains("Boost recovery target 144 for 120 min"))

        let tt = request.tempTarget(enteredBy: "iAPS")
        XCTAssertEqual(tt.name, BoostRecoveryTarget.name)
        XCTAssertEqual(tt.reason, BoostRecoveryTarget.name)
        XCTAssertEqual(tt.createdAt, BoostFixture.noon)
        XCTAssertEqual(tt.targetTop, 144)
        XCTAssertEqual(tt.targetBottom, 144)
        XCTAssertEqual(tt.duration, 120)
        XCTAssertEqual(tt.enteredBy, "iAPS")
        XCTAssertTrue(BoostRecoveryTarget.isBoostOwn(tt, startMs: next.environment.recoveryTtStartMs))

        // the next cycle the window is open already: nothing more
        var later = noTempTarget(at: BoostFixture.noon.addingTimeInterval(300))
        later.steps = f.steps
        XCTAssertNil(try run(later, nil, state: next).decision.recoveryTargetRequest)
    }

    func testResistanceExerciseRaisesTheTargetAndLengthensTheWindow() throws {
        let f = noTempTarget()
        var state = boutEnding(f)
        state.environment.lastExerciseState = .resistance
        var s = settings
        s.postExerciseTargetMgdl = 150
        let request = try XCTUnwrap(try run(f, nil, settings: s, state: state).decision.recoveryTargetRequest)
        XCTAssertEqual(request.targetMgdl, 160)
        XCTAssertEqual(request.durationMin, 180)
    }

    func testNoTargetOverAPersonsTempTargetOrOverrideOrAfterAGap() throws {
        let f = noTempTarget()
        // a temp target running
        var tt = fixture(at: f.clock)
        tt.steps = f.steps
        XCTAssertNil(try run(tt, target(f.clock, name: "Exercise"), state: boutEnding(tt)).decision.recoveryTargetRequest)
        // one the profile does not show yet
        XCTAssertNil(try run(f, target(f.clock, name: "Exercise"), state: boutEnding(f)).decision.recoveryTargetRequest)
        // an override running, with or without a target
        for variables in [
            BoostFixture.overrideVariables(percentage: 80),
            BoostFixture.overrideVariables(percentage: 100, target: 90)
        ] {
            var o = f
            o.dynamicVariables = variables
            XCTAssertNil(try run(o, nil, state: boutEnding(o)).decision.recoveryTargetRequest)
        }
        // the previous cycle 40 minutes ago, or none recorded
        XCTAssertNil(try run(f, nil, state: boutEnding(f, lastCycleMinutesAgo: 40)).decision.recoveryTargetRequest)
        XCTAssertNil(try run(f, nil, state: boutEnding(f, lastCycleMinutesAgo: nil)).decision.recoveryTargetRequest)
        // recovery off
        var off = settings
        off.postExerciseEnabled = false
        XCTAssertNil(try run(f, nil, settings: off, state: boutEnding(f)).decision.recoveryTargetRequest)
        // and no start is recorded
        XCTAssertNil(try run(f, nil, state: boutEnding(f, lastCycleMinutesAgo: 40)).state.environment.recoveryTtStartMs)
    }

    // MARK: An override set afterwards

    func testAnOverrideSetUnderItCancelsItAndOnlyIt() throws {
        var f = fixture()
        f.dynamicVariables = BoostFixture.overrideVariables(percentage: 100, target: 120)
        let state = inWindow(f)
        let start = Date(timeIntervalSince1970: state.environment.recoveryTtStartMs! / 1000)
        let d = try run(f, target(start), state: state).decision
        XCTAssertEqual(d.recoveryTargetCancel, start)
        XCTAssertTrue(d.reason.contains("Boost recovery target cancelled: an override is in use"))
        // the person's temp target is never cancelled
        XCTAssertNil(try run(f, target(start.addingTimeInterval(60)), state: state).decision.recoveryTargetCancel)
        // without an override nothing is cancelled
        XCTAssertNil(try run(fixture(), target(start), state: state).decision.recoveryTargetCancel)
    }

    // MARK: State and settings

    func testTheNewStateRoundTripsAndAnOldOneDecodes() throws {
        var env = BoostEnvironmentState()
        env.recoveryTtStartMs = 1_781_524_800_000
        env.lastCycleMs = 1_781_524_500_000
        XCTAssertEqual(try JSONDecoder().decode(BoostEnvironmentState.self, from: JSONEncoder().encode(env)), env)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(env)) as? [String: Any])
        object.removeValue(forKey: "recoveryTtStartMs")
        object.removeValue(forKey: "lastCycleMs")
        let old = try JSONDecoder().decode(BoostEnvironmentState.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(old, BoostEnvironmentState())
    }

    func testTheRecoveryTargetSetting() throws {
        XCTAssertEqual(BoostSettings().postExerciseTargetMgdl, 144)
        var s = BoostSettings()
        s.postExerciseTargetMgdl = 300
        XCTAssertEqual(s.clamped().postExerciseTargetMgdl, 200)
        s.postExerciseTargetMgdl = 50
        XCTAssertEqual(s.clamped().postExerciseTargetMgdl, 90)
        let decoded = try JSONDecoder().decode(BoostSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(decoded.postExerciseTargetMgdl, 144)
    }
}
