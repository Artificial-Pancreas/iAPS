import CoreData
import Foundation

final class CoreDataStack: ObservableObject {
    static let shared = CoreDataStack()

    /// Has no store until `loadStore()`: nothing may read or write before the app's start has loaded it.
    let persistentContainer: NSPersistentContainer

    private init() {
        ValueTransformer.setValueTransformer(
            NightTimeConfigurationTransformer(),
            forName: NSValueTransformerName(
                "NightTimeConfigurationTransformer"
            )
        )

        let container = NSPersistentContainer(name: "Core_Data", managedObjectModel: CoreDataModels.shared.current)
        container.viewContext.automaticallyMergesChangesFromParent = true
        container.viewContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        persistentContainer = container
    }

    /// Opens the store, migrating it to the current model version (`CoreDataStoreLoader`), off the main thread. Called
    /// during the app's start before any service that uses Core Data; does nothing once the store is open. Throws when
    /// the store can't be opened or migrated (it is left as it is: the next start tries again).
    func loadStore() async throws {
        try await CoreDataStoreLoader.loadStoreIfNeeded(of: persistentContainer)
    }

    func newBackgroundContext() -> NSManagedObjectContext {
        persistentContainer.newBackgroundContext()
    }

    private let batchDeleteContextsLock = NSLock()
    private var batchDeleteContexts: [NSManagedObjectContext] = []

    /// Long-lived contexts (besides the viewContext) that batch deletes, which bypass the contexts, are merged into.
    func mergeBatchDeletes(into context: NSManagedObjectContext) {
        batchDeleteContextsLock.withLock { batchDeleteContexts.append(context) }
    }

    /// Merges the object IDs a batch delete returned into the viewContext and the registered contexts.
    func mergeBatchDelete(_ objectIDs: [NSManagedObjectID]) {
        let contexts = [persistentContainer.viewContext] + batchDeleteContextsLock.withLock { batchDeleteContexts }
        NSManagedObjectContext.mergeChanges(fromRemoteContextSave: [NSDeletedObjectsKey: objectIDs], into: contexts)
    }

    func deleteBatch(entity: String) async {
        await Self.deleteAll(entity: entity, in: persistentContainer) { objectIDs in
            self.mergeBatchDelete(objectIDs)
        }
    }

    /// Deletes all rows of `entity`. `Override`: only the overrides, not the presets' templates. `OverridePresetV2`:
    /// through a context, so the delete rules apply (their templates are deleted, the overrides' links to them cleared).
    static func deleteAll(
        entity: String,
        in container: NSPersistentContainer,
        mergeBatchDelete: @escaping @Sendable([NSManagedObjectID]) -> Void
    ) async {
        await container.performBackgroundTask { context in
            do {
                debug(
                    .apsManager,
                    "Clearing \(entity) entries from CoreData."
                )

                if entity == "OverridePresetV2" {
                    let request: NSFetchRequest<OverridePresetV2> = OverridePresetV2.fetchRequest()
                    for preset in try context.fetch(request) {
                        preset.deleteClearingSuccessorIds(in: context)
                    }
                    try context.save()
                    return
                }

                let fetchRequest = NSFetchRequest<NSFetchRequestResult>(entityName: entity)
                if entity == "Override" {
                    fetchRequest.predicate = NSPredicate(format: "isTemplate == NO")
                }
                let request = NSBatchDeleteRequest(fetchRequest: fetchRequest)
                request.resultType = .resultTypeObjectIDs

                let result = try context.execute(request) as? NSBatchDeleteResult
                if let objectIDs = result?.result as? [NSManagedObjectID] {
                    mergeBatchDelete(objectIDs)
                }
            } catch {
                debug(
                    .apsManager,
                    "Failed deleting \(entity) entries from CoreData."
                )
            }
        }
    }
}
