@testable import BoostIAPS
import XCTest

final class BoostEventsTests: XCTestCase {
    private typealias Kind = BoostEvent.Kind
    private let t0 = BoostFixture.noon

    // MARK: Helpers

    /// A dosing cycle `minutes` after `t0`, no SMB, the meal engine idle, awake.
    private func record(
        _ minutes: Double,
        _ mode: BoostDecisionRecord.Mode = .dosing,
        edit: (inout BoostDecisionRecord) -> Void = { _ in }
    ) -> BoostDecisionRecord {
        var r = BoostDecisionRecord(
            date: t0.addingTimeInterval(minutes * 60), mode: mode, error: "",
            enacted: mode == .dosing ? nil : .init(units: 0.1, rate: nil, duration: nil)
        )
        r.error = nil
        r.boost = .init(units: 0, rate: nil, duration: nil)
        r.tier = "ENHANCED_OREF1"
        r.v1Units = 0
        r.v6State = "IDLE"
        edit(&r)
        return r
    }

    /// Cycles every `step` minutes over `range`, each edited by `edit`.
    private func cycles(
        _ range: StrideTo<Double>,
        edit: @escaping (inout BoostDecisionRecord) -> Void = { _ in }
    ) -> [BoostDecisionRecord] {
        range.map { record($0, edit: edit) }
    }

    private func every5(_ from: Double, _ to: Double, edit: @escaping (inout BoostDecisionRecord) -> Void = { _ in })
        -> [BoostDecisionRecord]
    {
        cycles(stride(from: from, to: to, by: 5), edit: edit)
    }

    private func every1(_ from: Double, _ to: Double, edit: @escaping (inout BoostDecisionRecord) -> Void = { _ in })
        -> [BoostDecisionRecord]
    {
        cycles(stride(from: from, to: to, by: 1), edit: edit)
    }

    /// `(kind, minutes after t0)`, oldest first.
    private func derived(_ records: [BoostDecisionRecord]) -> [(Kind, Double)] {
        BoostEvents.derive(records).map { ($0.kind, Double($0.time - Int(t0.timeIntervalSince1970)) / 60) }
    }

    private func assertEvents(
        _ records: [BoostDecisionRecord],
        _ expected: [(Kind, Double)],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let got = derived(records)
        XCTAssertEqual(got.map(\.0), expected.map(\.0), file: file, line: line)
        XCTAssertEqual(got.map(\.1), expected.map(\.1), file: file, line: line)
    }

    private func confirmed(_ r: inout BoostDecisionRecord) { r.v6State = "CONFIRMED" }
    private func committed(_ r: inout BoostDecisionRecord) { r.v6State = "COMMITTED" }
    private func recovering(_ r: inout BoostDecisionRecord) { r.v6State = "RECOVERING" }
    private func observing(_ r: inout BoostDecisionRecord) { r.v6State = "OBSERVING" }

    /// The meal engine's SMB on a confirmed cycle.
    private func mealSMB(_ units: Double) -> (inout BoostDecisionRecord) -> Void {
        { r in
            r.v6State = "CONFIRMED"
            r.boost = .init(units: units, rate: nil, duration: nil)
            r.v1Units = 0.2
            r.v6Drove = true
        }
    }

    private func asleep(_ r: inout BoostDecisionRecord) { r.environment = ["sleep sleeping"] }
    private func capped(_ r: inout BoostDecisionRecord) { r.capReached = true }

    // MARK: Kinds

    func testWhereEachKindShows() {
        let onChart = Kind.allCases.filter(\.onChart)
        XCTAssertEqual(Set(onChart), [.mealConfirmed, .capReached, .asleep, .woke, .lieIn, .lieInEnded, .afterLow])
        XCTAssertEqual(
            Kind.allCases.map(\.title),
            [
                "Meal confirmed", "Meal detected", "60-min SMB cap reached", "Asleep", "Woke", "Lie-in", "Lie-in ended",
                "Night mode on", "Night mode off", "Exercise", "Recovery", "After low"
            ]
        )
        XCTAssertEqual(Kind.mealConfirmed.category, .watching)
        XCTAssertEqual(Kind.mealDetected.category, .watching)
        XCTAssertEqual(Kind.capReached.category, .limited)
        for kind in [Kind.asleep, .woke, .lieIn, .lieInEnded, .nightModeOn, .nightModeOff] {
            XCTAssertEqual(kind.category, .paused, "\(kind)")
        }
        XCTAssertEqual(Set(Kind.allCases.map(\.symbol)).count, Kind.allCases.count)
    }

    func testTitleAndIdentity() {
        let r = record(10, edit: mealSMB(1.2))
        let event = BoostEvent(kind: .mealConfirmed, record: r, units: 1.2)
        XCTAssertEqual(event.title, "Meal confirmed · 1.2 U")
        XCTAssertEqual(BoostEvent(kind: .mealConfirmed, record: r, units: 0.35).title, "Meal confirmed · 0.35 U")
        XCTAssertEqual(BoostEvent(kind: .mealConfirmed, record: r).title, "Meal confirmed")
        XCTAssertEqual(BoostEvent(kind: .asleep, record: r).title, "Asleep")
        XCTAssertEqual(event.id, "boost-mealConfirmed-\(r.time)")
        XCTAssertEqual(event.date, r.date)
        XCTAssertEqual(event.hashValue, BoostEvent(kind: .mealConfirmed, record: r, units: 1.2).hashValue)
    }

    // MARK: Meal

    func testMealConfirmedOnceWithItsDose() {
        let records = every5(0, 30) + [record(30, edit: mealSMB(1.2))] + every5(35, 60, edit: confirmed)
        let events = BoostEvents.derive(records)
        XCTAssertEqual(events.map(\.kind), [.mealConfirmed])
        XCTAssertEqual(events.first?.time, records[6].time)
        XCTAssertEqual(events.first?.units, 1.2)
        XCTAssertEqual(events.first?.title, "Meal confirmed · 1.2 U")
    }

    /// Commits, re-confirms and recovering are the same meal; so is a confirmation 55 min after the last of them.
    func testReconfirmWithinTheQuietPeriodIsTheSameMeal() {
        let records = every5(0, 10)
            + every5(10, 20, edit: confirmed)
            + every5(20, 40, edit: committed)
            + every5(40, 90, edit: recovering) // the last meal cycle at 85
            + every5(90, 140)
            + every5(140, 160, edit: confirmed)
        assertEvents(records, [(.mealDetected, 10)])
    }

    func testAMealAfterTheQuietPeriodIsNew() {
        let records = every5(0, 10)
            + every5(10, 30, edit: confirmed)
            + every5(30, 90) // idle 60 min
            + every5(90, 100, edit: confirmed)
        assertEvents(records, [(.mealDetected, 10), (.mealDetected, 90)])
    }

    /// Watching a possible meal is not an event, and the watching before a confirmation does not hide it.
    func testObservingIsNotAnEvent() {
        assertEvents(every5(0, 60, edit: observing), [])
        assertEvents(every5(0, 10) + every5(10, 30, edit: observing) + every5(30, 40, edit: confirmed), [(.mealDetected, 30)])
    }

    /// The quiet period runs from the last meal cycle: watching does not keep the episode open.
    func testObservingDoesNotKeepTheEpisode() {
        let meal = every5(0, 10) + every5(10, 20, edit: confirmed) // the last meal cycle at 15
        // watching up to the confirmation 60 min later: a new meal
        assertEvents(
            meal + every5(20, 75, edit: observing) + every5(75, 85, edit: confirmed),
            [(.mealDetected, 10), (.mealDetected, 75)]
        )
        // 55 min later: the same meal
        assertEvents(meal + every5(20, 70, edit: observing) + every5(70, 80, edit: confirmed), [(.mealDetected, 10)])
        // committed after the watching is a meal cycle too
        assertEvents(
            meal + every5(20, 75, edit: observing) + every5(75, 85, edit: committed),
            [(.mealDetected, 10), (.mealDetected, 75)]
        )
    }

    /// Exactly `mealQuietPeriod` after the last meal cycle is a new meal; a minute less is not.
    func testTheQuietPeriodBoundary() {
        let meal = every1(0, 10) + every1(10, 16, edit: confirmed) // the last meal cycle at 15
        assertEvents(meal + every1(16, 74) + every1(74, 80, edit: confirmed), [(.mealDetected, 10)])
        assertEvents(meal + every1(16, 75) + every1(75, 80, edit: confirmed), [(.mealDetected, 10), (.mealDetected, 75)])
    }

    /// Recovering extends an open episode; it does not open one.
    func testRecoveringAsTheLastMealCycle() {
        let meal = every5(0, 10) + every5(10, 20, edit: confirmed) + every5(20, 60, edit: recovering) // the last at 55
        assertEvents(meal + every5(60, 110, edit: observing) + every5(110, 120, edit: confirmed), [(.mealDetected, 10)])
        assertEvents(
            meal + every5(60, 115, edit: observing) + every5(115, 120, edit: confirmed),
            [(.mealDetected, 10), (.mealDetected, 115)]
        )
        // the episode closed at 70; recovering after that does not reopen it
        let closed = every5(0, 10) + every5(10, 15, edit: confirmed) + every5(15, 75) + every5(75, 100, edit: recovering)
            + every5(100, 110, edit: confirmed)
        assertEvents(closed, [(.mealDetected, 10), (.mealDetected, 100)])
    }

    /// Watching and idle taking turns for hours, then a confirmation: a new meal.
    func testFlappingWatchDoesNotKeepTheEpisode() {
        let flapping = every5(20, 260) { r in
            let minutes = (r.time - Int(self.t0.timeIntervalSince1970)) / 60
            if (minutes / 10) % 2 == 0 { r.v6State = "OBSERVING" }
        }
        let records = every5(0, 10) + every5(10, 20, edit: confirmed) + flapping + every5(260, 270, edit: confirmed)
        assertEvents(records, [(.mealDetected, 10), (.mealDetected, 260)])
    }

    /// A meal confirmed at 11:08, scattered watching with idle runs under an hour, then a meal confirmed at 14:32.
    func testAMealAfterHoursOfScatteredWatching() {
        // minutes after t0 (noon) of a clock time
        func at(_ hour: Int, _ minute: Int) -> Double { Double(hour * 60 + minute - 12 * 60) }
        var records = every5(at(10, 33), at(11, 8))
        records += [record(at(11, 8), edit: mealSMB(1.0))]
        records += every5(at(11, 13), at(11, 28), edit: committed)
        records += every5(at(11, 28), at(11, 43), edit: recovering)
        records += every5(at(11, 43), at(12, 23)) // idle 40 min
        records += every5(at(12, 23), at(12, 33), edit: observing)
        records += every5(at(12, 33), at(13, 13)) // idle 40 min
        records += [record(at(13, 13), edit: observing)]
        records += every5(at(13, 18), at(13, 53)) // idle 35 min
        records += [record(at(13, 54), edit: observing)]
        records += [at(13, 59), at(14, 4), at(14, 10), at(14, 16)].map { record($0) }
        records += [record(at(14, 21), edit: observing), record(at(14, 26), edit: observing)]
        records += [record(at(14, 32), edit: mealSMB(0.8))]
        records += [record(at(14, 37), edit: committed), record(at(14, 42), edit: committed)]
        let events = BoostEvents.derive(records)
        XCTAssertEqual(events.map(\.kind), [.mealConfirmed, .mealConfirmed])
        XCTAssertEqual(derived(records).map(\.1), [at(11, 8), at(14, 32)])
        XCTAssertEqual(events.map(\.units), [1.0, 0.8])
    }

    /// Confirmed without an SMB: the meal engine's first SMB within 15 minutes is its dose.
    func testAMealDoseFromALaterCycle() {
        let records = every5(0, 10) + every5(10, 20, edit: confirmed) + [record(20, edit: mealSMB(0.8))]
            + every5(25, 40, edit: confirmed)
        let events = BoostEvents.derive(records)
        XCTAssertEqual(events.map(\.kind), [.mealConfirmed])
        XCTAssertEqual(events.first?.time, records[2].time)
        XCTAssertEqual(events.first?.units, 0.8)
        // the dose after the lookahead is not taken
        let late = every5(0, 10) + every5(10, 30, edit: confirmed) + [record(30, edit: mealSMB(0.8))]
        let lateEvents = BoostEvents.derive(late)
        XCTAssertEqual(lateEvents.map(\.kind), [.mealDetected])
        XCTAssertNil(lateEvents.first?.units)
        XCTAssertEqual(lateEvents.first?.title, "Meal detected")
        // nor a tier SMB
        let tier = every5(0, 10) + every5(10, 15, edit: confirmed) + [record(15) { r in
            r.v6State = "CONFIRMED"
            r.boost = .init(units: 0.4, rate: nil, duration: nil)
            r.v1Units = 0.4
            r.tier = "UAM_BOOST"
        }]
        XCTAssertNil(BoostEvents.derive(tier).first?.units)
    }

    func testMealDetail() {
        let held = every5(0, 10) + [record(10) { r in
            self.mealSMB(0.6)(&r)
            r.tranche = "held 0.6 U"
        }]
        XCTAssertEqual(BoostEvents.derive(held).first?.detail, "0.6 U held (tranche)")
        let capped = every5(0, 10) + [record(10) { r in
            r.v6State = "CONFIRMED"
            r.capReached = true
        }]
        XCTAssertEqual(BoostEvents.derive(capped).first { $0.kind == .mealDetected }?.detail, "no dose: 60-min cap")
    }

    /// Confirmed with no insulin then or within the look-ahead: "Meal detected", list only, the strip's reason.
    func testAMealWithoutADoseIsDetectedNotConfirmed() {
        let nightGate: (inout BoostDecisionRecord) -> Void = { r in
            r.v6State = "CONFIRMED"
            r.gateClosedBy = "night window"
        }
        let records = every5(0, 10) + every5(10, 40, edit: nightGate)
        let events = BoostEvents.derive(records)
        XCTAssertEqual(events.map(\.kind), [.mealDetected])
        XCTAssertEqual(events.first?.title, "Meal detected")
        XCTAssertEqual(events.first?.detail, "no dose: night")
        XCTAssertFalse(Kind.mealDetected.onChart)
        var home = BoostHomeState()
        var settings = BoostSettings()
        settings.enabled = true
        home.apply(settings)
        home.update(history: records.reversed(), now: t0.addingTimeInterval(40 * 60))
        XCTAssertEqual(home.shownEvents.map(\.kind), [.mealDetected])
        XCTAssertEqual(home.chartEvents, [])
        // asleep, a high temp target, SMBs off, a limit, or none kept
        let reasons: [((inout BoostDecisionRecord) -> Void, String)] = [
            ({ $0.gateClosedBy = "sleep"
                $0.environment = ["sleep sleeping"] }, "no dose: asleep"),
            ({ $0.gateClosedBy = "high temp target" }, "no dose: high target"),
            ({ $0.gateClosedBy = "high override target" }, "no dose: high target"),
            ({ $0.nightMode = true }, "no dose: night mode"),
            ({ $0.smbBlocked = "SMB off" }, "no dose: SMBs off (override)"),
            ({ $0.limits = ["smb interval"] }, "no dose: SMB interval"),
            ({ _ in }, "no dose")
        ]
        for (edit, detail) in reasons {
            let r = every5(0, 10) + [record(10) { r in
                r.v6State = "CONFIRMED"
                edit(&r)
            }]
            XCTAssertEqual(BoostEvents.derive(r).first { $0.kind == .mealDetected }?.detail, detail)
        }
        // with a dose it is confirmed, on the chart too
        let dosed = every5(0, 10) + [record(10, edit: mealSMB(0.9))]
        XCTAssertEqual(BoostEvents.derive(dosed).map(\.title), ["Meal confirmed · 0.9 U"])
        XCTAssertTrue(Kind.mealConfirmed.onChart)
        // a dose arriving within the look-ahead turns it into a confirmed meal
        let later = every5(0, 10) + every5(10, 20, edit: nightGate) + [record(20, edit: mealSMB(0.5))]
        XCTAssertEqual(BoostEvents.derive(later).map(\.title), ["Meal confirmed · 0.5 U"])
        XCTAssertEqual(BoostEvents.derive(later).first?.time, later[2].time)
    }

    // MARK: The confirm tranche

    /// The meal engine's CONFIRMED cycle as the tranche records it: `given` is the SMB (the part given now, after
    /// the limits), `held` the remainder kept back.
    private func trancheConfirm(given: Double, held: Double) -> (inout BoostDecisionRecord) -> Void {
        { r in
            r.v6State = "CONFIRMED"
            r.boost = .init(units: given, rate: nil, duration: nil)
            r.v1Units = 0.2
            r.v6Drove = true
            r.tranche = "held \(BoostCycle.fmt(held)) U"
        }
    }

    /// A COMMITTED cycle's tranche note with the meal engine driving: `units` is the SMB, the release included.
    private func trancheCycle(_ note: String?, units: Double = 0) -> (inout BoostDecisionRecord) -> Void {
        { r in
            r.v6State = "COMMITTED"
            r.boost = .init(units: units, rate: nil, duration: nil)
            r.v1Units = 0
            r.v6Drove = true
            r.tranche = note
        }
    }

    private func mealEvent(_ records: [BoostDecisionRecord]) -> BoostEvent? {
        BoostEvents.derive(records).first { $0.kind == .mealConfirmed || $0.kind == .mealDetected }
    }

    /// 1.5 U split 0.7 now and 0.8 held: the title is what was given, the detail what was held and its outcome.
    func testTheTrancheSplitAndItsRelease() {
        let split = every5(0, 10) + [record(10, edit: trancheConfirm(given: 0.7, held: 0.8))]
        XCTAssertEqual(mealEvent(split)?.title, "Meal confirmed · 0.7 U")
        XCTAssertEqual(mealEvent(split)?.detail, "0.8 U held (tranche)")
        // waiting, then released 10 min later with this cycle's own 0.1 U
        let released = split + [
            record(15, edit: trancheCycle("holding 0.8 U")),
            record(20, edit: trancheCycle("released 0.8 U", units: 0.9))
        ]
        XCTAssertEqual(mealEvent(released)?.title, "Meal confirmed · 0.7 U")
        XCTAssertEqual(mealEvent(released)?.detail, "0.8 U held (tranche), released 10 min later")
        XCTAssertEqual(mealEvent(released)?.kind, .mealConfirmed)
        // withheld, dropped, or replaced by a later confirming cycle's split: not released
        for note in ["withheld", "dropped 0.8 U (state)", "dropped 0.8 U (seam-skipped)"] {
            let kept = split + [record(15, edit: trancheCycle("holding 0.8 U")), record(20, edit: trancheCycle(note))]
            XCTAssertEqual(mealEvent(kept)?.detail, "0.8 U held (tranche), not released", note)
        }
        let replaced = split + [record(15, edit: trancheConfirm(given: 0.2, held: 0.2))]
        XCTAssertEqual(mealEvent(replaced)?.detail, "0.8 U held (tranche), not released")
        // a release a limit cut is not told; nor one past the follow-up
        let cut = split + [record(20) { r in
            self.trancheCycle("released 0.8 U", units: 0.5)(&r)
            r.limits = ["max IOB"]
        }]
        XCTAssertEqual(mealEvent(cut)?.detail, "0.8 U held (tranche)")
        let stale = split + every5(15, 55) { $0.v6State = "COMMITTED" } +
            [record(55, edit: trancheCycle("released 0.8 U", units: 0.8))]
        XCTAssertEqual(mealEvent(stale)?.detail, "0.8 U held (tranche)")
    }

    /// A one-increment dose: none given now, all of it held.
    func testTheTrancheHoldingTheWholeDose() {
        let held = every5(0, 10) + [record(10, edit: trancheConfirm(given: 0, held: 0.1))]
        XCTAssertEqual(mealEvent(held)?.kind, .mealDetected)
        XCTAssertEqual(mealEvent(held)?.detail, "no dose: 0.1 U held (tranche)")
        let dropped = held + [record(15, edit: trancheCycle("holding 0.1 U")), record(20, edit: trancheCycle("withheld"))]
        XCTAssertEqual(mealEvent(dropped)?.title, "Meal detected")
        XCTAssertEqual(mealEvent(dropped)?.detail, "no dose: 0.1 U held (tranche), not released")
        // released alone: a meal with insulin, none of it at once
        let released = held + [
            record(15, edit: trancheCycle("holding 0.1 U")),
            record(20, edit: trancheCycle("released 0.1 U", units: 0.1))
        ]
        XCTAssertEqual(mealEvent(released)?.title, "Meal confirmed")
        XCTAssertEqual(mealEvent(released)?.kind, .mealConfirmed)
        XCTAssertEqual(mealEvent(released)?.detail, "none at once: 0.1 U held (tranche), released 10 min later")
        // released with the cycle's own SMB inside the look-ahead: that part is the dose
        let withOwn = held + [record(20, edit: trancheCycle("released 0.1 U", units: 0.4))]
        XCTAssertEqual(mealEvent(withOwn)?.title, "Meal confirmed · 0.3 U")
        XCTAssertEqual(mealEvent(withOwn)?.detail, "0.1 U held (tranche), released 10 min later")
    }

    /// The now part withheld by the SMB interval: the hold stands; the dose comes from a later confirming cycle,
    /// whose own split replaces the hold.
    func testTheTrancheNowPartWithheld() {
        let withheld = every5(0, 10) + [record(10) { r in
            self.trancheConfirm(given: 0, held: 1.5)(&r)
            r.limits = ["smb interval"]
        }]
        XCTAssertEqual(mealEvent(withheld)?.detail, "no dose: SMB interval; 1.5 U held (tranche)")
        let resplit = withheld + [record(15, edit: trancheConfirm(given: 0.6, held: 1.4))]
        XCTAssertEqual(mealEvent(resplit)?.title, "Meal confirmed · 0.6 U")
        XCTAssertEqual(mealEvent(resplit)?.detail, "1.4 U held (tranche)")
        let thenReleased = resplit + [record(25, edit: trancheCycle("released 1.4 U", units: 1.4))]
        XCTAssertEqual(mealEvent(thenReleased)?.detail, "1.4 U held (tranche), released 15 min later")
    }

    /// A record that states the hold its split replaced: the earlier hold reads replaced, and the new one is followed,
    /// also when a limit withheld the replacing cycle's part now.
    func testTheTrancheHoldReplaced() {
        func replacing(given: Double, held: Double, replaced: Double) -> (inout BoostDecisionRecord) -> Void {
            { r in
                self.trancheConfirm(given: given, held: held)(&r)
                r.trancheHeld = held
                r.trancheReplaced = replaced
            }
        }
        let split = every5(0, 10) + [record(10, edit: trancheConfirm(given: 0.7, held: 0.8))]
        let replaced = split + [record(15, edit: replacing(given: 0.2, held: 0.2, replaced: 0.8))]
        XCTAssertEqual(mealEvent(replaced)?.title, "Meal confirmed · 0.7 U")
        XCTAssertEqual(mealEvent(replaced)?.detail, "0.8 U held (tranche), replaced 5 min later; 0.2 U held (tranche)")
        let thenReleased = replaced + [record(25, edit: trancheCycle("released 0.2 U", units: 0.3))]
        XCTAssertEqual(
            mealEvent(thenReleased)?.detail,
            "0.8 U held (tranche), replaced 5 min later; 0.2 U held (tranche), released 15 min later"
        )

        // none given at confirmation: the replacing cycle's own SMB is the dose
        let none = every5(0, 10) + [record(10) { r in
            self.trancheConfirm(given: 0, held: 1.5)(&r)
            r.limits = ["smb interval"]
        }]
        let resplit = none + [record(15, edit: replacing(given: 0.6, held: 1.4, replaced: 1.5))]
        XCTAssertEqual(mealEvent(resplit)?.title, "Meal confirmed · 0.6 U")
        XCTAssertEqual(mealEvent(resplit)?.detail, "1.5 U held (tranche), replaced 5 min later; 1.4 U held (tranche)")
        // the replacing cycle's part now withheld too
        let withheld = none + [record(15) { r in
            replacing(given: 0, held: 1.4, replaced: 1.5)(&r)
            r.tranche = "holding 1.4 U (none given now), replaces 1.5 U held earlier"
            r.limits = ["smb interval"]
        }]
        XCTAssertEqual(
            mealEvent(withheld)?.detail,
            "no dose: SMB interval; 1.5 U held (tranche), replaced 5 min later; 1.4 U held (tranche)"
        )
        let released = withheld + [record(25) { r in
            self.trancheCycle("released 1.4 U", units: 1.4)(&r)
            r.trancheReleased = 1.4
        }]
        XCTAssertEqual(mealEvent(released)?.title, "Meal confirmed")
        XCTAssertEqual(
            mealEvent(released)?.detail,
            "none at once: 1.5 U held (tranche), replaced 5 min later; 1.4 U held (tranche), released 15 min later"
        )
    }

    /// A meal under way when the records start is not a new one.
    func testAMealAtTheStartIsNotAnEvent() {
        assertEvents(every5(0, 30, edit: confirmed), [])
        assertEvents(every5(0, 30, edit: recovering) + every5(30, 50) + every5(50, 60, edit: confirmed), [])
        // idle from the start: the first meal counts
        assertEvents(every5(0, 10) + every5(10, 20, edit: confirmed), [(.mealDetected, 10)])
    }

    // MARK: The 60-minute cap

    func testTheCapOnceUntilClearForAnHour() {
        let records = every5(0, 10)
            + every5(10, 30, edit: capped)
            + every5(30, 60) // clear 30 min
            + every5(60, 70, edit: capped)
            + every5(70, 130) // clear 60 min
            + every5(130, 140, edit: capped)
        assertEvents(records, [(.capReached, 10), (.capReached, 130)])
    }

    func testTheCapTier() {
        assertEvents(every5(0, 10) + every5(10, 20) { $0.tier = "CUMULATIVE_SMB_CAP" }, [(.capReached, 10)])
    }

    func testTheCapAtTheStartIsNotAnEvent() {
        assertEvents(every5(0, 30, edit: capped) + every5(30, 50) + every5(50, 60, edit: capped), [])
    }

    // MARK: State pairs

    func testAsleepAndWoke() {
        let records = every5(0, 30) + every5(30, 120, edit: asleep) + every5(120, 150)
        assertEvents(records, [(.asleep, 30), (.woke, 120)])
    }

    /// A flip of one cycle is nothing, either way.
    func testOneCycleFlipsAreNothing() {
        assertEvents(every5(0, 30) + every5(30, 35, edit: asleep) + every5(35, 60), [])
        assertEvents(every5(0, 30, edit: asleep) + every5(30, 35) + every5(35, 60, edit: asleep), [])
        // a flip, back, then for good: dated at the lasting change
        assertEvents(
            every5(0, 30) + every5(30, 35, edit: asleep) + every5(35, 40) + every5(40, 60, edit: asleep),
            [(.asleep, 40)]
        )
    }

    /// Exactly two cycles is enough; dated at the first.
    func testTwoCyclesHold() {
        assertEvents(every5(0, 30) + every5(30, 40, edit: asleep) + every5(40, 60), [(.asleep, 30), (.woke, 40)])
    }

    func testAStateAtTheStartIsNotAnEvent() {
        assertEvents(every5(0, 60, edit: asleep), [])
        assertEvents(every5(0, 60, edit: asleep) + every5(60, 80), [(.woke, 60)])
    }

    func testLieIn() {
        let records = every5(0, 20) + every5(20, 80) { $0.environment = ["lie-in"] } + every5(80, 100)
        assertEvents(records, [(.lieIn, 20), (.lieInEnded, 80)])
        // the gate closed by a lie-in reads as one too
        assertEvents(every5(0, 20) + every5(20, 40) { $0.gateClosedBy = "lie-in" }, [(.lieIn, 20)])
    }

    func testNightMode() {
        let records = every5(0, 20) + every5(20, 80) { $0.nightMode = true } + every5(80, 100)
        assertEvents(records, [(.nightModeOn, 20), (.nightModeOff, 80)])
    }

    /// Night mode's events follow its period: glucose above the offset lifts night mode inside the night, no event.
    func testNightModeFollowsThePeriodNotGlucose() {
        let night: (inout BoostDecisionRecord) -> Void = { r in
            r.nightPeriod = true
            r.nightMode = true
            r.gateClosedBy = "night window"
        }
        let lifted: (inout BoostDecisionRecord) -> Void = { r in
            r.nightPeriod = true
            r.gateClosedBy = "night window"
        }
        let day: (inout BoostDecisionRecord) -> Void = { $0.nightPeriod = false }
        let records = every5(0, 20, edit: day) + every5(20, 60, edit: night) + every5(60, 90, edit: lifted)
            + every5(90, 120, edit: night) + every5(120, 140, edit: day)
        assertEvents(records, [(.nightModeOn, 20), (.nightModeOff, 120)])
        // the period starts while glucose is high: on at the period, not when glucose falls
        assertEvents(every5(0, 20, edit: day) + every5(20, 60, edit: lifted) + every5(60, 80, edit: night), [(.nightModeOn, 20)])
        // night mode off (nil period): nothing
        assertEvents(every5(0, 20) + every5(20, 60) { $0.gateClosedBy = "night window" } + every5(60, 80), [])
    }

    /// Records from before the period was kept: night mode itself starts it; it ends only once the gate is no longer
    /// closed by the night window, sleep or a lie-in.
    func testNightModeInOldRecords() {
        let on: (inout BoostDecisionRecord) -> Void = { r in
            r.nightMode = true
            r.gateClosedBy = "night window"
        }
        let excursion: (inout BoostDecisionRecord) -> Void = { $0.gateClosedBy = "night window" }
        let records = every5(0, 20) + every5(20, 60, edit: on) + every5(60, 90, edit: excursion) + every5(90, 120, edit: on)
            + every5(120, 140)
        assertEvents(records, [(.nightModeOn, 20), (.nightModeOff, 120)])
        // a glucose excursion in a sleep-driven night or a lie-in does not end it either
        for gate in ["sleep", "lie-in"] {
            let r = every5(0, 20) + every5(20, 40) { $0.nightMode = true } + every5(40, 70) { $0.gateClosedBy = gate }
                + every5(70, 90)
            // no end at the excursion; the end at 70 is left to woke or the lie-in's end
            XCTAssertEqual(derived(r).filter { $0.0 == .nightModeOn || $0.0 == .nightModeOff }.map(\.1), [20], gate)
            XCTAssertEqual(derived(r).filter { $0.0 == .woke || $0.0 == .lieInEnded }.map(\.1), [70], gate)
        }
        // the gate closed by the night window alone does not start it (night mode may be off)
        assertEvents(every5(0, 20) + every5(20, 60, edit: excursion) + every5(60, 80), [])
        // the old JSONL line decodes with no period
        let line = #"{"t":1781524800,"m":"d","b":{"u":0},"nm":true,"gc":"night window","rs":"x"}"#
        let old = try? JSONDecoder().decode(BoostDecisionRecord.self, from: Data(line.utf8))
        XCTAssertNotNil(old)
        XCTAssertNil(old?.nightPeriod)
        XCTAssertEqual(old?.nightMode, true)
    }

    /// Night mode's start or end next to a sleep or lie-in event (the same or the adjacent cycle) is left out.
    func testNightModeNextToSleepEventsIsLeftOut() {
        let lieIn: (inout BoostDecisionRecord) -> Void = { r in
            r.environment = ["lie-in"]
            r.gateClosedBy = "lie-in"
            r.nightPeriod = true
            r.nightMode = true
        }
        let awake: (inout BoostDecisionRecord) -> Void = { $0.nightPeriod = false }
        // the lie-in and night mode end at the same cycle; woke comes 20 min later on its own
        let morning = every5(0, 20, edit: lieIn) + every5(20, 40, edit: awake) + every5(40, 60) { r in
            r.nightPeriod = false
            r.environment = ["sleep sleeping"]
        } + every5(60, 80, edit: awake)
        assertEvents(morning, [(.lieInEnded, 20), (.asleep, 40), (.woke, 60)])
        // night mode ending one cycle after waking, or one before
        let asleep: (inout BoostDecisionRecord) -> Void = { r in
            r.environment = ["sleep sleeping"]
            r.nightPeriod = true
        }
        let periodOnly: (inout BoostDecisionRecord) -> Void = { $0.nightPeriod = true }
        assertEvents(every5(0, 30, edit: asleep) + every5(30, 35, edit: periodOnly) + every5(35, 60, edit: awake), [(.woke, 30)])
        assertEvents(every5(0, 30, edit: asleep) + every5(30, 60, edit: awake), [(.woke, 30)])
        // two cycles apart: both stay
        assertEvents(
            every5(0, 30, edit: asleep) + every5(30, 40, edit: periodOnly) + every5(40, 60, edit: awake),
            [(.woke, 30), (.nightModeOff, 40)]
        )
        // night mode starting with falling asleep or a lie-in, the same or the adjacent cycle
        assertEvents(every5(0, 30, edit: awake) + every5(30, 60, edit: asleep), [(.asleep, 30)])
        assertEvents(
            every5(0, 30, edit: awake) + every5(30, 35, edit: periodOnly) + every5(35, 60, edit: asleep),
            [(.asleep, 35)]
        )
        assertEvents(every5(0, 30, edit: awake) + every5(30, 60, edit: lieIn), [(.lieIn, 30)])
        // ended next to a lie-in starting is not the same thing: kept
        assertEvents(
            every5(0, 30) { $0.nightPeriod = true } + every5(30, 60) { r in
                r.nightPeriod = false
                r.environment = ["lie-in"]
                r.gateClosedBy = "lie-in"
            },
            [(.lieIn, 30), (.nightModeOff, 30)]
        )
    }

    /// Exercise, recovery and after a low give their start only.
    func testStartOnlyStates() {
        let exercise = every5(0, 20) + every5(20, 60) { r in
            r.exercise = true
            r.environment = ["activity vigorousAerobic 80%"]
        } + every5(60, 80)
        let events = BoostEvents.derive(exercise)
        XCTAssertEqual(events.map(\.kind), [.exercise])
        XCTAssertEqual(events.first?.detail, "vigorousAerobic 80%")

        let recovery = every5(0, 20) + every5(20, 60) { $0.environment = ["recovery ×0.8"] } + every5(60, 80)
        XCTAssertEqual(BoostEvents.derive(recovery).map(\.kind), [.recovery])
        XCTAssertEqual(BoostEvents.derive(recovery).first?.detail, "SMBs ×0.8")

        let afterLow = every5(0, 20) + every5(20, 60) { $0.postRescue = true } + every5(60, 80)
        assertEvents(afterLow, [(.afterLow, 20)])
        XCTAssertTrue(Kind.afterLow.onChart)
        var home = BoostHomeState()
        var settings = BoostSettings()
        settings.enabled = true
        home.apply(settings)
        home.update(history: afterLow.reversed(), now: t0.addingTimeInterval(80 * 60))
        XCTAssertEqual(home.chartEvents.map(\.kind), [.afterLow])
        // it comes back after it ended
        assertEvents(afterLow + every5(80, 100) { $0.postRescue = true }, [(.afterLow, 20), (.afterLow, 80)])
    }

    /// Pre-sleep, a high temp target pause, a watched meal, tranches and ordinary SMBs are not events.
    func testNotEvents() {
        let records = every5(0, 20)
            + every5(20, 40) { $0.environment = ["sleep preSleep"] }
            + every5(40, 60) { $0.gateClosedBy = "high temp target" }
            + every5(60, 80, edit: observing)
            + every5(80, 100) { r in
                r.boost = .init(units: 0.4, rate: nil, duration: nil)
                r.v1Units = 0.4
                r.tranche = "released 0.4 U"
            }
        assertEvents(records, [])
    }

    func testSeveralStatesAtOnce() {
        let records = every5(0, 20) + every5(20, 60) { r in
            r.environment = ["sleep sleeping"]
            r.nightMode = true
            r.exercise = true
        } + every5(60, 80)
        // night mode with sleep says nothing more
        assertEvents(records, [(.asleep, 20), (.exercise, 20), (.woke, 60)])
    }

    // MARK: Gaps

    func testAGapWithTheSameStateOnBothSides() {
        assertEvents(every5(0, 30, edit: asleep) + every5(150, 200, edit: asleep), [])
        assertEvents(every5(0, 30, edit: capped) + every5(150, 200, edit: capped), [])
    }

    /// Missing cycles count toward a meal's quiet period like idle ones: a long gap ends the episode, a short one
    /// does not.
    func testAGapInAMeal() {
        assertEvents(every5(0, 30, edit: confirmed) + every5(150, 200, edit: confirmed), [(.mealDetected, 150)])
        assertEvents(every5(0, 30, edit: confirmed) + every5(80, 100, edit: confirmed), [])
    }

    /// A different state after a gap: the event at the first cycle after it.
    func testAGapWithADifferentState() {
        assertEvents(every5(0, 30, edit: asleep) + every5(150, 200), [(.woke, 150)])
        assertEvents(every5(0, 30) + every5(150, 200, edit: confirmed), [(.mealDetected, 150)])
        assertEvents(every5(0, 30) + every5(150, 200, edit: capped), [(.capReached, 150)])
    }

    /// A change begun before a gap is not completed across it.
    func testAPendingChangeDoesNotCrossAGap() {
        let records = every5(0, 30, edit: asleep) + every5(30, 35) + every5(150, 200)
        assertEvents(records, [(.woke, 150)])
    }

    /// One cycle of a new state between gaps is a flip.
    func testOneCycleBetweenGaps() {
        assertEvents(every5(0, 30, edit: asleep) + every5(100, 105) + every5(200, 230, edit: asleep), [])
    }

    /// Log-only, stood-down and failed cycles carry no state: they are left out and break a run as a gap does.
    func testCyclesWithoutStateAreLeftOut() {
        let logOnly = every5(0, 30).map { r in
            var r = r
            r.mode = .logOnly
            r.environment = Int(r.time / 300) % 3 == 0 ? ["sleep sleeping"] : nil
            r.v6State = "CONFIRMED"
            r.capReached = true
            return r
        }
        assertEvents(logOnly, [])
        // a log-only cycle between two of a new state: they are not consecutive
        let broken = every5(0, 30, edit: asleep) + [record(30)] + [record(35, .logOnly)] + [record(40)]
            + every5(45, 50, edit: asleep)
        assertEvents(broken, [])
        let stoodDown = every5(0, 30, edit: asleep) + [record(30)] + [record(35, .stoodDown)] + every5(40, 60)
        assertEvents(stoodDown, [(.woke, 40)])
        let failed = every5(0, 30, edit: asleep) + [record(30), record(35) { $0.error = "no glucose" }] + every5(40, 60)
        assertEvents(failed, [(.woke, 40)])
        // the same state either side of them: nothing
        assertEvents(every5(0, 30, edit: asleep) + [record(30, .logOnly)] + every5(35, 60, edit: asleep), [])
    }

    // MARK: Cadence

    func testOneMinuteLoops() {
        let records = every1(0, 20) + every1(20, 60, edit: asleep) + every1(60, 61) + every1(61, 80, edit: asleep)
            + every1(80, 100)
        // the one-minute flip at 60 is nothing; two minutes is a change
        assertEvents(records, [(.asleep, 20), (.woke, 80)])
        assertEvents(every1(0, 20) + every1(20, 22, edit: asleep) + every1(22, 40), [(.asleep, 20), (.woke, 22)])
        // a missed one-minute cycle is a gap: the change starts again after it
        assertEvents(every1(0, 20) + every1(20, 21, edit: asleep) + every1(22, 23, edit: asleep) + every1(23, 40), [])
        // the meal and cap periods are in minutes, not cycles
        let meal = every1(0, 10) + every1(10, 20, edit: confirmed) + every1(20, 78) + every1(78, 85, edit: confirmed)
            + every1(85, 144) + every1(144, 150, edit: confirmed)
        assertEvents(meal, [(.mealDetected, 10), (.mealDetected, 144)])
    }

    func testFiveMinuteLoops() {
        XCTAssertEqual(BoostEvents.cadence(every5(0, 60).map(\.time)), 300)
        XCTAssertEqual(BoostEvents.cadence(every1(0, 60).map(\.time)), 60)
        // a missed five-minute cycle is a gap
        assertEvents(every5(0, 30) + [record(30, edit: asleep), record(40, edit: asleep)] + every5(45, 60), [])
        // an interval within 1.5 cycles is not
        assertEvents(
            every5(0, 30) + [record(30, edit: asleep), record(37, edit: asleep)] + every5(42, 60),
            [(.asleep, 30), (.woke, 42)]
        )
    }

    // MARK: The window

    func testMakeIsNewestFirstWithinTheWindow() {
        let now = t0.addingTimeInterval(30 * 3600)
        // asleep at 1 h (outside 24 h before now), woke at 8 h, a meal at 10 h, a decision 5 min ahead of now
        let records = every5(0, 60) + every5(60, 480, edit: asleep) + every5(480, 600) + every5(600, 620, edit: confirmed)
            + every5(620, 1800) + [record(1805, edit: asleep), record(1810, edit: asleep)]
        let events = BoostEvents.make(records.reversed(), now: now)
        XCTAssertEqual(events.map(\.kind), [.mealDetected, .woke])
        XCTAssertEqual(events.map(\.time), [records[0].time + 600 * 60, records[0].time + 480 * 60])
    }

    /// Read from the whole history: a re-confirm in the window of a meal begun before it is still the same meal.
    func testTheWindowEdgeInventsNothing() {
        let now = t0.addingTimeInterval(25 * 3600)
        let records = every5(0, 50) + every5(50, 70, edit: confirmed) + every5(70, 100) + every5(100, 120, edit: confirmed)
            + every5(120, 1500)
        // the window starts at 80 min: the meal at 50 is outside it, its re-confirm at 100 inside
        let events = BoostEvents.make(records.reversed(), now: now, window: (1500 - 80) * 60)
        XCTAssertEqual(events, [])
        // read from the window alone, the re-confirm would have been a meal
        let inWindow = records.filter { $0.time >= records[0].time + 80 * 60 }
        XCTAssertEqual(BoostEvents.derive(inWindow).map(\.kind), [.mealDetected])
    }

    func testHomeStateShowsEventsOnlyWhenEnabled() {
        let records = every5(0, 20) + every5(20, 60, edit: asleep) + every5(60, 80) { $0.nightMode = true }
            + every5(80, 100) { r in
                self.mealSMB(1.0)(&r)
                r.nightMode = true
            }
        var home = BoostHomeState()
        home.update(history: records.reversed(), now: t0.addingTimeInterval(100 * 60))
        XCTAssertEqual(home.events.map(\.kind), [.mealConfirmed, .nightModeOn, .woke, .asleep])
        XCTAssertEqual(home.shownEvents, [])
        XCTAssertEqual(home.chartEvents, [])
        var settings = BoostSettings()
        settings.enabled = true
        home.apply(settings)
        XCTAssertEqual(home.shownEvents.map(\.kind), [.mealConfirmed, .nightModeOn, .woke, .asleep])
        XCTAssertEqual(home.chartEvents.map(\.kind), [.mealConfirmed, .woke, .asleep])
    }

    /// The debounce on its own.
    func testDebounced() {
        var d = BoostEvents.Debounced()
        let a = record(0)
        let b = record(5)
        let c = record(10)
        d.start(false)
        XCTAssertNil(d.step(true, a, afterBreak: false))
        XCTAssertEqual(d.step(true, b, afterBreak: false), a)
        XCTAssertTrue(d.value)
        XCTAssertNil(d.step(false, c, afterBreak: false))
        XCTAssertNil(d.step(false, record(15), afterBreak: true))
        XCTAssertEqual(d.step(false, record(20), afterBreak: false)?.time, record(15).time)
    }
}
