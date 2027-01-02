@testable import BoostIAPS
import SwiftUI
import XCTest

final class BoostLegendTests: XCTestCase {
    func testEveryBandKindInDrawingOrder() {
        XCTAssertEqual(BoostLegend.bandRows.map(\.kind), BoostChartTimeline.Kind.allCases)
    }

    /// Every colour the band uses is explained on the strip's side too.
    func testEveryStripCategoryAndEveryBandColour() {
        let categories = BoostLegend.stripRows.map(\.category)
        XCTAssertEqual(categories, BoostHourStrip.Category.allCases)
        for kind in BoostChartTimeline.Kind.allCases {
            XCTAssertTrue(categories.contains(kind.category), "\(kind)")
        }
    }

    /// The samples are the band's own geometry: each kind's thickness, centred, the limited kind in dashes.
    func testSamplesUseTheBandGeometry() {
        for kind in BoostChartTimeline.Kind.allCases {
            let rect = BoostLegend.samplePath(kind).boundingRect
            XCTAssertEqual(rect.width, BoostLegend.sampleWidth, accuracy: 0.001, "\(kind)")
            XCTAssertEqual(rect.height, kind.thickness, accuracy: 0.001, "\(kind)")
            XCTAssertEqual(rect.midY, BoostChartTimeline.bandHeight / 2, accuracy: 0.001, "\(kind)")
            var subpaths = 0
            BoostLegend.samplePath(kind).forEach { if case .closeSubpath = $0 { subpaths += 1 } }
            let bar = BoostChartTimeline.Bar(x0: 0, x1: BoostLegend.sampleWidth, kind: kind)
            XCTAssertEqual(subpaths, BoostChartTimeline.segments(bar).count, "\(kind)")
        }
        // 48 pt: 0–6, 9–15, 18–24, 27–33, 36–42, 45–48
        XCTAssertEqual(BoostChartTimeline.segments(.init(x0: 0, x1: BoostLegend.sampleWidth, kind: .limited)).count, 6)
    }
}
