import BoostCore
@testable import BoostIAPS
import OrefModels
import XCTest

/// V1's reason as the user reads it (`BoostReasonText.readableEngineReason`), and the meal engine's note when SMBs
/// are off.
final class BoostReasonTextTests: XCTestCase {
    private func readable(_ text: String) -> String {
        BoostReasonText.readableEngineReason(text)
    }

    private func run(_ f: BoostFixture, _ inputs: BoostCycleInputs? = nil) throws -> BoostDecision {
        try BoostCycle.run(inputs ?? f.inputs, settings: .enabledDefaults, state: .initial).decision
    }

    private func fixture(_ glucose: [Int], iob: Decimal) -> BoostFixture {
        var f = BoostFixture()
        f.glucose = glucose
        f.iob = iob
        f.lastBolusMinutesAgo = nil
        return f
    }

    private func count(_ text: String, _ needle: String) -> Int {
        text.components(separatedBy: needle).count - 1
    }

    // MARK: Rule 1, the low-suspend tag

    func testTheLowSuspendTagEndsTheSentenceItIsGluedTo() {
        for (before, after) in [
            ("minGuardBG 65 (UAM) < 70lowSuspend=1; ", "minGuardBG 65 (UAM) < 70. "),
            (
                "minGuardBG 60 (UAM) < 70lowSuspend=1;  120m left and 0 ~ req 0U/hr: no temp required",
                "minGuardBG 60 (UAM) < 70. 120m left and 0 ~ req 0U/hr: no temp required"
            ),
            ("Eventual BG 50 < 80, naive_eventualBG < 40. lowSuspend=1; ", "Eventual BG 50 < 80, naive_eventualBG < 40. "),
            ("Eventual BG 70 < 80, setting 60m zero temp. lowSuspend=1; ", "Eventual BG 70 < 80, setting 60m zero temp. "),
            (
                "minGuardBG 60 (IOB) < 70lowSuspend=1; . Suggested rate is same as profile rate, doing nothing",
                "minGuardBG 60 (IOB) < 70. Suggested rate is same as profile rate, doing nothing"
            )
        ] {
            XCTAssertEqual(readable(before), after, before)
        }
    }

    /// V1's own text keeps the tag, so the seam still sees the low suspend; the user's text does not show it.
    func testALowSuspendIsStillDetectedWithTheTagHidden() throws {
        let f = fixture([100, 101, 102, 103, 104, 105, 106, 107, 108, 109], iob: 0)
        let d = try run(f)
        XCTAssertTrue(d.boostActive)
        XCTAssertTrue(d.v1.reason.hasSuffix("minGuardBG 65 (UAM) < 70lowSuspend=1; "), d.v1.reason)
        XCTAssertFalse(d.reason.contains("lowSuspend"), d.reason)
        XCTAssertEqual(d.reason, readable(d.v1.reason) + "V6 override skipped (V1 low suspend, state=IDLE) — base SMB 0U; ")
        XCTAssertTrue(d.reason.contains("minGuardBG 65 (UAM) < 70. V6 override skipped"), d.reason)
        XCTAssertFalse(d.v6Drove)
        XCTAssertNil(d.units)

        let context = BoostSuggestionContext(reservoir: 100, totalDailyDose: nil, override: nil)
        let s = try d.suggestion(inputs: f.inputs, context: context).reason
        XCTAssertFalse(s.contains("lowSuspend"), s)
        // the popup's conclusion carries why V1 suspended
        XCTAssertEqual(
            s.components(separatedBy: "; ").last,
            "minGuardBG 65 (UAM) < 70. V6 override skipped (V1 low suspend, state=IDLE) — base SMB 0U"
        )
    }

    // MARK: Rule 2, the tiers' interim amounts

    func testATierStatesItselfOnceWithoutAnInterimAmount() {
        for (before, after) in [
            (
                "UAM Boost enacted; SMB equals 1.6; UAM Boost enacted; SMB equals 1.42;  insulinReq 3.2. Microbolusing 1.6U. ",
                "UAM Boost enacted; insulinReq 3.2. Microbolusing 1.6U. "
            ),
            ("UAM High Boost enacted; SMB equals 1;  insulinReq 4.32. ", "UAM High Boost enacted; insulinReq 4.32. "),
            ("Acceleration bolus triggered; SMB equals 1;  insulinReq 2. ", "Acceleration bolus triggered; insulinReq 2. "),
            ("Enhanced oref1 triggered; SMB equals 0.3;  insulinReq 0.9. ", "Enhanced oref1 triggered; insulinReq 0.9. "),
            (
                "Increased SMB as percentage of insulin required to 97.33%. SMB is 0.8;  insulinReq 1.5. ",
                "Increased SMB as percentage of insulin required to 97.33%; insulinReq 1.5. "
            )
        ] {
            XCTAssertEqual(readable(before), after, before)
        }
    }

    /// The UAM tier quotes its SMB and then the boost amount as "SMB equals" (AAPS writes the same). The SMB V1 asks
    /// for is its "Microbolusing", and the seam's own note quotes the SMB given to the pump.
    func testTheUAMBoostTierFromTheEngine() throws {
        let d = try run(fixture([160, 145, 138, 134, 131, 129, 127, 125, 123, 121], iob: 0))
        XCTAssertEqual(d.tier, "UAM_BOOST")
        XCTAssertTrue(
            d.v1.reason.contains(
                "UAM Boost enacted; SMB equals 2.2; UAM Boost enacted; SMB equals 1;  insulinReq 3.54; standardMaxBolus 0.5. "
                    + "Microbolusing 2.2U. "
            ),
            d.v1.reason
        )
        XCTAssertTrue(
            d.reason.contains("UAM Boost enacted; insulinReq 3.54; standardMaxBolus 0.5. Microbolusing 2.2U. "),
            d.reason
        )
        XCTAssertEqual(count(d.reason, "UAM Boost enacted"), 1)
        XCTAssertFalse(d.reason.contains("SMB equals"), d.reason)
        // every amount the reason gives as an SMB is V1's or the enacted one
        let v1Units = try XCTUnwrap(d.v1Units)
        let units = try XCTUnwrap(d.units)
        XCTAssertTrue(d.reason.contains("Microbolusing \(BoostCycle.fmt(v1Units))U. "), d.reason)
        XCTAssertTrue(d.reason.contains("V6-ACTIVE drove SMB \(BoostCycle.fmt(units))U "), d.reason)
    }

    // MARK: Rule 3, negative amounts

    /// Below target V1's insulinReq is negative and its regular tier's SMB with it; no SMB follows. The negative
    /// insulinReq is V1's meaning (insulin to take back) and stays.
    func testANegativeSMBIsNotShownAndANegativeInsulinReqStays() throws {
        let d = try run(fixture([118, 117, 116, 115, 114, 113, 112, 111, 110, 109], iob: 1))
        XCTAssertEqual(d.tier, "REGULAR_OREF1")
        XCTAssertNil(d.v1Units)
        XCTAssertTrue(
            d.v1.reason.contains("Regular oref1 triggered; SMB equals -0.1;  insulinReq -0.18; setting 30m low temp of 0U/h. "),
            d.v1.reason
        )
        XCTAssertTrue(
            d.reason.contains("Regular oref1 triggered; insulinReq -0.18; setting 30m low temp of 0U/h. "),
            d.reason
        )
    }

    func testANegativeRateReadsAsTheZeroV1Sets() {
        for (before, after) in [
            ("no temp, setting -0.4U/hr. ", "no temp, setting 0U/hr. "),
            ("temp 1 >~ req -0.4U/hr. ", "temp 1 >~ req 0U/hr. "),
            (
                "30m@1 > 2 * insulinReq. Setting temp basal of -1.25U/hr. ",
                "30m@1 > 2 * insulinReq. Setting temp basal of 0U/hr. "
            ),
            // V1's meaning: kept
            (
                "COB: 0, Dev: -12, BGI: -2.5, ISF: 50, minGuardBG -20 (IOB); IOB -0.8 < -0.67 and minDelta 2 > expectedDelta -1; ",
                "COB: 0, Dev: -12, BGI: -2.5, ISF: 50, minGuardBG -20 (IOB); IOB -0.8 < -0.67 and minDelta 2 > expectedDelta -1; "
            )
        ] {
            XCTAssertEqual(readable(before), after, before)
        }
    }

    // MARK: Rules 4–6, separators

    func testPartsAreSeparatedCleanly() {
        for (before, after) in [
            (
                "Dosing sensitivity: 45 using current BG;COB: 0, ISF: 50; ",
                "Dosing sensitivity: 45 using current BG; COB: 0, ISF: 50; "
            ),
            (
                "Waiting 1m 30s to microbolus again.Additional basal trigger currently set to false; ",
                "Waiting 1m 30s to microbolus again. Additional basal trigger currently set to false; "
            ),
            (
                "CGM is calibrating, in ??? state, or noise is highError: CGM data is unchanged for the past ~45m",
                "CGM is calibrating, in ??? state, or noise is high. Error: CGM data is unchanged for the past ~45m"
            ),
            ("UAMpredBG 120; ; Canceling temp at 57 m past the hour. ", "UAMpredBG 120; Canceling temp at 57 m past the hour. "),
            (
                "no temp, setting 1U/hr. . Setting neutral temp basal of 1U/hr",
                "no temp, setting 1U/hr. Setting neutral temp basal of 1U/hr"
            ),
            (
                "temp 1 < 1.5U/hr.  25m left and 1 ~ req 1.5U/hr: no temp required",
                "temp 1 < 1.5U/hr. 25m left and 1 ~ req 1.5U/hr: no temp required"
            ),
            ("a; b; b; c; ", "a; b; c; ")
        ] {
            XCTAssertEqual(readable(before), after, before)
        }
    }

    // MARK: Idempotence

    func testCleaningIsIdempotentAndLeavesACleanReasonAlone() throws {
        let clean = [
            "COB: 0, ISF: 50; Eventual BG 180 >= 100, insulinReq 1.2; setting 30m low temp of 0U/h. Microbolusing 0.7U. ",
            "COB: 0, Dev: 9, BGI: -2.5, ISF: 50, CR: 10, Target: 110, minPredBG 67, minGuardBG 65 (UAM), IOBpredBG 47; "
                + "Eventual BG 95 < 100, setting 1.12U/hr. ",
            "If current system time 1781524800000 is correct, then BG data is too old. The last BG data was read 20m ago at "
                + "1781523600000. Temp 0 <= current basal 1U/hr; doing nothing. ",
            " 120m left and 0 ~ req 0U/hr: no temp required",
            ""
        ]
        for text in clean {
            XCTAssertEqual(readable(text), text)
        }
        var engine: [String] = []
        for (glucose, iob) in [
            ([160, 145, 138, 134, 131, 129, 127, 125, 123, 121], Decimal(0)),
            ([118, 117, 116, 115, 114, 113, 112, 111, 110, 109], 1),
            ([100, 101, 102, 103, 104, 105, 106, 107, 108, 109], 0),
            ([190, 175, 165, 158, 153, 150, 148, 146, 144, 142], 0),
            ([250, 240, 230, 220, 210, 200, 190, 180, 170, 160], 0)
        ] {
            engine.append(try run(fixture(glucose, iob: iob)).v1.reason)
        }
        for text in engine {
            let once = readable(text)
            XCTAssertEqual(readable(once), once)
            XCTAssertFalse(once.contains("lowSuspend"), once)
            XCTAssertFalse(once.contains("SMB equals"), once)
            XCTAssertFalse(once.contains("  "), once)
            XCTAssertNil(once.range(of: #";\S"#, options: .regularExpression), once)
        }
    }

    // MARK: SMBs off

    /// SMBs off by an override with the gate open: V6 runs with its SMB pre-check off (a hard gate), so its meal
    /// state moves on and its dose is 0; V1 gives no SMB either.
    func testSMBsOffSaysWhatTheMealEngineDid() throws {
        var f = fixture([160, 145, 138, 134, 131, 129, 127, 125, 123, 121], iob: 0)
        var variables = BoostFixture.overrideVariables(percentage: 100)
        variables.smbIsOff = true
        f.dynamicVariables = variables
        let override = try run(f)
        XCTAssertTrue(override.boostActive)
        XCTAssertFalse(override.microBolusAllowed)
        XCTAssertFalse(override.smbPreferencesOff)
        XCTAssertFalse(override.v6Drove)
        XCTAssertNil(override.units)
        XCTAssertEqual(override.v6FinalDose, 0)
        XCTAssertTrue(
            override.reason.hasSuffix("V6 override skipped (SMBs off, state=\(override.v6State.rawValue)) — base SMB 0U; "),
            override.reason
        )

        // the same from iAPS's own switch
        f.dynamicVariables = BoostFixture.neutralVariables
        var inputs = f.inputs
        inputs.microBolusAllowed = false
        let off = try run(f, inputs)
        XCTAssertTrue(off.reason.contains("V6 override skipped (SMBs off, state="), off.reason)

        // the preferences: their own tag, no second note
        f.smbAlways = false
        f.smbWithCOB = false
        f.smbAfterCarbs = false
        let prefs = try run(f)
        XCTAssertTrue(prefs.reason.contains(BoostDecision.smbPreferencesOffTag), prefs.reason)
        XCTAssertFalse(prefs.reason.contains("SMBs off"), prefs.reason)
    }
}
