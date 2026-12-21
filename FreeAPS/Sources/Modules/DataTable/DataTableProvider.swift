import CoreData
import Foundation

extension DataTable {
    final class Provider: BaseProvider, DataTableProvider {
        /// Read on a separate context. Only value snapshots leave its queue.
        static func overrideEvents(
            since cutoff: Date,
            in container: NSPersistentContainer = CoreDataStack.shared.persistentContainer
        ) async throws -> [OverrideEvent] {
            try await container.performBackgroundTask { context in
                context.name = "HistoryOverrideReader"
                let request = Override.fetchRequest()
                request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: true)]
                request.predicate = NSPredicate(format: "date >= %@", cutoff as NSDate)
                var records = try context.fetch(request)

                // A stop in this window can belong to an earlier activation.
                if records.first?.enabled == false {
                    let earlier = Override.fetchRequest()
                    earlier.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
                    earlier.predicate = NSPredicate(format: "date < %@", cutoff as NSDate)
                    earlier.fetchLimit = 1
                    if let preceding = try context.fetch(earlier).first, preceding.enabled {
                        records.insert(preceding, at: 0)
                    }
                }

                let presetIDs = Set(records.filter { $0.enabled && $0.isPreset }.compactMap(\.id))
                var presets: [OverridePresets] = []
                if !presetIDs.isEmpty {
                    let names = OverridePresets.fetchRequest()
                    names.predicate = NSPredicate(format: "id IN %@", Array(presetIDs))
                    names.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
                    presets = (try? context.fetch(names)) ?? []
                }

                // A recorded stop replaces its activation in the list. Keep the start's
                // identity and details, and never infer a stop from a planned duration.
                var active: Override?
                var events: [OverrideEvent] = []
                for (index, record) in records.enumerated() {
                    guard let date = record.date else { continue }
                    let start: Override? = record.enabled ? record : active
                    active = record.enabled ? record : nil
                    guard date >= cutoff else { continue }
                    if record.enabled, index + 1 < records.count, !records[index + 1].enabled {
                        continue
                    }

                    var duration: Decimal?
                    if record.enabled {
                        if !record.indefinite { duration = record.duration?.decimalValue }
                    } else if let start, let startDate = start.date {
                        // A later loop can record expiry after the planned end. Keep its
                        // timestamp, but limit the displayed minutes for a timed override.
                        let elapsed = max(0, (date.timeIntervalSince(startDate) / 60).rounded())
                        if !start.indefinite, let planned = start.duration?.doubleValue,
                           planned.isFinite, planned >= 0
                        {
                            duration = Decimal(min(elapsed, planned.rounded(.down)))
                        } else {
                            duration = Decimal(elapsed)
                        }
                    }

                    events.append(OverrideEvent(
                        id: "override-history-" + (start ?? record).objectID.uriRepresentation().absoluteString,
                        date: date,
                        startDate: start?.date,
                        enabled: record.enabled,
                        presetName: Self.presetName(for: start, in: presets),
                        percentage: start.flatMap { $0.percentage.isFinite ? Decimal($0.percentage) : nil },
                        duration: duration,
                        indefinite: record.enabled && record.indefinite
                    ))
                }
                return events
            }
        }

        /// Presets are fetched newest first. Use the current name even after a rename.
        private static func presetName(for activation: Override?, in presets: [OverridePresets]) -> String? {
            guard let activation, activation.isPreset, let id = activation.id,
                  let preset = presets.first(where: { $0.id == id }),
                  let name = preset.name, !name.isEmpty, name != "Empty"
            else { return nil }
            return name
        }
    }
}
