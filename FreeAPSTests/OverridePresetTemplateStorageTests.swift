import CoreData
@testable import FreeAPS
import XCTest

/// `OverrideStorage` with presets whose settings live in template overrides, on a SQLite store in a temporary directory.
final class OverridePresetTemplateStorageTests: XCTestCase {
    private var directory: URL!
    private var container: NSPersistentContainer!
    private var storageContext: NSManagedObjectContext!
    private var storage: OverrideStorage!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("OverridePresetTemplateStorageTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        container = NSPersistentContainer(name: "Core_Data", managedObjectModel: CoreDataModels.shared.current)
        container.persistentStoreDescriptions = [
            NSPersistentStoreDescription(url: directory.appendingPathComponent("Core_Data.sqlite"))
        ]
        try CoreDataStoreLoader.loadStore(of: container, legacyChecksums: [])
        storageContext = container.newBackgroundContext()
        storage = OverrideStorage(appCoordinator: AppCoordinator(), context: storageContext)
    }

    override func tearDownWithError() throws {
        let coordinator = container.persistentStoreCoordinator
        for store in coordinator.persistentStores {
            try? coordinator.remove(store)
        }
        try? FileManager.default.removeItem(at: directory)
    }

    func testActiveOverrideIgnoresATemplateWithTheNewestDate() async throws {
        await storage.storeOverridePreset(preset("P", percentage: 50))
        let custom = preset("custom", percentage: 120)
        _ = await storage.activateOverrideFromPreset(preset: custom, fromSavedPreset: false)

        // a template that sorts as the newest row
        try modify { context in
            let template = try XCTUnwrap(self.presetRecord("P", in: context)?.settings)
            template.date = Date().addingTimeInterval(.hours(1))
        }
        XCTAssertTrue(try newestRowIsATemplate())

        let active = await storage.fetchCurrentActiveOverride()
        XCTAssertEqual(active?.id, "custom")
        XCTAssertEqual(active?.percentage, 120)
    }

    func testPresetEditDoesNotChangeTheRunningOverride() async throws {
        await storage.storeOverridePreset(preset("P", percentage: 50, target: 140))
        let stored = try await fetchPreset("P")
        XCTAssertEqual(stored.percentage, 50)
        let activated = await storage.activateOverrideFromPreset(preset: stored, fromSavedPreset: true)
        XCTAssertNotNil(activated)

        await storage.updateOverridePreset(preset("P", percentage: 80, target: 100))

        let edited = try await fetchPreset("P")
        XCTAssertEqual(edited.percentage, 80)
        XCTAssertEqual(edited.target, 100)
        let active = await storage.fetchCurrentActiveOverride()
        XCTAssertEqual(active?.id, "P")
        XCTAssertEqual(active?.percentage, 50)
        XCTAssertEqual(active?.target, 140)
        try read { context in
            let event = try XCTUnwrap(self.activeRecord(in: context))
            XCTAssertEqual(event.preset?.id, "P")
            XCTAssertFalse(event.isTemplate)
            XCTAssertEqual(try context.count(for: self.templatesRequest()), 1)
            let template = try XCTUnwrap(self.presetRecord("P", in: context)?.settings)
            XCTAssertEqual(template.id, OverridePresetTemplate.idPrefix + "P")
            XCTAssertNil(template.date)
            XCTAssertFalse(template.enabled)
            XCTAssertFalse(template.isPreset)
            XCTAssertNil(template.succeeding)
            XCTAssertEqual(template.percentage, 80)
            // the older build's presets are not written
            XCTAssertEqual(try context.count(for: NSFetchRequest<NSManagedObject>(entityName: "OverridePresets")), 0)
        }
    }

    func testActivationResolvesTheSuccessorAndThePreset() async throws {
        await storage.storeOverridePreset(preset("B", percentage: 90))
        await storage.storeOverridePreset(preset("A", percentage: 50, duration: 60, succeeding: "B"))

        let fromPreset = try await fetchPreset("A")
        let activated = await storage.activateOverrideFromPreset(preset: fromPreset, fromSavedPreset: true)
        XCTAssertEqual(activated?.activated.succeeding, "B")
        let active = await storage.fetchCurrentActiveOverride()
        XCTAssertEqual(active?.succeeding, "B")
        try read { context in
            let event = try XCTUnwrap(self.activeRecord(in: context))
            XCTAssertEqual(event.preset?.id, "A")
            XCTAssertEqual(event.succeedingPreset?.id, "B")
            // the id an older build reads
            XCTAssertEqual(event.succeeding, "B")
        }

        // a custom override: no preset, a successor that does not exist is none
        let custom = preset("custom", percentage: 110, duration: 30, succeeding: "missing")
        let replaced = await storage.activateOverrideFromPreset(preset: custom, fromSavedPreset: false)
        XCTAssertEqual(replaced?.replaced?.override.id, "A")
        XCTAssertNil(replaced?.activated.succeeding)
        try read { context in
            let event = try XCTUnwrap(self.activeRecord(in: context))
            XCTAssertEqual(event.id, "custom")
            XCTAssertNil(event.preset)
            XCTAssertNil(event.succeedingPreset)
            XCTAssertNil(event.succeeding)
        }
    }

    func testDeletingAPresetDeletesItsTemplateAndClearsTheLinks() async throws {
        await storage.storeOverridePreset(preset("B", percentage: 90))
        await storage.storeOverridePreset(preset("A", percentage: 50, duration: 60, succeeding: "B"))
        let fromPreset = try await fetchPreset("A")
        _ = await storage.activateOverrideFromPreset(preset: fromPreset, fromSavedPreset: true)

        await storage.deleteOverridePresets(ids: ["B"])

        let presetA = try await fetchPreset("A")
        XCTAssertNil(presetA.succeeding)
        let presets = await storage.fetchOverridePresets()
        XCTAssertEqual(presets.map(\.id), ["A"])
        let activeAfterSuccessorDeleted = await storage.fetchCurrentActiveOverride()
        XCTAssertEqual(activeAfterSuccessorDeleted?.id, "A")
        XCTAssertNil(activeAfterSuccessorDeleted?.succeeding)
        try read { context in
            XCTAssertEqual(try context.count(for: self.templatesRequest()), 1)
            // the id an older build reads is cleared with the link
            let event = try XCTUnwrap(self.activeRecord(in: context))
            XCTAssertNil(event.succeedingPreset)
            XCTAssertNil(event.succeeding)
        }

        await storage.deleteOverridePresets(ids: ["A"])

        try read { context in
            XCTAssertEqual(try context.count(for: self.templatesRequest()), 0)
            let event = try XCTUnwrap(self.activeRecord(in: context))
            XCTAssertNil(event.preset)
            XCTAssertTrue(event.enabled)
        }
        let active = await storage.fetchCurrentActiveOverride()
        XCTAssertEqual(active?.id, "A")
        XCTAssertEqual(active?.percentage, 50)
    }

    func testDeletingAllOverridesKeepsTheTemplates() async throws {
        await storage.storeOverridePreset(preset("A", percentage: 50))
        await storage.storeOverridePreset(preset("B", percentage: 90))
        let fromPreset = try await fetchPreset("A")
        _ = await storage.activateOverrideFromPreset(preset: fromPreset, fromSavedPreset: true)
        _ = await storage.cancelActiveOverride()

        let context = storageContext!
        await CoreDataStack.deleteAll(entity: "Override", in: container) { objectIDs in
            NSManagedObjectContext.mergeChanges(fromRemoteContextSave: [NSDeletedObjectsKey: objectIDs], into: [context])
        }

        try read { context in
            XCTAssertEqual(try context.count(for: self.templatesRequest()), 2)
            XCTAssertEqual(try context.count(for: NSFetchRequest<NSManagedObject>(entityName: "Override")), 2)
        }
        let presets = await storage.fetchOverridePresets()
        XCTAssertEqual(presets.map(\.id), ["A", "B"])
        XCTAssertEqual(presets.map(\.percentage), [50, 90])
        let active = await storage.fetchCurrentActiveOverride()
        XCTAssertNil(active)

        await CoreDataStack.deleteAll(entity: "OverridePresetV2", in: container) { _ in }

        try read { context in
            XCTAssertEqual(try context.count(for: NSFetchRequest<NSManagedObject>(entityName: "OverridePresetV2")), 0)
            XCTAssertEqual(try context.count(for: NSFetchRequest<NSManagedObject>(entityName: "Override")), 0)
        }
    }

    func testRestoreLinksASuccessorStoredLater() async throws {
        await storage.storeOverridePresets([
            preset("A", percentage: 50, duration: 60, succeeding: "B"),
            preset("B", percentage: 90, duration: 60, succeeding: "C"),
            preset("C", percentage: 110)
        ])

        let presets = await storage.fetchOverridePresets()
        XCTAssertEqual(presets.map(\.id), ["A", "B", "C"])
        XCTAssertEqual(presets.map(\.succeeding), ["B", "C", nil])
        XCTAssertEqual(presets.map(\.percentage), [50, 90, 110])
    }

    func testSnapshotsRoundTripTheSuccessor() async throws {
        await storage.storeOverridePreset(preset("B", percentage: 90))
        await storage.storeOverridePreset(preset("A", percentage: 50, duration: 60, succeeding: "B"))
        var fetched = try await fetchPreset("A")
        XCTAssertEqual(fetched.succeeding, "B")

        await storage.updateOverridePreset(preset("A", percentage: 50, duration: 60, succeeding: nil))
        fetched = try await fetchPreset("A")
        XCTAssertNil(fetched.succeeding)

        // itself
        await storage.updateOverridePreset(preset("A", percentage: 50, duration: 60, succeeding: "A"))
        fetched = try await fetchPreset("A")
        XCTAssertNil(fetched.succeeding)

        await storage.updateOverridePreset(preset("A", percentage: 50, duration: 60, succeeding: "missing"))
        fetched = try await fetchPreset("A")
        XCTAssertNil(fetched.succeeding)

        await storage.updateOverridePreset(preset("A", percentage: 50, duration: 60, succeeding: "B"))
        let roundTripped = try await fetchPreset("A")
        XCTAssertEqual(roundTripped.succeeding, "B")
        XCTAssertEqual(roundTripped.duration, 60)
        XCTAssertEqual(roundTripped.name, "A name")
    }

    // MARK: - Helpers

    private func preset(
        _ id: String,
        percentage: Double,
        target: Decimal? = nil,
        duration: Decimal? = nil,
        succeeding: String? = nil
    ) -> OverridePresetsSnapshot {
        OverridePresetsSnapshot(
            id: id,
            name: "\(id) name",
            percentage: percentage,
            duration: duration,
            target: target,
            advancedSettings: false,
            succeeding: succeeding
        )
    }

    private func fetchPreset(_ id: String) async throws -> OverridePresetsSnapshot {
        let fetched = await storage.fetchOverridePreset(id: id)
        return try XCTUnwrap(fetched)
    }

    private func presetRecord(_ id: String, in context: NSManagedObjectContext) throws -> OverridePresetV2? {
        let request = OverridePresetV2.fetchRequest() as NSFetchRequest<OverridePresetV2>
        request.predicate = NSPredicate(format: "id == %@", id)
        return try context.fetch(request).first
    }

    private func templatesRequest() -> NSFetchRequest<NSManagedObject> {
        let request = NSFetchRequest<NSManagedObject>(entityName: "Override")
        request.predicate = NSPredicate(format: "isTemplate == YES")
        return request
    }

    /// The newest override event.
    private func activeRecord(in context: NSManagedObjectContext) throws -> Override? {
        let request = Override.fetchRequest() as NSFetchRequest<Override>
        request.predicate = NSPredicate(format: "isTemplate == NO")
        request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
        request.fetchLimit = 1
        return try context.fetch(request).first
    }

    /// Whether the newest `Override` row of any kind is a template.
    private func newestRowIsATemplate() throws -> Bool {
        let context = container.newBackgroundContext()
        return try context.performAndWait {
            let request = Override.fetchRequest() as NSFetchRequest<Override>
            request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
            request.fetchLimit = 1
            return try XCTUnwrap(context.fetch(request).first).isTemplate
        }
    }

    private func read(_ block: (NSManagedObjectContext) throws -> Void) throws {
        let context = container.newBackgroundContext()
        try context.performAndWait {
            try block(context)
        }
    }

    private func modify(_ block: (NSManagedObjectContext) throws -> Void) throws {
        let context = container.newBackgroundContext()
        try context.performAndWait {
            try block(context)
            try context.save()
        }
    }
}
