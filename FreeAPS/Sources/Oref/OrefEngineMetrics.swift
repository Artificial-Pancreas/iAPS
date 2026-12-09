import Foundation
import os
import UIKit

/// Run times of the routed oref stages by implementation and app state, and the outcomes of the shadow
/// comparison. In memory only, since app start and at most the last 12 hours, kept in per-minute buckets.
final class OrefEngineMetrics: Sendable {
    enum Engine: String, Sendable, CaseIterable {
        case javascript
        case swift
    }

    enum AppState: String, Sendable, CaseIterable {
        case foreground
        case background
    }

    static let window: TimeInterval = .hours(12)
    static let dumpInterval: TimeInterval = .minutes(60)
    static let recentLimit = 10
    static let maxPaths = 5
    static let maxPathLength = 160
    static let maxErrorLength = 300

    /// The order outcomes are listed in.
    static let outcomeOrder: [OrefShadowReport.Outcome] = [
        .match, .mismatch, .swiftFailed, .javascriptFailed, .bothFailed, .notCompared
    ]

    static let shared: OrefEngineMetrics = {
        let tracker = AppStateTracker()
        return OrefEngineMetrics(appState: { tracker.state })
    }()

    /// The app state at the start of a call.
    let appState: @Sendable() -> AppState
    /// When the recorder was made: the window's start until 12 hours have passed.
    let started: Date
    private let now: @Sendable() -> Date
    private let dump: @Sendable(String) -> Void
    private let state: OSAllocatedUnfairLock<State>

    init(
        now: @escaping @Sendable() -> Date = { Date() },
        appState: @escaping @Sendable() -> AppState,
        dump: @escaping @Sendable(String) -> Void = { debug(.openAPS, $0) }
    ) {
        let started = now()
        self.now = now
        self.appState = appState
        self.dump = dump
        self.started = started
        state = OSAllocatedUnfairLock(initialState: State(lastDump: started))
    }

    // MARK: - Histogram

    static let binCount = 12
    static let lowestEdge = 0.1
    static let highestEdge = 10000.0
    /// The bins' edges in milliseconds, log-spaced from 0.1 ms to 10 s: bin `i` is `binEdges[i] ..< binEdges[i + 1]`.
    static let binEdges: [Double] = (0 ... binCount).map {
        lowestEdge * pow(highestEdge / lowestEdge, Double($0) / Double(binCount))
    }

    /// The bin of a duration in milliseconds; shorter than 0.1 ms goes to the first, 10 s or longer to the last.
    static func bin(forMilliseconds milliseconds: Double) -> Int {
        guard milliseconds > lowestEdge else { return 0 }
        let position = log10(milliseconds / lowestEdge) / log10(highestEdge / lowestEdge) * Double(binCount)
        return min(max(Int(position.rounded(.down)), 0), binCount - 1)
    }

    /// A bin's estimate: the geometric midpoint of its edges.
    static func midpoint(ofBin bin: Int) -> Double {
        (binEdges[bin] * binEdges[bin + 1]).squareRoot()
    }

    static func milliseconds(_ duration: Duration) -> Double {
        let (seconds, attoseconds) = duration.components
        return Double(seconds) * 1000 + Double(attoseconds) / 1E15
    }

    /// Count, sum, min, max and histogram of durations in milliseconds.
    struct Cell: Sendable, Equatable {
        var count = 0
        var sum = 0.0
        var min = Double.infinity
        var max = 0.0
        var histogram = [Int](repeating: 0, count: OrefEngineMetrics.binCount)

        mutating func add(_ milliseconds: Double) {
            count += 1
            sum += milliseconds
            min = Swift.min(min, milliseconds)
            max = Swift.max(max, milliseconds)
            histogram[OrefEngineMetrics.bin(forMilliseconds: milliseconds)] += 1
        }

        mutating func merge(_ other: Cell) {
            count += other.count
            sum += other.sum
            min = Swift.min(min, other.min)
            max = Swift.max(max, other.max)
            for index in histogram.indices {
                histogram[index] += other.histogram[index]
            }
        }

        /// The nearest-rank percentile's bin, estimated by that bin's geometric midpoint, clamped to the observed
        /// min and max. Nil without samples.
        func percentile(_ fraction: Double) -> Double? {
            guard count > 0 else { return nil }
            let rank = Swift.max(1, Int((fraction * Double(count)).rounded(.up)))
            var seen = 0
            for (bin, inBin) in histogram.enumerated() {
                seen += inBin
                if seen >= rank {
                    return Swift.min(Swift.max(OrefEngineMetrics.midpoint(ofBin: bin), min), max)
                }
            }
            return max
        }
    }

    // MARK: - Queries

    /// Durations in milliseconds; nil without samples.
    struct Stats: Sendable, Equatable {
        let count: Int
        let median: Double?
        let p95: Double?
        let min: Double?
        let max: Double?

        /// No samples. The build's formatter writes `count == 0` as `isEmpty`.
        var isEmpty: Bool { count < 1 }

        init(_ cell: Cell) {
            count = cell.count
            median = cell.percentile(0.5)
            p95 = cell.percentile(0.95)
            min = cell.count > 0 ? cell.min : nil
            max = cell.count > 0 ? cell.max : nil
        }
    }

    struct EngineSummary: Sendable, Equatable {
        let foreground: Stats
        let background: Stats
        let all: Stats

        func stats(_ appState: AppState) -> Stats {
            switch appState {
            case .foreground: foreground
            case .background: background
            }
        }
    }

    struct StageSummary: Sendable, Equatable {
        let function: OrefFunction
        let javascript: EngineSummary
        let swift: EngineSummary
        let outcomes: [OrefShadowReport.Outcome: Int]

        func engine(_ engine: Engine) -> EngineSummary {
            switch engine {
            case .javascript: javascript
            case .swift: swift
            }
        }

        var hasSamples: Bool { !javascript.all.isEmpty || !swift.all.isEmpty }
    }

    struct Summary: Sendable, Equatable {
        /// app start, or 12 hours ago
        let windowStart: Date
        let startsAtAppStart: Bool
        /// only the stages with samples or outcomes
        let stages: [OrefFunction: StageSummary]
    }

    struct Mismatch: Sendable, Equatable {
        let time: Date
        let function: OrefFunction
        let detail: String?
        /// the first few differing paths
        let paths: [String]
        let differenceCount: Int
    }

    struct SwiftFailure: Sendable, Equatable {
        let time: Date
        let function: OrefFunction
        let detail: String?
        let error: String
    }

    func summary() -> Summary {
        let now = self.now()
        let windowStart = max(started, now.addingTimeInterval(-Self.window))
        let cutoff = Self.minute(of: now.addingTimeInterval(-Self.window))
        let buckets = state.withLock { $0.buckets }

        var cells: [CellKey: Cell] = [:]
        var outcomes: [OutcomeKey: Int] = [:]
        for bucket in buckets where bucket.minute >= cutoff {
            for (key, cell) in bucket.cells {
                cells[key, default: Cell()].merge(cell)
            }
            for (key, count) in bucket.outcomes {
                outcomes[key, default: 0] += count
            }
        }

        var stages: [OrefFunction: StageSummary] = [:]
        for function in OrefFunction.allCases {
            func engineSummary(_ engine: Engine) -> EngineSummary {
                let foreground = cells[CellKey(function: function, engine: engine, appState: .foreground)] ?? Cell()
                let background = cells[CellKey(function: function, engine: engine, appState: .background)] ?? Cell()
                var all = foreground
                all.merge(background)
                return EngineSummary(foreground: Stats(foreground), background: Stats(background), all: Stats(all))
            }
            var stageOutcomes: [OrefShadowReport.Outcome: Int] = [:]
            for (key, count) in outcomes where key.function == function {
                stageOutcomes[key.outcome] = count
            }
            let stage = StageSummary(
                function: function,
                javascript: engineSummary(.javascript),
                swift: engineSummary(.swift),
                outcomes: stageOutcomes
            )
            if stage.hasSamples || stageOutcomes.isNotEmpty {
                stages[function] = stage
            }
        }
        return Summary(windowStart: windowStart, startsAtAppStart: windowStart == started, stages: stages)
    }

    /// Newest first; all stages when `function` is nil.
    func recentMismatches(for function: OrefFunction? = nil) -> [Mismatch] {
        state.withLock { $0.mismatches }.reversed().filter { function == nil || $0.function == function }
    }

    /// Newest first; all stages when `function` is nil.
    func recentSwiftFailures(for function: OrefFunction? = nil) -> [SwiftFailure] {
        state.withLock { $0.swiftFailures }.reversed().filter { function == nil || $0.function == function }
    }

    /// The buckets held, for tests.
    var bucketCount: Int { state.withLock { $0.buckets.count } }

    // MARK: - Recording

    /// One run of a single implementation.
    func record(_ function: OrefFunction, _ engine: Engine, duration: Duration, appState: AppState) {
        let now = self.now()
        let milliseconds = Self.milliseconds(duration)
        let dueForDump = state.withLock { state in
            state.prune(at: now)
            state.add(milliseconds, for: CellKey(function: function, engine: engine, appState: appState), at: now)
            return state.takeDump(at: now)
        }
        if dueForDump { dump(table()) }
    }

    /// A shadow run: both implementations' durations and the outcome.
    func record(_ report: OrefShadowReport, appState: AppState) {
        let now = self.now()
        let javascript = Self.milliseconds(report.javascriptDuration)
        let swift = Self.milliseconds(report.swiftDuration)
        let function = report.function
        let mismatch: Mismatch? = if report.outcome == .mismatch {
            Mismatch(
                time: now,
                function: function,
                detail: report.detail,
                paths: report.differences.prefix(Self.maxPaths).map { Self.capped($0.path, to: Self.maxPathLength) },
                differenceCount: report.differences.count
            )
        } else {
            nil
        }
        let failure: SwiftFailure? = if report.outcome == .swiftFailed {
            SwiftFailure(
                time: now,
                function: function,
                detail: report.detail,
                error: Self.capped(report.swiftError ?? "", to: Self.maxErrorLength)
            )
        } else {
            nil
        }

        let dueForDump = state.withLock { state in
            state.prune(at: now)
            state.add(javascript, for: CellKey(function: function, engine: .javascript, appState: appState), at: now)
            state.add(swift, for: CellKey(function: function, engine: .swift, appState: appState), at: now)
            state.add(OutcomeKey(function: function, outcome: report.outcome), at: now)
            if let mismatch {
                state.mismatches.append(mismatch)
                if state.mismatches.count > Self.recentLimit {
                    state.mismatches.removeFirst(state.mismatches.count - Self.recentLimit)
                }
            }
            if let failure {
                state.swiftFailures.append(failure)
                if state.swiftFailures.count > Self.recentLimit {
                    state.swiftFailures.removeFirst(state.swiftFailures.count - Self.recentLimit)
                }
            }
            return state.takeDump(at: now)
        }
        if dueForDump { dump(table()) }
    }

    // MARK: - Table

    func table() -> String {
        Self.table(summary())
    }

    /// One line per stage and implementation: foreground and background counts, median, p95 and max of both;
    /// then the stage's outcome counts.
    static func table(_ summary: Summary) -> String {
        let since = summary.startsAtAppStart ? "app start" : "12 h ago"
        var lines = ["oref run times (ms) since \(summary.windowStart.ISO8601Format()) (\(since))"]
        lines.append(
            [
                padded("stage", 16), padded("engine", 11), padded("fg", 6), padded("bg", 6),
                padded("median", 8), padded("p95", 8), "max"
            ].joined()
        )
        for function in OrefFunction.allCases {
            guard let stage = summary.stages[function] else { continue }
            for engine in Engine.allCases {
                let engineSummary = stage.engine(engine)
                guard !engineSummary.all.isEmpty else { continue }
                lines.append(
                    [
                        padded(function.rawValue, 16), padded(engine.rawValue, 11),
                        padded(String(engineSummary.foreground.count), 6), padded(String(engineSummary.background.count), 6),
                        padded(formatted(engineSummary.all.median), 8), padded(formatted(engineSummary.all.p95), 8),
                        formatted(engineSummary.all.max)
                    ].joined()
                )
            }
            if stage.outcomes.isNotEmpty {
                let counts = outcomeOrder
                    .filter { $0 == .match || $0 == .mismatch || (stage.outcomes[$0] ?? 0) > 0 }
                    .map { "\($0.rawValue) \(stage.outcomes[$0] ?? 0)" }
                lines.append("  \(function.rawValue) outcomes: \(counts.joined(separator: ", "))")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Milliseconds: two decimals below 1, one below 100, none above; `-` for nil.
    static func formatted(_ milliseconds: Double?) -> String {
        guard let milliseconds else { return "-" }
        if milliseconds < 1 { return String(format: "%.2f", milliseconds) }
        if milliseconds < 100 { return String(format: "%.1f", milliseconds) }
        return String(format: "%.0f", milliseconds)
    }

    private static func padded(_ text: String, _ width: Int) -> String {
        text.count >= width ? text + " " : text.padding(toLength: width, withPad: " ", startingAt: 0)
    }

    private static func capped(_ text: String, to length: Int) -> String {
        text.count > length ? String(text.prefix(length)) + "…" : text
    }

    // MARK: - State

    private static func minute(of date: Date) -> Int {
        Int((date.timeIntervalSince1970 / 60).rounded(.down))
    }

    private struct CellKey: Hashable, Sendable {
        let function: OrefFunction
        let engine: Engine
        let appState: AppState
    }

    private struct OutcomeKey: Hashable, Sendable {
        let function: OrefFunction
        let outcome: OrefShadowReport.Outcome
    }

    private struct Bucket: Sendable {
        let minute: Int
        var cells: [CellKey: Cell] = [:]
        var outcomes: [OutcomeKey: Int] = [:]
    }

    private struct State: Sendable {
        /// ascending by minute
        var buckets: [Bucket] = []
        /// oldest first
        var mismatches: [Mismatch] = []
        /// oldest first
        var swiftFailures: [SwiftFailure] = []
        var lastDump: Date

        /// Drops the buckets that ended 12 hours or more before `now`.
        mutating func prune(at now: Date) {
            let cutoff = OrefEngineMetrics.minute(of: now.addingTimeInterval(-OrefEngineMetrics.window))
            guard let first = buckets.first, first.minute < cutoff else { return }
            let keep = buckets.firstIndex { $0.minute >= cutoff } ?? buckets.count
            buckets.removeFirst(keep)
        }

        mutating func add(_ milliseconds: Double, for key: CellKey, at now: Date) {
            let index = bucketIndex(for: OrefEngineMetrics.minute(of: now))
            buckets[index].cells[key, default: Cell()].add(milliseconds)
        }

        mutating func add(_ key: OutcomeKey, at now: Date) {
            let index = bucketIndex(for: OrefEngineMetrics.minute(of: now))
            buckets[index].outcomes[key, default: 0] += 1
        }

        /// True, once, when an hour has passed since the last dump or the start.
        mutating func takeDump(at now: Date) -> Bool {
            guard now.timeIntervalSince(lastDump) >= OrefEngineMetrics.dumpInterval else { return false }
            lastDump = now
            return true
        }

        /// The bucket of `minute`, made if missing, kept in order when the clock moved back.
        private mutating func bucketIndex(for minute: Int) -> Int {
            if let last = buckets.last, last.minute == minute {
                return buckets.count - 1
            }
            guard let later = buckets.firstIndex(where: { $0.minute >= minute }) else {
                buckets.append(Bucket(minute: minute))
                return buckets.count - 1
            }
            if buckets[later].minute != minute {
                buckets.insert(Bucket(minute: minute), at: later)
            }
            return later
        }
    }

    // MARK: - App state

    /// Foreground or background, readable from any thread: read once on the main thread, then follows the
    /// app's background and foreground notifications.
    final class AppStateTracker: Sendable {
        private let current = OSAllocatedUnfairLock(initialState: AppState.foreground)

        var state: AppState { current.withLock { $0 } }

        init() {
            let current = current
            let center = Foundation.NotificationCenter.default
            _ = center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { _ in
                current.withLock { $0 = .background }
            }
            _ = center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { _ in
                current.withLock { $0 = .foreground }
            }
            if Thread.isMainThread {
                let state = MainActor.assumeIsolated { AppStateTracker.applicationState() }
                current.withLock { $0 = state }
            } else {
                Task { @MainActor in
                    let state = AppStateTracker.applicationState()
                    current.withLock { $0 = state }
                }
            }
        }

        @MainActor private static func applicationState() -> AppState {
            UIApplication.shared.applicationState == .background ? .background : .foreground
        }
    }
}
