@testable import BoostIAPS
import XCTest

final class BoostHistoryStyleTests: XCTestCase {
    private let now = BoostFixture.noon

    private func record(
        _ mode: BoostDecisionRecord.Mode,
        units: Double? = 0.4,
        edit: (inout BoostDecisionRecord) -> Void = { _ in }
    ) -> BoostDecisionRecord {
        var r = BoostDecisionRecord(
            date: now, mode: mode, error: "",
            enacted: mode == .dosing ? nil : .init(units: 0.1, rate: 0.8, duration: 30)
        )
        r.error = nil
        r.boost = .init(units: units, rate: 1.2, duration: 30)
        r.tier = "UAM_BOOST"
        r.v6State = "OBSERVING"
        r.glucose = 140
        edit(&r)
        return r
    }

    private var all: [BoostDecisionRecord] {
        [
            record(.dosing),
            record(.dosing, units: 0),
            record(.dosing) {
                $0.error = "emptyIOB"
                $0.boost = nil
            },
            // a failed cycle never counts as given, even with a dose on the record
            record(.dosing) { $0.error = "emptyIOB" },
            record(.dosing, units: 0) { $0.nightMode = true },
            record(.stoodDown),
            record(.logOnly)
        ]
    }

    func testWhichEntriesEachStyleLists() {
        XCTAssertEqual(
            all.filter(BoostHistoryStyle.boostOnly.lists).map(\.mode),
            [.dosing, .dosing, .dosing, .dosing, .dosing, .stoodDown]
        )
        XCTAssertEqual(all.filter(BoostHistoryStyle.comparison.lists).count, all.count)
        XCTAssertEqual(BoostHistoryStyle(boostEnabled: true), .boostOnly)
        XCTAssertEqual(BoostHistoryStyle(boostEnabled: false), .comparison)
    }

    func testFilters() {
        XCTAssertEqual(BoostHistoryStyle.boostOnly.filters, [.all, .smbGiven, .blocked])
        XCTAssertEqual(BoostHistoryStyle.comparison.filters, [.all, .differs, .dosed, .boostSMB])
        let listed = all.filter(BoostHistoryStyle.boostOnly.lists)
        // the stood-down cycle's SMB was Boost's computed one, not given
        XCTAssertEqual(listed.filter(BoostHistoryFilter.smbGiven.includes).count, 1)
        let blocked = listed.filter(BoostHistoryFilter.blocked.includes)
        XCTAssertEqual(blocked.map(\.blockedReason), ["no decision", "no decision", "night mode"])
    }

    func testCleanRowsHaveNoIAPS() {
        for r in all.filter(BoostHistoryStyle.boostOnly.lists) {
            let row = r.cleanRow
            let detail = r.cleanDetail
            let text = [row.headline, row.detail, row.blocked, detail.decisionTitle, detail.note]
                .compactMap { $0 }.joined(separator: " ")
            XCTAssertFalse(text.contains("iAPS"), text)
            XCTAssertFalse(text.contains("Enacted by"), text)
            XCTAssertFalse(detail.sections.flatMap(\.fields).contains { $0.hasPrefix("iaps") || $0 == "enacted_by" })
        }
    }

    func testCleanDecisionRow() {
        let row = record(.dosing).cleanRow
        XCTAssertEqual(row.kind, .decision)
        XCTAssertEqual(row.headline, "SMB 0.40 U · temp 1.20 U/h × 30 min")
        XCTAssertEqual(row.detail, "tier UAM_BOOST · meal state OBSERVING")
        XCTAssertNil(row.blocked)
        XCTAssertEqual(record(.dosing, units: 0) { $0.nightMode = true }.cleanRow.blocked, "night mode")
        let detail = record(.dosing).cleanDetail
        XCTAssertEqual(detail.decisionTitle, "Decision")
        XCTAssertEqual(detail.dose?.units, 0.4)
        XCTAssertEqual(detail.sections.map(\.title), ["Context", "Boost internals"])
        XCTAssertTrue(detail.showsReason)
    }

    func testFailedAndStoodDown() {
        let failed = record(.dosing) { $0.error = "emptyIOB" }.cleanRow
        XCTAssertEqual(failed.kind, .failed)
        XCTAssertEqual(failed.headline, "No decision")
        let down = record(.stoodDown).cleanRow
        XCTAssertEqual(down, BoostCleanRow(kind: .quiet, headline: "Stood down (Auto ISF)", detail: nil, blocked: nil))
        let downDetail = record(.stoodDown).cleanDetail
        XCTAssertNil(downDetail.dose)
        XCTAssertFalse(downDetail.showsReason)
        XCTAssertEqual(downDetail.sections.flatMap(\.fields), ["time", "mode", "glucose_mgdl", "delta_mgdl"])
    }
}
