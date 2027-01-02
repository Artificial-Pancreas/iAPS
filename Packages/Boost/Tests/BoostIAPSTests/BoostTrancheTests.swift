import BoostCore
@testable import BoostIAPS
import XCTest

final class BoostTrancheTests: XCTestCase {
    private let minute = 60000.0

    // MARK: The state against BoostCore's controller

    /// Random confirms and bounded cycles drive both; every result and the hold must agree.
    func testTheStateMatchesBoostCoresController() {
        var rng = SystemRandomNumberGenerator()
        for _ in 0 ..< 200 {
            let fraction = Double.random(in: 0.3 ... 1, using: &rng)
            let threshold = Double.random(in: 0.2 ... 0.8, using: &rng)
            let core = ConfirmTranche(immediateFraction: fraction, releaseThreshold: threshold)
            var ours = BoostTrancheState()
            var now = 0.0
            var bg = 120.0
            for _ in 0 ..< 40 {
                now += Double([1, 2.5, 5, 5, 5, 7.5, 12].randomElement(using: &rng)!) * minute
                bg = max(40, bg + Double.random(in: -12 ... 18, using: &rng))
                if Double.random(in: 0 ... 1, using: &rng) < 0.25 {
                    let dose = [0, 0.4, 1.2, 2.5].randomElement(using: &rng)!
                    XCTAssertEqual(
                        ours.onConfirm(nowMs: now, bg: bg, sizedDose: dose, fraction: fraction, increment: 0),
                        core.onConfirm(nowMs: now, bg: bg, sizedDose: dose)
                    )
                } else {
                    let bounds = ConfirmTranche.ReleaseBounds(
                        inMealState: Double.random(in: 0 ... 1, using: &rng) < 0.85,
                        hardGateFired: Double.random(in: 0 ... 1, using: &rng) < 0.05,
                        postRescueWindow: Double.random(in: 0 ... 1, using: &rng) < 0.05,
                        ceilingU: Double.random(in: -0.5 ... 2, using: &rng)
                    )
                    let reading: Double? = Double.random(in: 0 ... 1, using: &rng) < 0.05 ? nil : bg
                    XCTAssertEqual(ours.probeProbability(bg: reading), core.probeProbability(bg: reading))
                    let a = ours.onCycleBounded(nowMs: now, bg: reading, threshold: threshold, bounds: bounds)
                    let b = core.onCycleBounded(nowMs: now, bg: reading, bounds: bounds)
                    XCTAssertEqual(a.units, b.units)
                    XCTAssertEqual(a.note.isEmpty, b.note.isEmpty)
                }
                XCTAssertEqual(ours.heldU, core.heldU)
            }
        }
    }

    // MARK: At the seam

    private func seam(
        _ state: inout BoostTrancheState,
        _ meal: MealHypothesis,
        at minutes: Double,
        bg: Double,
        before: Double = 0,
        hardGate: Bool = false,
        postRescue: Bool = false,
        iob: Double = 1,
        increment: Double = 0.1
    ) -> BoostTrancheOutcome {
        BoostTrancheSeam.apply(
            &state, mealState: meal, hardGateFired: hardGate, postRescueWindow: postRescue, nowMs: minutes * minute,
            bg: bg, before: before, fraction: 0.5, threshold: 0.48, maxIobU: 4, iobU: iob, confirmedCapU: 2.5,
            increment: increment
        )
    }

    func testAConfirmHoldsTheRestAndARisingCycleReleasesIt() {
        var s = BoostTrancheState()
        let held = seam(&s, .confirmed, at: 0, bg: 120, before: 1.2)
        XCTAssertEqual(held.action, .held)
        XCTAssertEqual(held.after, 0.6, accuracy: 1E-12)
        XCTAssertEqual(held.heldU, 0.6, accuracy: 1E-12)
        XCTAssertEqual(held.shortText, "held 0.6 U")
        XCTAssertTrue(held.reasonText.hasPrefix("tranche=1.2,0.6,0.6,"))
        XCTAssertTrue(held.reasonText.hasSuffix(",CONFIRMED; "))

        // too early: waiting
        let early = seam(&s, .committed, at: 5, bg: 150)
        XCTAssertEqual(early.action, .waiting)
        XCTAssertEqual(early.after, 0)

        // 10 minutes on, still rising fast
        let p = BoostTrancheState.releaseProbability(bgAtConfirm: 120, riseSince: 60, maxRiseSince: 60, slopeNow: 30, bgNow: 180)
        XCTAssertGreaterThan(p, 0.48)
        let released = seam(&s, .committed, at: 10, bg: 180, before: 0.3)
        XCTAssertEqual(released.action, .released)
        XCTAssertEqual(released.after, 0.9, accuracy: 1E-12)
        XCTAssertEqual(released.heldU, 0)
        XCTAssertEqual(released.shortText, "released 0.6 U")
        XCTAssertTrue(released.note.isEmpty)
    }

    func testAFlatCycleWithholdsItOnce() {
        var s = BoostTrancheState()
        _ = seam(&s, .confirmed, at: 0, bg: 120, before: 1)
        XCTAssertLessThan(
            BoostTrancheState.releaseProbability(bgAtConfirm: 120, riseSince: 0, maxRiseSince: 0, slopeNow: 0, bgNow: 120),
            0.48
        )
        let withheld = seam(&s, .committed, at: 10, bg: 120)
        XCTAssertEqual(withheld.action, .withheld)
        XCTAssertEqual(withheld.after, 0)
        XCTAssertEqual(s.heldU, 0)
        XCTAssertEqual(seam(&s, .committed, at: 15, bg: 200).after, 0) // decided once
    }

    func testAReleaseIsHeldToTheCeiling() {
        var s = BoostTrancheState()
        _ = seam(&s, .confirmed, at: 0, bg: 120, before: 2)
        // max IOB 4 − IOB 3.5 − this cycle's 0.2
        let r = seam(&s, .committed, at: 10, bg: 180, before: 0.2, iob: 3.5)
        XCTAssertEqual(r.action, .released)
        XCTAssertEqual(r.after, 0.5, accuracy: 1E-9)
        XCTAssertEqual(r.note, "clamped:1->0.3")
        XCTAssertEqual(r.shortText, "released 0.3 U (clamped)")
    }

    func testTheHoldIsDroppedOutsideCommittedAfterAHardGateAndAfterARescue() {
        for (meal, hardGate, postRescue, why) in [
            (MealHypothesis.recovering, false, false, "state"),
            (.observing, false, false, "state"),
            (.committed, true, false, "hard-gate"),
            (.committed, false, true, "post-rescue")
        ] {
            var s = BoostTrancheState()
            _ = seam(&s, .confirmed, at: 0, bg: 120, before: 1)
            let r = seam(&s, meal, at: 10, bg: 200, hardGate: hardGate, postRescue: postRescue)
            XCTAssertEqual(r.action, .dropped)
            XCTAssertEqual(r.note, "dropped:\(why),0.5")
            XCTAssertEqual(r.droppedU, 0.5)
            XCTAssertEqual(r.shortText, "dropped 0.5 U (\(why))")
            XCTAssertTrue(r.reasonText.hasSuffix("trancheGate=dropped:\(why),0.5; "))
            XCTAssertEqual(s.heldU, 0)
        }
    }

    func testACycleTheSeamSkipsDropsTheHold() {
        var s = BoostTrancheState()
        XCTAssertNil(BoostTrancheSeam.dropIfSkipped(&s))
        _ = seam(&s, .confirmed, at: 0, bg: 120, before: 1)
        let r = BoostTrancheSeam.dropIfSkipped(&s)
        XCTAssertEqual(r?.note, "dropped:seam-skipped,0.5")
        XCTAssertEqual(r?.shortText, "dropped 0.5 U (seam-skipped)")
        XCTAssertEqual(r?.reasonText, "trancheGate=dropped:seam-skipped,0.5; ")
        XCTAssertEqual(s.heldU, 0)
    }

    // MARK: Whole increments

    /// 1.5 U at 0.1 U: 0.7 now and 0.8 held, not 0.75 + 0.75 floored to 0.7 + 0.7 at the pump.
    func testAConfirmSplitsInWholeIncrementsAndTheHeldPartCarriesTheRest() {
        var s = BoostTrancheState()
        let held = seam(&s, .confirmed, at: 0, bg: 120, before: 1.5)
        XCTAssertEqual(held.action, .held)
        XCTAssertEqual(held.after, 0.7, accuracy: 1E-12)
        XCTAssertEqual(held.heldU, 0.8, accuracy: 1E-12)
        XCTAssertEqual(held.after + held.heldU, 1.5, accuracy: 1E-12)
        // the final floor leaves the part now as it is
        XCTAssertEqual(BoostCycle.floorToIncrement(held.after, 0.1), held.after, accuracy: 1E-12)
        XCTAssertTrue(held.reasonText.hasPrefix("tranche=1.5,0.7,0.8,"), held.reasonText)
        XCTAssertEqual(held.shortText, "held 0.8 U")
    }

    func testAConfirmSplitsInWholeIncrementsOfAFractionOfAUnit() {
        var s = BoostTrancheState()
        // 1.15 U at 0.05 U is 23 increments: 11 now, 12 held
        XCTAssertEqual(s.onConfirm(nowMs: 0, bg: 120, sizedDose: 1.15, fraction: 0.5, increment: 0.05), 0.55, accuracy: 1E-12)
        XCTAssertEqual(s.heldU, 0.6, accuracy: 1E-12)
        // 1.5 U halves exactly at 0.05 U
        XCTAssertEqual(s.onConfirm(nowMs: 0, bg: 120, sizedDose: 1.5, fraction: 0.5, increment: 0.05), 0.75, accuracy: 1E-12)
        XCTAssertEqual(s.heldU, 0.75, accuracy: 1E-12)
        // 0.3 of 1.0 U at 0.05 U: 6 of 20 increments now, 14 held
        XCTAssertEqual(s.onConfirm(nowMs: 0, bg: 120, sizedDose: 1, fraction: 0.3, increment: 0.05), 0.3, accuracy: 1E-12)
        XCTAssertEqual(s.heldU, 0.7, accuracy: 1E-12)
        // a dose off the increment: its floor is split, the rest is not held
        XCTAssertEqual(s.onConfirm(nowMs: 0, bg: 120, sizedDose: 1.17, fraction: 0.5, increment: 0.05), 0.55, accuracy: 1E-12)
        XCTAssertEqual(s.heldU, 0.6, accuracy: 1E-12)
        // one increment: nothing now, the increment held
        XCTAssertEqual(s.onConfirm(nowMs: 0, bg: 120, sizedDose: 0.1, fraction: 0.5, increment: 0.1), 0, accuracy: 1E-12)
        XCTAssertEqual(s.heldU, 0.1, accuracy: 1E-12)
        // 0 splits exactly, as AAPS does
        XCTAssertEqual(s.onConfirm(nowMs: 0, bg: 120, sizedDose: 1.5, fraction: 0.5, increment: 0), 0.75, accuracy: 1E-12)
        XCTAssertEqual(s.heldU, 0.75, accuracy: 1E-12)
    }

    /// The held 0.8 U released after the wait comes whole: 0.7 + 0.8 = 1.5 U over the two cycles.
    func testTheReleaseAfterTheWaitGivesTheHeldPartWhole() {
        for before in [0.0, 0.3] {
            var s = BoostTrancheState()
            let held = seam(&s, .confirmed, at: 0, bg: 120, before: 1.5)
            XCTAssertEqual(seam(&s, .committed, at: 5, bg: 150, before: before).action, .waiting)
            let released = seam(&s, .committed, at: 10, bg: 180, before: before)
            XCTAssertEqual(released.action, .released)
            XCTAssertEqual(released.after, before + 0.8, accuracy: 1E-12)
            XCTAssertEqual(BoostCycle.floorToIncrement(released.after, 0.1), released.after, accuracy: 1E-12)
            XCTAssertEqual(held.after + released.after - before, 1.5, accuracy: 1E-12)
            XCTAssertEqual(released.shortText, "released 0.8 U")
        }
    }

    /// A release clamped to the ceiling is floored to the increment: never above the ceiling.
    func testAClampedReleaseIsFlooredToTheIncrement() {
        var s = BoostTrancheState()
        _ = seam(&s, .confirmed, at: 0, bg: 120, before: 2)
        // max IOB 4 − IOB 3.45 − this cycle's 0.2 = 0.35, given as 0.3
        let r = seam(&s, .committed, at: 10, bg: 180, before: 0.2, iob: 3.45)
        XCTAssertEqual(r.action, .released)
        XCTAssertEqual(r.after, 0.5, accuracy: 1E-9)
        XCTAssertEqual(r.note, "clamped:1->0.35")
        XCTAssertEqual(r.shortText, "released 0.3 U (clamped)")
        // a ceiling under one increment releases nothing, and says so
        var t = BoostTrancheState()
        _ = seam(&t, .confirmed, at: 0, bg: 120, before: 2)
        let none = seam(&t, .committed, at: 10, bg: 180, before: 0.2, iob: 3.75)
        XCTAssertEqual(none.action, .released)
        XCTAssertEqual(none.after, 0.2, accuracy: 1E-12)
        XCTAssertEqual(none.note, "clamped:1->0.05")
        XCTAssertEqual(none.shortText, "released 0 U (clamped)")
    }

    func testANewConfirmReplacesAHoldAndANoDoseConfirmKeepsIt() {
        var s = BoostTrancheState()
        _ = seam(&s, .confirmed, at: 0, bg: 120, before: 1)
        // AAPS: a confirm sized 0 leaves the older hold
        let none = seam(&s, .confirmed, at: 5, bg: 130, before: 0)
        XCTAssertEqual(none.after, 0)
        XCTAssertEqual(s.heldU, 0.5)
        _ = seam(&s, .confirmed, at: 6, bg: 130, before: 2)
        XCTAssertEqual(s.heldU, 1)
        XCTAssertEqual(s.pending?.confirmMs, 6 * minute)
    }

    func testTheHoldIsNotPersisted() throws {
        var state = BoostCycleState.initial
        _ = BoostTrancheSeam.apply(
            &state.tranche, mealState: .confirmed, hardGateFired: false, postRescueWindow: false, nowMs: 0, bg: 120,
            before: 1, fraction: 0.5, threshold: 0.48, maxIobU: 4, iobU: 0, confirmedCapU: 2.5, increment: 0.1
        )
        XCTAssertEqual(state.tranche.heldU, 0.5)
        let data = try JSONEncoder().encode(state)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("tranche"))
        XCTAssertEqual(try JSONDecoder().decode(BoostCycleState.self, from: data).tranche, BoostTrancheState())
    }

    // MARK: In the cycle

    private func rising() -> BoostFixture {
        var f = BoostFixture()
        f.glucose = [250, 240, 230, 220, 210, 200, 190, 180, 170, 160]
        f.iob = 0
        f.activity = 0
        f.lastBolusMinutesAgo = nil
        return f
    }

    /// Cycles 5 minutes apart on a steady rise: the first confirm is held, and a cycle that does not run the tranche
    /// drops the hold; nothing changes with the tranche off.
    func testTheCycleHoldsOnAConfirm() throws {
        var settings = BoostSettings()
        settings.enabled = true
        settings.v6ConfirmTranche = true
        var f = rising()
        var state = BoostCycleState.initial
        var offState = BoostCycleState.initial
        var heldOnce = false
        for _ in 0 ..< 12 {
            let off = try BoostCycle.run(f.inputs, settings: BoostSettings.enabledDefaults, state: offState)
            let on = try BoostCycle.run(f.inputs, settings: settings, state: state)
            if let t = on.decision.tranche, t.action == .held {
                heldOnce = true
                // half, floored to the fixture's 0.05 U increment; the rest held
                XCTAssertEqual(t.after, BoostCycle.floorToIncrement(t.before * 0.5, 0.05), accuracy: 1E-9)
                XCTAssertEqual(t.after + t.heldU, t.before, accuracy: 1E-9)
                XCTAssertTrue(on.decision.reason.contains("tranche="))
                XCTAssertEqual(on.decision.units ?? 0, t.after, accuracy: 1E-9)
                XCTAssertGreaterThan(off.decision.units ?? 0, on.decision.units ?? 0)
                // the tranche switched off next cycle: the hold is dropped
                var next = f
                next.clock = f.clock.addingTimeInterval(300)
                let dropped = try BoostCycle.run(next.inputs, settings: BoostSettings.enabledDefaults, state: on.state)
                XCTAssertEqual(dropped.decision.tranche?.action, .dropped)
                XCTAssertTrue(dropped.decision.reason.contains("trancheGate=dropped:seam-skipped,"))
                XCTAssertEqual(dropped.state.tranche.heldU, 0)
            }
            XCTAssertNil(off.decision.tranche)
            state = on.state
            offState = off.state
            f.clock = f.clock.addingTimeInterval(300)
            f.glucose = [f.glucose[0] + 10] + f.glucose.dropLast()
        }
        XCTAssertTrue(heldOnce, "no confirm in the fixture")
    }

    /// At a 0.1 U increment the fixture's confirm sizes 2.5 U: 1.2 U now (the SMB the reason quotes and the pump
    /// is given) and 1.3 U held, where the exact split gave 1.25 U, quoted as such and floored to 1.2 U.
    func testTheCycleSplitsInWholeIncrementsAndQuotesTheSMBGiven() throws {
        var settings = BoostSettings.enabledDefaults
        settings.v6ConfirmTranche = true
        var f = rising()
        f.bolusIncrement = 0.1
        var state = BoostCycleState.initial
        var held: BoostDecision?
        for _ in 0 ..< 6 {
            let run = try BoostCycle.run(f.inputs, settings: settings, state: state)
            let d = run.decision
            if d.v6Drove {
                XCTAssertTrue(d.reason.contains("V6-ACTIVE drove SMB \(BoostCycle.fmt(d.units ?? 0))U "), d.reason)
            }
            if d.tranche?.action == .held { held = d }
            state = run.state
            f.clock = f.clock.addingTimeInterval(300)
            f.glucose = [f.glucose[0] + 10] + f.glucose.dropLast()
        }
        let d = try XCTUnwrap(held, "no confirm in the fixture")
        XCTAssertEqual(d.units ?? 0, 1.2, accuracy: 1E-9)
        XCTAssertEqual(d.tranche?.heldU ?? 0, 1.3, accuracy: 1E-9)
        XCTAssertTrue(d.reason.contains("tranche=2.5,1.2,1.3,"), d.reason)
        XCTAssertTrue(d.reason.hasSuffix("V6-ACTIVE drove SMB 1.2U (base would=1.2U, state=CONFIRMED); "), d.reason)
    }
}

extension BoostSettings {
    static var enabledDefaults: BoostSettings {
        var s = BoostSettings()
        s.enabled = true
        return s
    }
}
