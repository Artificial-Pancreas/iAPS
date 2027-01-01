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

                // An override can span the entire window without a single new record.
                if records.first?.enabled != true {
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

                // Keep the activation and its recorded stop together. A disabled
                // record has its own ID, so pair adjacent records in time order.
                var events: [OverrideEvent] = []
                for record in records {
                    guard let date = record.date else { continue }
                    if !record.enabled, let last = events.last, last.recordedEnd == nil {
                        events[events.count - 1].recordedEnd = date
                        continue
                    }
                    let start = record.enabled ? record : nil
                    events.append(OverrideEvent(
                        id: "override-history-" + record.objectID.uriRepresentation().absoluteString,
                        startDate: start?.date,
                        recordedEnd: record.enabled ? nil : date,
                        presetName: Self.presetName(for: start, in: presets),
                        percentage: start.flatMap { $0.percentage.isFinite ? Decimal($0.percentage) : nil },
                        plannedMinutes: start?.duration?.decimalValue,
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
