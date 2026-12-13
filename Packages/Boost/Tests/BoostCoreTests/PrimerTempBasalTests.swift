@testable import BoostCore
import XCTest

/// The primer's temp-basal decision (AAPS a33752c9aa audit item 10, case C14), moved out of OpenAPS
/// on 30 November 2026 with no change of behaviour. Scheduled basal 0.8 U/h, primer rate 2.0 U/h.
final class PrimerTempBasalTests: XCTestCase {
    private func action(_ base: Decimal?) -> PrimerTempBasal.Action {
        PrimerTempBasal.action(effectiveBaseRate: base, currentBasal: 0.8, primerRate: 2.0)
    }

    func testAReturnedRateIsTheBaseTempWhateverIsRunning() {
        XCTAssertEqual(PrimerTempBasal.effectiveBaseTempRate(1.2, runningRate: 0, runningDurationMin: 30), 1.2)
    }

    func testWithNoRateReturnedARunningTempIsTheBaseTemp() {
        XCTAssertEqual(PrimerTempBasal.effectiveBaseTempRate(nil, runningRate: 0, runningDurationMin: 30), 0)
    }

    func testWithNoRateReturnedAndNoRunningTempThereIsNoBaseTemp() {
        XCTAssertNil(PrimerTempBasal.effectiveBaseTempRate(nil, runningRate: 0.3, runningDurationMin: 0))
    }

    func testABaseTempBelowScheduledBasalIsProtective() {
        XCTAssertEqual(action(0), .skipProtective)
        XCTAssertEqual(action(0.79), .skipProtective)
    }

    func testABaseTempAtOrAboveThePrimerRateSubsumesIt() {
        XCTAssertEqual(action(2.0), .subsumed)
        XCTAssertEqual(action(3.0), .subsumed)
    }

    func testOtherwiseThePrimerApplies() {
        XCTAssertEqual(action(nil), .apply)
        XCTAssertEqual(action(0.8), .apply)
        XCTAssertEqual(action(1.99), .apply)
    }
}
