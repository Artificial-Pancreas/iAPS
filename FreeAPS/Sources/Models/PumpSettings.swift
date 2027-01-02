import Foundation
import OrefModels

typealias PumpSettings = OrefModels.PumpSettings

extension PumpSettings: JSON {}

extension PumpSettings {
    static let defaultValue = PumpSettings(insulinActionCurve: 6, maxBolus: 10, maxBasal: 4)
}
