@testable import BoostIAPS
import XCTest

final class BoostSettingsTests: XCTestCase {
    private func decode(_ json: String) throws -> BoostSettings {
        try JSONDecoder().decode(BoostSettings.self, from: Data(json.utf8))
    }

    func testTheDefaultsAreWithinTheLimits() {
        XCTAssertEqual(BoostSettings().clamped(), BoostSettings())
    }

    func testEveryValueIsClampedToItsRange() {
        var high = BoostSettings()
        high.boostBolus = 50
        high.boostMaxIOB = 30
        high.boostInsulinReqPct = 150
        high.boostScale = 9
        high.boostPercentScale = 900
        high.normalTargetMgdl = 200
        high.cumulativeSmbCap60Min = 25
        high.nightStartMinute = 2000
        high.nightEndMinute = 1440
        high.nightModeBgOffsetMgdl = 200
        high.v6Aggression = 3
        high.v6HypoCaution = 5
        high.v6Sensitivity = 2
        high.v6ConfirmedCapU = 10
        high.v6CommittedCapU = 10
        high.v6PrimerCapU = 10
        let h = high.clamped()
        XCTAssertEqual(h.boostBolus, 10)
        XCTAssertEqual(h.boostMaxIOB, 12)
        XCTAssertEqual(h.boostInsulinReqPct, 100)
        XCTAssertEqual(h.boostScale, 3)
        XCTAssertEqual(h.boostPercentScale, 500)
        XCTAssertEqual(h.normalTargetMgdl, 120)
        XCTAssertEqual(h.cumulativeSmbCap60Min, 10)
        XCTAssertEqual(h.nightStartMinute, 1439)
        XCTAssertEqual(h.nightEndMinute, 1439)
        XCTAssertEqual(h.nightModeBgOffsetMgdl, 90)
        XCTAssertEqual(h.v6Aggression, 1.6)
        XCTAssertEqual(h.v6HypoCaution, 2)
        XCTAssertEqual(h.v6Sensitivity, 1.2)
        XCTAssertEqual(h.v6ConfirmedCapU, 7.5)
        XCTAssertEqual(h.v6CommittedCapU, 5)
        XCTAssertEqual(h.v6PrimerCapU, 2.5)

        var low = BoostSettings()
        low.boostBolus = 0
        low.boostMaxIOB = -1
        low.boostInsulinReqPct = 0
        low.boostScale = 0
        low.boostPercentScale = 0
        low.normalTargetMgdl = 40
        low.cumulativeSmbCap60Min = -2
        low.nightStartMinute = -5
        low.nightModeBgOffsetMgdl = -10
        low.v6Aggression = 0
        low.v6HypoCaution = 0
        low.v6Sensitivity = 0
        low.v6ConfirmedCapU = -1
        low.v6CommittedCapU = -1
        low.v6PrimerCapU = -1
        let l = low.clamped()
        XCTAssertEqual(l.boostBolus, 0.1)
        XCTAssertEqual(l.boostMaxIOB, 0.1)
        XCTAssertEqual(l.boostInsulinReqPct, 30)
        XCTAssertEqual(l.boostScale, 0.1)
        XCTAssertEqual(l.boostPercentScale, 50)
        XCTAssertEqual(l.normalTargetMgdl, 70)
        XCTAssertEqual(l.cumulativeSmbCap60Min, 0)
        XCTAssertEqual(l.nightStartMinute, 0)
        XCTAssertEqual(l.nightModeBgOffsetMgdl, 0)
        XCTAssertEqual(l.v6Aggression, 0.7)
        XCTAssertEqual(l.v6HypoCaution, 1)
        XCTAssertEqual(l.v6Sensitivity, 0.8)
        XCTAssertEqual(l.v6ConfirmedCapU, 0)
        XCTAssertEqual(l.v6CommittedCapU, 0)
        XCTAssertEqual(l.v6PrimerCapU, 0)
    }

    func testAValueThatIsNotFiniteTakesTheDefault() {
        var s = BoostSettings()
        s.boostBolus = .nan
        s.v6Aggression = .infinity
        let c = s.clamped()
        XCTAssertEqual(c.boostBolus, 2.5)
        XCTAssertEqual(c.v6Aggression, 1)
    }

    func testAFileIsClampedOnRead() throws {
        let s = try decode(
            #"{"enabled":true,"boostBolus":40,"boostMaxIOB":0,"v6Aggression":9,"nightStartMinute":5000,"v6PrimerCapU":-3}"#
        )
        XCTAssertTrue(s.enabled)
        XCTAssertEqual(s.boostBolus, 10)
        XCTAssertEqual(s.boostMaxIOB, 0.1)
        XCTAssertEqual(s.v6Aggression, 1.6)
        XCTAssertEqual(s.nightStartMinute, 1439)
        XCTAssertEqual(s.v6PrimerCapU, 0)
        // missing keys take the defaults
        XCTAssertEqual(s.boostInsulinReqPct, 50)
        XCTAssertEqual(s.nightEndMinute, 420)
        XCTAssertTrue(s.v6FastCarbConfirm)
    }

    func testAKeyOfTheWrongTypeTakesTheDefault() throws {
        let s = try decode(#"{"boostBolus":"lots","logOnly":1,"v6Sensitivity":1.1}"#)
        XCTAssertEqual(s.boostBolus, 2.5)
        XCTAssertFalse(s.logOnly)
        XCTAssertEqual(s.v6Sensitivity, 1.1)
    }

    func testThePrimerRoute() {
        var s = BoostSettings()
        XCTAssertFalse(s.primerAsTempBasal)
        s.primerAsTempBasal = true
        XCTAssertTrue(s.v6PrimerTempBasalFallback)
        XCTAssertFalse(s.v6PrimerBolusMode)
        s.primerAsTempBasal = false
        XCTAssertFalse(s.primerAsTempBasal)
        // the bolus mode wins over the fallback
        s.v6PrimerTempBasalFallback = true
        s.v6PrimerBolusMode = true
        XCTAssertFalse(s.primerAsTempBasal)
    }

    func testResetKeepsEnabledAndLogOnly() {
        var s = BoostSettings()
        s.enabled = true
        s.logOnly = true
        s.boostBolus = 5
        s.nightModeEnabled = true
        var expected = BoostSettings()
        expected.enabled = true
        expected.logOnly = true
        XCTAssertEqual(s.resetToDefaults(), expected)
    }
}
