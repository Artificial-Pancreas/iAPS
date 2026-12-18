@testable import BoostCore
import XCTest

/// Not part of the upstream port: checks the model resources are bundled and decode.
final class BoostBundledModelTests: XCTestCase {
    func testBundledModelsLoad() throws {
        let hypo = try BoostBundledModel.hypoRisk.load()
        XCTAssertEqual(hypo.featureNames.count, 53)
        XCTAssertEqual(hypo.trees.count, 100)
        let meal = try BoostBundledModel.mealLikelihood.load()
        XCTAssertEqual(meal.featureNames.count, 8)
        XCTAssertEqual(meal.trees.count, 50)
        let p = meal.predict(Array(repeating: 0, count: 8))
        XCTAssertTrue((0 ... 1).contains(p))
    }
}
