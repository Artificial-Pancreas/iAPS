import Foundation
import LoopKit
import SwiftDate
import Swinject

extension NewPumpEvent: @retroactive @unchecked Sendable {}

protocol PumpHistoryStorage: Sendable {
    // from pump manager
    func storePumpEvents(_ events: [NewPumpEvent], replacePendingEvents: Bool) async throws

    // from UI
    func storeEvents(_ events: [PumpHistoryEvent]) async

    func deleteInsulin(at date: Date) async

    /// - Parameter loaded: the file as the editor loaded it: the events missing from `raw` are explicit deletions
    func saveRawJSON(_ raw: RawJSON, editing loaded: RawJSON) async throws
}

actor BasePumpHistoryStorage: PumpHistoryStorage, LifetimeOwner, AppService {
    private let storage: FileStorage
    private let appCoordinator: AppCoordinator

    private let serializer = TaskSerializer()

    let lifetime = Lifetime()

    private let coreDataStorage = CoreDataStorage()

    init(
        storage: FileStorage,
        appCoordinator: AppCoordinator
    ) {
        self.storage = storage
        self.appCoordinator = appCoordinator
    }

    // this is called on app start
    func start() async {
        await resetCache()
    }

    func saveRawJSON(_ raw: RawJSON, editing loaded: RawJSON) async throws {
        try await serializer.run {
            try await storage.save(raw: raw, as: OpenAPS.Monitor.pumpHistory, decodingInto: [PumpHistoryEvent].self)
            let after = await resetCache()
            // the edit's removals are explicit deletions (the pump event store deletes those rows, final or not):
            // against what the editor loaded, not the file now. An event stored while it was open isn't in the edit
            // either (the save drops it from the file), but it wasn't deleted by the user. Sent after the publish, as
            // deleteInsulin does.
            let before = (try? JSONCoding.decoder.decode([PumpHistoryEvent].self, from: Data(loaded.utf8))) ?? []
            let removed = Self.removed(from: before, keeping: after)
            if removed.isNotEmpty {
                self.appCoordinator.sendPumpHistoryDeleted(removed)
            }
        }
    }

    /// The events of `before` whose identity is not in `after`.
    static func removed(from before: [PumpHistoryEvent], keeping after: [PumpHistoryEvent]) -> [PumpHistoryEvent] {
        let kept = Set(after.map(\.identity))
        return before.filter { !kept.contains($0.identity) }
    }

    @discardableResult private func resetCache() async -> [PumpHistoryEvent] {
        // newest -> oldest
        let history = await storage.retrieve(OpenAPS.Monitor.pumpHistory, as: [PumpHistoryEvent].self) ?? []
        appCoordinator.setPumpHistory(history)
        return history
    }

    private var concentration: (concentration: Double, increment: Double) {
        get async {
            await coreDataStorage.insulinConcentration()
        }
    }

    /// store events received from the pump manager. A failed write throws: the pump manager keeps the events and
    /// offers them again.
    func storePumpEvents(_ events: [NewPumpEvent], replacePendingEvents: Bool) async throws {
        // ensure no race conditions
        try await serializer.run {
            guard !events.isEmpty else { return }

            let insulinConcentration = await concentration
            let eventsToStore = events.flatMap { event -> [PumpHistoryEvent] in
                let id = event.raw.md5String
                switch event.type {
                case .bolus:
                    guard let dose = event.dose else { return [] }
                    let amount = dose.unitsInDeliverableIncrementsAdjustedForConcentration(insulinConcentration.concentration)
                    let minutes = dose.endDate.timeIntervalSince(dose.startDate) / 60

                    // mutable/updated bolus records will get updated (not re-appended) by the `uniqBy: \.identity` in the doStoreEvents
                    return [PumpHistoryEvent(
                        id: id,
                        type: .bolus,
                        timestamp: event.date,
                        isMutable: dose.isMutable,
                        amount: amount,
                        duration: Decimal(minutes).rounded(to: 1),
                        durationMin: nil,
                        rate: nil,
                        temp: nil,
                        carbInput: nil,
                        isSMB: dose.automatic,
                        isExternal: dose.manuallyEntered || dose.wasProgrammedByPumpUI
                    )]
                case .tempBasal:
                    guard let dose = event.dose else { return [] }
                    let rate = dose.unitsPerHourAdjustedForConcentration(insulinConcentration.concentration)

                    let minutes = dose.endDate.timeIntervalSince(dose.startDate) / 60
                    let deliveredUnits = dose.deliveredUnitsAdjustedForConcentration(insulinConcentration.concentration)
                    let date = event.date

                    // deliveredUnits != nil -> TBR finished, we'll update it in the storage
                    // in that case, durationMin will be the actual duration the TBR was running for and the existing TBR will be updated in the pump history

                    return [
                        PumpHistoryEvent(
                            id: id,
                            type: .tempBasalDuration,
                            timestamp: date,
                            isMutable: dose.isMutable,
                            amount: nil,
                            duration: nil,
                            // adding 0.1 minutes to avoid tiny gaps between TBRs due to rounding
                            durationMin: Decimal(minutes + 0.1).rounded(to: 1),
                            rate: nil,
                            temp: nil,
                            carbInput: nil
                        ),
                        PumpHistoryEvent(
                            id: "_" + id,
                            type: .tempBasal,
                            timestamp: date,
                            isMutable: dose.isMutable,
                            amount: nil,
                            duration: nil,
                            durationMin: nil,
                            rate: rate,
                            deliveredUnits: deliveredUnits,
                            temp: .absolute,
                            carbInput: nil
                        )
                    ]
                case .suspend:
                    return [
                        PumpHistoryEvent(
                            id: id,
                            type: .pumpSuspend,
                            timestamp: event.date,
                            amount: nil,
                            duration: nil,
                            durationMin: nil,
                            rate: nil,
                            temp: nil,
                            carbInput: nil
                        )
                    ]
                case .resume:
                    return [
                        PumpHistoryEvent(
                            id: id,
                            type: .pumpResume,
                            timestamp: event.date,
                            amount: nil,
                            duration: nil,
                            durationMin: nil,
                            rate: nil,
                            temp: nil,
                            carbInput: nil
                        )
                    ]
                case .rewind:
                    return [
                        PumpHistoryEvent(
                            id: id,
                            type: .rewind,
                            timestamp: event.date,
                            amount: nil,
                            duration: nil,
                            durationMin: nil,
                            rate: nil,
                            temp: nil,
                            carbInput: nil
                        )
                    ]
                case .prime:
                    return [
                        PumpHistoryEvent(
                            id: id,
                            type: .prime,
                            timestamp: event.date,
                            amount: nil,
                            duration: nil,
                            durationMin: nil,
                            rate: nil,
                            temp: nil,
                            carbInput: nil
                        )
                    ]
                case .alarm:
                    return [
                        PumpHistoryEvent(
                            id: id,
                            type: .pumpAlarm,
                            timestamp: event.date,
                            note: event.title
                        )
                    ]
                default:
                    return []
                }
            }

            // do NOT call storeEvents from here - it will deadlock
            let uniqEvents = try await self.storage.modifyOrThrow(
                file: OpenAPS.Monitor.pumpHistory,
                as: PumpHistoryEvent.self
            ) { values in
                Self.merging(eventsToStore, into: values, replacePendingEvents: replacePendingEvents)
            }
            // newest -> oldest
            self.appCoordinator.setPumpHistory(uniqEvents)
        }
    }

    func storeEvents(_ events: [PumpHistoryEvent]) async {
        // ensure no race conditions
        await serializer.run {
            await doStoreEvents(events, replacePendingEvents: false)
        }
    }

    private func doStoreEvents(_ events: [PumpHistoryEvent], replacePendingEvents: Bool) async {
        let uniqEvents = await self.storage.modify(file: OpenAPS.Monitor.pumpHistory, as: PumpHistoryEvent.self) { values in
            Self.merging(events, into: values, replacePendingEvents: replacePendingEvents)
        }
        // newest -> oldest
        self.appCoordinator.setPumpHistory(uniqEvents)
    }

    private static func merging(
        _ events: [PumpHistoryEvent],
        into values: [PumpHistoryEvent],
        replacePendingEvents: Bool
    ) -> [PumpHistoryEvent] {
        let base = replacePendingEvents ? values.filter { $0.isMutable != true } : values
        let alreadyFinalized = Set(base.filter({ $0.isMutable != true }).map(\.identity))
        let newEvents = events.filter { !alreadyFinalized.contains($0.identity) }
        let appended = BaseFileStorage.doAppend(newEvents, existingValues: base, uniqBy: \.identity)
        let now = Date.now
        return appended
            .filter { $0.timestamp.addingTimeInterval(.hours(24)) >= now }
            .sorted { $0.timestamp > $1.timestamp }
    }

    func deleteInsulin(at date: Date) async {
        await serializer.run {
            let (updatedValues, deleted: deleted) = await storage
                .delete(file: OpenAPS.Monitor.pumpHistory, as: PumpHistoryEvent.self) {
                    $0.timestamp == date
                }
            if let deleted {
                // newest -> oldest
                self.appCoordinator.setPumpHistory(updatedValues)
                self.appCoordinator.sendPumpHistoryDeleted(deleted)
            }
        }
    }
}
