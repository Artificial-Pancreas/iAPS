import BoostCore
@testable import BoostIAPS
import OrefModels
import XCTest

final class BoostCycleTests: XCTestCase {
    /// A fast rise well above target with no insulin on board: Boost doses.
    private func rising() -> BoostFixture {
        var f = BoostFixture()
        f.glucose = [250, 240, 230, 220, 210, 200, 190, 180, 170, 160]
        f.iob = 0
        f.activity = 0
        f.lastBolusMinutesAgo = nil
        return f
    }

    // MARK: Night window and night mode

    func testTheNightWindowClosesTheGateWithNightModeOff() throws {
        var f = BoostFixture()
        f.clock = BoostFixture.at(hour: 23)
        let a = try BoostInputAssembly.assemble(f.inputs, settings: BoostSettings())
        XCTAssertTrue(a.inNightWindow)
        XCTAssertFalse(a.boostActive)
        XCTAssertEqual(a.gateClosedBy, "night window")
        XCTAssertFalse(a.nightMode.active)
        XCTAssertTrue(a.microBolusAllowed)

        f.clock = BoostFixture.at(hour: 6, minute: 59)
        XCTAssertFalse(try BoostInputAssembly.assemble(f.inputs, settings: BoostSettings()).boostActive)
        f.clock = BoostFixture.at(hour: 7)
        XCTAssertTrue(try BoostInputAssembly.assemble(f.inputs, settings: BoostSettings()).boostActive)
    }

    func testTheNightWindowIsConfigurable() throws {
        var settings = BoostSettings()
        settings.nightStartMinute = 13 * 60
        settings.nightEndMinute = 14 * 60
        var f = BoostFixture()
        f.clock = BoostFixture.at(hour: 13, minute: 30)
        XCTAssertFalse(try BoostInputAssembly.assemble(f.inputs, settings: settings).boostActive)
        f.clock = BoostFixture.at(hour: 23)
        XCTAssertTrue(try BoostInputAssembly.assemble(f.inputs, settings: settings).boostActive)
        // equal ends: an empty window
        settings.nightEndMinute = settings.nightStartMinute
        f.clock = BoostFixture.at(hour: 13)
        XCTAssertTrue(try BoostInputAssembly.assemble(f.inputs, settings: settings).boostActive)
    }

    func testNightModeTurnsSMBsOffBelowTargetPlusOffset() throws {
        var settings = BoostSettings()
        settings.nightModeEnabled = true
        var f = BoostFixture()
        f.clock = BoostFixture.at(hour: 2)
        f.glucose = [120, 120, 120, 120, 120, 120, 120, 120, 120, 120]
        let a = try BoostInputAssembly.assemble(f.inputs, settings: settings)
        XCTAssertTrue(a.nightMode.active)
        XCTAssertFalse(a.microBolusAllowed)
        let decision = try BoostCycle.run(f.inputs, settings: settings, state: .initial).decision
        XCTAssertTrue(decision.nightModeActive)
        XCTAssertFalse(decision.microBolusAllowed)
        XCTAssertEqual(decision.units ?? 0, 0)
        XCTAssertFalse(decision.v6Drove)

        // 127 = 100 + 27 is not below
        f.glucose = [127, 127, 127, 127, 127, 127, 127, 127, 127, 127]
        XCTAssertTrue(try BoostInputAssembly.assemble(f.inputs, settings: settings).microBolusAllowed)
        // outside the window
        f.glucose = [120, 120, 120, 120, 120, 120, 120, 120, 120, 120]
        f.clock = BoostFixture.at(hour: 12)
        XCTAssertTrue(try BoostInputAssembly.assemble(f.inputs, settings: settings).microBolusAllowed)
    }

    /// The record keeps night mode's period apart from night mode: glucose lifts the one, not the other.
    func testTheNightPeriodIsRecordedApartFromNightMode() throws {
        var settings = BoostSettings()
        settings.nightModeEnabled = true
        var f = BoostFixture()
        f.clock = BoostFixture.at(hour: 2)
        f.glucose = [120, 120, 120, 120, 120, 120, 120, 120, 120, 120]
        func record() throws -> BoostDecisionRecord {
            let decision = try BoostCycle.run(f.inputs, settings: settings, state: .initial).decision
            return BoostDecisionRecord(date: f.clock, mode: .dosing, decision: decision, enacted: nil)
        }
        var r = try record()
        XCTAssertEqual(r.nightMode, true)
        XCTAssertEqual(r.nightPeriod, true)
        // above target + offset: night mode lifted, still the night
        f.glucose = [160, 160, 160, 160, 160, 160, 160, 160, 160, 160]
        r = try record()
        XCTAssertNil(r.nightMode)
        XCTAssertEqual(r.nightPeriod, true)
        let decoded = try JSONDecoder().decode(BoostDecisionRecord.self, from: JSONEncoder().encode(r))
        XCTAssertEqual(decoded.nightPeriod, true)
        // carbs on board with the setting: the same
        settings.nightModeDisableWithCob = true
        f.glucose = [120, 120, 120, 120, 120, 120, 120, 120, 120, 120]
        f.mealCOB = 10
        r = try record()
        XCTAssertNil(r.nightMode)
        XCTAssertEqual(r.nightPeriod, true)
        XCTAssertEqual(try JSONDecoder().decode(BoostDecisionRecord.self, from: JSONEncoder().encode(r)), r)
        // the day
        f.clock = BoostFixture.at(hour: 12)
        XCTAssertEqual(try record().nightPeriod, false)
        // night mode off: nil
        settings.nightModeEnabled = false
        f.clock = BoostFixture.at(hour: 2)
        XCTAssertNil(try record().nightPeriod)
    }

    func testNightModeStandsAsideWithCarbsWhenSoSet() throws {
        var settings = BoostSettings()
        settings.nightModeEnabled = true
        settings.nightModeDisableWithCob = true
        var f = BoostFixture()
        f.clock = BoostFixture.at(hour: 2)
        f.glucose = [120, 120, 120, 120, 120, 120, 120, 120, 120, 120]
        f.mealCOB = 10
        let a = try BoostInputAssembly.assemble(f.inputs, settings: settings)
        XCTAssertFalse(a.nightMode.active)
        XCTAssertTrue(a.microBolusAllowed)
        // the window still closes the gate
        XCTAssertFalse(a.boostActive)
    }

    func testV6StandsAsideWhileTheGateIsClosed() throws {
        var f = rising()
        f.clock = BoostFixture.at(hour: 23)
        let decision = try BoostCycle.run(f.inputs, settings: BoostSettings(), state: .initial).decision
        XCTAssertFalse(decision.boostActive)
        XCTAssertFalse(decision.v6Drove)
        XCTAssertTrue(decision.reason.contains("V6 override skipped (Boost inactive: night window)"))
        XCTAssertEqual(decision.units, decision.v1Units)
    }

    func testTheReasonNamesAHighTempTargetAsTheGateCause() throws {
        var f = rising()
        f.temptargetSet = true
        f.minBG = 140
        f.maxBG = 140
        let decision = try BoostCycle.run(f.inputs, settings: BoostSettings(), state: .initial).decision
        XCTAssertFalse(decision.boostActive)
        XCTAssertTrue(decision.reason.contains("V6 override skipped (Boost inactive: high temp target)"))
    }

    // MARK: The max bolus

    func testEverySMBIsHeldToTheMaxBolus() throws {
        var f = rising()
        let free = try BoostCycle.run(f.inputs, settings: BoostSettings(), state: .initial).decision
        let unclamped = try XCTUnwrap(free.units)
        XCTAssertGreaterThan(unclamped, 0.3)
        XCTAssertTrue(free.limits.isEmpty)

        f.maxBolus = 0.33
        let clamped = try BoostCycle.run(f.inputs, settings: BoostSettings(), state: .initial).decision
        XCTAssertEqual(try XCTUnwrap(clamped.units), 0.3, accuracy: 1E-9)
        XCTAssertEqual(clamped.limits, ["max bolus"])
    }

    func testTheSMBIntervalWithholdsAnSMB() throws {
        var f = rising()
        f.lastBolusMinutesAgo = 2
        let decision = try BoostCycle.run(f.inputs, settings: BoostSettings(), state: .initial).decision
        XCTAssertEqual(decision.units ?? 0, 0)
    }

    // MARK: The cumulative cap

    func testTheCumulativeCapStopsTheSMB() throws {
        var f = rising()
        f.lastBolusMinutesAgo = 20
        f.pumpHistory = [f.smb(5, minutesAgo: 20), f.smb(5, minutesAgo: 40)]
        let decision = try BoostCycle.run(f.inputs, settings: BoostSettings(), state: .initial).decision
        XCTAssertTrue(decision.cumulativeCapReached)
        XCTAssertEqual(decision.recentSmbVolume60Min, 10, accuracy: 1E-9)
        XCTAssertEqual(decision.units, 0)
        XCTAssertFalse(decision.v6Drove)
        XCTAssertTrue(decision.reason.contains("V6 suppressed (cumulative SMB cap 10U/10U reached)"))

        var off = BoostSettings()
        off.cumulativeSmbCap60Min = 0
        let uncapped = try BoostCycle.run(f.inputs, settings: off, state: .initial).decision
        XCTAssertFalse(uncapped.cumulativeCapReached)
        XCTAssertGreaterThan(uncapped.units ?? 0, 0)
    }

    func testTheCumulativeCapIsCheckedBeforeTheGate() throws {
        var f = rising()
        f.clock = BoostFixture.at(hour: 23)
        f.lastBolusMinutesAgo = 20
        f.pumpHistory = [f.smb(5, minutesAgo: 20), f.smb(5, minutesAgo: 40)]
        let decision = try BoostCycle.run(f.inputs, settings: BoostSettings(), state: .initial).decision
        XCTAssertEqual(decision.units, 0)
        XCTAssertTrue(decision.reason.contains("V6 suppressed (cumulative SMB cap"))
        XCTAssertFalse(decision.reason.contains("Boost inactive"))
    }

    // MARK: State

    private func committedState(nowMs: Double, overrideKey: String?) -> BoostCycleState {
        BoostCycleState(
            v6: V5PersistedState(mealHypothesis: MealHypothesisState(
                state: .committed, ageCycles: 3, committedInSession: true,
                lastAgeMs: nowMs - 300_000, lastCommitMs: nowMs - 300_000
            )),
            lastOverrideKey: overrideKey
        )
    }

    func testAnOverrideChangeResetsV6() throws {
        var f = BoostFixture()
        f.overrideKey = "b"
        let nowMs = Double(f.nowMs)

        let changed = try BoostCycle.run(
            f.inputs,
            settings: BoostSettings(),
            state: committedState(nowMs: nowMs, overrideKey: "a")
        )
        XCTAssertTrue(changed.decision.stateReset)
        XCTAssertEqual(changed.state.lastOverrideKey, "b")

        let same = try BoostCycle.run(f.inputs, settings: BoostSettings(), state: committedState(nowMs: nowMs, overrideKey: "b"))
        XCTAssertFalse(same.decision.stateReset)

        // ending an override is a change too
        f.overrideKey = nil
        let ended = try BoostCycle.run(f.inputs, settings: BoostSettings(), state: committedState(nowMs: nowMs, overrideKey: "b"))
        XCTAssertTrue(ended.decision.stateReset)
        XCTAssertEqual(ended.state.lastOverrideKey, "")

        // the first cycle only records it
        f.overrideKey = "b"
        let first = try BoostCycle.run(f.inputs, settings: BoostSettings(), state: committedState(nowMs: nowMs, overrideKey: nil))
        XCTAssertFalse(first.decision.stateReset)
        XCTAssertEqual(first.state.lastOverrideKey, "b")
    }

    /// Three cycles five minutes apart on a rise.
    private func threeCycles() throws -> (state: BoostCycleState, next: BoostFixture) {
        var f = rising()
        var state = BoostCycleState.initial
        for _ in 0 ..< 3 {
            state = try BoostCycle.run(f.inputs, settings: BoostSettings(), state: state).state
            f.clock = f.clock.addingTimeInterval(300)
            f.glucose = [f.glucose[0] + 10] + f.glucose.dropLast()
        }
        return (state, f)
    }

    func testStateRoundTripsThroughJSON() throws {
        let state = try threeCycles().state
        XCTAssertFalse(state.mlRing.snapshots.isEmpty)
        XCTAssertNotNil(state.lastHypoVector)
        XCTAssertNotNil(state.lastOverrideKey)

        let decoded = try JSONDecoder().decode(BoostCycleState.self, from: JSONEncoder().encode(state))
        var expected = state
        expected.v6.lastCycleScore = nil
        expected.v6.scoreReadySinceMs = 0
        XCTAssertEqual(decoded, expected)
    }

    func testSettingsRoundTripAndDefaultMissingKeys() throws {
        var settings = BoostSettings()
        settings.logOnly = true
        settings.nightStartMinute = 23 * 60
        settings.v6ConfirmedCapU = 1.5
        let decoded = try JSONDecoder().decode(BoostSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded, settings)

        XCTAssertEqual(try JSONDecoder().decode(BoostSettings.self, from: Data("{}".utf8)), BoostSettings())
        var partial = BoostSettings()
        partial.logOnly = true
        XCTAssertEqual(try JSONDecoder().decode(BoostSettings.self, from: Data(#"{"logOnly":true}"#.utf8)), partial)
    }

    func testARunAfterClearingEqualsARunFromTheInitialState() throws {
        let (carriedState, next) = try threeCycles()
        var state = carriedState
        let carried = try BoostCycle.run(next.inputs, settings: BoostSettings(), state: state)
        state.clear()
        XCTAssertEqual(state, .initial)
        let cleared = try BoostCycle.run(next.inputs, settings: BoostSettings(), state: state)
        let fresh = try BoostCycle.run(next.inputs, settings: BoostSettings(), state: .initial)
        XCTAssertEqual(cleared.decision, fresh.decision)
        XCTAssertEqual(cleared.state, fresh.state)
        // the carried state did matter
        XCTAssertNotEqual(carried.state, fresh.state)
    }

    // MARK: Failing closed

    func testEmptyIOBThrows() {
        var inputs = BoostFixture().inputs
        inputs.iob = []
        XCTAssertThrowsError(try BoostCycle.run(inputs, settings: BoostSettings(), state: .initial)) {
            XCTAssertEqual($0 as? BoostCycleError, .emptyIOB)
        }
    }

    func testNaNIOBThrows() {
        var f = BoostFixture()
        f.iob = .nan
        XCTAssertThrowsError(try BoostCycle.run(f.inputs, settings: BoostSettings(), state: .initial)) {
            XCTAssertEqual($0 as? BoostCycleError, .nonFinite("iob"))
        }
    }

    func testNaNAutosensThrows() {
        var f = BoostFixture()
        f.autosensRatio = .nan
        XCTAssertThrowsError(try BoostCycle.run(f.inputs, settings: BoostSettings(), state: .initial))
    }

    func testNoGlucoseThrows() {
        var f = BoostFixture()
        f.glucose = []
        XCTAssertThrowsError(try BoostCycle.run(f.inputs, settings: BoostSettings(), state: .initial)) {
            guard case .preparation = $0 as? BoostCycleError else { return XCTFail("\($0)") }
        }
    }

    // MARK: The activity profile %

    func testTheActivityProfilePercentDividesTheISFAndIsInTheReason() throws {
        var stepsOn = BoostSettings()
        stepsOn.useSteps = true
        let context = BoostSuggestionContext(reservoir: 100, totalDailyDose: nil, override: nil)
        func tags(_ s: Suggestion) -> [String] {
            s.reason.components(separatedBy: "; ").first?.components(separatedBy: ", ") ?? []
        }
        var f = rising()
        let off = try BoostCycle.run(f.inputs, settings: BoostSettings(), state: .initial).decision

        f.steps = .counts(BoostStepCounts(steps5: 0, steps15: 0, steps30: 0, steps60: 100, today: 3000))
        let inactive = try BoostCycle.run(f.inputs, settings: stepsOn, state: .initial).decision
        XCTAssertEqual(inactive.profilePercent, 130)
        XCTAssertEqual(inactive.profileCause, "inactive")
        XCTAssertEqual(inactive.profileISF, 50)
        XCTAssertEqual(inactive.effectiveISF, BoostInputAssembly.roundHalfUp(off.effectiveISF / 1.3, 1))
        XCTAssertEqual(inactive.profileBasal, off.dosingBasal)
        XCTAssertEqual(inactive.dosingBasal, off.dosingBasal * 1.3, accuracy: 1E-9)
        let s = try inactive.suggestion(inputs: f.inputs, context: context)
        // one tag in the Home popup, beside the ratio; the ISF stays the dosing ISF
        XCTAssertTrue(tags(s).contains("Profile: 130% (inactive)"), s.reason)
        // mg/dL in the reason: whole numbers
        let isf = BoostInputAssembly.roundHalfUp(inactive.effectiveISF, 0)
        XCTAssertTrue(tags(s).contains("ISF: \(BoostCycle.fmt(isf))"), s.reason)

        // steps on, no profile %: nothing in the reason, the ISF undivided
        f.steps = .counts(BoostStepCounts(steps5: 0, steps15: 0, steps30: 0, steps60: 1000, today: 3000))
        let normal = try BoostCycle.run(f.inputs, settings: stepsOn, state: .initial).decision
        XCTAssertEqual(normal.profilePercent, 100)
        XCTAssertNil(normal.profileCause)
        XCTAssertEqual(normal.effectiveISF, off.effectiveISF)
        XCTAssertEqual(normal.dosingBasal, normal.profileBasal)
        XCTAssertFalse(try normal.suggestion(inputs: f.inputs, context: context).reason.contains("Profile:"))
        XCTAssertFalse(try off.suggestion(inputs: f.inputs, context: context).reason.contains("Profile:"))
    }

    // MARK: The reason

    func testEveryPartStartsCleanlyWhateverV1sTextEndsWith() {
        for (v1, joined) in [
            ("", "lowGate=x; "),
            (" 120m left and 0 ~ req 0U/hr: no temp required", " 120m left and 0 ~ req 0U/hr: no temp required; lowGate=x; "),
            ("no temp, setting 3U/hr. ", "no temp, setting 3U/hr. lowGate=x; "),
            ("Waiting 1m 30s to microbolus again.", "Waiting 1m 30s to microbolus again. lowGate=x; "),
            ("Dosing sensitivity: 45 using current BG;", "Dosing sensitivity: 45 using current BG; lowGate=x; "),
            ("minGuardBG 60 (UAM) < 70. ", "minGuardBG 60 (UAM) < 70. lowGate=x; ")
        ] {
            var reason = BoostReasonText(v1)
            reason += ""
            reason += "lowGate=x; "
            XCTAssertEqual(reason.text, joined)
        }
        var reason = BoostReasonText("…: no temp required")
        reason += "Activity: lie-in; "
        reason += "V6 suppressed (SLEEPING) — base SMB 0U; "
        XCTAssertEqual(reason.text, "…: no temp required; Activity: lie-in; V6 suppressed (SLEEPING) — base SMB 0U; ")
    }

    /// V1's zero temp for a low is already running, so its text ends mid-sentence; the meal engine still runs but
    /// its dose is not asked for.
    func testAV1LowSuspendSaysWhatTheMealEngineDid() throws {
        var f = BoostFixture()
        f.glucose = [62, 66, 70, 74, 78, 82, 86, 90, 94, 98]
        var inputs = f.inputs
        inputs.currentTemp = TempBasal(duration: 120, rate: 0, temp: .absolute, timestamp: f.clock)
        let d = try BoostCycle.run(inputs, settings: .enabledDefaults, state: .initial).decision
        XCTAssertTrue(d.boostActive)
        XCTAssertTrue(d.v1.reason.contains(BoostV1Engine.lowSuspendTag))
        XCTAssertTrue(d.v1.reason.hasSuffix(" 120m left and 0 ~ req 0U/hr: no temp required"), d.v1.reason)
        XCTAssertEqual(
            d.reason,
            BoostReasonText
                .readableEngineReason(d.v1.reason) + "; V6 override skipped (V1 low suspend, state=IDLE) — base SMB 0U; "
        )
        XCTAssertFalse(d.reason.contains("lowSuspend"), d.reason)
        XCTAssertFalse(d.v6Drove)
        XCTAssertNil(d.units)

        f.smbAlways = false
        f.smbWithCOB = false
        f.smbAfterCarbs = false
        inputs = f.inputs
        inputs.currentTemp = TempBasal(duration: 120, rate: 0, temp: .absolute, timestamp: f.clock)
        let off = try BoostCycle.run(inputs, settings: .enabledDefaults, state: .initial).decision
        XCTAssertEqual(
            off.reason,
            BoostReasonText.readableEngineReason(off.v1.reason)
                + "; SMB not allowed (SMB preferences off); V6 override skipped (V1 low suspend, state=IDLE) — base SMB 0U; "
        )
    }

    /// A low suspend zeroes the temp, which the gate never does, so it is named before a closed gate.
    func testAV1LowSuspendIsNamedBeforeAClosedGate() throws {
        var f = BoostFixture()
        f.clock = BoostFixture.at(hour: 2)
        f.glucose = [62, 66, 70, 74, 78, 82, 86, 90, 94, 98]
        var inputs = f.inputs
        inputs.currentTemp = TempBasal(duration: 120, rate: 0, temp: .absolute, timestamp: f.clock)
        let d = try BoostCycle.run(inputs, settings: .enabledDefaults, state: .initial).decision
        XCTAssertFalse(d.boostActive)
        XCTAssertEqual(d.gateClosedBy, "night window")
        XCTAssertTrue(d.v1.reason.contains(BoostV1Engine.lowSuspendTag))
        XCTAssertTrue(d.reason.hasSuffix("; V6 override skipped (V1 low suspend, state=IDLE) — base SMB 0U; "), d.reason)
        XCTAssertFalse(d.reason.contains("Boost inactive"), d.reason)
    }

    // MARK: Labels

    func testAutoISFIsLabelled() throws {
        var f = BoostFixture()
        f.autoISFActive = true
        let decision = try BoostCycle.run(f.inputs, settings: BoostSettings(), state: .initial).decision
        XCTAssertTrue(decision.autoISFActive)
        XCTAssertTrue(decision.summary.contains("AUTO ISF ACTIVE"))
    }
}
