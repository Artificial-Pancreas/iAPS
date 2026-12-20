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

                // The first end can belong to an activation outside the window. Use that
                // activation for context only, keeping its original date out of the list.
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

                // OverrideStorage writes one enabled row per activation and one disabled
                // row per actual end. Never infer an end from a planned duration.
                var active: Override?
                var events: [OverrideEvent] = []
                for record in records {
                    guard let date = record.date else { continue }
                    let start: Override? = record.enabled ? record : active
                    active = record.enabled ? record : nil
                    guard date >= cutoff else { continue }

                    var duration: Decimal?
                    if record.enabled {
                        if !record.indefinite { duration = record.duration?.decimalValue }
                    } else if let startDate = start?.date {
                        duration = Decimal(date.timeIntervalSince(startDate) / 60)
                    }

                    events.append(OverrideEvent(
                        id: "override-history-" + record.objectID.uriRepresentation().absoluteString,
                        date: date,
                        enabled: record.enabled,
                        presetName: Self.presetName(for: start, in: presets),
                        percentage: record.enabled && record.percentage.isFinite ? Decimal(record.percentage) : nil,
                        duration: duration,
                        indefinite: record.enabled && record.indefinite
                    ))
                }
                return events
            }
        }

        /// Names live on editable presets. A later edit may have changed the historical name.
        private static func presetName(for activation: Override?, in presets: [OverridePresets]) -> String? {
            guard let activation, activation.isPreset, let id = activation.id, let date = activation.date,
                  let preset = presets.first(where: { $0.id == id }),
                  let saved = preset.date, saved <= date,
                  let name = preset.name, !name.isEmpty, name != "Empty"
            else { return nil }
            return name
        }
    }
}
