@testable import BoostCore
import XCTest

/// Reset auto-config values and Re-run auto-config (AAPS 6.3.4, 2983abbd2f, AutoConfigRerunTest).
final class AutoConfigRerunTests: XCTestCase {
    private typealias Apply = BoostV5AutoConfigApply
    private let day = 86_400_000.0

    /// Trio's factory defaults (Preferences.swift).
    private let defaults: [BoostAutoConfigKnob: Double] = [
        .aggression: 1.0, .hypoCaution: 1.0, .confirmedCapU: 2.5, .committedCapU: 0.5,
        .cumulativeSmbCap60Min: 10.0, .boostBolus: 2.5, .primerCapU: 0
    ]
    private let defaultSwitches: [BoostAutoConfigKnob: Bool] = [
        .fastCarbConfirm: true, .aggressiveEarlyConfirm: false, .velocityBudgetFloor: false, .primerTbrFallback: true
    ]

    private func suggestion(tbr70: Double, sev54: Double) throws -> BoostV5AutoConfig.Suggestion {
        try XCTUnwrap(BoostV5AutoConfig.compute(BoostV5AutoConfig.PriorDosing(
            daysWithData: 14, bgReadingCount: 3500, tddMedianU: 49.6,
            manualBolusesU: [4, 4, 5, 5, 5, 6, 6, 6, 6, 6], smbAmountsU: [0.5, 0.5, 0.5, 0.5, 0.5],
            tbrBelow70Pct: tbr70, timeBelow54Pct: sev54, meanGlucoseMgdl: 130, currentMaxBolusU: 10
        )))
    }

    private func plan(
        _ s: BoostV5AutoConfig.Suggestion, tbr70: Double, sev54: Double,
        _ values: [BoostAutoConfigKnob: Double] = [:], switches: [BoostAutoConfigKnob: Bool] = [:],
        userTuned: Set<BoostAutoConfigKnob> = [], lastWritten: [BoostAutoConfigKnob: Double] = [:]
    ) -> Apply.RerunPlan {
        let values = defaults.merging(values) { $1 }
        let switchesNow = defaultSwitches.merging(switches) { $1 }
        return Apply.planRerun(
            suggestion: s, tbrBelow70Pct: tbr70, timeBelow54Pct: sev54,
            current: { values[$0] ?? .nan }, defaults: { self.defaults[$0] ?? .nan },
            currentSwitch: { switchesNow[$0] ?? false }, defaultSwitch: { self.defaultSwitches[$0] ?? false },
            isUserTuned: { userTuned.contains($0) }, lastWritten: { lastWritten[$0] }
        )
    }

    func testResetPutsARaisedValueBackAndLeavesALoweredOne() {
        XCTAssertEqual(Apply.resetValue(.committedCapU, current: 1.85, defaultValue: 0.5), 0.5)
        XCTAssertEqual(Apply.resetValue(.committedCapU, current: 0.4, defaultValue: 0.5), 0.4)
        XCTAssertEqual(Apply.resetValue(.aggression, current: 1.6, defaultValue: 1.0), 1.0)
        XCTAssertEqual(Apply.resetValue(.aggression, current: 0.7, defaultValue: 1.0), 0.7)
        XCTAssertEqual(Apply.resetValue(.primerCapU, current: 0.75, defaultValue: 0), 0)
        // Hypo Caution gives more insulin when lower; at its minimum default a raise is kept.
        XCTAssertEqual(Apply.resetValue(.hypoCaution, current: 1.8, defaultValue: 1.0), 1.8)
        XCTAssertEqual(Apply.resetValue(.hypoCaution, current: 0.9, defaultValue: 1.0), 1.0)
    }

    func testResetTurnsOffASwitchOnItsMoreInsulinSideAndLeavesTheRest() {
        XCTAssertFalse(Apply.resetSwitch(.aggressiveEarlyConfirm, current: true, defaultValue: false))
        XCTAssertFalse(Apply.resetSwitch(.velocityBudgetFloor, current: true, defaultValue: false))
        // Default on, turned off by hand: less insulin, kept.
        XCTAssertFalse(Apply.resetSwitch(.fastCarbConfirm, current: false, defaultValue: true))
        // The primer's temp-basal route: off is the more-insulin side.
        XCTAssertTrue(Apply.resetSwitch(.primerTbrFallback, current: false, defaultValue: true))
        XCTAssertTrue(Apply.resetSwitch(.primerTbrFallback, current: true, defaultValue: true))
    }

    func testRerunIsAllowedAfterAResetWithNothingRaisedOrFiveDaysAfterTheLastRun() {
        let now = 100 * day
        func allowed(_ lastRun: Double, _ lastRerun: Double, _ lastReset: Double, _ nothingRaised: Bool) -> Bool {
            Apply.rerunAllowed(
                nowMs: now, lastRunMs: lastRun, lastRerunMs: lastRerun, lastResetMs: lastReset, nothingRaised: nothingRaised
            )
        }
        XCTAssertTrue(allowed(now - day, now - 50 * day, now - 1000, true))
        XCTAssertFalse(allowed(now - day, now - 50 * day, now - 1000, false))
        XCTAssertFalse(allowed(now - day, now - day, now - 2 * day, true)) // the reset was used by a re-run
        XCTAssertTrue(allowed(now - 5 * day, now - 50 * day, 0, false))
        XCTAssertFalse(allowed(now - 4 * day, now - 50 * day, 0, true))
        XCTAssertTrue(allowed(0, 0, 0, false)) // never ran
    }

    func testRerunSetsValuesAtTheirDefaultFromHistoryAndKeepsOthers() throws {
        let s = try suggestion(tbr70: 2.0, sev54: 0.2)
        let p = plan(s, tbr70: 2.0, sev54: 0.2, [.confirmedCapU: 1.6])
        XCTAssertEqual(p.values[.committedCapU], s.committedCapU)
        XCTAssertNotEqual(s.committedCapU, 0.5)
        XCTAssertEqual(p.values[.confirmedCapU], 1.6)
        XCTAssertEqual(p.written[.committedCapU], s.committedCapU)
        XCTAssertNil(p.written[.confirmedCapU])
        // A value lowered to an old factory default (1.0 was the confirmed cap's in June) is kept.
        XCTAssertEqual(plan(s, tbr70: 2.0, sev54: 0.2, [.confirmedCapU: 1.0]).values[.confirmedCapU], 1.0)
        // A cap at its default is set from history even where a slider once marked it as the person's.
        XCTAssertEqual(plan(s, tbr70: 2.0, sev54: 0.2, userTuned: [.committedCapU]).values[.committedCapU], s.committedCapU)
    }

    func testRerunSetsSwitchesAtTheirDefaultAndKeepsOthers() throws {
        // Well controlled, so the suggestion moves every switch off its default.
        let s = try suggestion(tbr70: 1.0, sev54: 0.1)
        XCTAssertTrue(s.aggressiveEarlyConfirm)
        XCTAssertTrue(s.velocityBudgetFloor)
        XCTAssertFalse(s.primerTbrFallback)
        let p = plan(s, tbr70: 1.0, sev54: 0.1, switches: [.velocityBudgetFloor: true, .fastCarbConfirm: false])
        XCTAssertEqual(p.switches[.aggressiveEarlyConfirm], true)
        XCTAssertEqual(p.switches[.primerTbrFallback], false)
        // Off their default: kept.
        XCTAssertEqual(p.switches[.fastCarbConfirm], false)
        let kept = plan(s, tbr70: 1.0, sev54: 0.1, switches: [.aggressiveEarlyConfirm: true, .primerTbrFallback: false])
        XCTAssertEqual(kept.switches[.aggressiveEarlyConfirm], true)
        XCTAssertEqual(kept.switches[.primerTbrFallback], false)
    }

    func testRerunWorksOutAgainACumulativeCapAutoConfigWroteAndKeepsOneThePersonSet() throws {
        let s = try suggestion(tbr70: 2.0, sev54: 0.2)
        let afterReset: [BoostAutoConfigKnob: Double] = [.cumulativeSmbCap60Min: 8.0]
        let owned = plan(s, tbr70: 2.0, sev54: 0.2, afterReset, lastWritten: [.cumulativeSmbCap60Min: 8.0])
        let expected = BoostV5AutoConfig.cumulativeCap60Min(
            confirmedCapU: try XCTUnwrap(owned.values[.confirmedCapU]), committedCapU: try XCTUnwrap(owned.values[.committedCapU])
        )
        XCTAssertNotEqual(expected, 8.0, accuracy: 1E-9)
        XCTAssertEqual(try XCTUnwrap(owned.values[.cumulativeSmbCap60Min]), expected, accuracy: 1E-9)
        let personal = plan(
            s, tbr70: 2.0, sev54: 0.2, afterReset, userTuned: [.cumulativeSmbCap60Min],
            lastWritten: [.cumulativeSmbCap60Min: 6.5]
        )
        XCTAssertEqual(personal.values[.cumulativeSmbCap60Min], 8.0)
    }

    func testUnderTheTbrGuardRerunLeavesACapAtItsDefault() throws {
        let s = try suggestion(tbr70: 2.0, sev54: 1.1) // severe lows over the guard line
        XCTAssertGreaterThan(s.committedCapU, 0.5)
        let p = plan(
            s,
            tbr70: 2.0,
            sev54: 1.1,
            [.committedCapU: Apply.resetValue(.committedCapU, current: 1.85, defaultValue: 0.5)]
        )
        XCTAssertEqual(p.values[.committedCapU], 0.5)
        XCTAssertTrue(p.heldByGuard.contains(.committedCapU))
    }

    func testUnderTheTbrGuardRerunDoesNotRaiseACumulativeCapAutoConfigWrote() throws {
        let s = try suggestion(tbr70: 2.0, sev54: 1.1)
        let p = plan(
            s, tbr70: 2.0, sev54: 1.1, [.cumulativeSmbCap60Min: 1.2], lastWritten: [.cumulativeSmbCap60Min: 1.2]
        )
        XCTAssertEqual(p.values[.cumulativeSmbCap60Min], 1.2)
        XCTAssertTrue(p.heldByGuard.contains(.cumulativeSmbCap60Min))
    }
}
