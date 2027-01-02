@testable import BoostIAPS
import SwiftUI
import XCTest

final class BoostChartTimelineTests: XCTestCase {
    private typealias Kind = BoostChartTimeline.Kind
    private let now = BoostFixture.noon

    /// A dosing cycle `secondsAgo` before now with no SMB, tier oref1+, the meal engine idle: it shows `running`.
    private func record(
        _ mode: BoostDecisionRecord.Mode = .dosing,
        secondsAgo: Double,
        edit: (inout BoostDecisionRecord) -> Void = { _ in }
    ) -> BoostDecisionRecord {
        var r = BoostDecisionRecord(
            date: now.addingTimeInterval(-secondsAgo), mode: mode, error: "",
            enacted: mode == .dosing ? nil : .init(units: 0.1, rate: nil, duration: nil)
        )
        r.error = nil
        r.boost = .init(units: 0, rate: nil, duration: nil)
        r.tier = "ENHANCED_OREF1"
        r.v1Units = 0
        r.v6State = "IDLE"
        r.v6Score = 0.31
        edit(&r)
        return r
    }

    private func cycle(_ edit: (inout BoostDecisionRecord) -> Void) -> BoostDecisionRecord {
        record(secondsAgo: 60, edit: edit)
    }

    private func kind(_ edit: (inout BoostDecisionRecord) -> Void) -> Kind? {
        BoostChartTimeline.kind(cycle(edit))
    }

    /// Records given oldest first, `(secondsAgo, kind shown)`, nil a stood-down cycle; the history is newest first.
    private func timeline(_ cycles: [(Double, Kind?)], now: Date? = nil) -> BoostChartTimeline {
        let records = cycles.map { secondsAgo, kind in
            record(kind == nil ? .stoodDown : .dosing, secondsAgo: secondsAgo) { Self.show(kind, in: &$0) }
        }
        return BoostChartTimeline.make(records.reversed(), now: now ?? self.now)
    }

    private static func show(_ kind: Kind?, in r: inout BoostDecisionRecord) {
        switch kind {
        case nil,
             .running: break
        case .failed: r.error = "no glucose"
        case .paused: r.gateClosedBy = "night window"
        case .limited: r.lowSuspend = true
        case .mealTentative: r.v6State = "OBSERVING"
        case .mealConfirmed: r.v6State = "CONFIRMED"
        }
    }

    private func span(_ startAgo: Double, _ endAgo: Double, _ kind: Kind) -> BoostChartTimeline.Span {
        .init(start: now.addingTimeInterval(-startAgo), end: now.addingTimeInterval(-endAgo), kind: kind)
    }

    /// A meal-engine SMB: CONFIRMED and driving the SMB.
    private func mealSMB(_ r: inout BoostDecisionRecord) {
        r.boost = .init(units: 0.8, rate: nil, duration: nil)
        r.v1Units = 0.3
        r.v6State = "CONFIRMED"
        r.v6Drove = true
    }

    /// A tier SMB: V1's own dose, the meal engine idle.
    private func tierSMB(_ r: inout BoostDecisionRecord) {
        r.boost = .init(units: 0.4, rate: nil, duration: nil)
        r.v1Units = 0.4
    }

    // MARK: What a cycle shows

    func testEveryKindAndItsColour() {
        XCTAssertEqual(kind { $0.error = "x" }, .failed)
        for gate in ["night window", "sleep", "lie-in", "high temp target"] {
            XCTAssertEqual(kind { $0.gateClosedBy = gate }, .paused, gate)
        }
        XCTAssertEqual(kind { $0.nightMode = true }, .paused)
        XCTAssertEqual(kind { $0.lowSuspend = true }, .limited)
        XCTAssertEqual(kind { $0.smbBlocked = "SMB preferences off" }, .limited)
        XCTAssertEqual(kind { $0.smbBlocked = "SMB off" }, .limited)
        XCTAssertEqual(kind { $0.capReached = true }, .limited)
        XCTAssertEqual(kind { $0.tier = "CUMULATIVE_SMB_CAP" }, .limited)
        XCTAssertEqual(kind { $0.limits = ["max IOB"] }, .limited)
        XCTAssertEqual(kind { $0.limits = ["max bolus"] }, .limited)
        XCTAssertEqual(kind { $0.v6State = "OBSERVING" }, .mealTentative)
        XCTAssertEqual(kind { $0.v6State = "RECOVERING" }, .mealTentative)
        XCTAssertEqual(kind { $0.v6State = "CONFIRMED" }, .mealConfirmed)
        XCTAssertEqual(kind { $0.v6State = "COMMITTED" }, .mealConfirmed)
        XCTAssertEqual(kind { _ in }, .running)

        XCTAssertEqual(Kind.running.category, .idle)
        XCTAssertEqual(Kind.failed.category, .problem)
        XCTAssertEqual(Kind.paused.category, .paused)
        XCTAssertEqual(Kind.limited.category, .limited)
        XCTAssertEqual(Kind.mealTentative.category, .watching)
        XCTAssertEqual(Kind.mealConfirmed.category, .watching)
        // a thin track while running, half height until confirmed, every other stage the band's full height
        XCTAssertEqual(Kind.running.thickness, 1)
        XCTAssertEqual(Kind.mealTentative.thickness, 1.5)
        XCTAssertEqual(Kind.mealConfirmed.thickness, 3)
        XCTAssertEqual(Kind.paused.thickness, 3)
        XCTAssertEqual(Kind.limited.thickness, 3)
        XCTAssertEqual(Kind.failed.thickness, 3)
        // drawing order: the more important on top, running under every stage
        XCTAssertEqual(Kind.allCases, [.running, .mealTentative, .mealConfirmed, .limited, .paused, .failed])
        XCTAssertEqual(Kind.allCases.filter { !$0.isStage }, [.running])
        for stage in Kind.allCases where stage.isStage {
            XCTAssertLessThan(Kind.running, stage)
            XCTAssertLessThan(Kind.running.thickness, stage.thickness)
        }
    }

    func testPrecedence() {
        XCTAssertEqual(kind { $0.error = "x"
            $0.gateClosedBy = "sleep" }, .failed)
        XCTAssertEqual(kind { $0.gateClosedBy = "sleep"
            $0.capReached = true }, .paused)
        XCTAssertEqual(kind { $0.nightMode = true
            $0.limits = ["max IOB"] }, .paused)
        XCTAssertEqual(kind { $0.gateClosedBy = "sleep"
            $0.v6State = "CONFIRMED" }, .paused)
        XCTAssertEqual(kind { $0.capReached = true
            $0.v6State = "COMMITTED" }, .limited)
        XCTAssertEqual(kind { $0.lowSuspend = true
            $0.v6State = "OBSERVING" }, .limited)
        // the strip's order: no SMB allowed at all names that before a pause
        XCTAssertEqual(kind { $0.lowSuspend = true
            $0.gateClosedBy = "sleep" }, .limited)
        XCTAssertEqual(kind { $0.smbBlocked = "SMB off"
            $0.nightMode = true }, .limited)
        // any stage before running
        XCTAssertEqual(kind { tierSMB(&$0)
            $0.v6State = "OBSERVING" }, .mealTentative)
        XCTAssertEqual(kind { $0.limits = ["smb interval"]
            $0.v6State = "RECOVERING" }, .mealTentative)
    }

    /// Boost ran with no stage of its own: neutral.
    func testRunning() {
        XCTAssertEqual(kind { _ in }, .running)
        XCTAssertEqual(kind { $0.limits = ["smb interval"] }, .running)
        XCTAssertEqual(kind { $0.v6State = nil }, .running)
        XCTAssertEqual(kind { $0.v6State = "" }, .running)
        XCTAssertEqual(kind { $0.profilePercent = 130 }, .running)
        XCTAssertEqual(kind(tierSMB), .running)
    }

    /// Stood down for Auto ISF and log only draw nothing, whatever the cycle held.
    func testNothingShown() {
        XCTAssertNil(BoostChartTimeline.kind(record(.stoodDown, secondsAgo: 60)))
        XCTAssertNil(BoostChartTimeline.kind(record(.logOnly, secondsAgo: 60)))
        XCTAssertNil(BoostChartTimeline.kind(record(.stoodDown, secondsAgo: 60, edit: tierSMB)))
        XCTAssertNil(BoostChartTimeline.kind(record(.stoodDown, secondsAgo: 60) { $0.gateClosedBy = "sleep" }))
        XCTAssertNil(BoostChartTimeline.kind(record(.stoodDown, secondsAgo: 60) { $0.error = "x" }))
        XCTAssertNil(BoostChartTimeline.kind(record(.logOnly, secondsAgo: 60) { $0.capReached = true }))
        XCTAssertNil(BoostChartTimeline.kind(record(.logOnly, secondsAgo: 60) { $0.v6State = "CONFIRMED" }))
    }

    /// A dose a max IOB or max bolus cut is a dose: its meal state, or running.
    func testClippedDoseIsADose() {
        XCTAssertEqual(kind { tierSMB(&$0)
            $0.limits = ["max IOB"] }, .running)
        XCTAssertEqual(kind { tierSMB(&$0)
            $0.limits = ["max bolus"] }, .running)
        XCTAssertEqual(kind { mealSMB(&$0)
            $0.limits = ["max IOB"] }, .mealConfirmed)
        XCTAssertEqual(kind { tierSMB(&$0)
            $0.v6State = "RECOVERING"
            $0.limits = ["max bolus"] }, .mealTentative)
    }

    /// The ribbon reads the strip's category, so a cycle is red, indigo or yellow on both or on neither.
    func testAgreesWithTheStrip() {
        let edits: [(inout BoostDecisionRecord) -> Void] = [
            { _ in }, { $0.error = "x" }, { $0.gateClosedBy = "sleep" }, { $0.nightMode = true },
            { $0.gateClosedBy = "high temp target" }, { $0.lowSuspend = true }, { $0.smbBlocked = "SMB off" },
            { $0.capReached = true }, { $0.limits = ["max IOB"] }, { $0.v6State = "OBSERVING" },
            { $0.v6State = "COMMITTED" }, { self.mealSMB(&$0) }, { self.tierSMB(&$0) },
            { self.tierSMB(&$0)
                $0.limits = ["max bolus"] }, { $0.lowSuspend = true
                $0.gateClosedBy = "lie-in" },
            { $0.capReached = true
                $0.nightMode = true }
        ]
        for (i, edit) in edits.enumerated() {
            let r = cycle(edit)
            let category = BoostHourStrip.nowPart(r).category
            let kind = BoostChartTimeline.kind(r)
            switch category {
            case .limited,
                 .paused,
                 .problem: XCTAssertEqual(kind?.category, category, "\(i)")
            case .acting,
                 .watching: XCTAssertEqual(kind, BoostChartTimeline.mealKind(r.v6State) ?? .running, "\(i)")
            case .idle: XCTAssertEqual(kind, .running, "\(i)")
            }
        }
    }

    // MARK: Spans

    func testSameKindNeighboursMerge() {
        let t = timeline([(1200, .paused), (900, .paused), (600, .paused), (300, .limited), (0, nil)])
        XCTAssertEqual(t.spans, [span(1200, 300, .paused), span(300, 0, .limited)])
        let u = timeline([(1200, .running), (900, .running), (600, .running), (300, .paused), (0, .running)])
        XCTAssertEqual(u.spans, [span(1200, 300, .running), span(300, 0, .paused), span(0, -450, .running)])
    }

    func testRunningBetweenSplits() {
        let t = timeline([(900, .limited), (600, .running), (300, .limited), (0, nil)])
        XCTAssertEqual(t.spans, [span(900, 600, .limited), span(600, 300, .running), span(300, 0, .limited)])
    }

    /// A stood-down cycle ends the span before it and draws nothing; so does a log-only one.
    func testStoodDownAndLogOnlyLeaveAHole() {
        let t = timeline([(1200, .running), (900, .running), (600, nil), (300, .running)])
        XCTAssertEqual(t.spans, [span(1200, 600, .running), span(300, -150, .running)])
        let records = [
            record(secondsAgo: 300), record(.logOnly, secondsAgo: 600), record(secondsAgo: 900)
        ]
        XCTAssertEqual(
            BoostChartTimeline.make(records, now: now).spans,
            [span(900, 600, .running), span(300, -150, .running)]
        )
    }

    func testFaintThenSolid() {
        let t = timeline([
            (1500, .mealTentative), (1200, .mealTentative), (900, .mealConfirmed), (600, .mealConfirmed),
            (300, .mealTentative), (0, .running)
        ])
        XCTAssertEqual(
            t.spans,
            [
                span(1500, 900, .mealTentative), span(900, 300, .mealConfirmed), span(300, 0, .mealTentative),
                span(0, -450, .running)
            ]
        )
    }

    /// A late next cycle: the span stops at 1.5 typical intervals, the gap shows nothing and is not bridged.
    func testGapIsNotBridged() {
        let t = timeline([(3000, .paused), (2700, .paused), (2400, .paused), (1200, .paused), (900, .paused), (600, nil)])
        XCTAssertEqual(t.spans, [span(3000, 2400 - 450, .paused), span(1200, 600, .paused)])
        let u = timeline([(3000, .running), (2700, .running), (2400, .running), (1200, .running), (900, .running)])
        XCTAssertEqual(u.spans, [span(3000, 2400 - 450, .running), span(1200, 900 - 450, .running)])
    }

    func testTheLatestSpanRunsOneCap() {
        let t = timeline([(900, nil), (600, nil), (300, .limited)])
        XCTAssertEqual(t.spans, [span(300, 300 - 450, .limited)])
        let u = timeline([(900, .running), (600, .running), (300, .running)])
        XCTAssertEqual(u.spans, [span(900, 300 - 450, .running)])
    }

    func testOneMinuteLoops() {
        var cycles: [(Double, Kind?)] = (0 ..< 10).map { (Double(900 - $0 * 60), .mealConfirmed) }
        // one missed cycle: a 2-minute gap is longer than 1.5 minutes
        cycles.append((240, .mealConfirmed))
        cycles.append((180, .running))
        let t = timeline(cycles)
        XCTAssertEqual(BoostChartTimeline.spanCap(t.cycleTimes), 90)
        XCTAssertEqual(
            t.spans,
            [span(900, 360 - 90, .mealConfirmed), span(240, 180, .mealConfirmed), span(180, 90, .running)]
        )
    }

    func testCadence() {
        XCTAssertEqual(BoostChartTimeline.spanCap([]), 450)
        XCTAssertEqual(BoostChartTimeline.spanCap([100]), 450)
        XCTAssertEqual(BoostChartTimeline.spanCap([0, 300, 600, 905, 1200]), 450)
        XCTAssertEqual(BoostChartTimeline.spanCap([0, 60, 120, 181, 240, 540]), 90)
        // a sparse history does not stretch spans beyond 5-minute loops', nor a jittery one below 1-minute loops'
        XCTAssertEqual(BoostChartTimeline.spanCap([0, 900, 1800]), 450)
        XCTAssertEqual(BoostChartTimeline.spanCap([0, 20, 40, 60]), 90)
    }

    func testWindowEdges() {
        let day = BoostChartTimeline.window
        // the newest before the window reaches into it, clipped at its start; older ones are left out
        let t = timeline([(day + 900, .paused), (day + 120, .paused), (day - 180, .limited), (day - 480, .running)])
        XCTAssertEqual(
            t.spans,
            [span(day, day - 180, .paused), span(day - 180, day - 480, .limited), span(day - 480, day - 930, .running)]
        )
        XCTAssertEqual(t.cycleTimes.count, 3)
        // one before the window that ends before it shows nothing
        let u = timeline([(day + 900, .paused), (day + 600, .running), (day - 180, .limited)])
        XCTAssertEqual(u.spans, [span(day - 180, day - 180 - 450, .limited)])
    }

    func testFutureRecordsIgnored() {
        // 30 seconds ahead counts as now (the caller's clock may lag); 2 minutes ahead is left out
        let t = timeline([(630, .limited), (330, .paused), (-30, .failed), (-120, .failed)])
        XCTAssertEqual(t.spans, [span(630, 330, .limited), span(330, -30, .paused), span(-30, -30 - 450, .failed)])
        XCTAssertFalse(t.cycleTimes.contains(Int(now.timeIntervalSince1970) + 120))
    }

    func testEmpty() {
        XCTAssertEqual(BoostChartTimeline.make([], now: now), BoostChartTimeline())
        XCTAssertEqual(timeline([(600, nil), (300, nil)]).spans, [])
        let quiet = [record(.stoodDown, secondsAgo: 300) { $0.gateClosedBy = "sleep" }, record(.logOnly, secondsAgo: 600)]
        XCTAssertEqual(BoostChartTimeline.make(quiet, now: now).spans, [])
    }

    // MARK: Boost off

    func testNothingUnlessBoostIsEnabled() {
        var home = BoostHomeState()
        home.update(history: [cycle { $0.gateClosedBy = "sleep" }], now: now)
        XCTAssertNil(home.chartTimeline)
        XCTAssertEqual(home.timeline.spans.count, 1)
        home.enabled = true
        XCTAssertEqual(home.chartTimeline, home.timeline)
        home.update(history: [], now: now)
        XCTAssertEqual(home.chartTimeline, BoostChartTimeline())
    }

    // MARK: Bars

    /// 1 pt a minute, x = 0 an hour ago.
    private func x(_ date: Date) -> CGFloat { CGFloat(date.timeIntervalSince(now) + 3600) / 60 }

    func testBarsClipAndWiden() {
        let t = timeline([(3700, .paused), (3400, .paused), (3100, .limited), (3090, .failed), (3080, nil), (60, .limited)])
        let bars = t.bars(from: now.addingTimeInterval(-3600), to: now, x: x)
        XCTAssertEqual(bars.map(\.kind), [.paused, .limited, .failed, .limited])
        // clipped at the start
        XCTAssertEqual(bars[0].x0, 0)
        XCTAssertEqual(bars[0].x1, 500 / 60.0, accuracy: 0.001)
        // a 10-second cycle is 2 pt wide
        XCTAssertEqual(bars[1].x0, 500 / 60.0, accuracy: 0.001)
        XCTAssertEqual(bars[1].x1 - bars[1].x0, 2, accuracy: 0.001)
        XCTAssertEqual(bars[2].x0, 510 / 60.0, accuracy: 0.001)
        XCTAssertEqual(bars[2].x1 - bars[2].x0, 2, accuracy: 0.001)
        // the latest stops at now, widened backwards
        XCTAssertEqual(bars[3].x0, 58, accuracy: 0.001)
        XCTAssertEqual(bars[3].x1, 60, accuracy: 0.001)
    }

    func testANarrowBarAtNowStaysBeforeIt() {
        let t = timeline([(600, nil), (5, .failed)])
        let bars = t.bars(from: now.addingTimeInterval(-3600), to: now, x: x)
        XCTAssertEqual(bars.count, 1)
        XCTAssertEqual(bars[0].x1, 60, accuracy: 0.001)
        XCTAssertEqual(bars[0].x1 - bars[0].x0, 2, accuracy: 0.001)
    }

    func testSameKindBarsThatTouchMerge() {
        // at 1 pt a minute a 30-second gap closes when the bars widen to 2 pt
        let t = timeline([(1200, .paused), (1170, nil), (1140, .paused), (1110, nil), (600, nil)])
        let bars = t.bars(from: now.addingTimeInterval(-3600), to: now, x: x)
        XCTAssertEqual(bars.count, 1)
        XCTAssertEqual(bars[0].x0, x(now.addingTimeInterval(-1200)), accuracy: 0.001)
        XCTAssertEqual(bars[0].x1, x(now.addingTimeInterval(-1140)) + 2, accuracy: 0.001)
    }

    private func bar(_ x0: CGFloat, _ x1: CGFloat, _ kind: Kind) -> BoostChartTimeline.Bar {
        .init(x0: x0, x1: x1, kind: kind)
    }

    private func assertBars(
        _ bars: [BoostChartTimeline.Bar],
        _ expected: [BoostChartTimeline.Bar],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(bars.map(\.kind), expected.map(\.kind), file: file, line: line)
        for (b, e) in zip(bars, expected) {
            XCTAssertEqual(b.x0, e.x0, accuracy: 0.001, file: file, line: line)
            XCTAssertEqual(b.x1, e.x1, accuracy: 0.001, file: file, line: line)
        }
    }

    /// A running bar keeps its own width, however narrow.
    func testRunningIsNeverWidened() {
        let t = timeline([(1200, .running), (1190, nil), (600, nil)])
        assertBars(t.bars(from: now.addingTimeInterval(-3600), to: now, x: x), [bar(40, 40 + 10 / 60.0, .running)])
    }

    /// A stage widened to 2 pt keeps its colour: the running bar after it starts where it ends.
    func testRunningLeavesOutAWidenedStage() {
        let t = timeline([(1500, .running), (1200, .running), (1195, .failed), (1190, .running), (900, .running), (600, nil)])
        assertBars(
            t.bars(from: now.addingTimeInterval(-3600), to: now, x: x),
            [bar(35, 2405 / 60.0, .running), bar(2405 / 60.0, 2405 / 60.0 + 2, .failed), bar(2405 / 60.0 + 2, 50, .running)]
        )
    }

    func testRunningLeavesOutAStageWidenedBackAtNow() {
        let t = timeline([(300, .running), (5, .failed)])
        assertBars(
            t.bars(from: now.addingTimeInterval(-3600), to: now, x: x),
            [bar(55, 58, .running), bar(58, 60, .failed)]
        )
    }

    /// Two stage bars that merge after widening swallow the running cycle between them.
    func testRunningCoveredByMergedStages() {
        let t = timeline([(1200, .paused), (1170, .running), (1140, .paused), (1110, nil)])
        assertBars(t.bars(from: now.addingTimeInterval(-3600), to: now, x: x), [bar(40, 43, .paused)])
    }

    /// Running bars are clipped to the window like the stages, and a gap stays empty.
    func testRunningAcrossTheWindowAndAGap() {
        let t = timeline([(3900, .running), (3600, .running), (3300, .running), (1800, .running), (1500, .mealTentative)])
        assertBars(
            t.bars(from: now.addingTimeInterval(-3600), to: now, x: x),
            [bar(0, 12.5, .running), bar(30, 35, .running), bar(35, 42.5, .mealTentative)]
        )
    }

    /// Stood-down, log-only and missing cycles draw nothing.
    func testNothingDrawnWithoutARunningCycle() {
        let records = [record(.logOnly, secondsAgo: 300), record(.stoodDown, secondsAgo: 600)]
        XCTAssertEqual(BoostChartTimeline.make(records, now: now).bars(from: now.addingTimeInterval(-3600), to: now, x: x), [])
    }

    func testRibbonPathsDrawRunningFirst() {
        let bars = [bar(0, 10, .failed), bar(10, 20, .running), bar(20, 30, .mealTentative)]
        XCTAssertEqual(
            BoostChartTimeline.ribbonPaths(bars, top: 0).map(\.kind),
            [.running, .mealTentative, .failed]
        )
    }

    /// At the bottom: a row of its own above the hour labels, nothing moved at the top.
    func testTheBand() {
        XCTAssertEqual(BoostChartTimeline.placement, .bottom)
        XCTAssertEqual(BoostChartTimeline.bandHeight, 3)
        XCTAssertEqual(BoostChartTimeline.topInset, 0)
        XCTAssertEqual(BoostChartTimeline.bottomReserve, 9)
        // the top placement's inset, were it chosen
        XCTAssertEqual(BoostChartTimeline.topMargin + BoostChartTimeline.bandHeight + BoostChartTimeline.topGap, 11)
        // a 400 pt chart with a 20 pt label row: the band 2 pt above the row, 4 pt under what is above it
        let top = BoostChartTimeline.bandTop(chartHeight: 400, labelRow: 20)
        XCTAssertEqual(top, 375)
        XCTAssertEqual(400 - 20 - BoostChartTimeline.bottomReserve, top - 4)
        // each kind centred in the band at its thickness
        let paths = BoostChartTimeline.ribbonPaths(
            [bar(3, 9, .paused), bar(9, 20, .running), bar(20, 30, .mealTentative)], top: top
        )
        let rects = Dictionary(uniqueKeysWithValues: paths.map { ($0.kind, $0.path.boundingRect) })
        XCTAssertEqual(rects[.paused], CGRect(x: 3, y: 375, width: 6, height: 3))
        XCTAssertEqual(rects[.running], CGRect(x: 9, y: 376, width: 11, height: 1))
        XCTAssertEqual(rects[.mealTentative], CGRect(x: 20, y: 375.75, width: 10, height: 1.5))
    }

    // MARK: The limited kind's dashes

    func testOnlyLimitedIsDashed() {
        for kind in Kind.allCases {
            XCTAssertEqual(kind.dash, kind == .limited ? BoostChartTimeline.Dash(on: 6, off: 3) : nil, "\(kind)")
        }
        assertBars(BoostChartTimeline.segments(bar(1, 30, .paused)), [bar(1, 30, .paused)])
        // a solid kind keeps its fractional edges
        assertBars(BoostChartTimeline.segments(bar(1.3, 30.6, .paused)), [bar(1.3, 30.6, .paused)])
    }

    /// Fixed 6 pt dashes and 3 pt gaps from the bar's start; a remainder of 2 pt or more is a shorter last dash.
    func testDashesHaveFixedWidths() {
        assertBars(
            BoostChartTimeline.segments(bar(10, 37, .limited)),
            [bar(10, 16, .limited), bar(19, 25, .limited), bar(28, 34, .limited)]
        )
        // ends inside a dash: the last one cut to the end
        assertBars(
            BoostChartTimeline.segments(bar(10, 32, .limited)),
            [bar(10, 16, .limited), bar(19, 25, .limited), bar(28, 32, .limited)]
        )
        // a whole number of periods ending on a dash
        assertBars(BoostChartTimeline.segments(bar(0, 15, .limited)), [bar(0, 6, .limited), bar(9, 15, .limited)])
        let wide = BoostChartTimeline.segments(bar(0, 200, .limited))
        for (a, b) in zip(wide, wide.dropFirst()) {
            XCTAssertEqual(a.x1 - a.x0, 6)
            XCTAssertEqual(b.x0 - a.x1, 3)
        }
    }

    /// A trailing remainder under 2 pt is left out; 2 pt is drawn.
    func testTheRemainderRule() {
        // 19 pt: 0–6, 9–15, then 18–19 (1 pt) left out
        assertBars(BoostChartTimeline.segments(bar(0, 19, .limited)), [bar(0, 6, .limited), bar(9, 15, .limited)])
        // 20 pt: the 2 pt remainder drawn
        assertBars(
            BoostChartTimeline.segments(bar(0, 20, .limited)),
            [bar(0, 6, .limited), bar(9, 15, .limited), bar(18, 20, .limited)]
        )
        // ending in a gap: nothing after the last whole dash
        assertBars(BoostChartTimeline.segments(bar(0, 8, .limited)), [bar(0, 6, .limited)])
    }

    /// Every dash edge is on a whole point, the pattern anchored at the bar's rounded start.
    func testDashEdgesAreIntegral() {
        let dashes = BoostChartTimeline.segments(bar(10.4, 47.7, .limited))
        assertBars(
            dashes,
            [bar(10, 16, .limited), bar(19, 25, .limited), bar(28, 34, .limited), bar(37, 43, .limited), bar(46, 48, .limited)]
        )
        for d in BoostChartTimeline.segments(bar(3.37, 151.81, .limited)) {
            XCTAssertEqual(d.x0, d.x0.rounded())
            XCTAssertEqual(d.x1, d.x1.rounded())
        }
    }

    /// A bar narrower than one dash is one dash on whole points, at least `minimumBarWidth`.
    func testANarrowLimitIsOneDash() {
        let w = BoostChartTimeline.minimumBarWidth
        assertBars(BoostChartTimeline.segments(bar(7, 7 + w, .limited)), [bar(7, 7 + w, .limited)])
        assertBars(BoostChartTimeline.segments(bar(7, 11, .limited)), [bar(7, 11, .limited)])
        assertBars(BoostChartTimeline.segments(bar(7, 13, .limited)), [bar(7, 13, .limited)])
        // fractional and narrower than the minimum: snapped, then widened
        assertBars(BoostChartTimeline.segments(bar(7.3, 7.9, .limited)), [bar(7, 9, .limited)])
        assertBars(BoostChartTimeline.segments(bar(7.6, 11.2, .limited)), [bar(8, 11, .limited)])
        // a 5-minute cycle on a 320 pt chart showing 24 h
        let t = timeline([(900, .running), (600, .limited), (300, .running), (0, nil)])
        let bars = t
            .bars(from: now.addingTimeInterval(-24 * 3600), to: now) {
                CGFloat($0.timeIntervalSince(self.now) + 24 * 3600) * 320 / (24 * 3600) }
        let limited = bars.filter { $0.kind == .limited }
        XCTAssertEqual(limited.count, 1)
        XCTAssertEqual(limited[0].x1 - limited[0].x0, w, accuracy: 0.001)
        let dashes = BoostChartTimeline.segments(limited[0])
        XCTAssertEqual(dashes.count, 1)
        XCTAssertEqual(dashes[0].x0, dashes[0].x0.rounded())
        XCTAssertEqual(dashes[0].x1 - dashes[0].x0, w)
    }

    func testLimitedRibbonIsDashedAcrossTheBar() {
        let paths = BoostChartTimeline.ribbonPaths([bar(0, 10, .mealConfirmed), bar(10, 32, .limited)], top: 0)
        let limited = paths.first { $0.kind == .limited }?.path
        XCTAssertEqual(limited?.boundingRect, CGRect(x: 10, y: 0, width: 22, height: 3))
        var rects = 0
        limited?.forEach { if case .closeSubpath = $0 { rects += 1 } }
        XCTAssertEqual(rects, 3)
    }

    /// The band's top is snapped to a whole point: the limited dashes are integral rects, 3 pt tall.
    func testTheBandIsOnWholePoints() {
        let paths = BoostChartTimeline.ribbonPaths([bar(10.4, 30.2, .limited), bar(40, 50, .paused)], top: 374.6)
        for (_, path) in paths {
            let rect = path.boundingRect
            XCTAssertEqual(rect.minY, 375)
            XCTAssertEqual(rect.height, 3)
        }
        var edges: [CGRect] = []
        paths.first { $0.kind == .limited }?.path.forEach { element in
            if case let .move(to: p) = element { edges.append(CGRect(origin: p, size: .zero)) }
        }
        XCTAssertFalse(edges.isEmpty)
        for e in edges {
            XCTAssertEqual(e.minX, e.minX.rounded())
            XCTAssertEqual(e.minY, e.minY.rounded())
        }
    }

    // MARK: Meal-engine SMBs

    private func smbTimeline(_ cycles: [(Double, (inout BoostDecisionRecord) -> Void)]) -> BoostChartTimeline {
        BoostChartTimeline.make(cycles.map { record(secondsAgo: $0.0, edit: $0.1) }.reversed(), now: now)
    }

    private func at(_ secondsAgo: Double) -> Date { now.addingTimeInterval(-secondsAgo) }

    func testTheMatchWindow() {
        let t = smbTimeline([(900, { _ in }), (600, mealSMB)])
        XCTAssertTrue(t.isMealEngineSMB(at: at(600), automatic: true))
        XCTAssertTrue(t.isMealEngineSMB(at: at(600 - 4.5), automatic: true))
        XCTAssertTrue(t.isMealEngineSMB(at: at(600 - 180), automatic: true))
        XCTAssertFalse(t.isMealEngineSMB(at: at(600 - 181), automatic: true))
        // the cycle is dated at its start, so its SMB is never before it
        XCTAssertFalse(t.isMealEngineSMB(at: at(601), automatic: true))
    }

    func testTierSMBsAndNonDosingCyclesAreNotMarked() {
        let t = smbTimeline([(900, tierSMB), (600, mealSMB), (300, tierSMB)])
        XCTAssertFalse(t.isMealEngineSMB(at: at(895), automatic: true))
        XCTAssertTrue(t.isMealEngineSMB(at: at(595), automatic: true))
        XCTAssertFalse(t.isMealEngineSMB(at: at(295), automatic: true))
        // a meal-engine SMB computed only (stood down) is not Boost's
        let u = BoostChartTimeline.make([record(.stoodDown, secondsAgo: 600, edit: mealSMB)], now: now)
        XCTAssertFalse(u.isMealEngineSMB(at: at(595), automatic: true))
    }

    /// iAPS's SMB in a stood-down cycle after a meal-engine one belongs to the newer cycle.
    func testTheNewestCycleDecides() {
        let records = [record(secondsAgo: 120, edit: mealSMB), record(.stoodDown, secondsAgo: 60, edit: tierSMB)]
        let t = BoostChartTimeline.make(records.reversed(), now: now)
        XCTAssertTrue(t.isMealEngineSMB(at: at(115), automatic: true))
        XCTAssertFalse(t.isMealEngineSMB(at: at(55), automatic: true))
    }

    func testManualBolusesNeverMarked() {
        let t = smbTimeline([(600, mealSMB), (300, { _ in })])
        XCTAssertFalse(t.isMealEngineSMB(at: at(595), automatic: false))
        // between two cycles, inside the window of the meal-engine one
        XCTAssertFalse(t.isMealEngineSMB(at: at(500), automatic: false))
        XCTAssertTrue(t.isMealEngineSMB(at: at(500), automatic: true))
    }

    /// The pump dates the SMB when it is sent and keeps that date when it finalizes the delivered amount; only the
    /// date is matched, so an amount that changes, or differs from Boost's, keeps the mark.
    func testMatchedByTimeOnly() {
        let t = smbTimeline([(600, mealSMB), (300, mealSMB)])
        XCTAssertTrue(t.isMealEngineSMB(at: at(597), automatic: true))
        XCTAssertTrue(t.isMealEngineSMB(at: at(297), automatic: true))
        XCTAssertEqual(t.mealSMBTimes.count, 2)
    }

    func testTwoSMBsCloseTogether() {
        // 1-minute loops: a meal-engine SMB, then a tier one a minute later, then a meal-engine one again
        let t = smbTimeline([(180, mealSMB), (120, tierSMB), (60, mealSMB)])
        XCTAssertTrue(t.isMealEngineSMB(at: at(176), automatic: true))
        XCTAssertFalse(t.isMealEngineSMB(at: at(116), automatic: true))
        XCTAssertTrue(t.isMealEngineSMB(at: at(50), automatic: true))
    }

    func testNoHistoryNoMark() {
        XCTAssertFalse(BoostChartTimeline().isMealEngineSMB(at: now, automatic: true))
        let t = smbTimeline([(60, mealSMB)])
        XCTAssertFalse(t.isMealEngineSMB(at: at(3600), automatic: true))
    }
}
