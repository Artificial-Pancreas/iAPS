import CoreData
import Foundation

final class CoreDataStack: ObservableObject {
    static let shared = CoreDataStack()

    lazy var persistentContainer: NSPersistentContainer = {
        let container = NSPersistentContainer(name: "Core_Data")

        do {
            try OverrideRelationshipMigration.migrateIfNeeded(container)
        } catch {
            // Do not fall back to inferred migration: it would discard the legacy preset settings.
            fatalError("Core Data override migration failed; existing store preserved: \(error)")
        }

        container.loadPersistentStores { _, error in
            if let error = error as NSError? {
                debug(
                    .apsManager,
                    "Unresolved CoreData error: \(error), \(error.userInfo)"
                )
            }
        }

        container.viewContext.automaticallyMergesChangesFromParent = true
        container.viewContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy

        return container
    }()

    private init() {
        ValueTransformer.setValueTransformer(
            NightTimeConfigurationTransformer(),
            forName: NSValueTransformerName(
                "NightTimeConfigurationTransformer"
            )
        )
    }

    var context: NSManagedObjectContext {
        persistentContainer.viewContext
    }

    /// Runs `work` on the view context's queue (the main thread) and returns its result.
    ///
    /// Objects fetched from the view context may only be read or changed on that queue. Code running on any
    /// other queue does its reading in here and takes plain values out; a managed object must not leave the
    /// block. Safe to call from the main thread and from inside another block of the same context.
    func onViewContext<T>(_ work: () throws -> T) rethrows -> T {
        try persistentContainer.viewContext.performAndWait(work)
    }

    func saveContext() {
        let context = persistentContainer.viewContext

        guard context.hasChanges else { return }

        context.perform {
            do {
                try context.save()
            } catch {
                let nsError = error as NSError

                debug(
                    .apsManager,
                    "Failed saving CoreData context: \(nsError), \(nsError.userInfo)"
                )
            }
        }
    }

    func newBackgroundContext() -> NSManagedObjectContext {
        persistentContainer.newBackgroundContext()
    }

    func delete(_ object: NSManagedObject) {
        context.delete(object)
    }

    func deleteBatch(entity: String) {
        let request = NSBatchDeleteRequest(
            fetchRequest: NSFetchRequest<NSFetchRequestResult>(
                entityName: entity
            )
        )

        context.perform {
            do {
                debug(
                    .apsManager,
                    "Clearing \(entity) entries from CoreData."
                )

                try self.context.execute(request)

            } catch {
                debug(
                    .apsManager,
                    "Failed deleting \(entity) entries from CoreData."
                )
            }
        }
    }
}

/// Moves the old duplicated preset attributes into an Override template before opening the store.
/// Migration writes a separate store and replaces the original only after it succeeds.
enum OverrideRelationshipMigration {
    static func migrateIfNeeded(_ container: NSPersistentContainer) throws {
        let destination = container.managedObjectModel
        for description in container.persistentStoreDescriptions {
            guard description.type == NSSQLiteStoreType,
                  let url = description.url,
                  FileManager.default.fileExists(atPath: url.path)
            else { continue }
            let metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(
                ofType: description.type, at: url, options: description.options
            )
            guard !destination.isConfiguration(withName: description.configuration, compatibleWithStoreMetadata: metadata)
            else { continue }
            guard let source = NSManagedObjectModel.mergedModel(from: [Bundle.main], forStoreMetadata: metadata) else {
                throw NSError(domain: "OverrideRelationshipMigration", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "No compatible source model was found. The existing store has been preserved."
                ])
            }
            let mapping = try NSMappingModel.inferredMappingModel(forSourceModel: source, destinationModel: destination)
            if source.entitiesByName["Override"]?.attributesByName["succeeding"] != nil {
                for entity in mapping.entityMappings where entity.sourceEntityName == "OverridePresets" ||
                    entity.sourceEntityName == "Override"
                {
                    entity.mappingType = .customEntityMappingType
                    entity.entityMigrationPolicyClassName = NSStringFromClass(OverrideRelationshipMigrationPolicy.self)
                }
            }
            let temporaryDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
            let migratedURL = temporaryDirectory.appendingPathComponent("Core_Data.sqlite")
            let manager = NSMigrationManager(sourceModel: source, destinationModel: destination)
            // SQLite in-place migration cannot execute custom entity policies.
            manager.usesStoreSpecificMigrationManager = false
            try manager.migrateStore(
                from: url, sourceType: description.type, options: description.options, with: mapping,
                toDestinationURL: migratedURL, destinationType: description.type, destinationOptions: description.options
            )
            try container.persistentStoreCoordinator.replacePersistentStore(
                at: url, destinationOptions: description.options,
                withPersistentStoreFrom: migratedURL, sourceOptions: description.options, ofType: description.type
            )
        }
    }
}

@objc(OverrideRelationshipMigrationPolicy) final class OverrideRelationshipMigrationPolicy: NSEntityMigrationPolicy {
    override func createRelationships(
        forDestination destination: NSManagedObject,
        in mapping: NSEntityMapping,
        manager: NSMigrationManager
    ) throws {
        try super.createRelationships(forDestination: destination, in: mapping, manager: manager)
        guard let source = manager.sourceInstances(
            forEntityMappingName: mapping.name, destinationInstances: [destination]
        ).first else { return }

        if mapping.sourceEntityName == "OverridePresets",
           source.entity.attributesByName["percentage"] != nil
        {
            let template = NSEntityDescription.insertNewObject(forEntityName: "Override", into: manager.destinationContext)
            // Legacy presets stored settings inline; the intermediate model already has a template.
            for key in source.entity.attributesByName.keys where template.entity.attributesByName[key] != nil {
                template.setValue(source.value(forKey: key), forKey: key)
            }
            template.setValue(true, forKey: "isTemplate")
            template.setValue(false, forKey: "enabled")
            template.setValue(
                try preset(id: source.value(forKey: "succeeding") as? String, in: manager),
                forKey: "succeedingPreset"
            )
            destination.setValue(template, forKey: "settings")
        } else if mapping.sourceEntityName == "Override" {
            destination.setValue(
                try preset(id: source.value(forKey: "succeeding") as? String, in: manager),
                forKey: "succeedingPreset"
            )
            // Only legacy overrides need their origin recovered from an ID. Preserve existing
            // relationships from the intermediate model, including deliberately nullified links.
            if source.entity.relationshipsByName["preset"] == nil,
               source.value(forKey: "isPreset") as? Bool == true
            {
                destination.setValue(try preset(id: source.value(forKey: "id") as? String, in: manager), forKey: "preset")
            }
        }
    }

    private func preset(id: String?, in manager: NSMigrationManager) throws -> NSManagedObject? {
        guard let id else { return nil }
        let request = NSFetchRequest<NSManagedObject>(entityName: "OverridePresets")
        request.predicate = NSPredicate(format: "id == %@", id)
        request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
        request.fetchLimit = 1
        // A missing/deleted target becomes a nil relationship instead of a dangling ID.
        return try manager.destinationContext.fetch(request).first
    }
}
