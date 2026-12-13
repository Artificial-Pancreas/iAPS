import BoostIAPS
import Foundation

/// Boost's settings, in their own file. Held to `BoostSettingsLimits` on read (decoding) and on save.
actor BoostSettingsStore {
    static let file = "settings/boost.json"

    private let storage: FileStorage
    private var cached: BoostSettings?
    /// Told the settings after they are read or saved (the Home status bar).
    private let onChange: @Sendable(BoostSettings) -> Void

    init(storage: FileStorage, onChange: @escaping @Sendable(BoostSettings) -> Void = { _ in }) {
        self.storage = storage
        self.onChange = onChange
    }

    func settings() async -> BoostSettings {
        if let cached { return cached }
        let loaded = await storage.retrieve(Self.file, as: BoostSettings.self) ?? BoostSettings()
        // a concurrent update may have landed while the file was read
        if let cached { return cached }
        cached = loaded
        onChange(loaded)
        return loaded
    }

    @discardableResult func update(_ change: @Sendable(inout BoostSettings) -> Void) async -> BoostSettings {
        var settings = await settings()
        change(&settings)
        settings = settings.clamped()
        cached = settings
        await storage.save(settings, as: Self.file)
        onChange(settings)
        return settings
    }
}
