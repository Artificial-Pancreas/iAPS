import Foundation
import os

// Workout samples received from the watch app.

/// Whether a workout runs on the watch, from the latest sample at `now`.
enum WorkoutFeedState: Equatable, Sendable {
    case inactive
    case running(WorkoutSample)
    case paused(WorkoutSample)

    /// the watch repeats a sample about once a minute; longer without one and the workout counts as over
    static let staleAfter: TimeInterval = .minutes(3)

    init(latest: WorkoutSample?, now: Date) {
        guard let latest, now.timeIntervalSince(latest.timestamp) <= Self.staleAfter else {
            self = .inactive
            return
        }
        switch latest.phase {
        case .running: self = .running(latest)
        case .paused: self = .paused(latest)
        case .ended: self = .inactive
        }
    }

    var isActive: Bool { sample != nil }

    /// the latest sample while the workout is active
    var sample: WorkoutSample? {
        switch self {
        case .inactive: return nil
        case let .paused(sample),
             let .running(sample): return sample
        }
    }
}

/// Received samples, oldest first, one per timestamp, none older than `retention` before the last `now`.
struct WorkoutSampleHistory: Equatable, Sendable {
    static let retention: TimeInterval = .hours(6)
    /// also bounded when samples arrive faster than the watch sends them
    static let maxCount = 2000

    private(set) var samples: [WorkoutSample] = []

    var latest: WorkoutSample? { samples.last }

    /// Returns false when the sample is older than the retention window or already present unchanged.
    /// A different sample with the same timestamp replaces the one held.
    @discardableResult mutating func insert(_ sample: WorkoutSample, now: Date) -> Bool {
        prune(now: now)
        guard sample.timestamp >= now.addingTimeInterval(-Self.retention) else { return false }

        // samples usually arrive newest last: search from the end
        if let index = samples.lastIndex(where: { $0.timestamp <= sample.timestamp }) {
            if samples[index].timestamp == sample.timestamp {
                guard samples[index] != sample else { return false }
                samples[index] = sample
            } else {
                samples.insert(sample, at: index + 1)
            }
        } else {
            samples.insert(sample, at: 0)
        }

        if samples.count > Self.maxCount {
            samples.removeFirst(samples.count - Self.maxCount)
        }
        return true
    }

    mutating func prune(now: Date) {
        let cutoff = now.addingTimeInterval(-Self.retention)
        guard let first = samples.first, first.timestamp < cutoff else { return }
        samples.removeFirst(samples.prefix { $0.timestamp < cutoff }.count)
    }

    func state(now: Date) -> WorkoutFeedState {
        WorkoutFeedState(latest: latest, now: now)
    }
}

/// The phone's store of the workout samples the watch app sends during a session: in memory only,
/// never written anywhere and never an input to dosing. The latest sample also goes to
/// `AppCoordinator.watchWorkout` for display; readers derive the state with `WorkoutFeedState(latest:now:)`,
/// so a workout goes stale without a new sample.
final class WorkoutFeed: Sendable {
    private let history = OSAllocatedUnfairLock(initialState: WorkoutSampleHistory())
    private let appCoordinator: AppCoordinator

    init(appCoordinator: AppCoordinator) {
        self.appCoordinator = appCoordinator
    }

    /// A WatchConnectivity message or application context; ignored without a decodable sample.
    /// - Returns: the decoded sample
    @discardableResult func receive(_ payload: [String: Any], now: Date = Date()) -> WorkoutSample? {
        guard let data = payload[WorkoutSample.transferKey] as? Data else { return nil }
        guard let sample = WorkoutSample.decoded(from: data) else {
            debug(.service, "Workout sample from the watch not decodable (\(data.count) bytes)")
            return nil
        }
        debug(.service, "Workout sample from the watch received")
        receive(sample, now: now)
        return sample
    }

    func receive(_ sample: WorkoutSample, now: Date = Date()) {
        // published under the lock, so concurrent deliveries cannot publish out of order
        history.withLock { history in
            let previous = history.latest
            guard history.insert(sample, now: now), history.latest != previous else { return }
            self.appCoordinator.watchWorkout.send(history.latest)
        }
    }

    func state(now: Date = Date()) -> WorkoutFeedState {
        history.withLock { $0.state(now: now) }
    }

    /// oldest first, within the retention window before `now`
    func samples(now: Date = Date()) -> [WorkoutSample] {
        history.withLock { history in
            history.prune(now: now)
            return history.samples
        }
    }
}

// Activity samples (heart rate, steps) the watch app sends also outside workouts.

/// A heart-rate measurement of the watch.
struct WatchHeartRate: Equatable, Sendable {
    /// beats per minute
    let bpm: Double
    /// when it was measured
    let date: Date

    func age(at now: Date) -> TimeInterval {
        max(0, now.timeIntervalSince(date))
    }
}

/// Steps counted between two of the watch's step counts. `start` and `end` are the counts' times: each within
/// the window's tolerance of the edge that was asked for, so the measured span differs from the window by at most
/// twice the tolerance.
struct WatchStepWindow: Equatable, Sendable {
    let steps: Int
    let start: Date
    let end: Date
}

/// Received activity samples, oldest first, one per timestamp, none older than `retention` before the last `now`.
/// Answers the latest heart rate and steps over recent windows from the samples alone; nil where they do not tell.
struct WatchActivityHistory: Equatable, Sendable {
    /// the longest step window plus its tolerance, with room for a count from before midnight
    static let retention: TimeInterval = .hours(2)
    /// also bounded when samples arrive faster than the watch sends them (about one a minute)
    static let maxCount = 500
    /// a sample this far ahead of `now` has a wrong clock and is not taken in
    static let maxClockSkew: TimeInterval = .minutes(2)
    /// Outside workouts the watch measures heart rate by itself only every few minutes at rest; older than
    /// two such intervals a reading no longer describes the present.
    static let heartRateFreshFor: TimeInterval = .minutes(10)
    /// the watch reads its step count when it sends; a count this old means the feed has stopped
    static let stepsFreshFor: TimeInterval = .minutes(10)
    static let stepWindows: [TimeInterval] = [.minutes(5), .minutes(15), .minutes(30), .minutes(60)]

    /// How far a count may lie from a window edge: a tenth of the window, at least 90 s (one send interval
    /// plus a missed tick), so that once-a-minute samples cover every window.
    static func stepTolerance(for window: TimeInterval) -> TimeInterval {
        max(.seconds(90), window / 10)
    }

    private(set) var samples: [WatchActivitySample] = []
    /// every measurement the samples brought (their batches, or the single value from an older watch app), oldest
    /// first, one per measurement time, within the same age and count limits
    private(set) var heartRates: [WatchHeartRate] = []

    var latest: WatchActivitySample? { samples.last }

    /// Returns false when the sample is outside the retention window, too far in the future, or already present
    /// unchanged. A different sample with the same timestamp replaces the one held.
    @discardableResult mutating func insert(_ sample: WatchActivitySample, now: Date) -> Bool {
        prune(now: now)
        guard sample.timestamp >= now.addingTimeInterval(-Self.retention),
              sample.timestamp <= now.addingTimeInterval(Self.maxClockSkew) else { return false }

        // samples usually arrive newest last: search from the end
        if let index = samples.lastIndex(where: { $0.timestamp <= sample.timestamp }) {
            if samples[index].timestamp == sample.timestamp {
                guard samples[index] != sample else { return false }
                samples[index] = sample
            } else {
                samples.insert(sample, at: index + 1)
            }
        } else {
            samples.insert(sample, at: 0)
        }

        if samples.count > Self.maxCount {
            samples.removeFirst(samples.count - Self.maxCount)
        }
        insertHeartRates(of: sample, now: now)
        return true
    }

    mutating func prune(now: Date) {
        let cutoff = now.addingTimeInterval(-Self.retention)
        if let first = samples.first, first.timestamp < cutoff {
            samples.removeFirst(samples.prefix { $0.timestamp < cutoff }.count)
        }
        if let first = heartRates.first, first.date < cutoff {
            heartRates.removeFirst(heartRates.prefix { $0.date < cutoff }.count)
        }
    }

    /// The sample's batch and its single value; batches of consecutive wakes may overlap, and arrive out of order.
    private mutating func insertHeartRates(of sample: WatchActivitySample, now: Date) {
        var measurements = (sample.heartRates ?? []).filter(\.isValid).map { WatchHeartRate(bpm: $0.bpm, date: $0.date) }
        if let single = sample.heartRateReading {
            measurements.append(WatchHeartRate(bpm: single.bpm, date: single.date))
        }
        let earliest = now.addingTimeInterval(-Self.retention)
        let latest = now.addingTimeInterval(Self.maxClockSkew)
        for measurement in measurements where measurement.date >= earliest && measurement.date <= latest {
            if let index = heartRates.lastIndex(where: { $0.date <= measurement.date }) {
                // the first value for a time is kept
                guard heartRates[index].date != measurement.date else { continue }
                heartRates.insert(measurement, at: index + 1)
            } else {
                heartRates.insert(measurement, at: 0)
            }
        }
        if heartRates.count > Self.maxCount {
            heartRates.removeFirst(heartRates.count - Self.maxCount)
        }
    }

    /// the newest measurement, whichever sample brought it
    var latestHeartRate: WatchHeartRate? {
        heartRates.last
    }

    /// The measurements at or after `date`, oldest first, at their measurement times.
    func heartRateSamples(since date: Date) -> [WatchHeartRate] {
        guard let index = heartRates.firstIndex(where: { $0.date >= date }) else { return [] }
        return Array(heartRates[index...])
    }

    /// the newest measurement while fresh
    func heartRate(now: Date) -> WatchHeartRate? {
        guard let latest = latestHeartRate, isRecent(latest.date, now: now, within: Self.heartRateFreshFor)
        else { return nil }
        return latest
    }

    /// the newest count, whichever sample brought it
    var latestStepCount: WatchStepCount? {
        stepCounts.last
    }

    /// The newest last-hour count the watch reported, by the end of its interval, whichever sample brought it; an
    /// interval ending more than `maxClockSkew` after `now` (another clock) is passed over. Nil from an older watch app.
    func latestReportedLastHourSteps(now: Date) -> WatchStepInterval? {
        let latest = now.addingTimeInterval(Self.maxClockSkew)
        return samples.compactMap(\.lastHourSteps)
            .filter { $0.isValid && $0.end <= latest }
            .max { $0.end < $1.end }
    }

    /// a fresh heart rate or a fresh step count
    func isFresh(now: Date) -> Bool {
        if heartRate(now: now) != nil { return true }
        guard let count = latestStepCount else { return false }
        return isRecent(count.date, now: now, within: Self.stepsFreshFor)
    }

    /// Steps in the `window` before `now`, from the cumulative counts: the newest count must lie within the
    /// tolerance of `now`, and a count (or a day start, where the count is zero) within the tolerance of the
    /// window's start. Within one watch day only those two counts matter. Across midnight the old day's last count
    /// must lie within the tolerance of the new day's start. Nil when the counts do not cover the window, or when
    /// a count falls within one day (another step source).
    func steps(inLast window: TimeInterval, now: Date) -> WatchStepWindow? {
        guard window > 0 else { return nil }
        let tolerance = Self.stepTolerance(for: window)
        let counts = stepCounts
        guard let end = counts.last, abs(now.timeIntervalSince(end.date)) <= tolerance else { return nil }

        let windowStart = now.addingTimeInterval(-window)
        let dayStarts = Set(counts.map(\.dayStart)).map { WatchStepCount(count: 0, date: $0, dayStart: $0) }
        let candidates = (counts + dayStarts).filter {
            $0.date < end.date && abs($0.date.timeIntervalSince(windowStart)) <= tolerance
        }
        // the closest to the window's start; at equal distance the earlier, which covers the whole window
        guard let start = candidates.min(by: {
            (abs($0.date.timeIntervalSince(windowStart)), $0.date) < (abs($1.date.timeIntervalSince(windowStart)), $1.date)
        }) else { return nil }

        let between = counts.filter { $0.date >= start.date && $0.date <= end.date }
        guard let steps = Self.steps(from: start, to: end, counts: between, tolerance: tolerance) else { return nil }
        return WatchStepWindow(steps: steps, start: start.date, end: end.date)
    }

    /// `counts` are those from `start` to `end`, ordered by time
    private static func steps(
        from start: WatchStepCount,
        to end: WatchStepCount,
        counts: [WatchStepCount],
        tolerance: TimeInterval
    ) -> Int? {
        // no third day in between; within a day the count never falls, and days only move forward
        guard counts.allSatisfy({ $0.dayStart == start.dayStart || $0.dayStart == end.dayStart }) else { return nil }
        var previous = start
        for count in counts {
            if count.dayStart == previous.dayStart {
                guard count.count >= previous.count else { return nil }
            } else {
                guard count.dayStart > previous.dayStart else { return nil }
            }
            previous = count
        }
        guard start.dayStart != end.dayStart else {
            let steps = end.count - start.count
            return steps >= 0 ? steps : nil
        }
        // across midnight: the old day up to its last count, which must reach the new day's start, then the new
        // day from zero
        guard start.dayStart < end.dayStart,
              let lastOfDay = counts.last(where: { $0.dayStart == start.dayStart }),
              lastOfDay.date <= end.dayStart,
              end.dayStart.timeIntervalSince(lastOfDay.date) <= tolerance
        else { return nil }
        let oldDay = lastOfDay.count - start.count
        guard oldDay >= 0 else { return nil }
        return oldDay + end.count
    }

    /// valid counts ordered by time, one per time and day start
    private var stepCounts: [WatchStepCount] {
        var seen = Set<StepCountKey>()
        return samples.compactMap(\.stepCount)
            .sorted { ($0.date, $0.dayStart) < ($1.date, $1.dayStart) }
            .filter { seen.insert(StepCountKey(date: $0.date, dayStart: $0.dayStart)).inserted }
    }

    private struct StepCountKey: Hashable {
        let date: Date
        let dayStart: Date
    }

    /// within `interval` before `now`, or slightly ahead of it (another clock)
    private func isRecent(_ date: Date, now: Date, within interval: TimeInterval) -> Bool {
        let age = now.timeIntervalSince(date)
        return age <= interval && age >= -Self.maxClockSkew
    }
}

/// The watch's heart rate while fresh and the steps of the last hour, each when known; nil when neither is. The one
/// source for showing them (Home's watch row formats it, `WatchHeaderGlance`).
/// The steps are the last hour's count as the watch reported it, while its interval ended at most
/// `reportedStepsFreshFor` ago; otherwise, as from an older watch app, two of its day counts an hour apart
/// (`WatchActivityHistory.steps(inLast:now:)`).
struct WatchActivityGlance: Equatable, Sendable {
    static let stepsWindow: TimeInterval = .hours(1)
    /// one fallback background refresh of the watch plus its overdue margin (`WatchRefreshSchedule`): 45 minutes
    static let reportedStepsFreshFor: TimeInterval =
        WatchRefreshSchedule.fallbackInterval + WatchRefreshSchedule.overdueAfter

    let heartRate: Double?
    let stepsLastHour: Int?

    init?(history: WatchActivityHistory, now: Date) {
        let heartRate = history.heartRate(now: now)?.bpm
        let steps = Self.reportedSteps(history: history, now: now) ??
            history.steps(inLast: Self.stepsWindow, now: now)?.steps
        guard heartRate != nil || steps != nil else { return nil }
        self.heartRate = heartRate
        stepsLastHour = steps
    }

    /// the newest reported count while fresh
    private static func reportedSteps(history: WatchActivityHistory, now: Date) -> Int? {
        guard let reported = history.latestReportedLastHourSteps(now: now),
              now.timeIntervalSince(reported.end) <= reportedStepsFreshFor else { return nil }
        return reported.count
    }
}

/// How an activity sample reached the phone.
enum WatchActivityTransport: String, Codable, CaseIterable, Sendable {
    /// `sendMessage`, the phone reachable
    case message
    /// `transferUserInfo`, queued while the phone was not reachable
    case userInfo
    /// the application context, with a workout sample
    case context
}

/// The arrival of one activity sample, for judging how often the feed arrives. No health values.
struct WatchActivityArrival: Codable, Equatable, Sendable {
    let arrivedAt: Date
    /// the sample's timestamp
    let sampleAt: Date
    /// `WatchActivitySample.Source` raw value
    let source: String
    let transport: WatchActivityTransport

    // How the watch came to send it (`WatchActivitySample`); nil from an older watch app.

    /// `WatchWakeKind` raw value
    var wake: String?
    var launched: Bool?
    /// for a scheduled refresh: the date requested; `sampleAt` is when it ran
    var refreshPreferredAt: Date?
    /// for a scheduled refresh: its place in the watch's chain, 0 for the first after a reset
    var refreshChain: Int?
    /// the watch's newest finished pull when it built the sample
    var lastPull: WatchPullOutcome?
    /// heart-rate measurements in the sample's batch; nil without a batch
    var heartRateCount: Int?
    /// `WatchActivityRoute` raw value
    var route: String?

    /// the refresh's delay past the date requested
    var refreshDelay: TimeInterval? {
        refreshPreferredAt.map { sampleAt.timeIntervalSince($0) }
    }
}

/// The most recent arrivals, oldest first, one per sample time, none older than `maxAge` before the newest.
struct WatchActivityArrivalLog: Equatable, Sendable {
    /// about a week of a watch that wakes every few minutes, with room for time in front
    static let capacity = 3000
    static let maxAge: TimeInterval = .days(8)
    /// the debug screen's list: the newest this many; the export has all
    static let shownArrivals = 200

    private(set) var arrivals: [WatchActivityArrival]

    /// Bounded as `record` bounds them, also a log a build with other bounds saved.
    init(arrivals: [WatchActivityArrival] = []) {
        let cutoff = arrivals.last.map { $0.arrivedAt.addingTimeInterval(-Self.maxAge) } ?? .distantPast
        self.arrivals = Array(arrivals.filter { $0.arrivedAt >= cutoff }.suffix(Self.capacity))
    }

    /// The newest `count` arrivals, newest first.
    func newest(_ count: Int = shownArrivals) -> [WatchActivityArrival] {
        Array(arrivals.suffix(count).reversed())
    }

    /// False when an arrival of the same sample is already recorded (for example the application context
    /// read again after a restart).
    @discardableResult mutating func record(_ arrival: WatchActivityArrival) -> Bool {
        guard !arrivals.contains(where: { $0.sampleAt == arrival.sampleAt }) else { return false }
        arrivals.append(arrival)
        let cutoff = arrival.arrivedAt.addingTimeInterval(-Self.maxAge)
        if let first = arrivals.first, first.arrivedAt < cutoff {
            arrivals.removeAll { $0.arrivedAt < cutoff }
        }
        if arrivals.count > Self.capacity {
            arrivals.removeFirst(arrivals.count - Self.capacity)
        }
        return true
    }

    struct Stats: Equatable, Sendable {
        let count: Int
        /// between consecutive sample times; nil with fewer than two samples
        let medianGap: TimeInterval?
        let longestGap: TimeInterval?
        /// from sample time to arrival
        let medianDelay: TimeInterval?
    }

    struct Summary: Equatable, Sendable {
        let all: Stats
        /// by source raw value, in `WatchActivitySample.Source` order, then unknown tags; only sources present
        let bySource: [(source: String, stats: Stats)]
        /// the oldest arrival held: with a full log the period may reach back further than the records
        let oldestArrival: Date?
        /// since the newest sample time
        let sinceLast: TimeInterval?

        static func == (lhs: Summary, rhs: Summary) -> Bool {
            lhs.all == rhs.all && lhs.oldestArrival == rhs.oldestArrival && lhs.sinceLast == rhs.sinceLast &&
                lhs.bySource.map(\.source) == rhs.bySource.map(\.source) &&
                lhs.bySource.map(\.stats) == rhs.bySource.map(\.stats)
        }
    }

    /// arrivals in the `period` before `now`
    func summary(now: Date, period: TimeInterval = .hours(24)) -> Summary {
        let cutoff = now.addingTimeInterval(-period)
        let recent = arrivals.filter { $0.arrivedAt >= cutoff && $0.arrivedAt <= now }
        let known = WatchActivitySample.Source.allCases.map(\.rawValue)
        let sources = known.filter { source in recent.contains { $0.source == source } } +
            Set(recent.map(\.source)).subtracting(known).sorted()
        return Summary(
            all: Self.stats(recent),
            bySource: sources.map { source in (source, Self.stats(recent.filter { $0.source == source })) },
            oldestArrival: arrivals.first?.arrivedAt,
            sinceLast: recent.map(\.sampleAt).max().map { max(0, now.timeIntervalSince($0)) }
        )
    }

    private static func stats(_ arrivals: [WatchActivityArrival]) -> Stats {
        let times = arrivals.map(\.sampleAt).sorted()
        let gaps = zip(times.dropFirst(), times).map { $0.timeIntervalSince($1) }
        return Stats(
            count: arrivals.count,
            medianGap: median(gaps),
            longestGap: gaps.max(),
            medianDelay: median(arrivals.map { max(0, $0.arrivedAt.timeIntervalSince($0.sampleAt)) })
        )
    }

    static func median(_ values: [TimeInterval]) -> TimeInterval? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }
}

/// The arrival log in UserDefaults.
enum WatchActivityArrivalStore {
    private static let key = "watchActivity.arrivals"

    static func load(from defaults: UserDefaults = .standard) -> WatchActivityArrivalLog {
        guard let data = defaults.data(forKey: key),
              let arrivals = try? JSONDecoder().decode([WatchActivityArrival].self, from: data)
        else { return WatchActivityArrivalLog() }
        return WatchActivityArrivalLog(arrivals: arrivals)
    }

    static func save(_ log: WatchActivityArrivalLog, to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(log.arrivals) else { return }
        defaults.set(data, forKey: key)
    }
}

/// One cycle of the phone's loop, for comparing when the watch's samples arrived. Times only.
struct WatchLoopCycle: Codable, Equatable, Sendable {
    let startedAt: Date
    /// nil while it runs, and when the app ended before it did
    var endedAt: Date?
    /// the time of the newest CGM reading the phone had at the start
    let readingAt: Date?
}

/// The most recent cycles, oldest first.
struct WatchLoopCycleLog: Sendable {
    /// two days of a 5-minute loop
    static let capacity = 600

    private(set) var cycles: [WatchLoopCycle]
    /// a cycle this process saw start; one left open by an earlier process never gets an end
    private var isRunning = false

    init(cycles: [WatchLoopCycle] = []) {
        self.cycles = cycles.suffix(Self.capacity)
    }

    mutating func started(at date: Date, readingAt: Date?) {
        cycles.append(WatchLoopCycle(startedAt: date, endedAt: nil, readingAt: readingAt))
        cycles.removeFirst(max(0, cycles.count - Self.capacity))
        isRunning = true
    }

    /// False without a running cycle.
    @discardableResult mutating func ended(at date: Date) -> Bool {
        guard isRunning, let last = cycles.indices.last else { return false }
        isRunning = false
        cycles[last].endedAt = date
        return true
    }
}

/// The cycle log in UserDefaults.
enum WatchLoopCycleStore {
    private static let key = "watchActivity.loopCycles"

    static func load(from defaults: UserDefaults = .standard) -> WatchLoopCycleLog {
        let cycles = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([WatchLoopCycle].self, from: $0) }
        return WatchLoopCycleLog(cycles: cycles ?? [])
    }

    static func save(_ log: WatchLoopCycleLog, to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(log.cycles) else { return }
        defaults.set(data, forKey: key)
    }
}

/// Where a sample's arrival falls against the loop cycle for the same reading.
struct WatchLoopTiming: Equatable, Sendable {
    enum Position: String, CaseIterable, Sendable {
        case before
        case during
        case after
    }

    /// a cycle without a recorded end counts as over after this long
    static let longestCycle: TimeInterval = .minutes(5)
    /// half of the 5 minutes between CGM readings
    static let matchTolerance: TimeInterval = .minutes(2.5)
    /// reading times closer than this are the same reading
    static let sameReading: TimeInterval = .seconds(30)

    let position: Position
    /// from the cycle's start to the arrival, negative before it
    let lag: TimeInterval

    init(arrivedAt: Date, cycle: WatchLoopCycle) {
        lag = arrivedAt.timeIntervalSince(cycle.startedAt)
        if lag <= 0 {
            position = .before
        } else {
            position = arrivedAt <= cycle.endedAt ?? cycle.startedAt.addingTimeInterval(Self.longestCycle) ? .during : .after
        }
    }

    /// The first cycle of each reading, in order: a repeat on the same reading (a retry, a temp basal's end) is left out.
    static func firstCycles(_ cycles: [WatchLoopCycle]) -> [WatchLoopCycle] {
        var newest = Date.distantPast
        return cycles.filter { cycle in
            guard let reading = cycle.readingAt, reading.timeIntervalSince(newest) >= sameReading else { return false }
            newest = reading
            return true
        }
    }

    /// The cycle for the reading that woke the watch at `sampleAt`, of `firstCycles`: the watch and the phone hear the
    /// sensor at about the reading's time. Nil when the phone ran none for it.
    static func cycle(forSampleAt sampleAt: Date, in firstCycles: [WatchLoopCycle]) -> WatchLoopCycle? {
        func distance(_ cycle: WatchLoopCycle) -> TimeInterval {
            abs((cycle.readingAt ?? .distantPast).timeIntervalSince(sampleAt))
        }
        return firstCycles.min { distance($0) < distance($1) }.flatMap { distance($0) <= matchTolerance ? $0 : nil }
    }
}

/// How the samples of the watch's sensor wakes met the phone's loop cycles over a period, by route.
struct WatchLoopTimingStatistics: Equatable, Sendable {
    /// a sample older than this at a cycle's start is from an earlier reading
    static let freshFor: TimeInterval = .minutes(3)

    struct RouteStats: Equatable, Sendable {
        let route: WatchActivityRoute
        let count: Int
        let positions: [WatchLoopTiming.Position: Int]
        /// the phone ran no cycle for the reading, or has not yet
        let withoutCycle: Int
        /// from the cycle's start to the arrival
        let lag: WatchFeedStatistics.Spread?

        /// percent of the samples with a cycle; nil without any
        func share(_ position: WatchLoopTiming.Position) -> Int? {
            let matched = count - withoutCycle
            guard matched > 0 else { return nil }
            return Int((Double(positions[position] ?? 0) / Double(matched) * 100).rounded())
        }
    }

    /// only routes with samples
    let routes: [RouteStats]
    /// cycles on a new reading
    let cycles: Int
    /// those that started without a sample taken within `freshFor`, of any wake
    let cyclesWithoutFreshSample: Int

    init(arrivals: [WatchActivityArrival], cycles: [WatchLoopCycle], now: Date, period: TimeInterval = .hours(24)) {
        // samples from before the first recorded cycle have nothing to be compared with
        let start = max(now.addingTimeInterval(-period), cycles.first?.startedAt ?? .distantFuture)
        let firstCycles = WatchLoopTiming.firstCycles(cycles)
        let samples = arrivals.filter {
            $0.wake == WatchWakeKind.bluetooth.rawValue && $0.sampleAt >= start && $0.arrivedAt <= now
        }
        routes = WatchActivityRoute.allCases.compactMap { route in
            let sent = samples.filter { Self.route(of: $0) == route }
            guard !sent.isEmpty else { return nil }
            let timings = sent.compactMap { arrival in
                WatchLoopTiming.cycle(forSampleAt: arrival.sampleAt, in: firstCycles)
                    .map { WatchLoopTiming(arrivedAt: arrival.arrivedAt, cycle: $0) }
            }
            return RouteStats(
                route: route,
                count: sent.count,
                positions: timings.reduce(into: [:]) { $0[$1.position, default: 0] += 1 },
                withoutCycle: sent.count - timings.count,
                lag: WatchFeedStatistics.Spread(timings.map(\.lag))
            )
        }

        let recent = firstCycles.filter { $0.startedAt >= start && $0.startedAt <= now }
        let candidates = arrivals.filter { $0.sampleAt >= start.addingTimeInterval(-Self.freshFor) }
        self.cycles = recent.count
        cyclesWithoutFreshSample = recent.filter { cycle in
            !candidates.contains {
                $0.arrivedAt <= cycle.startedAt && cycle.startedAt.timeIntervalSince($0.sampleAt) < Self.freshFor
            }
        }.count
    }

    /// The transport that brought it decides; the watch's own word tells a failed direct send from a plain queued one.
    static func route(of arrival: WatchActivityArrival) -> WatchActivityRoute {
        guard arrival.transport != .message else { return .direct }
        return arrival.route == WatchActivityRoute.queuedAfterFailure.rawValue ? .queuedAfterFailure : .queued
    }
}

/// The phone's store of the activity samples the watch app sends: in memory only, never an input to dosing.
/// Thread-safe; readers ask for the latest heart rate, recent steps and freshness without knowing the transport.
/// Each new sample also goes to `AppCoordinator.watchActivity` for display, and its arrival (no values) to
/// `WatchActivityArrivalStore`. The times of the loop's cycles go to `WatchLoopCycleStore` beside it.
final class WatchActivityFeed: LifetimeOwner {
    private struct State: Sendable {
        var history = WatchActivityHistory()
        var arrivals: WatchActivityArrivalLog
        var cycles: WatchLoopCycleLog
    }

    let lifetime = CancelBag()

    private let state: OSAllocatedUnfairLock<State>
    private let appCoordinator: AppCoordinator
    /// thread-safe
    private nonisolated(unsafe) let defaults: UserDefaults

    init(appCoordinator: AppCoordinator, defaults: UserDefaults = .standard) {
        self.appCoordinator = appCoordinator
        self.defaults = defaults
        state = OSAllocatedUnfairLock(initialState: State(
            arrivals: WatchActivityArrivalStore.load(from: defaults),
            cycles: WatchLoopCycleStore.load(from: defaults)
        ))
        // stamped as the loop publishes, stored later, so the loop does not wait for the store
        let changes = appCoordinator.isLooping.dropFirst().map { [glucose = appCoordinator.glucoseRaw] isLooping in
            LoopChange(
                isLooping: isLooping,
                at: Date(),
                // newest -> oldest
                readingAt: isLooping ? glucose.value.first { $0.type != GlucoseType.manual.rawValue }?.dateString : nil
            )
        }
        observe(changes) { me, change in me.loopChanged(change) }
    }

    private struct LoopChange: Sendable {
        let isLooping: Bool
        let at: Date
        let readingAt: Date?
    }

    private func loopChanged(_ change: LoopChange) {
        state.withLock { state in
            if change.isLooping {
                state.cycles.started(at: change.at, readingAt: change.readingAt)
            } else {
                guard state.cycles.ended(at: change.at) else { return }
            }
            WatchLoopCycleStore.save(state.cycles, to: defaults)
        }
    }

    /// A WatchConnectivity payload; ignored without a decodable sample.
    /// - Returns: the decoded sample
    @discardableResult func receive(
        _ payload: [String: Any],
        transport: WatchActivityTransport,
        now: Date = Date()
    ) -> WatchActivitySample? {
        guard let data = payload[WatchActivitySample.transferKey] as? Data else { return nil }
        guard let sample = WatchActivitySample.decoded(from: data) else {
            debug(.service, "Activity sample from the watch not decodable (\(data.count) bytes)")
            return nil
        }
        receive(sample, transport: transport, now: now)
        return sample
    }

    func receive(_ sample: WatchActivitySample, transport: WatchActivityTransport, now: Date = Date()) {
        // published under the lock, so concurrent deliveries cannot publish out of order
        state.withLock { state in
            guard state.history.insert(sample, now: now) else { return }
            self.appCoordinator.watchActivity.send(state.history)
            let arrival = WatchActivityArrival(
                arrivedAt: now,
                sampleAt: sample.timestamp,
                source: sample.source.rawValue,
                transport: transport,
                wake: sample.wake,
                launched: sample.launched,
                refreshPreferredAt: sample.refreshPreferredDate,
                refreshChain: sample.refreshChain,
                lastPull: sample.lastPull,
                heartRateCount: sample.heartRates?.count,
                route: sample.route
            )
            guard state.arrivals.record(arrival) else { return }
            WatchActivityArrivalStore.save(state.arrivals, to: defaults)
        }
    }

    func history(now: Date = Date()) -> WatchActivityHistory {
        state.withLock { state in
            state.history.prune(now: now)
            return state.history
        }
    }

    /// the newest heart rate while fresh
    func heartRate(now: Date = Date()) -> WatchHeartRate? {
        history(now: now).heartRate(now: now)
    }

    /// every measurement at or after `date`, oldest first
    func heartRateSamples(since date: Date, now: Date = Date()) -> [WatchHeartRate] {
        history(now: now).heartRateSamples(since: date)
    }

    func steps(inLast window: TimeInterval, now: Date = Date()) -> WatchStepWindow? {
        history(now: now).steps(inLast: window, now: now)
    }

    func isFresh(now: Date = Date()) -> Bool {
        history(now: now).isFresh(now: now)
    }
}

/// The feed's statistics over a period: per hour of the day (local), and over the whole period. Times and kinds only.
struct WatchFeedStatistics: Equatable, Sendable {
    /// label of samples without a wake kind (older watch apps)
    static let unknownWake = "unknown"

    struct Hour: Equatable, Sendable {
        let hour: Int
        /// wakes by `WatchWakeKind` raw value
        var wakes: [String: Int] = [:]
        /// between consecutive contacts, by the hour the later one fell in
        var gaps: [TimeInterval] = []
        /// pushes by `ComplicationPushGate.PushReason` raw value
        var pushes: [String: Int] = [:]
        /// heart-rate measurements per wake that sent a batch
        var heartRateCounts: [Int] = []
        /// scheduled refreshes that ran in the hour: from the time requested to when they ran
        var refreshDelays: [TimeInterval] = []

        var medianGap: TimeInterval? { WatchActivityArrivalLog.median(gaps) }
        var medianHeartRateCount: Double? { WatchActivityArrivalLog.median(heartRateCounts.map(Double.init)) }
        var longestGap: TimeInterval? { gaps.max() }
        var medianRefreshDelay: TimeInterval? { WatchActivityArrivalLog.median(refreshDelays) }
        var isEmpty: Bool { wakes.isEmpty && gaps.isEmpty && pushes.isEmpty }
    }

    struct Spread: Equatable, Sendable {
        let count: Int
        let median: TimeInterval
        let p90: TimeInterval
        let max: TimeInterval

        init?(_ values: [TimeInterval]) {
            guard let median = WatchActivityArrivalLog.median(values),
                  let p90 = WatchFeedStatistics.percentile(values, 0.9),
                  let max = values.max() else { return nil }
            count = values.count
            self.median = median
            self.p90 = p90
            self.max = max
        }
    }

    /// 0 to 23
    let hours: [Hour]
    /// contacts (activity samples) in the period
    let contacts: Int
    /// between consecutive contacts
    let gaps: Spread?
    /// scheduled refreshes: from the date requested to when they ran
    let refreshDelay: Spread?
    /// the same by place in the chain: "0", "1" (asked 10 minutes ahead), "fallback" (30), "unknown" (older watch)
    let refreshDelayByChain: [String: Spread]
    /// pulls that finished in the period, each once
    let pulls: Int
    let pullsReplied: Int
    let pullsReloaded: Int
    let pushesByReason: [String: Int]
    /// budgeted pushes in the period
    let pushes: Int
    /// the fewest transfers left after a push in the period
    let lowestRemaining: Int?

    init(
        arrivals: [WatchActivityArrival],
        pushes: [ComplicationPushRecord],
        now: Date,
        period: TimeInterval,
        calendar: Calendar
    ) {
        let start = now.addingTimeInterval(-period)
        func inPeriod(_ date: Date) -> Bool { date >= start && date <= now }
        var hours = (0 ..< 24).map { Hour(hour: $0) }
        func hour(_ date: Date) -> Int { calendar.component(.hour, from: date) }

        let samples = arrivals.filter { inPeriod($0.sampleAt) }.sorted { $0.sampleAt < $1.sampleAt }
        for arrival in samples {
            hours[hour(arrival.sampleAt)].wakes[arrival.wake ?? Self.unknownWake, default: 0] += 1
            if let count = arrival.heartRateCount {
                hours[hour(arrival.sampleAt)].heartRateCounts.append(count)
            }
        }
        var gaps: [TimeInterval] = []
        for (earlier, later) in zip(samples, samples.dropFirst()) {
            let gap = later.sampleAt.timeIntervalSince(earlier.sampleAt)
            gaps.append(gap)
            hours[hour(later.sampleAt)].gaps.append(gap)
        }

        let refreshes = samples.filter { $0.wake == WatchWakeKind.refresh.rawValue }
        let delays = refreshes.compactMap(\.refreshDelay)
        var delaysByChain: [String: [TimeInterval]] = [:]
        for refresh in refreshes {
            guard let delay = refresh.refreshDelay else { continue }
            hours[hour(refresh.sampleAt)].refreshDelays.append(delay)
            delaysByChain[Self.chainLabel(refresh.refreshChain), default: []].append(delay)
        }
        var pulls: [Date: WatchPullOutcome] = [:]
        for pull in arrivals.compactMap(\.lastPull) where inPeriod(pull.at) {
            pulls[pull.at] = pull
        }

        let periodPushes = pushes.filter { inPeriod($0.at) }
        var byReason: [String: Int] = [:]
        for push in periodPushes {
            byReason[push.reason, default: 0] += 1
            hours[hour(push.at)].pushes[push.reason, default: 0] += 1
        }

        self.hours = hours
        contacts = samples.count
        self.gaps = Spread(gaps)
        refreshDelay = Spread(delays)
        refreshDelayByChain = delaysByChain.compactMapValues { Spread($0) }
        self.pulls = pulls.count
        pullsReplied = pulls.values.filter(\.replied).count
        pullsReloaded = pulls.values.filter { $0.reloaded == true }.count
        pushesByReason = byReason
        self.pushes = periodPushes.count
        lowestRemaining = periodPushes.map(\.remainingAfter).min()
    }

    /// "0" and "1" ask 10 minutes ahead, later ones are fallbacks
    static func chainLabel(_ position: Int?) -> String {
        guard let position else { return unknownWake }
        return position < WatchRefreshSchedule.refreshesBeforeFallback ? "\(position)" : "fallback"
    }

    /// nearest rank: the smallest value with at least `fraction` of the values at or below it
    static func percentile(_ values: [TimeInterval], _ fraction: Double) -> TimeInterval? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let rank = Int((fraction * Double(sorted.count)).rounded(.up))
        return sorted[min(max(rank, 1), sorted.count) - 1]
    }
}

/// The raw arrival and push records as CSV, for analysis off the device: times, kinds and counts only.
enum WatchFeedExport {
    static let header = [
        "record", "time", "sample_time", "source", "transport", "wake", "launched", "refresh_requested_for", "refresh_chain",
        "pull_time", "pull_replied", "pull_seconds", "pull_reloaded", "heart_rate_count", "push_reason",
        "remaining_after", "seconds_since_contact", "route", "cycle_start", "cycle_position", "cycle_lag_seconds",
        "cycle_end"
    ].joined(separator: ",")

    /// One line per record, arrivals, pushes, then loop cycles, each oldest first; dates in ISO 8601 UTC, empty when
    /// unknown. The cycle columns of an arrival are those of the cycle for the same reading, for sensor wakes only; a
    /// cycle's `sample_time` is the time of its reading.
    static func csv(
        arrivals: [WatchActivityArrival],
        pushes: [ComplicationPushRecord],
        cycles: [WatchLoopCycle] = []
    ) -> String {
        let firstCycles = WatchLoopTiming.firstCycles(cycles)
        let formatter = ISO8601DateFormatter()
        func date(_ date: Date?) -> String { date.map(formatter.string(from:)) ?? "" }
        func flag(_ value: Bool?) -> String { value.map { $0 ? "1" : "0" } ?? "" }
        func seconds(_ value: TimeInterval?) -> String { value.map { String(format: "%.1f", $0) } ?? "" }

        let arrivalLines = arrivals.sorted { $0.arrivedAt < $1.arrivedAt }.map { arrival in
            let cycle = arrival.wake == WatchWakeKind.bluetooth.rawValue ?
                WatchLoopTiming.cycle(forSampleAt: arrival.sampleAt, in: firstCycles) : nil
            let timing = cycle.map { WatchLoopTiming(arrivedAt: arrival.arrivedAt, cycle: $0) }
            return [
                "arrival", date(arrival.arrivedAt), date(arrival.sampleAt), arrival.source, arrival.transport.rawValue,
                arrival.wake ?? "", flag(arrival.launched), date(arrival.refreshPreferredAt),
                arrival.refreshChain.map { "\($0)" } ?? "",
                date(arrival.lastPull?.at), flag(arrival.lastPull?.replied), seconds(arrival.lastPull?.duration),
                flag(arrival.lastPull?.reloaded), arrival.heartRateCount.map { "\($0)" } ?? "", "", "", "",
                arrival.route ?? "", date(cycle?.startedAt), timing?.position.rawValue ?? "", seconds(timing?.lag),
                date(cycle?.endedAt)
            ].map(field).joined(separator: ",")
        }
        let pushLines = pushes.sorted { $0.at < $1.at }.map { push in
            [
                "push", date(push.at), "", "", "", "", "", "", "", "", "", "", "", "", push.reason, "\(push.remainingAfter)",
                seconds(push.sinceContact), "", "", "", "", ""
            ].map(field).joined(separator: ",")
        }
        let cycleLines = cycles.map { cycle in
            (
                ["cycle", date(cycle.startedAt), date(cycle.readingAt)] + Array(repeating: "", count: 15) +
                    [date(cycle.startedAt), "", "", date(cycle.endedAt)]
            ).joined(separator: ",")
        }
        return ([header] + arrivalLines + pushLines + cycleLines).joined(separator: "\n") + "\n"
    }

    /// quoted when it holds a comma, a quote or a line break (a tag from another build)
    private static func field(_ value: String) -> String {
        guard value.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
