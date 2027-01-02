import BoostCore
@testable import BoostIAPS
import OrefModels
import XCTest

/// AAPS's calibration block: no SMB for 15 minutes after a manual glucose reading.
final class BoostCalibrationBlockTests: XCTestCase {
    /// Rising fast with no insulin on board, so Boost gives an SMB when allowed.
    private func rising() -> BoostFixture {
        var f = BoostFixture()
        f.glucose = [250, 240, 230, 220, 210, 200, 190, 180, 170, 160]
        f.iob = 0
        f.activity = 0
        f.lastBolusMinutesAgo = nil
        return f
    }

    private func decide(manualMinutesAgo: Double?) throws -> BoostDecision {
        let f = rising()
        var inputs = f.inputs
        inputs.lastManualGlucose = manualMinutesAgo.map { f.clock.addingTimeInterval(-$0 * 60) }
        return try BoostCycle.run(inputs, settings: BoostSettings(), state: .initial).decision
    }

    func testNoManualEntryLeavesSMBsAllowed() throws {
        let d = try decide(manualMinutesAgo: nil)
        XCTAssertTrue(d.microBolusAllowed)
        XCTAssertNil(d.calibrationBlockMinutes)
        XCTAssertGreaterThan(d.units ?? 0, 0, "the fixture must dose an SMB for the block to be seen")
        XCTAssertFalse(d.reason.contains("manual glucose"))
    }

    func testAManualEntry14MinutesAgoWithholdsSMBsOnly() throws {
        let open = try decide(manualMinutesAgo: nil)
        let d = try decide(manualMinutesAgo: 14)
        XCTAssertFalse(d.microBolusAllowed)
        XCTAssertEqual(d.calibrationBlockMinutes, 14)
        XCTAssertEqual(d.units ?? 0, 0)
        XCTAssertEqual(d.v1.units ?? 0, 0)
        XCTAssertTrue(d.reason.contains(BoostDecision.calibrationBlockTag(14)), d.reason)
        XCTAssertTrue(d.summary.contains(BoostDecision.calibrationBlockTag(14)), d.summary)
        // V1 takes its no-SMB path: a temp basal from the insulin required, with the gate and targets as before
        XCTAssertNotNil(d.rate)
        XCTAssertEqual(d.boostActive, open.boostActive)
        XCTAssertEqual(d.effectiveISF, open.effectiveISF)
        XCTAssertEqual(d.targetBG, open.targetBG)
        XCTAssertFalse(d.smbPreferencesOff)
        let record = BoostDecisionRecord(date: BoostFixture.noon, mode: .dosing, decision: d, enacted: nil)
        XCTAssertEqual(record.smbBlocked, BoostDecisionRecord.calibrationBlocked)
    }

    func testAManualEntry16MinutesAgoNoLongerBlocks() throws {
        let open = try decide(manualMinutesAgo: nil)
        let d = try decide(manualMinutesAgo: 16)
        XCTAssertTrue(d.microBolusAllowed)
        XCTAssertNil(d.calibrationBlockMinutes)
        XCTAssertEqual(d.units, open.units)
        XCTAssertEqual(d.rate, open.rate)
    }

    func testTheWindowIs15MinutesFromTheEntryAndNeverAFutureOne() {
        let clock = BoostFixture.noon
        func minutes(_ secondsAgo: Double) -> Int? {
            BoostInputAssembly.calibrationBlockMinutes(lastManual: clock.addingTimeInterval(-secondsAgo), clock: clock)
        }
        XCTAssertEqual(minutes(0), 0)
        XCTAssertEqual(minutes(899), 14)
        XCTAssertNil(minutes(900))
        XCTAssertNil(minutes(-60))
        XCTAssertNil(BoostInputAssembly.calibrationBlockMinutes(lastManual: nil, clock: clock))
    }

    func testAManualEntryStillInTheGlucoseInputCountsToo() {
        var f = BoostFixture()
        let manualMs = f.nowMs - 3 * 60000
        var inputs = f.inputs
        inputs.glucose.insert(
            OrefGlucoseRecord(date: manualMs, dateString: nil, sgv: 150, glucose: 150, type: "Manual", noise: nil),
            at: 0
        )
        XCTAssertEqual(
            BoostInputAssembly.lastManualGlucose(inputs),
            Date(timeIntervalSince1970: Double(manualMs) / 1000)
        )
        // the newer of the app's and the input's
        inputs.lastManualGlucose = f.clock.addingTimeInterval(-60)
        XCTAssertEqual(BoostInputAssembly.lastManualGlucose(inputs), f.clock.addingTimeInterval(-60))
        // a meter entry from Nightscout is a finger stick too; a CGM reading is not
        f.glucose = [150]
        var meter = f.inputs
        meter.glucose.insert(
            OrefGlucoseRecord(date: manualMs, dateString: nil, sgv: 150, glucose: 150, type: "mbg", noise: nil),
            at: 0
        )
        XCTAssertNotNil(BoostInputAssembly.lastManualGlucose(meter))
        XCTAssertNil(BoostInputAssembly.lastManualGlucose(f.inputs))
    }
}
