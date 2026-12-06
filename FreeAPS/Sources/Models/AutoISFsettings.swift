import Foundation
import OrefModels

typealias AutoISFsettings = OrefModels.AutoISFsettings

extension AutoISFsettings: JSON {}

extension AutoISFsettings {
    var ketoProtectSettings: KetoProtectSettings {
        KetoProtectSettings(
            ketoProtect: ketoProtect,
            variableKetoProtect: variableKetoProtect,
            ketoProtectBasalPercent: ketoProtectBasalPercent,
            ketoProtectAbsolut: ketoProtectAbsolut,
            ketoProtectBasalAbsolut: ketoProtectBasalAbsolut
        )
    }
}

struct KetoProtectSettings {
    let ketoProtect: Bool
    let variableKetoProtect: Bool
    let ketoProtectBasalPercent: Decimal
    let ketoProtectAbsolut: Bool
    let ketoProtectBasalAbsolut: Decimal
}
