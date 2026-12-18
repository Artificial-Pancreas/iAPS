import BoostCore
@testable import BoostIAPS
import XCTest

final class BoostTrancheRecordTests: XCTestCase {
    private struct Step {
        var decision: BoostDecision
        var state: BoostCycleState
    }

    private enum Variant: CaseIterable {
        case plain
        case releaseCutByMaxBolus
        case releaseCutToZero
        case nowPartCutToZero
        /// The meal engine confirms again while the first hold is pending; the new split replaces it.
        case replacedHold
        /// As `replacedHold`, the SMB interval withholding the replacing cycle's part now.
        case replacedNowPartCutToZero
    }

    private func rising() -> BoostFixture {
        var f = BoostFixture()
        f.glucose = [250, 240, 230, 220, 210, 200, 190, 180, 170, 160]
        f.iob = 0
        f.activity = 0
        f.lastBolusMinutesAgo = nil
        f.bolusIncrement = 0.1
        return f
    }

    /// The hold is due for its test on this cycle.
    private func releaseDue(_ f: BoostFixture, _ state: BoostCycleState) -> Bool {
        guard let p = state.tranche.pending else { return false }
        return (Double(f.nowMs) - p.confirmMs) / 60000 >= BoostTrancheState.holdMinutes - ConfirmTranche.holdSlackMin
    }

    private func run(_ variant: Variant) throws -> [Step] {
        var settings = BoostSettings.enabledDefaults
        settings.v6ConfirmTranche = true
        var f = rising()
        var state = BoostCycleState.initial
        var steps: [Step] = []
        var confirmsAgain = false
        for _ in 0 ..< 7 {
            var g = f
            switch variant {
            case .plain: break
            case .releaseCutByMaxBolus: if releaseDue(g, state) { g.maxBolus = 0.5 }
            case .releaseCutToZero: if releaseDue(g, state) { g.lastBolusMinutesAgo = 1 }
            case .nowPartCutToZero:
                // too soon after a bolus up to and including the confirming cycle
                if !steps.contains(where: { $0.decision.tranche?.action == .held }) { g.lastBolusMinutesAgo = 1 }
            case .replacedHold: break
            case .replacedNowPartCutToZero: if confirmsAgain { g.lastBolusMinutesAgo = 1 }
            }
            let r = try BoostCycle.run(g.inputs, settings: settings, state: state)
            steps.append(Step(decision: r.decision, state: r.state))
            let before = state
            state = r.state
            confirmsAgain = false
            if variant == .replacedHold || variant == .replacedNowPartCutToZero, r.decision.tranche?.action == .held,
               steps.filter({ $0.decision.tranche?.action == .held }).count == 1
            {
                // back to the meal state before the confirm, so the next cycle confirms again with the hold pending
                state.v6.mealHypothesis = before.v6.mealHypothesis
                confirmsAgain = true
            }
            f.clock = f.clock.addingTimeInterval(300)
            // steeper once a hold is made, so the test releases it
            let rise = steps.contains { $0.decision.tranche?.action == .held } ? 30 : 10
            f.glucose = [f.glucose[0] + rise] + f.glucose.dropLast()
        }
        return steps
    }

    /// FNV-1a over everything a cycle doses from or carries on: the SMB, the temp, the limits, the loop reason and
    /// the next state (the in-memory hold included).
    private func fingerprint(_ steps: [Step]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for s in steps {
            let d = s.decision
            let text = "\(String(describing: d.units))|\(String(describing: d.rate))|\(String(describing: d.duration))|"
                + "\(d.limits)|\(d.reason)|\(String(decoding: try encoder.encode(s.state), as: UTF8.self))|"
                + "\(String(describing: s.state.tranche.pending))|\(s.state.tranche.heldU)"
            for byte in text.utf8 {
                hash ^= UInt64(byte)
                hash = hash &* 0x0000_0100_0000_01B3
            }
        }
        return String(hash, radix: 16)
    }

    /// The fingerprints and SMBs of these scenarios as the cycle gave them before the record stated what a tranche
    /// delivered and what a split replaced: those changes are record-only.
    func testTheDosingIsUnchanged() throws {
        let expected: [(Variant, String, [Double?])] = [
            (.plain, "b5f765679fb1d4dc", [1.1, 1.1, 1.2, 0.5, 1.8, 0.5, 0.5]),
            (.releaseCutByMaxBolus, "25bd0b2981f93bae", [1.1, 1.1, 1.2, 0.5, 0.5, 0.5, 0.5]),
            (.releaseCutToZero, "aec29f0880b53df4", [1.1, 1.1, 1.2, 0.5, 0, 0.5, 0.5]),
            (.nowPartCutToZero, "dd1bf0339e73ef02", [0, 0, 0, 0.5, 1.8, 0.5, 0.5]),
            (.replacedHold, "1cecf80128d61a8", [1.1, 1.1, 1.2, 1.2, 0.5, 1.8, 0.5]),
            (.replacedNowPartCutToZero, "3f4e3b363302a12c", [1.1, 1.1, 1.2, 0, 0.5, 1.8, 0.5])
        ]
        for (variant, fp, units) in expected {
            let steps = try run(variant)
            XCTAssertEqual(try fingerprint(steps), fp, "\(variant)")
            XCTAssertEqual(steps.map { $0.decision.units.map { BoostDecisionRecord.round($0, 3) } }, units, "\(variant)")
            XCTAssertTrue(steps.allSatisfy { $0.decision.rate == 3 && $0.decision.duration == 30 }, "\(variant)")
        }
    }

    // MARK: The record

    private func records(_ steps: [Step]) -> [BoostDecisionRecord] {
        steps.enumerated().map { i, s in
            BoostDecisionRecord(
                date: BoostFixture.noon.addingTimeInterval(Double(i) * 300), mode: .dosing, decision: s.decision, enacted: nil
            )
        }
    }

    private func mealEvent(_ records: [BoostDecisionRecord]) -> BoostEvent? {
        BoostEvents.derive(records).first { $0.kind == .mealConfirmed || $0.kind == .mealDetected }
    }

    func testAReleaseGivenInFull() throws {
        let r = records(try run(.plain))
        XCTAssertEqual(r[2].tranche, "held 1.3 U")
        XCTAssertEqual(r[2].trancheHeld, 1.3)
        XCTAssertNil(r[2].trancheReleased)
        XCTAssertEqual(r[3].tranche, "holding 1.3 U")
        XCTAssertNil(r[3].trancheHeld)
        XCTAssertEqual(r[4].tranche, "released 1.3 U")
        XCTAssertEqual(r[4].trancheReleased, 1.3)
        XCTAssertNil(r[4].trancheHeld)
        XCTAssertEqual(mealEvent(r)?.title, "Meal confirmed · 1.2 U")
        XCTAssertEqual(mealEvent(r)?.detail, "1.3 U held (tranche), released 10 min later")
    }

    /// Max bolus 0.5 U on the release cycle: the release's 1.3 U and the cycle's own 0.5 U became a 0.5 U SMB.
    func testAReleaseALimitCutStatesThePartGiven() throws {
        let steps = try run(.releaseCutByMaxBolus)
        XCTAssertEqual(steps[4].decision.tranche?.shortText, "released 0.5 U of 1.3 U (limited)")
        XCTAssertTrue(steps[4].decision.summary.contains("tranche released 0.5 U of 1.3 U (limited)"))
        let r = records(steps)
        XCTAssertEqual(r[4].limits, ["max bolus"])
        XCTAssertEqual(r[4].tranche, "released 0.5 U of 1.3 U (limited)")
        XCTAssertEqual(r[4].trancheReleased, 0.5)
        XCTAssertEqual(mealEvent(r)?.detail, "1.3 U held (tranche), 0.5 U released 10 min later")
    }

    /// The SMB interval withheld the release cycle's SMB: the hold is spent and none of it given.
    func testAReleaseALimitWithheldIsNotReleased() throws {
        let r = records(try run(.releaseCutToZero))
        XCTAssertEqual(r[4].boost?.units, 0)
        XCTAssertEqual(r[4].tranche, "released 0 U of 1.3 U (limited)")
        XCTAssertEqual(r[4].trancheReleased, 0)
        XCTAssertEqual(mealEvent(r)?.detail, "1.3 U held (tranche), not released")
    }

    /// The SMB interval withheld the confirming cycle's part now: no "held" claim, the hold that stands is recorded
    /// and its release follows it.
    func testAPartNowALimitWithheldIsNotCalledHeld() throws {
        let r = records(try run(.nowPartCutToZero))
        XCTAssertEqual(r[2].boost?.units, 0)
        XCTAssertEqual(r[2].limits, ["smb interval"])
        XCTAssertEqual(r[2].tranche, "holding 1.3 U (none given now)")
        XCTAssertEqual(r[2].trancheHeld, 1.3)
        XCTAssertEqual(r[4].tranche, "released 1.3 U")
        XCTAssertEqual(r[4].trancheReleased, 1.3)
        // the meal engine's first SMB in the look-ahead is the dose
        XCTAssertEqual(mealEvent(r)?.title, "Meal confirmed · 0.5 U")
        XCTAssertEqual(mealEvent(r)?.detail, "1.3 U held (tranche), released 10 min later")
        let confirmOnly = Array(r.prefix(3))
        XCTAssertEqual(mealEvent(confirmOnly)?.detail, "no dose: SMB interval; 1.3 U held (tranche)")
    }

    /// The meal engine confirmed again with the first hold pending: the new split replaced it, and that hold is never
    /// given.
    func testAReplacedHoldIsRecordedAndShown() throws {
        let steps = try run(.replacedHold)
        XCTAssertEqual(steps[3].decision.v6State, .confirmed)
        XCTAssertEqual(steps[3].decision.tranche?.replacedU ?? 0, 1.3, accuracy: 1E-9)
        XCTAssertTrue(steps[3].decision.summary.contains("tranche held 1.3 U, replaces 1.3 U held earlier"))
        let r = records(steps)
        XCTAssertEqual(r[2].tranche, "held 1.3 U")
        XCTAssertNil(r[2].trancheReplaced)
        XCTAssertEqual(r[3].tranche, "held 1.3 U, replaces 1.3 U held earlier")
        XCTAssertEqual(r[3].trancheHeld, 1.3)
        XCTAssertEqual(r[3].trancheReplaced, 1.3)
        XCTAssertNil(r[4].trancheReplaced)
        XCTAssertEqual(r[5].tranche, "released 1.3 U")
        XCTAssertEqual(mealEvent(r)?.title, "Meal confirmed · 1.2 U")
        XCTAssertEqual(
            mealEvent(r)?.detail, "1.3 U held (tranche), replaced 5 min later; 1.3 U held (tranche), released 15 min later"
        )
    }

    /// The SMB interval withheld the replacing cycle's part now: its hold still stands and is followed to its release.
    func testAReplacingCycleWithItsPartNowWithheld() throws {
        let r = records(try run(.replacedNowPartCutToZero))
        XCTAssertEqual(r[3].boost?.units, 0)
        XCTAssertEqual(r[3].limits, ["smb interval"])
        XCTAssertEqual(r[3].tranche, "holding 1.3 U (none given now), replaces 1.3 U held earlier")
        XCTAssertEqual(r[3].trancheHeld, 1.3)
        XCTAssertEqual(r[3].trancheReplaced, 1.3)
        XCTAssertEqual(r[5].trancheReleased, 1.3)
        XCTAssertEqual(mealEvent(r)?.title, "Meal confirmed · 1.2 U")
        XCTAssertEqual(
            mealEvent(r)?.detail, "1.3 U held (tranche), replaced 5 min later; 1.3 U held (tranche), released 15 min later"
        )
    }

    /// Without the replaced units (a record from before they were kept), the events infer as before.
    func testAReplacedHoldInAnOldRecord() throws {
        for variant in [Variant.replacedHold, .replacedNowPartCutToZero] {
            let old = records(try run(variant)).map { r -> BoostDecisionRecord in
                var r = r
                r.trancheReplaced = nil
                return r
            }
            XCTAssertEqual(mealEvent(old)?.detail, "1.3 U held (tranche), not released", "\(variant)")
        }
    }

    func testTheOutcomeTextFromTheFinalSMB() {
        func outcome(_ action: BoostTrancheOutcome.Action, before: Double, after: Double, held: Double, note: String = "")
            -> BoostTrancheOutcome
        {
            BoostTrancheOutcome(
                action: action, before: before, after: after, heldU: held, droppedU: 0, probability: nil, note: note,
                mealState: action == .held ? .confirmed : .committed
            )
        }
        var held = outcome(.held, before: 1.5, after: 0.7, held: 0.8)
        XCTAssertEqual(held.shortText, "held 0.8 U") // before the cycle sets the final SMB
        held.finalUnits = 0.4
        XCTAssertEqual(held.shortText, "held 0.8 U") // part of the part now given
        held.finalUnits = 0
        XCTAssertEqual(held.shortText, "holding 0.8 U (none given now)")
        var whole = outcome(.held, before: 0.1, after: 0, held: 0.1)
        whole.finalUnits = 0
        XCTAssertEqual(whole.shortText, "held 0.1 U") // all of it held: nothing a limit withheld
        held.replacedU = 0.6
        XCTAssertEqual(held.shortText, "holding 0.8 U (none given now), replaces 0.6 U held earlier")
        held.finalUnits = 0.7
        XCTAssertEqual(held.shortText, "held 0.8 U, replaces 0.6 U held earlier")

        var clamped = outcome(.released, before: 0.2, after: 0.5, held: 0, note: "clamped:1->0.3")
        clamped.finalUnits = 0.5
        XCTAssertEqual(clamped.shortText, "released 0.3 U (clamped)")
        clamped.finalUnits = 0.2
        XCTAssertEqual(clamped.shortText, "released 0.2 U of 0.3 U (clamped, limited)")
        XCTAssertEqual(clamped.deliveredReleaseU ?? -1, 0.2, accuracy: 1E-12)
        XCTAssertNil(held.deliveredReleaseU)
    }

    // MARK: Old records

    /// Records written before `th` and `tl` decode as before, and their events come from the notes.
    func testOldRecordsDecodeAndDeriveEvents() throws {
        func line(_ minutes: Int, _ body: String) -> String {
            #"{"t":\#(1_781_524_800 + minutes * 60),"m":"d","ti":"ENHANCED_OREF1","v1":0,"rs":"x",\#(body)}"#
        }
        let lines = [
            line(0, #""b":{"u":0},"vs":"IDLE""#),
            line(5, #""b":{"u":0},"vs":"IDLE""#),
            line(10, #""b":{"u":0.7},"vs":"CONFIRMED","vx":true,"tr":"held 0.8 U""#),
            line(15, #""b":{"u":0},"vs":"COMMITTED","vx":true,"tr":"holding 0.8 U""#)
        ]
        let decoder = JSONDecoder()
        let old = try lines.map { try decoder.decode(BoostDecisionRecord.self, from: Data($0.utf8)) }
        XCTAssertNil(old[2].trancheHeld)
        XCTAssertNil(old[2].trancheReleased)
        XCTAssertNil(old[2].trancheReplaced)
        XCTAssertEqual(old[2].tranche, "held 0.8 U")
        XCTAssertEqual(mealEvent(old)?.title, "Meal confirmed · 0.7 U")
        XCTAssertEqual(mealEvent(old)?.detail, "0.8 U held (tranche)")

        let full = try decoder.decode(
            BoostDecisionRecord.self,
            from: Data(line(20, #""b":{"u":0.9},"vs":"COMMITTED","vx":true,"tr":"released 0.8 U""#).utf8)
        )
        XCTAssertEqual(mealEvent(old + [full])?.detail, "0.8 U held (tranche), released 10 min later")
        // a release a limit cut: the note quotes it before the limits, so the part given is not told
        let cut = try decoder.decode(
            BoostDecisionRecord.self,
            from: Data(line(20, #""b":{"u":0.5},"vs":"COMMITTED","vx":true,"li":["max IOB"],"tr":"released 0.8 U""#).utf8)
        )
        XCTAssertEqual(BoostEvents.trancheRelease(cut), .untold)
        XCTAssertEqual(mealEvent(old + [cut])?.detail, "0.8 U held (tranche)")
        let withheld = try decoder.decode(
            BoostDecisionRecord.self, from: Data(line(20, #""b":{"u":0},"vs":"COMMITTED","vx":true,"tr":"withheld""#).utf8)
        )
        XCTAssertEqual(mealEvent(old + [withheld])?.detail, "0.8 U held (tranche), not released")
    }

    /// The new figures go out under their short keys and come back.
    func testTheFiguresRoundTrip() throws {
        let r = records(try run(.releaseCutByMaxBolus))
        let data = try JSONEncoder().encode(r[4])
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["tl"] as? Double, 0.5)
        XCTAssertNil(object["th"])
        XCTAssertEqual(try JSONDecoder().decode(BoostDecisionRecord.self, from: data), r[4])
        let held = try JSONEncoder().encode(r[2])
        let heldObject = try XCTUnwrap(JSONSerialization.jsonObject(with: held) as? [String: Any])
        XCTAssertEqual(heldObject["th"] as? Double, 1.3)
        XCTAssertNil(heldObject["tp"])

        let replacing = records(try run(.replacedHold))[3]
        let replacingData = try JSONEncoder().encode(replacing)
        let replacingObject = try XCTUnwrap(JSONSerialization.jsonObject(with: replacingData) as? [String: Any])
        XCTAssertEqual(replacingObject["tp"] as? Double, 1.3)
        XCTAssertEqual(replacingObject["th"] as? Double, 1.3)
        XCTAssertEqual(try JSONDecoder().decode(BoostDecisionRecord.self, from: replacingData), replacing)
    }
}
