import CoreData
import Foundation

// a snapshot (DTO) of a CoreData Override entity
// entities are not safe to send across actor/thread boundaries (not Sendable), this snapshot is
struct OverrideSnapshot: Sendable, Equatable {
    let id: String
    let advancedSettings: Bool
    let basal: Bool
    let cr: Bool
    let date: Date?
    let duration: Decimal?
    let enabled: Bool
    let end: Decimal?
    let endWIthNewCarbs: Bool
    let glucoseOverrideThreshold: Decimal?
    let glucoseOverrideThresholdActive: Bool
    let glucoseOverrideThresholdActiveDown: Bool
    let glucoseOverrideThresholdDown: Decimal?
    let indefinite: Bool
    let isf: Bool
    let isfAndCr: Bool
    let isPreset: Bool
    let maxIOB: Decimal?
    let overrideAutoISF: Bool
    let overrideMaxIOB: Bool
    let percentage: Double
    let smbIsAlwaysOff: Bool
    let smbIsOff: Bool
    let smbMinutes: Decimal?
    let start: Decimal?
    let target: Decimal?
    let uamMinutes: Decimal?
    /// id of the preset to activate when this override runs to completion
    let succeeding: String?

    let aisf: AutoISFsettings?
}

extension OverrideSnapshot {
    static func create(from override: Override, aisf: AutoISFsettings?) -> OverrideSnapshot? {
        guard let id = override.id else { return nil }
        return OverrideSnapshot(
            id: id,
            advancedSettings: override.advancedSettings,
            basal: override.basal,
            cr: override.cr,
            date: override.date,
            duration: override.duration?.decimalValue,
            enabled: override.enabled,
            end: override.end?.decimalValue,
            endWIthNewCarbs: override.endWIthNewCarbs,
            glucoseOverrideThreshold: override.glucoseOverrideThreshold?.decimalValue,
            glucoseOverrideThresholdActive: override.glucoseOverrideThresholdActive,
            glucoseOverrideThresholdActiveDown: override.glucoseOverrideThresholdActiveDown,
            glucoseOverrideThresholdDown: override.glucoseOverrideThresholdDown?.decimalValue,
            indefinite: override.indefinite,
            isf: override.isf,
            isfAndCr: override.isfAndCr,
            isPreset: override.isPreset,
            maxIOB: override.maxIOB?.decimalValue,
            overrideAutoISF: override.overrideAutoISF,
            overrideMaxIOB: override.overrideMaxIOB,
            percentage: override.percentage,
            smbIsAlwaysOff: override.smbIsAlwaysOff,
            smbIsOff: override.smbIsOff,
            smbMinutes: override.smbMinutes?.decimalValue,
            start: override.start?.decimalValue,
            target: override.target?.decimalValue,
            uamMinutes: override.uamMinutes?.decimalValue,
            succeeding: override.succeedingPreset?.id,
            aisf: aisf
        )
    }
}

extension OverrideSnapshot {
    var toOverridePreset: OverridePresetsSnapshot {
        OverridePresetsSnapshot(
            id: id,
            name: nil,
            emoji: nil,
            percentage: percentage,
            indefinite: indefinite,
            duration: duration,
            target: target,
            basal: basal,
            cr: cr,
            isf: isf,
            isfAndCr: isfAndCr,
            advancedSettings: advancedSettings,
            endWIthNewCarbs: endWIthNewCarbs,
            glucoseOverrideThreshold: glucoseOverrideThreshold,
            glucoseOverrideThresholdActive: glucoseOverrideThresholdActive,
            glucoseOverrideThresholdActiveDown: glucoseOverrideThresholdActiveDown,
            glucoseOverrideThresholdDown: glucoseOverrideThresholdDown,
            overrideMaxIOB: overrideMaxIOB,
            maxIOB: maxIOB,
            smbIsAlwaysOff: smbIsAlwaysOff,
            smbIsOff: smbIsOff,
            start: start,
            end: end,
            smbMinutes: smbMinutes,
            uamMinutes: uamMinutes,
            overrideAutoISF: overrideAutoISF,
            date: date,
            succeeding: succeeding,
            aisf: aisf
        )
    }
}

extension OverrideSnapshot {
    /// When the `succeeding` preset is scheduled to start: once this override runs to completion. Nil when there is no
    /// successor, the override never completes (indefinite), or it can also be ended by carbs or glucose.
    var succeedingStart: Date? {
        guard succeeding != nil,
              !indefinite,
              let duration, duration > 0,
              let date,
              !endWIthNewCarbs,
              !glucoseOverrideThresholdActive,
              !glucoseOverrideThresholdActiveDown
        else { return nil }
        return date.addingTimeInterval(.minutes(duration))
    }

    /// The same activation of an override (an id can be activated again, from a preset).
    func isSameOverride(as other: OverrideSnapshot) -> Bool {
        id == other.id && date == other.date
    }
}
