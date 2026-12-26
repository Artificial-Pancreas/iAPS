import BoostCore
@testable import BoostIAPS
import OrefModels
import XCTest

final class BoostHourStripTests: XCTestCase {
    private let now = BoostFixture.noon
    private let walking = ["steps 120/480/900/1240", "activity active 80%", "activity target 150"]
    private let dash = "\u{2013}"

    /// A dosing cycle with no SMB, tier oref1+, the meal engine idle.
    private func record(
        _ mode: BoostDecisionRecord.Mode = .dosing,
        units: Double? = 0,
        minutesAgo: Double = 1,
        edit: (inout BoostDecisionRecord) -> Void = { _ in }
    ) -> BoostDecisionRecord {
        var r = BoostDecisionRecord(
            date: now.addingTimeInterval(-minutesAgo * 60), mode: mode, error: "",
            enacted: mode == .dosing ? nil : .init(units: 0.1, rate: nil, duration: nil)
        )
        r.error = nil
        r.boost = .init(units: units, rate: nil, duration: nil)
        r.tier = "ENHANCED_OREF1"
        r.v1Units = units
        r.v6State = "IDLE"
        r.v6Score = 0.31
        r.v6Drove = true
        edit(&r)
        return r
    }

    /// One quiet dosing cycle every 5 minutes for the hour and the one before it, `minutesAgo` 1, 6, … 61.
    private func hour(_ edit: (Int, inout BoostDecisionRecord) -> Void = { _, _ in }) -> [BoostDecisionRecord] {
        (0 ... 12).map { i in record(minutesAgo: 1 + Double(i) * 5) { edit(i, &$0) } }
    }

    private func strip(
        _ records: [BoostDecisionRecord],
        steps: Bool = false,
        pumpHistory: [PumpHistoryEvent] = []
    ) -> BoostHourStrip {
        BoostHourStrip.make(records, pumpHistory: pumpHistory, now: now, useSteps: steps)
    }

    /// A pump history entry `minutesAgo`: an SMB unless `type` says otherwise.
    private func pumped(
        _ units: Decimal,
        minutesAgo: Double,
        type: EventType = .smb,
        isSMB: Bool? = nil
    ) -> PumpHistoryEvent {
        PumpHistoryEvent(
            id: "\(type)-\(minutesAgo)", type: type, timestamp: now.addingTimeInterval(-minutesAgo * 60), amount: units,
            isSMB: isSMB
        )
    }

    private func latest(_ r: BoostDecisionRecord, steps: Bool = false) -> BoostHourStrip {
        strip([r], steps: steps)
    }

    // MARK: Showing at all

    func testNothingUnlessBoostIsEnabled() throws {
        var home = BoostHomeState()
        home.update(history: [record()], now: now)
        XCTAssertNil(BoostHourStrip.make(home, pumpHistory: [], now: now))
        home.enabled = true
        home.useSteps = true
        let s = try XCTUnwrap(BoostHourStrip.make(home, pumpHistory: [pumped(0.4, minutesAgo: 3)], now: now))
        XCTAssertEqual(s.totalValue, "0.4")
        XCTAssertNotNil(s.steps)
        XCTAssertNotNil(s.profile)
        XCTAssertEqual(home.latest, home.recent.first)
    }

    /// Boost just enabled: waiting, no mode, a dash for the total (nothing to add up), steps and profile empty.
    func testNoDecisionYet() {
        let s = strip([], steps: true)
        XCTAssertEqual(
            s.now,
            .init(symbol: "hourglass", value: "Waiting", caption: "no decision yet", short: "no decision", category: .idle)
        )
        XCTAssertNil(s.latest)
        XCTAssertNil(s.mode)
        XCTAssertFalse(s.stale)
        XCTAssertEqual(s.totalValue, dash)
        XCTAssertNil(s.totalUnit)
        XCTAssertEqual(s.steps, .init(symbol: "figure.walk", value: dash, unavailable: false))
        // no environment: a dim dash under the steps
        XCTAssertEqual(s.profile, .init(value: dash, line: dash, shortLine: dash, changed: false))
    }

    // MARK: The mockup's states

    func testIdle() {
        let s = strip(hour(), steps: true)
        XCTAssertEqual(
            s.now, .init(symbol: "bolt", value: "Idle", caption: "no SMB needed", short: "none needed", category: .idle)
        )
        XCTAssertNil(s.mode)
        XCTAssertEqual(s.hourTotal, 0)
        // cycles and no SMB: the dim dash, not "0 U"
        XCTAssertEqual(s.totalValue, dash)
        XCTAssertNil(s.totalUnit)
        XCTAssertEqual(s.latest?.id, hour()[0].id)
        XCTAssertFalse(s.stale)
    }

    func testSMBByATier() {
        let records = hour { i, r in
            if i == 0 { r.boost?.units = 0.7
                r.v1Units = 0.7 }
            if i == 1 { r.boost?.units = 0.5
                r.v1Units = 0.5 }
        }
        let s = strip(records, pumpHistory: [pumped(0.7, minutesAgo: 1), pumped(0.5, minutesAgo: 6)])
        XCTAssertEqual(
            s.now, .init(symbol: "gauge.medium", value: "0.7 U", caption: "SMB · oref1+", short: "oref1+", category: .acting)
        )
        XCTAssertEqual(s.hourTotal, 1.2, accuracy: 1E-9)
        XCTAssertEqual(s.totalValue, "1.2")
        XCTAssertEqual(s.totalUnit, "U")
        // a tier with no short name of its own, and a cap that cut the dose
        let uam = latest(record(units: 0.35) {
            $0.tier = "UAM_HIGH_BOOST"
            $0.limits = ["max IOB"]
        })
        XCTAssertEqual(uam.now.value, "0.35 U")
        XCTAssertEqual(uam.now.caption, "SMB · UAM high · max IOB")
        // the short caption keeps the cut
        XCTAssertEqual(uam.now.shortCaption, "max IOB")
        XCTAssertEqual(uam.now.symbol, "gauge.high")
    }

    /// The meal engine dosed while V1 had no tier: the dose and the meal engine, never "none".
    func testTheMealEngineDosedWithTierNone() {
        let meal = record(units: 2.3) {
            $0.tier = "NONE"
            $0.v1Units = 0
            $0.v6State = "CONFIRMED"
            $0.v6Dose = 2.3
        }
        let s = latest(meal)
        XCTAssertEqual(
            s.now, .init(symbol: "fork.knife", value: "2.3 U", caption: "meal confirmed", short: "meal", category: .acting)
        )
        XCTAssertFalse(s.now.caption.contains("none"))
        // no meal state the strip names: the engine
        let primer = latest(record(units: 0.4) {
            $0.tier = "NONE"
            $0.v6State = "IDLE"
        })
        XCTAssertEqual(primer.now.caption, "meal engine")
    }

    func testWhoGaveTheSMB() {
        // the seam ran outside a meal state: V1's dose, the meal engine only capping it
        XCTAssertFalse(record(units: 0.4) { $0.v1Units = 0.6 }.mealEngineGaveSMB)
        XCTAssertFalse(record(units: 0.4) { $0.v6State = "OBSERVING" }.mealEngineGaveSMB)
        // a meal state, or more than V1 asked for
        XCTAssertTrue(record(units: 0.4) { $0.v6State = "COMMITTED" }.mealEngineGaveSMB)
        XCTAssertTrue(record(units: 0.8) { $0.v1Units = 0.4 }.mealEngineGaveSMB)
        // the seam did not run (asleep, the gate closed): V1's
        XCTAssertFalse(record(units: 0.4) {
            $0.v6Drove = nil
            $0.v6State = "CONFIRMED"
        }.mealEngineGaveSMB)
        // no SMB, or not Boost's
        XCTAssertFalse(record(units: 0) { $0.v6State = "CONFIRMED" }.mealEngineGaveSMB)
        XCTAssertFalse(record(.stoodDown, units: 0.4) { $0.v6State = "CONFIRMED" }.mealEngineGaveSMB)
    }

    func testMealWatchingWithoutADose() {
        let s = latest(record { $0.v6State = "OBSERVING" })
        XCTAssertEqual(
            s.now, .init(symbol: "eye", value: "Watching", caption: "possible meal", short: "maybe meal", category: .watching)
        )
        XCTAssertEqual(latest(record { $0.v6State = "COMMITTED" }).now.value, "Committed")
        XCTAssertEqual(latest(record { $0.v6State = "RECOVERING" }).now.value, "Recovering")
        XCTAssertEqual(latest(record { $0.v6State = "CONFIRMED" }).now.category, .watching)
        XCTAssertEqual(latest(record { $0.v6State = "CONFIRMED" }).now.caption, "confirmed")
    }

    /// A pause the mode section explains reads "oref1 only" (what Boost still does, its tiers paused); one it does
    /// not names the gate's cause. Night mode names itself.
    func testPausedOnPurpose() {
        let sleep = latest(record { $0.gateClosedBy = "sleep" })
        XCTAssertEqual(sleep.now, .init(symbol: "pause.circle", value: "Paused", caption: "oref1 only", category: .paused))
        XCTAssertEqual(sleep.mode, .init(kind: .asleep, pausing: true))
        let window = latest(record { $0.gateClosedBy = "night window" })
        XCTAssertEqual(window.now.caption, "oref1 only")
        XCTAssertEqual(window.mode, .init(kind: .nightWindow, pausing: true))
        XCTAssertEqual(latest(record { $0.gateClosedBy = "lie-in" }).mode, .init(kind: .lieIn, pausing: true))
        let tt = latest(record { $0.gateClosedBy = "high temp target" })
        XCTAssertEqual(tt.now.symbol, "pause.circle")
        XCTAssertEqual(tt.now.caption, "oref1 only")
        XCTAssertEqual(tt.mode, .init(kind: .highTempTarget, pausing: true))
        let overrideTarget = latest(record { $0.gateClosedBy = "high override target" })
        XCTAssertEqual(overrideTarget.now.caption, "oref1 only")
        XCTAssertEqual(overrideTarget.mode, .init(kind: .highTempTarget, pausing: true))
        // a cause no mode shows: named
        let closed = latest(record { $0.gateClosedBy = "closed" })
        XCTAssertEqual(closed.now.caption, "gate closed")
        XCTAssertNil(closed.mode)
        // night mode
        let night = latest(record {
            $0.nightMode = true
            $0.gateClosedBy = "night window"
        })
        XCTAssertEqual(night.now.caption, "night mode")
        XCTAssertEqual(night.mode, .init(kind: .nightWindow, pausing: true))
        // a pause outranks the meal engine watching
        XCTAssertEqual(latest(record {
            $0.gateClosedBy = "sleep"
            $0.v6State = "OBSERVING"
        }).now.category, .paused)
        // V1's base SMB while the gate is closed is still a dose; the mode stays, not as the pause
        let base = latest(record(units: 0.3) {
            $0.gateClosedBy = "sleep"
            $0.v6Drove = nil
            $0.tier = "REGULAR_OREF1"
        })
        XCTAssertEqual(base.now.value, "0.3 U")
        XCTAssertEqual(base.now.caption, "SMB · oref1")
        XCTAssertEqual(base.mode, .init(kind: .asleep, pausing: false))
    }

    /// Pre-sleep closes the gate only through night mode's sleep rule (the gate's "sleep" outside the window); in
    /// the window the window is the cause, named in the caption, pre-sleep shown beside it.
    func testPreSleepAndTheGate() {
        let tags = ["steps 0/0/0/12", "sleep preSleep"]
        let closing = latest(record {
            $0.environment = tags
            $0.gateClosedBy = "sleep"
        })
        XCTAssertEqual(closing.mode, .init(kind: .preSleep, pausing: true))
        XCTAssertEqual(closing.now.caption, "oref1 only")
        let inWindow = latest(record {
            $0.environment = tags
            $0.gateClosedBy = "night window"
        })
        XCTAssertEqual(inWindow.mode, .init(kind: .preSleep, pausing: false))
        XCTAssertEqual(inWindow.now.caption, "night window")
        let open = latest(record { $0.environment = tags })
        XCTAssertEqual(open.mode, .init(kind: .preSleep, pausing: false))
        XCTAssertEqual(open.now.value, "Idle")
    }

    func testStoodDownAndLogOnly() {
        let down = latest(record(.stoodDown, units: 0.5) { $0.v6State = "OBSERVING" })
        XCTAssertEqual(
            down.now,
            .init(symbol: "pause.circle", value: "Paused", caption: "Auto ISF running", short: "Auto ISF", category: .paused)
        )
        let log = latest(record(.logOnly, units: 0.5))
        XCTAssertEqual(log.now.value, "Log only")
        // oref1's SMBs still count
        XCTAssertEqual(strip([record(.stoodDown)], pumpHistory: [pumped(0.4, minutesAgo: 2)]).totalValue, "0.4")
        // the mode still shows, never as the pause: Boost is not the one dosing
        let asleep = latest(record(.stoodDown) {
            $0.gateClosedBy = "sleep"
            $0.environment = ["sleep sleeping"]
        })
        XCTAssertEqual(asleep.mode, .init(kind: .asleep, pausing: false))
    }

    func testLimitedByAGuard() {
        let cap = latest(record { $0.capReached = true })
        XCTAssertEqual(
            cap.now,
            .init(
                symbol: "arrow.down.to.line", value: "Capped", caption: "60-min SMB cap", short: "60-min cap",
                category: .limited
            )
        )
        XCTAssertEqual(latest(record { $0.tier = "CUMULATIVE_SMB_CAP" }).now.value, "Capped")
        let iob = latest(record { $0.limits = ["smb interval", "max IOB"] })
        XCTAssertEqual(iob.now.value, "Capped")
        XCTAssertEqual(iob.now.caption, "max IOB")
        XCTAssertEqual(latest(record { $0.limits = ["max bolus"] }).now.caption, "max bolus")
        XCTAssertEqual(latest(record { $0.limits = ["recovery target"] }).now.caption, "recovery target")
        // V1's low suspend: its predictions below the threshold, not glucose low now
        let low = latest(record { $0.lowSuspend = true })
        XCTAssertEqual(
            low.now,
            .init(
                symbol: "arrow.down.right.circle", value: "No SMB", caption: "low predicted", short: "low ahead",
                category: .limited
            )
        )
        let prefs = latest(record { $0.smbBlocked = "SMB preferences off" })
        XCTAssertEqual(prefs.now.value, "SMBs off")
        XCTAssertEqual(prefs.now.caption, "SMB preferences")
        XCTAssertEqual(prefs.now.shortCaption, "SMB prefs")
        XCTAssertEqual(prefs.now.category, .limited)
        XCTAssertEqual(latest(record { $0.smbBlocked = "SMB off" }).now.caption, "by an override")
        XCTAssertEqual(latest(record { $0.smbBlocked = "SMB off" }).now.shortCaption, "override")
        // low suspend says more than the switches that also kept SMBs off
        XCTAssertEqual(latest(record {
            $0.lowSuspend = true
            $0.smbBlocked = "SMB preferences off"
        }).now.value, "No SMB")
        // and outranks a pause: the mode then shows without the paused colour
        let presleep = latest(record {
            $0.lowSuspend = true
            $0.gateClosedBy = "sleep"
            $0.environment = ["steps 0/0/0/12", "sleep preSleep"]
        })
        XCTAssertEqual(presleep.now.value, "No SMB")
        XCTAssertEqual(presleep.mode, .init(kind: .preSleep, pausing: false))
        // the SMB interval held one back: not a limit worth a colour
        let interval = latest(record { $0.limits = ["smb interval"] })
        XCTAssertEqual(interval.now.category, .idle)
        XCTAssertEqual(interval.now.caption, "SMB interval")
        XCTAssertEqual(interval.now.shortCaption, "interval")
    }

    func testTheCapAfterSMBsKeepsTheirTotal() {
        let records = hour { i, r in
            if i < 4 { r.capReached = true } else if i < 8 { r.boost?.units = 0.8
                r.v1Units = 0.8 }
        }
        let s = strip(records, pumpHistory: (4 ..< 8).map { pumped(0.8, minutesAgo: 1 + Double($0) * 5) })
        XCTAssertEqual(s.now.value, "Capped")
        XCTAssertEqual(s.hourTotal, 3.2, accuracy: 1E-9)
        XCTAssertEqual(s.totalValue, "3.2")
        XCTAssertEqual(s.totalUnit, "U")
    }

    /// The profile % sits under the steps: idle says only why there was no SMB.
    func testIdleOnAnInactiveProfile() {
        let s = latest(record {
            $0.environment = ["steps 0/0/0/462", "activity inactive 130%"]
            $0.profilePercent = 130
            $0.profileCause = "inactive"
        }, steps: true)
        XCTAssertEqual(s.now.value, "Idle")
        XCTAssertEqual(s.now.caption, "no SMB needed")
        XCTAssertEqual(s.steps?.value, "462")
        XCTAssertEqual(s.profile, .init(value: "130%", line: "130% inactive", shortLine: "130% inact", changed: true))
        XCTAssertNil(s.mode)
    }

    func testFailed() {
        let records = hour { i, r in if i == 0 { r.error = "emptyIOB"
            r.boost = nil } }
        let s = strip(records)
        XCTAssertEqual(
            s.now,
            .init(symbol: "exclamationmark.triangle", value: "Failed", caption: "no decision", category: .problem)
        )
        XCTAssertFalse(s.stale)
        // no environment in a failed record: no mode, the steps and profile empty
        XCTAssertNil(s.mode)
        let withSteps = strip(records, steps: true)
        XCTAssertEqual(withSteps.steps?.value, dash)
        XCTAssertEqual(withSteps.profile?.value, dash)
        XCTAssertEqual(withSteps.profile?.line, dash)
        XCTAssertEqual(withSteps.totalValue, dash)
    }

    func testStepsOff() {
        let s = strip(hour(), steps: false)
        XCTAssertNil(s.steps)
        XCTAssertNil(s.profile)
        // the modes that need no steps still show
        XCTAssertEqual(latest(record { $0.gateClosedBy = "night window" }).mode?.kind, .nightWindow)
        XCTAssertEqual(latest(record { $0.postRescue = true }).mode?.kind, .afterLow)
    }

    // MARK: Staleness

    func testStale() {
        // the last three cycles missed
        let records = Array(hour { i, r in if i < 5 { r.boost?.units = 0.3
            r.v1Units = 0.3 } }.dropFirst(3))
        let s = strip(records, steps: true, pumpHistory: (3 ..< 5).map { pumped(0.3, minutesAgo: 1 + Double($0) * 5) })
        XCTAssertTrue(s.stale)
        XCTAssertEqual(
            s.now, .init(symbol: "clock", value: "16 min", caption: "no new decision", short: "no update", category: .problem)
        )
        XCTAssertEqual(s.latest?.id, records[0].id)
        XCTAssertEqual(s.hourTotal, 0.6, accuracy: 1E-9)
        XCTAssertEqual(s.totalValue, "0.6")
        XCTAssertNotNil(s.steps)
    }

    func testStaleAfterTwelveMinutes() {
        XCTAssertFalse(latest(record(minutesAgo: 12)).stale)
        XCTAssertTrue(latest(record(minutesAgo: 12.1)).stale)
        // the latest decision when the hour has none
        let old = latest(record(minutesAgo: 125))
        XCTAssertTrue(old.stale)
        XCTAssertEqual(old.now.value, "2 h")
        // nothing in the hour to add up
        XCTAssertEqual(old.totalValue, dash)
        XCTAssertEqual(BoostHourStrip.ageText(3 * 24 * 3600 + 60), "3 d")
    }

    // MARK: The hour's total

    /// The SMBs in pump history, as the 60-minute cap counts them; one bolus with an SMB flag counts too.
    func testTheHourTotal() {
        let history = [
            pumped(0.2, minutesAgo: 0.5),
            pumped(0.3, minutesAgo: 30, type: .bolus, isSMB: true),
            // not SMBs
            pumped(2, minutesAgo: 10, type: .bolus),
            pumped(1, minutesAgo: 12, type: .bolus, isSMB: false),
            pumped(0.5, minutesAgo: 20, type: .isExternal),
            // outside the hour
            pumped(0.7, minutesAgo: 61),
            pumped(0.7, minutesAgo: 600)
        ]
        XCTAssertEqual(strip([], pumpHistory: history).hourTotal, 0.5, accuracy: 1E-9)
        // newest first, as on the bus, or oldest first: the same
        XCTAssertEqual(strip([], pumpHistory: history.reversed()), strip([], pumpHistory: history))
        // the hour's edge: 60:00 ago in, 60:01 out; ahead of now out
        XCTAssertEqual(strip([], pumpHistory: [pumped(0.3, minutesAgo: 60)]).hourTotal, 0.3, accuracy: 1E-9)
        XCTAssertEqual(strip([], pumpHistory: [pumped(0.3, minutesAgo: 60 + 1.0 / 60)]).hourTotal, 0)
        XCTAssertEqual(strip([], pumpHistory: [pumped(0.3, minutesAgo: -0.5)]).hourTotal, 0)
        // the same sum as the engine's cap
        let cap = BoostInputAssembly.smbHistory(history, nowMs: now.timeIntervalSince1970 * 1000).volume60Min
        XCTAssertEqual(strip([], pumpHistory: history).hourTotal, cap, accuracy: 1E-9)
    }

    /// Decisions that dosed with no SMB in pump history (the pump suspended, the enact failed): no total.
    func testDecidedSMBsThatNeverReachedThePumpAreNotCounted() {
        let records = hour { _, r in
            r.boost?.units = 2
            r.v1Units = 2
        }
        XCTAssertTrue(records.allSatisfy(\.boostDosed))
        let suspended = [pumped(0, minutesAgo: 40, type: .pumpSuspend), pumped(3, minutesAgo: 90)]
        let s = strip(records, pumpHistory: suspended)
        XCTAssertEqual(s.now.value, "2.0 U")
        XCTAssertEqual(s.hourTotal, 0)
        XCTAssertEqual(s.totalValue, dash)
        XCTAssertNil(s.totalUnit)
        // only what was delivered
        XCTAssertEqual(strip(records, pumpHistory: suspended + [pumped(0.6, minutesAgo: 50)]).totalValue, "0.6")
    }

    func testTheTotalText() {
        func total(_ units: Decimal) -> BoostHourStrip {
            strip([record(units: 0.1)], pumpHistory: [pumped(units, minutesAgo: 1)])
        }
        XCTAssertEqual(total(1.1).totalValue, "1.1")
        XCTAssertEqual(total(0.35).totalValue, "0.35")
        XCTAssertEqual(total(1).totalValue, "1.0")
        XCTAssertEqual(total(1).totalUnit, "U")
        XCTAssertEqual(total(0).totalValue, dash)
        XCTAssertNil(total(0).totalUnit)
        XCTAssertEqual(BoostHourStrip.totalCaption, "60 min")
    }

    func testTheFutureIsIgnoredAndTheClockMayGoBack() {
        // the clock was set back 20 minutes: entries from before the change lie ahead of now
        let ahead = (0 ..< 3).map { i in record(units: 0.5, minutesAgo: -20 - Double(i) * 5) }
        let after = (0 ..< 3).map { i in record(minutesAgo: 1 + Double(i) * 5) }
        let history = (ahead + after).sorted { $0.time > $1.time }
        let s = strip(history)
        XCTAssertEqual(s.latest?.id, after[0].id)
        XCTAssertEqual(s.now.value, "Idle")
        XCTAssertEqual(s.hourTotal, 0)
        XCTAssertFalse(s.stale)
        // only entries ahead: no decision to show
        XCTAssertNil(strip(ahead).latest)
        // the order given does not matter
        XCTAssertEqual(strip(after.reversed()), strip(after))
    }

    // MARK: The window

    func testTheWindowKeepsTheHourAndOneBefore() {
        let history = (0 ..< 30).map { i in record(minutesAgo: 1 + Double(i) * 5) }
        let window = BoostHourStrip.window(history, now: now)
        // 1 … 56 minutes ago, then 61
        XCTAssertEqual(window.count, 13)
        XCTAssertEqual(window.last?.id, history[12].id)
        // only old entries: the newest of them
        XCTAssertEqual(BoostHourStrip.window(Array(history.suffix(5)), now: now).map(\.id), [history[25].id])
        XCTAssertEqual(BoostHourStrip.window([], now: now), [])
        // the strip from the window as from the whole history
        XCTAssertEqual(strip(window, steps: true), strip(history, steps: true))
        var home = BoostHomeState()
        home.update(history: history, now: now)
        XCTAssertEqual(home.recent, window)
        XCTAssertEqual(home.latest?.id, history[0].id)
    }

    // MARK: Steps and the profile %

    func testSteps() {
        let walking = latest(record { $0.environment = self.walking }, steps: true)
        XCTAssertEqual(walking.steps, .init(symbol: "figure.walk", value: "1240", unavailable: false))
        // the step counter gave no answer
        let dark = latest(record { $0.environment = ["steps unavailable (denied)"] }, steps: true)
        XCTAssertEqual(
            dark.steps,
            .init(symbol: "figure.walk.motion.trianglebadge.exclamationmark", value: dash, unavailable: true)
        )
        // its profile is 100: no inactivity raise without steps, no second row
        XCTAssertEqual(dark.profile?.value, "100%")
        XCTAssertNil(dark.profile?.line)
        // no count in the tags
        XCTAssertEqual(latest(record { $0.environment = ["activity inactive 130%"] }, steps: true).steps?.value, dash)
        // asleep: the same icon, the mode says asleep
        let asleep = latest(record { $0.environment = ["steps 0/0/0/4", "sleep sleeping"] }, steps: true)
        XCTAssertEqual(asleep.steps?.symbol, "figure.walk")
        XCTAssertEqual(asleep.mode?.kind, .asleep)
    }

    /// Under the steps with its cause when not 100; at 100 nothing (the steps alone, centred).
    func testTheProfilePercent() {
        func profile(_ edit: @escaping (inout BoostDecisionRecord) -> Void) -> BoostHourStrip.Profile? {
            latest(record {
                $0.environment = ["steps 0/0/0/900"]
                edit(&$0)
            }, steps: true).profile
        }
        XCTAssertEqual(profile { _ in }, .init(value: "100%", line: nil, shortLine: nil, changed: false))
        XCTAssertEqual(profile {
            $0.profilePercent = 80
            $0.profileCause = "lightAerobic"
        }, .init(value: "80%", line: "80% active", shortLine: "80% active", changed: true))
        XCTAssertEqual(profile {
            $0.profilePercent = 130
            $0.profileCause = "inactive"
        }, .init(value: "130%", line: "130% inactive", shortLine: "130% inact", changed: true))
        // an override's percentage held the activity %: 100 under it, so nothing either
        XCTAssertEqual(
            profile { $0.environment = ["steps 0/0/0/100", "activity 130% held (override 120%)"] },
            .init(value: "100%", line: nil, shortLine: nil, changed: false)
        )
    }

    /// With steps off the environment gives no profile % (and no steps): the section goes.
    func testStepsOffGivesNoProfilePercent() throws {
        let d = try BoostCycle.run(cycle(steps: .off), settings: .enabledDefaults, state: .initial).decision
        XCTAssertEqual(d.profilePercent, 100)
        XCTAssertNil(BoostDecisionRecord(date: now, mode: .dosing, decision: d, enacted: nil).profilePercent)
    }

    // MARK: Modes

    func testModePrecedence() {
        XCTAssertEqual(
            BoostHourStrip.ModeKind.allCases,
            [.asleep, .lieIn, .preSleep, .nightWindow, .highTempTarget, .exercise, .afterLow, .recovery, .preMeal]
        )
        // every mode at once: asleep
        var r = record {
            $0.environment = ["sleep sleeping", "lie-in", "activity active 80%", "recovery ×0.5"]
            $0.gateClosedBy = "night window"
            $0.exercise = true
            $0.postRescue = true
            $0.preMeal = "72 (meal ~12:40 in 55 min)"
        }
        var order: [BoostHourStrip.ModeKind] = []
        while let kind = BoostHourStrip.mode(r) {
            order.append(kind)
            switch kind {
            case .asleep: r.environment = r.environment?.filter { $0 != "sleep sleeping" }
                r.environment?.append("sleep preSleep")
            case .lieIn: r.environment = r.environment?.filter { $0 != "lie-in" }
            case .preSleep: r.environment = r.environment?.filter { $0 != "sleep preSleep" }
            case .nightWindow: r.gateClosedBy = "high temp target"
            case .highTempTarget: r.gateClosedBy = nil
            case .exercise: r.exercise = nil
                r.environment = r.environment?.filter { $0 != "activity active 80%" }
            case .afterLow: r.postRescue = nil
            case .recovery: r.environment = []
            case .preMeal: r.preMeal = nil
            }
        }
        XCTAssertEqual(order, BoostHourStrip.ModeKind.allCases)
    }

    func testEveryModeFromTheRecord() {
        func mode(_ edit: @escaping (inout BoostDecisionRecord) -> Void) -> BoostHourStrip.ModeKind? {
            BoostHourStrip.mode(record(edit: edit))
        }
        XCTAssertNil(mode { _ in })
        XCTAssertEqual(mode { $0.environment = ["sleep sleeping"] }, .asleep)
        // the detector's hold after a boundary exit, and the gate's "sleep" without pre-sleep
        XCTAssertEqual(mode { $0.environment = ["sleep hold"] }, .asleep)
        XCTAssertEqual(mode { $0.gateClosedBy = "sleep" }, .asleep)
        XCTAssertEqual(mode { $0.environment = ["lie-in"] }, .lieIn)
        XCTAssertEqual(mode { $0.gateClosedBy = "lie-in" }, .lieIn)
        // after getting up: a lie-in only while it still holds night mode
        XCTAssertNil(mode { $0.environment = ["lie-in (woke)"] })
        XCTAssertEqual(mode {
            $0.environment = ["lie-in (woke)"]
            $0.nightMode = true
        }, .lieIn)
        XCTAssertEqual(mode { $0.environment = ["sleep preSleep"] }, .preSleep)
        XCTAssertEqual(mode { $0.gateClosedBy = "night window" }, .nightWindow)
        XCTAssertEqual(mode { $0.gateClosedBy = "high temp target" }, .highTempTarget)
        XCTAssertEqual(mode { $0.gateClosedBy = "high override target" }, .highTempTarget)
        XCTAssertEqual(mode { $0.exercise = true }, .exercise)
        // an older record: the exercise state's tag
        XCTAssertEqual(mode { $0.environment = ["activity vigorousAerobic 70%"] }, .exercise)
        XCTAssertNil(mode { $0.environment = ["activity inactive 130%", "activity target 150"] })
        XCTAssertNil(mode { $0.environment = ["activity 80% held (override 120%)"] })
        XCTAssertEqual(mode { $0.postRescue = true }, .afterLow)
        XCTAssertEqual(mode { $0.environment = ["recovery ×0.5"] }, .recovery)
        XCTAssertEqual(mode { $0.preMeal = "72 (meal ~12:59 in 60 min)" }, .preMeal)
        XCTAssertNil(mode { $0.preMeal = "suppressed: temp target" })
        XCTAssertNil(mode { $0.preMeal = "not lower than 72" })
        // only the sleep family and a high temp target pause Boost
        for kind in [BoostHourStrip.ModeKind.exercise, .afterLow, .recovery, .preMeal] {
            XCTAssertFalse(BoostHourStrip.explains(kind, record { $0.gateClosedBy = "sleep" }))
        }
    }

    private func counts(_ s5: Int = 0, _ s15: Int = 0, _ s30: Int = 0, _ s60: Int) -> BoostStepInput {
        .counts(BoostStepCounts(steps5: s5, steps15: s15, steps30: s30, steps60: s60, today: 3000))
    }

    /// Flat glucose: no SMB to hide a pause.
    private func cycle(at clock: Date = BoostFixture.noon, steps: BoostStepInput) -> BoostCycleInputs {
        var f = BoostFixture()
        f.clock = clock
        f.glucose = Array(repeating: 110, count: 10)
        f.steps = steps
        return f.inputs
    }

    private var stepsOn: BoostSettings {
        var s = BoostSettings.enabledDefaults
        s.useSteps = true
        return s
    }

    private func mode(_ d: BoostDecision, at clock: Date = BoostFixture.noon) -> BoostHourStrip.Mode? {
        BoostHourStrip.make(
            [BoostDecisionRecord(date: clock, mode: .dosing, decision: d, enacted: nil)],
            pumpHistory: [],
            now: clock,
            useSteps: true
        )
        .mode
    }

    /// Each mode from what a real cycle records.
    func testModesFromRealCycles() throws {
        // exercise: active steps
        let walking = try BoostCycle.run(cycle(steps: counts(0, 0, 0, 2000)), settings: stepsOn, state: .initial).decision
        XCTAssertTrue(walking.exerciseActive)
        XCTAssertEqual(mode(walking), .init(kind: .exercise, pausing: false))
        // recovery after it
        var settings = stepsOn
        settings.postExerciseEnabled = true
        var state = BoostCycleState.initial
        state.environment.recovery = RecoveryState(
            wasExerciseActive: true, exerciseStartMs: BoostFixture.noon.timeIntervalSince1970 * 1000 - 30 * 60000
        )
        state.environment.lastExerciseState = .active
        let recovering = try BoostCycle.run(cycle(steps: counts(0, 0, 0, 1000)), settings: settings, state: state).decision
        XCTAssertEqual(mode(recovering), .init(kind: .recovery, pausing: false))
        // the night window, with steps off too
        let night = BoostFixture.at(hour: 2)
        let windowed = try BoostCycle.run(cycle(at: night, steps: .off), settings: .enabledDefaults, state: .initial).decision
        XCTAssertEqual(mode(windowed, at: night)?.kind, .nightWindow)
        // the lie-in
        let morning = BoostFixture.at(hour: 8)
        let lieIn = try BoostCycle.run(cycle(at: morning, steps: counts(0, 0, 0, 100)), settings: stepsOn, state: .initial)
            .decision
        XCTAssertEqual(mode(lieIn, at: morning), .init(kind: .lieIn, pausing: true))
        // a high temp target
        var tt = BoostFixture()
        tt.temptargetSet = true
        tt.minBG = 140
        tt.maxBG = 140
        let high = try BoostCycle.run(tt.inputs, settings: .enabledDefaults, state: .initial).decision
        XCTAssertEqual(mode(high)?.kind, .highTempTarget)
        // after a low
        var low = BoostFixture()
        low.glucose = [110, 105, 100, 95, 90, 85, 80, 74, 70, 72]
        let rescued = try BoostCycle.run(low.inputs, settings: .enabledDefaults, state: .initial).decision
        XCTAssertTrue(rescued.postRescueWindow)
        XCTAssertEqual(mode(rescued)?.kind, .afterLow)
        // pre-meal: six lunches at 13:00 learned
        var lunches = MealTimeHistory()
        for day in 1 ... 6 {
            lunches = MealTimeLearner.record(
                lunches, tsMs: (BoostFixture.at(hour: 13).timeIntervalSince1970 - Double(day) * 86400) * 1000
            )
        }
        var preMealOn = BoostSettings.enabledDefaults
        preMealOn.v6PreMealTarget = true
        let beforeLunch = BoostFixture.at(hour: 11, minute: 59)
        let preMeal = try BoostCycle.run(
            cycle(at: beforeLunch, steps: .off), settings: preMealOn, state: BoostCycleState(mealTimes: lunches)
        ).decision
        XCTAssertEqual(mode(preMeal, at: beforeLunch)?.kind, .preMeal)
    }

    /// The owner's evening: pre-sleep before the window, and V1's low suspend at the same time. The now part says no
    /// SMB for a predicted low; the mode says pre-sleep.
    func testPreSleepFromTheDetector() throws {
        var f = BoostFixture()
        f.clock = BoostFixture.at(hour: 20, minute: 30)
        f.glucose = Array(repeating: 110, count: 10)
        f.steps = counts(0, 0, 0, 0)
        var state = BoostCycleState.initial
        var found: BoostDecision?
        while found == nil, f.clock < BoostFixture.at(hour: 22) {
            let (decision, next) = try BoostCycle.run(f.inputs, settings: stepsOn, state: state)
            if decision.environmentTags.contains("sleep preSleep") { found = decision } else {
                state = next
                f.clock = f.clock.addingTimeInterval(300)
            }
        }
        let d = try XCTUnwrap(found)
        var r = BoostDecisionRecord(date: f.clock, mode: .dosing, decision: d, enacted: nil)
        XCTAssertEqual(BoostHourStrip.mode(r), .preSleep)
        r.lowSuspend = true
        let s = BoostHourStrip.make([r], pumpHistory: [], now: f.clock, useSteps: true)
        XCTAssertEqual(s.now.value, "No SMB")
        XCTAssertEqual(s.now.caption, "low predicted")
        XCTAssertEqual(s.now.category, .limited)
        XCTAssertEqual(s.mode, .init(kind: .preSleep, pausing: false))
    }

    // MARK: Text

    func testShortTiersAndSymbols() {
        XCTAssertEqual(BoostHourStrip.shortTier("UAM_HIGH_BOOST"), "UAM high")
        XCTAssertEqual(BoostHourStrip.shortTier("COB_PRIMARY"), "COB 1")
        XCTAssertEqual(BoostHourStrip.shortTier("PERCENT_SCALE"), "% scale")
        XCTAssertEqual(BoostHourStrip.shortTier("REGULAR_OREF1"), "oref1")
        XCTAssertNil(BoostHourStrip.shortTier("NONE"))
        XCTAssertNil(BoostHourStrip.shortTier(nil))
        XCTAssertEqual(BoostHourStrip.shortTier("SOME_NEW_TIER"), "some new tier")
        XCTAssertEqual(BoostHourStrip.tierSymbol("REGULAR_OREF1"), "gauge.low")
        XCTAssertEqual(BoostHourStrip.tierSymbol("ENHANCED_OREF1"), "gauge.medium")
        XCTAssertEqual(BoostHourStrip.tierSymbol("UAM_BOOST"), "gauge.high")
        XCTAssertEqual(BoostHourStrip.tierSymbol("COB_SECONDARY"), "gauge.high")
        XCTAssertEqual(BoostHourStrip.unitsText(0.7), "0.7 U")
        XCTAssertEqual(BoostHourStrip.unitsText(0.35), "0.35 U")
        XCTAssertEqual(BoostHourStrip.unitsText(1), "1.0 U")
    }

    func testBlockedReasonPrecedence() {
        var r = record()
        XCTAssertNil(record { $0.limits = ["smb interval"] }.blockedReason)
        r.limits = ["smb interval", "max IOB"]
        XCTAssertEqual(r.blockedReason, "max IOB")
        // low suspend stays out: the history's filter and the model log's column are as they were
        r.lowSuspend = true
        XCTAssertEqual(r.blockedReason, "max IOB")
        r.capReached = true
        XCTAssertEqual(r.blockedReason, "60m cap")
        r.gateClosedBy = "night window"
        XCTAssertEqual(r.blockedReason, "gate: night")
        r.nightMode = true
        XCTAssertEqual(r.blockedReason, "night mode")
        r.smbBlocked = "SMB off"
        XCTAssertEqual(r.blockedReason, "SMB off")
        r.smbBlocked = "SMB preferences off"
        XCTAssertEqual(r.blockedReason, "SMB prefs off")
        r.error = "emptyIOB"
        XCTAssertEqual(r.blockedReason, "no decision")
    }

    // MARK: The record

    func testTheRecordKeepsLowSuspendAndWhyNoSmbWasAllowed() throws {
        var f = BoostFixture()
        f.glucose = [62, 66, 70, 74, 78, 82, 86, 90, 94, 98]
        var inputs = f.inputs
        inputs.currentTemp = TempBasal(duration: 120, rate: 0, temp: .absolute, timestamp: f.clock)
        let low = try BoostCycle.run(inputs, settings: .enabledDefaults, state: .initial).decision
        XCTAssertTrue(low.v1LowSuspend)
        let r = BoostDecisionRecord(date: now, mode: .dosing, decision: low, enacted: nil)
        XCTAssertEqual(r.lowSuspend, true)
        XCTAssertEqual(latest(r).now.value, "No SMB")
        let decoded = try JSONDecoder().decode(BoostDecisionRecord.self, from: JSONEncoder().encode(r))
        XCTAssertEqual(decoded.lowSuspend, true)

        let normal = try BoostCycle.run(BoostFixture().inputs, settings: .enabledDefaults, state: .initial).decision
        XCTAssertFalse(normal.v1LowSuspend)
        let quiet = BoostDecisionRecord(date: now, mode: .dosing, decision: normal, enacted: nil)
        XCTAssertNil(quiet.lowSuspend)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(quiet), as: UTF8.self).contains("\"ls\""))

        var off = BoostFixture()
        off.smbWithCOB = false
        off.smbWithTemptarget = false
        off.smbAlways = false
        off.smbAfterCarbs = false
        let d = try BoostCycle.run(off.inputs, settings: BoostSettings(), state: .initial).decision
        XCTAssertEqual(BoostDecisionRecord(date: now, mode: .dosing, decision: d, enacted: nil).smbBlocked, "SMB preferences off")
    }

    func testAnOldEntryStillDecodes() throws {
        let line = #"{"t":1781524800,"m":"d","b":{"u":0.5},"ti":"UAM_BOOST","vs":"CONFIRMED","vx":true,"rs":"x"}"#
        let old = try JSONDecoder().decode(BoostDecisionRecord.self, from: Data(line.utf8))
        XCTAssertNil(old.lowSuspend)
        XCTAssertNil(old.smbBlocked)
        XCTAssertNil(old.capReached)
        XCTAssertNil(old.exercise)
        XCTAssertNil(old.postRescue)
        XCTAssertEqual(strip([old]).now.caption, "meal confirmed")
        XCTAssertNil(strip([old]).mode)
    }

    /// The new flags round-trip under their short keys and are left out when not set.
    func testTheModeFlagsRoundTrip() throws {
        var r = record()
        let quiet = String(decoding: try JSONEncoder().encode(r), as: UTF8.self)
        XCTAssertFalse(quiet.contains("\"ex\""))
        XCTAssertFalse(quiet.contains("\"pr\""))
        r.exercise = true
        r.postRescue = true
        let data = try JSONEncoder().encode(r)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("\"ex\":true"))
        XCTAssertTrue(text.contains("\"pr\":true"))
        let decoded = try JSONDecoder().decode(BoostDecisionRecord.self, from: data)
        XCTAssertEqual(decoded, r)
    }

    // MARK: The pill row's columns

    /// The info panel's width on a 393, a 375 and a 320 pt screen (the screen less 20): fixed columns from the width
    /// and the steps setting alone, now's taking the rest; compact when regular would leave now under 128.
    func testColumns() {
        typealias Columns = BoostHourStripView.Columns
        func sum(_ c: Columns) -> CGFloat { c.now + c.mode + c.total + c.activity }
        let wide = Columns.make(width: 373, steps: true)
        XCTAssertEqual(wide, .init(now: 165, mode: 50, total: 70, activity: 88, narrow: false))
        let middle = Columns.make(width: 355, steps: true)
        XCTAssertEqual(middle, .init(now: 147, mode: 50, total: 70, activity: 88, narrow: false))
        // 320: compact, now's symbol and value smaller
        let narrow = Columns.make(width: 300, steps: true)
        XCTAssertEqual(narrow, .init(now: 120, mode: 40, total: 56, activity: 84, narrow: true))
        XCTAssertEqual(sum(narrow), 300)
        // steps off: now takes the activity's room
        XCTAssertEqual(Columns.make(width: 373, steps: false), .init(now: 253, mode: 50, total: 70, activity: 0, narrow: false))
        XCTAssertEqual(Columns.make(width: 300, steps: false), .init(now: 204, mode: 40, total: 56, activity: 0, narrow: false))
        // narrower than any phone: now gives way
        XCTAssertEqual(Columns.make(width: 150, steps: true).now, 0)
    }
}
