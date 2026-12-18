@testable import FreeAPS
import OrefCore
import XCTest

final class BasalProfileEditorRatesTests: XCTestCase {
    private typealias Rates = BasalProfileEditor.Rates

    private func decimals(_ text: String) -> [Decimal] {
        text.split(separator: " ").map { Decimal(string: String($0))! }
    }

    // MARK: - The rates offered

    func testRatesUnderTheMinimumAreNotOffered() {
        XCTAssertEqual(Rates.offered(from: decimals("0 0.005 0.01 0.05 0.1 30")), decimals("0.01 0.05 0.1 30"))
    }

    /// Omnipod DASH and Dana list 0 U/h first, then every 0.05 U/h step.
    func testZeroOfAPumpsListIsNotOffered() {
        let supported = (0 ... 600).map { Decimal(Double($0) / 20) }
        let offered = Rates.offered(from: supported)
        XCTAssertEqual(offered.count, 600)
        XCTAssertEqual(offered.first, Decimal(Double(1) / 20))
        XCTAssertTrue(offered.allSatisfy(ProfileLookup.isSupportedBasalRate))
    }

    func testAListWithoutSuchRatesIsOfferedWhole() {
        let supported = decimals("0.025 0.05 0.075 35")
        XCTAssertEqual(Rates.offered(from: supported), supported)
    }

    func testTheMinimumItselfIsOffered() {
        XCTAssertEqual(Rates.offered(from: [Decimal(ProfileLookup.minimumBasalRate)]).count, 1)
    }

    // MARK: - A stored rate among them

    func testStoredRateThatIsOfferedIsShownAsItIs() {
        let position = Rates.position(of: Decimal(string: "0.1")!, in: decimals("0.05 0.1 0.15"))
        XCTAssertEqual(position.index, 1)
        XCTAssertFalse(position.replaced)
    }

    func testStoredRateUnderTheMinimumIsReplacedByTheLowestOffered() {
        for stored in decimals("0 0.005 0.0099 -1") {
            let position = Rates.position(of: stored, in: decimals("0.05 0.1 0.15"))
            XCTAssertEqual(position.index, 0, "\(stored)")
            XCTAssertTrue(position.replaced, "\(stored)")
        }
    }

    func testTheLowestOfferedRateIsFoundInAnUnsortedList() {
        let position = Rates.position(of: 0, in: decimals("0.1 0.15 0.05 0.2"))
        XCTAssertEqual(position.index, 2)
        XCTAssertTrue(position.replaced)
    }

    /// A rate a schedule may have, only not on this pump's list: no replacement is reported.
    func testStoredRateThatIsAllowedButNotOfferedIsNotReportedAsReplaced() {
        let position = Rates.position(of: Decimal(string: "0.025")!, in: decimals("0.05 0.1 0.15"))
        XCTAssertEqual(position.index, 0)
        XCTAssertFalse(position.replaced)
    }

    /// What the editor does with a stored schedule that has a 0 U/h entry: nothing under the minimum is left
    /// in what it would save.
    func testAStoredScheduleWithAZeroEntryCannotBeSavedAsItIs() {
        let supported = (0 ... 600).map { Decimal(Double($0) / 20) }
        let stored = decimals("0.5 0 0.5")
        let offered = Rates.offered(from: supported)
        let positions = stored.map { Rates.position(of: $0, in: offered) }

        XCTAssertEqual(positions.map(\.replaced), [false, true, false])
        let shown = positions.map { offered[$0.index] }
        XCTAssertEqual(shown, [Decimal(string: "0.5")!, Decimal(Double(1) / 20), Decimal(string: "0.5")!])
        let schedule = shown.enumerated().map { BasalProfileEntry(start: "", minutes: $0.offset * 120, rate: $0.element) }
        XCTAssertFalse(ProfileLookup.hasBasalRateBelowMinimum(schedule))
    }
}
