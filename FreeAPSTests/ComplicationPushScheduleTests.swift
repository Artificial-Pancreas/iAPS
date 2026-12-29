@testable import FreeAPS
import XCTest

final class ComplicationPushScheduleTests: XCTestCase {
    private typealias Gate = ComplicationPushGate

    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private func at(_ hour: Int, _ minute: Int, day: Int = 14) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    private func snapshot(
        glucose: Int16 = 120,
        glucoseDate: Date,
        sentAt: Date? = nil,
        loopDate: Date? = nil,
        iob: String = "1.2",
        low: Int16 = 70,
        bg: String? = nil,
        direction: String? = "→",
        change: String = "+2"
    ) -> ComplicationSnapshot {
        ComplicationSnapshot(
            bg: bg ?? "\(glucose)",
            direction: direction,
            change: change,
            iob: iob,
            cob: "10",
            eventual: "110",
            glucose: glucose,
            glucoseDate: glucoseDate,
            loopDate: loopDate ?? glucoseDate,
            mmol: false,
            readings: ComplicationSnapshot.Series(dates: [glucoseDate], values: [glucose]),
            predictions: nil,
            lowThreshold: low,
            highThreshold: 180,
            sentAt: sentAt ?? glucoseDate,
            nextPlannedPush: nil
        )
    }

    private func pushed(at date: Date) -> Gate.State {
        Gate.State(lastPushDate: date, lastGlucoseDate: date)
    }

    private func freeSend(at date: Date, glucose: Int16 = 120) -> Gate.FreeSend {
        Gate.FreeSend(date: date, glucoseDate: date, glucose: glucose)
    }

    // MARK: - Gate

    private func withDefaults(_ suite: String, _ body: (UserDefaults) throws -> Void) throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    func testEnabledFlagRoundTripsThroughUserDefaults() throws {
        try withDefaults("ComplicationPushScheduleTests.enabled") { defaults in
            XCTAssertTrue(ComplicationPushStore.isEnabled(in: defaults))
            XCTAssertTrue(Gate.stored(in: defaults).isEnabled)
            ComplicationPushStore.setEnabled(false, in: defaults)
            XCTAssertFalse(ComplicationPushStore.isEnabled(in: defaults))
            XCTAssertFalse(Gate.stored(in: defaults).isEnabled)
            ComplicationPushStore.setEnabled(true, in: defaults)
            XCTAssertTrue(ComplicationPushStore.isEnabled(in: defaults))
        }
    }

    func testRules() {
        XCTAssertEqual(Gate.silence, .minutes(10))
        XCTAssertEqual(Gate.spacing, .minutes(29))
        XCTAssertLessThanOrEqual(Int(TimeInterval.hours(24) / Gate.spacing), Gate.dailyTransfers)
    }

    /// everything holds: 30 minutes since the last push, which is also the last contact
    private func decide(
        state: Gate.State? = nil,
        glucoseDate: Date? = nil,
        remaining: Int = 30,
        now: Date = Date(timeIntervalSinceReferenceDate: 0),
        gate: Gate = Gate()
    ) -> Gate.Decision {
        let now = now == Date(timeIntervalSinceReferenceDate: 0) ? at(12, 30) : now
        return gate.decide(
            snapshot(glucoseDate: glucoseDate ?? now),
            state: state ?? pushed(at: at(12, 0)),
            remaining: remaining,
            now: now
        )
    }

    func testGateTruthTable() {
        XCTAssertEqual(decide(), .push(.watchSilent))
        XCTAssertEqual(decide(gate: Gate(isEnabled: false)), .skip(.disabled))
        XCTAssertEqual(decide(remaining: 0), .skip(.noTransfersLeft))
        XCTAssertEqual(decide(remaining: 1), .push(.watchSilent))
        XCTAssertEqual(decide(glucoseDate: at(12, 0)), .skip(.noNewGlucose))
        XCTAssertEqual(decide(glucoseDate: at(11, 55)), .skip(.noNewGlucose))
        // a snapshot delivered by a free send keeps the watch in touch; a sample alone is no delivery
        XCTAssertEqual(decide(state: pushed(at: at(12, 0)).recordingFreeSend(freeSend(at: at(12, 25)))), .skip(.watchInTouch))
        XCTAssertEqual(decide(state: pushed(at: at(12, 0)).recordingContact(at: at(12, 25))), .push(.watchSilent))
        // silent, but pushed too recently
        XCTAssertEqual(decide(state: pushed(at: at(12, 10))), .skip(.spaced))
        // nothing yet
        XCTAssertEqual(decide(state: Gate.State()), .push(.watchSilent))
    }

    func testGateBoundaries() {
        let delivered = pushed(at: at(11, 0)).recordingFreeSend(freeSend(at: at(12, 20)))
        XCTAssertEqual(
            decide(state: delivered, glucoseDate: at(12, 25), now: at(12, 30).addingTimeInterval(-1)),
            .skip(.watchInTouch)
        )
        XCTAssertEqual(decide(state: delivered, glucoseDate: at(12, 25), now: at(12, 30)), .push(.watchSilent))

        XCTAssertEqual(decide(state: pushed(at: at(12, 1)), now: at(12, 30).addingTimeInterval(-1)), .skip(.spaced))
        XCTAssertEqual(decide(state: pushed(at: at(12, 1)), now: at(12, 30)), .push(.watchSilent))
    }

    func testClockSetBackDoesNotStallPushes() {
        // the last push and contact are in the future
        let ahead = pushed(at: at(13, 0)).recordingContact(at: at(13, 0))
        XCTAssertEqual(decide(state: ahead, glucoseDate: at(13, 5), now: at(12, 30)), .push(.watchSilent))
    }

    func testRecordingContactAndPushes() {
        let state = Gate.State().recordingContact(at: at(20, 10))
        XCTAssertEqual(state.recordingContact(at: at(20, 5)), state)
        XCTAssertEqual(state.recordingContact(at: at(20, 15)).lastContactDate, at(20, 15))
        let after = state.recordingPush(of: snapshot(glucoseDate: at(20, 19)), at: at(20, 20))
        XCTAssertEqual(after, Gate.State(lastPushDate: at(20, 20), lastGlucoseDate: at(20, 19), lastContactDate: at(20, 10)))
        XCTAssertEqual(after.lastSnapshotDelivery, at(20, 20))
        // a contact is no delivery
        XCTAssertEqual(after.recordingContact(at: at(20, 30)).lastSnapshotDelivery, at(20, 20))
        // a push replaces a free send
        XCTAssertNil(
            after.recordingFreeSend(freeSend(at: at(20, 21)))
                .recordingPush(of: snapshot(glucoseDate: at(20, 25)), at: at(20, 25)).lastFreeSend
        )
    }

    func testFreeSends() {
        let send = freeSend(at: at(12, 20))
        let state = pushed(at: at(12, 0)).recordingFreeSend(send)
        XCTAssertEqual(state.lastDeliveredGlucoseDate, at(12, 20))
        XCTAssertEqual(state.lastSnapshotDelivery, at(12, 20))
        XCTAssertEqual(state.revertingFreeSend(send), pushed(at: at(12, 0)))
        let newer = state.recordingFreeSend(freeSend(at: at(12, 25)))
        XCTAssertEqual(newer.revertingFreeSend(send), newer)
    }

    func testNextPlannedPush() {
        XCTAssertEqual(Gate().nextPlannedPush(state: Gate.State(), now: at(12, 0)), at(12, 0))
        // spacing rules
        XCTAssertEqual(Gate().nextPlannedPush(state: pushed(at: at(12, 0)), now: at(12, 5)), at(12, 29))
        // silence rules
        let delivered = pushed(at: at(12, 0)).recordingFreeSend(freeSend(at: at(12, 25)))
        XCTAssertEqual(Gate().nextPlannedPush(state: delivered, now: at(12, 26)), at(12, 35))
        XCTAssertEqual(
            Gate().nextPlannedPush(state: pushed(at: at(12, 0)).recordingContact(at: at(12, 25)), now: at(12, 26)),
            at(12, 29)
        )
        XCTAssertEqual(Gate().nextPlannedPush(state: pushed(at: at(11, 0)), now: at(12, 0)), at(12, 0))
        XCTAssertNil(Gate(isEnabled: false).nextPlannedPush(state: Gate.State(), now: at(12, 0)))
    }

    // MARK: Simulations

    /// The phone decides every 5 minutes on a new reading; the watch wakes at its refreshes (contact, and the pull
    /// counts as a free send) and on pushes. Returns the minutes of pushes and refreshes.
    private func simulate(minutes: Int, refreshesRun: Bool) -> (pushes: [Int], refreshes: [Int]) {
        var state = Gate.State()
        var remaining = Gate.dailyTransfers
        var pushes: [Int] = []
        var refreshes: [Int] = []
        var chain = 0
        var pendingRefresh: Int?
        func minute(_ minute: Int) -> Date { at(0, 0).addingTimeInterval(.minutes(minute)) }
        func restart(_ now: Int) {
            chain = 0
            pendingRefresh = now + Int(WatchRefreshSchedule.delay(afterRefreshes: 0) / 60)
        }
        for now in 0 ..< minutes {
            if now % 5 == 0 {
                let reading = snapshot(glucoseDate: minute(now))
                if case .push = Gate().decide(reading, state: state, remaining: remaining, now: minute(now)) {
                    state = state.recordingPush(of: reading, at: minute(now))
                    remaining -= 1
                    pushes.append(now)
                    restart(now)
                }
            }
            if refreshesRun, pendingRefresh == now {
                refreshes.append(now)
                // the refresh's sample, and its pull answered with the newest reading
                state = state.recordingContact(at: minute(now))
                    .recordingFreeSend(Gate.FreeSend(snapshot(glucoseDate: minute(now - now % 5)), at: minute(now)))
                chain += 1
                pendingRefresh = now + Int(WatchRefreshSchedule.delay(afterRefreshes: chain) / 60)
            }
        }
        return (pushes, refreshes)
    }

    func testBestCaseHour() {
        let hour = simulate(minutes: 60, refreshesRun: true)
        XCTAssertEqual(hour.pushes, [0, 30])
        XCTAssertEqual(hour.refreshes, [10, 20, 40, 50])
    }

    func testDayWithoutRefreshes() {
        let day = simulate(minutes: 24 * 60, refreshesRun: false)
        XCTAssertLessThanOrEqual(day.pushes.count, Gate.dailyTransfers)
        XCTAssertEqual(day.pushes.count, 48)
        XCTAssertEqual(Set(zip(day.pushes, day.pushes.dropFirst()).map { $1 - $0 }), [30])
    }

    /// The pattern of a watch that wakes every 5 minutes and sends a sample but never pulls: the samples do not hold
    /// the pushes, which come once the silence has passed and then every spacing, within the day's budget.
    func testSamplesWithoutPullsDoNotHoldPushes() {
        func minute(_ minute: Int) -> Date { at(0, 0).addingTimeInterval(.minutes(minute)) }
        func run(pulls: Bool) -> [Int] {
            var state = Gate.State().recordingFreeSend(Gate.FreeSend(snapshot(glucoseDate: minute(0)), at: minute(0)))
            var remaining = Gate.dailyTransfers
            var pushes: [Int] = []
            for now in stride(from: 5, to: 24 * 60, by: 5) {
                let reading = snapshot(glucoseDate: minute(now))
                if case .push = Gate().decide(reading, state: state, remaining: remaining, now: minute(now)) {
                    state = state.recordingPush(of: reading, at: minute(now))
                    remaining -= 1
                    pushes.append(now)
                }
                // the watch's wake a moment after the reading
                state = state.recordingContact(at: minute(now).addingTimeInterval(30))
                if pulls {
                    state = state.recordingFreeSend(Gate.FreeSend(reading, at: minute(now).addingTimeInterval(30)))
                }
            }
            return pushes
        }
        let starving = run(pulls: false)
        XCTAssertEqual(Array(starving.prefix(4)), [10, 40, 70, 100])
        XCTAssertEqual(Set(zip(starving, starving.dropFirst()).map { $1 - $0 }), [30])
        XCTAssertLessThanOrEqual(starving.count, Gate.dailyTransfers)
        // a watch that pulls (or gets the free messages in front) is not pushed
        XCTAssertEqual(run(pulls: true), [])
    }

    func testOldPushRecordsStillDecode() throws {
        let json =
            #"[{"at":800000000,"reason":"gapFill","remainingAfter":40},{"at":800000600,"reason":"significantChange","remainingAfter":39,"sinceContact":12.5},{"at":800001200,"reason":"urgentLow","remainingAfter":38}]"#
        let records = try JSONDecoder().decode([ComplicationPushRecord].self, from: Data(json.utf8))
        XCTAssertEqual(records.map(\.reason), ["gapFill", "significantChange", "urgentLow"])
        XCTAssertEqual(Gate.PushReason.allCases.map(\.rawValue), ["watchSilent"])
    }

    // MARK: - Persistence

    func testPushStateRoundTripsThroughUserDefaults() throws {
        try withDefaults("ComplicationPushScheduleTests.state") { defaults in
            XCTAssertEqual(ComplicationPushStore.load(from: defaults), Gate.State())

            let state = Gate.State(lastPushDate: at(12, 1), lastGlucoseDate: at(12, 0))
            ComplicationPushStore.save(state, to: defaults)
            XCTAssertEqual(ComplicationPushStore.load(from: defaults), state)

            let withFreeSend = state.recordingFreeSend(Gate.FreeSend(date: at(12, 20), glucoseDate: at(12, 19), glucose: 80))
                .recordingContact(at: at(12, 30))
            ComplicationPushStore.save(withFreeSend, to: defaults)
            XCTAssertEqual(ComplicationPushStore.load(from: defaults), withFreeSend)

            ComplicationPushStore.save(Gate.State(), to: defaults)
            XCTAssertEqual(ComplicationPushStore.load(from: defaults), Gate.State())
        }
    }

    func testRemovedSettingsAreDeletedAtLoad() throws {
        try withDefaults("ComplicationPushScheduleTests.removed") { defaults in
            defaults.set(Data("{}".utf8), forKey: "watchComplication.schedule")
            defaults.set(36, forKey: "watchComplication.significantChange.threshold")
            defaults.set(15, forKey: "watchComplication.rapidChangeReserve")
            _ = ComplicationPushStore.load(from: defaults)
            XCTAssertNil(defaults.object(forKey: "watchComplication.schedule"))
            XCTAssertNil(defaults.object(forKey: "watchComplication.significantChange.threshold"))
            XCTAssertNil(defaults.object(forKey: "watchComplication.rapidChangeReserve"))
        }
    }

    func testUnchangedStateIsNotSaved() {
        let state = pushed(at: at(12, 0)).recordingFreeSend(freeSend(at: at(12, 5)))
        XCTAssertFalse(ComplicationPushStore.needsSave(state, persisted: state))
        XCTAssertFalse(ComplicationPushStore.needsSave(Gate.State(), persisted: Gate.State()))
    }

    func testRepeatedFreeSendOfTheSameGlucoseIsSavedOncePerMinute() {
        let persisted = pushed(at: at(12, 0)).recordingFreeSend(freeSend(at: at(12, 5)))
        let send = { (seconds: TimeInterval) in
            Gate.FreeSend(date: self.at(12, 5).addingTimeInterval(seconds), glucoseDate: self.at(12, 5), glucose: 120)
        }
        XCTAssertFalse(ComplicationPushStore.needsSave(persisted.recordingFreeSend(send(10)), persisted: persisted))
        XCTAssertFalse(ComplicationPushStore.needsSave(persisted.recordingFreeSend(send(59)), persisted: persisted))
        XCTAssertTrue(ComplicationPushStore.needsSave(persisted.recordingFreeSend(send(60)), persisted: persisted))
        // a clock set back
        XCTAssertTrue(ComplicationPushStore.needsSave(persisted.recordingFreeSend(send(-60)), persisted: persisted))
    }

    func testFreeSendOfNewGlucoseIsSaved() {
        let persisted = pushed(at: at(12, 0)).recordingFreeSend(freeSend(at: at(12, 5)))
        let date = at(12, 5).addingTimeInterval(10)
        let newerReading = Gate.FreeSend(date: date, glucoseDate: at(12, 5).addingTimeInterval(5), glucose: 120)
        let otherValue = Gate.FreeSend(date: date, glucoseDate: at(12, 5), glucose: 121)
        XCTAssertTrue(ComplicationPushStore.needsSave(persisted.recordingFreeSend(newerReading), persisted: persisted))
        XCTAssertTrue(ComplicationPushStore.needsSave(persisted.recordingFreeSend(otherValue), persisted: persisted))
    }

    func testFirstFreeSendPushAndRevertAreSaved() {
        let persisted = pushed(at: at(12, 0))
        let withSend = persisted.recordingFreeSend(freeSend(at: at(12, 0).addingTimeInterval(10), glucose: 120))
        XCTAssertTrue(ComplicationPushStore.needsSave(withSend, persisted: persisted))
        XCTAssertTrue(ComplicationPushStore.needsSave(persisted, persisted: withSend))

        let push = withSend.recordingPush(of: snapshot(glucoseDate: at(12, 5)), at: at(12, 5))
        XCTAssertTrue(ComplicationPushStore.needsSave(push, persisted: withSend))
    }

    func testContactsAreSavedOncePerMinute() {
        let persisted = pushed(at: at(12, 0)).recordingFreeSend(freeSend(at: at(12, 5)))
        XCTAssertTrue(ComplicationPushStore.needsSave(persisted.recordingContact(at: at(12, 6)), persisted: persisted))
        let contacted = persisted.recordingContact(at: at(12, 6))
        let later = { (seconds: TimeInterval) in contacted.recordingContact(at: self.at(12, 6).addingTimeInterval(seconds)) }
        XCTAssertFalse(ComplicationPushStore.needsSave(later(59), persisted: contacted))
        XCTAssertTrue(ComplicationPushStore.needsSave(later(60), persisted: contacted))
        // with a free send's clock moving too, neither far enough
        let both = later(30).recordingFreeSend(
            Gate.FreeSend(date: at(12, 5).addingTimeInterval(30), glucoseDate: at(12, 5), glucose: 120)
        )
        XCTAssertFalse(ComplicationPushStore.needsSave(both, persisted: contacted))
        XCTAssertTrue(ComplicationPushStore.needsSave(
            later(30).recordingPush(of: snapshot(glucoseDate: at(12, 7)), at: at(12, 7)),
            persisted: contacted
        ))
    }

    /// what the phone persists while the watch app asks for state every 10 s
    func testSavesWhileTheWatchAppIsOpen() {
        var persisted = pushed(at: at(12, 0))
        var saves: [TimeInterval] = []
        for second in stride(from: 10.0, through: 300, by: 10) {
            // a new reading at 12:02:30
            let glucoseDate = second < 150 ? at(12, 0) : at(12, 2).addingTimeInterval(30)
            let send = Gate.FreeSend(date: at(12, 0).addingTimeInterval(second), glucoseDate: glucoseDate, glucose: 120)
            let state = persisted.recordingFreeSend(send)
            if ComplicationPushStore.needsSave(state, persisted: persisted) {
                persisted = state
                saves.append(second)
            }
        }
        XCTAssertEqual(saves, [10, 70, 130, 150, 210, 270])
    }

    // MARK: - Loop status on the complication

    func testLoopStatusIsFrozenAtSending() {
        func sent(loop: Date) -> ComplicationSnapshot {
            snapshot(glucoseDate: at(12, 0), sentAt: at(12, 0), loopDate: loop)
        }
        // nine minutes later the status is still the one at sending
        XCTAssertEqual(sent(loop: at(11, 59)).loopStatus(at: at(12, 9)), .fresh)
        XCTAssertEqual(sent(loop: at(11, 50)).loopStatus(at: at(12, 0)), .late)
        XCTAssertEqual(sent(loop: at(11, 40)).loopStatus(at: at(12, 0)), .stale)
    }

    func testLoopStatusHides() {
        let sent = snapshot(glucoseDate: at(12, 0), sentAt: at(12, 0), loopDate: at(11, 59))
        XCTAssertNotNil(sent.loopStatus(at: at(12, 11).addingTimeInterval(-1)))
        XCTAssertNil(sent.loopStatus(at: at(12, 11)))
        let noLoop = snapshot(glucoseDate: at(12, 0), sentAt: at(12, 0), loopDate: .distantPast)
        XCTAssertNil(noLoop.loopStatus(at: at(12, 1)))
    }

    /// the timeline ends 15 minutes after sending, or after now for an older snapshot
    func testTimelineReloadDate() {
        XCTAssertEqual(ComplicationSnapshot.timelineReloadDate(sentAt: at(12, 0), now: at(12, 0)), at(12, 15))
        XCTAssertEqual(ComplicationSnapshot.timelineReloadDate(sentAt: at(12, 0), now: at(12, 40)), at(12, 55))
        // a sending clock ahead of the watch's
        XCTAssertEqual(ComplicationSnapshot.timelineReloadDate(sentAt: at(12, 2), now: at(12, 0)), at(12, 17))
    }

    /// grey from 6 minutes, without trend and with grey IOB/COB from 15, as the watch app's glucose row
    func testReadingAge() {
        let sent = snapshot(glucoseDate: at(12, 0))
        XCTAssertEqual(sent.readingAge(at: at(12, 0)), .fresh)
        XCTAssertEqual(sent.readingAge(at: at(12, 6).addingTimeInterval(-2)), .fresh)
        // the second of slack
        XCTAssertEqual(sent.readingAge(at: at(12, 6).addingTimeInterval(-0.5)), .stale)
        XCTAssertEqual(sent.readingAge(at: at(12, 14)), .stale)
        XCTAssertEqual(sent.readingAge(at: at(12, 15)), .old)
        XCTAssertEqual(sent.readingAge(at: at(14, 0)), .old)
        XCTAssertEqual(sent.readingAgeMinutes(at: at(11, 58)), 0)
        XCTAssertEqual(sent.readingAgeMinutes(at: at(12, 20)), 20)
        XCTAssertEqual(ComplicationSnapshot.ReadingAge.staleAfterMinutes, WatchGlucoseGlance.staleAfterMinutes)
        XCTAssertEqual(ComplicationSnapshot.ReadingAge.oldAfterMinutes, WatchGlucoseGlance.trendHiddenAfterMinutes)
    }

    func testTimelineHasTheEntryWhereTheLoopStatusHides() {
        // reading two minutes before sending: 12:11 is not a reading minute
        let dates = ComplicationSnapshot.timelineDates(
            readingDate: at(11, 58),
            sentAt: at(12, 0).addingTimeInterval(30),
            now: at(12, 1)
        )
        XCTAssertTrue(dates.contains(at(12, 11).addingTimeInterval(30)))
        XCTAssertEqual(dates, dates.sorted())
        XCTAssertEqual(dates.first, at(12, 1))
        XCTAssertLessThanOrEqual(dates.count, 31)
        // on a minute already there: no duplicate
        let onMinute = ComplicationSnapshot.timelineDates(readingDate: at(12, 0), sentAt: at(12, 0), now: at(12, 0))
        XCTAssertEqual(onMinute.filter { $0 == at(12, 11) }.count, 1)
        // already hidden: not added
        let late = ComplicationSnapshot.timelineDates(readingDate: at(12, 0), sentAt: at(12, 0), now: at(12, 30))
        XCTAssertFalse(late.contains(at(12, 11)))
        XCTAssertEqual(late.first, at(12, 30))
    }

    // MARK: - Snapshot

    func testSnapshotCodableRoundTrip() throws {
        var original = snapshot(glucoseDate: Date(timeIntervalSinceReferenceDate: 787_000_000.123456))
        original.nextPlannedPush = Date(timeIntervalSinceReferenceDate: 787_001_800.654321)
        let data = try JSONEncoder().encode(original)
        XCTAssertEqual(try JSONDecoder().decode(ComplicationSnapshot.self, from: data), original)
    }

    func testSnapshotOrdering() {
        let stored = snapshot(glucoseDate: at(12, 0), sentAt: at(12, 1))
        XCTAssertTrue(stored.isNewer(than: nil))
        XCTAssertTrue(snapshot(glucoseDate: at(12, 5), sentAt: at(12, 0)).isNewer(than: stored))
        XCTAssertTrue(snapshot(glucoseDate: at(12, 0), sentAt: at(12, 2)).isNewer(than: stored))
        XCTAssertFalse(snapshot(glucoseDate: at(12, 0), sentAt: at(12, 1)).isNewer(than: stored))
        XCTAssertFalse(snapshot(glucoseDate: at(11, 55), sentAt: at(12, 5)).isNewer(than: stored))
    }

    func testSameContentIgnoresSendMetadata() {
        let first = snapshot(glucoseDate: at(12, 0), sentAt: at(12, 1))
        var resent = snapshot(glucoseDate: at(12, 0), sentAt: at(12, 3))
        resent.nextPlannedPush = at(12, 30)
        XCTAssertTrue(resent.hasSameContent(as: first))
        XCTAssertFalse(snapshot(glucoseDate: at(12, 0), sentAt: at(12, 1), iob: "1.3").hasSameContent(as: first))
    }

    func testStoreDecisionForNewerAndOlderSnapshots() {
        let stored = snapshot(glucoseDate: at(12, 0), sentAt: at(12, 1), loopDate: at(12, 0))
        // nothing stored yet, or not stored by this app version
        XCTAssertEqual(stored.storeDecision(stored: nil, timelineSentAt: nil), .store(reloadsTimeline: true))
        XCTAssertEqual(
            snapshot(glucoseDate: at(12, 0), sentAt: at(12, 2), loopDate: at(12, 0))
                .storeDecision(stored: stored, timelineSentAt: nil),
            .store(reloadsTimeline: true)
        )
        // a new reading reloads at once
        XCTAssertEqual(
            snapshot(glucoseDate: at(12, 5), sentAt: at(12, 5), loopDate: at(12, 5))
                .storeDecision(stored: stored, timelineSentAt: at(12, 1)),
            .store(reloadsTimeline: true)
        )
        // older or the same: kept out
        XCTAssertEqual(
            snapshot(glucoseDate: at(11, 55), sentAt: at(12, 5), loopDate: at(12, 0))
                .storeDecision(stored: stored, timelineSentAt: at(12, 1)),
            .ignore
        )
        XCTAssertEqual(stored.storeDecision(stored: stored, timelineSentAt: at(12, 1)), .ignore)
    }

    /// the phone confirming the same content: stored for the loop status, reloaded at most every five minutes
    func testStoreDecisionForTheSameContentSentAgain() {
        let stored = snapshot(glucoseDate: at(12, 0), sentAt: at(12, 0).addingTimeInterval(10), loopDate: at(12, 0))
        func resent(after seconds: TimeInterval) -> ComplicationSnapshot.StoreDecision {
            snapshot(glucoseDate: at(12, 0), sentAt: at(12, 0).addingTimeInterval(seconds), loopDate: at(12, 0))
                .storeDecision(stored: stored, timelineSentAt: at(12, 0))
        }
        XCTAssertEqual(resent(after: 20), .store(reloadsTimeline: false))
        XCTAssertEqual(resent(after: 5 * 60), .store(reloadsTimeline: false))
        XCTAssertEqual(resent(after: 5 * 60 + 1), .store(reloadsTimeline: true))
        // what the watch app asks every 10 s while open: one reload in the first five minutes' worth after it
        var timeline = at(12, 0)
        var current = stored
        var reloads: [TimeInterval] = []
        for second in stride(from: 20.0, through: 660, by: 10) {
            let next = snapshot(glucoseDate: at(12, 0), sentAt: at(12, 0).addingTimeInterval(second), loopDate: at(12, 0))
            guard case let .store(reloadsTimeline) = next.storeDecision(stored: current, timelineSentAt: timeline) else {
                return XCTFail("a newer resend is stored")
            }
            current = next
            if reloadsTimeline {
                timeline = next.sentAt
                reloads.append(second)
            }
        }
        // five minutes past the timeline's; then a loop gone quiet turns late (12:05:40) and stale (12:10:40)
        XCTAssertEqual(reloads, [310, 340, 640])
    }

    func testSnapshotFromLiveActivityContentCapsPredictionsAndStaysSmall() throws {
        let t0 = Date(timeIntervalSinceReferenceDate: 787_000_000.123456)

        func series(count: Int, step: TimeInterval) -> LiveActivityAttributes.ValueSeries {
            LiveActivityAttributes.ValueSeries(
                dates: (0 ..< count).map { t0.addingTimeInterval(-Double($0) * step) },
                values: (0 ..< count).map { Int16(100 + $0) }
            )
        }
        func content(readings: LiveActivityAttributes.ValueSeries) -> LiveActivityAttributes.ContentState {
            let prediction = series(count: 48, step: -TimeInterval.minutes(5))
            return LiveActivityAttributes.ContentState(
                bg: "5.6",
                direction: "→",
                change: "+0.1",
                date: t0,
                iob: "1.25",
                cob: "12",
                loopDate: t0,
                eventual: "6.1",
                mmol: true,
                readings: readings,
                predictions: LiveActivityAttributes.ActivityPredictions(
                    iob: prediction,
                    zt: prediction,
                    cob: prediction,
                    uam: prediction
                ),
                showChart: true,
                watchChart: true,
                watchPredictions: true,
                watchDelta: true,
                watchEventual: true,
                chartLowThreshold: 70,
                chartHighThreshold: 180
            )
        }

        let fiveMinute = ComplicationSnapshot(
            content: content(readings: series(count: 36, step: .minutes(5))),
            glucose: 101,
            sentAt: t0,
            nextPlannedPush: t0.addingTimeInterval(.minutes(30))
        )
        XCTAssertEqual(fiveMinute.predictions?.iob?.values.count, ComplicationSnapshot.maxPredictionPoints)
        XCTAssertEqual(fiveMinute.predictions?.uam?.dates.count, ComplicationSnapshot.maxPredictionPoints)
        XCTAssertEqual(fiveMinute.readings?.values.count, 36)
        XCTAssertEqual(fiveMinute.glucose, 101)
        XCTAssertEqual(fiveMinute.lowThreshold, 70)

        let unlimited = ComplicationSnapshot(
            content: content(readings: series(count: 36, step: .minutes(5))),
            glucose: 101,
            sentAt: t0,
            predictionLimit: .max
        )
        XCTAssertEqual(unlimited.predictions?.cob?.values.count, 48)
        XCTAssertEqual(unlimited.predictions?.zt?.dates.count, 48)

        let fiveMinuteBytes = try JSONEncoder().encode(fiveMinute).count
        let oneMinuteBytes = try JSONEncoder().encode(
            ComplicationSnapshot(content: content(readings: series(count: 180, step: .minutes(1))), glucose: 101, sentAt: t0)
        ).count
        XCTAssertLessThan(fiveMinuteBytes, 4 * 1024)
        XCTAssertLessThan(oneMinuteBytes, 12 * 1024)
    }

    func testComplicationReadingsAreThinnedToTwoMinutes() {
        let newest = Date(timeIntervalSince1970: 1_800_000_000)
        func readings(every seconds: TimeInterval, count: Int) -> [BloodGlucose] {
            (0 ..< count).map { index in
                let date = newest.addingTimeInterval(-Double(index) * seconds)
                return BloodGlucose(glucose: 100 + index, date: Decimal(date.timeIntervalSince1970 * 1000), dateString: date)
            }
        }

        let oneMinute = BaseWatchManager.thinnedForComplication(readings(every: 60, count: 180))
        XCTAssertEqual(oneMinute.count, 90)
        XCTAssertEqual(oneMinute.first?.dateString, newest)
        XCTAssertEqual(oneMinute[1].dateString, newest.addingTimeInterval(-120))

        let fiveMinute = readings(every: 300, count: 36)
        XCTAssertEqual(BaseWatchManager.thinnedForComplication(fiveMinute).map(\.dateString), fiveMinute.map(\.dateString))
    }

    // MARK: - Small complication families

    private typealias SmallText = ComplicationSnapshot.SmallFamilyText

    func testSmallFamiliesShowAFreshReadingWithTrendAndDelta() {
        let text = SmallText(snapshot(glucose: 104, glucoseDate: at(12, 0)), at: at(12, 5))
        XCTAssertEqual(text.value, "104")
        XCTAssertEqual(text.trend, "→")
        XCTAssertEqual(text.delta, "+2")
        XCTAssertNil(text.age)
        XCTAssertFalse(text.isDimmed)
        XCTAssertEqual(text.cornerLabel, "→ +2")
        XCTAssertEqual(text.inlineText, "104 → +2")
    }

    /// grey with its age from 6 minutes, as the rectangular complication
    func testSmallFamiliesShowAStaleReadingDimmedWithItsAge() {
        let sent = snapshot(glucose: 104, glucoseDate: at(12, 0))
        XCTAssertNil(SmallText(sent, at: at(12, 6).addingTimeInterval(-2)).age)
        let text = SmallText(sent, at: at(12, 6))
        XCTAssertEqual(text.age, "6m")
        XCTAssertTrue(text.isDimmed)
        XCTAssertEqual(text.trend, "→")
        XCTAssertEqual(text.delta, "+2")
        XCTAssertEqual(text.cornerLabel, "→ +2 · 6m")
        XCTAssertEqual(text.inlineText, "104 → +2 · 6m")
    }

    /// the trend and the delta go from 15 minutes; the value and the age stay
    func testSmallFamiliesShowAnOldReadingWithoutTrendAndDelta() {
        let text = SmallText(snapshot(glucose: 104, glucoseDate: at(12, 0)), at: at(12, 20))
        XCTAssertEqual(text.value, "104")
        XCTAssertNil(text.trend)
        XCTAssertNil(text.delta)
        XCTAssertEqual(text.age, "20m")
        XCTAssertTrue(text.isDimmed)
        XCTAssertEqual(text.cornerLabel, "20m")
        XCTAssertEqual(text.inlineText, "104 · 20m")
    }

    func testSmallFamiliesWithoutASnapshotShowThePlaceholder() {
        let text = SmallText(nil, at: at(12, 0))
        XCTAssertEqual(text.value, "--")
        XCTAssertNil(text.trend)
        XCTAssertNil(text.delta)
        XCTAssertNil(text.age)
        XCTAssertFalse(text.isDimmed)
        XCTAssertEqual(text.cornerLabel, "")
        XCTAssertEqual(text.inlineText, "--")
    }

    func testSmallFamiliesLeaveOutAMissingTrendOrDelta() {
        let noTrend = SmallText(snapshot(glucose: 104, glucoseDate: at(12, 0), direction: nil), at: at(12, 1))
        XCTAssertEqual(noTrend.cornerLabel, "+2")
        XCTAssertEqual(noTrend.inlineText, "104 +2")

        let noDelta = SmallText(snapshot(glucose: 104, glucoseDate: at(12, 0), change: ""), at: at(12, 1))
        XCTAssertNil(noDelta.delta)
        XCTAssertEqual(noDelta.cornerLabel, "→")
        XCTAssertEqual(noDelta.inlineText, "104 →")

        let neither = snapshot(glucose: 104, glucoseDate: at(12, 0), direction: "?", change: "--")
        XCTAssertEqual(SmallText(neither, at: at(12, 1)).cornerLabel, "")
        XCTAssertEqual(SmallText(neither, at: at(12, 1)).inlineText, "104")
        XCTAssertEqual(SmallText(neither, at: at(12, 7)).cornerLabel, "7m")
        XCTAssertEqual(SmallText(neither, at: at(12, 7)).inlineText, "104 · 7m")
    }

    /// "." as the decimal separator, as the rectangular complication draws it
    func testSmallFamiliesDrawMmolWithAPoint() {
        let text = SmallText(snapshot(glucose: 101, glucoseDate: at(12, 0), bg: "5,6", change: "+0,3"), at: at(12, 1))
        XCTAssertEqual(text.value, "5.6")
        XCTAssertEqual(text.delta, "+0.3")
        XCTAssertEqual(text.cornerLabel, "→ +0.3")
        XCTAssertEqual(text.inlineText, "5.6 → +0.3")
    }

    // MARK: - What a reload changes

    private func reloads(
        _ next: ComplicationSnapshot,
        after drawn: ComplicationSnapshot,
        on family: ComplicationSnapshot.Family
    ) -> Bool {
        next.changesComplication(drawn: drawn, installed: [family])
    }

    func testALoopOnlyChangeReloadsOnlyTheRectangularComplication() {
        let drawn = snapshot(glucoseDate: at(12, 0), loopDate: at(11, 55))
        let looped = snapshot(glucoseDate: at(12, 0), sentAt: at(12, 1), loopDate: at(12, 1), iob: "1.9", low: 80)
        XCTAssertTrue(reloads(looped, after: drawn, on: .rectangular))
        XCTAssertFalse(reloads(looped, after: drawn, on: .circular))
        XCTAssertFalse(reloads(looped, after: drawn, on: .corner))
        XCTAssertFalse(reloads(looped, after: drawn, on: .inline))
        // one that draws it is enough
        XCTAssertTrue(looped.changesComplication(drawn: drawn, installed: [.corner, .rectangular]))
        XCTAssertFalse(looped.changesComplication(drawn: drawn, installed: [.corner, .circular, .inline]))
    }

    /// the loop status hides some time after sending, so sending again counts for the one that shows it
    func testTheSameContentSentAgainReloadsOnlyTheRectangularComplication() {
        let drawn = snapshot(glucoseDate: at(12, 0), sentAt: at(12, 0))
        let again = snapshot(glucoseDate: at(12, 0), sentAt: at(12, 6))
        for family in ComplicationSnapshot.Family.allCases {
            XCTAssertEqual(reloads(again, after: drawn, on: family), family == .rectangular)
        }
    }

    func testAGlucoseChangeReloadsEveryFamily() {
        let drawn = snapshot(glucoseDate: at(12, 0))
        for family in ComplicationSnapshot.Family.allCases {
            // the same value from a new reading: its age starts again
            XCTAssertTrue(reloads(snapshot(glucoseDate: at(12, 5)), after: drawn, on: family))
            XCTAssertTrue(reloads(snapshot(glucoseDate: at(12, 1)), after: drawn, on: family))
            XCTAssertTrue(reloads(snapshot(glucose: 121, glucoseDate: at(12, 0)), after: drawn, on: family))
            XCTAssertTrue(reloads(snapshot(glucoseDate: at(12, 0), direction: "↑"), after: drawn, on: family))
            XCTAssertFalse(reloads(drawn, after: drawn, on: family))
        }
    }

    /// the circular complication has no delta
    func testADeltaReloadsTheFamiliesThatShowIt() {
        let drawn = snapshot(glucoseDate: at(12, 0))
        let next = snapshot(glucoseDate: at(12, 0), change: "+3")
        for family in ComplicationSnapshot.Family.allCases {
            XCTAssertEqual(reloads(next, after: drawn, on: family), family != .circular)
        }
    }

    /// the same reading, dated by the phone a moment after the sensor's clock
    func testTheDateOfOneReadingMayDifferALittle() {
        let drawn = snapshot(glucoseDate: at(12, 0))
        let same = snapshot(glucoseDate: at(12, 0).addingTimeInterval(45))
        let other = snapshot(glucoseDate: at(12, 0).addingTimeInterval(46))
        for family in ComplicationSnapshot.Family.allCases {
            XCTAssertEqual(reloads(same, after: drawn, on: family), family == .rectangular)
            XCTAssertTrue(reloads(other, after: drawn, on: family))
        }
    }

    func testWithoutKnowingWhatIsInstalledOrDrawnItReloads() {
        let drawn = snapshot(glucoseDate: at(12, 0))
        XCTAssertTrue(drawn.changesComplication(drawn: drawn, installed: nil))
        XCTAssertTrue(drawn.changesComplication(drawn: nil, installed: nil))
        XCTAssertTrue(drawn.changesComplication(drawn: nil, installed: [.corner]))
    }

    func testWithoutAComplicationOnAFaceNothingReloads() {
        let next = snapshot(glucose: 130, glucoseDate: at(12, 5))
        XCTAssertFalse(next.changesComplication(drawn: snapshot(glucoseDate: at(12, 0)), installed: []))
        XCTAssertFalse(next.changesComplication(drawn: nil, installed: []))
    }

    // MARK: - Watch app settings

    func testSecondDisplayItemDefaultsToNoneAndRoundTrips() throws {
        try withDefaults("ComplicationPushScheduleTests.secondDisplay") { defaults in
            XCTAssertEqual(WatchAppSettingsStore.secondDisplayItem(in: defaults), .empty)
            for item in WatchDisplayItem.allCases {
                WatchAppSettingsStore.setSecondDisplayItem(item, in: defaults)
                XCTAssertEqual(WatchAppSettingsStore.secondDisplayItem(in: defaults), item)
            }
            defaults.set("unknown", forKey: "watchApp.secondDisplay")
            XCTAssertEqual(WatchAppSettingsStore.secondDisplayItem(in: defaults), .empty)
        }
    }

    func testSecondDisplayItemIsDeliveredInTheWatchState() throws {
        try withDefaults("ComplicationPushScheduleTests.secondDisplayState") { defaults in
            var state = WatchState()
            WatchAppSettingsStore.apply(to: &state, from: defaults)
            XCTAssertEqual(state.secondDisplayItem, .empty)

            WatchAppSettingsStore.setSecondDisplayItem(.steps, in: defaults)
            WatchAppSettingsStore.apply(to: &state, from: defaults)
            let decoded = try JSONDecoder().decode(WatchState.self, from: JSONEncoder().encode(state))
            XCTAssertEqual(decoded.secondDisplayOnWatch, "steps")
            XCTAssertEqual(decoded.secondDisplayItem, .steps)
        }
    }

    func testShowEventualDefaultsOnAndIsDeliveredInTheWatchState() throws {
        try withDefaults("ComplicationPushScheduleTests.showEventual") { defaults in
            XCTAssertTrue(WatchAppSettingsStore.showsEventual(in: defaults))
            WatchAppSettingsStore.setShowsEventual(false, in: defaults)
            var state = WatchState()
            WatchAppSettingsStore.apply(to: &state, from: defaults)
            let decoded = try JSONDecoder().decode(WatchState.self, from: JSONEncoder().encode(state))
            XCTAssertEqual(decoded.showEventual, false)
            XCTAssertFalse(decoded.showsEventual)
        }
        // an older phone app sends no field: shown, as before
        XCTAssertTrue(WatchState().showsEventual)
    }

    func testEventualGlucoseTextHasOneDecimalInMmolAndNoneInMgdl() {
        let separator = Locale.current.decimalSeparator ?? "."
        XCTAssertEqual(WatchAppSettingsStore.eventualText(Decimal(string: "6.27")!, mmol: true), "6\(separator)3")
        XCTAssertEqual(WatchAppSettingsStore.eventualText(7, mmol: true), "7\(separator)0")
        XCTAssertEqual(WatchAppSettingsStore.eventualText(113, mmol: false), "113")
    }

    func testShowDeltaDefaultsOffAndIsDeliveredInTheWatchState() throws {
        try withDefaults("ComplicationPushScheduleTests.showDelta") { defaults in
            XCTAssertFalse(WatchAppSettingsStore.showsDelta(in: defaults))
            var state = WatchState()
            WatchAppSettingsStore.apply(to: &state, from: defaults)
            XCTAssertEqual(state.showDelta, false)

            WatchAppSettingsStore.setShowsDelta(true, in: defaults)
            XCTAssertTrue(WatchAppSettingsStore.showsDelta(in: defaults))
            WatchAppSettingsStore.apply(to: &state, from: defaults)
            let decoded = try JSONDecoder().decode(WatchState.self, from: JSONEncoder().encode(state))
            XCTAssertEqual(decoded.showDelta, true)
            XCTAssertTrue(decoded.showsDelta)
        }
    }

    func testStoredDeltaSecondItemBecomesTheDeltaSettingOnce() throws {
        try withDefaults("ComplicationPushScheduleTests.deltaCarryOver") { defaults in
            defaults.set("delta", forKey: "watchApp.secondDisplay")
            XCTAssertEqual(WatchAppSettingsStore.secondDisplayItem(in: defaults), .empty)
            XCTAssertTrue(WatchAppSettingsStore.showsDelta(in: defaults))
            XCTAssertEqual(defaults.string(forKey: "watchApp.secondDisplay"), "none")

            // carried over once: turning the delta off afterwards sticks
            WatchAppSettingsStore.setShowsDelta(false, in: defaults)
            XCTAssertFalse(WatchAppSettingsStore.showsDelta(in: defaults))
            XCTAssertEqual(WatchAppSettingsStore.secondDisplayItem(in: defaults), .empty)
        }
        try withDefaults("ComplicationPushScheduleTests.deltaCarryOverApply") { defaults in
            defaults.set("delta", forKey: "watchApp.secondDisplay")
            var state = WatchState()
            WatchAppSettingsStore.apply(to: &state, from: defaults)
            XCTAssertEqual(state.secondDisplayOnWatch, "none")
            XCTAssertEqual(state.showDelta, true)
        }
    }

    func testWatchStateFromAnOlderPhoneShowsNoDeltaAndNoDeltaFooterItem() throws {
        let missing = #"{"glucose":"5.6","tempTargets":[],"overrides":[]}"#
        let decoded = try JSONDecoder().decode(WatchState.self, from: Data(missing.utf8))
        XCTAssertNil(decoded.showDelta)
        XCTAssertFalse(decoded.showsDelta)

        let olderPhone = #"{"glucose":"5.6","tempTargets":[],"overrides":[],"secondDisplayOnWatch":"delta"}"#
        let fromOlderPhone = try JSONDecoder().decode(WatchState.self, from: Data(olderPhone.utf8))
        XCTAssertEqual(fromOlderPhone.secondDisplayItem, .empty)
        XCTAssertFalse(fromOlderPhone.showsDelta)
    }

    func testOlderWatchDecodingIgnoresTheDeltaField() throws {
        var state = WatchState()
        state.showDelta = true
        state.secondDisplayOnWatch = WatchDisplayItem.isf.rawValue
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
        XCTAssertEqual(json["showDelta"] as? Bool, true)
        XCTAssertEqual(json["secondDisplayOnWatch"] as? String, "isf")
    }

    func testWatchStateWithoutOrWithAnUnknownSecondDisplayItemShowsNone() throws {
        let missing = #"{"glucose":"5.6","tempTargets":[],"overrides":[]}"#
        let decoded = try JSONDecoder().decode(WatchState.self, from: Data(missing.utf8))
        XCTAssertNil(decoded.secondDisplayOnWatch)
        XCTAssertEqual(decoded.secondDisplayItem, .empty)

        let unknown = #"{"glucose":"5.6","tempTargets":[],"overrides":[],"secondDisplayOnWatch":"later"}"#
        XCTAssertEqual(try JSONDecoder().decode(WatchState.self, from: Data(unknown.utf8)).secondDisplayItem, .empty)
    }

    func testChartItemsShowTheFirstSettingThenTheSecondOnce() {
        XCTAssertEqual(WatchDisplayItem.chartItems(first: .HR, second: .empty), [.heartRate])
        XCTAssertEqual(WatchDisplayItem.chartItems(first: .HR, second: .isf), [.heartRate, .isf])
        XCTAssertNil(WatchDisplayItem(rawValue: "delta"))
        XCTAssertEqual(WatchDisplayItem.chartItems(first: .BGTarget, second: .steps), [.eventualBG, .steps])
        // the same item in both slots shows once
        let pairs: [(AwConfig, WatchDisplayItem)] = [
            (.HR, .heartRate), (.BGTarget, .eventualBG), (.steps, .steps), (.isf, .isf), (.override, .override)
        ]
        for (first, second) in pairs {
            XCTAssertEqual(WatchDisplayItem(first), second)
            XCTAssertEqual(WatchDisplayItem.chartItems(first: first, second: second), [second], "\(first)")
        }
    }

    func testShowChartDefaultsOnAndRoundTrips() throws {
        try withDefaults("ComplicationPushScheduleTests.showChart") { defaults in
            XCTAssertTrue(WatchAppSettingsStore.showsChart(in: defaults))
            WatchAppSettingsStore.setShowsChart(false, in: defaults)
            XCTAssertFalse(WatchAppSettingsStore.showsChart(in: defaults))
            WatchAppSettingsStore.setShowsChart(true, in: defaults)
            XCTAssertTrue(WatchAppSettingsStore.showsChart(in: defaults))
        }
    }

    func testShowChartIsDeliveredInTheWatchState() throws {
        try withDefaults("ComplicationPushScheduleTests.showChartState") { defaults in
            var state = WatchState()
            WatchAppSettingsStore.apply(to: &state, from: defaults)
            XCTAssertEqual(state.showChart, true)

            WatchAppSettingsStore.setShowsChart(false, in: defaults)
            WatchAppSettingsStore.apply(to: &state, from: defaults)
            let decoded = try JSONDecoder().decode(WatchState.self, from: JSONEncoder().encode(state))
            XCTAssertEqual(decoded.showChart, false)
            XCTAssertFalse(decoded.showsChart)
        }
    }

    func testWatchStateWithoutShowChartShowsTheChart() throws {
        let json = #"{"glucose":"5.6","tempTargets":[],"overrides":[]}"#
        let decoded = try JSONDecoder().decode(WatchState.self, from: Data(json.utf8))
        XCTAssertNil(decoded.showChart)
        XCTAssertTrue(decoded.showsChart)
    }
}

// MARK: - Watch workouts

final class WatchWorkoutModelTests: XCTestCase {
    private let metric = WorkoutFormatter(unit: .kilometers, locale: Locale(identifier: "en_US"))
    private let imperial = WorkoutFormatter(unit: .miles, locale: Locale(identifier: "en_US"))

    private func withDefaults(_ suite: String, _ body: (UserDefaults) throws -> Void) throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    // MARK: Activity types

    func testDistanceTypes() {
        for activity in [WorkoutActivity.walk, .run, .indoorRun, .hike, .cycle, .poolSwim, .openWaterSwim] {
            XCTAssertNotNil(activity.distance, "\(activity)")
        }
        // an indoor ride measures no distance
        for activity in [WorkoutActivity.strength, .other, .indoorCycle] {
            XCTAssertNil(activity.distance, "\(activity)")
        }
    }

    func testPaceForFootActivitiesSpeedForCyclingNeitherOtherwise() {
        XCTAssertEqual(WorkoutActivity.walk.rateMetric, .pace)
        XCTAssertEqual(WorkoutActivity.run.rateMetric, .pace)
        XCTAssertEqual(WorkoutActivity.hike.rateMetric, .pace)
        XCTAssertEqual(WorkoutActivity.indoorRun.rateMetric, .pace)
        XCTAssertEqual(WorkoutActivity.cycle.rateMetric, .speed)
        for activity in [WorkoutActivity.strength, .other, .indoorCycle, .poolSwim, .openWaterSwim] {
            XCTAssertNil(activity.rateMetric, "\(activity)")
        }
        XCTAssertEqual(WorkoutActivity.cycle.distance, .cycling)
        XCTAssertEqual(WorkoutActivity.walk.distance, .walkingRunning)
        XCTAssertEqual(WorkoutActivity.indoorRun.distance, .walkingRunning)
        XCTAssertEqual(WorkoutActivity.poolSwim.distance, .swimming)
        XCTAssertEqual(WorkoutActivity.openWaterSwim.distance, .swimming)
    }

    func testMetricsScreens() {
        XCTAssertEqual(WorkoutMetricsPage.allCases, [.now, .chart, .more])
        for activity in WorkoutActivity.allCases {
            XCTAssertEqual(WorkoutMetricsPage.chart.metrics(for: activity), [], "\(activity)")
            // the primary metric is on the first screen only, and the third screen is never empty
            let more = WorkoutMetricsPage.more.metrics(for: activity)
            XCTAssertFalse(more.isEmpty, "\(activity)")
            XCTAssertFalse(more.contains(activity.primaryMetric), "\(activity)")
        }
        // the distance where the type has one, else the energy
        XCTAssertEqual(WorkoutMetricsPage.now.metrics(for: .run), [.elapsed, .heartRate, .distance])
        XCTAssertEqual(WorkoutMetricsPage.now.metrics(for: .cycle), [.elapsed, .heartRate, .distance])
        XCTAssertEqual(WorkoutMetricsPage.now.metrics(for: .poolSwim), [.elapsed, .heartRate, .distance])
        XCTAssertEqual(WorkoutMetricsPage.now.metrics(for: .strength), [.elapsed, .heartRate, .activeEnergy])
        XCTAssertEqual(WorkoutMetricsPage.now.metrics(for: .indoorCycle), [.elapsed, .heartRate, .activeEnergy])
        XCTAssertEqual(WorkoutMetricsPage.now.metrics(for: .other), [.elapsed, .heartRate, .activeEnergy])
        XCTAssertEqual(WorkoutMetricsPage.more.metrics(for: .run), [.pace, .steps, .activeEnergy])
        XCTAssertEqual(WorkoutMetricsPage.more.metrics(for: .hike), [.pace, .steps, .activeEnergy])
        XCTAssertEqual(WorkoutMetricsPage.more.metrics(for: .cycle), [.speed, .steps, .activeEnergy])
        XCTAssertEqual(WorkoutMetricsPage.more.metrics(for: .strength), [.steps])
        XCTAssertEqual(WorkoutMetricsPage.more.metrics(for: .indoorCycle), [.steps])
        // no steps in the water
        XCTAssertEqual(WorkoutMetricsPage.more.metrics(for: .poolSwim), [.activeEnergy])
        XCTAssertEqual(WorkoutMetricsPage.more.metrics(for: .openWaterSwim), [.activeEnergy])
    }

    func testMetricsScaleWithTheScreenWidthFromThe41mmDesign() {
        XCTAssertEqual(WorkoutMetricsPage.scale(screenWidth: 176), 1)
        XCTAssertEqual(WorkoutMetricsPage.scale(screenWidth: 205), 205 / 176, accuracy: 0.0001)
        XCTAssertEqual(WorkoutMetricsPage.scale(screenWidth: 100), 0.9)
        XCTAssertEqual(WorkoutMetricsPage.scale(screenWidth: 400), 1.2)
    }

    func testStatusLineDropsTheBolusThenTheBasalThenCOB() {
        // IOB 40 wide, COB 20, the basal 50, the bolus 50, spacing 6
        func shown(_ width: CGFloat) -> Set<WorkoutStatusLineFit.Part> {
            WorkoutStatusLineFit(
                width: width,
                fixed: 46,
                parts: [.cob: 20, .basal: 50, .bolus: 50],
                spacing: 6
            ).shown
        }
        XCTAssertEqual(shown(184), [.cob, .basal, .bolus])
        XCTAssertEqual(shown(183), [.cob, .basal])
        XCTAssertEqual(shown(128), [.cob, .basal])
        XCTAssertEqual(shown(127), [.cob])
        XCTAssertEqual(shown(72), [.cob])
        XCTAssertEqual(shown(71), [])
        // a part that is not there takes no room
        let withoutBasal = WorkoutStatusLineFit(width: 132, fixed: 46, parts: [.cob: 20, .bolus: 50], spacing: 6)
        XCTAssertEqual(withoutBasal.shown, [.cob, .bolus])
        // the pause, 50 wide, takes its room from the parts
        let paused = WorkoutStatusLineFit(width: 183, fixed: 102, parts: [.cob: 20, .basal: 50, .bolus: 50], spacing: 6)
        XCTAssertEqual(paused.shown, [.cob])
        // IOB alone wherever nothing else fits
        XCTAssertEqual(WorkoutStatusLineFit(width: 30, fixed: 46, parts: [.cob: 20], spacing: 6).shown, [])
    }

    // MARK: Chips

    private let chipNow = Date(timeIntervalSinceReferenceDate: 800_000_000)

    /// the text, its shortest form and the time at every step
    private func chipTexts(_ adjustment: WatchActiveAdjustment) -> [[String?]] {
        WatchChipStep.allCases.map { step in
            let content = WatchChipContent(adjustment, step: step, now: chipNow)
            return [content.text, content.shortestText, content.time]
        }
    }

    private func overrideChip(_ name: String, minutes: Double? = 48, unnamedPercentage: Int? = nil) -> [[String?]] {
        chipTexts(WatchActiveAdjustment(
            kind: .override,
            name: name,
            until: minutes.map { chipNow.addingTimeInterval($0 * 60) } ?? .distantFuture,
            unnamedPercentage: unnamedPercentage
        ))
    }

    private let timeThenIcon: [[String?]] = [
        [nil, nil, "48m"],
        [nil, nil, "48m"],
        [nil, nil, "48m"],
        [nil, nil, "48m"],
        [nil, nil, "48m"],
        [nil, nil, nil]
    ]

    func testNamedOverrideChipGivesUpTheRemainingTimeThenTheName() {
        XCTAssertEqual(WatchChipStep.allCases, [.full, .shortTime, .emojiTime, .single, .shortName, .icon])
        XCTAssertEqual(
            overrideChip("Exercise"),
            [
                ["Exercise", nil, "48m"],
                ["Exercise", nil, "48m"],
                ["Exercise", nil, nil],
                ["Exercise", nil, nil],
                ["Exercise", "Exe…", nil],
                [nil, nil, nil]
            ]
        )
        // an ellipsis would save nothing
        XCTAssertEqual(overrideChip("Test")[4], ["Test", "Test", nil])
        // more than two days left is still an end
        XCTAssertEqual(overrideChip("Exercise", minutes: 72 * 60)[0], ["Exercise", nil, "> 48h"])
        XCTAssertEqual(overrideChip("Exercise", minutes: 72 * 60)[1], ["Exercise", nil, "> 48h"])
        // from an hour on the short time is in whole hours
        XCTAssertEqual(overrideChip("Exercise", minutes: 191)[0], ["Exercise", nil, "3h 11m"])
        XCTAssertEqual(overrideChip("Exercise", minutes: 191)[1], ["Exercise", nil, "~3h"])
        XCTAssertEqual(overrideChip("Exercise", minutes: 60)[1], ["Exercise", nil, "~1h"])
        XCTAssertEqual(overrideChip("Exercise", minutes: 89)[1], ["Exercise", nil, "~1h"])
        XCTAssertEqual(overrideChip("Exercise", minutes: 90)[1], ["Exercise", nil, "~2h"])
        XCTAssertEqual(overrideChip("Exercise", minutes: 59)[1], ["Exercise", nil, "59m"])
        // alone it is short at every later step
        XCTAssertEqual(overrideChip("", minutes: 191).map { $0[2] }, ["3h 11m", "~3h", "~3h", "~3h", "~3h", nil])
        // without an end the name alone from the start
        XCTAssertEqual(
            overrideChip("Exercise", minutes: nil),
            [
                ["Exercise", nil, nil],
                ["Exercise", nil, nil],
                ["Exercise", nil, nil],
                ["Exercise", nil, nil],
                ["Exercise", "Exe…", nil],
                [nil, nil, nil]
            ]
        )
        // the date the phone sends for no end survives its encoding
        let sent = OverridePresets_(name: "Exercise", id: "a", until: .distantFuture, description: "")
        let received = (try? JSONEncoder().encode(sent)).flatMap { try? JSONDecoder().decode(OverridePresets_.self, from: $0) }
        XCTAssertEqual(received?.until, .distantFuture)
    }

    func testOverrideNameKeepsItsLeadingEmojiLongest() {
        XCTAssertEqual(
            overrideChip(" 🏃 Running"),
            [
                ["🏃 Running", nil, "48m"],
                ["🏃 Running", nil, "48m"],
                ["🏃", nil, "48m"],
                ["🏃 Running", nil, nil],
                ["🏃", nil, nil],
                [nil, nil, nil]
            ]
        )
        XCTAssertEqual(overrideChip("🏃", minutes: nil)[4], ["🏃", nil, nil])
        XCTAssertEqual(overrideChip("🍔 Meal", minutes: 191)[2], ["🍔", nil, "~3h"])

        let emojis = [
            "🏃 Run": "🏃",
            "🏃": "🏃",
            "🏃Run": "🏃",
            "🏃‍♀️ Run": "🏃‍♀️",
            "🏃🏽 Run": "🏃🏽",
            "☝🏽 One": "☝🏽",
            "🇩🇪 Trip": "🇩🇪",
            "1\u{FE0F}\u{20E3} First": "1\u{FE0F}\u{20E3}",
            "❤\u{FE0F} Heart": "❤\u{FE0F}"
        ]
        for (name, emoji) in emojis {
            XCTAssertEqual(WatchChipContent.leadingEmoji(name), emoji, name)
        }
        for name in ["1 Test", "# Test", "*", "Run 🏃", "Run", "", "❤\u{FE0E} Heart"] {
            XCTAssertNil(WatchChipContent.leadingEmoji(name), name)
        }
    }

    func testUnnamedOverrideChipShowsThePercentageUnlessItIs100() {
        XCTAssertEqual(
            overrideChip("custom", unnamedPercentage: 80),
            [
                ["80%", nil, "· 48m"],
                ["80%", nil, "· 48m"],
                ["80%", nil, nil],
                ["80%", nil, nil],
                ["80%", nil, nil],
                [nil, nil, nil]
            ]
        )
        XCTAssertEqual(
            overrideChip("custom", minutes: nil, unnamedPercentage: 120),
            [["120%", nil, nil], ["120%", nil, nil], ["120%", nil, nil], ["120%", nil, nil], ["120%", nil, nil], [nil, nil, nil]]
        )
        XCTAssertEqual(overrideChip("custom", unnamedPercentage: 100), timeThenIcon)
        // no name and no percentage
        XCTAssertEqual(overrideChip(""), timeThenIcon)
        XCTAssertEqual(overrideChip(" "), timeThenIcon)
    }

    func testTempTargetChipShowsTheTargetWithoutItsUnitAndNeverTheName() {
        func chip(_ detail: String?) -> [[String?]] {
            chipTexts(WatchActiveAdjustment(
                kind: .tempTarget,
                name: "Exercise",
                until: chipNow.addingTimeInterval(48 * 60),
                detail: detail
            ))
        }
        let targets = [
            "7.0 mmol/L": "7.0",
            "5.6–6.7 mmol/L": "5.6–6.7",
            "140 mg/dL": "140",
            "100–120 mg/dL": "100–120",
            "7,0mmol/L": "7,0"
        ]
        for (target, value) in targets {
            XCTAssertEqual(
                chip(target),
                [
                    [value, nil, "· 48m"],
                    [value, nil, "· 48m"],
                    [value, nil, nil],
                    [value, nil, nil],
                    [value, nil, nil],
                    [nil, nil, nil]
                ],
                target
            )
        }
        XCTAssertEqual(chip(nil), timeThenIcon)
        XCTAssertEqual(chip(""), timeThenIcon)
        XCTAssertEqual(chip("mmol/L"), timeThenIcon)
    }

    func testPhoneSendsThePercentageOnlyWithoutAName() {
        XCTAssertNil(OverridePresets_.unnamedPercentage(80, presetName: "Exercise"))
        for name in [nil, "", " ", "EMPTY", "\"\""] {
            XCTAssertEqual(OverridePresets_.unnamedPercentage(80, presetName: name), 80)
        }
        XCTAssertEqual(OverridePresets_.unnamedPercentage(100, presetName: nil), 100)
        XCTAssertNil(OverridePresets_.unnamedPercentage(.nan, presetName: nil))
    }

    func testOverridePercentageReachesTheChipAndIsOptional() throws {
        let until = chipNow.addingTimeInterval(48 * 60)
        func active(_ json: Data) throws -> [WatchActiveAdjustment] {
            let state = try JSONDecoder().decode(WatchState.self, from: json)
            return WatchActiveAdjustment.active(tempTargets: [], overrides: state.overrides, now: chipNow)
        }
        var state = WatchState()
        state.overrides = [OverridePresets_(name: "custom", id: "a", until: until, description: "80%", unnamedPercentage: 80)]
        XCTAssertEqual(
            try active(JSONEncoder().encode(state)),
            [WatchActiveAdjustment(kind: .override, name: "custom", until: until, unnamedPercentage: 80)]
        )
        // an older phone app sends the name alone; a bad field reads as none
        for field in ["", #","unnamedPercentage":"x""#] {
            let override =
                #"{"name":"Sport","id":"a","description":"","until":\#(until.timeIntervalSinceReferenceDate)\#(field)}"#
            XCTAssertEqual(
                try active(Data(#"{"tempTargets":[],"overrides":[\#(override)]}"#.utf8)),
                [WatchActiveAdjustment(kind: .override, name: "Sport", until: until)]
            )
        }
    }

    // MARK: Metrics screens' type sizes

    /// The room under the glucose header and divider: plausible safe-area insets, the session dots' 14 pt and the
    /// header (glucose row, status line, divider) as drawn on 41 mm, scaled with the width; the metrics' side margins.
    private struct MetricsRoom {
        let name: String
        let width: CGFloat
        let height: CGFloat
        let captionHeight: CGFloat

        init(_ name: String, _ screenWidth: CGFloat, _ screenHeight: CGFloat, top: CGFloat, bottom: CGFloat) {
            let scale = WorkoutMetricsPage.scale(screenWidth: screenWidth)
            self.name = name
            width = screenWidth - 25 * scale
            height = screenHeight - top - bottom - 14 * scale - (20 + 47 * scale)
            captionHeight = 14 * scale
        }
    }

    private let metricsRooms = [
        MetricsRoom("40 mm", 162, 197, top: 28, bottom: 6),
        MetricsRoom("41 mm", 176, 215, top: 31, bottom: 7),
        MetricsRoom("42 mm", 187, 223, top: 31, bottom: 7),
        MetricsRoom("45 mm", 198, 242, top: 34, bottom: 8),
        MetricsRoom("46 mm", 208, 248, top: 35, bottom: 8),
        MetricsRoom("Ultra 3", 211, 257, top: 37, bottom: 9)
    ]

    // widths per point of type, roughly as SF Rounded semibold draws them
    private let shortTime: CGFloat = 2.6 // "42:17"
    private let longTime: CGFloat = 3.5 // "1:42:17"
    private let heartRate: CGFloat = 2.45 // heart and "148"
    private let heartRateUnit: CGFloat = 1.1 // " BPM"
    private let distance: CGFloat = 2.9 // "6.84 KM"
    private let pace: CGFloat = 3.07 // "5:58 /KM"
    private let steps: CGFloat = 5.07 // "12,345 STEPS"
    private let energy: CGFloat = 3.2 // "412 KCAL"

    func testFirstMetricsScreenFitsEveryWatch() {
        // time, heart rate under an hour; time, heart rate over an hour; the distance on both
        let expected: [(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)] = [
            (32.55, 19.53, 26.88, 16.13, 38.72),
            (35.36, 21.22, 29.21, 17.52, 38.72),
            (37.57, 22.54, 31.03, 18.62, 38.72),
            (39.78, 23.87, 32.86, 19.71, 38.72),
            (41.79, 25.08, 34.52, 20.71, 38.72),
            (42.40, 25.44, 35.02, 21.01, 38.72)
        ]
        for (room, sizes) in zip(metricsRooms, expected) {
            for time in [shortTime, longTime] {
                let fit = WorkoutNowFit(
                    width: room.width,
                    height: room.height,
                    time: time,
                    heartRate: heartRate,
                    heartRateUnit: heartRateUnit,
                    primary: distance
                )
                let unit = fit.showsHeartRateUnit ? heartRateUnit : 0
                let rowOne = fit.timeSize * (time + WorkoutMetricsFit.rowSpacing) + fit.heartRateSize * (heartRate + unit)
                XCTAssertLessThanOrEqual(rowOne, room.width + 0.001, room.name)
                XCTAssertLessThanOrEqual(fit.primarySize * distance, room.width + 0.001, room.name)
                XCTAssertLessThanOrEqual(fit.timeSize + fit.spacing + fit.primarySize, room.height + 0.001, room.name)
                XCTAssertGreaterThanOrEqual(fit.heartRateSize, WorkoutMetricsFit.minimumHeartRateRatio * fit.timeSize - 0.001)
                XCTAssertLessThan(fit.heartRateSize, fit.timeSize, room.name)
            }
            let short = WorkoutNowFit(
                width: room.width,
                height: room.height,
                time: shortTime,
                heartRate: heartRate,
                heartRateUnit: heartRateUnit,
                primary: distance
            )
            let long = WorkoutNowFit(
                width: room.width,
                height: room.height,
                time: longTime,
                heartRate: heartRate,
                heartRateUnit: heartRateUnit,
                primary: distance
            )
            XCTAssertEqual(short.timeSize, sizes.0, accuracy: 0.01, room.name)
            XCTAssertEqual(short.heartRateSize, sizes.1, accuracy: 0.01, room.name)
            XCTAssertEqual(long.timeSize, sizes.2, accuracy: 0.01, room.name)
            XCTAssertEqual(long.heartRateSize, sizes.3, accuracy: 0.01, room.name)
            // the distance keeps its size when the hours appear
            XCTAssertEqual(short.primarySize, sizes.4, accuracy: 0.01, room.name)
            XCTAssertEqual(long.primarySize, sizes.4, accuracy: 0.01, room.name)
        }
    }

    func testFirstMetricsScreenDropsTheUnitThenShrinksTheHeartRateThenTheTime() {
        func fit(_ width: CGFloat, time: CGFloat = 2.6) -> WorkoutNowFit {
            WorkoutNowFit(width: width, height: 96, time: time, heartRate: 2.45, heartRateUnit: 1.1, primary: 2.9)
        }
        // the height allows 44 for the time, 38.72 for the heart rate and the distance
        let wide = fit(300)
        XCTAssertEqual(wide.timeSize, 44, accuracy: 0.001)
        XCTAssertEqual(wide.heartRateSize, 38.72, accuracy: 0.001)
        XCTAssertTrue(wide.showsHeartRateUnit)
        // 44 × 2.8 + 38.72 × 3.55 = 260.7
        let noUnit = fit(250)
        XCTAssertEqual(noUnit.timeSize, 44, accuracy: 0.001)
        XCTAssertEqual(noUnit.heartRateSize, 38.72, accuracy: 0.001)
        XCTAssertFalse(noUnit.showsHeartRateUnit)
        // the heart rate shrinks into what the time leaves: (200 - 123.2) / 2.45
        let smaller = fit(200)
        XCTAssertEqual(smaller.timeSize, 44, accuracy: 0.001)
        XCTAssertEqual(smaller.heartRateSize, 31.347, accuracy: 0.001)
        // at 0.6 of the time the time shrinks with it: 151 / (2.8 + 0.6 × 2.45)
        let narrow = fit(151)
        XCTAssertEqual(narrow.timeSize, 35.363, accuracy: 0.001)
        XCTAssertEqual(narrow.heartRateSize, 21.218, accuracy: 0.001)
        // a long time still fits whole, with the heart rate beside it
        let long = fit(151, time: 3.5)
        XCTAssertEqual(long.timeSize * 3.7 + long.heartRateSize * 2.45, 151, accuracy: 0.001)
        XCTAssertEqual(long.heartRateSize, 0.6 * long.timeSize, accuracy: 0.001)
        XCTAssertEqual(long.primarySize, narrow.primarySize)
        // unmeasured widths do not limit
        let unmeasured = WorkoutNowFit(width: 151, height: 96, time: 0, heartRate: 0, heartRateUnit: 0, primary: 0)
        XCTAssertEqual(unmeasured.timeSize, 44, accuracy: 0.001)
        XCTAssertEqual(unmeasured.primarySize, 38.72, accuracy: 0.001)
    }

    func testElapsedTimeTemplateChangesOnlyWhenTheHoursAppear() {
        XCTAssertEqual(WorkoutMetricsFit.timeTemplate(elapsed: 0), "00:00")
        XCTAssertEqual(WorkoutMetricsFit.timeTemplate(elapsed: 3599), "00:00")
        XCTAssertEqual(WorkoutMetricsFit.timeTemplate(elapsed: 3600), "0:00:00")
    }

    func testThirdMetricsScreenFitsEveryWatchWithItsCaptions() {
        // three lines with two captions; without captions; two lines with two captions; without
        let expected: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
            (20.36, 27.41, 30.54, 43.43),
            (22.67, 29.78, 34.00, 44.00),
            (23.48, 31.64, 35.22, 44.00),
            (26.62, 33.51, 39.94, 44.00),
            (26.61, 35.20, 39.91, 44.00),
            (28.10, 35.71, 42.15, 44.00)
        ]
        for (room, sizes) in zip(metricsRooms, expected) {
            for (widths, captions, size) in [
                ([pace, steps, energy], 2, sizes.0),
                ([pace, steps, energy], 0, sizes.1),
                ([pace, energy], 2, sizes.2),
                ([pace, energy], 0, sizes.3)
            ] {
                let fit = WorkoutMetricLinesFit(
                    width: room.width,
                    height: room.height,
                    widths: widths,
                    captions: captions,
                    captionHeight: room.captionHeight
                )
                let label = "\(room.name), \(widths.count) lines, \(captions) captions"
                XCTAssertEqual(fit.size, size, accuracy: 0.01, label)
                // the normal case: every caption shows
                XCTAssertEqual(fit.showsCaptions, captions > 0, label)
                let lines = CGFloat(widths.count)
                let used = lines * fit.size + CGFloat(captions) * room.captionHeight + (lines - 1) * fit.spacing
                XCTAssertLessThanOrEqual(used, room.height + 0.001, label)
                XCTAssertLessThanOrEqual(fit.size * (widths.max() ?? 0), room.width + 0.001, label)
            }
        }
    }

    func testMetricsScreensFitEveryWatchAboveTheChips() {
        for room in metricsRooms {
            // the largest text size the screens allow: a chip, the gap over it and the header's growth
            let height = room.height - 28
            let now = WorkoutNowFit(
                width: room.width,
                height: height,
                time: shortTime,
                heartRate: heartRate,
                heartRateUnit: heartRateUnit,
                primary: distance
            )
            XCTAssertLessThanOrEqual(now.timeSize + now.spacing + now.primarySize, height + 0.001, room.name)
            XCTAssertGreaterThan(now.primarySize, 27, room.name)
            let more = WorkoutMetricLinesFit(
                width: room.width,
                height: height,
                widths: [pace, steps, energy],
                captions: 2,
                captionHeight: room.captionHeight
            )
            XCTAssertLessThanOrEqual(3 * more.size + 2 * more.spacing, height + 0.001, room.name)
            // 19.6 on 40 mm
            XCTAssertGreaterThan(more.size, 19, room.name)
            // the chart's screen has no divider: more than this
            XCTAssertGreaterThan(height, 58, room.name)
        }
    }

    func testThirdMetricsScreenDropsCaptionsOnlyWhereThatHelps() {
        // (60 - 28) / 3 = 10.67 with them, 20 without
        let short = WorkoutMetricLinesFit(width: 150, height: 60, widths: [3, 3, 3], captions: 2, captionHeight: 14)
        XCTAssertEqual(short, WorkoutMetricLinesFit(size: 20, showsCaptions: false, spacing: 0))
        // the width limits both to 12: the captions stay
        let narrow = WorkoutMetricLinesFit(width: 36, height: 80, widths: [3, 3, 3], captions: 2, captionHeight: 14)
        XCTAssertEqual(narrow.size, 12, accuracy: 0.001)
        XCTAssertTrue(narrow.showsCaptions)
        // one line takes the room up to the largest size; room left over goes between lines, at most 0.3 × the size
        let one = WorkoutMetricLinesFit(width: 150, height: 96, widths: [3], captions: 1, captionHeight: 14)
        XCTAssertEqual(one, WorkoutMetricLinesFit(size: 44, showsCaptions: true, spacing: 0))
        let two = WorkoutMetricLinesFit(width: 200, height: 120, widths: [3, 3], captions: 0, captionHeight: 14)
        XCTAssertEqual(two.size, 44, accuracy: 0.001)
        XCTAssertEqual(two.spacing, 13.2, accuracy: 0.001)
    }

    func testMetricsTopInsetIsTheClocksOnceAndNeverMore() {
        // nested pagers counting the clock twice: the window's room wins
        XCTAssertEqual(WorkoutMetricsPage.topInset(pageInset: 62, room: 31), 31)
        XCTAssertEqual(WorkoutMetricsPage.topInset(pageInset: 31, room: 31), 31)
        // never more than the page's own inset
        XCTAssertEqual(WorkoutMetricsPage.topInset(pageInset: 31, room: 40), 31)
        // a page already under the clock
        XCTAssertEqual(WorkoutMetricsPage.topInset(pageInset: 31, room: -4), 0)
        // until measured, the page's own
        XCTAssertEqual(WorkoutMetricsPage.topInset(pageInset: 31, room: nil), 31)
        // a page reporting no inset still stays under the clock
        XCTAssertEqual(WorkoutMetricsPage.topInset(pageInset: 0, room: 31), 31)
    }

    func testSummaryTiles() {
        XCTAssertEqual(WorkoutActivity.run.summaryMetrics, [.elapsed, .distance, .pace, .activeEnergy, .steps, .heartRate])
        XCTAssertEqual(WorkoutActivity.cycle.summaryMetrics, [.elapsed, .distance, .speed, .activeEnergy, .steps, .heartRate])
        XCTAssertEqual(WorkoutActivity.strength.summaryMetrics, [.elapsed, .activeEnergy, .steps, .heartRate])
        XCTAssertEqual(WorkoutActivity.other.summaryMetrics, [.elapsed, .activeEnergy, .steps, .heartRate])
        XCTAssertEqual(WorkoutActivity.poolSwim.summaryMetrics, [.elapsed, .distance, .activeEnergy, .heartRate])
    }

    func testLocation() {
        for activity in [WorkoutActivity.walk, .run, .cycle, .hike, .openWaterSwim] {
            XCTAssertEqual(activity.isOutdoor, true, "\(activity)")
        }
        // a treadmill or a trainer is configured as indoor: no GPS, indoor calorimetry
        for activity in [WorkoutActivity.strength, .indoorRun, .indoorCycle, .poolSwim] {
            XCTAssertEqual(activity.isOutdoor, false, "\(activity)")
        }
        XCTAssertNil(WorkoutActivity.other.isOutdoor)
    }

    func testSwimmingLocations() {
        XCTAssertEqual(WorkoutActivity.poolSwim.swimmingLocation, .pool)
        XCTAssertEqual(WorkoutActivity.openWaterSwim.swimmingLocation, .openWater)
        for activity in WorkoutActivity.allCases where activity != .poolSwim && activity != .openWaterSwim {
            XCTAssertNil(activity.swimmingLocation, "\(activity)")
            XCTAssertTrue(activity.showsSteps, "\(activity)")
        }
        XCTAssertFalse(WorkoutActivity.poolSwim.showsSteps)
    }

    func testActivityRawValuesStayWireCompatible() {
        for (activity, raw) in [
            (WorkoutActivity.walk, "walk"),
            (.run, "run"),
            (.cycle, "cycle"),
            (.hike, "hike"),
            (.strength, "strength"),
            (.other, "other")
        ]
        {
            XCTAssertEqual(activity.rawValue, raw)
        }
        XCTAssertEqual(WorkoutActivity.allCases.count, Set(WorkoutActivity.allCases.map(\.title)).count)
    }

    func testTypeListHasTheLastStartedFirst() throws {
        XCTAssertEqual(WorkoutActivity.ordered(lastUsed: nil), WorkoutActivity.allCases)
        let ordered = WorkoutActivity.ordered(lastUsed: .poolSwim)
        XCTAssertEqual(ordered.first, .poolSwim)
        XCTAssertEqual(Array(ordered.dropFirst()), WorkoutActivity.allCases.filter { $0 != .poolSwim })
        try withDefaults("WatchWorkoutModelTests.lastActivity") { defaults in
            XCTAssertNil(WorkoutActivity.lastUsed(in: defaults))
            WorkoutActivity.hike.storeAsLastUsed(in: defaults)
            XCTAssertEqual(WorkoutActivity.lastUsed(in: defaults), .hike)
        }
    }

    func testPoolLengthLastChosenFirstAndStored() throws {
        XCTAssertEqual(WorkoutPoolLength.ordered(last: nil), [.meters25, .meters50, .yards25])
        XCTAssertEqual(WorkoutPoolLength.ordered(last: .yards25), [.yards25, .meters25, .meters50])
        XCTAssertEqual(WorkoutPoolLength.yards25.length, 25)
        XCTAssertTrue(WorkoutPoolLength.yards25.isYards)
        XCTAssertEqual(WorkoutPoolLength.meters50.length, 50)
        XCTAssertFalse(WorkoutPoolLength.meters50.isYards)
        try withDefaults("WatchWorkoutModelTests.poolLength") { defaults in
            XCTAssertNil(WorkoutPoolLength.stored(in: defaults))
            WorkoutPoolLength.meters50.store(in: defaults)
            XCTAssertEqual(WorkoutPoolLength.stored(in: defaults), .meters50)
        }
    }

    func testHapticsWhenASessionStartsResumesPausesOrEnds() {
        XCTAssertEqual(WorkoutHaptic(from: .starting, to: .running), .start)
        XCTAssertEqual(WorkoutHaptic(from: .paused, to: .running), .start)
        XCTAssertEqual(WorkoutHaptic(from: .running, to: .paused), .stop)
        XCTAssertEqual(WorkoutHaptic(from: .running, to: .ending), .stop)
        XCTAssertEqual(WorkoutHaptic(from: .paused, to: .ending), .stop)
        // a recovered session, a failed start and the end of saving are silent
        XCTAssertNil(WorkoutHaptic(from: .idle, to: .running))
        XCTAssertNil(WorkoutHaptic(from: .idle, to: .paused))
        XCTAssertNil(WorkoutHaptic(from: .idle, to: .starting))
        XCTAssertNil(WorkoutHaptic(from: .starting, to: .idle))
        XCTAssertNil(WorkoutHaptic(from: .ending, to: .idle))
        XCTAssertNil(WorkoutHaptic(from: .idle, to: .ending))
        XCTAssertNil(WorkoutHaptic(from: .ending, to: .running))
    }

    // MARK: Glance rows

    private func snapshot(bg: String, direction: String?, change: String, glucoseDate: Date) -> ComplicationSnapshot {
        ComplicationSnapshot(
            bg: bg,
            direction: direction,
            change: change,
            iob: "1.2",
            cob: "10",
            eventual: "110",
            glucose: 120,
            glucoseDate: glucoseDate,
            loopDate: glucoseDate,
            mmol: false,
            readings: nil,
            predictions: nil,
            lowThreshold: 70,
            highThreshold: 180,
            sentAt: glucoseDate,
            nextPlannedPush: nil
        )
    }

    func testGlanceFromTheStateUsesAPointAndRejectsThePhonesNoReading() throws {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let glance = try XCTUnwrap(WatchGlucoseGlance(glucose: "6,4", trend: "↗︎", delta: "+0,3", date: date))
        XCTAssertEqual(glance.value, "6.4")
        XCTAssertEqual(glance.delta, "+0.3")
        XCTAssertEqual(glance.trend, "↗︎")
        XCTAssertTrue(glance.isReading)
        // the phone without readings, the old cold-launch values, a missing date
        XCTAssertNil(WatchGlucoseGlance(glucose: "--", trend: "--", delta: "--", date: .distantPast))
        XCTAssertNil(WatchGlucoseGlance(glucose: "--", trend: "", delta: "--", date: nil))
        XCTAssertNil(WatchGlucoseGlance(glucose: "?", trend: "?", delta: "?", date: date))
        XCTAssertNil(WatchGlucoseGlance(glucose: "112", trend: "→", delta: "+1", date: nil))
        XCTAssertNil(WatchGlucoseGlance(glucose: "112", trend: "→", delta: "+1", date: .distantPast))
        let noTrend = try XCTUnwrap(WatchGlucoseGlance(glucose: "112", trend: "--", delta: "?", date: date))
        XCTAssertNil(noTrend.trend)
        XCTAssertNil(noTrend.delta)
    }

    func testMmolDeltaAlwaysHasOneDecimalWhicheverSource() throws {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        func delta(_ glucose: String, _ delta: String) throws -> String? {
            try XCTUnwrap(WatchGlucoseGlance(glucose: glucose, trend: "→", delta: delta, date: date)).delta
        }
        // the phone state's mmol/L delta drops a trailing zero, the snapshot's keeps it
        XCTAssertEqual(try delta("6.4", "+1"), "+1.0")
        XCTAssertEqual(try delta("6,4", "0"), "0.0")
        XCTAssertEqual(try delta("6.4", "+0"), "+0.0")
        XCTAssertEqual(try delta("6.4", "-0,3"), "-0.3")
        XCTAssertEqual(try delta("6.4", "+0.0"), "+0.0")
        // mg/dL stays whole
        XCTAssertEqual(try delta("120", "+5"), "+5")
        XCTAssertEqual(try delta("120", "0"), "0")
        let snapshotGlance = WatchGlucoseGlance(snapshot: snapshot(bg: "6.4", direction: "→", change: "+1.0", glucoseDate: date))
        XCTAssertEqual(snapshotGlance?.delta, "+1.0")
    }

    func testGlanceRowsShowTheDeltaOnlyWhenTheSettingIsOn() throws {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let glance = try XCTUnwrap(WatchGlucoseGlance(glucose: "6.4", trend: "→", delta: "+0.3", date: date))
        XCTAssertEqual(glance.shownDelta(true), "+0.3")
        XCTAssertNil(glance.shownDelta(false))
        var state = WatchState()
        XCTAssertNil(glance.shownDelta(state.showsDelta))
        state.showDelta = true
        XCTAssertEqual(glance.shownDelta(state.showsDelta), "+0.3")
        XCTAssertNil(WatchGlucoseGlance.none.shownDelta(true))
    }

    func testPlaceholderIsNotAReading() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let placeholder = WatchGlucoseGlance.newest(nil, nil)
        XCTAssertEqual(placeholder, .none)
        XCTAssertEqual(placeholder.value, "--")
        XCTAssertFalse(placeholder.isReading)
        XCTAssertEqual(placeholder.freshness(at: now), .none)
        XCTAssertEqual(placeholder.ageText(at: now), "")
        XCTAssertNil(placeholder.ageMinutes(at: now))
        XCTAssertNil(placeholder.visibleTrend(at: now))
    }

    func testGlanceTakesTheNewerOfStateAndSnapshotTheStateWinningATie() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let state = WatchGlucoseGlance(glucose: "120", trend: "→", delta: "+1", date: t0)
        let older = WatchGlucoseGlance(snapshot: snapshot(bg: "118", direction: "↘︎", change: "-2", glucoseDate: t0 - 300))
        let newer = WatchGlucoseGlance(snapshot: snapshot(bg: "125", direction: "↗︎", change: "+5", glucoseDate: t0 + 300))
        let same = WatchGlucoseGlance(snapshot: snapshot(bg: "121", direction: "→", change: "+2", glucoseDate: t0))
        XCTAssertEqual(WatchGlucoseGlance.newest(state, older).value, "120")
        XCTAssertEqual(WatchGlucoseGlance.newest(state, newer).value, "125")
        XCTAssertEqual(WatchGlucoseGlance.newest(state, same).value, "120")
        // before the first state: the stored snapshot, with its own date
        let launch = WatchGlucoseGlance.newest(nil, older)
        XCTAssertEqual(launch.value, "118")
        XCTAssertEqual(launch.delta, "-2")
        XCTAssertEqual(launch.date, t0 - 300)
    }

    func testReadingAgeAndStaleness() throws {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let glance = try XCTUnwrap(WatchGlucoseGlance(glucose: "120", trend: "→", delta: "+1", date: date))
        func at(_ seconds: TimeInterval) -> Date { date.addingTimeInterval(seconds) }

        XCTAssertEqual(glance.ageText(at: at(0)), "now")
        XCTAssertEqual(glance.ageText(at: at(59)), "1 min")
        XCTAssertEqual(glance.ageText(at: at(-30)), "now")
        XCTAssertEqual(glance.ageText(at: at(5 * 60 + 30)), "5 min")
        XCTAssertEqual(glance.ageText(at: at(59 * 60 + 58)), "59 min")
        XCTAssertEqual(glance.ageText(at: at(2 * 60 * 60 + 600)), "2 h")
        XCTAssertEqual(glance.ageText(at: at(3 * 24 * 60 * 60)), "3 d")

        // one CGM cycle plus a grace minute, as the complication
        XCTAssertEqual(glance.freshness(at: at(5 * 60 + 58)), .fresh)
        XCTAssertEqual(glance.freshness(at: at(6 * 60)), .stale)
        XCTAssertEqual(glance.visibleTrend(at: at(14 * 60 + 58)), "→")
        XCTAssertEqual(glance.freshness(at: at(15 * 60)), .old)
        XCTAssertNil(glance.visibleTrend(at: at(15 * 60)))
    }

    func testLoopStatusAndMinutes() {
        let loop = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(WatchLoopStatus(lastLoop: nil, now: loop), .none)
        XCTAssertEqual(WatchLoopStatus(lastLoop: .distantPast, now: loop), .none)
        XCTAssertEqual(WatchLoopStatus(lastLoop: loop, now: loop.addingTimeInterval(5 * 60 + 30)), .fresh)
        XCTAssertEqual(WatchLoopStatus(lastLoop: loop, now: loop.addingTimeInterval(5 * 60 + 31)), .late)
        XCTAssertEqual(WatchLoopStatus(lastLoop: loop, now: loop.addingTimeInterval(10 * 60 + 30)), .late)
        XCTAssertEqual(WatchLoopStatus(lastLoop: loop, now: loop.addingTimeInterval(10 * 60 + 31)), .stale)

        XCTAssertNil(WatchLoopStatus.minutes(lastLoop: nil, now: loop))
        XCTAssertEqual(WatchLoopStatus.minutes(lastLoop: loop, now: loop), 0)
        XCTAssertEqual(WatchLoopStatus.minutes(lastLoop: loop, now: loop.addingTimeInterval(59)), 0)
        XCTAssertEqual(WatchLoopStatus.minutes(lastLoop: loop, now: loop.addingTimeInterval(150)), 2)
        // no "1m" right after a loop: the first minute shows the symbol alone
        XCTAssertNil(WatchLoopStatus.ageText(lastLoop: loop, now: loop.addingTimeInterval(59), placeholder: "--"))
        XCTAssertEqual(WatchLoopStatus.ageText(lastLoop: loop, now: loop.addingTimeInterval(60), placeholder: "--"), "1m")
        XCTAssertEqual(WatchLoopStatus.ageText(lastLoop: nil, now: loop, placeholder: "--"), "--")
        XCTAssertNil(WatchLoopStatus.minutes(lastLoop: loop, now: loop.addingTimeInterval(25 * 60 * 60)))
    }

    func testActiveTempTargetThenOverrideWithTheirRemainingTime() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let targets = [
            TempTargetWatchPreset(name: "Eating soon", id: "a", description: "", until: nil),
            TempTargetWatchPreset(name: "Exercise", id: "b", description: "", until: now.addingTimeInterval(48 * 60))
        ]
        let overrides = [
            OverridePresets_(name: "Expired", id: "c", until: now.addingTimeInterval(-1), description: ""),
            OverridePresets_(name: "Sport", id: "d", until: .distantFuture, description: "")
        ]
        XCTAssertEqual(
            WatchActiveAdjustment.active(tempTargets: targets, overrides: overrides, now: now),
            [
                WatchActiveAdjustment(kind: .tempTarget, name: "Exercise", until: now.addingTimeInterval(48 * 60)),
                WatchActiveAdjustment(kind: .override, name: "Sport", until: .distantFuture)
            ]
        )
        XCTAssertEqual(WatchActiveAdjustment.active(tempTargets: [], overrides: [], now: now), [])
        // ended at `now`
        XCTAssertEqual(
            WatchActiveAdjustment.active(tempTargets: [targets[1]], overrides: [], now: now.addingTimeInterval(48 * 60)),
            []
        )

        XCTAssertEqual(WatchActiveAdjustment.remainingText(until: now.addingTimeInterval(1), now: now), "1m")
        XCTAssertEqual(WatchActiveAdjustment.remainingText(until: now.addingTimeInterval(47 * 60 + 1), now: now), "48m")
        XCTAssertEqual(WatchActiveAdjustment.remainingText(until: now.addingTimeInterval(65 * 60), now: now), "1h 05m")
        XCTAssertEqual(WatchActiveAdjustment.remainingText(until: now.addingTimeInterval(48 * 60 * 60), now: now), "48h 00m")
        XCTAssertEqual(WatchActiveAdjustment.remainingText(until: .distantFuture, now: now), "> 48h")
    }

    // MARK: Pages and state requests

    func testThreeIdlePagesAreAlwaysThere() {
        XCTAssertEqual(WatchPage.allCases, [.main, .treatments, .workouts])
    }

    func testSessionRootWhileASessionRunsIsPausedOrEnds() {
        XCTAssertEqual(WatchRoot(phase: .idle), .idle)
        // a start in progress stays on the pages, with the tapped row's progress
        XCTAssertEqual(WatchRoot(phase: .starting), .idle)
        for phase in [WorkoutPhase.running, .paused, .ending] {
            XCTAssertEqual(WatchRoot(phase: phase), .session, "\(phase)")
        }
    }

    func testSummaryCoversTheIdlePagesOnceTheSessionIsOver() {
        XCTAssertTrue(WatchRoot.showsSummary(phase: .idle, hasSummary: true))
        XCTAssertFalse(WatchRoot.showsSummary(phase: .idle, hasSummary: false))
        for phase in [WorkoutPhase.starting, .running, .paused, .ending] {
            XCTAssertFalse(WatchRoot.showsSummary(phase: phase, hasSummary: true), "\(phase)")
        }
    }

    func testMainPageContentForChartOnAndOff() {
        XCTAssertEqual(MainPageContent(showsChart: true), .chart)
        XCTAssertEqual(MainPageContent(showsChart: false), .classic)
    }

    func testOnlyTheClassicFirstPageHasActionButtons() {
        XCTAssertTrue(MainPageContent.classic.showsActionButtons)
        XCTAssertFalse(MainPageContent.chart.showsActionButtons)
    }

    func testSessionPagesOpenOnTheMetricsAndPausingResumingOrEndingReturnsThere() {
        XCTAssertEqual(WorkoutSessionPage.allCases, [.controls, .metrics, .nowPlaying])
        for selected in WorkoutSessionPage.allCases {
            // started from the list or the Action button, or recovered
            XCTAssertEqual(WorkoutSessionPage.selection(selected, from: .starting, to: .running), .metrics)
            XCTAssertEqual(WorkoutSessionPage.selection(selected, from: .idle, to: .running), .metrics)
            XCTAssertEqual(WorkoutSessionPage.selection(selected, from: .idle, to: .paused), .metrics)
            XCTAssertEqual(WorkoutSessionPage.selection(selected, from: .running, to: .paused), .metrics)
            XCTAssertEqual(WorkoutSessionPage.selection(selected, from: .paused, to: .running), .metrics)
            XCTAssertEqual(WorkoutSessionPage.selection(selected, from: .running, to: .ending), .metrics)
            XCTAssertEqual(WorkoutSessionPage.selection(selected, from: .paused, to: .ending), .metrics)
        }
    }

    func testSessionPageIsKeptOtherwise() {
        for selected in WorkoutSessionPage.allCases {
            XCTAssertEqual(WorkoutSessionPage.selection(selected, from: .running, to: .running), selected)
            XCTAssertEqual(WorkoutSessionPage.selection(selected, from: .idle, to: .starting), selected)
            XCTAssertEqual(WorkoutSessionPage.selection(selected, from: .starting, to: .idle), selected)
            XCTAssertEqual(WorkoutSessionPage.selection(selected, from: .ending, to: .idle), selected)
        }
    }

    func testStartingEndingAndEndedSelectTheFirstPage() {
        for selected in WatchPage.allCases {
            // started from the list or the Action button, or recovered
            XCTAssertEqual(WatchPage.selection(selected, from: .starting, to: .running), .main)
            XCTAssertEqual(WatchPage.selection(selected, from: .idle, to: .running), .main)
            XCTAssertEqual(WatchPage.selection(selected, from: .idle, to: .paused), .main)
            // ended from the controls, the Action button or outside
            XCTAssertEqual(WatchPage.selection(selected, from: .running, to: .ending), .main)
            XCTAssertEqual(WatchPage.selection(selected, from: .paused, to: .ending), .main)
            XCTAssertEqual(WatchPage.selection(selected, from: .idle, to: .ending), .main)
            XCTAssertEqual(WatchPage.selection(selected, from: .ending, to: .idle), .main)
        }
    }

    func testPausingResumingAndAFailedStartKeepTheSelection() {
        for selected in WatchPage.allCases {
            XCTAssertEqual(WatchPage.selection(selected, from: .running, to: .paused), selected)
            XCTAssertEqual(WatchPage.selection(selected, from: .paused, to: .running), selected)
            XCTAssertEqual(WatchPage.selection(selected, from: .idle, to: .starting), selected)
            XCTAssertEqual(WatchPage.selection(selected, from: .starting, to: .idle), selected)
        }
    }

    func testEntryScreenFollowsTheFlagsBolusFirst() {
        XCTAssertNil(WatchEntryScreen(carbs: false, tempTargets: false, overrides: false, bolus: false))
        XCTAssertEqual(WatchEntryScreen(carbs: true, tempTargets: false, overrides: false, bolus: false), .carbs)
        XCTAssertEqual(WatchEntryScreen(carbs: false, tempTargets: true, overrides: false, bolus: false), .tempTargets)
        XCTAssertEqual(WatchEntryScreen(carbs: false, tempTargets: false, overrides: true, bolus: false), .overrides)
        XCTAssertEqual(WatchEntryScreen(carbs: false, tempTargets: false, overrides: false, bolus: true), .bolus)
        // the bolus screen after carbs
        XCTAssertEqual(WatchEntryScreen(carbs: true, tempTargets: false, overrides: false, bolus: true), .bolus)
    }

    func testActionButtonStartReadsOnlyTheTypesOfItsActivity() {
        // what an Action-button start of a non-swim asks about is exactly what the app asked before swims existed,
        // so an update does not turn it into an authorization request it cannot show
        let beforeSwims: Set<WorkoutHealthRead> = [
            .heartRate, .activeEnergy, .distanceWalkingRunning, .distanceCycling, .stepCount
        ]
        for activity in WorkoutActivity.allCases where activity.swimmingLocation == nil {
            XCTAssertEqual(WorkoutHealthRead.types(for: activity), beforeSwims, "\(activity)")
        }
        XCTAssertEqual(WorkoutHealthRead.types(for: .poolSwim), Set(WorkoutHealthRead.allCases))
        XCTAssertEqual(WorkoutHealthRead.types(for: .openWaterSwim), Set(WorkoutHealthRead.allCases))
    }

    func testPhasesThatRecordAndThatShowTheWorkoutScreen() {
        XCTAssertFalse(WorkoutPhase.idle.isRecording)
        XCTAssertFalse(WorkoutPhase.starting.isRecording)
        XCTAssertTrue(WorkoutPhase.running.isRecording)
        XCTAssertTrue(WorkoutPhase.paused.isRecording)
        XCTAssertFalse(WorkoutPhase.ending.isRecording)

        XCTAssertFalse(WorkoutPhase.idle.isSessionActive)
        XCTAssertFalse(WorkoutPhase.starting.isSessionActive)
        XCTAssertTrue(WorkoutPhase.running.isSessionActive)
        XCTAssertTrue(WorkoutPhase.paused.isSessionActive)
        XCTAssertTrue(WorkoutPhase.ending.isSessionActive)
    }

    // MARK: Steps

    func testTodayStepsPreferThePedometerAndFallBackToHealth() {
        let today = Date(timeIntervalSince1970: 1_800_000_000)
        let pedometer = DayStepCount(day: today, steps: 4200)
        let health = DayStepCount(day: today, steps: 3900)
        XCTAssertEqual(TodaySteps.value(pedometer: pedometer, health: health, today: today), 4200)
        XCTAssertEqual(TodaySteps.value(pedometer: nil, health: health, today: today), 3900)
        XCTAssertEqual(TodaySteps.value(pedometer: pedometer, health: nil, today: today), 4200)
        XCTAssertNil(TodaySteps.value(pedometer: nil, health: nil, today: today))
    }

    func testTodayStepsIgnoreAnotherDaysCount() {
        let yesterday = Date(timeIntervalSince1970: 1_800_000_000)
        let today = yesterday.addingTimeInterval(24 * 60 * 60)
        let oldPedometer = DayStepCount(day: yesterday, steps: 12000)
        XCTAssertNil(TodaySteps.value(pedometer: oldPedometer, health: nil, today: today))
        XCTAssertEqual(
            TodaySteps.value(pedometer: oldPedometer, health: DayStepCount(day: today, steps: 15), today: today),
            15
        )
        XCTAssertNil(
            TodaySteps.value(pedometer: oldPedometer, health: DayStepCount(day: yesterday, steps: 11000), today: today)
        )
    }

    func testStateRequestsEveryTenSecondsOrEveryMinuteWithTheWristDown() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(WatchStateRequestSchedule.isDue(now: t0, lastRequest: nil, isLuminanceReduced: true))
        XCTAssertTrue(WatchStateRequestSchedule.isDue(
            now: t0.addingTimeInterval(9.95),
            lastRequest: t0,
            isLuminanceReduced: false
        ))
        XCTAssertFalse(WatchStateRequestSchedule.isDue(now: t0.addingTimeInterval(5), lastRequest: t0, isLuminanceReduced: false))
        XCTAssertFalse(WatchStateRequestSchedule.isDue(now: t0.addingTimeInterval(30), lastRequest: t0, isLuminanceReduced: true))
        XCTAssertTrue(WatchStateRequestSchedule.isDue(now: t0.addingTimeInterval(60), lastRequest: t0, isLuminanceReduced: true))
    }

    // MARK: Clock

    func testElapsedTimeExcludesPauses() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var clock = WorkoutClock.stopped
        XCTAssertEqual(clock.elapsed(at: t0), 0)

        clock.resume(at: t0)
        XCTAssertEqual(clock.elapsed(at: t0.addingTimeInterval(60)), 60)
        clock.pause(at: t0.addingTimeInterval(100))
        XCTAssertFalse(clock.isRunning)
        XCTAssertEqual(clock.elapsed(at: t0.addingTimeInterval(500)), 100)

        // a repeated pause or resume does not move the clock
        clock.pause(at: t0.addingTimeInterval(600))
        clock.resume(at: t0.addingTimeInterval(1000))
        clock.resume(at: t0.addingTimeInterval(1010))
        XCTAssertEqual(clock.elapsed(at: t0.addingTimeInterval(1030)), 130)
        // a date before the resume does not go negative
        XCTAssertEqual(clock.elapsed(at: t0.addingTimeInterval(900)), 100)
    }

    func testElapsedFormatting() {
        XCTAssertEqual(WorkoutFormatter.elapsed(0, showsSeconds: true), "0:00")
        XCTAssertEqual(WorkoutFormatter.elapsed(65.9, showsSeconds: true), "1:05")
        XCTAssertEqual(WorkoutFormatter.elapsed(3723, showsSeconds: true), "1:02:03")
        XCTAssertEqual(WorkoutFormatter.elapsed(-5, showsSeconds: true), "0:00")
        XCTAssertEqual(WorkoutFormatter.elapsed(725, showsSeconds: false), "12m")
        XCTAssertEqual(WorkoutFormatter.elapsed(3723, showsSeconds: false), "1h 02m")
    }

    // MARK: Units and formatting

    func testDistanceUnitFollowsTheLocale() {
        XCTAssertEqual(WorkoutDistanceUnit(locale: Locale(identifier: "de_DE")), .kilometers)
        XCTAssertEqual(WorkoutDistanceUnit(locale: Locale(identifier: "en_US")), .miles)
        XCTAssertEqual(WorkoutDistanceUnit(locale: Locale(identifier: "en_GB")), .miles)
        XCTAssertEqual(WorkoutFormatter(locale: Locale(identifier: "fr_FR")).unit, .kilometers)
    }

    func testDistanceFormatting() {
        XCTAssertEqual(metric.distance(2351), "2.35 km")
        // rounded down
        XCTAssertEqual(metric.distance(999), "0.99 km")
        XCTAssertEqual(imperial.distance(1609.344 * 3.5 + 1), "3.50 mi")
        XCTAssertEqual(imperial.distance(1609.344 * 3.5 - 1), "3.49 mi")
        XCTAssertEqual(metric.distance(0), "0.00 km")
        XCTAssertEqual(metric.distance(nil), "--")
        let german = WorkoutFormatter(unit: .kilometers, locale: Locale(identifier: "de_DE"))
        XCTAssertEqual(german.distance(2351), "2,35 km")
    }

    func testPaceFormatting() {
        XCTAssertEqual(metric.pace(meters: 1000, seconds: 485), "8:05 /km")
        XCTAssertEqual(metric.pace(meters: 5000, seconds: 1500), "5:00 /km")
        XCTAssertEqual(imperial.pace(meters: 1609.344, seconds: 600), "10:00 /mi")
        XCTAssertEqual(imperial.pace(meters: 1000, seconds: 300), "8:03 /mi")
        // too little distance or an absurdly slow pace
        XCTAssertEqual(metric.pace(meters: 5, seconds: 60), "--")
        XCTAssertEqual(metric.pace(meters: nil, seconds: 60), "--")
        XCTAssertEqual(metric.pace(meters: 100, seconds: 0), "--")
        XCTAssertEqual(metric.pace(meters: 10, seconds: 3600), "--")
    }

    func testSpeedFormatting() {
        XCTAssertEqual(metric.speed(meters: 10000, seconds: 1800), "20.0 km/h")
        XCTAssertEqual(imperial.speed(meters: 1609.344 * 15, seconds: 3600), "15.0 mph")
        XCTAssertEqual(metric.speed(meters: nil, seconds: 60), "--")
        XCTAssertEqual(metric.speed(meters: 1000, seconds: 0), "--")
    }

    func testRateUsesTheElapsedTimeOfTheMetrics() {
        let metrics = WorkoutMetrics(heartRate: 120, activeEnergy: 50, distance: 2000, steps: 2500, elapsed: 600)
        XCTAssertEqual(metric.rate(.pace, metrics: metrics), "5:00 /km")
        XCTAssertEqual(metric.rate(.speed, metrics: metrics), "12.0 km/h")
        XCTAssertEqual(metric.rate(.steps, metrics: metrics), "--")
    }

    func testEnergyStepsAndHeartRateFormatting() {
        XCTAssertEqual(metric.energy(123.6), "124 kcal")
        XCTAssertEqual(metric.energy(nil), "--")
        XCTAssertEqual(metric.steps(1234.2), "1,234")
        XCTAssertEqual(metric.steps(nil), "--")
        XCTAssertEqual(metric.heartRate(127.6), "128")
        XCTAssertEqual(metric.heartRate(0), "--")
        XCTAssertEqual(metric.heartRate(nil), "--")
    }

    func testValuesWithoutUnits() {
        XCTAssertEqual(metric.distanceValue(2351), "2.35")
        XCTAssertEqual(metric.distanceValue(nil), "--")
        XCTAssertEqual(metric.paceValue(meters: 1000, seconds: 485), "8:05")
        XCTAssertEqual(metric.paceValue(meters: 5, seconds: 60), "--")
        XCTAssertEqual(metric.speedValue(meters: 10000, seconds: 1800), "20.0")
        XCTAssertEqual(metric.speedValue(meters: nil, seconds: 60), "--")
        XCTAssertEqual(metric.energyValue(123.6), "124")
        XCTAssertEqual(metric.energyValue(nil), "--")
        // the placeholder never carries a unit
        XCTAssertEqual(metric.energy(-1), "--")
        XCTAssertEqual(metric.speed(meters: 1000, seconds: 0), "--")
    }

    func testTileTexts() {
        let values = WorkoutMetrics(heartRate: 127.6, activeEnergy: 80.4, distance: 2000, steps: 2500, elapsed: 600)
        XCTAssertEqual(metric.tile(.elapsed, metrics: values), WorkoutTileText(value: "10:00", caption: "Time"))
        XCTAssertEqual(metric.tile(.heartRate, metrics: values), WorkoutTileText(value: "128", caption: "bpm"))
        XCTAssertEqual(metric.tile(.distance, metrics: values), WorkoutTileText(value: "2.00", caption: "km"))
        XCTAssertEqual(metric.tile(.pace, metrics: values), WorkoutTileText(value: "5:00", caption: "/km"))
        XCTAssertEqual(metric.tile(.speed, metrics: values), WorkoutTileText(value: "12.0", caption: "km/h"))
        XCTAssertEqual(metric.tile(.activeEnergy, metrics: values), WorkoutTileText(value: "80", caption: "kcal"))
        XCTAssertEqual(metric.tile(.steps, metrics: values), WorkoutTileText(value: "2,500", caption: "steps"))
        XCTAssertEqual(imperial.tile(.pace, metrics: values).caption, "/mi")
        XCTAssertEqual(imperial.tile(.speed, metrics: values).caption, "mph")

        XCTAssertEqual(
            metric.tile(.elapsed, metrics: values, isSummary: true),
            WorkoutTileText(value: "10:00", caption: "Duration")
        )
        XCTAssertEqual(metric.tile(.heartRate, metrics: values, isSummary: true).caption, "avg bpm")
        XCTAssertEqual(metric.tile(.heartRate, metrics: .empty), WorkoutTileText(value: "--", caption: "bpm"))
    }

    // MARK: Summary

    private func summary(_ activity: WorkoutActivity) -> WorkoutSummary {
        WorkoutSummary(
            activity: activity,
            duration: 1800,
            distance: 5000,
            activeEnergy: 320.4,
            steps: 5600,
            averageHeartRate: 142.4,
            glucoseAtStart: WorkoutGlucoseReading(glucose: "7.2", trend: "↘"),
            glucoseAtEnd: WorkoutGlucoseReading(glucose: "5.9", trend: "→")
        )
    }

    func testSummaryValuesAndAverages() {
        let run = summary(.run)
        XCTAssertEqual(run.tiles, WorkoutActivity.run.summaryMetrics)
        XCTAssertEqual(
            run.metrics,
            WorkoutMetrics(heartRate: 142.4, activeEnergy: 320.4, distance: 5000, steps: 5600, elapsed: 1800)
        )
        let texts = run.tiles.map { metric.tile($0, metrics: run.metrics, isSummary: true).value }
        // duration, distance, average pace over the duration, energy, steps, average heart rate
        XCTAssertEqual(texts, ["30:00", "5.00", "6:00", "320", "5,600", "142"])

        let cycle = summary(.cycle)
        XCTAssertEqual(metric.tile(.speed, metrics: cycle.metrics, isSummary: true).value, "10.0")
    }

    func testSummaryOfATypeWithoutDistance() {
        let strength = summary(.strength)
        XCTAssertNil(strength.metrics.distance)
        let texts = strength.tiles.map { metric.tile($0, metrics: strength.metrics, isSummary: true).value }
        XCTAssertEqual(texts, ["30:00", "320", "5,600", "142"])
    }

    func testSummaryWithoutValues() {
        let empty = WorkoutSummary(activity: .walk, duration: 0)
        let texts = empty.tiles.map { metric.tile($0, metrics: empty.metrics, isSummary: true).value }
        XCTAssertEqual(texts, ["0:00", "--", "--", "--", "--", "--"])
        XCTAssertNil(empty.glucoseAtStart)
        XCTAssertNil(empty.glucoseAtEnd)
    }

    func testGlucoseReadingAsTheWatchShowsIt() {
        XCTAssertEqual(
            WorkoutGlucoseReading(glucose: "6.4", trend: "↗", isReceived: true),
            WorkoutGlucoseReading(glucose: "6.4", trend: "↗")
        )
        // before the first state from the phone the placeholder is not a reading
        XCTAssertNil(WorkoutGlucoseReading(glucose: "00", trend: "→", isReceived: false))
        XCTAssertNil(WorkoutGlucoseReading(glucose: "?", trend: "?", isReceived: true))
        XCTAssertNil(WorkoutGlucoseReading(glucose: "", trend: "→", isReceived: true))
        XCTAssertNil(WorkoutGlucoseReading(glucose: "112", trend: "?", isReceived: true)?.trend)
        XCTAssertNil(WorkoutGlucoseReading(glucose: "112", trend: nil, isReceived: true)?.trend)
        XCTAssertEqual(WorkoutGlucoseReading(glucose: "112", trend: "", isReceived: true)?.glucose, "112")
        // the phone's "no reading"
        XCTAssertNil(WorkoutGlucoseReading(glucose: "--", trend: "--", isReceived: true))
        XCTAssertNil(WorkoutGlucoseReading(glucose: "112", trend: "--", isReceived: true)?.trend)
    }

    func testSummaryGlucoseIsTheSessionsReadingsOldestFirst() {
        let start = Date(timeIntervalSinceReferenceDate: 10000)
        let readings = ComplicationSnapshot.Series(
            dates: [600, 300, 0, -300].map { start.addingTimeInterval($0) },
            values: [95, 160, 120, 200]
        )
        let span = WorkoutGlucoseSpan(readings: readings, from: start, to: start.addingTimeInterval(400))
        XCTAssertEqual(span.points.map(\.glucose), [120, 160])
        XCTAssertEqual(span.low, 120)
        XCTAssertEqual(span.high, 160)
        XCTAssertTrue(WorkoutGlucoseSpan(readings: readings, from: nil, to: start).points.isEmpty)
        XCTAssertTrue(WorkoutGlucoseSpan(readings: nil, from: start, to: start).points.isEmpty)
        XCTAssertNil(WorkoutGlucoseSpan(readings: readings, from: start, to: start.addingTimeInterval(-1)).low)
        XCTAssertEqual(WorkoutGlucoseSpan.text(104, mmol: false), "104")
        XCTAssertEqual(WorkoutGlucoseSpan.text(104, mmol: true), "5.8")
    }

    func testGlucoseRangeAgainstTheThresholds() {
        func range(_ value: String, mmol: Bool = false) -> WatchGlucoseGlance.Range? {
            WatchGlucoseGlance(value: value, trend: nil, delta: nil, date: Date())
                .range(lowThreshold: 70, highThreshold: 180, mmol: mmol)
        }
        XCTAssertEqual(range("69"), .low)
        XCTAssertEqual(range("70"), .inRange)
        XCTAssertEqual(range("180"), .inRange)
        XCTAssertEqual(range("181"), .high)
        XCTAssertEqual(range("3.8", mmol: true), .low)
        XCTAssertEqual(range("10.1", mmol: true), .high)
        XCTAssertEqual(range("5.5", mmol: true), .inRange)
        // unset thresholds read as 70 and 180
        XCTAssertEqual(
            WatchGlucoseGlance(value: "60", trend: nil, delta: nil, date: Date())
                .range(lowThreshold: 0, highThreshold: 0, mmol: false),
            .low
        )
        XCTAssertNil(WatchGlucoseGlance.none.range(lowThreshold: 70, highThreshold: 180, mmol: false))
    }

    func testLateStartGlucoseWindow() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(WorkoutGlucoseReading.acceptsLateStart(now: start, sessionStart: start))
        XCTAssertTrue(WorkoutGlucoseReading.acceptsLateStart(now: start.addingTimeInterval(300), sessionStart: start))
        XCTAssertFalse(WorkoutGlucoseReading.acceptsLateStart(now: start.addingTimeInterval(301), sessionStart: start))
        XCTAssertFalse(WorkoutGlucoseReading.acceptsLateStart(now: start.addingTimeInterval(-1), sessionStart: start))
    }

    func testMetricsRoundTripForThePhone() throws {
        let metrics = WorkoutMetrics(heartRate: 131, activeEnergy: 80.5, distance: 3210, steps: 4100, elapsed: 1500)
        XCTAssertEqual(try JSONDecoder().decode(WorkoutMetrics.self, from: JSONEncoder().encode(metrics)), metrics)
        XCTAssertEqual(WorkoutMetrics.empty.heartRate, nil)
    }

    // MARK: Save to Health setting

    func testSaveWorkoutsDefaultsOffAndRoundTrips() throws {
        try withDefaults("WatchWorkoutModelTests.saveWorkouts") { defaults in
            XCTAssertFalse(WatchAppSettingsStore.savesWorkouts(in: defaults))
            WatchAppSettingsStore.setSavesWorkouts(true, in: defaults)
            XCTAssertTrue(WatchAppSettingsStore.savesWorkouts(in: defaults))
            WatchAppSettingsStore.setSavesWorkouts(false, in: defaults)
            XCTAssertFalse(WatchAppSettingsStore.savesWorkouts(in: defaults))
        }
    }

    func testSaveWorkoutsIsDeliveredInTheWatchState() throws {
        try withDefaults("WatchWorkoutModelTests.saveWorkoutsState") { defaults in
            var state = WatchState()
            WatchAppSettingsStore.apply(to: &state, from: defaults)
            XCTAssertEqual(state.saveWorkouts, false)

            WatchAppSettingsStore.setSavesWorkouts(true, in: defaults)
            WatchAppSettingsStore.apply(to: &state, from: defaults)
            let decoded = try JSONDecoder().decode(WatchState.self, from: JSONEncoder().encode(state))
            XCTAssertEqual(decoded.saveWorkouts, true)
            XCTAssertTrue(decoded.savesWorkouts)
        }
    }

    func testWatchStateWithoutSaveWorkoutsDoesNotSave() throws {
        let json = #"{"glucose":"5.6","tempTargets":[],"overrides":[]}"#
        let decoded = try JSONDecoder().decode(WatchState.self, from: Data(json.utf8))
        XCTAssertNil(decoded.saveWorkouts)
        XCTAssertFalse(decoded.savesWorkouts)
    }

    // MARK: Workout samples for the phone

    private let sampleStart = Date(timeIntervalSince1970: 1_800_000_000.25)

    private func sample(
        _ minute: Double,
        _ phase: WorkoutSamplePhase = .running,
        heartRate: Double? = 110
    ) -> WorkoutSample {
        WorkoutSample(
            timestamp: sampleStart.addingTimeInterval(minute * 60),
            activity: .walk,
            phase: phase,
            heartRate: heartRate,
            steps: minute * 100,
            activeEnergy: minute * 5,
            distance: minute * 80,
            elapsed: minute * 60
        )
    }

    private func at(_ minute: Double) -> Date {
        sampleStart.addingTimeInterval(minute * 60)
    }

    func testWorkoutSampleRoundTrip() throws {
        let original = WorkoutSample(
            timestamp: Date(timeIntervalSinceReferenceDate: 800_000_123.456),
            activity: .cycle,
            phase: .paused,
            heartRate: 131.5,
            steps: 4100,
            activeEnergy: 80.5,
            distance: 3210,
            elapsed: 1500.75
        )
        let data = try XCTUnwrap(original.encoded())
        XCTAssertEqual(WorkoutSample.decoded(from: data), original)

        let sparse = WorkoutSample(timestamp: original.timestamp, activity: .strength, phase: .ended)
        XCTAssertEqual(sparse.encoded().flatMap(WorkoutSample.decoded(from:)), sparse)
    }

    func testWorkoutSampleFromMetricsAndNonFiniteValuesLeftOut() throws {
        let metrics = WorkoutMetrics(heartRate: .nan, activeEnergy: 80, distance: .infinity, steps: 900, elapsed: 600)
        let sample = WorkoutSample(timestamp: sampleStart, activity: .run, phase: .running, metrics: metrics, elapsed: 610)
        XCTAssertEqual(sample.steps, 900)
        XCTAssertEqual(sample.elapsed, 610)

        let decoded = try XCTUnwrap(sample.encoded().flatMap(WorkoutSample.decoded(from:)))
        XCTAssertNil(decoded.heartRate)
        XCTAssertNil(decoded.distance)
        XCTAssertEqual(decoded.activeEnergy, 80)
        XCTAssertEqual(decoded.steps, 900)
    }

    func testWorkoutSampleDecodingIsTolerant() throws {
        let unknown = #"{"timestamp":1800000000,"activity":"swim","phase":"cooldown","heartRate":"fast","steps":12,"extra":true}"#
        let decoded = try XCTUnwrap(WorkoutSample.decoded(from: Data(unknown.utf8)))
        XCTAssertEqual(decoded.timestamp, Date(timeIntervalSinceReferenceDate: 1_800_000_000))
        XCTAssertEqual(decoded.activity, .other)
        XCTAssertEqual(decoded.phase, .running)
        XCTAssertNil(decoded.heartRate)
        XCTAssertEqual(decoded.steps, 12)
        XCTAssertEqual(decoded.elapsed, 0)

        let minimal = try XCTUnwrap(WorkoutSample.decoded(from: Data(#"{"timestamp":1800000000.5}"#.utf8)))
        XCTAssertEqual(minimal.activity, .other)
        XCTAssertEqual(minimal.phase, .running)
        XCTAssertNil(minimal.steps)

        let ended = try XCTUnwrap(WorkoutSample.decoded(from: Data(#"{"timestamp":1800000000,"phase":"ended"}"#.utf8)))
        XCTAssertEqual(ended.phase, .ended)

        XCTAssertNil(WorkoutSample.decoded(from: Data(#"{"activity":"walk"}"#.utf8)))
        XCTAssertNil(WorkoutSample.decoded(from: Data("not json".utf8)))
    }

    func testWorkoutHistoryKeepsSamplesOrderedAndUnique() {
        var history = WorkoutSampleHistory()
        let now = at(10)
        XCTAssertTrue(history.insert(sample(2), now: now))
        XCTAssertTrue(history.insert(sample(0), now: now))
        XCTAssertTrue(history.insert(sample(1), now: now))
        XCTAssertTrue(history.insert(sample(3), now: now))
        XCTAssertEqual(history.samples.map(\.timestamp), [at(0), at(1), at(2), at(3)])
        XCTAssertEqual(history.latest, sample(3))

        // the same sample again, from the context after the message
        XCTAssertFalse(history.insert(sample(1), now: now))
        XCTAssertEqual(history.samples.count, 4)

        // a different sample with a timestamp already held replaces it
        XCTAssertTrue(history.insert(sample(1, heartRate: 140), now: now))
        XCTAssertEqual(history.samples.count, 4)
        XCTAssertEqual(history.samples[1].heartRate, 140)
    }

    func testWorkoutHistoryKeepsSixHours() {
        var history = WorkoutSampleHistory()
        history.insert(sample(0), now: at(0))
        history.insert(sample(60), now: at(60))
        history.insert(sample(300), now: at(300))
        XCTAssertEqual(history.samples.count, 3)

        // older than six hours before `now`: dropped, and not taken in
        history.insert(sample(361), now: at(361))
        XCTAssertEqual(history.samples.map(\.timestamp), [at(60), at(300), at(361)])
        XCTAssertFalse(history.insert(sample(0.5), now: at(361)))
        XCTAssertEqual(history.samples.count, 3)

        history.prune(now: at(722))
        XCTAssertTrue(history.samples.isEmpty)
    }

    func testWorkoutHistoryIsBoundedInCount() {
        var history = WorkoutSampleHistory()
        let count = WorkoutSampleHistory.maxCount + 10
        let now = sampleStart.addingTimeInterval(Double(count))
        for second in 0 ..< count {
            history.insert(
                WorkoutSample(timestamp: sampleStart.addingTimeInterval(Double(second)), activity: .run, phase: .running),
                now: now
            )
        }
        XCTAssertEqual(history.samples.count, WorkoutSampleHistory.maxCount)
        XCTAssertEqual(history.samples.first?.timestamp, sampleStart.addingTimeInterval(10))
        XCTAssertEqual(history.latest?.timestamp, sampleStart.addingTimeInterval(Double(count - 1)))
    }

    func testWorkoutStateRunningPausedEnded() {
        var history = WorkoutSampleHistory()
        XCTAssertEqual(history.state(now: at(0)), .inactive)

        history.insert(sample(0), now: at(0))
        XCTAssertEqual(history.state(now: at(0.5)), .running(sample(0)))
        XCTAssertTrue(history.state(now: at(0.5)).isActive)

        history.insert(sample(1, .paused), now: at(1))
        XCTAssertEqual(history.state(now: at(1)), .paused(sample(1, .paused)))
        XCTAssertEqual(history.state(now: at(1)).sample?.phase, .paused)

        history.insert(sample(2), now: at(2))
        XCTAssertEqual(history.state(now: at(2)), .running(sample(2)))

        history.insert(sample(3, .ended), now: at(3))
        XCTAssertEqual(history.state(now: at(3)), .inactive)
        XCTAssertNil(history.state(now: at(3)).sample)

        // a running sample delivered late, after the end, does not reactivate the workout
        history.insert(sample(2.5), now: at(3.1))
        XCTAssertEqual(history.state(now: at(3.1)), .inactive)

        // the next workout
        history.insert(sample(10), now: at(10))
        XCTAssertEqual(history.state(now: at(10)), .running(sample(10)))
    }

    func testWorkoutGoesStaleWithoutSamples() {
        let running = sample(0)
        XCTAssertEqual(WorkoutFeedState(latest: running, now: at(3)), .running(running))
        XCTAssertEqual(WorkoutFeedState(latest: running, now: at(3).addingTimeInterval(1)), .inactive)
        XCTAssertEqual(WorkoutFeedState(latest: sample(0, .paused), now: at(4)), .inactive)
        XCTAssertEqual(WorkoutFeedState(latest: nil, now: at(0)), .inactive)
        XCTAssertEqual(WorkoutFeedState.staleAfter, 180)
    }

    // MARK: Activity feed

    private let activityStart = Date(timeIntervalSinceReferenceDate: 800_000_000.5)

    private func minute(_ minute: Double) -> Date {
        activityStart.addingTimeInterval(minute * 60)
    }

    /// a sample taken at `minute`, its heart rate and count measured then
    private func activity(
        _ at: Double,
        source: WatchActivitySample.Source = .foreground,
        heartRate: Double? = 70,
        heartRateAt: Double? = nil,
        steps: Int? = nil,
        dayStart: Date? = nil
    ) -> WatchActivitySample {
        WatchActivitySample(
            timestamp: minute(at),
            source: source,
            heartRate: heartRate,
            heartRateDate: heartRate == nil ? nil : minute(heartRateAt ?? at),
            steps: steps,
            stepsDate: steps == nil ? nil : minute(at),
            stepsDayStart: steps == nil ? nil : dayStart ?? minute(-600)
        )
    }

    /// one sample a minute over `minutes`, the count from `count(minute)`
    private func activityHistory(
        _ minutes: [Int],
        dayStart: (Int) -> Date = { _ in Date(timeIntervalSinceReferenceDate: 800_000_000.5 - 600 * 60) },
        count: (Int) -> Int
    ) -> WatchActivityHistory {
        var history = WatchActivityHistory()
        for minute in minutes {
            history.insert(activity(Double(minute), steps: count(minute), dayStart: dayStart(minute)), now: self.minute(60))
        }
        return history
    }

    func testActivitySampleRoundTripsAndDecodesWithFieldsAbsent() throws {
        let full = activity(3, source: .background, heartRate: 72.5, heartRateAt: 1, steps: 4321)
        let data = try XCTUnwrap(full.encoded())
        XCTAssertEqual(WatchActivitySample.decoded(from: data), full)
        XCTAssertEqual(full.heartRateReading?.bpm, 72.5)
        XCTAssertEqual(full.heartRateReading?.date, minute(1))
        XCTAssertEqual(full.stepCount, WatchStepCount(count: 4321, date: minute(3), dayStart: minute(-600)))

        let minimal = try XCTUnwrap(WatchActivitySample.decoded(from: Data(#"{"timestamp":800000000}"#.utf8)))
        XCTAssertEqual(minimal.timestamp, Date(timeIntervalSinceReferenceDate: 800_000_000))
        XCTAssertEqual(minimal.source, .unknown)
        XCTAssertNil(minimal.heartRate)
        XCTAssertNil(minimal.heartRateDate)
        XCTAssertNil(minimal.steps)
        XCTAssertNil(minimal.stepsDate)
        XCTAssertNil(minimal.stepsDayStart)
        XCTAssertNil(minimal.heartRateReading)
        XCTAssertNil(minimal.stepCount)

        // a newer watch's source tag, values of another type
        let odd = try XCTUnwrap(WatchActivitySample.decoded(
            from: Data(#"{"timestamp":1,"source":"wrist","heartRate":"x","steps":1.5,"stepsDate":"y","extra":true}"#.utf8)
        ))
        XCTAssertEqual(odd.source, .unknown)
        XCTAssertNil(odd.heartRate)
        XCTAssertNil(odd.steps)
        XCTAssertNil(odd.stepsDate)

        XCTAssertNil(WatchActivitySample.decoded(from: Data(#"{"source":"foreground"}"#.utf8)))
        XCTAssertNil(WatchActivitySample.decoded(from: Data("not json".utf8)))

        // non-finite values are left out rather than failing the sample
        var infinite = full
        infinite.heartRate = .infinity
        let encoded = try XCTUnwrap(infinite.encoded())
        XCTAssertNil(WatchActivitySample.decoded(from: encoded)?.heartRate)

        // inconsistent values are not readings
        XCTAssertNil(activity(0, heartRate: 0).heartRateReading)
        var backwards = full
        backwards.stepsDayStart = minute(4)
        XCTAssertNil(backwards.stepCount)
        backwards.stepsDayStart = full.stepsDayStart
        backwards.steps = -1
        XCTAssertNil(backwards.stepCount)
    }

    func testActivityHistoryOrdersDeduplicatesAndBounds() {
        var history = WatchActivityHistory()
        let now = minute(10)
        XCTAssertTrue(history.insert(activity(2), now: now))
        XCTAssertTrue(history.insert(activity(0), now: now))
        XCTAssertTrue(history.insert(activity(1), now: now))
        XCTAssertEqual(history.samples.map(\.timestamp), [minute(0), minute(1), minute(2)])

        // the same sample again (message, then the queued copy)
        XCTAssertFalse(history.insert(activity(1), now: now))
        // another sample with a timestamp already held replaces it
        XCTAssertTrue(history.insert(activity(1, heartRate: 90), now: now))
        XCTAssertEqual(history.samples.count, 3)
        XCTAssertEqual(history.samples[1].heartRate, 90)

        // a wrong clock far ahead, and a sample older than the retention, are not taken in
        XCTAssertFalse(history.insert(activity(10 + 2.5), now: now))
        XCTAssertTrue(history.insert(activity(10 + 2), now: now))
        XCTAssertFalse(history.insert(activity(10 - 121), now: now))

        history.prune(now: minute(2 + 120.5))
        XCTAssertEqual(history.samples.map(\.timestamp), [minute(12)])

        var bounded = WatchActivityHistory()
        let count = WatchActivityHistory.maxCount + 10
        let last = activityStart.addingTimeInterval(Double(count))
        for second in 0 ..< count {
            bounded.insert(
                WatchActivitySample(timestamp: activityStart.addingTimeInterval(Double(second)), source: .foreground),
                now: last
            )
        }
        XCTAssertEqual(bounded.samples.count, WatchActivityHistory.maxCount)
        XCTAssertEqual(bounded.samples.first?.timestamp, activityStart.addingTimeInterval(10))
    }

    func testActivityHeartRateIsTheNewestMeasurementWhileFresh() {
        var history = WatchActivityHistory()
        XCTAssertNil(history.latestHeartRate)
        XCTAssertFalse(history.isFresh(now: minute(0)))

        history.insert(activity(5, heartRate: 80, heartRateAt: 4), now: minute(5))
        // arrives later with a newer sample time but an older measurement
        history.insert(activity(6, source: .background, heartRate: 60, heartRateAt: 2), now: minute(6))
        XCTAssertEqual(history.latestHeartRate, WatchHeartRate(bpm: 80, date: minute(4)))
        XCTAssertEqual(history.latestHeartRate?.age(at: minute(7)), 180)

        XCTAssertEqual(history.heartRate(now: minute(14))?.bpm, 80)
        XCTAssertNotNil(history.heartRate(now: minute(4 + 10)))
        XCTAssertNil(history.heartRate(now: minute(4 + 10).addingTimeInterval(1)))
        XCTAssertTrue(history.isFresh(now: minute(14)))
        XCTAssertFalse(history.isFresh(now: minute(15)))
        XCTAssertEqual(WatchActivityHistory.heartRateFreshFor, 600)

        // a step count alone keeps the feed fresh
        history.insert(activity(12, heartRate: nil, steps: 100), now: minute(12))
        XCTAssertNil(history.heartRate(now: minute(15)))
        XCTAssertTrue(history.isFresh(now: minute(15)))
        XCTAssertEqual(history.latestStepCount?.count, 100)
        XCTAssertFalse(history.isFresh(now: minute(22).addingTimeInterval(1)))
    }

    func testStepWindowsFromCumulativeCounts() {
        XCTAssertEqual(WatchActivityHistory.stepTolerance(for: .minutes(5)), 90)
        XCTAssertEqual(WatchActivityHistory.stepTolerance(for: .minutes(15)), 90)
        XCTAssertEqual(WatchActivityHistory.stepTolerance(for: .minutes(30)), 180)
        XCTAssertEqual(WatchActivityHistory.stepTolerance(for: .minutes(60)), 360)

        let everyMinute = activityHistory(Array(0 ... 60)) { 1000 + 10 * $0 }
        let now = minute(60)
        XCTAssertEqual(
            everyMinute.steps(inLast: .minutes(5), now: now),
            WatchStepWindow(steps: 50, start: minute(55), end: minute(60))
        )
        XCTAssertEqual(everyMinute.steps(inLast: .minutes(15), now: now)?.steps, 150)
        XCTAssertEqual(everyMinute.steps(inLast: .minutes(30), now: now)?.steps, 300)
        XCTAssertEqual(everyMinute.steps(inLast: .minutes(60), now: now)?.steps, 600)
        XCTAssertNil(everyMinute.steps(inLast: 0, now: now))

        // the newest count too old for the window: nothing, never an extrapolation
        XCTAssertNil(everyMinute.steps(inLast: .minutes(5), now: minute(61.6)))
        XCTAssertEqual(
            everyMinute.steps(inLast: .minutes(60), now: minute(66)),
            WatchStepWindow(steps: 540, start: minute(6), end: minute(60))
        )
        XCTAssertNil(everyMinute.steps(inLast: .minutes(60), now: minute(66.1)))

        // the window's start not covered
        let lastHalfHour = activityHistory(Array(30 ... 60)) { 1000 + 10 * $0 }
        XCTAssertEqual(lastHalfHour.steps(inLast: .minutes(30), now: now)?.steps, 300)
        XCTAssertNil(lastHalfHour.steps(inLast: .minutes(60), now: now))

        // within a day two counts are enough, however far apart
        let sparse = activityHistory([0, 60]) { 1000 + 10 * $0 }
        XCTAssertEqual(sparse.steps(inLast: .minutes(60), now: now)?.steps, 600)
        XCTAssertNil(sparse.steps(inLast: .minutes(5), now: now))

        // the closest count to the start within the tolerance; the measured span is reported
        let offGrid = activityHistory([3, 55, 60]) { 1000 + 10 * $0 }
        XCTAssertEqual(
            offGrid.steps(inLast: .minutes(60), now: minute(62)),
            WatchStepWindow(steps: 570, start: minute(3), end: minute(60))
        )

        // a count that falls within the day (another source): nothing
        var fell = everyMinute
        fell.insert(activity(57, steps: 500), now: now)
        XCTAssertNil(fell.steps(inLast: .minutes(5), now: now))
        XCTAssertEqual(fell.steps(inLast: .minutes(1.5), now: now)?.steps, 20)
    }

    func testStepWindowsAcrossMidnight() {
        let midnight = minute(30)
        let yesterday = midnight.addingTimeInterval(-.hours(24))
        func day(_ minute: Int) -> Date { minute < 30 ? yesterday : midnight }
        func count(_ minute: Int) -> Int { minute < 30 ? 5000 + 10 * minute : 10 * (minute - 30) }
        let now = minute(60)

        // the old day up to its last count a minute before midnight, then the new day from zero
        let everyMinute = activityHistory(Array(0 ... 60), dayStart: day, count: count)
        XCTAssertEqual(
            everyMinute.steps(inLast: .minutes(60), now: now),
            WatchStepWindow(steps: 290 + 300, start: minute(0), end: minute(60))
        )
        XCTAssertEqual(everyMinute.steps(inLast: .minutes(30), now: now)?.steps, 300)
        XCTAssertEqual(everyMinute.steps(inLast: .minutes(5), now: now)?.steps, 50)

        // the old day's last count within the tolerance (6 min) of midnight
        let gapOfSix = activityHistory(Array(0 ... 24) + Array(30 ... 60), dayStart: day, count: count)
        XCTAssertEqual(gapOfSix.steps(inLast: .minutes(60), now: now)?.steps, 240 + 300)
        let gapOfTen = activityHistory(Array(0 ... 20) + Array(30 ... 60), dayStart: day, count: count)
        XCTAssertNil(gapOfTen.steps(inLast: .minutes(60), now: now))

        // the day's start is a count of zero: no count from before midnight needed
        let newDayOnly = activityHistory(Array(35 ... 60), dayStart: day, count: count)
        XCTAssertEqual(
            newDayOnly.steps(inLast: .minutes(30), now: now),
            WatchStepWindow(steps: 300, start: midnight, end: minute(60))
        )
        XCTAssertNil(newDayOnly.steps(inLast: .minutes(60), now: now))

        // a day that goes back (time zone change back and forth): nothing
        var zoneFlip = everyMinute
        zoneFlip.insert(activity(45, steps: 6000, dayStart: yesterday), now: now)
        XCTAssertNil(zoneFlip.steps(inLast: .minutes(30), now: now))
    }

    func testActivityGlanceShowsOnlyFreshValues() {
        XCTAssertNil(WatchActivityGlance(history: WatchActivityHistory(), now: minute(0)))

        let history = activityHistory(Array(0 ... 60)) { 1000 + 10 * $0 }
        let glance = WatchActivityGlance(history: history, now: minute(60))
        XCTAssertEqual(glance?.heartRate, 70)
        XCTAssertEqual(glance?.stepsLastHour, 600)

        // the hour no longer covered, the heart rate still fresh
        XCTAssertEqual(WatchActivityGlance(history: history, now: minute(68))?.stepsLastHour, nil)
        XCTAssertEqual(WatchActivityGlance(history: history, now: minute(68))?.heartRate, 70)
        XCTAssertNil(WatchActivityGlance(history: history, now: minute(70).addingTimeInterval(1)))

        var stepsOnly = WatchActivityHistory()
        for minute in 0 ... 60 {
            stepsOnly.insert(activity(Double(minute), heartRate: nil, steps: 10 * minute), now: self.minute(60))
        }
        XCTAssertNil(WatchActivityGlance(history: stepsOnly, now: minute(60))?.heartRate)
        XCTAssertEqual(WatchActivityGlance(history: stepsOnly, now: minute(60))?.stepsLastHour, 600)
    }

    func testActivitySampleCarriesTheLastHourSteps() throws {
        let interval = WatchStepInterval(count: 640, start: minute(0), end: minute(60))
        var sample = activity(60, steps: 4321)
        sample.lastHourSteps = interval
        let data = try XCTUnwrap(sample.encoded())
        let decoded = try XCTUnwrap(WatchActivitySample.decoded(from: data))
        XCTAssertEqual(decoded, sample)
        XCTAssertEqual(decoded.lastHourSteps, interval)

        // without it: nothing written, nil read (an older watch app)
        let without = try XCTUnwrap(activity(60, steps: 4321).encoded())
        XCTAssertFalse(String(decoding: without, as: UTF8.self).contains("lastHourSteps"))
        XCTAssertNil(WatchActivitySample.decoded(from: without)?.lastHourSteps)
        XCTAssertNil(WatchActivitySample.decoded(from: Data(#"{"timestamp":800000000}"#.utf8))?.lastHourSteps)

        // an invalid interval is dropped, the sample kept
        for invalid in [
            #"{"count":-1,"start":800000000,"end":800003600}"#,
            #"{"count":10,"start":800003600,"end":800000000}"#,
            #"{"count":"x","start":800000000,"end":800003600}"#,
            #"{"count":10,"start":800000000}"#,
            #""x""#
        ] {
            let json = #"{"timestamp":800003600,"steps":5,"stepsDate":800003600,"stepsDayStart":799990000,"lastHourSteps":"# +
                invalid + "}"
            let decoded = try XCTUnwrap(WatchActivitySample.decoded(from: Data(json.utf8)), invalid)
            XCTAssertNil(decoded.lastHourSteps, invalid)
            XCTAssertEqual(decoded.steps, 5, invalid)
        }

        // an invalid interval is left out when encoding, the sample still encodes
        var reversed = sample
        reversed.lastHourSteps = WatchStepInterval(count: 640, start: minute(60), end: minute(0))
        let reversedData = try XCTUnwrap(reversed.encoded())
        XCTAssertNil(WatchActivitySample.decoded(from: reversedData)?.lastHourSteps)
        var infinite = sample
        infinite.lastHourSteps = WatchStepInterval(
            count: 640,
            start: minute(0),
            end: Date(timeIntervalSinceReferenceDate: .infinity)
        )
        let infiniteData = try XCTUnwrap(infinite.encoded())
        let infiniteDecoded = try XCTUnwrap(WatchActivitySample.decoded(from: infiniteData))
        XCTAssertNil(infiniteDecoded.lastHourSteps)
        XCTAssertEqual(infiniteDecoded.steps, 4321)
    }

    /// a sample at `at` without heart rate or day count, carrying the watch's count over `start` to `end`
    private func reported(_ at: Double, count: Int, start: Double, end: Double) -> WatchActivitySample {
        var sample = activity(at, heartRate: nil)
        sample.lastHourSteps = WatchStepInterval(count: count, start: minute(start), end: minute(end))
        return sample
    }

    func testActivityGlanceShowsTheReportedLastHourWhileFresh() {
        XCTAssertEqual(WatchActivityGlance.reportedStepsFreshFor, 45 * 60)

        var history = WatchActivityHistory()
        history.insert(reported(60, count: 640, start: 0, end: 60), now: minute(60))
        XCTAssertEqual(WatchActivityGlance(history: history, now: minute(60))?.stepsLastHour, 640)
        XCTAssertEqual(WatchActivityGlance(history: history, now: minute(60 + 45))?.stepsLastHour, 640)
        // older than the constant, and no day counts to fall back on
        XCTAssertNil(WatchActivityGlance(history: history, now: minute(60 + 45).addingTimeInterval(1)))

        // no reported value (an older watch app): the two day counts an hour apart
        let counts = activityHistory(Array(0 ... 60)) { 1000 + 10 * $0 }
        XCTAssertNil(counts.latestReportedLastHourSteps(now: minute(60)))
        XCTAssertEqual(WatchActivityGlance(history: counts, now: minute(60))?.stepsLastHour, 600)

        // a fresh reported value is shown rather than the counts
        var both = counts
        both.insert(reported(60.5, count: 640, start: 0.5, end: 60.5), now: minute(60.5))
        XCTAssertEqual(WatchActivityGlance(history: both, now: minute(61))?.stepsLastHour, 640)
    }

    func testNewestReportedLastHourWins() {
        var history = WatchActivityHistory()
        history.insert(reported(50, count: 300, start: -10, end: 50), now: minute(50))
        // arrives later, an older sample
        history.insert(reported(40, count: 200, start: -20, end: 40), now: minute(51))
        XCTAssertEqual(history.latestReportedLastHourSteps(now: minute(51))?.count, 300)
        XCTAssertEqual(WatchActivityGlance(history: history, now: minute(51))?.stepsLastHour, 300)

        // a newer sample carrying an older reading (a workout's sample between readings)
        history.insert(reported(52, count: 250, start: -15, end: 45), now: minute(52))
        XCTAssertEqual(history.latestReportedLastHourSteps(now: minute(52))?.count, 300)

        // an interval ending beyond the clock skew is passed over until `now` reaches it
        history.insert(reported(53, count: 999, start: 0, end: 60), now: minute(53))
        XCTAssertEqual(history.latestReportedLastHourSteps(now: minute(53))?.count, 300)
        XCTAssertEqual(history.latestReportedLastHourSteps(now: minute(58))?.count, 999)
    }

    private func arrival(
        _ sampleMinute: Double,
        _ source: WatchActivitySample.Source = .foreground,
        delay: TimeInterval = 5,
        transport: WatchActivityTransport = .message
    ) -> WatchActivityArrival {
        WatchActivityArrival(
            arrivedAt: minute(sampleMinute).addingTimeInterval(delay),
            sampleAt: minute(sampleMinute),
            source: source.rawValue,
            transport: transport
        )
    }

    func testArrivalLogIsBoundedAndOnePerSample() throws {
        var log = WatchActivityArrivalLog()
        for index in 0 ..< WatchActivityArrivalLog.capacity + 10 {
            XCTAssertTrue(log.record(arrival(Double(index))))
        }
        XCTAssertEqual(log.arrivals.count, WatchActivityArrivalLog.capacity)
        XCTAssertEqual(log.arrivals.first?.sampleAt, minute(10))

        // the same sample again (the application context read after a restart)
        XCTAssertFalse(log.record(arrival(Double(WatchActivityArrivalLog.capacity + 9), transport: .context)))
        XCTAssertEqual(log.arrivals.count, WatchActivityArrivalLog.capacity)

        XCTAssertEqual(
            WatchActivityArrivalLog(arrivals: Array(repeating: arrival(0), count: WatchActivityArrivalLog.capacity + 100))
                .arrivals.count,
            WatchActivityArrivalLog.capacity
        )

        try withDefaults("WatchActivityArrivalStoreTests") { defaults in
            XCTAssertEqual(WatchActivityArrivalStore.load(from: defaults), WatchActivityArrivalLog())
            WatchActivityArrivalStore.save(log, to: defaults)
            XCTAssertEqual(WatchActivityArrivalStore.load(from: defaults), log)
        }
    }

    func testArrivalSummary() {
        var log = WatchActivityArrivalLog()
        // older than the day: left out
        log.record(arrival(-24 * 60 - 1))
        for sampleMinute in [0.0, 1, 2, 4] {
            log.record(arrival(sampleMinute))
        }
        log.record(arrival(10, .background, delay: 65, transport: .userInfo))
        log.record(arrival(40, .background, delay: 125, transport: .userInfo))

        let summary = log.summary(now: minute(45))
        XCTAssertEqual(summary.all.count, 6)
        // gaps 1, 1, 2, 6, 30 minutes
        XCTAssertEqual(summary.all.medianGap, 120)
        XCTAssertEqual(summary.all.longestGap, 30 * 60)
        // delays 5, 5, 5, 5, 65, 125 s
        XCTAssertEqual(summary.all.medianDelay, 5)
        XCTAssertEqual(summary.bySource.map(\.source), ["foreground", "background"])
        XCTAssertEqual(
            summary.bySource[0].stats,
            WatchActivityArrivalLog.Stats(count: 4, medianGap: 60, longestGap: 120, medianDelay: 5)
        )
        XCTAssertEqual(
            summary.bySource[1].stats,
            WatchActivityArrivalLog.Stats(count: 2, medianGap: 30 * 60, longestGap: 30 * 60, medianDelay: 95)
        )
        XCTAssertEqual(summary.sinceLast, 5 * 60)
        XCTAssertEqual(summary.oldestArrival, log.arrivals.first?.arrivedAt)

        let empty = WatchActivityArrivalLog().summary(now: minute(0))
        XCTAssertEqual(empty.all, WatchActivityArrivalLog.Stats(count: 0, medianGap: nil, longestGap: nil, medianDelay: nil))
        XCTAssertTrue(empty.bySource.isEmpty)
        XCTAssertNil(empty.sinceLast)

        // a single sample has no gap; an unknown tag is listed after the known ones
        var single = WatchActivityArrivalLog()
        single.record(WatchActivityArrival(arrivedAt: minute(1), sampleAt: minute(1), source: "wrist", transport: .message))
        single.record(arrival(2, .workout))
        let singleSummary = single.summary(now: minute(3))
        XCTAssertEqual(singleSummary.bySource.map(\.source), ["workout", "wrist"])
        XCTAssertNil(singleSummary.bySource[0].stats.medianGap)

        XCTAssertEqual(WatchActivityArrivalLog.median([4, 1, 3, 2]), 2.5)
        XCTAssertEqual(WatchActivityArrivalLog.median([3, 1, 2]), 2)
        XCTAssertNil(WatchActivityArrivalLog.median([]))
    }

    func testActivitySendSchedule() {
        let now = minute(10)
        XCTAssertTrue(WatchActivitySendSchedule.isDue(.tick, now: now, lastSent: nil, isWorkoutRecording: false))
        XCTAssertTrue(WatchActivitySendSchedule.isDue(.push, now: now, lastSent: nil, isWorkoutRecording: false))
        XCTAssertTrue(WatchActivitySendSchedule.isDue(.refresh, now: now, lastSent: nil, isWorkoutRecording: false))
        // a scheduled refresh always sends: it is the wake the chain is for
        XCTAssertTrue(WatchActivitySendSchedule.isDue(
            .refresh, now: now, lastSent: now.addingTimeInterval(-1), isWorkoutRecording: false
        ))
        XCTAssertTrue(WatchActivitySendSchedule.isDue(.becameActive, now: now, lastSent: nil, isWorkoutRecording: false))

        // once a minute, a second of tick jitter absorbed
        for trigger in [WatchActivitySendSchedule.Trigger.tick, .push] {
            XCTAssertTrue(WatchActivitySendSchedule.isDue(
                trigger, now: now, lastSent: now.addingTimeInterval(-59), isWorkoutRecording: false
            ))
            XCTAssertFalse(WatchActivitySendSchedule.isDue(
                trigger, now: now, lastSent: now.addingTimeInterval(-58), isWorkoutRecording: false
            ))
        }
        // back in front: at once unless a sample just went out
        XCTAssertTrue(WatchActivitySendSchedule.isDue(
            .becameActive, now: now, lastSent: now.addingTimeInterval(-15), isWorkoutRecording: false
        ))
        XCTAssertFalse(WatchActivitySendSchedule.isDue(
            .becameActive, now: now, lastSent: now.addingTimeInterval(-14), isWorkoutRecording: false
        ))
        // a clock set back does not hold the samples
        XCTAssertTrue(WatchActivitySendSchedule.isDue(
            .tick, now: now, lastSent: now.addingTimeInterval(30), isWorkoutRecording: false
        ))
        // a recorded workout's samples carry it
        XCTAssertFalse(WatchActivitySendSchedule.isDue(.tick, now: now, lastSent: nil, isWorkoutRecording: true))
        XCTAssertFalse(WatchActivitySendSchedule.isDue(.becameActive, now: now, lastSent: nil, isWorkoutRecording: true))
    }

    /// behind the front the tick's timer fires only on a refresh's or a push's resume, which send their own
    func testTickReachesThePhoneOnlyInFrontOrDuringAWorkout() {
        XCTAssertTrue(WatchActivitySendSchedule.tickReachesPhone(appState: .active, isWorkoutRecording: false))
        // Always On with the app frontmost
        XCTAssertTrue(WatchActivitySendSchedule.tickReachesPhone(appState: .inactive, isWorkoutRecording: false))
        XCTAssertFalse(WatchActivitySendSchedule.tickReachesPhone(appState: .background, isWorkoutRecording: false))
        // a workout session keeps the app running behind the front; its samples need the reading and the glucose
        XCTAssertTrue(WatchActivitySendSchedule.tickReachesPhone(appState: .background, isWorkoutRecording: true))

        XCTAssertTrue(WatchActivitySendSchedule.Trigger.refresh.waitsForReadingInFlight)
        XCTAssertTrue(WatchActivitySendSchedule.Trigger.push.waitsForReadingInFlight)
        XCTAssertFalse(WatchActivitySendSchedule.Trigger.tick.waitsForReadingInFlight)
        XCTAssertFalse(WatchActivitySendSchedule.Trigger.becameActive.waitsForReadingInFlight)
    }

    @MainActor func testRefreshWaitsForTheReadingInFlightAndStillSends() async {
        let wakes = WatchWakeSerializer()
        let reader = FakeWakeReader()
        let log = WakeLog()
        func run(_ trigger: WatchActivitySendSchedule.Trigger) -> Task<Void, Never>? {
            wakes.run(waitsForInFlight: trigger.waitsForReadingInFlight) {
                log.entries.append("\(trigger) start")
                return true
            } work: {
                await reader.read()
                log.entries.append("\(trigger) sent")
            }
        }

        let tick = run(.tick)
        XCTAssertNotNil(tick)
        await reader.waitForReads(1)
        // a second tick or a return to the front is dropped, a refresh waits
        XCTAssertNil(run(.tick))
        XCTAssertNil(run(.becameActive))
        let refresh = run(.refresh)
        XCTAssertNotNil(refresh)
        for _ in 0 ..< 20 { await Task.yield() }
        XCTAssertEqual(log.entries, ["tick start"])
        XCTAssertEqual(reader.waiting, 1)

        reader.finish()
        await tick?.value
        await reader.waitForReads(1)
        XCTAssertEqual(log.entries, ["tick start", "tick sent", "refresh start"])
        reader.finish()
        await refresh?.value
        XCTAssertEqual(log.entries, ["tick start", "tick sent", "refresh start", "refresh sent"])

        // nothing in flight: runs at once
        let push = run(.push)
        await reader.waitForReads(1)
        reader.finish()
        await push?.value
        XCTAssertEqual(log.entries.suffix(2), ["push start", "push sent"])
    }

    @MainActor func testWaitingWakeChecksItsSendScheduleAfterTheReadingInFlight() async {
        let wakes = WatchWakeSerializer()
        let reader = FakeWakeReader()
        let log = WakeLog()
        let now = minute(10)
        func run(_ trigger: WatchActivitySendSchedule.Trigger) -> Task<Void, Never>? {
            wakes.run(waitsForInFlight: trigger.waitsForReadingInFlight) {
                guard WatchActivitySendSchedule.isDue(trigger, now: now, lastSent: log.lastSent, isWorkoutRecording: false)
                else { return false }
                log.lastSent = now
                return true
            } work: {
                await reader.read()
                log.entries.append("\(trigger) sent")
            }
        }

        let active = run(.becameActive)
        await reader.waitForReads(1)
        // a push right after a send is within the minute; a refresh always sends
        let push = run(.push)
        let refresh = run(.refresh)
        reader.finish()
        await active?.value
        await push?.value
        await reader.waitForReads(1)
        reader.finish()
        await refresh?.value
        XCTAssertEqual(log.entries, ["becameActive sent", "refresh sent"])
        // nothing in flight and not due: not run at all
        XCTAssertNil(run(.tick))
    }

    func testActivityTransferQueueKeepsTheNewestFew() {
        XCTAssertEqual(WatchActivityTransferQueue.limit, 5)
        XCTAssertEqual(WatchActivityTransferQueue.cancellations(queued: []), [])
        XCTAssertEqual(WatchActivityTransferQueue.cancellations(queued: [minute(0), minute(1), minute(2), minute(3)]), [])
        // the oldest goes, wherever it is in the queue
        XCTAssertEqual(
            WatchActivityTransferQueue.cancellations(queued: [minute(4), minute(0), minute(3), minute(1), minute(2)]),
            [1]
        )
        // an unreadable sample goes first
        XCTAssertEqual(
            WatchActivityTransferQueue
                .cancellations(queued: [minute(4), minute(5), nil, minute(0), minute(3), minute(1), minute(2)]),
            [2, 3, 5]
        )
        XCTAssertEqual(WatchActivityTransferQueue.cancellations(queued: [minute(1), minute(0)], limit: 1), [0, 1])
        XCTAssertEqual(WatchActivityTransferQueue.cancellations(queued: [minute(1), minute(0)], limit: 0), [0, 1])
    }

    // MARK: Wakes

    private let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private func clock(_ hour: Int, _ minute: Int, _ second: Int = 0, day: Int = 14) -> Date {
        utc.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute, second: second))!
    }

    /// A refresh always pulls; a push or another WatchConnectivity wake pulls when the stored reading is past one CGM
    /// cycle and the phone has not confirmed it for 5 minutes; the app in front never does here.
    func testBackgroundWakePullsAStaleSnapshot() {
        func stored(reading: Date, sent: Date) -> ComplicationSnapshot {
            ComplicationSnapshot(
                bg: "120", direction: "→", change: "+2", iob: "1.2", cob: "10", eventual: "110", glucose: 120,
                glucoseDate: reading, loopDate: reading, mmol: false, readings: nil, predictions: nil,
                lowThreshold: 70, highThreshold: 180, sentAt: sent, nextPlannedPush: nil
            )
        }
        let now = clock(12, 0)
        let old = stored(reading: clock(11, 50), sent: clock(11, 50))
        XCTAssertTrue(WatchSnapshotPull.isDue(.refresh, stored: stored(reading: now, sent: now), now: now))
        for trigger in [WatchActivitySendSchedule.Trigger.connectivity, .push] {
            XCTAssertTrue(WatchSnapshotPull.isDue(trigger, stored: nil, now: now))
            XCTAssertTrue(WatchSnapshotPull.isDue(trigger, stored: old, now: now))
            // a fresh reading
            XCTAssertFalse(
                WatchSnapshotPull
                    .isDue(trigger, stored: stored(reading: clock(11, 55), sent: clock(11, 55)), now: now)
            )
            // stale, but the phone confirmed it 4 minutes ago (a CGM gap)
            XCTAssertFalse(
                WatchSnapshotPull
                    .isDue(trigger, stored: stored(reading: clock(11, 40), sent: clock(11, 56)), now: now)
            )
            XCTAssertTrue(WatchSnapshotPull.isDue(trigger, stored: stored(reading: clock(11, 40), sent: clock(11, 55)), now: now))
            // a sending clock far ahead
            XCTAssertTrue(WatchSnapshotPull.isDue(trigger, stored: stored(reading: clock(11, 40), sent: clock(12, 6)), now: now))
        }
        XCTAssertFalse(WatchSnapshotPull.isDue(.becameActive, stored: old, now: now))
        XCTAssertFalse(WatchSnapshotPull.isDue(.tick, stored: old, now: now))
        XCTAssertEqual(WatchActivitySendSchedule.Trigger.connectivity.wakeKind, .connectivity)
        XCTAssertTrue(WatchActivitySendSchedule.Trigger.connectivity.waitsForReadingInFlight)
    }

    /// With the watch reading the sensor itself, a Bluetooth wake every 5 minutes must send a sample each time, also
    /// when its reading comes with a second trigger, and never pull.
    @MainActor func testSensorReadingsKeepThePhoneHearing() async {
        let trigger = WatchActivitySendSchedule.Trigger.sensorReading
        XCTAssertEqual(trigger.wakeKind, .bluetooth)
        XCTAssertTrue(trigger.waitsForReadingInFlight)
        XCTAssertFalse(WatchSnapshotPull.isDue(trigger, stored: nil, now: clock(12, 0)))

        final class Log { var sent: [Date] = [] }
        let log = Log()
        let wakes = WatchWakeSerializer()
        func run(at now: Date) -> Task<Void, Never>? {
            wakes.run(waitsForInFlight: trigger.waitsForReadingInFlight) {
                guard WatchActivitySendSchedule.isDue(trigger, now: now, lastSent: log.sent.last, isWorkoutRecording: false)
                else { return false }
                log.sent.append(now)
                return true
            } work: {
                await Task.yield()
            }
        }
        let readings = stride(from: 0, to: 60, by: 5).map { clock(12, $0) }
        for wake in readings {
            let sample = run(at: wake)
            let reading = run(at: wake.addingTimeInterval(20))
            await sample?.value
            await reading?.value
        }
        XCTAssertEqual(log.sent, readings)

        // the schedule's limit of one a minute holds
        let last = clock(12, 0)
        XCTAssertFalse(WatchActivitySendSchedule.isDue(
            trigger, now: last.addingTimeInterval(58), lastSent: last, isWorkoutRecording: false
        ))
        XCTAssertTrue(WatchActivitySendSchedule.isDue(
            trigger, now: last.addingTimeInterval(59), lastSent: last, isWorkoutRecording: false
        ))
        XCTAssertFalse(WatchActivitySendSchedule.isDue(trigger, now: last, lastSent: nil, isWorkoutRecording: true))
    }

    /// Frequent wakes repair a dropped refresh and never postpone a pending one.
    func testWakesStepTheRefreshChain() {
        XCTAssertEqual(WatchRefreshSchedule.step(on: .push), .restart)
        XCTAssertEqual(WatchRefreshSchedule.step(on: .refresh), .advance)
        for trigger in [WatchActivitySendSchedule.Trigger.sensorReading, .connectivity, .tick, .becameActive] {
            XCTAssertEqual(WatchRefreshSchedule.step(on: trigger), .restartIfOverdue)
        }
    }

    /// a wake that is not the refresh restarts the chain once its refresh is 15 minutes late, at launch 60
    func testOverdueRefreshRestartsTheChain() {
        let pending = clock(12, 0)
        XCTAssertTrue(WatchRefreshSchedule.restartsChain(pending: nil, now: pending))
        XCTAssertFalse(WatchRefreshSchedule.restartsChain(pending: pending, now: clock(11, 55)))
        XCTAssertFalse(WatchRefreshSchedule.restartsChain(pending: pending, now: pending))
        XCTAssertFalse(WatchRefreshSchedule.restartsChain(pending: pending, now: clock(12, 14, 59)))
        XCTAssertTrue(WatchRefreshSchedule.restartsChain(pending: pending, now: clock(12, 15)))
        XCTAssertTrue(WatchRefreshSchedule.restartsChain(pending: pending, now: clock(13, 15)))
        // a fallback refresh asked for just now is not overdue
        XCTAssertFalse(WatchRefreshSchedule.restartsChain(pending: clock(12, 30), now: pending))
        // further ahead than the chain asks for: the clock went back
        XCTAssertTrue(WatchRefreshSchedule.restartsChain(pending: clock(12, 45, 1), now: pending))

        let launch = WatchRefreshSchedule.droppedAtLaunchAfter
        XCTAssertFalse(WatchRefreshSchedule.restartsChain(pending: pending, now: clock(12, 59), margin: launch))
        XCTAssertTrue(WatchRefreshSchedule.restartsChain(pending: pending, now: clock(13, 0), margin: launch))
        XCTAssertTrue(WatchRefreshSchedule.restartsChain(pending: nil, now: pending, margin: launch))
    }

    /// push → 10, refresh 1 → 10, refresh 2 → 30 fallback, fallback → 30; a push or leaving the front resets
    func testRefreshChain() {
        XCTAssertEqual(WatchRefreshSchedule.delay(afterRefreshes: 0), 10 * 60)
        XCTAssertEqual(WatchRefreshSchedule.delay(afterRefreshes: 1), 10 * 60)
        XCTAssertEqual(WatchRefreshSchedule.delay(afterRefreshes: 2), 30 * 60)
        XCTAssertEqual(WatchRefreshSchedule.delay(afterRefreshes: 3), 30 * 60)
        XCTAssertEqual(WatchRefreshSchedule.delay(afterRefreshes: 20), 30 * 60)
        XCTAssertEqual(WatchRefreshSchedule.identifier, "activityFeedRefresh")
        XCTAssertEqual(WatchActivitySendSchedule.Trigger.refresh.wakeKind, .refresh)
        XCTAssertEqual(WatchActivitySendSchedule.Trigger.push.wakeKind, .push)
        XCTAssertEqual(WatchActivitySendSchedule.Trigger.becameActive.wakeKind, .foreground)
        XCTAssertEqual(WatchActivitySendSchedule.Trigger.tick.wakeKind, .foreground)

        XCTAssertEqual(WatchFeedStatistics.chainLabel(0), "0")
        XCTAssertEqual(WatchFeedStatistics.chainLabel(1), "1")
        XCTAssertEqual(WatchFeedStatistics.chainLabel(2), "fallback")
        XCTAssertEqual(WatchFeedStatistics.chainLabel(7), "fallback")
        XCTAssertEqual(WatchFeedStatistics.chainLabel(nil), WatchFeedStatistics.unknownWake)
    }

    func testPullOutcomes() {
        let data = Data([1, 2, 3])
        XCTAssertEqual(WatchPullResult(reply: [WatchPullResult.complicationKey: data]), .complication(data))
        XCTAssertEqual(WatchPullResult(reply: [:]), .replyWithoutComplication)
        XCTAssertEqual(WatchPullResult(reply: [WatchPullResult.complicationKey: "x"]), .replyWithoutComplication)
        // the phone's key for a snapshot is the one pushes use
        XCTAssertEqual(WatchPullResult.complicationKey, "complication")

        XCTAssertTrue(WatchPullResult.complication(data).replied)
        XCTAssertTrue(WatchPullResult.replyWithoutComplication.replied)
        XCTAssertFalse(WatchPullResult.noReply.replied)
        // only without an answer does the sample go by the queued route
        XCTAssertFalse(WatchPullResult.complication(data).queuesSample)
        XCTAssertFalse(WatchPullResult.replyWithoutComplication.queuesSample)
        XCTAssertTrue(WatchPullResult.noReply.queuesSample)
        XCTAssertLessThanOrEqual(WatchPullResult.timeout, 10)
    }

    /// The answer to the watch's state request: the watch's copy of the state (with the chart's treatments), the
    /// Garmin copy only without it.
    func testStateRequestAnswersWithTheWatchCopy() {
        let watch = Data([1])
        let garmin = Data([2])
        XCTAssertEqual(BaseWatchManager.requestedState(watch: watch, garmin: garmin), watch)
        XCTAssertEqual(BaseWatchManager.requestedState(watch: Data(), garmin: garmin), garmin)
        XCTAssertNil(BaseWatchManager.requestedState(watch: Data(), garmin: Data()))
        XCTAssertEqual(WatchPullResult.stateKey, "state")
    }

    func testSampleWakeDetailsRoundTripAndDecodeAbsent() throws {
        var sample = activity(3, source: .background)
        sample.wake = WatchWakeKind.refresh.rawValue
        sample.launched = true
        sample.refreshPreferredDate = minute(1)
        sample.lastPull = WatchPullOutcome(at: minute(2), replied: true, duration: 0.25, reloaded: false)
        sample.heartRates = [WatchHeartRateSample(date: minute(1), bpm: 61), WatchHeartRateSample(date: minute(2), bpm: 62)]
        let data = try XCTUnwrap(sample.encoded())
        XCTAssertEqual(WatchActivitySample.decoded(from: data), sample)

        let old = try XCTUnwrap(WatchActivitySample.decoded(from: Data(#"{"timestamp":800000000,"heartRate":70}"#.utf8)))
        XCTAssertNil(old.wake)
        XCTAssertNil(old.launched)
        XCTAssertNil(old.refreshPreferredDate)
        XCTAssertNil(old.lastPull)
        XCTAssertNil(old.heartRates)

        // a malformed batch leaves the rest of the sample
        let odd = try XCTUnwrap(WatchActivitySample.decoded(
            from: Data(#"{"timestamp":1,"heartRates":"x","wake":"nap","lastPull":3}"#.utf8)
        ))
        XCTAssertNil(odd.heartRates)
        XCTAssertNil(odd.lastPull)
        XCTAssertEqual(odd.wake, "nap")

        // measurements JSON cannot hold are left out
        var invalid = sample
        invalid.heartRates = [WatchHeartRateSample(date: minute(1), bpm: .nan), WatchHeartRateSample(date: minute(2), bpm: 62)]
        let decoded = try XCTUnwrap(WatchActivitySample.decoded(from: XCTUnwrap(invalid.encoded())))
        XCTAssertEqual(decoded.heartRates, [WatchHeartRateSample(date: minute(2), bpm: 62)])
    }

    // MARK: Heart-rate batches

    func testHeartRateBatchStartsAtTheLastSampleOrAnHourAgo() {
        XCTAssertEqual(WatchHeartRateBatch.start(lastSent: nil, now: minute(120)), minute(60))
        XCTAssertEqual(WatchHeartRateBatch.start(lastSent: minute(110), now: minute(120)), minute(110))
        XCTAssertEqual(WatchHeartRateBatch.start(lastSent: minute(30), now: minute(120)), minute(60))
        XCTAssertEqual(WatchHeartRateBatch.limit, 60)
    }

    func testHeartRateBatchKeepsTheNewestSinceTheStart() {
        let measurements = [5.0, 1, 3, 2, 4, 3].map { WatchHeartRateSample(date: minute($0), bpm: 60 + $0) } +
            [WatchHeartRateSample(date: minute(6), bpm: 0), WatchHeartRateSample(date: minute(7), bpm: .infinity)]
        // since minute 2, the start included, one per time, oldest first
        XCTAssertEqual(WatchHeartRateBatch.batch(measurements, start: minute(2)).map(\.date), [2, 3, 4, 5].map(minute))
        // over the cap the newest are kept
        XCTAssertEqual(WatchHeartRateBatch.batch(measurements, start: minute(0), limit: 2).map(\.date), [4, 5].map(minute))
        XCTAssertEqual(WatchHeartRateBatch.batch(measurements, start: minute(6)), [])
        XCTAssertEqual(WatchHeartRateBatch.batch([], start: minute(0)), [])
    }

    private func batchSample(_ at: Double, _ measurementMinutes: [Double]) -> WatchActivitySample {
        var sample = activity(at, heartRate: measurementMinutes.max().map { 60 + $0 }, heartRateAt: measurementMinutes.max())
        sample.heartRates = measurementMinutes.map { WatchHeartRateSample(date: minute($0), bpm: 60 + $0) }
        return sample
    }

    func testHistoryKeepsEveryHeartRateMeasurement() {
        var history = WatchActivityHistory()
        history.insert(batchSample(10, [1, 3, 5, 7, 9]), now: minute(10))
        // overlapping wakes: the same measurement again is kept once
        history.insert(batchSample(20, [9, 11, 15, 19]), now: minute(20))
        // a queued sample arriving after a newer one
        history.insert(batchSample(15, [11, 12, 14]), now: minute(21))
        XCTAssertEqual(history.heartRates.map(\.date), [1, 3, 5, 7, 9, 11, 12, 14, 15, 19].map(minute))
        XCTAssertEqual(history.heartRates.map(\.bpm), [61, 63, 65, 67, 69, 71, 72, 74, 75, 79])
        XCTAssertEqual(history.heartRateSamples(since: minute(12)).map(\.date), [12, 14, 15, 19].map(minute))
        XCTAssertEqual(history.heartRateSamples(since: minute(19).addingTimeInterval(1)), [])
        XCTAssertEqual(history.latestHeartRate, WatchHeartRate(bpm: 79, date: minute(19)))

        // an older watch app: only the single value
        history.insert(activity(25, heartRate: 70, heartRateAt: 24), now: minute(25))
        XCTAssertEqual(history.heartRates.last, WatchHeartRate(bpm: 70, date: minute(24)))
        // what Home shows is unchanged: the newest while fresh
        XCTAssertEqual(history.heartRate(now: minute(30))?.bpm, 70)

        // older than the retention goes
        history.prune(now: minute(1).addingTimeInterval(WatchActivityHistory.retention + 1))
        XCTAssertEqual(history.heartRates.first?.date, minute(3))
    }

    func testHistoryBoundsTheHeartRateMeasurements() {
        var history = WatchActivityHistory()
        let count = WatchActivityHistory.maxCount + 20
        // a measurement every 6 seconds, all within the retention
        var sample = activity(100, heartRate: nil)
        sample.heartRates = (0 ..< count).map {
            WatchHeartRateSample(date: minute(100).addingTimeInterval(-6 * Double(count - $0)), bpm: 60)
        }
        history.insert(sample, now: minute(100))
        XCTAssertEqual(history.heartRates.count, WatchActivityHistory.maxCount)
        XCTAssertEqual(history.heartRates.last?.date, minute(100).addingTimeInterval(-6))
        // measurements beyond the clock skew or older than the retention are not kept
        var odd = activity(101, heartRate: nil)
        odd.heartRates = [
            WatchHeartRateSample(date: minute(101).addingTimeInterval(WatchActivityHistory.maxClockSkew + 1), bpm: 60),
            WatchHeartRateSample(date: minute(101).addingTimeInterval(-WatchActivityHistory.retention - 1), bpm: 60)
        ]
        history.insert(odd, now: minute(101))
        XCTAssertEqual(history.heartRates.last?.date, minute(100).addingTimeInterval(-6))
        XCTAssertEqual(history.heartRates.count, WatchActivityHistory.maxCount)
    }

    // MARK: Statistics

    func testArrivalDetailsDecodeAbsent() throws {
        let old = try JSONDecoder().decode(
            WatchActivityArrival.self,
            from: Data(#"{"arrivedAt":800000005,"sampleAt":800000000,"source":"foreground","transport":"message"}"#.utf8)
        )
        XCTAssertNil(old.wake)
        XCTAssertNil(old.launched)
        XCTAssertNil(old.refreshPreferredAt)
        XCTAssertNil(old.lastPull)
        XCTAssertNil(old.heartRateCount)
        XCTAssertNil(old.refreshDelay)

        var new = arrival(5)
        new.wake = "refresh"
        new.launched = true
        new.refreshPreferredAt = minute(3)
        new.lastPull = WatchPullOutcome(at: minute(5), replied: true, duration: 1.5, reloaded: true)
        new.heartRateCount = 4
        XCTAssertEqual(new.refreshDelay, 120)
        XCTAssertEqual(try JSONDecoder().decode(WatchActivityArrival.self, from: JSONEncoder().encode(new)), new)
    }

    func testArrivalLogIsBoundedByAge() {
        var log = WatchActivityArrivalLog()
        log.record(arrival(0))
        log.record(arrival(1))
        log.record(arrival(WatchActivityArrivalLog.maxAge / 60 + 0.5))
        XCTAssertEqual(log.arrivals.map(\.sampleAt), [minute(1), minute(WatchActivityArrivalLog.maxAge / 60 + 0.5)])
        XCTAssertGreaterThanOrEqual(WatchActivityArrivalLog.capacity, 2000)
        // a saved log with older arrivals is bounded the same way when read
        XCTAssertEqual(
            WatchActivityArrivalLog(arrivals: [arrival(0), arrival(1), arrival(WatchActivityArrivalLog.maxAge / 60 + 0.5)]),
            log
        )
        let pushes = ComplicationPushLog(records: [0, ComplicationPushLog.maxAge + 60].map {
            ComplicationPushRecord(
                at: minute(0).addingTimeInterval($0),
                reason: "urgentLow",
                remainingAfter: 3,
                sinceContact: nil
            )
        })
        XCTAssertEqual(pushes.records.map(\.at), [minute(0).addingTimeInterval(ComplicationPushLog.maxAge + 60)])
    }

    /// The debug screen lists only the newest arrivals, newest first, however many are held.
    func testArrivalListShowsTheNewestOnly() {
        var log = WatchActivityArrivalLog()
        for index in 0 ..< WatchActivityArrivalLog.shownArrivals + 50 {
            log.record(arrival(Double(index)))
        }
        let shown = log.newest()
        XCTAssertEqual(shown.count, WatchActivityArrivalLog.shownArrivals)
        XCTAssertEqual(shown.first?.sampleAt, minute(Double(WatchActivityArrivalLog.shownArrivals + 49)))
        XCTAssertEqual(shown.last?.sampleAt, minute(50))
        XCTAssertEqual(WatchActivityArrivalLog().newest(), [])
        let top = Double(WatchActivityArrivalLog.shownArrivals + 49)
        XCTAssertEqual(log.newest(3).map(\.sampleAt), [top, top - 1, top - 2].map { minute($0) })
    }

    func testPushLogIsBoundedAndStored() throws {
        var log = ComplicationPushLog()
        for index in 0 ..< ComplicationPushLog.capacity + 5 {
            log
                .record(ComplicationPushRecord(
                    at: minute(Double(index)),
                    reason: "gapFill",
                    remainingAfter: 49,
                    sinceContact: nil
                ))
        }
        XCTAssertEqual(log.records.count, ComplicationPushLog.capacity)
        XCTAssertEqual(log.records.first?.at, minute(5))
        log.record(ComplicationPushRecord(
            at: minute(1004).addingTimeInterval(ComplicationPushLog.maxAge + 60),
            reason: "urgentLow",
            remainingAfter: 3,
            sinceContact: 90
        ))
        XCTAssertEqual(log.records.count, 1)

        try withDefaults("ComplicationPushLogStoreTests") { defaults in
            XCTAssertEqual(ComplicationPushLogStore.load(from: defaults), ComplicationPushLog())
            ComplicationPushLogStore.save(log, to: defaults)
            XCTAssertEqual(ComplicationPushLogStore.load(from: defaults), log)
        }
    }

    func testPercentiles() {
        let values: [TimeInterval] = [10, 1, 9, 2, 8, 3, 7, 4, 6, 5]
        XCTAssertEqual(WatchFeedStatistics.percentile(values, 0.9), 9)
        XCTAssertEqual(WatchFeedStatistics.percentile(values, 0.5), 5)
        XCTAssertEqual(WatchFeedStatistics.percentile(values, 1), 10)
        XCTAssertEqual(WatchFeedStatistics.percentile([7], 0.9), 7)
        XCTAssertEqual(WatchFeedStatistics.percentile([1, 2], 0.9), 2)
        XCTAssertNil(WatchFeedStatistics.percentile([], 0.9))
        XCTAssertNil(WatchFeedStatistics.Spread([]))
    }

    private func wake(
        _ date: Date,
        _ wake: WatchWakeKind?,
        preferred: Date? = nil,
        pull: WatchPullOutcome? = nil,
        heartRates: Int? = nil,
        chain: Int? = nil
    ) -> WatchActivityArrival {
        WatchActivityArrival(
            arrivedAt: date.addingTimeInterval(5),
            sampleAt: date,
            source: "background",
            transport: .message,
            wake: wake?.rawValue,
            launched: nil,
            refreshPreferredAt: preferred,
            refreshChain: chain,
            lastPull: pull,
            heartRateCount: heartRates
        )
    }

    func testStatisticsPerHourAndOverThePeriod() throws {
        let answered = WatchPullOutcome(at: clock(10, 0), replied: true, duration: 0.5, reloaded: true)
        let unanswered = WatchPullOutcome(at: clock(10, 40), replied: false, duration: nil, reloaded: nil)
        let arrivals = [
            wake(clock(9, 0, day: 13), .refresh, preferred: clock(8, 0, day: 13)),
            wake(clock(10, 0), .refresh, preferred: clock(9, 58), pull: answered, heartRates: 4, chain: 0),
            // the same pull again on the next sample
            wake(clock(10, 10), .push, pull: answered, heartRates: 2),
            wake(clock(10, 40), .refresh, preferred: clock(10, 20), pull: unanswered, heartRates: 0, chain: 2),
            wake(clock(11, 5), nil),
            wake(clock(11, 6), .foreground)
        ]
        let pushes = [
            ComplicationPushRecord(at: clock(9, 0, day: 13), reason: "gapFill", remainingAfter: 45, sinceContact: 600),
            ComplicationPushRecord(at: clock(10, 20), reason: "gapFill", remainingAfter: 40, sinceContact: 600),
            ComplicationPushRecord(at: clock(10, 50), reason: "significantChange", remainingAfter: 39, sinceContact: 600)
        ]
        let day = WatchFeedStatistics(arrivals: arrivals, pushes: pushes, now: clock(11, 30), period: .hours(24), calendar: utc)
        XCTAssertEqual(day.hours.count, 24)
        XCTAssertEqual(day.contacts, 5)
        XCTAssertEqual(day.hours[10].wakes, ["refresh": 2, "push": 1])
        XCTAssertEqual(day.hours[11].wakes, [WatchFeedStatistics.unknownWake: 1, "foreground": 1])
        XCTAssertTrue(day.hours[9].isEmpty)
        // gaps by the hour of the later contact
        XCTAssertEqual(day.hours[10].gaps, [600, 1800])
        XCTAssertEqual(day.hours[10].medianGap, 1200)
        XCTAssertEqual(day.hours[11].gaps, [1500, 60])
        XCTAssertEqual(day.hours[11].longestGap, 1500)
        XCTAssertEqual(day.hours[10].medianHeartRateCount, 2)
        XCTAssertNil(day.hours[11].medianHeartRateCount)
        XCTAssertEqual(day.gaps?.median, 1050)
        XCTAssertEqual(day.gaps?.p90, 1800)
        XCTAssertEqual(day.gaps?.max, 1800)

        let delay = try XCTUnwrap(day.refreshDelay)
        XCTAssertEqual(delay.count, 2)
        XCTAssertEqual(delay.median, 660)
        XCTAssertEqual(delay.p90, 1200)
        XCTAssertEqual(delay.max, 1200)
        XCTAssertEqual(day.refreshDelayByChain["0"]?.max, 120)
        XCTAssertEqual(day.refreshDelayByChain["fallback"]?.max, 1200)
        XCTAssertNil(day.refreshDelayByChain["1"])
        XCTAssertEqual(day.hours[10].refreshDelays, [120, 1200])
        XCTAssertEqual(day.hours[10].medianRefreshDelay, 660)

        XCTAssertEqual(day.pulls, 2)
        XCTAssertEqual(day.pullsReplied, 1)
        XCTAssertEqual(day.pullsReloaded, 1)
        XCTAssertEqual(day.pushes, 2)
        XCTAssertEqual(day.pushesByReason, ["gapFill": 1, "significantChange": 1])
        XCTAssertEqual(day.hours[10].pushes, ["gapFill": 1, "significantChange": 1])
        XCTAssertEqual(day.lowestRemaining, 39)

        let week = WatchFeedStatistics(arrivals: arrivals, pushes: pushes, now: clock(11, 30), period: .days(7), calendar: utc)
        XCTAssertEqual(week.contacts, 6)
        XCTAssertEqual(week.hours[9].wakes, ["refresh": 1])
        XCTAssertEqual(week.refreshDelay?.max, 3600)
        XCTAssertEqual(week.pushes, 3)
        XCTAssertEqual(week.lowestRemaining, 39)

        let empty = WatchFeedStatistics(arrivals: [], pushes: [], now: clock(11, 30), period: .hours(24), calendar: utc)
        XCTAssertEqual(empty.contacts, 0)
        XCTAssertNil(empty.gaps)
        XCTAssertNil(empty.refreshDelay)
        XCTAssertNil(empty.lowestRemaining)
        XCTAssertTrue(empty.hours.allSatisfy(\.isEmpty))
    }

    func testExportIsCSVOfTimesAndKinds() {
        var full = wake(
            clock(10, 0),
            .refresh,
            preferred: clock(9, 58),
            pull: WatchPullOutcome(at: clock(10, 0), replied: true, duration: 0.5, reloaded: true),
            heartRates: 4,
            chain: 1
        )
        full.launched = true
        let bare = WatchActivityArrival(
            arrivedAt: clock(11, 5, 5),
            sampleAt: clock(11, 5),
            source: "a,\"b\"",
            transport: .userInfo
        )
        let push = ComplicationPushRecord(at: clock(10, 20), reason: "gapFill", remainingAfter: 40, sinceContact: 300)
        let csv = WatchFeedExport.csv(arrivals: [bare, full], pushes: [push])
        let lines = csv.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        XCTAssertEqual(lines, [
            WatchFeedExport.header,
            "arrival,2026-12-14T10:00:05Z,2026-12-14T10:00:00Z,background,message,refresh,1,2026-12-14T09:58:00Z,1,2026-12-14T10:00:00Z,1,0.5,1,4,,,,,,,,",
            "arrival,2026-12-14T11:05:05Z,2026-12-14T11:05:00Z,\"a,\"\"b\"\"\",userInfo,,,,,,,,,,,,,,,,,",
            "push,2026-12-14T10:20:00Z,,,,,,,,,,,,,gapFill,40,300.0,,,,,",
            ""
        ])
        XCTAssertEqual(WatchFeedExport.header.split(separator: ",").count, 22)
        XCTAssertEqual(lines[1].split(separator: ",", omittingEmptySubsequences: false).count, 22)
        XCTAssertEqual(lines[3].split(separator: ",", omittingEmptySubsequences: false).count, 22)
        XCTAssertEqual(WatchFeedExport.csv(arrivals: [], pushes: []), WatchFeedExport.header + "\n")
    }

    // MARK: Sensor wakes and the loop

    private func cycle(_ start: Date, lasting: TimeInterval? = 10, reading: Date?) -> WatchLoopCycle {
        WatchLoopCycle(startedAt: start, endedAt: lasting.map { start.addingTimeInterval($0) }, readingAt: reading)
    }

    private func sensorWake(
        _ date: Date,
        arrived: Date,
        _ transport: WatchActivityTransport,
        route: WatchActivityRoute? = nil
    ) -> WatchActivityArrival {
        WatchActivityArrival(
            arrivedAt: arrived,
            sampleAt: date,
            source: "background",
            transport: transport,
            wake: WatchWakeKind.bluetooth.rawValue,
            route: route?.rawValue
        )
    }

    /// A sensor reading's sample goes directly when it can and is queued otherwise, once, also after a failure.
    func testActivityRoutes() {
        for trigger in [WatchActivitySendSchedule.Trigger.sensorReading, .becameActive, .tick] {
            XCTAssertEqual(WatchActivityRoute(trigger: trigger, isReachable: true), .direct)
            XCTAssertEqual(WatchActivityRoute(trigger: trigger, isReachable: false), .queued)
        }
        for trigger in [WatchActivitySendSchedule.Trigger.push, .connectivity, .refresh] {
            XCTAssertEqual(WatchActivityRoute(trigger: trigger, isReachable: true), .queued)
        }
        XCTAssertEqual(WatchActivityRoute.direct.fallback, .queuedAfterFailure)
        XCTAssertNil(WatchActivityRoute.queued.fallback)
        XCTAssertNil(WatchActivityRoute.queuedAfterFailure.fallback)
    }

    func testSampleRouteRoundTripsAndDecodesTolerantly() throws {
        var sample = activity(3)
        sample.route = WatchActivityRoute.direct.rawValue
        XCTAssertEqual(try WatchActivitySample.decoded(from: XCTUnwrap(sample.encoded())), sample)
        XCTAssertNil(WatchActivitySample.decoded(from: Data(#"{"timestamp":1}"#.utf8))?.route)
        let odd = try XCTUnwrap(WatchActivitySample.decoded(from: Data(#"{"timestamp":1,"route":3,"steps":5}"#.utf8)))
        XCTAssertNil(odd.route)
        XCTAssertEqual(odd.steps, 5)
    }

    /// A message that failed on the watch and still arrived, then its queued copy: one sample, one arrival.
    func testAFailedMessagesCopyIsNotCountedTwice() {
        var direct = activity(3, steps: 100)
        direct.heartRates = [WatchHeartRateSample(date: minute(2), bpm: 61), WatchHeartRateSample(date: minute(3), bpm: 70)]
        direct.route = WatchActivityRoute.direct.rawValue
        var copy = direct
        copy.route = WatchActivityRoute.queuedAfterFailure.rawValue
        let newer = activity(8, steps: 150)

        for order in [[direct, copy, newer], [direct, newer, copy], [copy, newer, direct]] {
            var history = WatchActivityHistory()
            order.forEach { history.insert($0, now: minute(9)) }
            XCTAssertEqual(history.samples.map(\.timestamp), [minute(3), minute(8)])
            XCTAssertEqual(history.heartRates.map(\.date), [minute(2), minute(3), minute(8)])
            XCTAssertEqual(history.latestStepCount?.count, 150)
            XCTAssertEqual(history.steps(inLast: .minutes(5), now: minute(8))?.steps, 50)
        }

        var log = WatchActivityArrivalLog()
        XCTAssertTrue(log.record(sensorWake(minute(3), arrived: minute(3.1), .message, route: .direct)))
        XCTAssertFalse(log.record(sensorWake(minute(3), arrived: minute(4), .userInfo, route: .queuedAfterFailure)))
        XCTAssertEqual(log.arrivals.map(\.transport), [.message])
    }

    func testArrivalAgainstACycle() {
        let ran = cycle(clock(12, 0, 10), lasting: 20, reading: clock(12, 0))
        func timing(_ second: Int, _ cycle: WatchLoopCycle) -> WatchLoopTiming {
            WatchLoopTiming(arrivedAt: clock(12, 0, second), cycle: cycle)
        }
        XCTAssertEqual(timing(7, ran).position, .before)
        XCTAssertEqual(timing(7, ran).lag, -3)
        XCTAssertEqual(timing(10, ran).position, .before)
        XCTAssertEqual(timing(11, ran).position, .during)
        XCTAssertEqual(timing(30, ran).position, .during)
        XCTAssertEqual(timing(31, ran).position, .after)
        XCTAssertEqual(timing(31, ran).lag, 21)

        // running, or never ended
        let open = cycle(clock(12, 0, 10), lasting: nil, reading: clock(12, 0))
        XCTAssertEqual(timing(50, open).position, .during)
        XCTAssertEqual(WatchLoopTiming(arrivedAt: clock(12, 6), cycle: open).position, .after)
    }

    func testCycleForTheSameReading() {
        let first = cycle(clock(12, 0, 10), reading: clock(12, 0))
        let retry = cycle(clock(12, 2), reading: clock(12, 0).addingTimeInterval(0.002))
        // the phone heard the reading 3 minutes late: nearer in time to the next reading's wake
        let late = cycle(clock(12, 8), reading: clock(12, 5))
        let blind = cycle(clock(12, 9), reading: nil)
        let next = cycle(clock(12, 10, 10), reading: clock(12, 10))
        let cycles = WatchLoopTiming.firstCycles([first, retry, late, blind, next])
        XCTAssertEqual(cycles, [first, late, next])

        XCTAssertEqual(WatchLoopTiming.cycle(forSampleAt: clock(12, 0, 3), in: cycles), first)
        XCTAssertEqual(WatchLoopTiming.cycle(forSampleAt: clock(12, 4, 58), in: cycles), late)
        XCTAssertEqual(WatchLoopTiming.cycle(forSampleAt: clock(12, 10, 4), in: cycles), next)
        XCTAssertNil(WatchLoopTiming.cycle(forSampleAt: clock(12, 15), in: cycles))
        XCTAssertNil(WatchLoopTiming.cycle(forSampleAt: clock(12, 0), in: []))
    }

    func testLoopTimingStatisticsByRoute() throws {
        let cycles = [0, 5, 10, 15, 20, 25].map { cycle(clock(12, $0, 10), lasting: 20, reading: clock(12, $0)) }
        let arrivals = [
            // before the first recorded cycle: nothing to compare with
            sensorWake(clock(11, 55), arrived: clock(11, 55, 5), .userInfo),
            sensorWake(clock(12, 5), arrived: clock(12, 5, 7), .message, route: .direct),
            sensorWake(clock(12, 10), arrived: clock(12, 10, 12), .message, route: .direct),
            sensorWake(clock(12, 15), arrived: clock(12, 16), .userInfo, route: .queued),
            sensorWake(clock(12, 20), arrived: clock(12, 20, 40), .userInfo, route: .queuedAfterFailure),
            // a sample of another wake is no sensor wake, but counts as a fresh sample
            wake(clock(12, 24), .foreground),
            // no cycle for this reading
            sensorWake(clock(12, 30), arrived: clock(12, 30, 2), .message, route: .direct)
        ]
        let statistics = WatchLoopTimingStatistics(arrivals: arrivals, cycles: cycles, now: clock(12, 31))
        XCTAssertEqual(statistics.routes.map(\.route), [.direct, .queued, .queuedAfterFailure])

        let direct = statistics.routes[0]
        XCTAssertEqual(direct.count, 3)
        XCTAssertEqual(direct.withoutCycle, 1)
        XCTAssertEqual(direct.positions, [.before: 1, .during: 1])
        XCTAssertEqual(direct.share(.before), 50)
        XCTAssertEqual(direct.share(.after), 0)
        XCTAssertEqual(direct.lag?.median, -0.5)
        XCTAssertEqual(direct.lag?.p90, 2)

        XCTAssertEqual(statistics.routes[1].count, 1)
        XCTAssertEqual(statistics.routes[1].share(.after), 100)
        XCTAssertEqual(statistics.routes[1].lag?.median, 50)
        XCTAssertEqual(statistics.routes[2].share(.after), 100)

        // fresh at 12:05 and, by the app in front, at 12:25
        XCTAssertEqual(statistics.cycles, 6)
        XCTAssertEqual(statistics.cyclesWithoutFreshSample, 4)

        // a period leaves out what is older
        let recent = WatchLoopTimingStatistics(arrivals: arrivals, cycles: cycles, now: clock(12, 31), period: .minutes(13))
        XCTAssertEqual(recent.cycles, 2)
        XCTAssertEqual(recent.routes.map(\.route), [.direct, .queuedAfterFailure])

        let empty = WatchLoopTimingStatistics(arrivals: arrivals, cycles: [], now: clock(12, 31))
        XCTAssertEqual(empty.routes, [])
        XCTAssertEqual(empty.cycles, 0)
        let unmatched = WatchLoopTimingStatistics(
            arrivals: [sensorWake(clock(12, 30), arrived: clock(12, 30, 2), .message)], cycles: cycles, now: clock(12, 31)
        )
        XCTAssertNil(unmatched.routes[0].share(.before))
        XCTAssertNil(unmatched.routes[0].lag)

        // the transport decides without the watch's word, as from an older watch app
        XCTAssertEqual(WatchLoopTimingStatistics.route(of: sensorWake(clock(12, 0), arrived: clock(12, 0), .userInfo)), .queued)
        XCTAssertEqual(WatchLoopTimingStatistics.route(of: sensorWake(clock(12, 0), arrived: clock(12, 0), .message)), .direct)
    }

    func testCycleLogIsBoundedAndStored() throws {
        var log = WatchLoopCycleLog()
        XCTAssertFalse(log.ended(at: minute(0)))
        for index in 0 ..< WatchLoopCycleLog.capacity + 10 {
            log.started(at: minute(Double(index)), readingAt: minute(Double(index)))
            XCTAssertTrue(log.ended(at: minute(Double(index) + 0.5)))
        }
        XCTAssertEqual(log.cycles.count, WatchLoopCycleLog.capacity)
        XCTAssertEqual(log.cycles.first?.startedAt, minute(10))
        XCTAssertEqual(log.cycles.last?.endedAt, log.cycles.last?.startedAt.addingTimeInterval(30))
        XCTAssertFalse(log.ended(at: minute(5000)))

        log.started(at: minute(6000), readingAt: nil)
        try withDefaults("WatchLoopCycleStoreTests") { defaults in
            XCTAssertEqual(WatchLoopCycleStore.load(from: defaults).cycles, [])
            WatchLoopCycleStore.save(log, to: defaults)
            var loaded = WatchLoopCycleStore.load(from: defaults)
            XCTAssertEqual(loaded.cycles, log.cycles)
            // left open by the earlier process
            XCTAssertFalse(loaded.ended(at: minute(7000)))
            XCTAssertNil(loaded.cycles.last?.endedAt)
        }
    }

    func testExportHasTheLoopsCycles() {
        let ran = cycle(clock(12, 0, 10), lasting: 20, reading: clock(12, 0))
        let csv = WatchFeedExport.csv(
            arrivals: [sensorWake(clock(12, 0, 2), arrived: clock(12, 0, 7), .message, route: .direct)],
            pushes: [],
            cycles: [ran]
        )
        let lines = csv.split(separator: "\n").map(String.init)
        XCTAssertEqual(
            lines[1],
            "arrival,2026-12-14T12:00:07Z,2026-12-14T12:00:02Z,background,message,bluetooth,,,,,,,,,,,,direct,2026-12-14T12:00:10Z,before,-3.0,2026-12-14T12:00:30Z"
        )
        XCTAssertEqual(
            lines[2],
            "cycle,2026-12-14T12:00:10Z,2026-12-14T12:00:00Z,,,,,,,,,,,,,,,,2026-12-14T12:00:10Z,,,2026-12-14T12:00:30Z"
        )
        for line in lines {
            XCTAssertEqual(line.split(separator: ",", omittingEmptySubsequences: false).count, 22)
        }
    }

    /// The feed hears of the cycles from the bus alone, with the newest CGM reading of their start.
    func testFeedRecordsTheLoopsCycles() async throws {
        let suite = "WatchActivityFeedCycleTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let coordinator = AppCoordinator()
        let feed = WatchActivityFeed(appCoordinator: coordinator, defaults: defaults)
        func glucose(_ date: Date, _ type: GlucoseType) -> BloodGlucose {
            BloodGlucose(
                glucose: 100, date: Decimal(date.timeIntervalSince1970 * 1000), dateString: date, type: type.rawValue
            )
        }
        let reading = Date().addingTimeInterval(-7)
        let readings = [glucose(reading.addingTimeInterval(3), .manual), glucose(reading, .sgv)]
        coordinator.setGlucoseHistory(raw: readings, smoothed: readings, frequencyFiltered: readings)
        let before = Date()
        coordinator.setIsLooping(true)
        coordinator.setIsLooping(false)
        let after = Date()

        var recorded: WatchLoopCycle?
        for _ in 0 ..< 200 where recorded?.endedAt == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
            recorded = WatchLoopCycleStore.load(from: defaults).cycles.last
        }
        let found = try XCTUnwrap(recorded)
        XCTAssertEqual(found.readingAt, reading)
        XCTAssertTrue((before ... after).contains(found.startedAt))
        XCTAssertTrue(try (found.startedAt ... after).contains(XCTUnwrap(found.endedAt)))

        // a sample of a sensor wake with its route, its queued copy left out
        var sample = WatchActivitySample(timestamp: before, source: .background, wake: .bluetooth)
        sample.route = WatchActivityRoute.direct.rawValue
        feed.receive(sample, transport: .message, now: before.addingTimeInterval(1))
        sample.route = WatchActivityRoute.queuedAfterFailure.rawValue
        feed.receive(sample, transport: .userInfo, now: before.addingTimeInterval(9))
        let arrivals = WatchActivityArrivalStore.load(from: defaults).arrivals
        XCTAssertEqual(arrivals.map(\.route), [WatchActivityRoute.direct.rawValue])
        XCTAssertEqual(feed.history(now: before).samples.count, 1)
    }

    // MARK: - Glucose row headroom

    /// SF Compact (Rounded): the watch's system font, per point of size
    private func headroomLine(_ size: Double, cap: Double = 0.670) -> WatchRowHeadroom.Item {
        .line(ascender: 0.952 * size, descender: -0.241 * size, leading: 0, capHeight: cap * size)
    }

    private func glucoseRow(size: Double, callout: Double?, footnote: Double, rangeBar: Bool = false) -> [WatchRowHeadroom.Item] {
        let trend = (size * 0.7).rounded()
        var items = [headroomLine(size), headroomLine(trend, cap: 0.667)]
        if rangeBar { items.append(.init(height: size * 0.72, inkTop: 0)) }
        items.append(.stack([callout.map { headroomLine($0, cap: 0.667) }, headroomLine(footnote, cap: 0.667)].compactMap { $0 }))
        return items
    }

    func testALineIsItsFontsHeightWithTheInkAtCapHeight() {
        let item = headroomLine(34)
        XCTAssertEqual(item.height, 34 * 1.193, accuracy: 0.001)
        XCTAssertEqual(item.inkTop, 34 * (0.952 - 0.670), accuracy: 0.001)
        let stacked = WatchRowHeadroom.Item.stack([headroomLine(16), headroomLine(14)])
        XCTAssertEqual(stacked.height, 30 * 1.193, accuracy: 0.001)
        XCTAssertEqual(stacked.inkTop, headroomLine(16).inkTop, accuracy: 0.001)
    }

    func testTheValueAloneRisesByItsHeadroomLessTheMargin() {
        XCTAssertEqual(WatchRowHeadroom.pull([headroomLine(34)]), 34 * 0.282 - 1, accuracy: 0.001)
        XCTAssertEqual(WatchRowHeadroom.pull([]), 0)
        XCTAssertEqual(WatchRowHeadroom.pull([.init(height: 10, inkTop: 0)]), 0)
    }

    /// The delta's line sits higher in the row than the digits' tops: it limits the rise, so neither rises past the row.
    func testTheItemClosestToTheTopLimitsTheRise() {
        let withDelta = WatchRowHeadroom.pull(glucoseRow(size: 34, callout: 16, footnote: 14))
        XCTAssertEqual(withDelta, (34 * 1.193 - 30 * 1.193) / 2 + 16 * 0.285 - 1, accuracy: 0.001)
        let ageOnly = WatchRowHeadroom.pull(glucoseRow(size: 34, callout: nil, footnote: 14))
        XCTAssertEqual(ageOnly, WatchRowHeadroom.pull([headroomLine(34)]), accuracy: 0.001)
        let classic = WatchRowHeadroom.pull(glucoseRow(size: 42, callout: 16, footnote: 14))
        XCTAssertGreaterThan(classic, withDelta)
        XCTAssertLessThanOrEqual(classic, WatchRowHeadroom.pull([headroomLine(42)]))
        // the range bar's top is the digits' height under the row's top
        let workout = WatchRowHeadroom.pull(glucoseRow(size: 34, callout: nil, footnote: 14, rangeBar: true))
        XCTAssertEqual(workout, (34 * 1.193 - 34 * 0.72) / 2 - 1, accuracy: 0.001)
    }

    /// At every text size the page allows, nothing's ink is pulled above the row's top.
    func testNoInkRisesAboveTheRow() {
        for scale in stride(from: 0.8, through: 1.6, by: 0.05) {
            let items = glucoseRow(size: 34 * scale, callout: 16 * scale, footnote: 14 * scale, rangeBar: true)
            let pull = WatchRowHeadroom.pull(items)
            let height = items.map(\.height).max() ?? 0
            for item in items {
                XCTAssertGreaterThanOrEqual((height - item.height) / 2 + item.inkTop - pull, 1 - 0.000_1)
            }
            XCTAssertGreaterThanOrEqual(pull, 0)
        }
    }
}

/// A reading that ends when the test says so.
@MainActor private final class FakeWakeReader {
    private var continuations: [CheckedContinuation<Void, Never>] = []

    var waiting: Int { continuations.count }

    func read() async {
        await withCheckedContinuation { continuations.append($0) }
    }

    func finish() {
        let finished = continuations
        continuations = []
        finished.forEach { $0.resume() }
    }

    func waitForReads(_ count: Int) async {
        for _ in 0 ..< 1000 where continuations.count < count {
            await Task.yield()
        }
    }
}

@MainActor private final class WakeLog {
    var entries: [String] = []
    var lastSent: Date?
}
