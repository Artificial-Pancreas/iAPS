import Foundation
import OrefModels

typealias CarbRatios = OrefModels.CarbRatios
typealias CarbRatioEntry = OrefModels.CarbRatioEntry
typealias CarbUnit = OrefModels.CarbUnit

extension CarbRatios: JSON {}
extension CarbRatioEntry: JSON {}
extension CarbUnit: JSON {}

extension CarbRatios {
    static let initial = CarbRatios(units: .grams, schedule: [CarbRatioEntry(start: "00:00:00", offset: 0, ratio: 10)])
}
