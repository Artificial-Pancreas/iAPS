import Foundation

/// The direct sensor's readings, a file in the App Group container beside the phone's snapshot: the watch app writes it,
/// the watch app and the widget lay it over the snapshot when they draw.
enum DirectSensorStore {
    private static let fileName = "direct-sensor-readings.json"

    private static var fileURL: URL? {
        guard let groupID = Bundle.main.watchAppGroupID,
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID)
        else { return nil }
        return container.appendingPathComponent(fileName)
    }

    /// nil while the reader is off; empty before its first reading
    static func read() -> DirectSensorSeries? {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(DirectSensorSeries.self, from: data)
    }

    @discardableResult static func write(_ series: DirectSensorSeries) -> Bool {
        guard let url = fileURL, let data = try? JSONEncoder().encode(series) else { return false }
        do {
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    static func clear() {
        guard let url = fileURL else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
