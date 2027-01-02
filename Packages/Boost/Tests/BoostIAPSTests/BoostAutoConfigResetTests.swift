import BoostCore
@testable import BoostIAPS
import XCTest

final class BoostAutoConfigResetTests: XCTestCase {
    func testRaisedValuesGoBackAndLoweredOnesStay() {
        var s = BoostSettings()
        s.v6Aggression = 1.2 // raised
        s.v6ConfirmedCapU = 1.5 // lowered
        s.v6CommittedCapU = 0.8 // raised
        s.cumulativeSmbCap60Min = 6 // lowered
        s.boostBolus = 4 // raised
        s.v6PrimerCapU = 0.5 // raised from off
        s.v6HypoCaution = 1.4 // more caution: less insulin
        s.v6TrancheThreshold = 0.3 // releases more insulin
        s.v6AggressiveEarlyConfirm = true // on adds insulin
        s.v6VelocityBudgetFloor = true
        s.primerAsTempBasal = true // the gentler route
        s.boostScale = 2 // not derived

        let reset = BoostAutoConfigReset.reset(s)
        let d = BoostSettings()
        XCTAssertEqual(reset.v6Aggression, d.v6Aggression)
        XCTAssertEqual(reset.v6ConfirmedCapU, 1.5)
        XCTAssertEqual(reset.v6CommittedCapU, d.v6CommittedCapU)
        XCTAssertEqual(reset.cumulativeSmbCap60Min, 6)
        XCTAssertEqual(reset.boostBolus, d.boostBolus)
        XCTAssertEqual(reset.v6PrimerCapU, d.v6PrimerCapU)
        XCTAssertEqual(reset.v6HypoCaution, 1.4)
        XCTAssertEqual(reset.v6TrancheThreshold, d.v6TrancheThreshold)
        XCTAssertEqual(reset.v6AggressiveEarlyConfirm, d.v6AggressiveEarlyConfirm)
        XCTAssertEqual(reset.v6VelocityBudgetFloor, d.v6VelocityBudgetFloor)
        XCTAssertTrue(reset.primerAsTempBasal)
        XCTAssertEqual(reset.boostScale, 2)

        let changed = BoostAutoConfigReset.rows(s).filter(\.isChange).map(\.setting)
        XCTAssertEqual(
            Set(changed),
            [
                .v6Aggression,
                .v6CommittedCapU,
                .boostBolus,
                .v6PrimerCapU,
                .v6TrancheThreshold,
                .v6AggressiveEarlyConfirm,
                .v6VelocityBudgetFloor
            ]
        )
    }

    func testAHigherTrancheThresholdAndAnOffSwitchStay() {
        var s = BoostSettings()
        s.v6TrancheThreshold = 0.6
        s.v6FastCarbConfirm = false
        XCTAssertEqual(BoostAutoConfigReset.reset(s), s)
        XCTAssertTrue(BoostAutoConfigReset.rows(s).allSatisfy { !$0.isChange })
        XCTAssertTrue(BoostAutoConfigReset.rows(BoostSettings()).allSatisfy { !$0.isChange })
    }

    func testClearingTheMovementKeepsTheWrittenLedger() {
        var ledger = BoostAutoConfigLedger()
        ledger.baselines["aggression"] = 1.1
        ledger.pending["hypoCaution"] = 1.2
        ledger.written["boostBolus"] = 3
        ledger.keptByPerson["cumulativeSmbCap60Min"] = 5
        ledger.clearMovement()
        XCTAssertTrue(ledger.baselines.isEmpty)
        XCTAssertTrue(ledger.pending.isEmpty)
        XCTAssertEqual(ledger.written, ["boostBolus": 3])
        XCTAssertEqual(ledger.keptByPerson, ["cumulativeSmbCap60Min": 5])
    }
}
