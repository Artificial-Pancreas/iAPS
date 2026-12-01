import Combine
@testable import FreeAPS
import LoopKit
import Swinject
import XCTest

class FileStorageTests: XCTestCase {
    let fileStorage = BaseFileStorage()

    struct DummyObject: JSON {
        let id: String
        let value: Decimal
    }

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    /// Every stored setting must survive a save and a reload: `FreeAPSSettings` decodes key by key (to accept
    /// incomplete files), so a property the decoder misses silently reverts to its default on every app start.
    /// Every encoded value gets a non-default one, a nested object's field by field (`nightTime.startHour`), so a new
    /// property, or a field a nested decoder misses, is covered without listing it here; one whose type rejects the
    /// generic change (an enum, a date) gets its value in `seed` (which sets only that value, not its object's others).
    func testFreeAPSSettingsRoundTripKeepsEveryProperty() throws {
        var seed = FreeAPSSettings()
        seed.units = .mgdL
        seed.displayOnWatch = .steps
        seed.lightMode = .dark
        seed.birthDate = Date(timeIntervalSince1970: 643_000_000)

        let defaults = try leaves(jsonObject(FreeAPSSettings()))
        let expected = try nonDefault(jsonObject(seed), defaults: jsonObject(FreeAPSSettings()))
        let expectedLeaves = leaves(expected)
        for (path, value) in expectedLeaves {
            XCTAssertNotEqual(value as? NSObject, defaults[path] as? NSObject, "\(path): give it a non-default value in seed")
        }

        let decoded = try JSONCoding.decoder.decode(
            FreeAPSSettings.self,
            from: JSONSerialization.data(withJSONObject: expected)
        )
        let actual = try leaves(jsonObject(decoded))

        XCTAssertEqual(Set(actual.keys), Set(expectedLeaves.keys))
        for (path, value) in expectedLeaves {
            XCTAssertEqual(actual[path] as? NSObject, value as? NSObject, "\(path) is not decoded")
        }
        XCTAssertEqual(decoded.ketoProtectBasalPercent, 21)
    }

    private func jsonObject(_ settings: FreeAPSSettings) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONCoding.encoder.encode(settings)) as? [String: Any])
    }

    /// `seed`'s values, each one equal to its default changed (`nonDefault`); a nested object field by field, whatever
    /// `seed` set in it.
    private func nonDefault(_ seed: [String: Any], defaults: [String: Any]) -> [String: Any] {
        var result: [String: Any] = [:]
        for (key, value) in seed {
            if let nested = value as? [String: Any] {
                result[key] = nonDefault(nested, defaults: defaults[key] as? [String: Any] ?? [:])
            } else if (value as? NSObject) == (defaults[key] as? NSObject) {
                result[key] = nonDefault(value)
            } else {
                result[key] = value
            }
        }
        return result
    }

    private func nonDefault(_ value: Any) -> Any {
        switch value {
        case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID():
            return !number.boolValue
        case let number as NSNumber:
            // A whole number, so Decimal and Double settings round-trip exactly
            return Int(number.doubleValue.rounded(.down)) + 1
        case let string as String:
            return string + " (changed)"
        default:
            return value
        }
    }

    /// Every value of `object` that is not an object, by its path (`nightTime.startHour`).
    private func leaves(_ object: [String: Any], prefix: String = "") -> [String: Any] {
        var result: [String: Any] = [:]
        for (key, value) in object {
            if let nested = value as? [String: Any] {
                result.merge(leaves(nested, prefix: prefix + key + "."), uniquingKeysWith: { first, _ in first })
            } else {
                result[prefix + key] = value
            }
        }
        return result
    }

    // MARK: - Device alerts (alerthistory.json)

    /// Entries written before device alerts were reworked: none of the new keys. The old code never wrote
    /// `triggerInterval` or `primitiveInterruptionLevel` either (it filled them with `NSNumber as? Decimal`,
    /// which is always nil).
    private let legacyAlertJSON = """
    [
      {
        "alertIdentifier" : "podExpiring",
        "issuedDate" : "2026-11-20T10:00:00.000Z",
        "managerIdentifier" : "Omnipod-Dash",
        "triggerType" : 0,
        "contentTitle" : "Pod Expiring",
        "contentBody" : "Change the pod soon"
      },
      {
        "alertIdentifier" : "lowReservoir",
        "acknowledgedDate" : "2026-11-20T11:00:05.000Z",
        "issuedDate" : "2026-11-20T11:00:00.000Z",
        "managerIdentifier" : "Omnipod-Dash",
        "triggerType" : 2,
        "contentBody" : "10 U left",
        "errorMessage" : "not connected"
      }
    ]
    """

    func testLegacyAlertEntriesStillDecode() throws {
        let entries = try JSONCoding.decoder.decode([AlertEntry].self, from: Data(legacyAlertJSON.utf8))
        XCTAssertEqual(entries.count, 2)

        let unacknowledged = entries[0]
        XCTAssertNil(unacknowledged.syncIdentifier)
        XCTAssertEqual(unacknowledged.identity, AlertIdentity(managerIdentifier: "Omnipod-Dash", alertIdentifier: "podExpiring"))
        // Shown immediately by the old code, so it counts as fired: presentable, never pending.
        XCTAssertTrue(unacknowledged.isPresentable)
        XCTAssertFalse(unacknowledged.isPending)
        XCTAssertFalse(unacknowledged.requiresNotificationRequest)
        XCTAssertEqual(unacknowledged.interruptionLevel, .timeSensitive)
        XCTAssertNotEqual(entries[0].storageIdentifier, entries[1].storageIdentifier)

        // A legacy repeating entry has no `firedDate`, so nothing re-arms a notification for it.
        let repeating = entries[1]
        XCTAssertTrue(repeating.isRepeating)
        XCTAssertNotNil(repeating.acknowledgedDate)
        XCTAssertNil(repeating.storedTriggerInterval)
        XCTAssertFalse(repeating.requiresNotificationRequest)
    }

    func testAlertEntryRoundTripKeepsEveryField() throws {
        let issued = Date(timeIntervalSince1970: 1_800_000_000)
        let alert = Alert(
            identifier: Alert.Identifier(managerIdentifier: "Omnipod-Dash", alertIdentifier: "suspendEnded"),
            foregroundContent: Alert.Content(
                title: "Resume",
                body: "Insulin is suspended",
                acknowledgeActionButtonLabel: "Got it"
            ),
            backgroundContent: Alert.Content(title: "Suspended", body: "Resume insulin", acknowledgeActionButtonLabel: "OK"),
            trigger: .repeating(repeatInterval: 900),
            interruptionLevel: .critical,
            sound: .vibrate
        )
        var entry = AlertEntry(from: alert, issuedDate: issued)
        entry.firedDate = issued.addingTimeInterval(900)
        entry.acknowledgedDate = issued.addingTimeInterval(950)
        entry.retractedDate = issued.addingTimeInterval(1000)
        entry.notificationScheduled = true
        entry.notificationErrorMessage = "denied"
        entry.errorMessage = "pod unreachable"

        let data = try JSONCoding.encoder.encode([entry])
        let decoded = try XCTUnwrap(JSONCoding.decoder.decode([AlertEntry].self, from: data).first)

        XCTAssertEqual(decoded.syncIdentifier, entry.syncIdentifier)
        XCTAssertEqual(decoded.storageIdentifier, entry.storageIdentifier)
        XCTAssertEqual(decoded.identity, entry.identity)
        XCTAssertEqual(decoded.issuedDate, entry.issuedDate)
        XCTAssertEqual(decoded.scheduledDate, entry.scheduledDate)
        XCTAssertEqual(decoded.firedDate, entry.firedDate)
        XCTAssertEqual(decoded.acknowledgedDate, entry.acknowledgedDate)
        XCTAssertEqual(decoded.retractedDate, entry.retractedDate)
        XCTAssertEqual(decoded.triggerType, 2)
        XCTAssertEqual(decoded.storedTriggerInterval, 900)
        XCTAssertEqual(decoded.interruptionLevel, .critical)
        XCTAssertEqual(decoded.contentTitle, "Resume")
        XCTAssertEqual(decoded.contentBody, "Insulin is suspended")
        XCTAssertEqual(decoded.acknowledgeButtonLabel, "Got it")
        XCTAssertEqual(decoded.backgroundContentTitle, "Suspended")
        XCTAssertEqual(decoded.backgroundContentBody, "Resume insulin")
        XCTAssertNil(decoded.soundName)
        XCTAssertEqual(decoded.soundIsVibrate, true)
        XCTAssertEqual(decoded.notificationScheduled, true)
        XCTAssertEqual(decoded.notificationErrorMessage, "denied")
        XCTAssertEqual(decoded.errorMessage, "pod unreachable")
    }

    /// `AlertEntry` as it was before device alerts were reworked - what a build without them decodes
    /// the alert file with.
    private struct OldAlertEntry: Codable {
        let alertIdentifier: String
        var acknowledgedDate: Date?
        var primitiveInterruptionLevel: Decimal?
        let issuedDate: Date
        let managerIdentifier: String
        let triggerType: Int16
        var triggerInterval: Decimal?
        let contentTitle: String?
        let contentBody: String?
        var errorMessage: String?
    }

    /// Switching back to a build without the rework: its decoder must still read a file this one wrote.
    func testOldDecoderReadsNewAlertFile() throws {
        let issued = Date(timeIntervalSince1970: 1_800_000_000)
        func alert(_ identifier: String, _ trigger: Alert.Trigger, foreground: Bool) -> Alert {
            Alert(
                identifier: Alert.Identifier(managerIdentifier: "Omnipod-Dash", alertIdentifier: identifier),
                foregroundContent: foreground ?
                    Alert.Content(title: "Title", body: "Body", acknowledgeActionButtonLabel: "OK") : nil,
                backgroundContent: Alert.Content(title: "t", body: "b", acknowledgeActionButtonLabel: "OK"),
                trigger: trigger,
                sound: .sound(name: "beep")
            )
        }
        var acknowledged = AlertEntry(from: alert("a", .immediate, foreground: true), issuedDate: issued)
        acknowledged.acknowledgedDate = issued.addingTimeInterval(5)
        acknowledged.errorMessage = "failed"
        var retracted = AlertEntry(from: alert("b", .repeating(repeatInterval: 900), foreground: false), issuedDate: issued)
        retracted.retractedDate = issued.addingTimeInterval(10)
        let pending = AlertEntry(from: alert("c", .delayed(interval: 600), foreground: true), issuedDate: issued)

        let data = try JSONCoding.encoder.encode([acknowledged, retracted, pending])
        let old = try JSONCoding.decoder.decode([OldAlertEntry].self, from: data)

        XCTAssertEqual(old.map(\.alertIdentifier), ["a", "b", "c"])
        XCTAssertEqual(old.map(\.managerIdentifier), ["Omnipod-Dash", "Omnipod-Dash", "Omnipod-Dash"])
        XCTAssertEqual(old.map(\.triggerType), [0, 2, 1])
        XCTAssertEqual(old.map(\.issuedDate), [issued, issued, issued])
        XCTAssertEqual(old[0].acknowledgedDate, issued.addingTimeInterval(5))
        XCTAssertEqual(old[0].errorMessage, "failed")
        XCTAssertEqual(old[0].contentBody, "Body")
        XCTAssertNil(old[1].contentBody)
        XCTAssertEqual(old[1].triggerInterval, 900)
        XCTAssertNil(old[2].acknowledgedDate)
    }

    // MARK: - BaseAlertHistoryStorage

    /// `FileStorage` in memory, so the storage tests never touch the host app's documents. Only what
    /// `BaseAlertHistoryStorage` uses is implemented; values go through the real coders.
    private final class InMemoryFileStorage: FileStorage {
        var files: [String: Data] = [:]

        func save<Value: JSON>(_ value: Value, as name: String) {
            files[name] = try? JSONCoding.encoder.encode(value)
        }

        func retrieve<Value: JSON>(_ name: String, as type: Value.Type) -> Value? {
            files[name].flatMap { try? JSONCoding.decoder.decode(type, from: $0) }
        }

        func retrieveRaw(_ name: String) -> RawJSON? { files[name].flatMap { String(data: $0, encoding: .utf8) } }
        func retrieveRawAsync(_ name: String) async -> RawJSON? { retrieveRaw(name) }
        func append<Value: JSON>(_: Value, to _: String) { XCTFail("unused") }
        func append<Value: JSON>(_: [Value], to _: String) { XCTFail("unused") }
        func append<Value: JSON, T: Equatable>(_: Value, to _: String, uniqBy _: KeyPath<Value, T>) { XCTFail("unused") }
        func append<Value: JSON, T: Equatable>(_: [Value], to _: String, uniqBy _: KeyPath<Value, T>) { XCTFail("unused") }
        func append<Value: JSON, T: Equatable>(_: [Value], to _: String, uniqByProj _: (Value) -> T) { XCTFail("unused") }
        func remove(_ name: String) { files[name] = nil }
        func rename(_: String, to _: String) { XCTFail("unused") }
        func transaction(_ exec: (FileStorage) -> Void) { exec(self) }
        func retrieveFile<Value: JSON>(_ name: String, as type: Value.Type) -> Value? { retrieve(name, as: type) }
        func urlFor(file _: String) -> URL? { nil }
    }

    private func makeAlertStorage() -> (BaseAlertHistoryStorage, InMemoryFileStorage) {
        let files = InMemoryFileStorage()
        let container = Container()
        container.register(FileStorage.self) { _ in files }
        return (BaseAlertHistoryStorage(resolver: container), files)
    }

    private func storedAlerts(_ files: InMemoryFileStorage) -> [AlertEntry] {
        files.retrieve(OpenAPS.Monitor.alertHistory, as: [AlertEntry].self) ?? []
    }

    private func alertEntry(
        _ alertIdentifier: String = "lowReservoir",
        manager: String = "Omnipod-Dash",
        trigger: Alert.Trigger = .immediate,
        body: String = "Body",
        issued: Date = Date()
    ) -> AlertEntry {
        AlertEntry(
            from: Alert(
                identifier: Alert.Identifier(managerIdentifier: manager, alertIdentifier: alertIdentifier),
                foregroundContent: Alert.Content(title: "Title", body: body, acknowledgeActionButtonLabel: "OK"),
                backgroundContent: Alert.Content(title: "Title", body: body, acknowledgeActionButtonLabel: "OK"),
                trigger: trigger
            ),
            issuedDate: issued
        )
    }

    func testAlertStorageIssueDueAcknowledge() async {
        let (storage, files) = makeAlertStorage()
        var badge: [Bool] = []
        let subscription = storage.alertNotAck.sink { badge.append($0) }
        defer { subscription.cancel() }

        let pending = alertEntry(trigger: .delayed(interval: 600))
        await storage.storeIssuedAlert(pending)

        // Not due yet: nothing to show, nothing to acknowledge, but a notification to keep scheduled.
        XCTAssertFalse(storage.hasUnacknowledgedAlerts())
        let outstandingBefore = await storage.outstandingAlerts()
        XCTAssertTrue(outstandingBefore.isEmpty)
        let needingNotification = await storage.alertsRequiringNotification()
        XCTAssertEqual(needingNotification.map(\.storageIdentifier), [pending.storageIdentifier])
        XCTAssertEqual(badge.last, false)

        await storage.recordNotificationScheduling(recordIdentifier: pending.storageIdentifier, error: nil)
        XCTAssertEqual(storedAlerts(files).first?.notificationScheduled, true)

        // Acknowledging a record that has not fired does nothing.
        await storage.ackAlerts(recordIdentifiers: [pending.storageIdentifier], error: nil)
        XCTAssertNil(storedAlerts(files).first?.acknowledgedDate)

        let dueDate = Date()
        let due = await storage.markAlertDue(recordIdentifier: pending.storageIdentifier, at: dueDate)
        XCTAssertEqual(due?.storageIdentifier, pending.storageIdentifier)
        XCTAssertNotNil(due?.firedDate)
        XCTAssertTrue(storage.hasUnacknowledgedAlerts())
        XCTAssertEqual(badge.last, true)
        let outstandingDue = await storage.outstandingAlerts()
        XCTAssertEqual(outstandingDue.map(\.storageIdentifier), [pending.storageIdentifier])
        let needingNotificationDue = await storage.alertsRequiringNotification()
        XCTAssertTrue(needingNotificationDue.isEmpty)

        // Already fired: the record comes back, its first `firedDate` untouched.
        let again = await storage.markAlertDue(recordIdentifier: pending.storageIdentifier, at: dueDate.addingTimeInterval(60))
        XCTAssertEqual(again?.storageIdentifier, pending.storageIdentifier)
        XCTAssertEqual(again?.firedDate, storedAlerts(files).first?.firedDate)
        // (compared loosely: a date read back from the file can differ by a millisecond)
        XCTAssertEqual(again?.firedDate?.timeIntervalSince(dueDate) ?? .infinity, 0, accuracy: 0.01)
        let unknown = await storage.markAlertDue(recordIdentifier: "nope", at: dueDate)
        XCTAssertNil(unknown)

        await storage.ackAlerts(recordIdentifiers: [pending.storageIdentifier], error: "pod unreachable")
        XCTAssertFalse(storage.hasUnacknowledgedAlerts())
        XCTAssertEqual(badge.last, false)
        let stored = storedAlerts(files)
        XCTAssertEqual(stored.count, 1)
        XCTAssertNotNil(stored.first?.acknowledgedDate)
        // A device that could not be told: acknowledged all the same, the error kept as history.
        XCTAssertEqual(stored.first?.errorMessage, "pod unreachable")
        let outstandingAfter = await storage.outstandingAlerts()
        XCTAssertTrue(outstandingAfter.isEmpty)
    }

    func testAlertStorageRetract() async {
        let (storage, files) = makeAlertStorage()

        // Retracted before it ever showed: dropped, not history.
        let pending = alertEntry("expiry", trigger: .delayed(interval: 600))
        await storage.storeIssuedAlert(pending)
        await storage.retractAlert(managerIdentifier: "Omnipod-Dash", alertIdentifier: "expiry", at: Date())
        XCTAssertTrue(storedAlerts(files).isEmpty)

        // Fired, and issued twice before one retraction: both records are stamped and kept.
        let first = alertEntry(body: "20 U left", issued: Date().addingTimeInterval(-120))
        let second = alertEntry(body: "10 U left", issued: Date().addingTimeInterval(-60))
        let other = alertEntry("occlusion")
        await storage.storeIssuedAlert(first)
        await storage.storeIssuedAlert(second)
        await storage.storeIssuedAlert(other)
        XCTAssertEqual(storedAlerts(files).count, 3)

        let retractedAt = Date()
        await storage.retractAlert(managerIdentifier: "Omnipod-Dash", alertIdentifier: "lowReservoir", at: retractedAt)
        let stored = storedAlerts(files)
        XCTAssertEqual(stored.count, 3)
        for record in stored where record.alertIdentifier == "lowReservoir" {
            XCTAssertNotNil(record.retractedDate)
            XCTAssertFalse(record.isPresentable)
        }
        let outstanding = await storage.outstandingAlerts()
        XCTAssertEqual(outstanding.map(\.storageIdentifier), [other.storageIdentifier])
        // A retracted record is not brought up again.
        let due = await storage.markAlertDue(recordIdentifier: first.storageIdentifier, at: Date())
        XCTAssertNil(due)
        XCTAssertTrue(storage.hasUnacknowledgedAlerts())
    }

    func testAlertStorageAcknowledgementIsRecordScoped() async {
        let (storage, files) = makeAlertStorage()
        let seen = alertEntry(body: "20 U left", issued: Date().addingTimeInterval(-60))
        let reissued = alertEntry(body: "10 U left")
        await storage.storeIssuedAlert(seen)
        await storage.storeIssuedAlert(reissued)

        await storage.ackAlerts(recordIdentifiers: [seen.storageIdentifier], error: nil)

        let stored = storedAlerts(files)
        XCTAssertNotNil(stored.first { $0.storageIdentifier == seen.storageIdentifier }?.acknowledgedDate)
        XCTAssertNil(stored.first { $0.storageIdentifier == reissued.storageIdentifier }?.acknowledgedDate)
        XCTAssertTrue(storage.hasUnacknowledgedAlerts())
        let outstanding = await storage.outstandingAlerts()
        XCTAssertEqual(outstanding.map(\.storageIdentifier), [reissued.storageIdentifier])
    }

    func testAlertStorageReissueReplacesPendingAndRepeating() async {
        let (storage, files) = makeAlertStorage()

        // A pending record is superseded by the next issue of the same alert.
        let pending = alertEntry("expiry", trigger: .delayed(interval: 600), issued: Date().addingTimeInterval(-10))
        let replacement = alertEntry("expiry", trigger: .delayed(interval: 900))
        await storage.storeIssuedAlert(pending)
        await storage.storeIssuedAlert(replacement)
        XCTAssertEqual(storedAlerts(files).map(\.storageIdentifier), [replacement.storageIdentifier])

        // A fired repeating one is retracted by its re-issue, and stays as history.
        let repeating = alertEntry(
            "suspended",
            trigger: .repeating(repeatInterval: 900),
            issued: Date().addingTimeInterval(-1000)
        )
        await storage.storeIssuedAlert(repeating)
        _ = await storage.markAlertDue(recordIdentifier: repeating.storageIdentifier, at: Date().addingTimeInterval(-100))
        await storage.ackAlerts(recordIdentifiers: [repeating.storageIdentifier], error: nil)
        // Acknowledged, but a repeating alert runs until it is retracted.
        let stillRunning = await storage.alertsRequiringNotification()
        XCTAssertTrue(stillRunning.contains { $0.storageIdentifier == repeating.storageIdentifier })
        let outstandingRepeating = await storage.outstandingAlerts()
        XCTAssertTrue(outstandingRepeating.contains { $0.storageIdentifier == repeating.storageIdentifier })
        XCTAssertFalse(storage.hasUnacknowledgedAlerts())

        let reissue = alertEntry("suspended", trigger: .repeating(repeatInterval: 900))
        await storage.storeIssuedAlert(reissue)
        let stored = storedAlerts(files)
        XCTAssertNotNil(stored.first { $0.storageIdentifier == repeating.storageIdentifier }?.retractedDate)
        XCTAssertNil(stored.first { $0.storageIdentifier == reissue.storageIdentifier }?.retractedDate)
    }

    func testAlertStorageRetractAllForManager() async {
        let (storage, files) = makeAlertStorage()
        let fired = alertEntry("occlusion")
        let pending = alertEntry("expiry", trigger: .delayed(interval: 600))
        let otherDevice = alertEntry("sensorExpired", manager: "G7")
        await storage.storeIssuedAlert(fired)
        await storage.storeIssuedAlert(pending)
        await storage.storeIssuedAlert(otherDevice)

        let identities = await storage.retractAllAlerts(managerIdentifier: "Omnipod-Dash", at: Date())
        XCTAssertEqual(Set(identities), [fired.identity, pending.identity])

        let stored = storedAlerts(files)
        // The pending one never showed and is gone; the fired one is stamped; the other device is untouched.
        XCTAssertEqual(Set(stored.map(\.storageIdentifier)), [fired.storageIdentifier, otherDevice.storageIdentifier])
        XCTAssertNotNil(stored.first { $0.storageIdentifier == fired.storageIdentifier }?.retractedDate)
        XCTAssertNil(stored.first { $0.storageIdentifier == otherDevice.storageIdentifier }?.retractedDate)

        let nothingLeft = await storage.retractAllAlerts(managerIdentifier: "Omnipod-Dash", at: Date())
        XCTAssertTrue(nothingLeft.isEmpty)
        let outstanding = await storage.outstandingAlerts()
        XCTAssertEqual(outstanding.map(\.storageIdentifier), [otherDevice.storageIdentifier])
    }

    func testAlertStorageAcknowledgesLegacyRecord() async throws {
        let (storage, files) = makeAlertStorage()
        let issued = Formatter.iso8601withFractionalSeconds.string(from: Date().addingTimeInterval(-3600))
        files.files[OpenAPS.Monitor.alertHistory] = Data("""
        [
          {
            "alertIdentifier" : "podExpiring",
            "issuedDate" : "\(issued)",
            "managerIdentifier" : "Omnipod-Dash",
            "triggerType" : 0,
            "contentTitle" : "Pod Expiring",
            "contentBody" : "Change the pod soon"
          }
        ]
        """.utf8)

        XCTAssertTrue(storage.hasUnacknowledgedAlerts())
        let outstanding = await storage.outstandingAlerts()
        let legacy = try XCTUnwrap(outstanding.first)
        XCTAssertNil(legacy.syncIdentifier)
        let pendingNotifications = await storage.alertsRequiringNotification()
        XCTAssertTrue(pendingNotifications.isEmpty)

        await storage.ackAlerts(recordIdentifiers: [legacy.storageIdentifier], error: nil)

        XCTAssertFalse(storage.hasUnacknowledgedAlerts())
        let stored = storedAlerts(files)
        XCTAssertEqual(stored.count, 1)
        XCTAssertNotNil(stored.first?.acknowledgedDate)
        XCTAssertEqual(stored.first?.alertIdentifier, "podExpiring")
    }

    func testAlertStorageRetention() async {
        let (storage, files) = makeAlertStorage()
        let longAgo = Date().addingTimeInterval(-100 * 24 * 3600)
        let recently = Date().addingTimeInterval(-80 * 24 * 3600)

        let expired = alertEntry("old", issued: longAgo)
        let kept = alertEntry("recent", issued: recently)
        // Never fired, so it is kept however old it is: it may still have to show.
        let stalePending = alertEntry("pending", trigger: .delayed(interval: 600), issued: longAgo)
        // Pending as well, until it fires - with a date that is itself past retention.
        let repeating = alertEntry("repeating", trigger: .repeating(repeatInterval: 900), issued: longAgo)

        files.save([expired, kept, stalePending, repeating], as: OpenAPS.Monitor.alertHistory)
        // Reads do not show what is past retention...
        let outstanding = await storage.outstandingAlerts()
        XCTAssertEqual(outstanding.map(\.alertIdentifier), ["recent"])
        // ...and the next write trims it from the file.
        await storage.retractAlert(managerIdentifier: "Omnipod-Dash", alertIdentifier: "recent", at: Date())
        XCTAssertEqual(Set(storedAlerts(files).map(\.alertIdentifier)), ["recent", "pending", "repeating"])

        _ = await storage.markAlertDue(recordIdentifier: repeating.storageIdentifier, at: longAgo.addingTimeInterval(900))
        XCTAssertEqual(Set(storedAlerts(files).map(\.alertIdentifier)), ["recent", "pending"])
    }

    func testAlertEntryTriggers() {
        let issued = Date(timeIntervalSince1970: 1_800_000_000)
        func entry(_ trigger: Alert.Trigger) -> AlertEntry {
            AlertEntry(
                from: Alert(
                    identifier: Alert.Identifier(managerIdentifier: "m", alertIdentifier: "a"),
                    foregroundContent: nil,
                    backgroundContent: Alert.Content(title: "t", body: "b", acknowledgeActionButtonLabel: "OK"),
                    trigger: trigger
                ),
                issuedDate: issued
            )
        }

        let immediate = entry(.immediate)
        XCTAssertEqual(immediate.firedDate, issued)
        XCTAssertTrue(immediate.isPresentable)
        XCTAssertFalse(immediate.isPending)
        XCTAssertFalse(immediate.requiresNotificationRequest)
        XCTAssertFalse(immediate.hasForegroundContent)

        let delayed = entry(.delayed(interval: 600))
        XCTAssertEqual(delayed.scheduledDate, issued.addingTimeInterval(600))
        XCTAssertNil(delayed.firedDate)
        XCTAssertTrue(delayed.isPending)
        XCTAssertFalse(delayed.isPresentable)
        XCTAssertTrue(delayed.requiresNotificationRequest)

        // An elapsed delay is an immediate alert.
        XCTAssertEqual(entry(.delayed(interval: 0)).firedDate, issued)

        // Repeats are clamped to the minimum period, and keep their request after the first fire.
        var repeating = entry(.repeating(repeatInterval: 5))
        XCTAssertEqual(repeating.storedTriggerInterval, AlertEntry.minimumRepeatInterval)
        XCTAssertEqual(repeating.scheduledDate, issued.addingTimeInterval(AlertEntry.minimumRepeatInterval))
        XCTAssertTrue(repeating.isPending)
        repeating.firedDate = repeating.scheduledDate
        repeating.acknowledgedDate = repeating.scheduledDate
        XCTAssertTrue(repeating.requiresNotificationRequest)
        repeating.retractedDate = Date()
        XCTAssertFalse(repeating.requiresNotificationRequest)
        XCTAssertFalse(repeating.isPresentable)
    }
}
