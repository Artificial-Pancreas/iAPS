@testable import BoostCore
import XCTest

/// Boost's own post-exercise recovery temp target (AAPS 6.4.0 9e9da84a3a, BoostRecoveryTtDosingTest).
final class RecoveryTargetTests: XCTestCase {
    func testBoostSetsItsTargetOnlyWhenThePersonHasNone() {
        XCTAssertTrue(RecoveryTarget.shouldSet(tempTargetRunning: false, overrideRunning: false))
        XCTAssertFalse(RecoveryTarget.shouldSet(tempTargetRunning: true, overrideRunning: false))
        XCTAssertFalse(RecoveryTarget.shouldSet(tempTargetRunning: false, overrideRunning: true))
    }

    func testOnlyTheTargetBoostSetIsBoostsOwnAndOnlyInsideTheWindow() {
        let start = 1_700_000_000_000.0
        func own(_ now: Double, active: Double?, stored: Double = start, enabled: Bool = true) -> Bool {
            RecoveryTarget.boostOwnActive(
                recoveryEnabled: enabled, nowMs: now, windowEndMs: start + 3_600_000,
                activeTtStartMs: active, boostTtStartMs: stored
            )
        }
        XCTAssertTrue(own(start + 60000, active: start))
        XCTAssertTrue(own(start + 60000, active: start + 400)) // the stored start loses its milliseconds
        XCTAssertFalse(own(start + 60000, active: start + 120_000)) // a target the person set afterwards
        XCTAssertFalse(own(start + 60000, active: nil)) // no target running: the person cancelled it
        XCTAssertFalse(own(start + 3_600_000, active: start)) // the window has ended
        XCTAssertFalse(own(start + 60000, active: start, enabled: false))
        XCTAssertFalse(own(start + 60000, active: start, stored: 0)) // Boost never set one
    }

    func testTheInactivityRaiseStaysClosedForTheWholeRecoveryWindow() {
        // AAPS 6.4.4 a56d3aefe6, BoostRecoveryTtMatchTest.
        let start = 1_700_000_000_000.0
        let end = start + 2 * 3_600_000
        func open(_ boost: Bool, _ ownTt: Bool, _ enabled: Bool, _ windowEnd: Double, _ bout: Bool, _ now: Double) -> Bool {
            RecoveryTarget.inactivityRaiseGateOpen(
                boostActive: boost, boostRecoveryTt: ownTt, recoveryEnabled: enabled, recoveryWindowEndMs: windowEnd,
                boutRunning: bout, nowMs: now
            )
        }
        // Boost on, target cancelled by hand: the window still closes the raise, up to its end.
        XCTAssertFalse(open(true, false, true, end, false, start + 60000))
        XCTAssertFalse(open(true, false, true, end, false, end - 1))
        XCTAssertTrue(open(true, false, true, end, false, end))
        // The cycle a bout ends in reads the window from before it opened; the bout closes the raise.
        XCTAssertFalse(open(true, false, true, 0, true, start))
        // Boost's own target closes it; with recovery off an old window end or bout state does not.
        XCTAssertFalse(open(true, true, true, end, false, start))
        XCTAssertTrue(open(true, false, false, end, true, start))
        XCTAssertFalse(open(false, false, false, 0, false, start))
    }

    func testTheSmbCapIsTheBolusCapTimesTheScaleFlooredToTheStep() {
        XCTAssertEqual(RecoveryTarget.smbCapU(boostBolusU: 2.5, recoveryScale: 0.5, bolusIncrement: 0.1), 1.2, accuracy: 1E-9)
        XCTAssertEqual(RecoveryTarget.smbCapU(boostBolusU: 2.0, recoveryScale: 0.5, bolusIncrement: 0.05), 1.0, accuracy: 1E-9)
    }

    func testAHighTempHasItsExcessScaledAndALowOneIsKept() {
        XCTAssertEqual(RecoveryTarget.rate(5.0, currentBasal: 1.0, recoveryScale: 0.5), 3.0, accuracy: 1E-9)
        XCTAssertEqual(RecoveryTarget.rate(0.4, currentBasal: 1.0, recoveryScale: 0.5), 0.4, accuracy: 1E-9)
        XCTAssertEqual(RecoveryTarget.rate(1.0, currentBasal: 1.0, recoveryScale: 0.5), 1.0, accuracy: 1E-9)
    }
}
