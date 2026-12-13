import Combine
@testable import FreeAPS
import HealthKit
import LoopKit
import LoopKitUI
import SwiftUI
import Swinject
import XCTest

// MARK: - Delegate seam: order, raw state, dose ids

final class DeviceDataManagerTests: XCTestCase {
    private var environment: DeviceTestEnvironment!

    override func setUp() async throws {
        environment = try await DeviceTestEnvironment()
    }

    override func tearDown() async throws {
        environment.cleanUp()
        environment = nil
    }

    /// Awaited calls and the synchronous status call, sent as a pump manager sends them from its delegate chain.
    func testDelegateCallsArriveInTheOrderSent() async throws {
        let env = environment!
        let pump = FakePumpManager(log: env.log)
        let delegate = await env.setPump(pump)
        env.appCoordinator.deliveryUncertain
            .sink { [log = env.log] in log.mutate { $0.append("status") } }
            .store(in: &env.cancellables)
        env.log.value = []

        var random = SeededRandom(seed: 7)
        var expected: [String] = []
        for index in 0 ..< 120 {
            switch random.next() % 3 {
            case 0:
                await delegate.pumpManagerDidUpdateState(pump)
                expected.append("state")
            case 1:
                delegate.pumpManager(
                    pump,
                    didUpdate: FakePumpManager.status(uncertain: true),
                    oldStatus: FakePumpManager.status(uncertain: false)
                )
                expected.append("status")
            default:
                try await delegate.pumpManager(
                    pump,
                    hasNewPumpEvents: [pumpEvent("\(index)")],
                    lastReconciliation: nil,
                    replacePendingEvents: false
                )
                expected.append("events-\(index)")
            }
        }
        await env.manager.drain()

        XCTAssertGreaterThan(expected.filter { $0 == "status" }.count, 10)
        XCTAssertEqual(env.log.value, expected)
    }

    func testTheSavedStateIsTheOneReadDuringTheCall() async throws {
        let env = environment!
        let pump = FakePumpManager()
        let delegate = await env.setPump(pump)

        for _ in 0 ..< 5 {
            let readsBefore = pump.rawStateReads
            await delegate.pumpManagerDidUpdateState(pump)
            let readsAfter = pump.rawStateReads
            XCTAssertGreaterThan(readsAfter, readsBefore)

            let saved = try XCTUnwrap(env.savedState(DeviceTestEnvironment.pumpStateKey))
            XCTAssertEqual(saved["managerIdentifier"] as? String, pump.pluginIdentifier)
            XCTAssertEqual((saved["state"] as? [String: Any])?["reads"] as? Int, readsAfter)
        }
    }

    func testEachDoseCommandSendsAFreshDoseId() async throws {
        let env = environment!
        let pump = FakePumpManager()
        _ = await env.setPump(pump)

        _ = try await env.manager.enactBolus(units: 1, automatic: false, concentration: 1)
        _ = try await env.manager.enactBolus(units: 1, automatic: false, concentration: 1)
        _ = try await env.manager.enactBolus(units: 0.5, automatic: true, concentration: 1)
        try await env.manager.enactTempBasal(unitsPerHour: 1, for: .minutes(30), concentration: 1)
        try await env.manager.enactTempBasal(unitsPerHour: 1, for: .minutes(30), concentration: 1)

        let bolusIds = pump.bolusDoseIds
        let tempBasalIds = pump.tempBasalDoseIds
        XCTAssertEqual(bolusIds.count, 3)
        XCTAssertEqual(tempBasalIds.count, 2)
        XCTAssertEqual(Set(bolusIds + tempBasalIds).count, 5)
    }
}

// MARK: - Heartbeat

final class DeviceDataManagerHeartbeatTests: XCTestCase {
    private var environment: DeviceTestEnvironment!
    private var gate: Gate?

    override func setUp() async throws {
        environment = try await DeviceTestEnvironment()
    }

    override func tearDown() async throws {
        gate?.open()
        environment.cleanUp()
        environment = nil
    }

    private let prompt: Duration = .milliseconds(500)

    func testHeartbeatReturnsWhileTheCGMFetchNeverCompletes() async throws {
        let env = environment!
        let cgm = FakeCGMManager(fetchResult: nil)
        _ = await env.setCGM(cgm)
        let pump = FakePumpManager()
        let delegate = await env.setPump(pump)

        for _ in 0 ..< 3 {
            let started = ContinuousClock.now
            await delegate.pumpManagerBLEHeartbeatDidFire(pump)
            XCTAssertLessThan(ContinuousClock.now - started, prompt)
        }
        XCTAssertEqual(cgm.fetches, 3)
    }

    /// The reading goes on towards the loop (glucose store, pump sync, loop recommendation): blocked at the store.
    func testHeartbeatReturnsWhileTheWayToTheLoopIsBlocked() async throws {
        let env = environment!
        let gate = Gate()
        self.gate = gate
        env.glucose.latestDateGate = gate
        let cgm = FakeCGMManager(fetchResult: .newData([glucoseSample()]))
        _ = await env.setCGM(cgm)
        let pump = FakePumpManager()
        let delegate = await env.setPump(pump)

        let started = ContinuousClock.now
        await delegate.pumpManagerBLEHeartbeatDidFire(pump)
        XCTAssertLessThan(ContinuousClock.now - started, prompt)
        await fulfillment(of: [gate.entered], timeout: 5)

        for _ in 0 ..< 3 {
            let started = ContinuousClock.now
            await delegate.pumpManagerBLEHeartbeatDidFire(pump)
            XCTAssertLessThan(ContinuousClock.now - started, prompt)
        }
        XCTAssertEqual(cgm.fetches, 4)
    }
}

// MARK: - Late calls after removal

final class DeviceDataManagerRemovalTests: XCTestCase {
    private var environment: DeviceTestEnvironment!

    override func setUp() async throws {
        environment = try await DeviceTestEnvironment()
    }

    override func tearDown() async throws {
        environment.cleanUp()
        environment = nil
    }

    func testLateCallsFromARemovedPump() async throws {
        let env = environment!
        let pump = FakePumpManager()
        let delegate = await env.setPump(pump)
        await delegate.pumpManagerDidUpdateState(pump)
        XCTAssertNotNil(try env.savedState(DeviceTestEnvironment.pumpStateKey))

        // as a pump manager deletes itself: its delegate captured, then the deletion
        await pump.delete()
        XCTAssertNil(pump.pumpManagerDelegate)
        XCTAssertNil(try env.savedState(DeviceTestEnvironment.pumpStateKey))
        XCTAssertNil(env.manager.currentPumpStatus())

        let statusSends = env.countSends(of: env.appCoordinator.pumpStatus)
        let uncertainSends = env.countSends(of: env.appCoordinator.deliveryUncertain)

        await delegate.pumpManagerDidUpdateState(pump)
        XCTAssertNil(try env.savedState(DeviceTestEnvironment.pumpStateKey), "a late state saves nothing")
        XCTAssertNil(pump.pumpManagerDelegate, "the pump is not adopted again")
        XCTAssertNil(env.manager.currentPumpStatus())
        XCTAssertNil(env.appCoordinator.pumpInfo.value)

        let eventDate = Date().addingTimeInterval(-60)
        try await delegate.pumpManager(
            pump,
            hasNewPumpEvents: [pumpEvent("late", date: eventDate)],
            lastReconciliation: nil,
            replacePendingEvents: false
        )
        XCTAssertEqual(env.pumpHistory.storedTitles, [["late"]], "the insulin was delivered: its events are stored")
        XCTAssertNil(env.defaults.object(forKey: DeviceTestEnvironment.lastEventDateKey))
        let filterStart = await delegate.startDateToFilterNewPumpEvents(for: pump)
        XCTAssertLessThan(filterStart, eventDate.addingTimeInterval(-TimeInterval.hours(1)))

        delegate.pumpManager(
            pump,
            didUpdate: FakePumpManager.status(uncertain: true),
            oldStatus: FakePumpManager.status(uncertain: false)
        )
        _ = try await delegate.pumpManager(pump, didReadReservoirValue: 42, at: Date())
        await env.manager.drain()

        XCTAssertEqual(statusSends.value, 0, "a late status is ignored")
        XCTAssertEqual(uncertainSends.value, 0)
        XCTAssertNil(env.defaults.object(forKey: DeviceTestEnvironment.lastKnownReservoirKey))
        XCTAssertNil(try env.savedState(DeviceTestEnvironment.pumpStateKey))
    }

    func testLateStateFromAReplacedPumpLeavesTheNewOne() async throws {
        let env = environment!
        let old = FakePumpManager(identifier: "OldPump")
        let oldDelegate = await env.setPump(old)
        await old.delete()

        let new = FakePumpManager(identifier: "NewPump")
        let newDelegate = await env.setPump(new)
        await newDelegate.pumpManagerDidUpdateState(new)
        let newEventDate = Date().addingTimeInterval(-120)
        try await newDelegate.pumpManager(
            new,
            hasNewPumpEvents: [pumpEvent("new", date: newEventDate)],
            lastReconciliation: nil,
            replacePendingEvents: false
        )

        await oldDelegate.pumpManagerDidUpdateState(old)
        try await oldDelegate.pumpManager(
            old,
            hasNewPumpEvents: [pumpEvent("old", date: Date())],
            lastReconciliation: nil,
            replacePendingEvents: false
        )

        let saved = try XCTUnwrap(env.savedState(DeviceTestEnvironment.pumpStateKey))
        XCTAssertEqual(saved["managerIdentifier"] as? String, "NewPump")
        XCTAssertNil(old.pumpManagerDelegate)
        XCTAssertEqual(env.appCoordinator.pumpInfo.value?.identifier, "NewPump")
        XCTAssertEqual(env.pumpHistory.storedTitles, [["new"], ["old"]])
        let storedDate = try XCTUnwrap(env.defaults.object(forKey: DeviceTestEnvironment.lastEventDateKey) as? Date)
        XCTAssertEqual(storedDate.timeIntervalSince1970, newEventDate.timeIntervalSince1970, accuracy: 0.001)
    }

    func testLateCallsFromARemovedCGM() async throws {
        let env = environment!
        let cgm = FakeCGMManager(fetchResult: .noData)
        let delegate = await env.setCGM(cgm)
        await delegate.cgmManagerDidUpdateState(cgm)
        XCTAssertNotNil(try env.savedState(DeviceTestEnvironment.cgmStateKey))

        await cgm.delete()
        XCTAssertNil(cgm.cgmManagerDelegate)
        XCTAssertNil(try env.savedState(DeviceTestEnvironment.cgmStateKey))
        XCTAssertNil(env.appCoordinator.cgmInfo.value)

        let infoSends = env.countSends(of: env.appCoordinator.cgmInfo)
        let statusSends = env.countSends(of: env.appCoordinator.cgmStatus)

        await delegate.cgmManagerDidUpdateState(cgm)
        delegate.cgmManager(cgm, didUpdate: CGMManagerStatus(hasValidSensorSession: false, device: nil))
        await delegate.cgmManager(cgm, hasNew: .newData([glucoseSample()]))
        await env.manager.drain()
        // the reading path continues in a task: give it time to show up if it were not dropped
        try await Task.sleep(for: .milliseconds(300))

        XCTAssertNil(try env.savedState(DeviceTestEnvironment.cgmStateKey), "a late state saves nothing")
        XCTAssertNil(cgm.cgmManagerDelegate, "the CGM is not adopted again")
        XCTAssertNil(env.appCoordinator.cgmInfo.value)
        XCTAssertEqual(infoSends.value, 0)
        XCTAssertEqual(statusSends.value, 0, "a late status is ignored")
        XCTAssertEqual(env.glucose.latestDateCalls, 0, "a late reading is ignored")
    }
}

// MARK: - Pump events

final class DeviceDataManagerPumpEventsTests: XCTestCase {
    private var environment: DeviceTestEnvironment!
    private var gate: Gate?

    override func setUp() async throws {
        environment = try await DeviceTestEnvironment()
    }

    override func tearDown() async throws {
        gate?.open()
        environment.cleanUp()
        environment = nil
    }

    func testTheCallReturnsOnlyAfterTheStoreFinished() async throws {
        let env = environment!
        let gate = Gate()
        self.gate = gate
        env.pumpHistory.gate = gate
        let pump = FakePumpManager()
        let delegate = await env.setPump(pump)

        let returned = Locked(false)
        let call = Task {
            try await delegate.pumpManager(
                pump,
                hasNewPumpEvents: [pumpEvent("gated")],
                lastReconciliation: nil,
                replacePendingEvents: false
            )
            returned.value = true
        }
        await fulfillment(of: [gate.entered], timeout: 5)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(returned.value)
        XCTAssertNil(env.defaults.object(forKey: DeviceTestEnvironment.lastEventDateKey), "not before the store finished")

        gate.open()
        try await call.value
        XCTAssertTrue(returned.value)
        XCTAssertEqual(env.pumpHistory.storedTitles, [["gated"]])
    }

    func testAStoreErrorIsThrownToThePumpManager() async throws {
        let env = environment!
        env.pumpHistory.error = FakeError.storeFailed
        let pump = FakePumpManager()
        let delegate = await env.setPump(pump)

        do {
            try await delegate.pumpManager(
                pump,
                hasNewPumpEvents: [pumpEvent("fails")],
                lastReconciliation: nil,
                replacePendingEvents: false
            )
            XCTFail("the store error must reach the pump manager")
        } catch {
            XCTAssertEqual(error as? FakeError, .storeFailed)
        }
        XCTAssertTrue(env.pumpHistory.storedTitles.isEmpty)
    }

    func testTheLastEventDateMovesOnlyAfterASuccessfulStore() async throws {
        let env = environment!
        let pump = FakePumpManager()
        let delegate = await env.setPump(pump)

        let first = Date().addingTimeInterval(-TimeInterval.minutes(10))
        try await delegate.pumpManager(
            pump,
            hasNewPumpEvents: [pumpEvent("a", date: first.addingTimeInterval(-60)), pumpEvent("b", date: first)],
            lastReconciliation: nil,
            replacePendingEvents: false
        )
        let expectedStart = first.addingTimeInterval(-TimeInterval.minutes(35))
        var filterStart = await delegate.startDateToFilterNewPumpEvents(for: pump)
        XCTAssertEqual(filterStart.timeIntervalSince1970, expectedStart.timeIntervalSince1970, accuracy: 0.001)

        env.pumpHistory.error = FakeError.storeFailed
        _ = try? await delegate.pumpManager(
            pump,
            hasNewPumpEvents: [pumpEvent("c", date: Date())],
            lastReconciliation: nil,
            replacePendingEvents: false
        )
        filterStart = await delegate.startDateToFilterNewPumpEvents(for: pump)
        XCTAssertEqual(filterStart.timeIntervalSince1970, expectedStart.timeIntervalSince1970, accuracy: 0.001)
        let storedDate = try XCTUnwrap(env.defaults.object(forKey: DeviceTestEnvironment.lastEventDateKey) as? Date)
        XCTAssertEqual(storedDate.timeIntervalSince1970, first.timeIntervalSince1970, accuracy: 0.001)
    }

    func testAFailedStoreRecordsOnePumpErrorEvent() async throws {
        let env = environment!
        env.pumpHistory.error = FakeError.storeFailed
        let pump = FakePumpManager()
        let delegate = await env.setPump(pump)

        let error = await storeError(delegate, pump, "fails")
        XCTAssertEqual(error as? FakeError, .storeFailed, "the error is still thrown")
        try await waitForLoopEvents(1)
        try await Task.sleep(for: .milliseconds(300))
        let events = env.loopEvents.events
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.type, .pumpError)
        XCTAssertTrue(events.first?.message?.hasPrefix("Pump history could not be saved: ") == true)
    }

    func testAFailureStreakRecordsOneEvent() async throws {
        let env = environment!
        env.pumpHistory.error = FakeError.storeFailed
        let pump = FakePumpManager()
        let delegate = await env.setPump(pump)

        _ = await storeError(delegate, pump, "first")
        try await waitForLoopEvents(1)
        let error = await storeError(delegate, pump, "second")
        XCTAssertEqual(error as? FakeError, .storeFailed)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(env.loopEvents.events.count, 1, "a following failure records none")
    }

    func testAFailureAfterASuccessRecordsAgain() async throws {
        let env = environment!
        env.pumpHistory.error = FakeError.storeFailed
        let pump = FakePumpManager()
        let delegate = await env.setPump(pump)

        _ = await storeError(delegate, pump, "first")
        try await waitForLoopEvents(1)
        env.pumpHistory.error = nil
        let success = await storeError(delegate, pump, "stored")
        XCTAssertNil(success)
        env.pumpHistory.error = FakeError.storeFailed
        _ = await storeError(delegate, pump, "again")
        try await waitForLoopEvents(2)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(env.loopEvents.events.map(\.type), [.pumpError, .pumpError])
    }

    func testASuccessfulStoreRecordsNoEvent() async throws {
        let env = environment!
        let pump = FakePumpManager()
        let delegate = await env.setPump(pump)

        let error = await storeError(delegate, pump, "stored")
        XCTAssertNil(error)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(env.loopEvents.events.isEmpty)
    }

    func testARemovedPumpsFailureStreakRecordsOneEvent() async throws {
        let env = environment!
        env.pumpHistory.error = FakeError.storeFailed
        let pump = FakePumpManager()
        let delegate = await env.setPump(pump)
        await pump.delete()

        _ = await storeError(delegate, pump, "first")
        try await waitForLoopEvents(1)
        _ = await storeError(delegate, pump, "second")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(env.loopEvents.events.map(\.type), [.pumpError])
    }

    /// The error the store call threw, nil on success.
    private func storeError(_ delegate: PumpManagerDelegate, _ pump: FakePumpManager, _ title: String) async -> Error? {
        do {
            try await delegate.pumpManager(
                pump,
                hasNewPumpEvents: [pumpEvent(title)],
                lastReconciliation: nil,
                replacePendingEvents: false
            )
            return nil
        } catch {
            return error
        }
    }

    /// Loop events are stored in a task of their own: waits until `count` have arrived.
    private func waitForLoopEvents(_ count: Int) async throws {
        for _ in 0 ..< 100 where environment.loopEvents.events.count < count {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(environment.loopEvents.events.count, count)
    }
}

// MARK: - Pump history write failure

final class PumpHistoryWriteFailureTests: XCTestCase {
    private let files = PrefixedFileStorage()
    private var blocked: URL?
    private var environment: DeviceTestEnvironment?

    override func tearDown() async throws {
        environment?.cleanUp()
        environment = nil
        unblock()
        await files.remove(OpenAPS.Monitor.pumpHistory)
    }

    /// A directory with a file in it where the pump history goes: no write can replace it.
    private func blockThePumpHistoryWrite() async throws {
        let fileURL = await files.urlFor(file: OpenAPS.Monitor.pumpHistory)
        let url = try XCTUnwrap(fileURL)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data("blocks the write".utf8).write(to: url.appendingPathComponent("inside"))
        blocked = url
    }

    private func unblock() {
        if let blocked {
            try? FileManager.default.removeItem(at: blocked)
        }
        blocked = nil
    }

    func testOnlyTheThrowingModifyReportsAFailedWrite() async throws {
        try await blockThePumpHistoryWrite()
        let event = PumpHistoryEvent(id: "a", type: .pumpAlarm, timestamp: Date(), note: "a")

        let kept = await files.modify(file: OpenAPS.Monitor.pumpHistory, as: PumpHistoryEvent.self) { _ in [event] }
        XCTAssertEqual(kept.map(\.id), ["a"], "modify still drops a failed write")

        do {
            _ = try await files.modifyOrThrow(file: OpenAPS.Monitor.pumpHistory, as: PumpHistoryEvent.self) { _ in [event] }
            XCTFail("the failed write must throw")
        } catch {}
    }

    func testAFailedPumpHistoryWriteThrowsAndPublishesNothing() async throws {
        let appCoordinator = AppCoordinator()
        let storage = BasePumpHistoryStorage(storage: files, appCoordinator: appCoordinator)
        try await blockThePumpHistoryWrite()

        do {
            try await storage.storePumpEvents([pumpEvent("blocked")], replacePendingEvents: false)
            XCTFail("the failed write must throw")
        } catch {}
        XCTAssertTrue(appCoordinator.pumpHistory.value.isEmpty)

        unblock()
        try await storage.storePumpEvents([pumpEvent("again")], replacePendingEvents: false)
        XCTAssertEqual(appCoordinator.pumpHistory.value.map(\.type), [.pumpAlarm])
        let stored = await files.retrieve(OpenAPS.Monitor.pumpHistory, as: [PumpHistoryEvent].self)
        XCTAssertEqual(stored?.map(\.note), ["again"])
    }

    func testAFailedPumpHistoryWriteReachesThePumpManager() async throws {
        let appCoordinator = AppCoordinator()
        let env = try await DeviceTestEnvironment(
            appCoordinator: appCoordinator,
            pumpHistoryStorage: BasePumpHistoryStorage(storage: files, appCoordinator: appCoordinator)
        )
        environment = env
        let pump = FakePumpManager()
        let delegate = await env.setPump(pump)
        try await blockThePumpHistoryWrite()

        let eventDate = Date().addingTimeInterval(-60)
        do {
            try await delegate.pumpManager(
                pump,
                hasNewPumpEvents: [pumpEvent("dose", date: eventDate)],
                lastReconciliation: nil,
                replacePendingEvents: false
            )
            XCTFail("the pump manager must learn the events were not stored")
        } catch {}
        XCTAssertNil(env.defaults.object(forKey: DeviceTestEnvironment.lastEventDateKey))

        // offered again once the write can succeed
        unblock()
        try await delegate.pumpManager(
            pump,
            hasNewPumpEvents: [pumpEvent("dose", date: eventDate)],
            lastReconciliation: nil,
            replacePendingEvents: false
        )
        XCTAssertEqual(appCoordinator.pumpHistory.value.map(\.note), ["dose"])
        let storedDate = try XCTUnwrap(env.defaults.object(forKey: DeviceTestEnvironment.lastEventDateKey) as? Date)
        XCTAssertEqual(storedDate.timeIntervalSince1970, eventDate.timeIntervalSince1970, accuracy: 0.001)
    }
}

// MARK: - Inoperable pump

final class PumpInoperableTests: XCTestCase {
    private var environment: DeviceTestEnvironment!

    override func setUp() async throws {
        environment = try await DeviceTestEnvironment()
    }

    override func tearDown() async throws {
        environment.cleanUp()
        environment = nil
    }

    private func currentStatus(_ change: (inout FakePumpManager.State) -> Void) async throws -> PumpDisplayStatus {
        let pump = FakePumpManager()
        pump.state.mutate(change)
        _ = await environment.setPump(pump)
        return try XCTUnwrap(environment.manager.currentPumpStatus())
    }

    func testAnInoperablePumpTakesNoCommand() async throws {
        let status = try await currentStatus {
            $0.basalDeliveryState = .pumpInoperable
            $0.inoperableDescription = "Occlusion"
        }
        XCTAssertTrue(status.isInoperable)
        XCTAssertEqual(status.inoperableDescription, "Occlusion")
        XCTAssertFalse(status.isSuspended)

        // the one check before a loop's temp basal and bolus, a manual bolus and a temp basal
        let error = try XCTUnwrap(BaseAPSManager.statusError(status))
        XCTAssertTrue(error.localizedDescription.contains("Pump inoperable: Occlusion"), error.localizedDescription)
    }

    func testAnInoperablePumpWithoutADescription() async throws {
        let status = try await currentStatus { $0.basalDeliveryState = .pumpInoperable }
        let error = try XCTUnwrap(BaseAPSManager.statusError(status))
        XCTAssertTrue(error.localizedDescription.hasSuffix("Pump inoperable"), error.localizedDescription)
    }

    func testSignalLossIsDisplayOnly() async throws {
        let status = try await currentStatus { $0.inSignalLoss = true }
        XCTAssertFalse(status.isInoperable)
        XCTAssertNil(BaseAPSManager.statusError(status))
    }

    func testTheOtherChecksAreUnchanged() async throws {
        let normal = try await currentStatus { _ in }
        XCTAssertNil(BaseAPSManager.statusError(normal))
        XCTAssertEqual(BaseAPSManager.statusError(nil)?.localizedDescription, "Error: Invalid Pump State: Pump not set")
        let suspended = try await currentStatus { $0.basalDeliveryState = .suspended(Date()) }
        XCTAssertEqual(BaseAPSManager.statusError(suspended)?.localizedDescription, "Error: Invalid Pump State: Pump suspended")
    }
}

// MARK: - Raw-state backup

final class RawStateBackupTests: XCTestCase {
    private var directory: URL!
    private var suiteName: String!
    private var environments: [DeviceTestEnvironment] = []

    override func setUpWithError() throws {
        suiteName = "RawStateBackupTests-\(UUID().uuidString)"
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        environments.first?.cleanUp()
        environments = []
    }

    /// A launch of the app on this line, with its files and defaults
    private func launch() async throws -> DeviceTestEnvironment {
        let env = try await DeviceTestEnvironment(directory: directory, suiteName: suiteName)
        environments.append(env)
        return env
    }

    private func url(_ name: String) -> URL { directory.appendingPathComponent(name) }

    private func contents(_ name: String) -> Data? { try? Data(contentsOf: url(name)) }

    private func writeOldState(_ key: String) throws -> Data {
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["managerIdentifier": "Old" + key, "state": ["line": "previous"]],
            format: .binary,
            options: 0
        )
        try data.write(to: url(key + ".plist"))
        return data
    }

    func testEachRawStateFileIsBackedUpOnceBeforeTheFirstWrite() async throws {
        let oldPump = try writeOldState("PumpManagerState")
        let oldCGM = try writeOldState("CGMManagerState")

        let env = try await launch()
        XCTAssertEqual(contents("PumpManagerState.before-loopkit-dev.plist"), oldPump)
        XCTAssertEqual(contents("CGMManagerState.before-loopkit-dev.plist"), oldCGM)

        // the first writes on this line leave the backups alone
        _ = await env.setPump(FakePumpManager())
        _ = await env.setCGM(FakeCGMManager(fetchResult: .noData))
        XCTAssertNotEqual(contents("PumpManagerState.plist"), oldPump)
        XCTAssertNotEqual(contents("CGMManagerState.plist"), oldCGM)
        XCTAssertEqual(contents("PumpManagerState.before-loopkit-dev.plist"), oldPump)
        XCTAssertEqual(contents("CGMManagerState.before-loopkit-dev.plist"), oldCGM)

        // a later launch copies nothing: not over a backup, nor in place of a removed one
        try FileManager.default.removeItem(at: url("CGMManagerState.before-loopkit-dev.plist"))
        _ = try await launch()
        XCTAssertEqual(contents("PumpManagerState.before-loopkit-dev.plist"), oldPump)
        XCTAssertNil(contents("CGMManagerState.before-loopkit-dev.plist"))
    }

    func testNoRawStateNoBackup() async throws {
        let env = try await launch()
        _ = await env.setPump(FakePumpManager())
        XCTAssertNotNil(contents("PumpManagerState.plist"))

        // the next launch finds this line's file: it is not the previous line's
        _ = try await launch()
        XCTAssertNil(contents("PumpManagerState.before-loopkit-dev.plist"))
        XCTAssertNil(contents("CGMManagerState.before-loopkit-dev.plist"))
    }
}

// MARK: - Environment

extension BaseDeviceDataManager {
    /// Returns after everything queued on the manager before it has run.
    func drain() {}
}

/// A device data manager with fakes around it, its raw-state files in a directory of its own and its defaults in a
/// suite of its own: nothing of the host app's is touched.
private final class DeviceTestEnvironment {
    static let pumpStateKey = "PumpManagerState"
    static let cgmStateKey = "CGMManagerState"
    static let lastEventDateKey = "BaseDeviceDataManager.lastEventDate"
    static let lastKnownReservoirKey = "BaseDeviceDataManager.lastKnownReservoir"

    let directory: URL
    let suiteName: String
    let defaults: UserDefaults
    let log: Locked<[String]>
    let appCoordinator: AppCoordinator
    let pumpHistory: FakePumpHistoryStorage
    let glucose: FakeGlucoseStorage
    let loopEvents: FakeLoopEventsStorage
    let manager: BaseDeviceDataManager
    var cancellables = Set<AnyCancellable>()

    @MainActor init(
        directory: URL? = nil,
        suiteName: String? = nil,
        appCoordinator: AppCoordinator = AppCoordinator(),
        pumpHistoryStorage: PumpHistoryStorage? = nil
    ) throws {
        let suiteName = suiteName ?? "DeviceDataManagerTests-\(UUID().uuidString)"
        let directory = directory ?? FileManager.default.temporaryDirectory
            .appendingPathComponent(suiteName, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let log = Locked<[String]>([])
        let pumpHistory = FakePumpHistoryStorage(log: log)
        let glucose = FakeGlucoseStorage()
        let loopEvents = FakeLoopEventsStorage()
        let container = Container()
        container.register(GlucoseStorage.self) { _ in glucose }

        self.directory = directory
        self.suiteName = suiteName
        self.defaults = defaults
        self.log = log
        self.appCoordinator = appCoordinator
        self.pumpHistory = pumpHistory
        self.glucose = glucose
        self.loopEvents = loopEvents
        manager = BaseDeviceDataManager(
            pumpHistoryStorage: pumpHistoryStorage ?? pumpHistory,
            deviceAlertManager: FakeDeviceAlertManager(),
            storage: BaseFileStorage(),
            glucoseStorage: glucose,
            settingsManager: FakeSettingsManager(),
            bloodGlucoseManager: BloodGlucoseManager(resolver: container),
            bluetoothProvider: BaseBluetoothStateManager(),
            calibrationService: FakeCalibrationService(),
            router: FakeRouter(),
            appCoordinator: appCoordinator,
            loopEventsStorage: loopEvents,
            stateDirectory: directory,
            defaults: defaults
        )
    }

    func cleanUp() {
        cancellables.removeAll()
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: directory)
    }

    /// Sets the pump as its setup screen does. Returns the delegate the pump got.
    func setPump(_ pump: FakePumpManager) async -> PumpManagerDelegate {
        manager.pumpManagerOnboarding(didCreatePumpManager: pump)
        await manager.drain()
        return pump.pumpManagerDelegate!
    }

    /// Sets the CGM as its setup screen does. Returns the delegate the CGM got.
    func setCGM(_ cgm: FakeCGMManager) async -> CGMManagerDelegate {
        manager.cgmManagerOnboarding(didCreateCGMManager: cgm)
        await manager.drain()
        return cgm.cgmManagerDelegate!
    }

    func savedState(_ key: String) throws -> [String: Any]? {
        let url = directory.appendingPathComponent(key + ".plist")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any]
    }

    /// Values sent from now on, not counting a current value's replay.
    func countSends<Output>(of subject: CurrentValueSubject<Output, Never>) -> Locked<Int> {
        let count = Locked(0)
        subject.dropFirst().sink { _ in count.mutate { $0 += 1 } }.store(in: &cancellables)
        return count
    }

    func countSends<Output>(of subject: PassthroughSubject<Output, Never>) -> Locked<Int> {
        let count = Locked(0)
        subject.sink { _ in count.mutate { $0 += 1 } }.store(in: &cancellables)
        return count
    }
}

private enum FakeError: Error, Equatable {
    case storeFailed
}

private func pumpEvent(_ title: String, date: Date = Date()) -> NewPumpEvent {
    NewPumpEvent(date: date, dose: nil, raw: Data(title.utf8), title: title, type: .alarm)
}

private func glucoseSample() -> NewGlucoseSample {
    NewGlucoseSample(
        date: Date(),
        quantity: LoopQuantity(unit: .milligramsPerDeciliter, doubleValue: 120),
        condition: nil,
        trend: nil,
        trendRate: nil,
        isDisplayOnly: false,
        wasUserEntered: false,
        syncIdentifier: UUID().uuidString
    )
}

/// Deterministic, so a failure repeats.
private struct SeededRandom {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state >> 33
    }
}

/// Holds whoever waits on it until it is opened.
private final class Gate: @unchecked Sendable {
    let entered: XCTestExpectation = {
        let expectation = XCTestExpectation(description: "gate entered")
        expectation.assertForOverFulfill = false
        return expectation
    }()

    private let lock = NSLock()
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        entered.fulfill()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if isOpen {
                lock.unlock()
                continuation.resume()
            } else {
                waiters.append(continuation)
                lock.unlock()
            }
        }
    }

    func open() {
        lock.lock()
        isOpen = true
        let waiting = waiters
        waiters = []
        lock.unlock()
        waiting.forEach { $0.resume() }
    }
}

// MARK: - Fake devices

private final class FakePumpManager: PumpManagerUI {
    static let onboardingMaximumBasalScheduleEntryCount = 24
    static let onboardingSupportedBasalRates: [Double] = (0 ... 600).map { Double($0) / 20 }
    static let onboardingSupportedBolusVolumes: [Double] = (1 ... 600).map { Double($0) / 20 }
    static let onboardingSupportedMaximumBolusVolumes: [Double] = onboardingSupportedBolusVolumes
    static var onboardingImage: UIImage? { nil }

    static func status(
        basalDeliveryState: PumpManagerStatus.BasalDeliveryState? = .active(Date()),
        uncertain: Bool = false
    ) -> PumpManagerStatus {
        PumpManagerStatus(
            timeZone: .current,
            device: HKDevice(
                name: "Test",
                manufacturer: nil,
                model: nil,
                hardwareVersion: nil,
                firmwareVersion: nil,
                softwareVersion: nil,
                localIdentifier: nil,
                udiDeviceIdentifier: nil
            ),
            pumpBatteryChargeRemaining: nil,
            basalDeliveryState: basalDeliveryState,
            bolusState: .noBolus,
            insulinType: nil,
            deliveryIsUncertain: uncertain
        )
    }

    struct State {
        var basalDeliveryState: PumpManagerStatus.BasalDeliveryState? = .active(Date())
        var inSignalLoss = false
        var inoperableDescription: String?
        var rawStateReads = 0
        var bolusDoseIds: [UUID] = []
        var tempBasalDoseIds: [UUID] = []
    }

    let pluginIdentifier: String
    let localizedTitle = "Test Pump"
    let isOnboarded = true
    let state = Locked(State())
    private let log: Locked<[String]>?
    private let delegate = Locked<PumpManagerDelegate?>(nil)

    init(identifier: String = "TestPump", log: Locked<[String]>? = nil) {
        pluginIdentifier = identifier
        self.log = log
    }

    init?(rawState _: RawStateValue) {
        pluginIdentifier = "TestPump"
        log = nil
    }

    var rawStateReads: Int { state.value.rawStateReads }
    var bolusDoseIds: [UUID] { state.value.bolusDoseIds }
    var tempBasalDoseIds: [UUID] { state.value.tempBasalDoseIds }

    /// A new value on every read
    var rawState: RawStateValue {
        let reads = state.mutate { $0.rawStateReads += 1 }.rawStateReads
        log?.mutate { $0.append("state") }
        return ["reads": reads]
    }

    var inSignalLoss: Bool { state.value.inSignalLoss }
    var isInoperable: Bool { state.value.basalDeliveryState == .pumpInoperable }
    var localizedInoperableDescription: String? { state.value.inoperableDescription }
    var debugDescription: String { "FakePumpManager(\(pluginIdentifier))" }

    func acknowledgeAlert(alertIdentifier _: LoopKit.Alert.AlertIdentifier) async throws {}
    func getSoundBaseURL() -> URL? { nil }
    func getSounds() -> [LoopKit.Alert.Sound] { [] }

    var supportedBasalRates: [Double] { Self.onboardingSupportedBasalRates }
    var supportedBolusVolumes: [Double] { Self.onboardingSupportedBolusVolumes }
    var supportedMaximumBolusVolumes: [Double] { Self.onboardingSupportedMaximumBolusVolumes }
    let maximumBasalScheduleEntryCount = 24
    let minimumBasalScheduleEntryDuration: TimeInterval = .minutes(30)

    var pumpManagerDelegate: PumpManagerDelegate? {
        get { delegate.value }
        set { delegate.value = newValue }
    }

    let pumpRecordsBasalProfileStartEvents = false
    let pumpReservoirCapacity: Double = 200
    var lastSync: Date? { nil }

    var status: PumpManagerStatus {
        Self.status(basalDeliveryState: state.value.basalDeliveryState)
    }

    func addStatusObserver(_: PumpManagerStatusObserver, queue _: DispatchQueue) {}
    func removeStatusObserver(_: PumpManagerStatusObserver) {}
    func ensureCurrentPumpData(completion: ((Date?) -> Void)?) { completion?(nil) }
    func setMustProvideBLEHeartbeat(_: Bool) {}
    func createBolusProgressReporter(reportingOn _: DispatchQueue) -> DoseProgressReporter? { nil }
    func estimatedDuration(toBolus units: Double) -> TimeInterval { units * 40 }

    func enactBolus(
        doseId: UUID,
        units _: Double,
        activationType _: BolusActivationType,
        completion: @escaping (PumpManagerError?) -> Void
    ) {
        state.mutate { $0.bolusDoseIds.append(doseId) }
        completion(nil)
    }

    func cancelBolus(completion: @escaping (PumpManagerResult<DoseEntry?>) -> Void) {
        completion(.success(nil))
    }

    func enactTempBasal(
        doseId: UUID,
        unitsPerHour _: Double,
        for _: TimeInterval,
        completion: @escaping (PumpManagerError?) -> Void
    ) {
        state.mutate { $0.tempBasalDoseIds.append(doseId) }
        completion(nil)
    }

    func suspendDelivery(completion: @escaping (Error?) -> Void) { completion(nil) }
    func resumeDelivery(completion: @escaping (Error?) -> Void) { completion(nil) }

    func syncBasalRateSchedule(
        items _: [RepeatingScheduleValue<Double>],
        completion: @escaping (Result<BasalRateSchedule, Error>) -> Void
    ) {
        completion(.failure(FakeError.storeFailed))
    }

    func syncDeliveryLimits(
        limits deliveryLimits: DeliveryLimits,
        completion: @escaping (Result<DeliveryLimits, Error>) -> Void
    ) {
        completion(.success(deliveryLimits))
    }

    static func setupViewController(
        initialSettings _: PumpManagerSetupSettings,
        bluetoothProvider _: BluetoothProvider,
        colorPalette _: LoopUIColorPalette,
        allowDebugFeatures _: Bool,
        prefersToSkipUserInteraction _: Bool,
        allowedInsulinTypes _: [InsulinType]
    ) -> SetupUIResult<PumpManagerViewController, PumpManagerUI> {
        fatalError("not used by the tests")
    }

    func settingsViewController(
        bluetoothProvider _: BluetoothProvider,
        colorPalette _: LoopUIColorPalette,
        allowDebugFeatures _: Bool,
        allowedInsulinTypes _: [InsulinType]
    ) -> PumpManagerViewController {
        fatalError("not used by the tests")
    }

    func deliveryUncertaintyRecoveryViewController(
        colorPalette _: LoopUIColorPalette,
        allowDebugFeatures _: Bool
    ) -> (UIViewController & CompletionNotifying) {
        fatalError("not used by the tests")
    }

    func hudProvider(
        bluetoothProvider _: BluetoothProvider,
        colorPalette _: LoopUIColorPalette,
        allowedInsulinTypes _: [InsulinType]
    ) -> HUDProvider? {
        nil
    }

    static func createHUDView(rawValue _: HUDProvider.HUDViewRawState) -> BaseHUDView? { nil }

    var smallImage: UIImage? { nil }
    var pumpStatusHighlight: PumpStatusHighlight? { nil }
    var pumpLifecycleProgress: DeviceLifecycleProgress? { nil }
    var pumpStatusBadge: DeviceStatusBadge? { nil }
}

private final class FakeCGMManager: CGMManagerUI {
    static var onboardingImage: UIImage? { nil }

    let pluginIdentifier = "TestCGM"
    let localizedTitle = "Test CGM"
    let isOnboarded = true
    let inSignalLoss = false
    let isInoperable = false
    let providesBLEHeartbeat = false
    let managedDataInterval: TimeInterval? = nil
    let shouldSyncToRemoteService = false
    var glucoseDisplay: GlucoseDisplayable? { nil }
    var cgmManagerStatus: CGMManagerStatus { CGMManagerStatus(hasValidSensorSession: true, device: nil) }
    var debugDescription: String { "FakeCGMManager" }

    /// nil: a fetch never completes
    private let fetchResult: CGMReadingResult?
    private let fetchCount = Locked(0)
    private let pendingFetches = Locked<[(CGMReadingResult) -> Void]>([])
    private let rawStateReads = Locked(0)
    private let delegate = Locked<CGMManagerDelegate?>(nil)

    init(fetchResult: CGMReadingResult?) {
        self.fetchResult = fetchResult
    }

    init?(rawState _: RawStateValue) {
        fetchResult = .noData
    }

    var fetches: Int { fetchCount.value }

    var rawState: RawStateValue {
        ["reads": rawStateReads.mutate { $0 += 1 }]
    }

    var cgmManagerDelegate: CGMManagerDelegate? {
        get { delegate.value }
        set { delegate.value = newValue }
    }

    func fetchNewDataIfNeeded(_ completion: @escaping (CGMReadingResult) -> Void) {
        fetchCount.mutate { $0 += 1 }
        guard let fetchResult else {
            pendingFetches.mutate { $0.append(completion) }
            return
        }
        completion(fetchResult)
    }

    func acknowledgeAlert(alertIdentifier _: LoopKit.Alert.AlertIdentifier) async throws {}
    func getSoundBaseURL() -> URL? { nil }
    func getSounds() -> [LoopKit.Alert.Sound] { [] }

    static func setupViewController(
        bluetoothProvider _: BluetoothProvider,
        displayGlucosePreference _: DisplayGlucosePreference,
        colorPalette _: LoopUIColorPalette,
        allowDebugFeatures _: Bool,
        prefersToSkipUserInteraction _: Bool
    ) -> SetupUIResult<CGMManagerViewController, CGMManagerUI> {
        fatalError("not used by the tests")
    }

    func settingsViewController(
        bluetoothProvider _: BluetoothProvider,
        displayGlucosePreference _: DisplayGlucosePreference,
        colorPalette _: LoopUIColorPalette,
        allowDebugFeatures _: Bool
    ) -> CGMManagerViewController {
        fatalError("not used by the tests")
    }

    var smallImage: UIImage? { nil }
    var cgmStatusHighlight: DeviceStatusHighlight? { nil }
    var cgmLifecycleProgress: DeviceLifecycleProgress? { nil }
    var cgmStatusBadge: DeviceStatusBadge? { nil }
}

// MARK: - Fake services

private final class FakePumpHistoryStorage: PumpHistoryStorage, @unchecked Sendable {
    private struct State {
        var gate: Gate?
        var error: Error?
        var stored: [[String]] = []
    }

    private let state = Locked(State())
    private let log: Locked<[String]>

    init(log: Locked<[String]>) {
        self.log = log
    }

    var gate: Gate? {
        get { state.value.gate }
        set { state.mutate { $0.gate = newValue } }
    }

    var error: Error? {
        get { state.value.error }
        set { state.mutate { $0.error = newValue } }
    }

    /// Titles of the events of each successful store, in order
    var storedTitles: [[String]] { state.value.stored }

    func storePumpEvents(_ events: [NewPumpEvent], replacePendingEvents _: Bool) async throws {
        let titles = events.map(\.title)
        log.mutate { $0.append("events-" + titles.joined(separator: ",")) }
        if let gate { await gate.wait() }
        if let error { throw error }
        state.mutate { $0.stored.append(titles) }
    }

    func storeEvents(_: [PumpHistoryEvent]) async {}
    func deleteInsulin(at _: Date) async {}
    func saveRawJSON(_: RawJSON) async throws {}
}

private final class FakeGlucoseStorage: GlucoseStorage, @unchecked Sendable {
    private struct State {
        var gate: Gate?
        var latestDateCalls = 0
    }

    private let state = Locked(State())

    var latestDateGate: Gate? {
        get { state.value.gate }
        set { state.mutate { $0.gate = newValue } }
    }

    var latestDateCalls: Int { state.value.latestDateCalls }

    func storeGlucose(_: [BloodGlucose]) async -> [BloodGlucose]? { nil }
    func removeGlucose(ids _: [String]) async {}

    func latestDate() async -> Date? {
        let gate = state.mutate { $0.latestDateCalls += 1 }.gate
        if let gate { await gate.wait() }
        return nil
    }

    func saveRawJSON(_: RawJSON) async throws {}

    func recalibrateCurrentSession(
        with _: @escaping @Sendable(Double) -> Double,
        beforeRewrite _: (@Sendable() async -> Void)?
    ) async -> RecalibrationOutcome {
        .noSensorSession
    }
}

private final class FakeDeviceAlertManager: DeviceAlertManager, @unchecked Sendable {
    func issueAlert(_: LoopKit.Alert) {}
    func retractAlert(identifier _: LoopKit.Alert.Identifier) {}
    func retractAllAlerts(managerIdentifier _: String) {}
    func notificationWillPresent(recordIdentifier _: String) {}
    func notificationWasOpened(recordIdentifier _: String) {}
    func alertWasAcknowledged(
        _: AlertIdentity,
        recordIdentifiers _: [String],
        recordIdentifier _: String?,
        failure _: String?
    ) async {}
    func alertCardDismissed(_: AlertIdentity) {}
    func outstandingAlerts() async -> [AlertEntry] { [] }
}

private final class FakeSettingsManager: SettingsManager, @unchecked Sendable {
    var settings: FreeAPSSettings { get async { FreeAPSSettings() } }
    var preferences: Preferences { get async { Preferences() } }
    var pumpSettings: PumpSettings { get async { PumpSettings.defaultValue } }

    func updateInsulinCurve(_: InsulinType?) async {}
    func updateSettings(_: FreeAPSSettings) async {}
    func updateSettings(_ update: @Sendable(FreeAPSSettings) -> FreeAPSSettings) async -> FreeAPSSettings {
        update(FreeAPSSettings())
    }

    func updatePumpSettings(_: PumpSettings) async {}
    func updatePreferences(_: Preferences) async {}
    func saveRawSettings(_: RawJSON) async throws {}
    func saveRawPreferences(_: RawJSON) async throws {}
    func saveRawPumpSettings(_: RawJSON) async throws {}
}

private final class FakeCalibrationService: CalibrationService, @unchecked Sendable {
    let slope: Double = 1
    let intercept: Double = 0
    let fit = CalibrationFit()
    let calibrations: [Calibration] = []

    func addCalibration(_: Calibration) {}
    func removeCalibration(_: Calibration) {}
    func removeAllCalibrations() {}
    func removeLast() {}
    func calibrate(value: Double) -> Double { value }
}

private final class FakeLoopEventsStorage: LoopEventsStorage, @unchecked Sendable {
    private let stored = Locked<[LoopEvent]>([])

    var events: [LoopEvent] { stored.value }

    func storeEvent(_ event: LoopEvent) async {
        stored.mutate { $0.append(event) }
    }

    func recordCrash(_: LoopEvent) async {}
    func removeEvent(id _: String) async {}
}

@MainActor private final class FakeRouter: Router {
    let mainModalScreen = CurrentValueSubject<Screen?, Never>(nil)
    let mainSecondaryModalView = CurrentValueSubject<AnyView?, Never>(nil)

    func view(for _: Screen) -> AnyView { AnyView(EmptyView()) }
}

/// BaseFileStorage under per-instance file names in the app's documents: the app's own files are never touched.
private struct PrefixedFileStorage: FileStorage {
    let base = BaseFileStorage()
    let prefix = "test-devicedata-\(UUID().uuidString)-"

    func file(_ name: String) -> String {
        prefix + name.replacingOccurrences(of: "/", with: "-")
    }

    func save<Value: Encodable & Sendable>(_ value: Value, as name: String) async {
        await base.save(value, as: file(name))
    }

    func save<Value: Decodable & Sendable>(raw: RawJSON, as name: String, decodingInto type: Value.Type) async throws {
        try await base.save(raw: raw, as: file(name), decodingInto: type)
    }

    func retrieve<Value: Decodable & Sendable>(_ name: String, as type: Value.Type) async -> Value? {
        await base.retrieve(file(name), as: type)
    }

    func retrieveRaw(_ name: String) async -> String? {
        await base.retrieveRaw(file(name))
    }

    func append<Value: JSON>(_ newValue: Value, to name: String) async -> [Value]? {
        await base.append(newValue, to: file(name))
    }

    func append<Value: JSON>(_ newValues: [Value], to name: String) async -> [Value]? {
        await base.append(newValues, to: file(name))
    }

    func append<Value: JSON, T: Equatable & Sendable>(
        _ newValue: Value,
        to name: String,
        uniqBy keyPath: KeyPath<Value, T> & Sendable
    ) async -> [Value]? {
        await base.append(newValue, to: file(name), uniqBy: keyPath)
    }

    func append<Value: JSON, T: Equatable & Sendable>(
        _ newValues: [Value],
        to name: String,
        uniqBy keyPath: KeyPath<Value, T> & Sendable
    ) async -> [Value]? {
        await base.append(newValues, to: file(name), uniqBy: keyPath)
    }

    func append<Value: JSON, T: Equatable & Sendable>(
        _ newValues: [Value],
        to name: String,
        uniqByProj proj: @Sendable(Value) -> T
    ) async -> [Value]? {
        await base.append(newValues, to: file(name), uniqByProj: proj)
    }

    func appendAndModify<Value: JSON, T: Equatable & Sendable>(
        _ newValues: [Value],
        to name: String,
        uniqBy keyPath: KeyPath<Value, T> & Sendable,
        _ modify: @Sendable([Value]) -> [Value]
    ) async -> [Value] {
        await base.appendAndModify(newValues, to: file(name), uniqBy: keyPath, modify)
    }

    func modify<Value: JSON>(file name: String, as type: Value.Type, _ modify: @Sendable([Value]) -> [Value]) async -> [Value] {
        await base.modify(file: file(name), as: type, modify)
    }

    func modifyOrThrow<Value: JSON>(
        file name: String,
        as type: Value.Type,
        _ modify: @Sendable([Value]) -> [Value]
    ) async throws -> [Value] {
        try await base.modifyOrThrow(file: file(name), as: type, modify)
    }

    func delete<Value: JSON>(
        file name: String,
        as type: Value.Type,
        where shouldDelete: @Sendable(Value) -> Bool
    ) async -> (kept: [Value], deleted: [Value]?) {
        await base.delete(file: file(name), as: type, where: shouldDelete)
    }

    func maybeModify<Value: JSON>(
        file name: String,
        as type: Value.Type,
        _ modify: @Sendable([Value]) -> [Value]?
    ) async -> (Bool, [Value]) {
        await base.maybeModify(file: file(name), as: type, modify)
    }

    func maybeModifyWithData<Value: JSON, Data: Sendable>(
        file name: String,
        as type: Value.Type,
        _ modify: @Sendable([Value]) -> ([Value], data: Data)?
    ) async -> (Bool, [Value], data: Data?) {
        await base.maybeModifyWithData(file: file(name), as: type, modify)
    }

    func remove(_ name: String) async {
        await base.remove(file(name))
    }

    func rename(_ name: String, to newName: String) async {
        await base.rename(file(name), to: file(newName))
    }

    func urlFor(file name: String) async -> URL? {
        await base.urlFor(file: file(name))
    }
}
