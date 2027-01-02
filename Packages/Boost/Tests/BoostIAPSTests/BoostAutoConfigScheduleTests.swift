@testable import BoostCore
@testable import BoostIAPS
import XCTest

final class BoostAutoConfigScheduleTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!

    private func date(_ iso: String) -> Date {
        ISO8601DateFormatter().date(from: iso)!
    }

    private func daily(_ minute: Int = 4 * 60) -> BoostSettings {
        var s = BoostSettings()
        s.autoConfigSchedule = .daily
        s.autoConfigMinute = minute
        return s
    }

    // MARK: Slots

    func testOffNeverRuns() {
        XCTAssertEqual(BoostAutoConfigSchedule.decide(settings: BoostSettings(), last: nil, now: Date(), timeZone: utc), .off)
    }

    func testANewScheduleArmsThenRunsAtTheNextSlot() {
        let s = daily()
        let signature = BoostAutoConfigSchedule.signature(s)
        let now = date("2026-06-15T03:00:00Z")
        XCTAssertEqual(
            BoostAutoConfigSchedule.decide(settings: s, last: nil, now: now, timeZone: utc),
            .arm(slot: date("2026-06-14T04:00:00Z"))
        )
        let armed = BoostAutoConfigSchedule.RunRecord(slot: date("2026-06-14T04:00:00Z"), ranAt: nil, schedule: signature)
        XCTAssertEqual(BoostAutoConfigSchedule.decide(settings: s, last: armed, now: now, timeZone: utc), .notDue)
        XCTAssertEqual(
            BoostAutoConfigSchedule.decide(settings: s, last: armed, now: date("2026-06-15T04:00:00Z"), timeZone: utc),
            .run(slot: date("2026-06-15T04:00:00Z"))
        )
        // an edited schedule re-arms
        XCTAssertEqual(
            BoostAutoConfigSchedule.decide(
                settings: daily(5 * 60),
                last: armed,
                now: date("2026-06-15T06:00:00Z"),
                timeZone: utc
            ),
            .arm(slot: date("2026-06-15T05:00:00Z"))
        )
    }

    func testMissedSlotsRunOnceAndOnlyOncePerSlot() {
        let s = daily()
        let signature = BoostAutoConfigSchedule.signature(s)
        let last = BoostAutoConfigSchedule.RunRecord(
            slot: date("2026-06-11T04:00:00Z"), ranAt: date("2026-06-11T04:05:00Z"), schedule: signature
        )
        let now = date("2026-06-15T10:00:00Z")
        XCTAssertEqual(
            BoostAutoConfigSchedule.decide(settings: s, last: last, now: now, timeZone: utc),
            .run(slot: date("2026-06-15T04:00:00Z"))
        )
        let ran = BoostAutoConfigSchedule.RunRecord(slot: date("2026-06-15T04:00:00Z"), ranAt: now, schedule: signature)
        XCTAssertEqual(
            BoostAutoConfigSchedule.decide(settings: s, last: ran, now: now.addingTimeInterval(600), timeZone: utc),
            .notDue
        )
        XCTAssertEqual(
            BoostAutoConfigSchedule.decide(settings: s, last: ran, now: date("2026-06-16T04:00:00Z"), timeZone: utc),
            .run(slot: date("2026-06-16T04:00:00Z"))
        )
    }

    func testWeekly() {
        var s = BoostSettings()
        s.autoConfigSchedule = .weekly
        s.autoConfigWeekday = 2 // Monday
        // 2026-06-17 is a Wednesday
        XCTAssertEqual(
            BoostAutoConfigSchedule.latestSlot(settings: s, now: date("2026-06-17T12:00:00Z"), timeZone: utc),
            date("2026-06-15T04:00:00Z")
        )
        XCTAssertEqual(
            BoostAutoConfigSchedule.latestSlot(settings: s, now: date("2026-06-15T03:59:00Z"), timeZone: utc),
            date("2026-06-08T04:00:00Z")
        )
    }

    func testDaylightSavingSlots() {
        let newYork = TimeZone(identifier: "America/New_York")!
        let s = daily(2 * 60 + 30)
        // 2026-03-08: 02:00 EST jumps to 03:00 EDT; 02:30 does not exist and moves to 03:00 EDT (07:00Z)
        XCTAssertEqual(
            BoostAutoConfigSchedule.latestSlot(settings: s, now: date("2026-03-08T16:00:00Z"), timeZone: newYork),
            date("2026-03-08T07:00:00Z")
        )
        // 2026-11-01: 01:30 happens twice; the first, 01:30 EDT (05:30Z)
        let fallBack = daily(90)
        XCTAssertEqual(
            BoostAutoConfigSchedule.latestSlot(settings: fallBack, now: date("2026-11-01T16:00:00Z"), timeZone: newYork),
            date("2026-11-01T05:30:00Z")
        )
        // the day after the change keeps local 02:30 (EDT, 06:30Z)
        XCTAssertEqual(
            BoostAutoConfigSchedule.latestSlot(settings: s, now: date("2026-03-09T16:00:00Z"), timeZone: newYork),
            date("2026-03-09T06:30:00Z")
        )
    }

    func testATimeZoneChangeNeverRunsTwiceWithinTheGap() {
        let s = daily()
        let signature = BoostAutoConfigSchedule.signature(s)
        // ran at 04:00 UTC, then flew to UTC-5, where 04:00 local is 09:00Z the same day
        let ran = BoostAutoConfigSchedule.RunRecord(
            slot: date("2026-06-15T04:00:00Z"), ranAt: date("2026-06-15T04:00:00Z"), schedule: signature
        )
        let west = TimeZone(identifier: "America/Chicago")! // UTC-5 in June
        XCTAssertEqual(
            BoostAutoConfigSchedule.decide(settings: s, last: ran, now: date("2026-06-15T09:30:00Z"), timeZone: west),
            .notDue
        )
        XCTAssertEqual(
            BoostAutoConfigSchedule.decide(settings: s, last: ran, now: date("2026-06-15T16:00:00Z"), timeZone: west),
            .run(slot: date("2026-06-15T09:00:00Z"))
        )
        // flying east, the slot of the new zone is before the one that ran: not due until the next day
        let east = TimeZone(identifier: "Asia/Dubai")! // UTC+4
        XCTAssertEqual(
            BoostAutoConfigSchedule.decide(settings: s, last: ran, now: date("2026-06-15T20:00:00Z"), timeZone: east),
            .notDue
        )
        XCTAssertEqual(
            BoostAutoConfigSchedule.decide(settings: s, last: ran, now: date("2026-06-16T01:00:00Z"), timeZone: east),
            .run(slot: date("2026-06-16T00:00:00Z"))
        )
    }

    func testScheduleSettingsClampAndSurviveAReset() throws {
        let s = try JSONDecoder().decode(
            BoostSettings.self,
            from: Data(#"{"autoConfigSchedule":"weekly","autoConfigMinute":5000,"autoConfigWeekday":9}"#.utf8)
        )
        XCTAssertEqual(s.autoConfigSchedule, .weekly)
        XCTAssertEqual(s.autoConfigMinute, 1439)
        XCTAssertEqual(s.autoConfigWeekday, 7)
        XCTAssertFalse(s.autoConfigApplyAutomatically)
        XCTAssertEqual(
            try JSONDecoder().decode(BoostSettings.self, from: Data(#"{"autoConfigSchedule":"hourly"}"#.utf8)).autoConfigSchedule,
            .off
        )
        XCTAssertEqual(s.resetToDefaults().autoConfigSchedule, .weekly)
    }

    // MARK: Re-derivation

    private func suggestion(
        aggression: Double = 1,
        hypoCaution: Double = 1,
        confirmed: Double = 2.5,
        committed: Double = 0.5,
        fastCarb: Bool = true,
        earlyConfirm: Bool = false,
        primerTbr: Bool = false
    ) -> BoostV5AutoConfig.Suggestion {
        BoostV5AutoConfig.Suggestion(
            aggression: aggression, hypoCaution: hypoCaution, confirmedCapU: confirmed, committedCapU: committed,
            cumulativeSmbCap60MinU: BoostV5AutoConfig.cumulativeCap60Min(confirmedCapU: confirmed, committedCapU: committed),
            bolusCapU: 8, fastCarbConfirm: fastCarb, aggressiveEarlyConfirm: earlyConfirm, velocityBudgetFloor: false,
            primerCapU: 0, primerFrac: 0.6, primerTbrFallback: primerTbr, rationale: []
        )
    }

    private func tracked(_ values: [BoostAutoConfigKnob: Double]) -> BoostAutoConfigLedger {
        var ledger = BoostAutoConfigLedger()
        for (k, v) in values { ledger.baselines[k.rawValue] = v }
        return ledger
    }

    private let defaultsTracked: [BoostAutoConfigKnob: Double] = [
        .committedCapU: 0.5, .confirmedCapU: 2.5, .aggression: 1, .hypoCaution: 1
    ]

    private func run(
        _ s: BoostV5AutoConfig.Suggestion,
        settings: BoostSettings = BoostSettings(),
        ledger: BoostAutoConfigLedger,
        below70: Double = 2,
        below54: Double = 0.2,
        tranche: BoostTrancheThreshold.Derivation? = nil
    ) -> BoostRedriveResult {
        BoostAutoConfigRedrive.run(
            suggestion: s, below70Pct: below70, below54Pct: below54, bgReadings: 4000, tranche: tranche,
            settings: settings, ledger: ledger, now: date("2026-06-15T04:00:00Z")
        )
    }

    private func derived(_ threshold: Double?) -> BoostTrancheThreshold.Derivation {
        BoostTrancheThreshold.Derivation(
            confirms: 40, episodes: 40, small: 20, large: 20, threshold: threshold, youdenJ: threshold.map { _ in 0.6 },
            shortfall: threshold == nil ? .tooFewLabelled : BoostTrancheThreshold.Shortfall.none
        )
    }

    func testTheTrancheThresholdIsRaisedAndRecorded() throws {
        let r = run(suggestion(), ledger: tracked(defaultsTracked), tranche: derived(0.6))
        XCTAssertEqual(r.settings.v6TrancheThreshold, 0.6, accuracy: 1E-9)
        XCTAssertEqual(r.ledger.written["trancheThreshold"]!, 0.6, accuracy: 1E-9)
        let change = try XCTUnwrap(r.changes.first { $0.setting == .v6TrancheThreshold })
        XCTAssertEqual(change.from, .number(0.48))
        XCTAssertTrue(change.basis.hasPrefix("Best Youden's J"))
        // its own value stays under auto-config; lowering is held
        let up = run(suggestion(), settings: r.settings, ledger: r.ledger, tranche: derived(0.7))
        XCTAssertEqual(up.settings.v6TrancheThreshold, 0.7, accuracy: 1E-9)
        let down = run(suggestion(), settings: up.settings, ledger: up.ledger, tranche: derived(0.3))
        XCTAssertEqual(down.settings.v6TrancheThreshold, 0.7, accuracy: 1E-9)
        XCTAssertTrue(down.notes.contains { $0.hasPrefix("trancheThreshold: held: lowering") })
        // no evidence writes nothing
        let none = run(suggestion(), ledger: tracked(defaultsTracked), tranche: nil)
        XCTAssertEqual(none.settings.v6TrancheThreshold, 0.48)
        XCTAssertFalse(none.changes.contains { $0.setting == .v6TrancheThreshold })
    }

    func testAHandSetTrancheThresholdIsKept() {
        var own = BoostSettings()
        own.v6TrancheThreshold = 0.55
        let r = run(suggestion(), settings: own, ledger: tracked(defaultsTracked), tranche: derived(0.7))
        XCTAssertEqual(r.settings.v6TrancheThreshold, 0.55)
        XCTAssertTrue(r.notes.contains("trancheThreshold: kept: set by you (0.55)"))
    }

    func testARevertedTrancheThresholdStaysThePersons() throws {
        let r = run(suggestion(), ledger: tracked(defaultsTracked), tranche: derived(0.6))
        var state = BoostAutoConfigState()
        state.ledger = r.ledger
        state.add(r.changes)
        let change = try XCTUnwrap(r.changes.first { $0.setting == .v6TrancheThreshold })
        let reverted = try XCTUnwrap(state.revert(change.id, in: r.settings))
        XCTAssertEqual(reverted.v6TrancheThreshold, 0.48)
        XCTAssertEqual(state.ledger.keptByPerson["trancheThreshold"], 0.48)
        XCTAssertTrue(state.isKeptByYou(.v6TrancheThreshold, in: reverted))
        // the factory value would read as not set by hand; the revert keeps it
        let next = run(suggestion(), settings: reverted, ledger: state.ledger, tranche: derived(0.65))
        XCTAssertEqual(next.settings.v6TrancheThreshold, 0.48)
        // a value set afterwards ends the hold
        var edited = next.settings
        edited.v6TrancheThreshold = 0.5
        let afterEdit = run(suggestion(), settings: edited, ledger: next.ledger, tranche: derived(0.65))
        XCTAssertNil(afterEdit.ledger.keptByPerson["trancheThreshold"])
        XCTAssertEqual(afterEdit.settings.v6TrancheThreshold, 0.5) // set by hand
    }

    func testRederivationLeavesTheVelocityBudgetFloor() {
        let wellControlled = BoostV5AutoConfig.Suggestion(
            aggression: 1, hypoCaution: 1, confirmedCapU: 2.5, committedCapU: 0.5,
            cumulativeSmbCap60MinU: 3.5, bolusCapU: 8, fastCarbConfirm: true, aggressiveEarlyConfirm: true,
            velocityBudgetFloor: true, primerCapU: 0, primerFrac: 0.6, primerTbrFallback: false, rationale: []
        )
        var settings = BoostSettings()
        var ledger = tracked(defaultsTracked)
        for _ in 0 ..< 3 {
            let r = run(wellControlled, settings: settings, ledger: ledger, below70: 1, below54: 0.1)
            settings = r.settings
            ledger = r.ledger
        }
        XCTAssertTrue(settings.v6AggressiveEarlyConfirm)
        XCTAssertFalse(settings.v6VelocityBudgetFloor)
    }

    func testTheFirstRunRecordsBaselinesAndOnlyRecomputesTheComputedCap() {
        let r = run(suggestion(confirmed: 3, committed: 0.6), ledger: BoostAutoConfigLedger())
        XCTAssertEqual(r.ledger.baselines["committedCapU"], 0.6)
        XCTAssertEqual(r.ledger.baselines["confirmedCapU"], 3)
        XCTAssertEqual(r.settings.v6CommittedCapU, 0.5)
        XCTAssertEqual(r.settings.v6ConfirmedCapU, 2.5)
        // 2.5 + 2 × 0.5 from the operative caps; the factory 10 is auto-config's
        XCTAssertEqual(r.settings.cumulativeSmbCap60Min, 3.5, accuracy: 1E-9)
        XCTAssertEqual(r.changes.map(\.setting), [.cumulativeSmbCap60Min])
        XCTAssertEqual(r.ledger.written["cumulativeSmbCap60Min"], 3.5)
        // a primer of 0 is off and stays off
        XCTAssertEqual(r.settings.v6PrimerCapU, 0)
    }

    func testRatioKnobsFollowTheDerivationsMovement() {
        let r = run(suggestion(confirmed: 3, committed: 0.6), ledger: tracked(defaultsTracked))
        // 0.5 × 0.6 / 0.5 and 2.5 × 3 / 2.5, both past their noise bands (0.07, 0.47)
        XCTAssertEqual(r.settings.v6CommittedCapU, 0.6, accuracy: 1E-9)
        XCTAssertEqual(r.settings.v6ConfirmedCapU, 3, accuracy: 1E-9)
        XCTAssertEqual(r.settings.cumulativeSmbCap60Min, 4.2, accuracy: 1E-9)
        XCTAssertEqual(r.ledger.baselines["committedCapU"]!, 0.6, accuracy: 1E-9)
        XCTAssertEqual(Set(r.changes.map(\.setting)), [.v6CommittedCapU, .v6ConfirmedCapU, .cumulativeSmbCap60Min])

        // a person's own offset survives: committed 0.8 over a baseline of 0.5, derivation to 0.6
        var own = BoostSettings()
        own.v6CommittedCapU = 0.8
        XCTAssertEqual(
            run(suggestion(committed: 0.6), settings: own, ledger: tracked(defaultsTracked)).settings.v6CommittedCapU,
            0.96,
            accuracy: 1E-9
        )
    }

    func testTheStepCapAndTheBaselineAdvanceByWhatWasApplied() {
        let first = run(suggestion(committed: 1), ledger: tracked(defaultsTracked))
        // 0.5 + 25% = 0.625, to 2 decimals 0.63; the baseline 0.5 × 0.63 / 0.5
        XCTAssertEqual(first.settings.v6CommittedCapU, 0.63, accuracy: 1E-9)
        XCTAssertEqual(first.ledger.baselines["committedCapU"]!, 0.63, accuracy: 1E-9)
        let second = run(suggestion(committed: 1), settings: first.settings, ledger: first.ledger)
        // 0.63 × 1.25 = 0.7875 → 0.79
        XCTAssertEqual(second.settings.v6CommittedCapU, 0.79, accuracy: 1E-9)
    }

    func testAMoveInsideTheNoiseBandAccumulates() {
        let r = run(suggestion(committed: 0.55), ledger: tracked(defaultsTracked))
        XCTAssertEqual(r.settings.v6CommittedCapU, 0.5)
        XCTAssertEqual(r.ledger.baselines["committedCapU"], 0.5)
        // the next window moves on to 0.58: 0.08 from the unchanged baseline clears the band
        let next = run(suggestion(committed: 0.58), settings: r.settings, ledger: r.ledger)
        XCTAssertEqual(next.settings.v6CommittedCapU, 0.58, accuracy: 1E-9)
    }

    func testOffsetKnobsNeedTheSameValueTwice() {
        var s = BoostSettings()
        s.v6Aggression = 0.9
        var ledger = tracked(defaultsTracked)
        ledger.baselines["aggression"] = 0.92
        // 0.9 + (0.85 − 0.92) = 0.83
        let first = run(suggestion(aggression: 0.85), settings: s, ledger: ledger)
        XCTAssertEqual(first.settings.v6Aggression, 0.9)
        XCTAssertEqual(first.ledger.pending["aggression"]!, 0.83, accuracy: 1E-9)
        let second = run(suggestion(aggression: 0.85), settings: first.settings, ledger: first.ledger)
        XCTAssertEqual(second.settings.v6Aggression, 0.83, accuracy: 1E-9)
        XCTAssertNil(second.ledger.pending["aggression"])
        XCTAssertEqual(second.ledger.baselines["aggression"]!, 0.85, accuracy: 1E-9)
    }

    func testAggressionStopsAtNeutral() {
        var s = BoostSettings()
        s.v6Aggression = 0.95
        var ledger = tracked(defaultsTracked)
        ledger.baselines["aggression"] = 0.85
        // 0.95 + 0.15 = 1.1, held to 1.0, after two windows
        let first = run(suggestion(aggression: 1), settings: s, ledger: ledger)
        let second = run(suggestion(aggression: 1), settings: first.settings, ledger: first.ledger)
        XCTAssertEqual(second.settings.v6Aggression, 1, accuracy: 1E-9)
        // from 1.0 a raise does not move at all
        let third = run(suggestion(aggression: 1.1), settings: second.settings, ledger: second.ledger)
        XCTAssertEqual(third.settings.v6Aggression, 1, accuracy: 1E-9)
    }

    func testTheHypoGuardHoldsEveryInsulinAddingMove() {
        // below 70 at 5% (over 4%)
        let r = run(suggestion(confirmed: 3, committed: 0.6, earlyConfirm: true), ledger: tracked(defaultsTracked), below70: 5)
        XCTAssertEqual(r.settings.v6CommittedCapU, 0.5)
        XCTAssertEqual(r.settings.v6ConfirmedCapU, 2.5)
        XCTAssertEqual(r.ledger.baselines["committedCapU"], 0.5) // the held movement waits
        XCTAssertFalse(r.settings.v6AggressiveEarlyConfirm)
        // a lowering still applies: the 60-minute cap 10 → 3.5
        XCTAssertEqual(r.settings.cumulativeSmbCap60Min, 3.5, accuracy: 1E-9)
        // below 54 at 1% trips it as well
        XCTAssertEqual(
            run(suggestion(committed: 0.6), ledger: tracked(defaultsTracked), below54: 1).settings.v6CommittedCapU,
            0.5
        )
    }

    func testAComputedCapTheUserSetIsKept() {
        var s = BoostSettings()
        s.cumulativeSmbCap60Min = 6
        var ledger = tracked(defaultsTracked)
        ledger.written["cumulativeSmbCap60Min"] = 4.2
        let r = run(suggestion(confirmed: 3, committed: 0.6), settings: s, ledger: ledger)
        XCTAssertEqual(r.settings.cumulativeSmbCap60Min, 6)
        XCTAssertTrue(r.notes.contains { $0.hasPrefix("cumulativeSmbCap60Min: kept:user-set") })
        // at what auto-config last wrote, it follows
        s.cumulativeSmbCap60Min = 4.2
        XCTAssertEqual(
            run(suggestion(confirmed: 3, committed: 0.6), settings: s, ledger: ledger).settings.cumulativeSmbCap60Min,
            4.2
        )
        // confirmed 2.5 × 1.25 = 3.13 (step cap), + 2 × 0.6 = 4.33 → 4.3
        XCTAssertEqual(
            run(suggestion(confirmed: 3.5, committed: 0.6), settings: s, ledger: ledger).settings.cumulativeSmbCap60Min,
            4.3,
            accuracy: 1E-9
        )
    }

    func testSwitches() {
        // not well controlled: the primer moves to the temp basal at once
        let tightened = run(suggestion(primerTbr: true), ledger: tracked(defaultsTracked))
        XCTAssertTrue(tightened.settings.primerAsTempBasal)
        // an insulin-adding switch goes on only after two windows that allow it
        let once = run(suggestion(earlyConfirm: true), ledger: tracked(defaultsTracked))
        XCTAssertFalse(once.settings.v6AggressiveEarlyConfirm)
        let twice = run(suggestion(earlyConfirm: true), settings: once.settings, ledger: once.ledger)
        XCTAssertTrue(twice.settings.v6AggressiveEarlyConfirm)
        XCTAssertEqual(twice.ledger.written["aggressiveEarlyConfirm"], 1)
        // and off on the first window that does not
        XCTAssertFalse(
            run(suggestion(earlyConfirm: false), settings: twice.settings, ledger: twice.ledger).settings
                .v6AggressiveEarlyConfirm
        )
        // a switch the person turned off after auto-config turned it on is theirs
        var off = twice.settings
        off.v6AggressiveEarlyConfirm = false
        let kept = run(suggestion(earlyConfirm: true), settings: off, ledger: twice.ledger)
        let keptAgain = run(suggestion(earlyConfirm: true), settings: kept.settings, ledger: kept.ledger)
        XCTAssertFalse(keptAgain.settings.v6AggressiveEarlyConfirm)
    }

    func testNothingOutsideTheDerivedSetChanges() {
        var s = BoostSettings()
        s.enabled = true
        s.logOnly = true
        s.useSteps = true
        s.boostBolus = 4
        s.nightModeEnabled = true
        s.autoConfigSchedule = .weekly
        s.autoConfigApplyAutomatically = true
        let r = run(suggestion(confirmed: 3, committed: 0.6, primerTbr: true), settings: s, ledger: tracked(defaultsTracked))
        var expected = r.settings
        for setting in BoostDerivedSetting.allCases {
            setting.write(setting.value(in: s), to: &expected)
        }
        expected.v6PrimerTempBasalFallback = s.v6PrimerTempBasalFallback
        expected.v6PrimerBolusMode = s.v6PrimerBolusMode
        XCTAssertEqual(expected, s)
        XCTAssertEqual(r.settings.boostBolus, 4) // AAPS does not re-derive it
    }

    func testAChangeRevertsOnlyWhileTheSettingHoldsIt() throws {
        let r = run(suggestion(confirmed: 3, committed: 0.6), ledger: tracked(defaultsTracked))
        let change = try XCTUnwrap(r.changes.first { $0.setting == .v6ConfirmedCapU })
        XCTAssertEqual(change.from, .number(2.5))
        XCTAssertEqual(change.to, .number(3))
        XCTAssertFalse(change.basis.isEmpty)
        XCTAssertEqual(change.reverting(r.settings)?.v6ConfirmedCapU, 2.5)
        var edited = r.settings
        edited.v6ConfirmedCapU = 3.2
        XCTAssertNil(change.reverting(edited))
        var done = change
        done.reverted = true
        XCTAssertNil(done.reverting(r.settings))
    }

    func testARevertedComputedCapStaysThePersonsUntilTheyChangeIt() throws {
        let r = run(suggestion(confirmed: 3, committed: 0.6), ledger: tracked(defaultsTracked))
        var state = BoostAutoConfigState()
        state.ledger = r.ledger
        state.add(r.changes)
        let cap = try XCTUnwrap(r.changes.first { $0.setting == .cumulativeSmbCap60Min })
        let reverted = try XCTUnwrap(state.revert(cap.id, in: r.settings))
        XCTAssertEqual(reverted.cumulativeSmbCap60Min, 10)
        XCTAssertTrue(state.changes.first { $0.id == cap.id }!.reverted)
        XCTAssertNil(state.revert(cap.id, in: reverted)) // once
        // the factory value would read as auto-config's; the revert keeps it
        let next = run(suggestion(confirmed: 3.5, committed: 0.6), settings: reverted, ledger: state.ledger)
        XCTAssertEqual(next.settings.cumulativeSmbCap60Min, 10)
        XCTAssertFalse(next.changes.contains { $0.setting == .cumulativeSmbCap60Min })
        // a value the person sets afterwards ends the hold; at the factory value the cap follows again
        var edited = next.settings
        edited.cumulativeSmbCap60Min = 9
        let afterEdit = run(suggestion(confirmed: 3.5, committed: 0.6), settings: edited, ledger: next.ledger)
        XCTAssertNil(afterEdit.ledger.keptByPerson["cumulativeSmbCap60Min"])

        // what the screen shows
        var shown = BoostAutoConfigState()
        shown.ledger = next.ledger
        XCTAssertTrue(shown.isKeptByYou(.cumulativeSmbCap60Min, in: next.settings))
        XCTAssertTrue(next.notes.contains { $0.contains("kept: reverted by you to 10") })
        XCTAssertFalse(shown.isKeptByYou(.cumulativeSmbCap60Min, in: edited)) // changed since: no longer held
        XCTAssertFalse(shown.isKeptByYou(.v6PrimerCapU, in: next.settings))
        XCTAssertFalse(shown.isKeptByYou(.v6Aggression, in: next.settings))
        XCTAssertEqual(afterEdit.settings.cumulativeSmbCap60Min, 9) // off the factory value and not written: kept
    }

    func testAReviewedProposalIsRecordedAsAutoConfigs() {
        let p = BoostAutoConfig.propose(BoostHistorySummary(
            windowDays: 14, dailyTotalsU: Array(repeating: 40, count: 14), smbSizesU: [0.5, 1, 1.5], manualBolusSizesU: [],
            readingCount: 4000, cgmCoveredSeconds: 4000 * 300, fractionBelow70: 0.02, fractionBelow63: 0.01,
            fractionBelow54: 0.002, meanGlucoseMgdl: 130, maxBolusU: 8, maxIOBU: 6, current: BoostSettings()
        ))
        var ledger = BoostAutoConfigLedger()
        let applied = p.applied(to: BoostSettings())
        ledger.recordApplied(p, settings: applied)
        XCTAssertEqual(ledger.written["cumulativeSmbCap60Min"], applied.cumulativeSmbCap60Min)
        XCTAssertNil(ledger.written["aggression"]) // unchanged items are not recorded
        XCTAssertTrue(p.dataSummary.hasPrefix("14 days: 14 with insulin data, 4000 CGM readings, 3 SMBs, 0 manual boluses"))
    }
}
