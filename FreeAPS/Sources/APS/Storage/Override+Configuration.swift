import CoreData
import Foundation

// MARK: - Override configuration and activation

extension Override {
    /// Templates share the settings schema, but must never participate in the event timeline.
    static func eventFetchRequest() -> NSFetchRequest<Override> {
        let request = Override.fetchRequest() as NSFetchRequest<Override>
        request.predicate = NSPredicate(format: "isTemplate == NO")
        return request
    }

    /// Copy settings into an independent event so later preset edits cannot alter an active override.
    func makeSnapshot(in context: NSManagedObjectContext) -> Override {
        precondition(managedObjectContext === context)
        let snapshot = Override(context: context)
        snapshot.copyConfiguration(from: self)
        snapshot.date = Date()
        snapshot.id = id
        snapshot.enabled = enabled
        snapshot.isPreset = isPreset
        snapshot.preset = preset
        snapshot.autoISF = autoISF
        return snapshot
    }

    func copyConfiguration(from source: Override) {
        advancedSettings = source.advancedSettings
        basal = source.basal
        cr = source.cr
        duration = source.duration
        end = source.end
        endWIthNewCarbs = source.endWIthNewCarbs
        glucoseOverrideThreshold = source.glucoseOverrideThreshold
        glucoseOverrideThresholdActive = source.glucoseOverrideThresholdActive
        glucoseOverrideThresholdActiveDown = source.glucoseOverrideThresholdActiveDown
        glucoseOverrideThresholdDown = source.glucoseOverrideThresholdDown
        indefinite = source.indefinite
        isf = source.isf
        isfAndCr = source.isfAndCr
        maxIOB = source.maxIOB
        overrideAutoISF = source.overrideAutoISF
        overrideMaxIOB = source.overrideMaxIOB
        percentage = source.percentage
        smbIsAlwaysOff = source.smbIsAlwaysOff
        smbIsOff = source.smbIsOff
        smbMinutes = source.smbMinutes
        start = source.start
        succeedingPreset = source.succeedingPreset
        target = source.target
        uamMinutes = source.uamMinutes
    }
}

extension OverridePresets {
    /// Creates the template only on a write/activation path, on this object's context queue.
    var configuration: Override {
        if let settings = settings { return settings }
        guard let context = managedObjectContext else {
            preconditionFailure("A preset needs a managed object context")
        }
        let template = Override(context: context)
        template.isTemplate = true
        template.isfAndCr = true
        template.target = 0
        settings = template
        return template
    }

    // Compatibility accessors keep UI and backup payloads stable; settings are stored only on Override.
    var advancedSettings: Bool {
        get { settings?.advancedSettings ?? false }
        set { configuration.advancedSettings = newValue }
    }

    var basal: Bool {
        get { settings?.basal ?? true }
        set { configuration.basal = newValue }
    }

    var cr: Bool {
        get { settings?.cr ?? true }
        set { configuration.cr = newValue }
    }

    var duration: NSDecimalNumber? {
        get { settings?.duration ?? 0.0 }
        set { configuration.duration = newValue }
    }

    var end: NSDecimalNumber? {
        get { settings?.end ?? 0.0 }
        set { configuration.end = newValue }
    }

    var endWIthNewCarbs: Bool {
        get { settings?.endWIthNewCarbs ?? false }
        set { configuration.endWIthNewCarbs = newValue }
    }

    var glucoseOverrideThreshold: NSDecimalNumber? {
        get { settings?.glucoseOverrideThreshold ?? 100 }
        set { configuration.glucoseOverrideThreshold = newValue }
    }

    var glucoseOverrideThresholdActive: Bool {
        get { settings?.glucoseOverrideThresholdActive ?? false }
        set { configuration.glucoseOverrideThresholdActive = newValue }
    }

    var glucoseOverrideThresholdActiveDown: Bool {
        get { settings?.glucoseOverrideThresholdActiveDown ?? false }
        set { configuration.glucoseOverrideThresholdActiveDown = newValue }
    }

    var glucoseOverrideThresholdDown: NSDecimalNumber? {
        get { settings?.glucoseOverrideThresholdDown ?? 90 }
        set { configuration.glucoseOverrideThresholdDown = newValue }
    }

    var indefinite: Bool {
        get { settings?.indefinite ?? false }
        set { configuration.indefinite = newValue }
    }

    var isf: Bool {
        get { settings?.isf ?? true }
        set { configuration.isf = newValue }
    }

    var isfAndCr: Bool {
        get { settings?.isfAndCr ?? true }
        set { configuration.isfAndCr = newValue }
    }

    var maxIOB: NSDecimalNumber? {
        get { settings?.maxIOB ?? 0.0 }
        set { configuration.maxIOB = newValue }
    }

    var overrideAutoISF: Bool {
        get { settings?.overrideAutoISF ?? false }
        set { configuration.overrideAutoISF = newValue }
    }

    var overrideMaxIOB: Bool {
        get { settings?.overrideMaxIOB ?? false }
        set { configuration.overrideMaxIOB = newValue }
    }

    var percentage: Double {
        get { settings?.percentage ?? 100 }
        set { configuration.percentage = newValue }
    }

    var smbIsAlwaysOff: Bool {
        get { settings?.smbIsAlwaysOff ?? false }
        set { configuration.smbIsAlwaysOff = newValue }
    }

    var smbIsOff: Bool {
        get { settings?.smbIsOff ?? false }
        set { configuration.smbIsOff = newValue }
    }

    var smbMinutes: NSDecimalNumber? {
        get { settings?.smbMinutes ?? 30 }
        set { configuration.smbMinutes = newValue }
    }

    var start: NSDecimalNumber? {
        get { settings?.start ?? 0.0 }
        set { configuration.start = newValue }
    }

    var succeedingPreset: OverridePresets? {
        get { settings?.succeedingPreset }
        set { configuration.succeedingPreset = newValue }
    }

    var target: NSDecimalNumber? {
        get { settings?.target ?? 0.0 }
        set { configuration.target = newValue }
    }

    var uamMinutes: NSDecimalNumber? {
        get { settings?.uamMinutes ?? 30 }
        set { configuration.uamMinutes = newValue }
    }
}
