import CoreData
import Foundation
@testable import FreeAPS
import Testing

@MainActor struct OverrideRelationshipTests {
    private func model(_ version: String) throws -> NSManagedObjectModel {
        let bundle = Bundle(for: Override.self)
        let directory = try #require(bundle.url(forResource: "Core_Data", withExtension: "momd"))
        let loaded = try #require(NSManagedObjectModel(contentsOf: directory.appendingPathComponent(version + ".mom")))
        return try #require(loaded.copy() as? NSManagedObjectModel)
    }

    @Test func snapshotsAndDeletionPreserveHistory() throws {
        let container = NSPersistentContainer(name: "Core_Data", managedObjectModel: try model("SucceedingOverrideRelationships"))
        let description = NSPersistentStoreDescription()
        description.type = NSInMemoryStoreType
        container.persistentStoreDescriptions = [description]
        var loadError: Error?
        container.loadPersistentStores { _, error in loadError = error }
        if let loadError { throw loadError }
        let context = container.viewContext
        let preset = OverridePresets(context: context)
        preset.id = "exercise"
        preset.name = "Exercise"
        preset.percentage = 75
        preset.maxIOB = 4.5
        preset.overrideMaxIOB = true
        preset.overrideAutoISF = false
        let next = OverridePresets(context: context)
        next.id = "next-preset"
        next.name = "Recovery"
        preset.succeedingPreset = next
        let snapshot = preset.configuration.makeSnapshot(in: context)
        snapshot.preset = preset
        snapshot.enabled = true
        try context.save()

        #expect(snapshot.succeedingPreset === next)
        preset.succeedingPreset = nil
        #expect(snapshot.succeedingPreset === next)
        preset.succeedingPreset = next
        context.delete(next)
        try context.save()
        #expect(snapshot.succeedingPreset == nil)
        #expect(preset.succeedingPreset == nil)

        preset.percentage = 60
        #expect(snapshot.percentage == 75)
        #expect(snapshot.maxIOB == 4.5)
        #expect(snapshot.overrideMaxIOB)
        #expect(!snapshot.overrideAutoISF)
        #expect(preset.settings?.templateFor === preset)
        #expect(try context.fetch(Override.eventFetchRequest()).count == 1)

        context.delete(preset)
        try context.save()
        #expect(snapshot.preset == nil)
        #expect(snapshot.enabled)
        #expect(try context.count(for: Override.fetchRequest()) == 1)
    }

    @Test(arguments: [
        "Core_Data",
        "OverrideRelationships"
    ])  func legacyStoreMigrationPreservesSettingsAndLinks(version: String) throws {
        let source = try model(version)
        // The old model's properties differ from today's generated subclasses.
        for entity in source.entities { entity.managedObjectClassName = "NSManagedObject" }
        let destination = try model("SucceedingOverrideRelationships")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("legacy.sqlite")
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: source)
        let store = try coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: url)
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        let preset = NSEntityDescription.insertNewObject(forEntityName: "OverridePresets", into: context)
        preset.setValue("exercise", forKey: "id")
        preset.setValue("Exercise", forKey: "name")
        let next = NSEntityDescription.insertNewObject(forEntityName: "OverridePresets", into: context)
        next.setValue("next-preset", forKey: "id")
        next.setValue("Recovery", forKey: "name")
        let settings: NSManagedObject
        if version == "Core_Data" {
            settings = preset
        } else {
            settings = NSEntityDescription.insertNewObject(forEntityName: "Override", into: context)
            settings.setValue(true, forKey: "isTemplate")
            preset.setValue(settings, forKey: "settings")
        }
        settings.setValue(75.0, forKey: "percentage")
        settings.setValue(NSDecimalNumber(string: "4.5"), forKey: "maxIOB")
        settings.setValue(true, forKey: "overrideMaxIOB")
        settings.setValue("next-preset", forKey: "succeeding")
        let event = NSEntityDescription.insertNewObject(forEntityName: "Override", into: context)
        event.setValue("exercise", forKey: "id")
        event.setValue(true, forKey: "isPreset")
        event.setValue(true, forKey: "enabled")
        event.setValue(80.0, forKey: "percentage")
        event.setValue("next-preset", forKey: "succeeding")
        if version != "Core_Data" { event.setValue(preset, forKey: "preset") }
        let dangling = NSEntityDescription.insertNewObject(forEntityName: "Override", into: context)
        dangling.setValue("deleted-preset", forKey: "succeeding")
        try context.save()
        try coordinator.remove(store)

        let container = NSPersistentContainer(name: "Core_Data", managedObjectModel: destination)
        container.persistentStoreDescriptions = [NSPersistentStoreDescription(url: url)]
        try OverrideRelationshipMigration.migrateIfNeeded(container)
        // Repeating the startup migration must be a no-op.
        try OverrideRelationshipMigration.migrateIfNeeded(container)
        var loadError: Error?
        container.loadPersistentStores { _, error in loadError = error }
        if let loadError { throw loadError }
        let migratedPresets = try container.viewContext.fetch(OverridePresets.fetchRequest())
        let migrated = try #require(migratedPresets.first { $0.id == "exercise" })
        let migratedNext = try #require(migratedPresets.first { $0.id == "next-preset" })
        #expect(migrated.name == "Exercise")
        #expect(migrated.percentage == 75)
        #expect(migrated.maxIOB == 4.5)
        #expect(migrated.overrideMaxIOB)
        #expect(migrated.succeedingPreset === migratedNext)
        #expect(migrated.settings?.isTemplate == true)
        let events = try container.viewContext.fetch(Override.eventFetchRequest())
        #expect(events.count == 2)
        let active = try #require(events.first { $0.enabled })
        #expect(active.preset === migrated)
        #expect(active.percentage == 80)
        #expect(active.succeedingPreset === migratedNext)
        #expect(events.first { !$0.enabled }?.succeedingPreset == nil)
        container.viewContext.delete(migratedNext)
        try container.viewContext.save()
        #expect(active.succeedingPreset == nil)
        #expect(migrated.succeedingPreset == nil)
    }
}
