import Foundation
import OrefModels

typealias InsulinSensitivities = OrefModels.InsulinSensitivities
typealias InsulinSensitivityEntry = OrefModels.InsulinSensitivityEntry

extension InsulinSensitivities: JSON {}
extension InsulinSensitivityEntry: JSON {}

extension InsulinSensitivities {
    static let initial = InsulinSensitivities(
        units: .mmolL,
        userPreferredUnits: .mmolL,
        sensitivities: [InsulinSensitivityEntry(sensitivity: 3.0, offset: 0, start: "00:00:00")]
    )
}
