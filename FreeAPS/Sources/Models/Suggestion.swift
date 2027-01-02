import Foundation
import OrefModels

typealias Suggestion = OrefModels.Suggestion
typealias SuggestionExtraFields = OrefModels.SuggestionExtraFields
typealias Predictions = OrefModels.Predictions

extension Suggestion: JSON {}
extension SuggestionExtraFields: JSON {}
extension Predictions: JSON {}

extension Suggestion {
    var reasonParts: [String] {
        reason.components(separatedBy: "; ").first?.components(separatedBy: ", ") ?? []
    }

    var reasonConclusion: String {
        reason.components(separatedBy: "; ").last ?? ""
    }
}
