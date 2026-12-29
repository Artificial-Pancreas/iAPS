import Foundation
import WidgetKit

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

/// Reloads the complication's timeline, only when a complication on a watch face would draw something else: reloads are
/// budgeted by the system. For the watch app.
final class ComplicationReload: @unchecked Sendable {
    static let shared = ComplicationReload()

    private static let installedKey = "complication.installedFamilies"

    private let defaults = UserDefaults.standard
    private let lock = NSLock()
    /// what the last reload drew; nil after a launch
    private var drawn: ComplicationSnapshot?

    /// The families on the faces as the system last said, kept across launches; nil when unknown.
    private var installed: Set<ComplicationSnapshot.Family>? {
        get {
            defaults.stringArray(forKey: Self.installedKey)
                .map { Set($0.compactMap(ComplicationSnapshot.Family.init(rawValue:))) }
        }
        set {
            defaults.set(newValue.map { $0.map(\.rawValue).sorted() }, forKey: Self.installedKey)
        }
    }

    /// Call after the stored snapshot or the direct readings changed. Also looks up the installed families for the next
    /// time.
    /// - Returns: whether the timeline was reloaded
    @discardableResult func reloadIfChanged() -> Bool {
        defer { refreshInstalled() }
        return lock.withLock {
            let next = shownSnapshot()
            if let next, !next.changesComplication(drawn: drawn, installed: installed) { return false }
            reload(drawing: next)
            return true
        }
    }

    /// Asks the system which families are on the faces; returns at once. A family that is new to a known set may have
    /// missed a reload since it was added, so it gets one.
    func refreshInstalled() {
        WidgetCenter.shared.getCurrentConfigurations { [self] result in
            let found = (try? result.get()).map { widgets in
                Set(widgets.filter { $0.kind == ComplicationStore.kind }.map { ComplicationSnapshot.Family($0.family) })
            }
            lock.withLock {
                let known = installed
                guard found != known else { return }
                installed = found
                if let found, let known, !found.isSubset(of: known) { reload(drawing: shownSnapshot()) }
            }
        }
    }

    /// under the lock
    private func reload(drawing snapshot: ComplicationSnapshot?) {
        drawn = snapshot
        WidgetCenter.shared.reloadTimelines(ofKind: ComplicationStore.kind)
    }

    /// as the widget's timeline provider reads it
    private func shownSnapshot() -> ComplicationSnapshot? {
        ComplicationStore.read()?.withDirect(DirectSensorStore.read(), now: Date())
    }
}

private extension ComplicationSnapshot.Family {
    /// as `ComplicationEntryView` picks the view
    init(_ family: WidgetFamily) {
        switch family {
        case .accessoryCircular: self = .circular
        case .accessoryCorner: self = .corner
        case .accessoryInline: self = .inline
        default: self = .rectangular
        }
    }
}

extension Bundle {
    /// `AppGroupID` Info.plist key
    var watchAppGroupID: String? {
        object(forInfoDictionaryKey: "AppGroupID") as? String
    }
}
