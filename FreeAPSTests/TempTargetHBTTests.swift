@testable import FreeAPS
import XCTest

final class TempTargetHBTTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func at(minutes: Double) -> Date {
        t0.addingTimeInterval(minutes * 60)
    }

    private func target(id: String, start: Double, duration: Decimal, low: Decimal = 120) -> TempTarget {
        TempTarget(
            id: id,
            name: TempTarget.custom,
            createdAt: at(minutes: start),
            targetTop: low,
            targetBottom: low,
            duration: duration,
            enteredBy: TempTarget.manual,
            reason: TempTarget.custom
        )
    }

    private func cancel(start: Double) -> TempTarget {
        TempTarget.cancel(at: at(minutes: start))
    }

    private func row(
        id: String?,
        active: Bool = true,
        start: Double,
        duration: Decimal,
        hbt: Double = 130
    ) -> TempTargetsSnapshot {
        TempTargetsSnapshot(
            id: id,
            date: at(minutes: start),
            startDate: at(minutes: start),
            active: active,
            duration: duration,
            hbt: hbt
        )
    }

    /// The whole decision, as dynamicVariables makes it: active target from the history, then its row.
    private func hbt(history: [TempTarget], row: TempTargetsSnapshot?, now: Double) -> Double? {
        let now = at(minutes: now)
        let active = TempTargetHBT.activeTarget(in: history, at: now)
        return TempTargetHBT.halfBasalTarget(row: row, activeTarget: active, at: now)
    }

    // MARK: - HBT row matching

    func testMatchingRowOfTheActiveTargetApplies() {
        let a = target(id: "A", start: 0, duration: 60)
        XCTAssertEqual(hbt(history: [a], row: row(id: "A", start: 0, duration: 60), now: 30), 130)
    }

    func testRowOfAReplacedTargetDoesNotApply() {
        // a % target A, replaced by B from the Watch or Nightscout (no row of its own)
        let a = target(id: "A", start: 0, duration: 60)
        let b = target(id: "B", start: 10, duration: 60)
        let history = [b, cancel(start: 10 - 1.0 / 60), a]
        XCTAssertEqual(TempTargetHBT.activeTarget(in: history, at: at(minutes: 20))?.id, "B")
        XCTAssertNil(hbt(history: history, row: row(id: "A", start: 0, duration: 60), now: 20))
    }

    func testExpiredRowDoesNotApply() {
        // the target still runs, its row's duration is over
        let a = target(id: "A", start: 0, duration: 120)
        XCTAssertNil(hbt(history: [a], row: row(id: "A", start: 0, duration: 60), now: 61))
        XCTAssertEqual(hbt(history: [a], row: row(id: "A", start: 0, duration: 60), now: 59), 130)
    }

    func testRowDoesNotApplyAfterItsTargetEnded() {
        let a = target(id: "A", start: 0, duration: 60)
        XCTAssertNil(hbt(history: [a], row: row(id: "A", start: 0, duration: 120), now: 61))
    }

    func testRowDoesNotApplyBeforeItsTargetStarts() {
        // a future dated % target: the row is written at enact, it applies once the target runs
        let a = target(id: "A", start: 30, duration: 60)
        let r = row(id: "A", start: 30, duration: 60)
        XCTAssertNil(hbt(history: [a], row: r, now: 10))
        XCTAssertEqual(hbt(history: [a], row: r, now: 40), 130)
    }

    func testInactiveRowDoesNotApply() {
        // a plain (non %) target writes an inactive row with its id
        let a = target(id: "A", start: 0, duration: 60)
        XCTAssertNil(hbt(history: [a], row: row(id: "A", active: false, start: 0, duration: 60), now: 30))
    }

    func testCancelledTargetDoesNotApply() {
        let a = target(id: "A", start: 0, duration: 60)
        let history = [cancel(start: 20), a]
        XCTAssertNil(TempTargetHBT.activeTarget(in: history, at: at(minutes: 30)))
        XCTAssertNil(hbt(history: history, row: row(id: "A", start: 0, duration: 60), now: 30))
        // the cancel's own row
        let cancelRow = row(id: history[0].id, active: false, start: 20, duration: 0)
        XCTAssertNil(hbt(history: history, row: cancelRow, now: 30))
    }

    func testNoRowDoesNotApply() {
        let a = target(id: "A", start: 0, duration: 60)
        XCTAssertNil(hbt(history: [a], row: nil, now: 30))
    }

    func testNoTargetDoesNotApply() {
        XCTAssertNil(hbt(history: [], row: row(id: "A", start: 0, duration: 60), now: 30))
    }

    func testRowsFromBeforeTheChangeDoNotApply() {
        // custom % targets wrote a random id, preset ones none
        let a = target(id: "A", start: 0, duration: 60)
        XCTAssertNil(hbt(history: [a], row: row(id: UUID().uuidString, start: 0, duration: 60), now: 30))
        XCTAssertNil(hbt(history: [a], row: row(id: nil, start: 0, duration: 60), now: 30))
    }

    // MARK: - active target (oref0 targets.js)

    func testFutureTargetIsSkipped() {
        let a = target(id: "A", start: 0, duration: 60)
        let b = target(id: "B", start: 30, duration: 60)
        XCTAssertEqual(TempTargetHBT.activeTarget(in: [b, a], at: at(minutes: 10))?.id, "A")
        XCTAssertEqual(TempTargetHBT.activeTarget(in: [b, a], at: at(minutes: 40))?.id, "B")
    }

    func testOlderRunningTargetAfterAnExpiredNewerOne() {
        let a = target(id: "A", start: 0, duration: 120)
        let b = target(id: "B", start: 10, duration: 20)
        XCTAssertEqual(TempTargetHBT.activeTarget(in: [b, a], at: at(minutes: 40))?.id, "A")
    }

    private func invalidTarget(id: String, start: Double, bottom: Decimal?, top: Decimal?) -> TempTarget {
        TempTarget(
            id: id,
            name: TempTarget.custom,
            createdAt: at(minutes: start),
            targetTop: top,
            targetBottom: bottom,
            duration: 60,
            enteredBy: TempTarget.manual,
            reason: TempTarget.custom
        )
    }

    func testInvalidRangeStopsTheWalk() {
        // a newer running target with nil or 0 bounds: oref falls back to the profile target, not to A
        let a = target(id: "A", start: 0, duration: 120)
        for (bottom, top) in [(nil, 120), (120, nil), (0, 120), (120, 0)] as [(Decimal?, Decimal?)] {
            let bad = invalidTarget(id: "X", start: 10, bottom: bottom, top: top)
            XCTAssertNil(
                TempTargetHBT.activeTarget(in: [bad, a], at: at(minutes: 20)),
                "\(String(describing: bottom))-\(String(describing: top))"
            )
        }
        XCTAssertNil(hbt(
            history: [invalidTarget(id: "X", start: 10, bottom: nil, top: nil), a],
            row: row(id: "A", start: 0, duration: 120),
            now: 20
        ))
    }

    func testFutureInvalidRangeStopsTheWalkToo() {
        // targets.js checks the range before the start time
        let a = target(id: "A", start: 0, duration: 120)
        let bad = invalidTarget(id: "X", start: 30, bottom: 0, top: 0)
        XCTAssertNil(TempTargetHBT.activeTarget(in: [bad, a], at: at(minutes: 10)))
        let badNil = invalidTarget(id: "Y", start: 30, bottom: nil, top: 120)
        XCTAssertNil(TempTargetHBT.activeTarget(in: [badNil, a], at: at(minutes: 10)))
    }

    func testHistoryOrderDoesNotMatter() {
        let a = target(id: "A", start: 0, duration: 60)
        let b = target(id: "B", start: 10, duration: 60)
        XCTAssertEqual(TempTargetHBT.activeTarget(in: [a, b], at: at(minutes: 20))?.id, "B")
    }

    // MARK: - end date (fractional minutes)

    func testEndDateKeepsFractionalMinutes() {
        let a = target(id: "A", start: 0, duration: 30.5)
        XCTAssertEqual(a.endDate, t0.addingTimeInterval(30 * 60 + 30))
    }

    func testFractionalTargetRunsItsLastHalfMinute() {
        let a = target(id: "A", start: 0, duration: 30.5)
        XCTAssertTrue(a.isActive(at: at(minutes: 30 + 20.0 / 60)))
        XCTAssertFalse(a.isActive(at: at(minutes: 30 + 40.0 / 60)))
        // the oref walk was fractional already, now through endDate
        XCTAssertEqual(TempTargetHBT.activeTarget(in: [a], at: at(minutes: 30 + 20.0 / 60))?.id, "A")
        XCTAssertNil(TempTargetHBT.activeTarget(in: [a], at: at(minutes: 30 + 40.0 / 60)))
    }

    func testHalfMinuteTargetIsActiveForItsThirtySeconds() {
        let a = target(id: "A", start: 0, duration: 0.5)
        XCTAssertTrue(a.isActive(at: t0))
        XCTAssertTrue(a.isActive(at: t0.addingTimeInterval(29)))
        XCTAssertFalse(a.isActive(at: t0.addingTimeInterval(30)))
        XCTAssertFalse(a.isActive(at: t0.addingTimeInterval(-1)))
    }

    // MARK: - identical (Home header, Data table)

    func testIdenticalSeesADurationEditThatEqualityDoesNot() {
        // Nightscout edit: same created_at, new duration
        let a = target(id: "A", start: 0, duration: 60)
        let edited = target(id: "A", start: 0, duration: 90)
        XCTAssertEqual(a, edited)
        XCTAssertFalse(a.isIdentical(to: edited))
        XCTAssertFalse(TempTarget.identical(a, edited))
        XCTAssertFalse(TempTarget.identical([a], [edited]))
        XCTAssertTrue(TempTarget.identical([a], [target(id: "A", start: 0, duration: 60)]))
        XCTAssertTrue(TempTarget.identical(nil as TempTarget?, nil))
        XCTAssertFalse(TempTarget.identical(a, nil))
    }
}

// MARK: - storage

/// BaseFileStorage under per-test file names, so the tests never touch the app's own files.
private struct IsolatedFileStorage: FileStorage {
    let base = BaseFileStorage()
    let prefix = "test-temptargets-\(UUID().uuidString)-"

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

final class TempTargetsStorageTests: XCTestCase {
    private let files = IsolatedFileStorage()
    private let appCoordinator = AppCoordinator()

    /// whole seconds: the file round trip keeps them exactly, so `uniqBy: \.createdAt` matches
    private let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))

    override func tearDown() async throws {
        await files.remove(OpenAPS.Settings.tempTargets)
    }

    private func target(id: String, minutesAgo: Double, duration: Decimal) -> TempTarget {
        TempTarget(
            id: id,
            name: TempTarget.custom,
            createdAt: now.subtractingTimeInterval(.minutes(minutesAgo)),
            targetTop: 120,
            targetBottom: 120,
            duration: duration,
            enteredBy: "Nightscout",
            reason: TempTarget.custom
        )
    }

    private func makeStorage() -> BaseTempTargetsStorage {
        BaseTempTargetsStorage(storage: files, appCoordinator: appCoordinator)
    }

    func testRunningTargetStoredAgainAddsNoCancel() async {
        let storage = makeStorage()
        // the Nightscout poll stores the running target every minute
        let a = target(id: "A", minutesAgo: 10, duration: 60)
        await storage.storeTempTargets([a])
        await storage.storeTempTargets([a])
        let afterSecond = appCoordinator.tempTargets.value
        XCTAssertEqual(afterSecond.map(\.id), ["A"])
        await storage.storeTempTargets([a])
        XCTAssertTrue(TempTarget.identical(appCoordinator.tempTargets.value, afterSecond))
    }

    func testNewTargetCancelsTheRunningOne() async {
        let storage = makeStorage()
        let a = target(id: "A", minutesAgo: 10, duration: 60)
        let b = target(id: "B", minutesAgo: 1, duration: 60)
        await storage.storeTempTargets([a])
        await storage.storeTempTargets([b])
        let history = appCoordinator.tempTargets.value
        XCTAssertEqual(history.count, 3)
        XCTAssertEqual(history.first?.id, "B")
        XCTAssertEqual(history[1].duration, 0)
        XCTAssertEqual(history[1].createdAt, b.createdAt.addingTimeInterval(-1))
        XCTAssertEqual(history.last?.id, "A")
    }

    func testEditedDurationReplacesTheRunningTarget() async {
        let storage = makeStorage()
        // an edit in Nightscout keeps created_at
        await storage.storeTempTargets([target(id: "A", minutesAgo: 10, duration: 60)])
        await storage.storeTempTargets([target(id: "A", minutesAgo: 10, duration: 90)])
        let history = appCoordinator.tempTargets.value
        XCTAssertEqual(history.count, 1)
        XCTAssertEqual(history.first?.duration, 90)
        let current = await storage.current()
        XCTAssertEqual(current?.duration, 90)
    }
}

final class ScheduledBasalRateTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private func at(hour: Int, minute: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: 14, hour: hour, minute: minute, second: 30))!
    }

    private func entry(_ minutes: Int, _ rate: Decimal) -> BasalProfileEntry {
        BasalProfileEntry(start: String(format: "%02d:%02d:00", minutes / 60, minutes % 60), minutes: minutes, rate: rate)
    }

    func testEmptyProfileHasNoRate() {
        XCTAssertNil([BasalProfileEntry]().scheduledRate(at: at(hour: 12, minute: 0), calendar: calendar))
    }

    func testSingleEntryAppliesAllDay() {
        let profile = [entry(0, 0.8)]
        XCTAssertEqual(profile.scheduledRate(at: at(hour: 0, minute: 0), calendar: calendar), 0.8)
        XCTAssertEqual(profile.scheduledRate(at: at(hour: 23, minute: 59), calendar: calendar), 0.8)
    }

    func testLastEntryStartedAtOrBeforeTheTime() {
        let profile = [entry(0, 0.5), entry(6 * 60, 0.9), entry(22 * 60 + 30, 0.6)]
        XCTAssertEqual(profile.scheduledRate(at: at(hour: 5, minute: 59), calendar: calendar), 0.5)
        XCTAssertEqual(profile.scheduledRate(at: at(hour: 6, minute: 0), calendar: calendar), 0.9)
        XCTAssertEqual(profile.scheduledRate(at: at(hour: 22, minute: 29), calendar: calendar), 0.9)
        XCTAssertEqual(profile.scheduledRate(at: at(hour: 22, minute: 30), calendar: calendar), 0.6)
        XCTAssertEqual(profile.scheduledRate(at: at(hour: 23, minute: 59), calendar: calendar), 0.6)
    }

    func testUnsortedEntries() {
        let profile = [entry(12 * 60, 1.2), entry(0, 0.5), entry(6 * 60, 0.9)]
        XCTAssertEqual(profile.scheduledRate(at: at(hour: 7, minute: 0), calendar: calendar), 0.9)
        XCTAssertEqual(profile.scheduledRate(at: at(hour: 13, minute: 0), calendar: calendar), 1.2)
    }

    func testProfileNotStartingAtMidnightWraps() {
        let profile = [entry(3 * 60, 0.7), entry(15 * 60, 1.1)]
        XCTAssertEqual(profile.scheduledRate(at: at(hour: 1, minute: 0), calendar: calendar), 1.1)
    }
}

final class TotalDailyDoseTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func at(_ minutes: Double, from date: Date? = nil) -> Date {
        (date ?? now).addingTimeInterval(minutes * 60)
    }

    /// A temp basal as pump history stores it: a duration event and a rate event with the same timestamp.
    private func tempBasal(
        _ date: Date,
        rate: Decimal,
        durationMin: Decimal = 30.1,
        delivered: Decimal? = nil
    ) -> [PumpHistoryEvent] {
        let id = "\(date.timeIntervalSince1970)"
        return [
            PumpHistoryEvent(id: id, type: .tempBasalDuration, timestamp: date, durationMin: durationMin),
            PumpHistoryEvent(
                id: "_" + id,
                type: .tempBasal,
                timestamp: date,
                rate: rate,
                deliveredUnits: delivered,
                temp: .absolute
            )
        ]
    }

    private func event(_ type: EventType, _ date: Date, amount: Decimal? = nil) -> [PumpHistoryEvent] {
        [PumpHistoryEvent(id: "\(type.rawValue)\(date.timeIntervalSince1970)", type: type, timestamp: date, amount: amount)]
    }

    /// newest -> oldest, as the pump history storage keeps it
    private func history(_ events: [PumpHistoryEvent]...) -> [PumpHistoryEvent] {
        events.flatMap { $0 }.sorted { $0.timestamp > $1.timestamp }
    }

    private func value(_ decimal: Decimal) -> Double {
        NSDecimalNumber(decimal: decimal).doubleValue
    }

    func testHoursCountFromTheEarliestEventInEitherOrder() {
        let data = history(event(.bolus, at(-600), amount: 1), event(.bolus, at(-30), amount: 2))
        XCTAssertEqual(TotalDailyDose().totalDailyDose(data, now: now).hours, 10, accuracy: 1E-9)
        XCTAssertEqual(TotalDailyDose().totalDailyDose(data.reversed(), now: now).hours, 10, accuracy: 1E-9)
    }

    func testShortLowRateSegmentsAreCountedUnrounded() {
        // 0.3 U/h replaced every 5 min: 0.025 U per segment
        let segments = (0 ..< 12).map { tempBasal(at(-120 + Double($0) * 5), rate: 0.3) }
        let data = history(segments.flatMap { $0 }, tempBasal(at(-60), rate: 0))
        let tdd = TotalDailyDose().totalDailyDose(data, now: now)
        XCTAssertEqual(value(tdd.basal), 0.3, accuracy: 1E-9)
        XCTAssertEqual(tdd.bolus, 0)
    }

    func testFinalizedSegmentsCountTheDeliveredAmount() {
        let data = history(
            tempBasal(at(-90), rate: 1, durationMin: 10.1, delivered: 0.15),
            // nothing delivered although rate × duration is 0.2 U
            tempBasal(at(-80), rate: 0.6, durationMin: 20.1, delivered: 0),
            // insulin the pump attributed late to a zero temp basal
            tempBasal(at(-60), rate: 0, durationMin: 30.1, delivered: 0.05),
            tempBasal(at(-30), rate: 0, durationMin: 30.1, delivered: 0)
        )
        let tdd = TotalDailyDose().totalDailyDose(data, now: now)
        XCTAssertEqual(value(tdd.basal), 0.2, accuracy: 1E-9)
    }

    func testFinalizedAndRunningSegments() {
        let data = history(
            tempBasal(at(-60), rate: 1.2, durationMin: 15.1, delivered: 0.3),
            tempBasal(at(-45), rate: 0.5, durationMin: 25.1, delivered: 0.2),
            // running: rate × the 20 min up to now
            tempBasal(at(-20), rate: 0.9)
        )
        let tdd = TotalDailyDose().totalDailyDose(data, now: now)
        XCTAssertEqual(value(tdd.basal), 0.8, accuracy: 1E-9)
    }

    func testRunningSegmentEndsAtItsProgrammedEnd() {
        let data = history(tempBasal(at(-60), rate: 1.2, durationMin: 30))
        let tdd = TotalDailyDose().totalDailyDose(data, now: now)
        XCTAssertEqual(value(tdd.basal), 0.6, accuracy: 1E-9)
    }

    func testFinalizedSegmentCrossingTheWindowStartCountsProRata() {
        let windowStart = at(-24 * 60)
        let data = history(
            // 30 min, 20 of them inside the last 24 h
            tempBasal(at(-10, from: windowStart), rate: 1.2, durationMin: 30.1, delivered: 0.6),
            tempBasal(at(20, from: windowStart), rate: 0, durationMin: 30.1, delivered: 0)
        )
        let tdd = TotalDailyDose().totalDailyDose(data, now: now)
        XCTAssertEqual(value(tdd.basal), 0.4, accuracy: 1E-9)
    }

    func testSegmentCutShortByTheNextTempBasal() {
        let data = history(
            tempBasal(at(-60), rate: 1.2),
            tempBasal(at(-50), rate: 0)
        )
        let tdd = TotalDailyDose().totalDailyDose(data, now: now)
        XCTAssertEqual(value(tdd.basal), 0.2, accuracy: 1E-9)
    }

    func testSegmentCutShortByASuspend() {
        let data = history(
            tempBasal(at(-60), rate: 1.2),
            event(.pumpSuspend, at(-45)),
            event(.pumpResume, at(-35))
        )
        let tdd = TotalDailyDose().totalDailyDose(data, now: now)
        XCTAssertEqual(value(tdd.basal), 0.3, accuracy: 1E-9)
    }

    func testRunningSegmentCutShortByARewindOrPrime() {
        let rewind = history(tempBasal(at(-60), rate: 1.2), event(.rewind, at(-50)))
        XCTAssertEqual(value(TotalDailyDose().totalDailyDose(rewind, now: now).basal), 0.2, accuracy: 1E-9)

        let prime = history(tempBasal(at(-60), rate: 1.2), event(.prime, at(-40)))
        XCTAssertEqual(value(TotalDailyDose().totalDailyDose(prime, now: now).basal), 0.4, accuracy: 1E-9)
    }

    func testFinalizedSegmentFollowedByARewindCountsItsDeliveredAmount() {
        let data = history(
            tempBasal(at(-60), rate: 1.2, durationMin: 30.1, delivered: 0.55),
            event(.rewind, at(-45))
        )
        let tdd = TotalDailyDose().totalDailyDose(data, now: now)
        XCTAssertEqual(value(tdd.basal), 0.55, accuracy: 1E-9)
    }

    func testPumpAlarmDoesNotEndASegment() {
        let data = history(
            tempBasal(at(-60), rate: 1.2),
            event(.pumpAlarm, at(-50)),
            tempBasal(at(-40), rate: 0)
        )
        let tdd = TotalDailyDose().totalDailyDose(data, now: now)
        XCTAssertEqual(value(tdd.basal), 0.4, accuracy: 1E-9)
    }

    func testBolusOnlyHistory() {
        let data = history(
            event(.bolus, at(-120), amount: 1),
            event(.bolus, at(-60), amount: 0.35),
            event(.bolus, at(-10), amount: 2.15)
        )
        let tdd = TotalDailyDose().totalDailyDose(data, now: now)
        XCTAssertEqual(value(tdd.bolus), 3.5, accuracy: 1E-9)
        XCTAssertEqual(tdd.basal, 0)
    }

    func testInsulinTodayCountsFromTheDayStart() {
        let dayStart = Calendar.current.startOfDay(for: now)
        let data = history(
            event(.bolus, at(-30, from: dayStart), amount: 1),
            event(.bolus, at(30, from: dayStart), amount: 0.5),
            // 30 min, half of them today
            tempBasal(at(-15, from: dayStart), rate: 0.6, durationMin: 30.1, delivered: 0.3),
            tempBasal(at(15, from: dayStart), rate: 0.3),
            tempBasal(at(20, from: dayStart), rate: 0.3),
            tempBasal(at(25, from: dayStart), rate: 0)
        )
        let today = TotalDailyDose().insulinToday(data, now: at(120, from: dayStart))
        XCTAssertEqual(value(today.bolus), 0.5, accuracy: 1E-9)
        XCTAssertEqual(value(today.basal), 0.2, accuracy: 1E-9)
    }
}
