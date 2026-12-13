import BoostCore
@testable import BoostIAPS
import XCTest

/// A missed step read after night end: the detector's lie-in rides it out within the grace (AAPS `availableForLieIn`),
/// and no rule reads the missing counts as 0 steps.
final class BoostStepAvailabilityTests: XCTestCase {
    private var settings: BoostSettings {
        var s = BoostSettings()
        s.useSteps = true
        s.nightModeEnabled = true
        s.nightModeAutoBySleep = true
        return s
    }

    private static let timeout = BoostStepInput.unavailable(reason: "timeout")

    private func counts(_ s15: Int = 0, _ s60: Int = 0, today: Int = 100) -> BoostStepInput {
        .counts(BoostStepCounts(steps5: 0, steps15: s15, steps30: s60, steps60: s60, today: today))
    }

    private func at(_ hour: Int, _ minute: Int = 0) -> Date { BoostFixture.at(hour: hour, minute: minute) }

    private func ms(_ date: Date) -> Double { date.timeIntervalSince1970 * 1000 }

    /// Asleep since 02:00.
    private var asleep: BoostEnvironmentState {
        var env = BoostEnvironmentState()
        env.sleep = SleepDetectorState(state: .sleeping, enteredAtMs: ms(at(2)))
        return env
    }

    private func fixture(at clock: Date, _ steps: BoostStepInput, lastRead: Date?) -> BoostFixture {
        var f = BoostFixture()
        f.clock = clock
        f.glucose = Array(repeating: 120, count: 10)
        f.steps = steps
        f.lastStepRead = lastRead
        return f
    }

    /// Night mode and auto by sleep off: nothing but the lie-in closes the gate after night end.
    private var lieInOnly: BoostSettings {
        var s = BoostSettings()
        s.useSteps = true
        return s
    }

    private func cycle(
        _ env: BoostEnvironmentState,
        at clock: Date,
        _ steps: BoostStepInput,
        lastRead: Date?,
        settings: BoostSettings? = nil
    ) throws -> BoostEnvironmentResult {
        try BoostInputAssembly.assemble(
            fixture(at: clock, steps, lastRead: lastRead).inputs,
            settings: settings ?? self.settings,
            environment: env
        )
        .environment
    }

    /// Cycles in order, the last full read kept as the app keeps it.
    private func run(
        _ cycles: [(Date, BoostStepInput)],
        from env: BoostEnvironmentState,
        lastRead: Date?,
        settings: BoostSettings? = nil
    ) throws -> [BoostEnvironmentResult] {
        var env = env
        var lastRead = lastRead
        var results: [BoostEnvironmentResult] = []
        for (clock, steps) in cycles {
            if steps.isAvailable { lastRead = clock }
            let r = try cycle(env, at: clock, steps, lastRead: lastRead, settings: settings)
            results.append(r)
            env = r.state
        }
        return results
    }

    func testAFailedReadAfterNightEndKeepsSleepingAndTheLieIn() throws {
        let morning = try run([
            (at(7, 5), counts()),
            (at(7, 10), Self.timeout),
            (at(7, 15), counts()),
            // getting up still wakes it
            (at(7, 20), counts(300, 300, today: 400)),
            (at(7, 25), counts(400, 400, today: 500))
        ], from: asleep, lastRead: at(7))
        for r in morning.prefix(4) {
            XCTAssertEqual(r.state.sleep.state, .sleeping)
            XCTAssertTrue(r.v6Asleep)
            XCTAssertTrue(r.detectorAsleep)
            XCTAssertFalse(r.boostActive)
            XCTAssertNil(r.state.lastBoundaryExitMs)
        }
        XCTAssertTrue(morning[1].tags.contains("steps unavailable (timeout)"))
        XCTAssertTrue(morning[1].tags.contains("last step read 5 min ago"))
        XCTAssertFalse(morning[0].tags.contains { $0.hasPrefix("last step read") })
        // the lie-in rides out the missed read
        XCTAssertTrue(morning[0].sleepInActive)
        XCTAssertTrue(morning[1].sleepInActive)
        XCTAssertTrue(morning[2].sleepInActive)

        let up = try XCTUnwrap(morning.last)
        XCTAssertEqual(up.state.sleep.state, .awake)
        XCTAssertEqual(up.state.lastGenuineWakeMs, ms(at(7, 25)))
        XCTAssertNil(up.state.lastBoundaryExitMs)
    }

    func testTheGraceEndsThirtyMinutesAfterTheLastFullRead() throws {
        var cycles: [(Date, BoostStepInput)] = [(at(7), counts())]
        for minute in stride(from: 5, through: 35, by: 5) {
            cycles.append((at(7, minute), Self.timeout))
        }
        let results = try run(cycles, from: asleep, lastRead: nil)
        for r in results.dropLast() {
            XCTAssertEqual(r.state.sleep.state, .sleeping)
        }
        XCTAssertTrue(results[6].tags.contains("last step read 30 min ago"))
        let expired = try XCTUnwrap(results.last)
        XCTAssertEqual(expired.state.sleep.state, .awake)
        XCTAssertEqual(expired.state.lastBoundaryExitMs, ms(at(7, 35)))
        XCTAssertFalse(expired.tags.contains { $0.hasPrefix("last step read") })

        // a read dated past the grace ahead of the clock (a clock change) counts for nothing
        let ahead = try cycle(asleep, at: at(7, 10), Self.timeout, lastRead: at(7, 41))
        XCTAssertEqual(ahead.state.sleep.state, .awake)
        XCTAssertEqual(ahead.state.lastBoundaryExitMs, ms(at(7, 10)))
    }

    func testAFailedReadIsNeverZeroSteps() throws {
        let fresh = BoostEnvironmentState()

        // no inactivity raise
        let noon = try cycle(fresh, at: at(12), Self.timeout, lastRead: at(11, 55))
        XCTAssertEqual(noon.profilePercent, 100)
        XCTAssertNil(noon.profileCause)
        XCTAssertEqual(try cycle(fresh, at: at(12), counts(0, 100), lastRead: at(12)).profilePercent, 130)

        // no lie-in, and no clearing of it
        let lieIn = try cycle(fresh, at: at(8), Self.timeout, lastRead: at(7, 55))
        XCTAssertFalse(lieIn.sleepInActive)
        XCTAssertTrue(lieIn.boostActive)
        XCTAssertEqual(lieIn.state.lastGenuineWakeMs, 0)
        let zero = try cycle(fresh, at: at(8), counts(0, 100), lastRead: at(8))
        XCTAssertTrue(zero.sleepInActive)
        XCTAssertEqual(zero.gateClosedBy, "lie-in")

        // awake, the last read's time changes no dose and no state
        for clock in [at(12), at(7, 10), at(23)] {
            let unknown = try BoostCycle.run(
                fixture(at: clock, Self.timeout, lastRead: nil).inputs, settings: settings, state: .initial
            )
            let live = try BoostCycle.run(
                fixture(at: clock, Self.timeout, lastRead: clock.addingTimeInterval(-300)).inputs,
                settings: settings, state: .initial
            )
            XCTAssertEqual(live.state, unknown.state)
            XCTAssertEqual(live.decision.units, unknown.decision.units)
            XCTAssertEqual(live.decision.rate, unknown.decision.rate)
            XCTAssertEqual(live.decision.boostActive, unknown.decision.boostActive)
            XCTAssertEqual(live.decision.gateClosedBy, unknown.decision.gateClosedBy)
            XCTAssertEqual(live.decision.nightModeActive, unknown.decision.nightModeActive)
            XCTAssertEqual(live.decision.microBolusAllowed, unknown.decision.microBolusAllowed)
            XCTAssertEqual(live.decision.effectiveISF, unknown.decision.effectiveISF)
            XCTAssertEqual(live.decision.targetBG, unknown.decision.targetBG)
        }
    }

    // MARK: The lie-in

    func testAFailedReadKeepsARunningLieIn() throws {
        let morning = try run([
            (at(8), counts(0, 100)),
            (at(8, 5), Self.timeout),
            (at(8, 10), counts(0, 100)),
            (at(8, 15), counts(0, 300)),
            (at(8, 20), counts(0, 100)),
            (at(8, 25), Self.timeout)
        ], from: BoostEnvironmentState(), lastRead: nil, settings: lieInOnly)
        for r in morning.prefix(3) {
            XCTAssertTrue(r.sleepInActive)
            XCTAssertFalse(r.boostActive)
            XCTAssertEqual(r.gateClosedBy, "lie-in")
            XCTAssertTrue(r.tags.contains("lie-in"))
            XCTAssertEqual(r.sleepState, .awake)
        }
        XCTAssertTrue(morning[1].tags.contains("steps unavailable (timeout)"))
        XCTAssertTrue(morning[1].tags.contains("last step read 5 min ago"))
        XCTAssertEqual(morning[1].state.lastGenuineWakeMs, 0)
        XCTAssertEqual(morning[1].profilePercent, 100)

        // steps over the threshold end it
        XCTAssertFalse(morning[3].sleepInActive)
        XCTAssertTrue(morning[3].boostActive)
        XCTAssertEqual(morning[3].state.lastGenuineWakeMs, ms(at(8, 15)))
        XCTAssertNil(morning[3].state.lieInMs)
        // for the morning: fewer steps again read as a lie-in after getting up, which a failed read carries too
        XCTAssertTrue(morning[4].tags.contains("lie-in (woke)"))
        XCTAssertTrue(morning[4].boostActive)
        XCTAssertTrue(morning[5].sleepInActive)
        XCTAssertTrue(morning[5].tags.contains("lie-in (woke)"))
        XCTAssertTrue(morning[5].boostActive)
        XCTAssertEqual(morning[5].state.lieInMs, ms(at(8, 25)))
    }

    func testAHeldLieInClosesTheGateInTheDecisionAndTheRecord() throws {
        let settings = lieInOnly
        var f = fixture(at: at(8), counts(0, 100), lastRead: at(8))
        let first = try BoostCycle.run(f.inputs, settings: settings, state: .initial)
        f = fixture(at: at(8, 5), Self.timeout, lastRead: at(8))
        let held = try BoostCycle.run(f.inputs, settings: settings, state: first.state).decision
        XCTAssertFalse(held.boostActive)
        XCTAssertEqual(held.gateClosedBy, "lie-in")
        XCTAssertTrue(held.environmentTags.contains("lie-in"))
        let record = BoostDecisionRecord(date: at(8, 5), mode: .dosing, decision: held, enacted: nil)
        XCTAssertTrue(BoostHourStrip.applies(.lieIn, record))

        // the same cycle without the earlier lie-in doses as before
        let fresh = try BoostCycle.run(f.inputs, settings: settings, state: .initial).decision
        XCTAssertTrue(fresh.boostActive)
        XCTAssertNil(fresh.gateClosedBy)
    }

    func testTheLieInIsHeldThirtyMinutesAfterTheLastFullRead() throws {
        var cycles: [(Date, BoostStepInput)] = [(at(8), counts(0, 100))]
        for minute in stride(from: 5, through: 40, by: 5) {
            cycles.append((at(8, minute), Self.timeout))
        }
        let results = try run(cycles, from: BoostEnvironmentState(), lastRead: nil, settings: lieInOnly)
        for r in results.prefix(7) {
            XCTAssertTrue(r.sleepInActive)
            XCTAssertEqual(r.gateClosedBy, "lie-in")
        }
        for r in results.suffix(2) {
            XCTAssertFalse(r.sleepInActive)
            XCTAssertTrue(r.boostActive)
            XCTAssertNil(r.state.lieInMs)
            XCTAssertFalse(r.tags.contains("lie-in"))
        }
    }

    func testAFailedReadStartsNoLieIn() throws {
        // the cycle before was before the window
        let morning = try run([
            (at(6, 55), counts(0, 100)),
            (at(7), Self.timeout)
        ], from: BoostEnvironmentState(), lastRead: nil, settings: lieInOnly)
        XCTAssertFalse(morning[0].sleepInActive)
        XCTAssertFalse(morning[1].sleepInActive)
        XCTAssertTrue(morning[1].boostActive)
        XCTAssertTrue(morning[1].tags.contains("last step read 5 min ago"))

        // a lie-in from before the grace is not the previous cycle's
        var stale = BoostEnvironmentState()
        stale.lieInMs = ms(at(7, 20))
        let r = try cycle(stale, at: at(8), Self.timeout, lastRead: at(7, 55), settings: lieInOnly)
        XCTAssertFalse(r.sleepInActive)
        XCTAssertTrue(r.boostActive)
    }

    func testAHeldLieInEndsAtTheWindowEnd() throws {
        // the window: 07:00 to 09:00
        let morning = try run([
            (at(8, 50), counts(0, 100)),
            (at(8, 55), Self.timeout),
            (at(9), Self.timeout)
        ], from: BoostEnvironmentState(), lastRead: nil, settings: lieInOnly)
        XCTAssertTrue(morning[1].sleepInActive)
        XCTAssertFalse(morning[1].boostActive)
        XCTAssertFalse(morning[2].sleepInActive)
        XCTAssertTrue(morning[2].boostActive)
        XCTAssertTrue(morning[2].tags.contains("last step read 10 min ago"))
    }

    // MARK: The lie-in after getting up

    /// Up at `wake`: a lie-in from then on is the woke one.
    private func woke(at wake: Date) -> BoostEnvironmentState {
        var env = BoostEnvironmentState()
        env.lastGenuineWakeMs = ms(wake)
        return env
    }

    /// Night mode on, outside its window: only the lie-in puts a cycle in its period.
    private var lieInWithNightMode: BoostSettings {
        var s = lieInOnly
        s.nightModeEnabled = true
        return s
    }

    func testAFailedReadKeepsAWokeLieInAndNightModesRule() throws {
        let settings = lieInWithNightMode
        // rising below the target plus night mode's offset, nothing on board
        var f = fixture(at: at(8, 10), counts(0, 100), lastRead: at(8, 10))
        f.glucose = [124, 117, 110, 103, 96, 90, 88, 86, 85, 85]
        f.iob = 0
        f.activity = 0
        f.lastBolusMinutesAgo = nil
        var start = BoostCycleState.initial
        start.environment = woke(at: at(8, 5))
        let measuredWoke = try BoostCycle.run(f.inputs, settings: settings, state: start)
        XCTAssertTrue(measuredWoke.decision.environmentTags.contains("lie-in (woke)"))
        XCTAssertTrue(measuredWoke.decision.boostActive)
        XCTAssertTrue(measuredWoke.decision.nightModeActive)

        f.clock = at(8, 15)
        f.steps = Self.timeout
        let held = try BoostCycle.run(f.inputs, settings: settings, state: measuredWoke.state)
        XCTAssertTrue(held.decision.environmentTags.contains("lie-in (woke)"))
        XCTAssertTrue(held.decision.environmentTags.contains("last step read 5 min ago"))
        XCTAssertTrue(held.decision.boostActive)
        XCTAssertNil(held.decision.gateClosedBy)
        XCTAssertTrue(held.decision.nightModeActive)
        XCTAssertEqual(held.decision.nightModePeriod, true)
        XCTAssertFalse(held.decision.microBolusAllowed)
        XCTAssertEqual(held.decision.units ?? 0, 0)
        XCTAssertEqual(held.state.environment.lieInMs, ms(at(8, 15)))
        let record = BoostDecisionRecord(date: at(8, 15), mode: .dosing, decision: held.decision, enacted: nil)
        XCTAssertTrue(BoostHourStrip.applies(.lieIn, record))

        // the same cycle with a read: the same decision, apart from the step tags
        var read = f
        read.steps = counts(0, 100)
        read.lastStepRead = at(8, 15)
        var measured = try BoostCycle.run(read.inputs, settings: settings, state: measuredWoke.state).decision
        let stepTag = { (tag: String) in tag.hasPrefix("steps ") || tag.hasPrefix("last step read") }
        XCTAssertEqual(measured.environmentTags.filter { !stepTag($0) }, held.decision.environmentTags.filter { !stepTag($0) })
        measured.environmentTags = held.decision.environmentTags
        measured.reason = held.decision.reason
        XCTAssertEqual(measured, held.decision)

        // without the hold, night mode's rule is off and the same cycle gives an SMB through the same open gate
        var noHold = measuredWoke.state
        noHold.environment.lieInMs = nil
        let dropped = try BoostCycle.run(f.inputs, settings: settings, state: noHold).decision
        XCTAssertFalse(dropped.environmentTags.contains { $0.hasPrefix("lie-in") })
        XCTAssertFalse(dropped.nightModeActive)
        XCTAssertTrue(dropped.microBolusAllowed)
        XCTAssertGreaterThan(dropped.units ?? 0, 0)
        XCTAssertTrue(dropped.boostActive)
        XCTAssertNil(dropped.gateClosedBy)
    }

    func testAWokeLieInIsHeldThirtyMinutesAfterTheLastFullRead() throws {
        var cycles: [(Date, BoostStepInput)] = [(at(8, 10), counts(0, 100))]
        for minute in stride(from: 15, through: 50, by: 5) {
            cycles.append((at(8, minute), Self.timeout))
        }
        let results = try run(cycles, from: woke(at: at(8, 5)), lastRead: nil, settings: lieInOnly)
        for r in results.prefix(7) {
            XCTAssertTrue(r.sleepInActive)
            XCTAssertTrue(r.tags.contains("lie-in (woke)"))
            XCTAssertTrue(r.boostActive)
            XCTAssertNil(r.gateClosedBy)
        }
        XCTAssertTrue(results[6].tags.contains("last step read 30 min ago"))
        for r in results.suffix(2) {
            XCTAssertFalse(r.sleepInActive)
            XCTAssertFalse(r.tags.contains { $0.hasPrefix("lie-in") })
            XCTAssertTrue(r.boostActive)
            XCTAssertNil(r.state.lieInMs)
        }
    }

    func testAHeldWokeLieInEndsAtTheWindowEnd() throws {
        // the window: 07:00 to 09:00
        let morning = try run([
            (at(8, 50), counts(0, 100)),
            (at(8, 55), Self.timeout),
            (at(9), Self.timeout)
        ], from: woke(at: at(8, 30)), lastRead: nil, settings: lieInOnly)
        XCTAssertTrue(morning[1].tags.contains("lie-in (woke)"))
        XCTAssertTrue(morning[1].boostActive)
        XCTAssertFalse(morning[2].sleepInActive)
        XCTAssertTrue(morning[2].boostActive)
        XCTAssertNil(morning[2].state.lieInMs)
        XCTAssertTrue(morning[2].tags.contains("last step read 10 min ago"))

        // nor does a failed read start one
        let fresh = try cycle(woke(at: at(8, 30)), at: at(8, 50), Self.timeout, lastRead: at(8, 45), settings: lieInOnly)
        XCTAssertFalse(fresh.sleepInActive)
    }

    func testTheLieInStateRoundTripsAndAnOldOneDecodes() throws {
        var env = asleep
        env.lieInMs = ms(at(8))
        let decoded = try JSONDecoder().decode(BoostEnvironmentState.self, from: JSONEncoder().encode(env))
        XCTAssertEqual(decoded, env)

        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(env)) as? [String: Any])
        XCTAssertNotNil(object.removeValue(forKey: "lieInMs"))
        let old = try JSONDecoder().decode(BoostEnvironmentState.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(old.lieInMs)
        XCTAssertEqual(old, asleep)
    }

    func testTheFirstCycleAfterALaunchWithoutAReadHasNoLieIn() throws {
        // no full read yet: the lie-in window is closed, as AAPS's before the pedometer first reports
        let failed = try cycle(asleep, at: at(7, 10), Self.timeout, lastRead: nil)
        XCTAssertEqual(failed.state.sleep.state, .awake)
        XCTAssertEqual(failed.state.lastBoundaryExitMs, ms(at(7, 10)))
        XCTAssertFalse(failed.tags.contains { $0.hasPrefix("last step read") })

        // this cycle's counts are a read
        XCTAssertEqual(try cycle(asleep, at: at(7, 10), counts(), lastRead: nil).state.sleep.state, .sleeping)

        // before night end the hold does not need steps
        XCTAssertEqual(try cycle(asleep, at: at(3), Self.timeout, lastRead: nil).state.sleep.state, .sleeping)
    }
}
