import BoostCore
@testable import BoostIAPS
import OrefModels
import XCTest

final class BoostInputAssemblyTests: XCTestCase {
    private let settings = BoostSettings()

    func testGlucoseStatusIsInMgdlPerFiveMinutes() throws {
        let f = BoostFixture()
        let a = try BoostInputAssembly.assemble(f.inputs, settings: settings)
        // readings rise 5 mg/dL every 5 minutes, the newest one minute old
        XCTAssertEqual(
            a.glucoseStatus,
            V1GlucoseStatus(glucose: 150, noise: 0, delta: 5, shortAvgDelta: 5, longAvgDelta: 5, date: Double(f.nowMs - 60000))
        )
        XCTAssertEqual(a.nowMs, Double(f.nowMs))
        XCTAssertEqual(a.minuteOfDay, 720)
        XCTAssertEqual(a.hour, 12)
    }

    func testIOBTicksKeepTheirOrderCurrentFirst() throws {
        let f = BoostFixture()
        let a = try BoostInputAssembly.assemble(f.inputs, settings: settings)
        XCTAssertEqual(a.iobTicks.count, 48)
        XCTAssertEqual(a.iobTicks[0].iob, 1, accuracy: 1E-12)
        XCTAssertEqual(a.iobTicks[1].iob, 47.0 / 48, accuracy: 1E-12)
        XCTAssertEqual(a.iobTicks[47].iob, 1.0 / 48, accuracy: 1E-12)
        XCTAssertEqual(a.iobTicks[0].activity, 0.01, accuracy: 1E-12)
        XCTAssertEqual(a.iobTicks[0].zeroTempActivity, 0.005, accuracy: 1E-12)
        let lastBolus = Double(f.nowMs - 30 * 60000)
        XCTAssertEqual(a.iobTicks[0].lastBolusTime, lastBolus)
        XCTAssertEqual(a.iobTicks[1].lastBolusTime, 0)
        XCTAssertEqual(a.lastBolusTimeMs, lastBolus)
    }

    func testEffectiveISFIsTheProfileISFOverAutosens() throws {
        var f = BoostFixture()
        f.autosensRatio = 1.25
        let a = try BoostInputAssembly.assemble(f.inputs, settings: settings)
        XCTAssertEqual(a.effectiveSens, 40)
        XCTAssertEqual(a.autosensRatio, 1.25)
        let p = BoostCycle.v1Profile(a, settings: settings)
        XCTAssertEqual(p.sens, 50)
        XCTAssertEqual(p.variableSens, 40)
        XCTAssertEqual(p.sensNormalTarget, 40)
        XCTAssertEqual(p.tdd, 0)
        XCTAssertEqual(p.dynISFvelocity, 0)
        XCTAssertTrue(p.dynIsfMode)
    }

    func testEffectiveISFWithoutAutosensIsTheProfileISF() throws {
        var f = BoostFixture()
        f.autosensRatio = nil
        let a = try BoostInputAssembly.assemble(f.inputs, settings: settings)
        XCTAssertEqual(a.effectiveSens, 50)
        XCTAssertEqual(a.autosensRatio, 1)
    }

    func testTheOverrideScalesISFBeforeAutosens() throws {
        var f = BoostFixture()
        f.autosensRatio = 1.25
        f.dynamicVariables = BoostFixture.overrideVariables(percentage: 50)
        var settings = settings
        settings.applyOverridePercent = false
        let a = try BoostInputAssembly.assemble(f.inputs, settings: settings)
        // 50 / 0.5 = 100, then / 1.25
        XCTAssertEqual(a.settings.sens, 100)
        XCTAssertEqual(a.effectiveSens, 80)
        XCTAssertEqual(BoostCycle.v1Profile(a, settings: settings).sens, 100)
    }

    func testAHighTempTargetUsesItsRatioAndClosesTheGate() throws {
        var f = BoostFixture()
        f.minBG = 140
        f.maxBG = 140
        f.temptargetSet = true
        f.highTemptargetRaisesSensitivity = true
        let a = try BoostInputAssembly.assemble(f.inputs, settings: settings)
        // c = 160 - 99 = 61; 61 / (61 + 140 - 99) = 0.598 -> 0.6; 50 / 0.6 = 83.3
        XCTAssertEqual(a.effectiveSens, 83.3)
        XCTAssertEqual(a.targetBG, 140)
        XCTAssertFalse(a.boostActive)
        XCTAssertEqual(a.gateClosedBy, "high temp target")

        var allowing = settings
        allowing.allowBoostWithHighTempTarget = true
        XCTAssertTrue(try BoostInputAssembly.assemble(f.inputs, settings: allowing).boostActive)
    }

    func testAnOverridesHighTargetClosesTheGateUnlessATempTargetIsSet() throws {
        func gate(override target: Decimal, tempTarget: Double? = nil, settings s: BoostSettings = BoostSettings()) throws
            -> String?
        {
            var f = BoostFixture()
            f.dynamicVariables = BoostFixture.overrideVariables(percentage: 100, target: target)
            if let tempTarget {
                f.temptargetSet = true
                f.minBG = tempTarget
                f.maxBG = tempTarget
            }
            let a = try BoostInputAssembly.assemble(f.inputs, settings: s)
            XCTAssertEqual(a.boostActive, a.gateClosedBy == nil)
            return a.gateClosedBy
        }
        XCTAssertEqual(try gate(override: 150), "high override target")
        XCTAssertNil(try gate(override: 99)) // at the normal target is not above it
        XCTAssertNil(try gate(override: 0)) // no target
        XCTAssertNil(try gate(override: 6)) // no target either
        var allowing = settings
        allowing.allowBoostWithHighTempTarget = true
        XCTAssertNil(try gate(override: 150, settings: allowing))
        // a temp target decides over the override's target, both ways
        XCTAssertNil(try gate(override: 150, tempTarget: 90))
        XCTAssertEqual(try gate(override: 90, tempTarget: 140), "high temp target")
    }

    func testTargetsAreHeldToBoostsLimits() throws {
        var f = BoostFixture()
        f.dynamicVariables = BoostFixture.overrideVariables(percentage: 100, target: 70)
        let a = try BoostInputAssembly.assemble(f.inputs, settings: settings)
        XCTAssertEqual(a.settings.minBG, 70)
        XCTAssertEqual(a.minBG, 72)
        XCTAssertEqual(a.maxBG, 72)
        XCTAssertEqual(a.targetBG, 72)
        // night mode compares against the scheduled target
        XCTAssertEqual(a.profileTargetBG, 100)
    }

    func testSMBHistoryAndMealAnnouncement() throws {
        var f = BoostFixture()
        f.pumpHistory = [
            f.smb(0.3, minutesAgo: 10),
            f.bolus(2, minutesAgo: 20),
            f.smb(0.2, minutesAgo: 50),
            f.smb(0.5, minutesAgo: 70)
        ]
        let a = try BoostInputAssembly.assemble(f.inputs, settings: settings)
        XCTAssertEqual(a.recentSmbVolume60Min, 0.5, accuracy: 1E-12)
        XCTAssertEqual(a.timeSinceLastSmbMin, 10, accuracy: 1E-9)
        XCTAssertTrue(a.mealAnnounced)

        f.pumpHistory = [f.smb(0.3, minutesAgo: 10), f.bolus(2, minutesAgo: 130)]
        let b = try BoostInputAssembly.assemble(f.inputs, settings: settings)
        XCTAssertFalse(b.mealAnnounced)

        f.pumpHistory = []
        let c = try BoostInputAssembly.assemble(f.inputs, settings: settings)
        XCTAssertEqual(c.recentSmbVolume60Min, 0)
        XCTAssertEqual(c.timeSinceLastSmbMin, 720)

        f.mealCOB = 12
        XCTAssertTrue(try BoostInputAssembly.assemble(f.inputs, settings: settings).mealAnnounced)
    }

    func testRecentLows() throws {
        let f = BoostFixture()
        let a = try BoostInputAssembly.assemble(f.inputs, settings: settings)
        // readings 1, 6, …, 46 minutes old: 105 at 46, 110 at 41
        XCTAssertEqual(a.recentLowBG60Min, 105)
        XCTAssertEqual(a.recentLowBG45Min, 110)
    }

    func testPumpSuspension() throws {
        var f = BoostFixture()
        f.pumpHistory = [f.event(.pumpResume, minutesAgo: 10), f.event(.pumpSuspend, minutesAgo: 20)]
        XCTAssertFalse(try BoostInputAssembly.assemble(f.inputs, settings: settings).pumpSuspended)
        f.pumpHistory = [f.event(.pumpSuspend, minutesAgo: 5), f.event(.pumpResume, minutesAgo: 10)]
        XCTAssertTrue(try BoostInputAssembly.assemble(f.inputs, settings: settings).pumpSuspended)
    }

    func testV1AndV6LimitsAndInsulin() throws {
        let f = BoostFixture()
        let a = try BoostInputAssembly.assemble(f.inputs, settings: settings)
        let p = BoostCycle.v1Profile(a, settings: settings)
        XCTAssertEqual(p.maxIob, 6)
        XCTAssertEqual(p.boostMaxIOB, 6)
        XCTAssertEqual(p.lgsThreshold, 65)
        XCTAssertEqual(p.insulinPeak, 75)
        XCTAssertEqual(p.insulinDivisor, 55)
        XCTAssertEqual(p.recentLowBG, 105)
        XCTAssertEqual(p.bolusIncrement, 0.05)
        XCTAssertEqual(p.smbInterval, 3)

        let v5 = BoostCycle.v5Inputs(a, rT: V1Result(), settings: settings, profileSwitched: false) { _ in 0 }
        XCTAssertEqual(v5.deltaAccl, 0)
        XCTAssertEqual(v5.deltaHistory, [5, 5, 5])
        XCTAssertEqual(v5.cumulativeRise30min, 30)
        XCTAssertEqual(v5.maxDelta, 5)
        XCTAssertEqual(v5.maxIob, 6)
        XCTAssertEqual(v5.targetBg, 100)
        XCTAssertEqual(v5.minGuardBg, 150)
        XCTAssertEqual(v5.minGuardThreshold, 65)
        XCTAssertEqual(v5.recentLowBg, 105)
        XCTAssertEqual(v5.hour, 12)
    }

    func testTheShortHorizonMinGuardReadsThreeHalfHourOfPredictions() throws {
        let a = try BoostInputAssembly.assemble(BoostFixture().inputs, settings: settings)
        var rT = V1Result()
        rT.minGuardBG = 60
        rT.predIOB = [150, 140, 130, 120, 110, 100, 40]
        rT.predZT = [150, 145, 140, 135, 130, 125, 30]
        let v5 = BoostCycle.v5Inputs(a, rT: rT, settings: settings, profileSwitched: false) { _ in 0 }
        XCTAssertEqual(v5.minGuardBg, 100)
    }
}
