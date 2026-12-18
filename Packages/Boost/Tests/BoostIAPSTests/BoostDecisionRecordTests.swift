@testable import BoostIAPS
import XCTest

final class BoostDecisionRecordTests: XCTestCase {
    private func rising() throws -> BoostDecision {
        var f = BoostFixture()
        f.glucose = [250, 240, 230, 220, 210, 200, 190, 180, 170, 160]
        f.iob = 0
        f.activity = 0
        f.lastBolusMinutesAgo = nil
        return try BoostCycle.run(f.inputs, settings: BoostSettings(), state: .initial).decision
    }

    func testARecordCarriesTheDecision() throws {
        let decision = try rising()
        let enacted = BoostDecisionRecord.Dose(units: 0.3, rate: 1.2, duration: 30)
        let r = BoostDecisionRecord(date: BoostFixture.noon, mode: .logOnly, decision: decision, enacted: enacted)
        XCTAssertEqual(r.time, 1_781_524_800)
        XCTAssertEqual(r.boost?.units, decision.units.map { ($0 * 1000).rounded() / 1000 })
        XCTAssertEqual(r.tier, decision.tier)
        XCTAssertEqual(r.glucose, 250)
        XCTAssertEqual(r.delta, 10)
        XCTAssertEqual(r.v6State, decision.v6State.rawValue)
        XCTAssertNil(r.gateClosedBy)
        XCTAssertEqual(r.reason, decision.reason)
        XCTAssertEqual(r.smbDiffers, abs((r.boost?.units ?? 0) - 0.3) > 0.0005)

        let decoded = try JSONDecoder().decode(BoostDecisionRecord.self, from: JSONEncoder().encode(r))
        XCTAssertEqual(decoded, r)
    }

    func testDosingRecordsNeverDifferAndErrorsKeepTheMessage() throws {
        let dosing = BoostDecisionRecord(date: BoostFixture.noon, mode: .dosing, decision: try rising(), enacted: nil)
        XCTAssertFalse(dosing.smbDiffers)
        let failed = BoostDecisionRecord(
            date: BoostFixture.noon, mode: .stoodDown, error: "nonFinite(glucose)",
            enacted: .init(units: 0.5, rate: nil, duration: nil)
        )
        XCTAssertEqual(failed.error, "nonFinite(glucose)")
        XCTAssertNil(failed.boost)
        XCTAssertTrue(failed.smbDiffers)
        XCTAssertFalse(failed.dosed)
    }

    /// The history file's size: one entry per 5-minute cycle for 7 days.
    func testAnEntryIsCompact() throws {
        let r = BoostDecisionRecord(
            date: BoostFixture.noon, mode: .logOnly, decision: try rising(),
            enacted: .init(units: 0.3, rate: 1.2, duration: 30)
        )
        let bytes = try JSONEncoder().encode(r).count
        let reasonBytes = r.reason.utf8.count
        print("BoostDecisionRecord: \(bytes) bytes, of which reason \(reasonBytes); 7 days × 288 = \(bytes * 2016 / 1024) KiB")
        XCTAssertLessThan(bytes - reasonBytes, 600)
        XCTAssertLessThanOrEqual(r.reason.count, BoostDecisionRecord.maxReasonLength + 1)
    }

    func testTheReasonIsBounded() {
        let long = String(repeating: "x", count: 5000)
        let r = BoostDecisionRecord(date: BoostFixture.noon, mode: .dosing, error: long, enacted: nil)
        XCTAssertEqual(r.error?.count, BoostDecisionRecord.maxReasonLength + 1)
    }

    func testRetentionByAgeAndCount() {
        let now = BoostFixture.noon
        func record(_ minutesAgo: Double) -> BoostDecisionRecord {
            BoostDecisionRecord(date: now.addingTimeInterval(-minutesAgo * 60), mode: .dosing, error: "", enacted: nil)
        }
        let records = [record(10), record(7 * 1440 + 1), record(5), record(7 * 1440 - 1)]
        let kept = BoostDecisionHistory.pruned(records, now: now)
        XCTAssertEqual(kept.map(\.time), [record(5), record(10), record(7 * 1440 - 1)].map(\.time))
        let many = (0 ..< BoostDecisionHistory.maxCount + 10).map { record(Double($0) / 10) }
        XCTAssertEqual(BoostDecisionHistory.pruned(many, now: now).count, BoostDecisionHistory.maxCount)
    }

    func testCSVAndJSONExport() throws {
        var r = BoostDecisionRecord(
            date: BoostFixture.noon, mode: .logOnly, decision: try rising(),
            enacted: .init(units: 0.3, rate: nil, duration: nil)
        )
        r.reason = "a, \"quoted\"\nline"
        let csv = BoostDecisionRecord.csv([r])
        let lines = csv.split(separator: "\n", omittingEmptySubsequences: false)
        XCTAssertTrue(
            lines[0]
                .hasPrefix("time,mode,enacted_by,iaps_run,iaps_smb,iaps_rate,iaps_duration,boost_enacted,boost_smb")
        )
        XCTAssertTrue(csv.contains("\"a, \"\"quoted\"\"\nline\""))
        XCTAssertTrue(csv.contains(",log only,iAPS,true,0.3,,,false,"))

        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: BoostDecisionRecord.json([r])) as? [[String: Any]])
        XCTAssertEqual(json.count, 1)
        XCTAssertEqual(json[0]["enacted_by"] as? String, "iAPS")
        XCTAssertEqual(json[0]["iaps_smb"] as? Double, 0.3)
        XCTAssertNil(json[0]["iaps_rate"])
        XCTAssertEqual(json[0]["boost_minus_iaps_smb"] as? Double, r.smbDifference)
        XCTAssertEqual(json[0]["glucose_mgdl"] as? Double, 250)
        XCTAssertEqual(json[0]["mode"] as? String, "log only")
    }

    // MARK: Who did what

    private func record(
        _ mode: BoostDecisionRecord.Mode,
        boost: BoostDecisionRecord.Dose?,
        iaps: BoostDecisionRecord.Dose?
    ) throws
        -> BoostDecisionRecord
    {
        var r = BoostDecisionRecord(date: BoostFixture.noon, mode: mode, decision: try rising(), enacted: iaps)
        r.boost = boost
        return r
    }

    func testBoostDosingSaysIAPSDidNotRun() throws {
        let r = try record(.dosing, boost: .init(units: 0.4, rate: 1.2, duration: 30), iaps: nil)
        XCTAssertEqual(r.enactedBy, .boost)
        XCTAssertEqual(r.enactedLine, "Enacted by Boost: SMB 0.40 U · temp 1.20 U/h × 30 min")
        XCTAssertEqual(r.otherLine, "iAPS not run")
        XCTAssertNil(r.iapsDose)
        XCTAssertNil(r.boostWouldHave)
        XCTAssertNil(r.differenceSentence)
        XCTAssertTrue(r.summaryLine.hasPrefix("Enacted by Boost: SMB 0.40 U · temp 1.20 U/h × 30 min | iAPS not run | tier "))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: BoostDecisionRecord.json([r])) as? [[String: Any]])
        XCTAssertEqual(json[0]["enacted_by"] as? String, "Boost")
        XCTAssertEqual(json[0]["iaps_run"] as? Bool, false)
        XCTAssertNil(json[0]["iaps_smb"])
        XCTAssertNil(json[0]["boost_minus_iaps_smb"])
    }

    func testLogOnlyMarksBoostAsComputedOnly() throws {
        let r = try record(
            .logOnly,
            boost: .init(units: 0.7, rate: 1.2, duration: 30),
            iaps: .init(units: 0.3, rate: nil, duration: nil)
        )
        XCTAssertEqual(r.enactedBy, .iAPS)
        XCTAssertEqual(r.enactedLine, "Enacted by iAPS: SMB 0.30 U · temp unchanged")
        XCTAssertEqual(r.otherLine, "Boost would have: SMB 0.70 U · temp 1.20 U/h × 30 min (SMB +0.40 U, temp set)")
        XCTAssertEqual(r.smbDifference, 0.4)
        XCTAssertEqual(
            r.differenceSentence,
            "Boost would have given 0.40 U more SMB, and a temp of 1.20 U/h × 30 min instead of leaving the temp unchanged."
        )

        let less = try record(
            .stoodDown,
            boost: .init(units: nil, rate: 0.5, duration: 30),
            iaps: .init(units: 0.2, rate: 0.8, duration: 30)
        )
        XCTAssertEqual(less.enactedLine, "Enacted by iAPS: SMB 0.20 U · temp 0.80 U/h × 30 min")
        XCTAssertEqual(less.differenceShort, "SMB -0.20 U, temp -0.30 U/h")
        XCTAssertEqual(
            less.differenceSentence,
            "Boost would have given 0.20 U less SMB, and a temp of 0.50 U/h × 30 min instead of a temp of 0.80 U/h × 30 min."
        )

        let same = try record(
            .logOnly,
            boost: .init(units: 0.2, rate: nil, duration: nil),
            iaps: .init(units: 0.2, rate: nil, duration: nil)
        )
        XCTAssertNil(same.differenceShort)
        XCTAssertEqual(same.differenceSentence, "Boost would have given the same SMB and the same temp.")
        XCTAssertEqual(same.otherLine, "Boost would have: SMB 0.20 U · temp unchanged")
    }

    func testFailedDecisionsSayWhoHadNone() {
        let dosing = BoostDecisionRecord(date: BoostFixture.noon, mode: .dosing, error: "emptyIOB", enacted: nil)
        XCTAssertNil(dosing.enactedBy)
        XCTAssertEqual(dosing.enactedLine, "Nothing enacted: Boost had no decision, the loop cycle failed")
        XCTAssertEqual(
            dosing.summaryLine,
            "Nothing enacted: Boost had no decision, the loop cycle failed | iAPS not run; Boost: emptyIOB"
        )
        let logged = BoostDecisionRecord(
            date: BoostFixture.noon, mode: .logOnly, error: "emptyIOB", enacted: .init(units: 0.3, rate: nil, duration: nil)
        )
        XCTAssertEqual(
            logged.summaryLine,
            "Enacted by iAPS: SMB 0.30 U · temp unchanged | Boost would have: no decision (emptyIOB)"
        )
    }

    /// Entries written before the actor wording still load.
    func testOldEntriesStillDecode() throws {
        let line = #"{"t":1781524800,"m":"l","e":{"u":0.3},"b":{"u":0.5,"r":1,"d":30},"ti":"UAM_BOOST","rs":"x"}"#
        let r = try JSONDecoder().decode(BoostDecisionRecord.self, from: Data(line.utf8))
        XCTAssertEqual(r.enactedBy, .iAPS)
        XCTAssertEqual(r.otherLine, "Boost would have: SMB 0.50 U · temp 1.00 U/h × 30 min (SMB +0.20 U, temp set)")
        // from before the ISF chain was kept: none shown
        let dosing = #"{"t":1781524800,"m":"d","b":{"u":0.5},"ti":"UAM_BOOST","is":37,"en":["activity inactive 130%"],"rs":"x"}"#
        let old = try JSONDecoder().decode(BoostDecisionRecord.self, from: Data(dosing.utf8))
        XCTAssertEqual(old.isf, 37)
        XCTAssertNil(old.profileISF)
        XCTAssertNil(old.sensitivityRatio)
        XCTAssertNil(old.sensitivitySource)
        XCTAssertNil(old.profilePercent)
        XCTAssertNil(old.profileBasal)
        XCTAssertNil(old.isfChain(mgdl))
        XCTAssertNil(old.basalChain)
        // the tag is not read for the percent
        XCTAssertNil(old.activityProfileText)
    }

    private let mgdl: (Double, Bool) -> String = { value, unit in
        BoostDecisionRecord.numberText(value) + (unit ? " mg/dL" : "")
    }

    private let mmol: (Double, Bool) -> String = { value, unit in
        String(format: "%.1f", value * 0.0555) + (unit ? " mmol/L" : "")
    }

    func testTheISFAndBasalChains() {
        var r = BoostDecisionRecord(date: BoostFixture.noon, mode: .dosing, error: "", enacted: nil)
        r.error = nil
        r.isf = 37
        r.profileISF = 54
        r.sensitivityRatio = 1.12
        r.sensitivitySource = .dynamicISF
        r.profilePercent = 130
        r.profileCause = "inactive"
        r.profileBasal = 0.8
        r.dosingBasal = 1.04
        XCTAssertEqual(r.isfChain(mgdl), "54 → 37 mg/dL (dynamic ISF ratio 1.12, inactive 130%)")
        XCTAssertEqual(r.isfChain(mmol), "3.0 → 2.1 mmol/L (dynamic ISF ratio 1.12, inactive 130%)")
        XCTAssertEqual(r.basalChain, "0.80 → 1.04 U/h (inactive 130%)")
        XCTAssertEqual(r.activityProfileText, "inactive 130%")

        // no profile %: the ratio alone, the basal alone
        r.profilePercent = nil
        r.profileCause = nil
        r.isf = 48.2
        r.dosingBasal = 0.8
        XCTAssertEqual(r.isfChain(mgdl), "54 → 48.2 mg/dL (dynamic ISF ratio 1.12)")
        XCTAssertEqual(r.basalChain, "0.80 U/h")
        XCTAssertNil(r.activityProfileText)
        r.sensitivitySource = .autosens
        XCTAssertEqual(r.isfChain(mgdl), "54 → 48.2 mg/dL (autosens ratio 1.12)")
        r.sensitivitySource = .tempTarget
        XCTAssertEqual(r.isfChain(mgdl), "54 → 48.2 mg/dL (temp target ratio 1.12)")
        r.sensitivitySource = .unclear
        XCTAssertEqual(r.isfChain(mgdl), "54 → 48.2 mg/dL (ratio 1.12)")

        // nothing changed it: the dosing ISF alone
        r.sensitivityRatio = 1
        r.isf = 54
        XCTAssertEqual(r.isfChain(mgdl), "54 mg/dL")
        r.sensitivityRatio = nil
        XCTAssertEqual(r.isfChain(mgdl), "54 mg/dL")

        // the profile % alone
        r.profilePercent = 80
        r.profileCause = "lightAerobic"
        r.isf = 67.5
        XCTAssertEqual(r.isfChain(mgdl), "54 → 67.5 mg/dL (active 80%)")
        XCTAssertEqual(r.activityProfileText, "active 80%")
    }

    func testARecordKeepsTheActivityProfileChain() throws {
        var f = BoostFixture()
        f.glucose = [250, 240, 230, 220, 210, 200, 190, 180, 170, 160]
        f.iob = 0
        f.activity = 0
        f.lastBolusMinutesAgo = nil
        f.steps = .counts(BoostStepCounts(steps5: 0, steps15: 0, steps30: 0, steps60: 100, today: 3000))
        var stepsOn = BoostSettings()
        stepsOn.useSteps = true
        let decision = try BoostCycle.run(f.inputs, settings: stepsOn, state: .initial).decision
        let r = BoostDecisionRecord(date: BoostFixture.noon, mode: .dosing, decision: decision, enacted: nil)
        XCTAssertEqual(r.profileISF, 50)
        XCTAssertEqual(r.sensitivityRatio, 1)
        XCTAssertEqual(r.sensitivitySource, .autosens)
        XCTAssertEqual(r.profilePercent, 130)
        XCTAssertEqual(r.profileCause, "inactive")
        XCTAssertEqual(r.isf, 38.5)
        XCTAssertEqual(r.profileBasal, 1)
        XCTAssertEqual(r.dosingBasal, 1.3)
        XCTAssertEqual(r.isfChain(mgdl), "50 → 38.5 mg/dL (inactive 130%)")
        XCTAssertEqual(r.basalChain, "1.00 → 1.30 U/h (inactive 130%)")
        let decoded = try JSONDecoder().decode(BoostDecisionRecord.self, from: JSONEncoder().encode(r))
        XCTAssertEqual(decoded, r)
        // without steps: no percent kept
        let plain = BoostDecisionRecord(
            date: BoostFixture.noon, mode: .dosing,
            decision: try BoostCycle.run(f.inputs, settings: BoostSettings(), state: .initial).decision, enacted: nil
        )
        XCTAssertNil(plain.profilePercent)
        XCTAssertNil(plain.profileCause)
        XCTAssertEqual(plain.basalChain, "1.00 U/h")
    }

    func testBoostSMBFiltersByMode() throws {
        let logged = try record(
            .logOnly,
            boost: .init(units: 0.4, rate: nil, duration: nil),
            iaps: .init(units: 0, rate: nil, duration: nil)
        )
        XCTAssertTrue(logged.dosed)
        XCTAssertFalse(logged.boostDosed)
        let dosing = try record(.dosing, boost: .init(units: 0.4, rate: nil, duration: nil), iaps: nil)
        XCTAssertTrue(dosing.dosed)
        XCTAssertTrue(dosing.boostDosed)
        let none = try record(.logOnly, boost: .init(units: 0, rate: 1, duration: 30), iaps: nil)
        XCTAssertFalse(none.dosed)
    }
}
