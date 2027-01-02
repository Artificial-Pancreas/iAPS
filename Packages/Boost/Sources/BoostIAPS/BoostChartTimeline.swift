import CoreGraphics
import Foundation

/// Boost on the Home chart's 24 hours: a band (`placement`) of why it held back or what the meal engine saw, cycle by
/// cycle, neutral while it ran with nothing to show, and which SMBs the meal engine gave. Built from the decision
/// history when it changes; the chart only maps it to points (`bars`).
public struct BoostChartTimeline: Equatable, Sendable {
    /// In drawing order, the later on top. Read from the strip's category (`BoostHourStrip.nowPart`), so the two
    /// cannot drift: a failure, a pause, a limit; a dose or the meal engine watching show the meal state, thin
    /// until confirmed; anything else Boost ran is neutral.
    public enum Kind: Int, CaseIterable, Comparable, Sendable {
        /// A cycle that ran with no stage of its own: idle, a dose by a tier, a dose a max IOB or max bolus cut.
        case running
        /// OBSERVING, RECOVERING
        case mealTentative
        /// CONFIRMED, COMMITTED
        case mealConfirmed
        case limited
        case paused
        case failed

        public static func < (lhs: Kind, rhs: Kind) -> Bool { lhs.rawValue < rhs.rawValue }

        /// Every kind but `running`: kept at least `minimumBarWidth` wide, never covered by a running bar.
        public var isStage: Bool { self != .running }

        /// The strip's colour category.
        public var category: BoostHourStrip.Category {
            switch self {
            case .running: return .idle
            case .mealConfirmed,
                 .mealTentative: return .watching
            case .limited: return .limited
            case .paused: return .paused
            case .failed: return .problem
            }
        }

        /// The band's thickness, centred in `bandHeight`: running a thin track, a meal not yet confirmed half
        /// height, every other stage the band's full height. Solid colours: thickness, not opacity, tells them apart.
        public var thickness: CGFloat {
            switch self {
            case .running: return 1
            case .mealTentative: return 1.5
            case .failed,
                 .limited,
                 .mealConfirmed,
                 .paused: return BoostChartTimeline.bandHeight
            }
        }

        /// Drawn in dashes (`segments`), nil solid: a limit, so it stays apart from a meal next to it.
        public var dash: Dash? {
            self == .limited ? Dash(on: 6, off: 3) : nil
        }
    }

    /// A dashed kind's pattern in points, the dash before the gap.
    public struct Dash: Equatable, Sendable {
        public var on: CGFloat
        public var off: CGFloat
    }

    /// Where the band sits: along the top, the basal area under it, or in a row of its own at the bottom, above
    /// the hour labels and under the glucose area and any sub-chart.
    public enum BandPlacement: Sendable {
        case top
        case bottom
    }

    public struct Span: Equatable, Sendable {
        public var start: Date
        /// The next cycle, or `start` plus the cap when that is late: a gap shows nothing.
        public var end: Date
        public var kind: Kind

        public init(start: Date, end: Date, kind: Kind) {
            self.start = start
            self.end = end
            self.kind = kind
        }
    }

    /// A span in the chart's points.
    public struct Bar: Equatable, Sendable {
        public var x0: CGFloat
        public var x1: CGFloat
        public var kind: Kind
    }

    /// The chart's width in time.
    public static let window: TimeInterval = 24 * 3600
    /// An SMB is the newest cycle's at or before it, at most this much older. The cycle's time is its clock at the
    /// start, before the profiles, the algorithm and the temp basal; the bolus is dated when it is sent, after them.
    public static let smbMatchWindow: TimeInterval = 3 * 60
    /// A stage bar's narrowest; a running bar is never widened.
    public static let minimumBarWidth: CGFloat = 2
    public static let placement = BandPlacement.bottom
    public static let bandHeight: CGFloat = 3
    /// `.top`: from the chart's top edge to the band, and from the band to the basal area.
    static let topMargin: CGFloat = 5
    static let topGap: CGFloat = 3
    /// `.bottom`: above the band, and between it and the hour labels' row.
    static let bottomMarginAbove: CGFloat = 4
    static let bottomMarginBelow: CGFloat = 2

    /// How far the basal area moves down for the band; 0 at the bottom.
    public static var topInset: CGFloat {
        switch placement {
        case .top: return topMargin + bandHeight + topGap
        case .bottom: return 0
        }
    }

    /// The row reserved above the hour labels, which the glucose area and the sub-chart move up by; 0 at the top.
    public static var bottomReserve: CGFloat {
        switch placement {
        case .top: return 0
        case .bottom: return bottomMarginAbove + bandHeight + bottomMarginBelow
        }
    }

    /// The band's top in a chart `chartHeight` tall whose bottom `labelRow` points hold the hour labels.
    public static func bandTop(chartHeight: CGFloat, labelRow: CGFloat) -> CGFloat {
        switch placement {
        case .top: return topMargin
        case .bottom: return chartHeight - labelRow - bottomMarginBelow - bandHeight
        }
    }

    /// The typical cycle interval is taken within these bounds (1- and 5-minute loops).
    static let cadenceRange: ClosedRange<TimeInterval> = 60 ... 300
    /// A span runs at most this many typical intervals when the next cycle is late.
    static let capFactor = 1.5

    /// Oldest first; contiguous spans of one kind merged.
    public private(set) var spans: [Span] = []
    /// Epoch seconds, oldest first: every cycle kept, and those whose SMB the meal engine gave.
    private(set) var cycleTimes: [Int] = []
    private(set) var mealSMBTimes: [Int] = []

    public init() {}

    // MARK: Building

    /// From the decision history, newest first: the cycles of `window` before `now` and the newest one before it.
    /// Decisions more than `BoostHourStrip.futureTolerance` ahead of `now` are left out.
    public static func make(
        _ newestFirst: [BoostDecisionRecord],
        now: Date,
        window: TimeInterval = window
    ) -> BoostChartTimeline {
        let latest = now.timeIntervalSince1970 + BoostHourStrip.futureTolerance
        let start = now.timeIntervalSince1970 - window
        var kept: [BoostDecisionRecord] = []
        for r in newestFirst where TimeInterval(r.time) <= latest {
            kept.append(r)
            if TimeInterval(r.time) < start { break }
        }
        let ascending = kept.sorted { $0.time < $1.time }

        var timeline = BoostChartTimeline()
        timeline.cycleTimes = ascending.map(\.time)
        timeline.mealSMBTimes = ascending.filter(\.mealEngineGaveSMB).map(\.time)

        let cap = spanCap(timeline.cycleTimes)
        let windowStart = Date(timeIntervalSince1970: start)
        for (i, r) in ascending.enumerated() {
            guard let kind = kind(r) else { continue }
            let next = i + 1 < ascending.count ? TimeInterval(ascending[i + 1].time) : .infinity
            let end = Date(timeIntervalSince1970: min(next, TimeInterval(r.time) + cap))
            let begin = max(r.date, windowStart)
            guard end > begin else { continue }
            if let last = timeline.spans.last, last.kind == kind, last.end >= begin {
                timeline.spans[timeline.spans.count - 1].end = max(last.end, end)
            } else {
                timeline.spans.append(Span(start: begin, end: end, kind: kind))
            }
        }
        return timeline
    }

    /// What a cycle shows; nil for nothing: Boost not dosing (stood down for Auto ISF, log only). Idle and a dose
    /// with the meal engine idle are `running`; a dose a limit cut is a dose, as on the strip.
    public static func kind(_ r: BoostDecisionRecord) -> Kind? {
        guard r.mode == .dosing else { return nil }
        switch BoostHourStrip.nowPart(r).category {
        case .problem: return .failed
        case .paused: return .paused
        case .limited: return .limited
        case .acting,
             .watching: return mealKind(r.v6State) ?? .running
        case .idle: return .running
        }
    }

    static func mealKind(_ state: String?) -> Kind? {
        switch state {
        case "",
             "IDLE",
             nil: return nil
        case "COMMITTED",
             "CONFIRMED": return .mealConfirmed
        default: return .mealTentative
        }
    }

    /// The longest a span runs without a next cycle: `capFactor` typical (median) intervals.
    static func spanCap(_ ascendingTimes: [Int]) -> TimeInterval {
        let gaps = zip(ascendingTimes, ascendingTimes.dropFirst()).map { $1 - $0 }.filter { $0 > 0 }.sorted()
        let median = gaps.isEmpty ? cadenceRange.upperBound : TimeInterval(gaps[gaps.count / 2])
        return capFactor * min(max(median, cadenceRange.lowerBound), cadenceRange.upperBound)
    }

    // MARK: The chart

    /// The spans between `start` and `end` (now) in points, ordered by `x0`: no stage bar narrower than
    /// `minimumWidth`, and stage neighbours of one kind that then touch merged; running bars keep their width and
    /// leave out what a stage bar covers.
    public func bars(
        from start: Date,
        to end: Date,
        minimumWidth: CGFloat = minimumBarWidth,
        x: (Date) -> CGFloat
    ) -> [Bar] {
        let endX = x(end)
        let visible = spans.filter { $0.end > start && $0.start < end }
        var stages: [Bar] = []
        for span in visible where span.kind.isStage {
            var x0 = x(max(span.start, start))
            var x1 = x(min(span.end, end))
            if x1 - x0 < minimumWidth {
                x1 = x0 + minimumWidth
                if x1 > endX {
                    x1 = max(endX, x0)
                    x0 = x1 - minimumWidth
                }
            }
            if let last = stages.last, last.kind == span.kind, x0 <= last.x1 {
                stages[stages.count - 1].x1 = max(last.x1, x1)
            } else {
                stages.append(Bar(x0: x0, x1: x1, kind: span.kind))
            }
        }
        stages.sort { $0.x0 < $1.x0 }

        var running: [Bar] = []
        func addRunning(_ x0: CGFloat, _ x1: CGFloat) {
            if let last = running.last, x0 <= last.x1 {
                running[running.count - 1].x1 = max(last.x1, x1)
            } else {
                running.append(Bar(x0: x0, x1: x1, kind: .running))
            }
        }
        // the first stage bar that may still reach a later running span (spans are oldest first)
        var first = 0
        for span in visible where !span.kind.isStage {
            let x0 = x(max(span.start, start))
            let x1 = x(min(span.end, end))
            while first < stages.count, stages[first].x1 <= x0 { first += 1 }
            var from = x0
            for stage in stages[first...] {
                if stage.x0 >= x1 { break }
                if stage.x0 > from { addRunning(from, stage.x0) }
                from = max(from, stage.x1)
            }
            if from < x1 { addRunning(from, x1) }
        }
        return (stages + running).sorted { $0.x0 < $1.x0 || ($0.x0 == $1.x0 && $0.kind > $1.kind) }
    }

    /// A dashed bar's last dash, cut short by the bar's end, is left out when narrower than this.
    public static let minimumDashRemainder: CGFloat = 2

    /// What a bar draws: itself, or a dashed kind's dashes on whole points, so none is anti-aliased into its
    /// neighbours. The pattern starts at `x0` with fixed widths; the last dash ends at `x1` when cut short by it, and
    /// is left out under `minimumDashRemainder`. A bar narrower than one dash is one dash, at least `minimumBarWidth`.
    public static func segments(_ bar: Bar) -> [Bar] {
        guard let dash = bar.kind.dash, bar.x1 > bar.x0 else { return [bar] }
        let start = bar.x0.rounded()
        let end = bar.x1.rounded()
        guard end - start > dash.on else {
            return [Bar(x0: start, x1: max(end, start + minimumBarWidth.rounded(.up)), kind: bar.kind)]
        }
        var dashes: [Bar] = []
        var x0 = start
        while x0 < end {
            let x1 = min(x0 + dash.on, end)
            if x1 - x0 >= minimumDashRemainder { dashes.append(Bar(x0: x0, x1: x1, kind: bar.kind)) }
            x0 += dash.on + dash.off
        }
        return dashes
    }

    /// The meal engine gave the SMB the pump dated `date`: by time only, as the pump's amount changes when the
    /// dose is finalized. Never a bolus not given automatically.
    public func isMealEngineSMB(at date: Date, automatic: Bool) -> Bool {
        guard automatic, !mealSMBTimes.isEmpty else { return false }
        let t = date.timeIntervalSince1970
        // the newest cycle at or before the bolus: the loop's cycles do not overlap, so no later cycle can have given it
        var low = 0
        var high = cycleTimes.count
        while low < high {
            let mid = (low + high) / 2
            if TimeInterval(cycleTimes[mid]) <= t { low = mid + 1 } else { high = mid }
        }
        guard low > 0 else { return false }
        let cycle = cycleTimes[low - 1]
        guard t - TimeInterval(cycle) <= Self.smbMatchWindow else { return false }
        return Self.contains(mealSMBTimes, cycle)
    }

    private static func contains(_ sorted: [Int], _ value: Int) -> Bool {
        var low = 0
        var high = sorted.count
        while low < high {
            let mid = (low + high) / 2
            if sorted[mid] < value { low = mid + 1 } else { high = mid }
        }
        return low < sorted.count && sorted[low] == value
    }
}
