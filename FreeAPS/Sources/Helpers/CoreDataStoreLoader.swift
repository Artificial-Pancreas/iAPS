import CoreData
import Foundation

/// The versions of `Core_Data.xcdatamodeld`, oldest first. The last one is the current version.
enum CoreDataModelVersion: String, CaseIterable, Sendable {
    /// override presets (`OverridePresets`) keep their settings in their own attributes
    case v1 = "Core_Data"
    /// V3's shape, staged (a version hash modifier on `OverridePresetV2`): the presets are copied in its stage to V3
    case v2 = "PresetTemplatesStaged"
    /// presets in `OverridePresetV2`, their settings in a template `Override`; `OverridePresets` is V1's, unchanged and no
    /// longer used (an older build finds its presets there)
    case v3 = "PresetTemplates"

    static let current: CoreDataModelVersion = .v3

    /// The record a build leaves once its store is at this version (`DataMigrations`), so an older build can tell that
    /// it must not open the store, or what to warn about. Opening the store is what migrates it, through every stage
    /// to the current version: the entries share that one step, and only the first pending one does the work.
    /// nil: no build's store stays at this version, or it is the first one.
    var dataMigration: DataMigration? {
        switch self {
        case .v1,
             .v2:
            return nil
        case .v3:
            // iAPS 8.4.0. An older build migrates the store back on its own and finds its presets as they were on the
            // day of the upgrade; the templates are overrides it never reads as active (no date, disabled).
            return DataMigration(
                id: "core-data-override-preset-templates",
                description: NSLocalizedString(
                    "Override presets: copied into a new format in the database; the presets of the older version were kept as they were",
                    comment: "Data migration description (shown after a downgrade): Core Data override presets copied into a new entity, the old ones kept"
                ),
                downgradeInfo: NSLocalizedString(
                    "Check your override presets: they are as they were before the update. Presets added or changed in the newer version are not there, presets deleted there are back",
                    comment: "Data migration downgrade info: what to check after going back to an older app version"
                ),
                downgradable: true,
                run: { try await CoreDataStack.shared.loadStore() }
            )
        }
    }

    /// One per version that has a record, oldest first.
    static var dataMigrations: [DataMigration] {
        allCases.compactMap(\.dataMigration)
    }
}

/// The compiled versions of the Core Data model (`Core_Data.momd`).
final class CoreDataModels: @unchecked Sendable {
    static let shared = CoreDataModels(bundle: Bundle(for: CoreDataStack.self))

    /// The current version: the model of every container of the app. The generated classes (`Override`, …) must be
    /// claimed by one model only, so there is one instance.
    let current: NSManagedObjectModel

    private let momd: URL?

    init(bundle: Bundle) {
        momd = bundle.url(forResource: "Core_Data", withExtension: "momd")
        current = momd.flatMap { NSManagedObjectModel(contentsOf: $0) } ?? NSManagedObjectModel()
    }

    /// `current` for the current version; otherwise a new, immutable instance whose entities are plain
    /// `NSManagedObject`s (the generated classes belong to the current version).
    func model(_ version: CoreDataModelVersion) throws -> NSManagedObjectModel {
        if version == .current {
            guard !current.entities.isEmpty else { throw CoreDataStoreError(step: "model", underlying: missingModel(version)) }
            return current
        }
        guard let url = momd?.appendingPathComponent(version.rawValue + ".mom"),
              let model = NSManagedObjectModel(contentsOf: url)
        else { throw CoreDataStoreError(step: "model", underlying: missingModel(version)) }
        for entity in model.entities {
            entity.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
        }
        // a coordinator makes the model immutable (reading the checksum of an editable model logs an error)
        _ = NSPersistentStoreCoordinator(managedObjectModel: model)
        return model
    }

    private func missingModel(_ version: CoreDataModelVersion) -> Error {
        NSError(
            domain: "CoreDataModels",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "model version \(version.rawValue) not found in the app bundle"]
        )
    }
}

/// The store could not be opened or migrated. The store is left as it is; the next start tries again.
struct CoreDataStoreError: LocalizedError {
    /// `model`, `metadata`, `normalisation`, `migration`
    let step: String
    let underlying: Error

    var errorDescription: String? {
        String(
            format: NSLocalizedString(
                "iAPS cannot open its database (%1$@): %2$@",
                comment: "App cannot start: the Core Data store could not be opened or migrated. 1: the failed step, 2: the error"
            ),
            step,
            underlying.localizedDescription
        )
    }
}

/// Opens the Core Data store with a staged migration through the model versions.
///
/// - a store at V1 or V2 is migrated to V3; the presets are copied into `OverridePresetV2` with template overrides in
///   `willMigrate` of the V2 → V3 stage (`OverridePresetTemplateMigration`). A failure leaves the store at V1 or V2 and
///   the copy runs again at the next start.
/// - a store that matches no version (in-place edits of the model, by older builds or by feature branches) is first
///   brought to the closest version by a lightweight migration on a plain coordinator, then migrated as above.
/// - every failure is thrown.
enum CoreDataStoreLoader {
    /// Shapes of the store that are no version of the model but migrate to V1 by lightweight migration (shipped
    /// in-place edits of `Core_Data.xcdatamodel`). To add one, append the store's `NSStoreModelVersionChecksumKey`.
    static let legacyChecksums: [String] = []

    typealias DataMove = (NSPersistentContainer) throws -> Void

    /// One load at a time: the check for a loaded store and the load are one step.
    private static let loadLock = NSLock()

    /// Adds the store of `container` (its only store description), unless it has a store already. Runs off the calling
    /// thread.
    static func loadStoreIfNeeded(
        of container: NSPersistentContainer,
        models: CoreDataModels = .shared,
        legacyChecksums: [String] = legacyChecksums,
        moveData: @escaping @Sendable(NSPersistentContainer) throws -> Void = { try OverridePresetTemplateMigration.run($0) }
    ) async throws {
        try await Task.detached(priority: .userInitiated) {
            try loadLock.withLock {
                guard container.persistentStoreCoordinator.persistentStores.isEmpty else { return }
                try loadStore(of: container, models: models, legacyChecksums: legacyChecksums, moveData: moveData)
            }
        }.value
    }

    /// Adds the store of `container` (its only store description), migrated to the current version. Blocks.
    static func loadStore(
        of container: NSPersistentContainer,
        models: CoreDataModels = .shared,
        legacyChecksums: [String] = legacyChecksums,
        moveData: @escaping DataMove = { try OverridePresetTemplateMigration.run($0) }
    ) throws {
        guard let description = container.persistentStoreDescriptions.first else {
            throw CoreDataStoreError(
                step: "migration",
                underlying: NSError(
                    domain: "CoreDataStoreLoader",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "no store description"]
                )
            )
        }

        if description.type == NSSQLiteStoreType, let url = description.url, FileManager.default.fileExists(atPath: url.path) {
            try normaliseIfUnmatched(storeAt: url, models: models, legacyChecksums: legacyChecksums)
        }

        let manager = NSStagedMigrationManager(try stages(models: models, legacyChecksums: legacyChecksums, moveData: moveData))
        description.setOption(manager, forKey: NSPersistentStoreStagedMigrationManagerOptionKey)
        description.shouldMigrateStoreAutomatically = true
        description.shouldInferMappingModelAutomatically = true
        description.shouldAddStoreAsynchronously = false
        container.persistentStoreDescriptions = [description]

        var loadError: Error?
        container.loadPersistentStores { _, error in
            loadError = error
        }
        if let loadError {
            debug(.service, "Core Data store could not be loaded: \(loadError)")
            throw CoreDataStoreError(step: "migration", underlying: loadError)
        }
    }

    /// `[lightweight(legacy shapes), V1 → V2, V2 → V3 (willMigrate: the preset copy)]`. A wrong stage list raises an
    /// Objective-C exception, so a test builds this one.
    static func stages(
        models: CoreDataModels,
        legacyChecksums: [String],
        moveData: @escaping DataMove
    ) throws -> [NSMigrationStage] {
        func reference(_ version: CoreDataModelVersion) throws -> NSManagedObjectModelReference {
            let model = try models.model(version)
            return NSManagedObjectModelReference(model: model, versionChecksum: model.versionChecksum)
        }

        var stages: [NSMigrationStage] = []
        if !legacyChecksums.isEmpty {
            let legacy = NSLightweightMigrationStage(legacyChecksums)
            legacy.label = "legacy shapes to V1"
            stages.append(legacy)
        }

        let addPresetV2 = NSCustomMigrationStage(migratingFrom: try reference(.v1), to: try reference(.v2))
        addPresetV2.label = "V1 to V2: OverridePresetV2 and the override relationships added"
        stages.append(addPresetV2)

        // The copy runs in willMigrate: a failed willMigrate is retried at the next start, a failed didMigrate is not.
        let copyPresets = NSCustomMigrationStage(migratingFrom: try reference(.v2), to: try reference(.v3))
        copyPresets.label = "V2 to V3: override presets copied into OverridePresetV2 with their templates"
        copyPresets.willMigrateHandler = { manager, _ in
            guard let container = manager.container else {
                throw NSError(
                    domain: "CoreDataStoreLoader",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "no container in the migration stage"]
                )
            }
            try moveData(container)
        }
        stages.append(copyPresets)

        return stages
    }

    /// A store that matches no version and no legacy checksum is migrated (lightweight, plain coordinator) to the closest
    /// version: entities and attributes that version does not have are dropped.
    static func normaliseIfUnmatched(storeAt url: URL, models: CoreDataModels, legacyChecksums: [String]) throws {
        let metadata: [String: Any]
        do {
            metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(
                ofType: NSSQLiteStoreType,
                at: url,
                options: nil
            )
        } catch {
            throw CoreDataStoreError(step: "metadata", underlying: error)
        }

        let versions = try CoreDataModelVersion.allCases.map { ($0, try models.model($0)) }
        if let match = versions.last(where: { $0.1.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata) }) {
            debug(.service, "Core Data store is at model version \(match.0.rawValue)")
            return
        }
        // the metadata key NSPersistentStoreModelVersionChecksumKey names (that constant needs iOS 18)
        if let checksum = metadata["NSStoreModelVersionChecksumKey"] as? String, legacyChecksums.contains(checksum) {
            debug(.service, "Core Data store has the legacy shape \(checksum): migrated by the legacy stage")
            return
        }

        let target = normalisationTarget(metadata: metadata, versions: versions)
        debug(
            .service,
            "Core Data store matches no model version: normalising it to \(target.0.rawValue) (lightweight migration, entities and attributes \(target.0.rawValue) does not have are dropped)"
        )
        do {
            let coordinator = NSPersistentStoreCoordinator(managedObjectModel: target.1)
            let store = try coordinator.addPersistentStore(
                ofType: NSSQLiteStoreType,
                configurationName: nil,
                at: url,
                options: [NSMigratePersistentStoresAutomaticallyOption: true, NSInferMappingModelAutomaticallyOption: true]
            )
            try coordinator.remove(store)
        } catch {
            debug(.service, "Core Data store normalisation failed: \(error)")
            throw CoreDataStoreError(step: "normalisation", underlying: error)
        }
        debug(.service, "Core Data store normalised to \(target.0.rawValue)")
    }

    /// A store with `OverridePresetV2`: the newest version with its `OverridePresetV2`, else its `Override` entity
    /// unchanged (the copied presets are kept). Otherwise V1: the presets are copied from `OverridePresets` again.
    static func normalisationTarget(
        metadata: [String: Any],
        versions: [(CoreDataModelVersion, NSManagedObjectModel)]
    ) -> (CoreDataModelVersion, NSManagedObjectModel) {
        let storeHashes = metadata[NSStoreModelVersionHashesKey] as? [String: Data] ?? [:]
        guard storeHashes["OverridePresetV2"] != nil else { return versions[0] }
        for name in ["OverridePresetV2", "Override"] {
            if let match = versions.last(where: { $0.1.entityVersionHashesByName[name] == storeHashes[name] }) {
                return match
            }
        }
        return versions[0]
    }
}

/// The template `Override` holding a preset's settings. An older build sees it as an override that never was active: no
/// date (it sorts after every override), disabled, not from a preset, no successor, an id no preset or Auto ISF row has.
enum OverridePresetTemplate {
    static let idPrefix = "override-preset-template:"

    static func id(forPreset presetId: String?) -> String {
        idPrefix + (presetId ?? UUID().uuidString)
    }

    /// Templates, also those an older build kept without their flag and links (its migration drops them): every override
    /// has a date and an id without the prefix.
    static var anyTemplate: NSPredicate {
        NSPredicate(format: "isTemplate == YES OR (date == nil AND id BEGINSWITH %@)", idPrefix)
    }
}

/// The preset copy of the V2 → V3 stage: every `OverridePresets` row (left unchanged) copied into `OverridePresetV2` with
/// a template override made from its settings attributes, and the `succeeding` / preset ids of the overrides resolved
/// to relationships. Runs on the V2 model.
enum OverridePresetTemplateMigration {
    static func run(_ container: NSPersistentContainer) throws {
        let context = container.newBackgroundContext()
        try context.performAndWait {
            do {
                try copyPresets(in: context)
            } catch {
                context.rollback()
                throw error
            }
        }
    }

    /// Safe to run again: the copies of an earlier run (one that saved and then failed, or one before a downgrade and an
    /// upgrade) and their templates are deleted first. Saves once.
    static func copyPresets(in context: NSManagedObjectContext) throws {
        guard let oldEntity = NSEntityDescription.entity(forEntityName: "OverridePresets", in: context),
              NSEntityDescription.entity(forEntityName: "OverridePresetV2", in: context) != nil,
              let overrideEntity = NSEntityDescription.entity(forEntityName: "Override", in: context)
        else {
            throw NSError(
                domain: "OverridePresetTemplateMigration",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "override entities missing in the model"]
            )
        }

        let earlierCopies = try context.fetch(NSFetchRequest<NSManagedObject>(entityName: "OverridePresetV2"))
        earlierCopies.forEach(context.delete)
        let templatesRequest = NSFetchRequest<NSManagedObject>(entityName: "Override")
        templatesRequest.predicate = OverridePresetTemplate.anyTemplate
        let earlierTemplates = try context.fetch(templatesRequest)
        earlierTemplates.forEach(context.delete)

        // the settings: what a preset and an override both have; not the date (a template is no event), not the id
        // (the template's own), not the succeeding id (a relationship)
        let settingsKeys = oldEntity.attributesByName.keys
            .filter { !["date", "id", "succeeding"].contains($0) && overrideEntity.attributesByName[$0] != nil }
        let presetKeys = ["id", "name", "emoji", "date"]

        let oldPresets = try context.fetch(NSFetchRequest<NSManagedObject>(entityName: "OverridePresets"))
        var copies: [(old: NSManagedObject, preset: NSManagedObject, template: NSManagedObject)] = []
        for old in oldPresets {
            let preset = NSEntityDescription.insertNewObject(forEntityName: "OverridePresetV2", into: context)
            for key in presetKeys {
                preset.setValue(old.value(forKey: key), forKey: key)
            }
            let template = NSEntityDescription.insertNewObject(forEntityName: "Override", into: context)
            for key in settingsKeys {
                template.setValue(old.value(forKey: key), forKey: key)
            }
            template.setValue(OverridePresetTemplate.id(forPreset: old.value(forKey: "id") as? String), forKey: "id")
            template.setValue(true, forKey: "isTemplate")
            template.setValue(false, forKey: "enabled")
            preset.setValue(template, forKey: "settings")
            copies.append((old, preset, template))
        }

        let presetsById = newestById(copies.map { (old: $0.old, preset: $0.preset) })
        for copy in copies {
            copy.template.setValue(lookup(copy.old.value(forKey: "succeeding"), in: presetsById), forKey: "succeedingPreset")
        }

        let eventsRequest = NSFetchRequest<NSManagedObject>(entityName: "Override")
        eventsRequest.predicate = NSPredicate(format: "isTemplate == NO")
        let events = try context.fetch(eventsRequest).filter { !$0.isDeleted }
        for event in events {
            event.setValue(lookup(event.value(forKey: "succeeding"), in: presetsById), forKey: "succeedingPreset")
            let fromPreset = (event.value(forKey: "isPreset") as? Bool) ?? false
            event.setValue(fromPreset ? lookup(event.value(forKey: "id"), in: presetsById) : nil, forKey: "preset")
        }

        try context.save()
        debug(
            .service,
            "override presets: \(copies.count) copied, \(earlierCopies.count) earlier copies and \(earlierTemplates.count) templates deleted, \(events.count) overrides linked"
        )
    }

    /// The preset with the id `id` (a missing preset: nil).
    private static func lookup(_ id: Any?, in presetsById: [String: NSManagedObject]) -> NSManagedObject? {
        (id as? String).flatMap { presetsById[$0] }
    }

    /// The copies by the id of their old preset; for ids used by more than one: the newest (by date, then by object id).
    private static func newestById(_ copies: [(old: NSManagedObject, preset: NSManagedObject)]) -> [String: NSManagedObject] {
        let ordered = copies.sorted { a, b in
            let dateA = a.old.value(forKey: "date") as? Date ?? .distantPast
            let dateB = b.old.value(forKey: "date") as? Date ?? .distantPast
            if dateA != dateB { return dateA > dateB }
            return a.old.objectID.uriRepresentation().absoluteString < b.old.objectID.uriRepresentation().absoluteString
        }
        var byId: [String: NSManagedObject] = [:]
        for copy in ordered {
            if let id = copy.old.value(forKey: "id") as? String, byId[id] == nil {
                byId[id] = copy.preset
            }
        }
        return byId
    }
}
