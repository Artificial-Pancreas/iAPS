import Foundation
import OrefModels

typealias CarbsEntry = OrefModels.CarbsEntry

extension CarbsEntry: JSON {}

extension CarbsEntry {
    static let manual = "iAPS"
    static let watch = "iAPS Watch"
    static let remote = "Nightscout operator"
    static let appleHealth = "applehealth"
    static let shortcut = "iAPS shortcut"

    private static let localSources: Set<String> = [manual, watch, remote, shortcut]
}

extension CarbsEntry {
    var isEmpty: Bool {
        carbs == 0 && fat == 0 && protein == 0 &&
            fiber == 0 && micronutrient?.allSatisfy { $0.amount == 0 } ?? true
    }

    var isLocallyEntered: Bool {
        guard let enteredBy else { return false }
        return Self.localSources.contains(enteredBy)
    }

    var isSyncableMeal: Bool {
        isFPU != true
            && isLocallyEntered
            && (carbs > 0 || (fat ?? 0) > 0 || (protein ?? 0) > 0)
    }
}

/// A downloaded carbs entry that fails to decode is left out, not the whole download
struct LossyCarbsEntry: Decodable, Sendable {
    let entry: CarbsEntry?

    init(from decoder: Decoder) throws {
        entry = try? CarbsEntry(from: decoder)
    }
}
