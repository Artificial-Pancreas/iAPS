import CoreData
@testable import FreeAPS
import XCTest

/// The staged migration of the Core Data store to the model version with preset templates, on SQLite stores in a
/// temporary directory.
final class OverridePresetTemplateMigrationTests: XCTestCase {
    private let models = CoreDataModels.shared
    private let base = Date(timeIntervalSince1970: 1_700_000_000)
    private var directory: URL!
    private var coordinators: [NSPersistentStoreCoordinator] = []
    /// The `OverridePresets` rows `createV1Store` wrote (`presetRows`).
    private var upgradeDayPresets: [[String: String]] = []

    private struct PresetSpec {
        let id: String
        let name: String
        let percentage: Double
        let target: Decimal?
        let succeeding: String?
        let smbMinutes: Decimal?
        let advancedSettings: Bool
    }

    /// P3's successor does not exist.
    private let presetSpecs = [
        PresetSpec(
            id: "P1",
            name: "Exercise",
            percentage: 50,
            target: 140,
            succeeding: "P2",
            smbMinutes: 15,
            advancedSettings: true
        ),
        PresetSpec(
            id: "P2",
            name: "Recovery",
            percentage: 80,
            target: 110,
            succeeding: "P3",
            smbMinutes: nil,
            advancedSettings: false
        ),
        PresetSpec(
            id: "P3",
            name: "Night",
            percentage: 90,
            target: 0,
            succeeding: "GONE",
            smbMinutes: 30,
            advancedSettings: true
        ),
        PresetSpec(
            id: "P4",
            name: "Sick",
            percentage: 130,
            target: nil,
            succeeding: nil,
            smbMinutes: nil,
            advancedSettings: false
        )
    ]

    /// Oldest first: id, from a preset, enabled, percentage, succeeding. The last one is the active override; P9's preset
    /// was deleted.
    private let eventSpecs: [(String, Bool, Bool, Double, String?)] = [
        ("P1", true, false, 50, "P2"),
        ("tomb-1", false, false, 100, nil),
        ("P9", true, false, 70, "P1"),
        ("custom-1", false, false, 120, "GONE"),
        ("P2", true, true, 80, "P3")
    ]

    /// After the migration, oldest first: id(preset, succeeding preset, succeeding id, percentage).
    private let expectedEvents = [
        "P1(P1,P2,P2,50.0)", "tomb-1(-,-,-,100.0)", "P9(-,P1,P1,70.0)", "custom-1(-,-,GONE,120.0)", "P2(P2,P3,P3,80.0)"
    ]

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("OverridePresetTemplateMigrationTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for coordinator in coordinators {
            for store in coordinator.persistentStores {
                try? coordinator.remove(store)
            }
        }
        coordinators = []
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - Model and record

    /// An older build tells a newer store by the record of its version: the version a build runs with must leave one,
    /// and the ids are stored on devices.
    @MainActor func testEveryShippedModelVersionLeavesADataMigrationRecord() throws {
        let current = try XCTUnwrap(CoreDataModelVersion.current.dataMigration)
        XCTAssertEqual(current.id, "core-data-override-preset-templates")
        XCTAssertTrue(current.downgradable)
        XCTAssertFalse(try XCTUnwrap(current.downgradeInfo).isEmpty)
        XCTAssertFalse(current.description.isEmpty)
        XCTAssertNil(CoreDataModelVersion.v1.dataMigration)
        XCTAssertNil(CoreDataModelVersion.v2.dataMigration)

        let ids = CoreDataModelVersion.dataMigrations.map(\.id)
        XCTAssertEqual(ids, ["core-data-override-preset-templates"])
        XCTAssertEqual(Set(ids).count, ids.count)

        let registry = DataMigrations(defaults: UserDefaults(suiteName: "model-version-records-\(UUID().uuidString)")!)
            .builtInRegistry
        XCTAssertEqual(Array(registry.map(\.id).suffix(ids.count)), ids)
        XCTAssertEqual(Set(registry.map(\.id)).count, registry.count)
        XCTAssertEqual(registry.last?.downgradable, true)
    }

    /// An older build finds its presets in `OverridePresets`: the entity is V1's in every version, and `Override` only
    /// gains properties.
    func testOldEntitiesAreKept() throws {
        let v1 = try models.model(.v1)
        for version in [CoreDataModelVersion.v2, .v3] {
            let model = try models.model(version)
            XCTAssertEqual(
                model.entityVersionHashesByName["OverridePresets"],
                v1.entityVersionHashesByName["OverridePresets"],
                version.rawValue
            )
            let old = try XCTUnwrap(v1.entitiesByName["OverridePresets"])
            let kept = try XCTUnwrap(model.entitiesByName["OverridePresets"])
            XCTAssertEqual(attributeShapes(kept), attributeShapes(old), version.rawValue)
            XCTAssertTrue(kept.relationshipsByName.isEmpty, version.rawValue)

            let oldOverride = try XCTUnwrap(v1.entitiesByName["Override"])
            let override = try XCTUnwrap(model.entitiesByName["Override"])
            let shapes = attributeShapes(override)
            for (name, shape) in attributeShapes(oldOverride) {
                XCTAssertEqual(shapes[name], shape, "\(version.rawValue) Override.\(name)")
            }
        }
        // V2 is V3's shape, distinct only by a version hash modifier
        XCTAssertNotEqual(try models.model(.v2).versionChecksum, try models.model(.v3).versionChecksum)
        XCTAssertEqual(
            try attributeShapes(XCTUnwrap(models.model(.v2).entitiesByName["OverridePresetV2"])),
            try attributeShapes(XCTUnwrap(models.model(.v3).entitiesByName["OverridePresetV2"]))
        )
    }

    // MARK: - Migration

    func testMigratesV1Store() async throws {
        let url = storeURL()
        try createV1Store(at: url)
        XCTAssertEqual(matchingVersions(url), [.v1])
        let activeBefore = try activeOverrideInV1Store(at: url)

        let container = try loadedContainer(url)

        try verifyMigrated(container)
        let active = await activeOverride(in: container)
        let activeAfter = try XCTUnwrap(active)
        XCTAssertEqual(activeAfter.id, activeBefore.id)
        XCTAssertEqual(activeAfter.date, activeBefore.date)
        XCTAssertEqual(activeAfter.percentage, 80)
        XCTAssertEqual(activeAfter.succeeding, "P3")
    }

    func testCopyRunTwice() throws {
        let url = storeURL()
        try createV1Store(at: url)
        let coordinator = try openPlain(url, model: models.model(.v2), migrate: true)
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        try context.performAndWait {
            try OverridePresetTemplateMigration.copyPresets(in: context)
            try OverridePresetTemplateMigration.copyPresets(in: context)
        }
        close(coordinator)

        try verifyMigrated(loadedContainer(url))
    }

    func testRerunAfterAPartialSaveAndAFailure() throws {
        let url = storeURL()
        try createV1Store(at: url)

        // the copy saves P1 with a template, then fails
        let partialCopy: CoreDataStoreLoader.DataMove = { container in
            let context = container.newBackgroundContext()
            try context.performAndWait {
                let preset = NSEntityDescription.insertNewObject(forEntityName: "OverridePresetV2", into: context)
                preset.setValue("P1", forKey: "id")
                let template = NSEntityDescription.insertNewObject(forEntityName: "Override", into: context)
                let values: [String: Any] = [
                    "id": OverridePresetTemplate.id(forPreset: "P1"), "percentage": 50.0, "isTemplate": true, "enabled": false
                ]
                for (key, value) in values {
                    template.setValue(value, forKey: key)
                }
                preset.setValue(template, forKey: "settings")
                try context.save()
            }
            throw NSError(domain: "Test", code: 42, userInfo: [NSLocalizedDescriptionKey: "failed after a partial save"])
        }
        let failing = container(url)
        XCTAssertThrowsError(
            try CoreDataStoreLoader.loadStore(of: failing, models: models, legacyChecksums: [], moveData: partialCopy)
        ) { error in
            XCTAssertTrue(error is CoreDataStoreError)
        }
        XCTAssertTrue(failing.persistentStoreCoordinator.persistentStores.isEmpty)
        XCTAssertEqual(matchingVersions(url), [.v2])

        try verifyMigrated(loadedContainer(url))
    }

    func testStoreLeftAtV2() throws {
        let url = storeURL()
        try createV1Store(at: url)
        try close(openPlain(url, model: models.model(.v2), migrate: true))
        XCTAssertEqual(matchingVersions(url), [.v2])

        try verifyMigrated(loadedContainer(url))
    }

    func testStoreAtV3IsLeftAsItIs() throws {
        let url = storeURL()
        try createV1Store(at: url)
        try close(loadedContainer(url).persistentStoreCoordinator)
        XCTAssertEqual(matchingVersions(url), [.v3])

        let reopened = container(url)
        try CoreDataStoreLoader.loadStore(of: reopened, models: models, legacyChecksums: []) { _ in
            XCTFail("the copy must not run on a store at V3")
        }
        coordinators.append(reopened.persistentStoreCoordinator)
        try verifyMigrated(reopened)
    }

    func testNewInstall() throws {
        let url = storeURL()
        let container = try loadedContainer(url)

        XCTAssertEqual(container.persistentStoreCoordinator.persistentStores.count, 1)
        XCTAssertEqual(matchingVersions(url), [.v3])
        XCTAssertEqual(try count(in: container, "OverridePresets"), 0)
        XCTAssertEqual(try count(in: container, "OverridePresetV2"), 0)
        XCTAssertEqual(try count(in: container, "Override"), 0)
    }

    func testUnmatchedOlderShapeIsNormalisedThenMigrated() throws {
        let url = storeURL()
        try createV1Store(at: url, model: editedCopy(of: .v1))
        XCTAssertEqual(matchingVersions(url), [])

        try verifyMigrated(loadedContainer(url))
    }

    func testUnmatchedShapeOfTheCurrentVersionKeepsTheCopies() throws {
        let url = storeURL()
        try createV1Store(at: url)
        try close(loadedContainer(url).persistentStoreCoordinator)
        // a build that edited the current version in place
        try close(openPlain(url, model: editedCopy(of: .v3), migrate: true))
        XCTAssertEqual(matchingVersions(url), [])

        let container = self.container(url)
        try CoreDataStoreLoader.loadStore(of: container, models: models, legacyChecksums: []) { _ in
            XCTFail("normalised to V3: the presets are not copied again")
        }
        coordinators.append(container.persistentStoreCoordinator)
        try verifyMigrated(container)
    }

    func testLegacyChecksumGoesThroughTheLightweightStage() throws {
        let url = storeURL()
        let legacyModel = try editedCopy(of: .v1)
        try createV1Store(at: url, model: legacyModel)
        let metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(
            ofType: NSSQLiteStoreType,
            at: url,
            options: nil
        )
        let checksum = try XCTUnwrap(metadata["NSStoreModelVersionChecksumKey"] as? String)

        let container = self.container(url)
        try CoreDataStoreLoader.loadStore(of: container, models: models, legacyChecksums: [checksum])
        coordinators.append(container.persistentStoreCoordinator)
        try verifyMigrated(container)
    }

    // MARK: - Downgrade and upgrade again

    /// The new build edits, adds and deletes presets and starts an override from a preset with a successor; an older
    /// build then opens the store.
    func testDowngrade() async throws {
        let url = storeURL()
        try createV1Store(at: url)
        try await useInTheNewBuild(url)
        try verifyDowngraded(url)
    }

    private func verifyDowngraded(_ url: URL) throws {
        let coordinator = try openAsOlderBuild(url)
        XCTAssertEqual(matchingVersions(url), [.v1])
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        try context.performAndWait {
            // the presets of the upgrade day, with their settings
            XCTAssertEqual(try presetRows(in: context), upgradeDayPresets)

            // what the older build's active override query returns
            let active = try XCTUnwrap(olderBuildActiveOverride(in: context))
            XCTAssertEqual(active.value(forKey: "id") as? String, "P1")
            XCTAssertEqual(active.value(forKey: "succeeding") as? String, "P2")
            XCTAssertEqual(active.value(forKey: "isPreset") as? Bool, true)
            XCTAssertEqual(active.value(forKey: "percentage") as? Double, 55)

            // the templates: overrides that never were active
            let templates = try context.fetch(templateRowsRequest())
            XCTAssertEqual(templates.count, 4) // P1, P2, P3, P5
            for template in templates {
                XCTAssertNil(template.value(forKey: "date"))
                XCTAssertEqual(template.value(forKey: "enabled") as? Bool, false)
                XCTAssertEqual(template.value(forKey: "isPreset") as? Bool, false)
                XCTAssertNil(template.value(forKey: "succeeding"))
            }
            // the older build's code relies on every override having an id
            let all = try context.fetch(NSFetchRequest<NSManagedObject>(entityName: "Override"))
            XCTAssertTrue(all.allSatisfy { $0.value(forKey: "id") is String })
            XCTAssertEqual(all.count, eventSpecs.count + 2 + templates.count) // + the replaced override's tomb
        }
        close(coordinator)
    }

    /// With no override ever activated, the newest row of the older build's query is a template: disabled, so no active
    /// override.
    func testOlderBuildSeesNoActiveOverrideWithOnlyTemplates() throws {
        let url = storeURL()
        try createV1Store(at: url, events: false)
        try close(loadedContainer(url).persistentStoreCoordinator)

        let coordinator = try openAsOlderBuild(url)
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        try context.performAndWait {
            XCTAssertEqual(try context.count(for: templateRowsRequest()), presetSpecs.count)
            XCTAssertNil(try olderBuildActiveOverride(in: context))
        }
        close(coordinator)
    }

    /// Upgrading again after a downgrade copies the older build's presets again, with its edits; the templates the older
    /// build kept are deleted, real overrides are not.
    func testUpgradeAgainAfterADowngrade() async throws {
        let url = storeURL()
        try createV1Store(at: url)
        try await useInTheNewBuild(url)
        try upgradeAgainAfterADowngrade(url)
    }

    private func upgradeAgainAfterADowngrade(_ url: URL) throws {
        // the older build edits P2 and writes overrides
        let old = try openAsOlderBuild(url)
        let oldContext = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        oldContext.persistentStoreCoordinator = old
        let overridesBefore: [String] = try oldContext.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "OverridePresets")
            request.predicate = NSPredicate(format: "id == %@", "P2")
            try XCTUnwrap(oldContext.fetch(request).first).setValue(85.0, forKey: "percentage")
            // rows a real override never is, but that still must survive: no date, and a template-like id with a date
            let undated = NSEntityDescription.insertNewObject(forEntityName: "Override", into: oldContext)
            undated.setValue("undated", forKey: "id")
            let prefixed = NSEntityDescription.insertNewObject(forEntityName: "Override", into: oldContext)
            prefixed.setValue(OverridePresetTemplate.id(forPreset: "P1"), forKey: "id")
            prefixed.setValue(base.addingTimeInterval(-50000), forKey: "date")
            try oldContext.save()
            return try olderBuildOverrides(in: oldContext)
        }
        let olderBuildPresets = try oldContext.performAndWait { try presetRows(in: oldContext) }
        close(old)

        let container = try loadedContainer(url)
        XCTAssertEqual(matchingVersions(url), [.v3])
        try verifyUpgradedAgain(container, olderBuildPresets: olderBuildPresets, overrides: overridesBefore)

        // the copy again changes nothing
        let context = container.newBackgroundContext()
        try context.performAndWait {
            try OverridePresetTemplateMigration.copyPresets(in: context)
            try OverridePresetTemplateMigration.copyPresets(in: context)
        }
        try verifyUpgradedAgain(container, olderBuildPresets: olderBuildPresets, overrides: overridesBefore)
    }

    // MARK: - Stages and failures

    func testRealStageListConstructs() throws {
        let stages = try CoreDataStoreLoader.stages(
            models: models,
            legacyChecksums: CoreDataStoreLoader.legacyChecksums,
            moveData: { _ in }
        )
        _ = NSStagedMigrationManager(stages)

        let last = try XCTUnwrap(stages.last as? NSCustomMigrationStage)
        let appModel = CoreDataStack.shared.persistentContainer.managedObjectModel
        XCTAssertEqual(last.nextModel.versionChecksum, appModel.versionChecksum)
        XCTAssertTrue(appModel === models.current)

        let checksums = try CoreDataModelVersion.allCases.map { try models.model($0).versionChecksum }
        XCTAssertEqual(Set(checksums).count, CoreDataModelVersion.allCases.count)

        // with a legacy shape
        _ = NSStagedMigrationManager(
            try CoreDataStoreLoader.stages(models: models, legacyChecksums: ["legacy-shape"], moveData: { _ in })
        )
    }

    func testFailingMigrationThrowsFromTheStartupStep() async throws {
        let url = storeURL()
        try createV1Store(at: url)
        let container = self.container(url)

        do {
            try await CoreDataStoreLoader.loadStoreIfNeeded(of: container, legacyChecksums: []) { _ in
                throw NSError(domain: "Test", code: 7, userInfo: [NSLocalizedDescriptionKey: "data move failed"])
            }
            XCTFail("the load must throw")
        } catch {
            let storeError = try XCTUnwrap(error as? CoreDataStoreError)
            XCTAssertEqual(storeError.step, "migration")
            XCTAssertEqual((storeError.underlying as NSError).code, 7)
        }
        XCTAssertTrue(container.persistentStoreCoordinator.persistentStores.isEmpty)
        XCTAssertEqual(matchingVersions(url), [.v2])

        // the next start
        let next = self.container(url)
        try await CoreDataStoreLoader.loadStoreIfNeeded(of: next, legacyChecksums: [])
        coordinators.append(next.persistentStoreCoordinator)
        try verifyMigrated(next)
    }

    func testUnreadableStoreThrows() throws {
        let url = storeURL()
        try Data("not a store".utf8).write(to: url)

        XCTAssertThrowsError(
            try CoreDataStoreLoader
                .loadStore(of: container(url), models: models, legacyChecksums: [])
        ) { error in
            XCTAssertEqual((error as? CoreDataStoreError)?.step, "metadata")
        }
        XCTAssertEqual(try Data(contentsOf: url), Data("not a store".utf8))
    }

    // MARK: - Helpers

    private func storeURL() -> URL {
        directory.appendingPathComponent("Core_Data.sqlite")
    }

    private func container(_ url: URL) -> NSPersistentContainer {
        let container = NSPersistentContainer(name: "Core_Data", managedObjectModel: models.current)
        container.persistentStoreDescriptions = [NSPersistentStoreDescription(url: url)]
        return container
    }

    private func loadedContainer(_ url: URL) throws -> NSPersistentContainer {
        let container = self.container(url)
        try CoreDataStoreLoader.loadStore(of: container, models: models, legacyChecksums: [])
        coordinators.append(container.persistentStoreCoordinator)
        return container
    }

    private func openPlain(
        _ url: URL,
        model: NSManagedObjectModel,
        migrate: Bool = false
    ) throws -> NSPersistentStoreCoordinator {
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let options: [String: Any] = migrate ?
            [NSMigratePersistentStoresAutomaticallyOption: true, NSInferMappingModelAutomaticallyOption: true] : [:]
        try coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: url, options: options)
        coordinators.append(coordinator)
        return coordinator
    }

    private func close(_ coordinator: NSPersistentStoreCoordinator) {
        for store in coordinator.persistentStores {
            try? coordinator.remove(store)
        }
    }

    private func matchingVersions(_ url: URL) -> [CoreDataModelVersion] {
        guard let metadata = try? NSPersistentStoreCoordinator.metadataForPersistentStore(
            ofType: NSSQLiteStoreType,
            at: url,
            options: nil
        ) else { return [] }
        return CoreDataModelVersion.allCases.filter {
            (try? models.model($0))?.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata) ?? false
        }
    }

    /// A copy of `version` as edited in place by another build: `Readings.direction` removed, `Readings.extra` added.
    private func editedCopy(of version: CoreDataModelVersion) throws -> NSManagedObjectModel {
        let model = try XCTUnwrap(try models.model(version).copy() as? NSManagedObjectModel)
        for entity in model.entities {
            entity.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
        }
        let readings = try XCTUnwrap(model.entitiesByName["Readings"])
        let extra = NSAttributeDescription()
        extra.name = "extra"
        extra.attributeType = .stringAttributeType
        extra.isOptional = true
        readings.properties = readings.properties.filter { $0.name != "direction" } + [extra]
        return model
    }

    /// A store of `model` (V1 by default; it must have V1's override entities) with presets, overrides (unless not
    /// `events`) and other rows.
    private func createV1Store(at url: URL, model: NSManagedObjectModel? = nil, events: Bool = true) throws {
        let coordinator = try openPlain(url, model: model ?? models.model(.v1))
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        try context.performAndWait {
            func insert(_ entity: String, _ values: [String: Any?]) {
                let object = NSEntityDescription.insertNewObject(forEntityName: entity, into: context)
                for (key, value) in values {
                    object.setValue(value, forKey: key)
                }
            }
            for (index, spec) in presetSpecs.enumerated() {
                insert("OverridePresets", [
                    "id": spec.id,
                    "name": spec.name,
                    "emoji": "🏃",
                    "percentage": spec.percentage,
                    "target": spec.target.map { $0 as NSDecimalNumber },
                    "succeeding": spec.succeeding,
                    "smbMinutes": spec.smbMinutes.map { $0 as NSDecimalNumber },
                    "advancedSettings": spec.advancedSettings,
                    "duration": NSDecimalNumber(value: 60 + index),
                    "isfAndCr": index.isMultiple(of: 2),
                    // newer than every override: an event fetch that included templates would see one as the newest
                    "date": base.addingTimeInterval(10000 + Double(index))
                ])
            }
            for (index, event) in (events ? eventSpecs : []).enumerated() {
                insert("Override", [
                    "id": event.0,
                    "isPreset": event.1,
                    "enabled": event.2,
                    "percentage": event.3,
                    "succeeding": event.4,
                    "target": NSDecimalNumber(value: 100),
                    "duration": NSDecimalNumber(value: 90),
                    "date": base.addingTimeInterval(1000 + Double(index))
                ])
            }
            insert("Auto_ISF", ["id": "P1", "autoisf": true, "autoisf_max": NSDecimalNumber(value: 1.5)])
            insert("TempTargets", ["id": "tt-1", "active": true, "date": base])
            for index in 0 ..< 100 {
                insert("Readings", ["date": base.addingTimeInterval(Double(index) * 300), "glucose": Int16(100 + index)])
            }
            try context.save()
            upgradeDayPresets = try presetRows(in: context)
        }
        close(coordinator)
    }

    /// The `OverridePresets` rows, every V1 attribute as text (dates as their exact time interval), ordered by id.
    private func presetRows(in context: NSManagedObjectContext) throws -> [[String: String]] {
        let names = try XCTUnwrap(models.model(.v1).entitiesByName["OverridePresets"]).attributesByName.keys
        let request = NSFetchRequest<NSManagedObject>(entityName: "OverridePresets")
        return try context.fetch(request).map { preset in
            var row: [String: String] = [:]
            for name in names {
                row[name] = text(preset.value(forKey: name))
            }
            return row
        }
        .sorted { ($0["id"] ?? "") < ($1["id"] ?? "") }
    }

    private func presetRows(of container: NSPersistentContainer) throws -> [[String: String]] {
        let context = container.newBackgroundContext()
        return try context.performAndWait { try presetRows(in: context) }
    }

    private func text(_ value: Any?) -> String {
        switch value {
        case nil: return "nil"
        case let date as Date: return "date:\(date.timeIntervalSinceReferenceDate)"
        case let value?: return "\(value)"
        }
    }

    private func attributeShapes(_ entity: NSEntityDescription) -> [String: String] {
        entity.attributesByName.mapValues { attribute in
            "\(attribute.attributeType.rawValue) optional:\(attribute.isOptional) default:\(text(attribute.defaultValue))"
        }
    }

    /// Opens the store the way an older build does: a plain coordinator with V1, automatic lightweight migration.
    private func openAsOlderBuild(_ url: URL) throws -> NSPersistentStoreCoordinator {
        try openPlain(url, model: models.model(.v1), migrate: true)
    }

    /// The older build's active override: the newest `Override` row, when enabled.
    private func olderBuildActiveOverride(in context: NSManagedObjectContext) throws -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: "Override")
        request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
        request.fetchLimit = 1
        guard let newest = try context.fetch(request).first, newest.value(forKey: "enabled") as? Bool == true
        else { return nil }
        return newest
    }

    /// The templates as the older build keeps them (no flag, no links). Works on every version.
    private func templateRowsRequest() -> NSFetchRequest<NSManagedObject> {
        let request = NSFetchRequest<NSManagedObject>(entityName: "Override")
        request.predicate = NSPredicate(format: "date == nil AND id BEGINSWITH %@", OverridePresetTemplate.idPrefix)
        return request
    }

    /// The overrides of the older build (not the templates it keeps), as text, ordered.
    private func olderBuildOverrides(in context: NSManagedObjectContext) throws -> [String] {
        let request = NSFetchRequest<NSManagedObject>(entityName: "Override")
        request.predicate = NSPredicate(format: "NOT (date == nil AND id BEGINSWITH %@)", OverridePresetTemplate.idPrefix)
        return try context.fetch(request).map(describeOverride).sorted()
    }

    private func describeOverride(_ row: NSManagedObject) -> String {
        ["id", "date", "enabled", "isPreset", "percentage", "succeeding", "duration", "target"]
            .map { "\($0)=\(text(row.value(forKey: $0)))" }
            .joined(separator: " ")
    }

    /// In the new build: P1 edited, P5 added, P4 deleted, an override started from P1 (successor P2).
    private func useInTheNewBuild(_ url: URL) async throws {
        let container = try loadedContainer(url)
        let storage = OverrideStorage(appCoordinator: AppCoordinator(), context: container.newBackgroundContext())
        await storage.updateOverridePreset(
            OverridePresetsSnapshot(
                id: "P1",
                name: "Exercise",
                percentage: 55,
                duration: 60,
                advancedSettings: false,
                succeeding: "P2"
            )
        )
        await storage.storeOverridePreset(
            OverridePresetsSnapshot(id: "P5", name: "New", percentage: 70, advancedSettings: false, succeeding: "P1")
        )
        await storage.deleteOverridePresets(ids: ["P4"])
        let fetched = await storage.fetchOverridePreset(id: "P1")
        let p1 = try XCTUnwrap(fetched)
        let activated = await storage.activateOverrideFromPreset(preset: p1, fromSavedPreset: true)
        XCTAssertEqual(activated?.activated.succeeding, "P2")
        XCTAssertEqual(activated?.replaced?.override.id, "P2")
        let presets = await storage.fetchOverridePresets()
        XCTAssertEqual(presets.map(\.id).sorted(), ["P1", "P2", "P3", "P5"])
        // OverridePresets is not touched
        XCTAssertEqual(try presetRows(of: container), upgradeDayPresets)
        close(container.persistentStoreCoordinator)
    }

    private func verifyUpgradedAgain(
        _ container: NSPersistentContainer,
        olderBuildPresets: [[String: String]],
        overrides: [String]
    ) throws {
        let context = container.newBackgroundContext()
        try context.performAndWait {
            XCTAssertEqual(try presetRows(in: context), olderBuildPresets)

            // the copies: the older build's presets, with its edit of P2
            let presets = try context.fetch(OverridePresetV2.fetchRequest() as NSFetchRequest<OverridePresetV2>)
            XCTAssertEqual(presets.compactMap(\.id).sorted(), ["P1", "P2", "P3", "P4"])
            for old in olderBuildPresets {
                let preset = try XCTUnwrap(presets.first { $0.id == old["id"] })
                let template = try XCTUnwrap(preset.settings)
                for (key, value) in old where key != "succeeding" {
                    let copied = ["id", "name", "emoji", "date"].contains(key) ? preset.value(forKey: key) : template
                        .value(forKey: key)
                    XCTAssertEqual(text(copied), value, "\(old["id"] ?? "?").\(key)")
                }
                XCTAssertEqual(template.id, OverridePresetTemplate.id(forPreset: preset.id))
            }
            XCTAssertEqual(presets.first { $0.id == "P2" }?.settings?.percentage, 85)
            XCTAssertEqual(presets.first { $0.id == "P1" }?.settings?.percentage, 50)

            // the templates the older build kept are gone; the new ones are linked
            let templates = NSFetchRequest<Override>(entityName: "Override")
            templates.predicate = OverridePresetTemplate.anyTemplate
            let found = try context.fetch(templates)
            XCTAssertEqual(found.count, 4)
            XCTAssertTrue(found.allSatisfy { $0.isTemplate && $0.templateFor != nil })

            // the overrides are untouched, and linked again
            let events = NSFetchRequest<Override>(entityName: "Override")
            events.predicate = NSPredicate(format: "isTemplate == NO")
            XCTAssertEqual(try context.fetch(events).map(describeOverride).sorted(), overrides)
            events.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
            events.fetchLimit = 1
            let running = try XCTUnwrap(context.fetch(events).first)
            XCTAssertTrue(running.enabled)
            XCTAssertEqual(running.preset?.id, "P1")
            XCTAssertEqual(running.succeedingPreset?.id, "P2")
            XCTAssertEqual(running.succeeding, "P2")
        }
    }

    private func activeOverrideInV1Store(at url: URL) throws -> (id: String, date: Date) {
        let coordinator = try openPlain(url, model: models.model(.v1))
        defer { close(coordinator) }
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Override")
            request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
            request.fetchLimit = 1
            let newest = try XCTUnwrap(context.fetch(request).first)
            XCTAssertEqual(newest.value(forKey: "enabled") as? Bool, true)
            return (try XCTUnwrap(newest.value(forKey: "id") as? String), try XCTUnwrap(newest.value(forKey: "date") as? Date))
        }
    }

    /// What the loop reads.
    private func activeOverride(in container: NSPersistentContainer) async -> OverrideSnapshot? {
        await OverrideStorage(appCoordinator: AppCoordinator(), context: container.newBackgroundContext())
            .fetchCurrentActiveOverride()
    }

    private func count(in container: NSPersistentContainer, _ entity: String, _ predicate: NSPredicate? = nil) throws -> Int {
        let context = container.newBackgroundContext()
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: entity)
            request.predicate = predicate
            return try context.count(for: request)
        }
    }

    private func verifyMigrated(_ container: NSPersistentContainer) throws {
        XCTAssertEqual(matchingVersions(try XCTUnwrap(container.persistentStoreDescriptions.first?.url)), [.v3])
        let context = container.newBackgroundContext()
        try context.performAndWait {
            // the old rows are left as they were
            XCTAssertEqual(try presetRows(in: context), upgradeDayPresets)

            let presets = try context.fetch(OverridePresetV2.fetchRequest() as NSFetchRequest<OverridePresetV2>)
            XCTAssertEqual(presets.count, presetSpecs.count)
            for (index, spec) in presetSpecs.enumerated() {
                let preset = try XCTUnwrap(presets.first { $0.id == spec.id }, spec.id)
                XCTAssertEqual(preset.name, spec.name)
                XCTAssertEqual(preset.emoji, "🏃")
                XCTAssertEqual(preset.date, base.addingTimeInterval(10000 + Double(index)))
                let template = try XCTUnwrap(preset.settings, "template of \(spec.id)")
                XCTAssertTrue(template.isTemplate)
                XCTAssertFalse(template.enabled)
                XCTAssertFalse(template.isPreset)
                XCTAssertNil(template.date)
                XCTAssertNil(template.succeeding)
                XCTAssertEqual(template.id, OverridePresetTemplate.idPrefix + spec.id)
                XCTAssertEqual(template.percentage, spec.percentage)
                XCTAssertEqual(template.target?.decimalValue, spec.target, spec.id)
                XCTAssertEqual(template.smbMinutes?.decimalValue, spec.smbMinutes, spec.id)
                XCTAssertEqual(template.advancedSettings, spec.advancedSettings)
                XCTAssertEqual(template.duration?.decimalValue, Decimal(60 + index))
                XCTAssertEqual(template.isfAndCr, index.isMultiple(of: 2))
                // dangling successor ids become no successor
                let successor = spec.succeeding.flatMap { id in presetSpecs.contains { $0.id == id } ? id : nil }
                XCTAssertEqual(template.succeedingPreset?.id, successor, spec.id)
            }

            let templates = NSFetchRequest<NSManagedObject>(entityName: "Override")
            templates.predicate = NSPredicate(format: "isTemplate == YES")
            XCTAssertEqual(try context.count(for: templates), presetSpecs.count)
            XCTAssertEqual(try context.count(for: templateRowsRequest()), presetSpecs.count)

            let events = Override.fetchRequest() as NSFetchRequest<Override>
            events.predicate = NSPredicate(format: "isTemplate == NO")
            events.sortDescriptors = [NSSortDescriptor(key: "date", ascending: true)]
            let described = try context.fetch(events).map { event in
                "\(event.id ?? "?")(\(event.preset?.id ?? "-"),\(event.succeedingPreset?.id ?? "-"),\(event.succeeding ?? "-"),\(event.percentage))"
            }
            XCTAssertEqual(described, expectedEvents)
            for (event, spec) in zip(try context.fetch(events), eventSpecs) {
                XCTAssertEqual(event.enabled, spec.2)
                XCTAssertEqual(event.isPreset, spec.1)
                XCTAssertEqual(event.target?.decimalValue, 100)
            }

            XCTAssertEqual(try context.count(for: NSFetchRequest<NSManagedObject>(entityName: "Readings")), 100)
            XCTAssertEqual(try context.count(for: NSFetchRequest<NSManagedObject>(entityName: "TempTargets")), 1)
            let aisf = try context.fetch(Auto_ISF.fetchRequest() as NSFetchRequest<Auto_ISF>)
            XCTAssertEqual(aisf.map(\.id), ["P1"])
            XCTAssertEqual(aisf.first?.autoisf, true)
            XCTAssertEqual(aisf.first?.autoisf_max?.decimalValue, 1.5)
        }
    }
}
