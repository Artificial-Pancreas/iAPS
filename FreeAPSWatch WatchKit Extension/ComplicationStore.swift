import Foundation

/// The complication snapshot file in the App Group container, shared by the watch app and the widget.
enum ComplicationStore {
    /// widget kind, for the widget configuration and `WidgetCenter.reloadTimelines(ofKind:)`
    static let kind = "iAPSComplication"
    /// kind of the app-launcher widget, the migration target of the ClockKit complication
    static let launcherKind = "iAPSLauncher"

    private static let fileName = "complication-snapshot.json"
    private static let lock = NSLock()

    private static var fileURL: URL? {
        guard let groupID = Bundle.main.watchAppGroupID,
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID)
        else { return nil }
        return container.appendingPathComponent(fileName)
    }

    static func read() -> ComplicationSnapshot? {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(ComplicationSnapshot.self, from: data)
    }

    /// the `sentAt` of the snapshot the timeline was last reloaded with
    private static let timelineSentAtKey = "complication.timelineSentAt"

    /// Writes the snapshot as `ComplicationSnapshot.storeDecision` says, against the stored one and the one the
    /// timeline was last reloaded with.
    /// - Returns: the decision; `.ignore` also when the write failed. On `reloadsTimeline` the caller reloads it.
    static func store(_ snapshot: ComplicationSnapshot) -> ComplicationSnapshot.StoreDecision {
        lock.lock()
        defer { lock.unlock() }

        let defaults = UserDefaults.standard
        let decision = snapshot.storeDecision(
            stored: read(),
            timelineSentAt: defaults.object(forKey: timelineSentAtKey) as? Date
        )
        guard case let .store(reloadsTimeline) = decision else { return .ignore }
        guard let url = fileURL else {
            print("ComplicationStore: no App Group container")
            return .ignore
        }
        do {
            try JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
        } catch {
            print("ComplicationStore write error: \(error)")
            return .ignore
        }
        if reloadsTimeline {
            defaults.set(snapshot.sentAt, forKey: timelineSentAtKey)
        }
        return decision
    }
}

extension Bundle {
    /// `AppGroupID` Info.plist key
    var watchAppGroupID: String? {
        object(forInfoDictionaryKey: "AppGroupID") as? String
    }
}
