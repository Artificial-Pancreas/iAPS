import BoostCore
@testable import BoostIAPS
import OrefModels
import XCTest

/// An override's percentage as AAPS Boost's profile switch percentage ("Apply override percentage"). Profile ISF S = 50
/// mg/dL, basal B = 1 U/h, autosens 1.
final class BoostOverridePercentTests: XCTestCase {
    private func settings(apply: Bool, steps: Bool = false) -> BoostSettings {
        var s = BoostSettings()
        s.applyOverridePercent = apply
        s.useSteps = steps
        return s
    }

    /// An override at `percentage` that scales only the parts named.
    private func partialOverride(_ percentage: Decimal, isf: Bool, basal: Bool) -> DynamicVariables {
        var v = BoostFixture.overrideVariables(percentage: percentage)
        v.isfAndCr = false
        v.isf = isf
        v.cr = false
        v.basal = basal
        return v
    }

    private func assemble(_ variables: DynamicVariables, apply: Bool) throws -> BoostAssembly {
        var f = BoostFixture()
        f.dynamicVariables = variables
        return try BoostInputAssembly.assemble(f.inputs, settings: settings(apply: apply))
    }

    func testTheSettingDefaultsOnAndAStoredFileWithoutItLoadsOn() throws {
        XCTAssertTrue(BoostSettings().applyOverridePercent)
        XCTAssertTrue(try JSONDecoder().decode(BoostSettings.self, from: Data("{}".utf8)).applyOverridePercent)
        let off = try JSONDecoder().decode(BoostSettings.self, from: Data(#"{"applyOverridePercent":false}"#.utf8))
        XCTAssertFalse(off.applyOverridePercent)
        let roundTrip = try JSONDecoder().decode(BoostSettings.self, from: JSONEncoder().encode(off))
        XCTAssertFalse(roundTrip.applyOverridePercent)
    }

    func testOnA50PercentOverrideReachesV1Twice() throws {
        // iAPS: ISF 2 S, basal 0.5 B; Boost applies 50% again: ISF 4 S, basal 0.25 B.
        let a = try assemble(BoostFixture.overrideVariables(percentage: 50), apply: true)
        XCTAssertEqual(a.profileISF, 100)
        XCTAssertEqual(a.profileBasal, 0.5, accuracy: 1E-9)
        XCTAssertEqual(a.effectiveSens, 200)
        XCTAssertEqual(a.settings.currentBasal, 0.25, accuracy: 1E-9)
        XCTAssertEqual(a.appliedOverridePercent, 50)
        let p = BoostCycle.v1Profile(a, settings: settings(apply: true))
        XCTAssertEqual(p.profileSwitch, 50)
        XCTAssertEqual(p.variableSens, 200)
        XCTAssertEqual(p.sensNormalTarget, 200)
        XCTAssertEqual(p.currentBasal, 0.25, accuracy: 1E-9)
    }

    func testOnA120PercentOverrideReachesV1Twice() throws {
        // ISF S / 1.44 = 0.69 S, basal 1.44 B.
        let a = try assemble(BoostFixture.overrideVariables(percentage: 120), apply: true)
        XCTAssertEqual(a.effectiveSens, 50 / 1.44, accuracy: 0.2)
        XCTAssertEqual(a.settings.currentBasal, 1.44, accuracy: 1E-9)
        let p = BoostCycle.v1Profile(a, settings: settings(apply: true))
        XCTAssertEqual(p.profileSwitch, 120)
        XCTAssertEqual(p.currentBasal, 1.44, accuracy: 1E-9)
    }

    func testOffV1GetsTheOverrideOnceAndAProfileSwitchOf100() throws {
        let half = try assemble(BoostFixture.overrideVariables(percentage: 50), apply: false)
        XCTAssertEqual(half.effectiveSens, 100)
        XCTAssertEqual(half.settings.currentBasal, 0.5, accuracy: 1E-9)
        XCTAssertNil(half.appliedOverridePercent)
        XCTAssertEqual(BoostCycle.v1Profile(half, settings: settings(apply: false)).profileSwitch, 100)

        let raised = try assemble(BoostFixture.overrideVariables(percentage: 120), apply: false)
        XCTAssertEqual(raised.effectiveSens, 41.7)
        XCTAssertEqual(raised.settings.currentBasal, 1.2, accuracy: 1E-9)
        XCTAssertEqual(BoostCycle.v1Profile(raised, settings: settings(apply: false)).profileSwitch, 100)
    }

    func testOnAPartialOverrideBoostAppliesThePercentageToISFAndBasalAlike() throws {
        // Basal only: iAPS leaves ISF at S and halves the basal; Boost halves both again.
        let basalOnly = try assemble(partialOverride(50, isf: false, basal: true), apply: true)
        XCTAssertEqual(basalOnly.profileISF, 50)
        XCTAssertEqual(basalOnly.effectiveSens, 100)
        XCTAssertEqual(basalOnly.settings.currentBasal, 0.25, accuracy: 1E-9)
        XCTAssertEqual(BoostCycle.v1Profile(basalOnly, settings: settings(apply: true)).profileSwitch, 50)

        // ISF only: iAPS doubles ISF and leaves the basal at B.
        let isfOnly = try assemble(partialOverride(50, isf: true, basal: false), apply: true)
        XCTAssertEqual(isfOnly.effectiveSens, 200)
        XCTAssertEqual(isfOnly.settings.currentBasal, 0.5, accuracy: 1E-9)

        // Neither: Boost alone applies it, once.
        let neither = try assemble(partialOverride(50, isf: false, basal: false), apply: true)
        XCTAssertEqual(neither.effectiveSens, 100)
        XCTAssertEqual(neither.settings.currentBasal, 0.5, accuracy: 1E-9)

        // Off, a partial override is iAPS's alone.
        let off = try assemble(partialOverride(50, isf: false, basal: true), apply: false)
        XCTAssertEqual(off.effectiveSens, 50)
        XCTAssertEqual(off.settings.currentBasal, 0.5, accuracy: 1E-9)
    }

    func testAnOverrideAt100PercentAppliesNothing() throws {
        let a = try assemble(BoostFixture.overrideVariables(percentage: 100), apply: true)
        XCTAssertNil(a.appliedOverridePercent)
        XCTAssertEqual(a.profileSwitch, 100)
        XCTAssertEqual(a.effectiveSens, 50)
        XCTAssertEqual(a.settings.currentBasal, 1, accuracy: 1E-9)
    }

    func testTheOverridesPercentageTakesTheActivityPercentsPlace() throws {
        // Exercising (80%) under a 50% override: the activity % is held at 100, and the override's 50% is Boost's.
        var f = BoostFixture()
        f.dynamicVariables = BoostFixture.overrideVariables(percentage: 50)
        f.steps = .counts(BoostStepCounts(steps5: 0, steps15: 0, steps30: 0, steps60: 2000, today: 3000))
        let a = try BoostInputAssembly.assemble(f.inputs, settings: settings(apply: true, steps: true))
        XCTAssertEqual(a.environment.profilePercent, 100)
        XCTAssertTrue(a.environment.tags.contains("activity 80% held (override 50%)"))
        XCTAssertEqual(a.profileSwitch, 50)
        XCTAssertEqual(a.effectiveSens, 200)
        XCTAssertEqual(a.settings.currentBasal, 0.25, accuracy: 1E-9)

        // Without an override the activity % is Boost's, with the setting on or off.
        f.dynamicVariables = BoostFixture.neutralVariables
        for apply in [true, false] {
            let plain = try BoostInputAssembly.assemble(f.inputs, settings: settings(apply: apply, steps: true))
            XCTAssertEqual(plain.profileSwitch, 80)
            XCTAssertNil(plain.appliedOverridePercent)
        }
    }

    func testTheReasonNamesThePercentageBoostApplied() throws {
        var f = BoostFixture()
        f.dynamicVariables = BoostFixture.overrideVariables(percentage: 50)
        let on = try BoostCycle.run(f.inputs, settings: settings(apply: true), state: .initial).decision
        XCTAssertTrue(on.reason.contains("Override 50% applied in Boost"), on.reason)
        XCTAssertEqual(on.effectiveISF, 200)
        XCTAssertEqual(on.dosingBasal, 0.25, accuracy: 1E-9)
        let off = try BoostCycle.run(f.inputs, settings: settings(apply: false), state: .initial).decision
        XCTAssertFalse(off.reason.contains("applied in Boost"), off.reason)
        XCTAssertEqual(off.effectiveISF, 100)
    }
}
