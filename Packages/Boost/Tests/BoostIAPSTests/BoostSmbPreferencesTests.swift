@testable import BoostCore
@testable import BoostIAPS
import OrefModels
import XCTest

/// iAPS has no SMB master switch; any enable-SMB preference stands for AAPS's.
final class BoostSmbPreferencesTests: XCTestCase {
    private func rising(_ f: inout BoostFixture) {
        f.glucose = [250, 240, 230, 220, 210, 200, 190, 180, 170, 160]
        f.iob = 0
        f.activity = 0
        f.lastBolusMinutesAgo = nil
    }

    private func allOff(_ f: inout BoostFixture) {
        f.smbWithCOB = false
        f.smbWithTemptarget = false
        f.smbAlways = false
        f.smbAfterCarbs = false
    }

    private func state(_ meal: MealHypothesis, nowMs: Double) -> BoostCycleState {
        BoostCycleState(v6: V5PersistedState(mealHypothesis: MealHypothesisState(
            state: meal, ageCycles: 3, committedInSession: meal == .committed,
            lastAgeMs: nowMs - 300_000, lastCommitMs: meal == .committed ? nowMs - 300_000 : 0
        )))
    }

    func testAMealStateDosesWithAnySmbPreferenceOn() throws {
        var f = BoostFixture()
        rising(&f)
        // only with COB, and no COB: V1's own condition does not hold
        allOff(&f)
        f.smbWithCOB = true
        let d = try BoostCycle.run(f.inputs, settings: BoostSettings(), state: state(.committed, nowMs: Double(f.nowMs))).decision
        XCTAssertTrue(d.microBolusAllowed)
        XCTAssertFalse(d.smbPreferencesOff)
        XCTAssertEqual(d.v1Units ?? 0, 0)
        XCTAssertEqual(d.v6State, .committed)
        XCTAssertTrue(d.v6Drove)
        XCTAssertGreaterThan(d.units ?? 0, 0)
        XCTAssertFalse(d.reason.contains(BoostDecision.smbPreferencesOffTag))
    }

    func testAllSmbPreferencesOffMeansNoSmb() throws {
        var f = BoostFixture()
        rising(&f)
        allOff(&f)
        let d = try BoostCycle.run(f.inputs, settings: BoostSettings(), state: state(.committed, nowMs: Double(f.nowMs))).decision
        XCTAssertFalse(d.microBolusAllowed)
        XCTAssertTrue(d.smbPreferencesOff)
        XCTAssertEqual(d.units ?? 0, 0)
        XCTAssertEqual(d.v1Units ?? 0, 0)
        XCTAssertFalse(d.v6Drove)
        XCTAssertTrue(d.reason.contains(BoostDecision.smbPreferencesOffTag))
        XCTAssertTrue(d.summary.contains(BoostDecision.smbPreferencesOffTag))
    }

    func testAllSmbPreferencesOffStopsThePrimer() throws {
        var settings = BoostSettings()
        settings.v6PrimerCapU = 1
        var f = BoostFixture()
        f.glucose = [130, 124, 118, 112, 106, 100, 100, 100, 100, 100]
        f.iob = 0
        f.activity = 0
        f.lastBolusMinutesAgo = nil
        let nowMs = Double(f.nowMs)
        let on = try BoostCycle.run(f.inputs, settings: settings, state: state(.observing, nowMs: nowMs)).decision
        XCTAssertGreaterThan(on.primerUnits, 0, "the fixture must open the primer")
        XCTAssertGreaterThan(on.units ?? 0, 0)

        allOff(&f)
        let off = try BoostCycle.run(f.inputs, settings: settings, state: state(.observing, nowMs: nowMs)).decision
        XCTAssertEqual(off.units ?? 0, 0)
        XCTAssertFalse(off.v6Drove)
        XCTAssertFalse(off.reason.contains("primer=bolus"))
    }

    func testTheScreenNoticeNamesWhyBoostCannotBolus() {
        var p = Preferences()
        p.enableSMBAlways = false
        p.enableSMBWithCOB = false
        p.enableSMBAfterCarbs = false
        p.enableSMBWithTemptarget = false
        p.enableSMB_high_bg = false
        XCTAssertEqual(BoostSmbPreferences(p), .allOff)
        XCTAssertNotNil(BoostSmbPreferences(p).notice)
        p.enableSMB_high_bg = true
        XCTAssertEqual(BoostSmbPreferences(p), .onlyHighBG)
        XCTAssertTrue(BoostSmbPreferences(p).notice?.contains("Boost does not use that setting") == true)
        for flag in [\Preferences.enableSMBAlways, \.enableSMBWithCOB, \.enableSMBAfterCarbs, \.enableSMBWithTemptarget] {
            var one = p
            one[keyPath: flag] = true
            XCTAssertEqual(BoostSmbPreferences(one), .used)
            XCTAssertNil(BoostSmbPreferences(one).notice)
        }
    }
}
