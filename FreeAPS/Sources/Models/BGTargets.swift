import Foundation
import OrefModels

typealias BGTargets = OrefModels.BGTargets
typealias BGTargetEntry = OrefModels.BGTargetEntry

extension BGTargets: JSON {}
extension BGTargetEntry: JSON {}

extension BGTargets {
    static let initial = BGTargets(
        units: .mmolL,
        userPreferredUnits: .mmolL,
        targets: [BGTargetEntry(low: 5.5, high: 5.5, start: "00:00:00", offset: 0)]
    )
}
