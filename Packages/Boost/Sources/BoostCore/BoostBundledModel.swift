import Foundation

/// The two Boost tree models shipped as resources of this package. Not part of the upstream port:
/// app code cannot reach `Bundle.module`, so the package exposes the load here.
public enum BoostBundledModel: String, CaseIterable, Sendable {
    /// v12 hypo-risk model, 53 features (`BoostMlFeatureBuilder`).
    case hypoRisk = "hypo_risk_model"
    /// Meal-likelihood model, 8 features.
    case mealLikelihood = "meal_likelihood_model"

    public func load() throws -> BoostTreeModel {
        guard let url = Bundle.module.url(forResource: rawValue, withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: "\(rawValue).json"])
        }
        return try BoostTreeModel.from(jsonData: Data(contentsOf: url))
    }
}
