import Foundation

// Workout types and metrics shared by the watch app and the phone app.

/// Activity types the watch app offers, in list order.
enum WorkoutActivity: String, CaseIterable, Codable, Identifiable, Sendable {
    case walk
    case run
    case indoorRun
    case cycle
    case indoorCycle
    case hike
    case poolSwim
    case openWaterSwim
    case strength
    case other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .walk: return "Walk"
        case .run: return "Outdoor run"
        case .indoorRun: return "Indoor run"
        case .cycle: return "Outdoor cycle"
        case .indoorCycle: return "Indoor cycle"
        case .hike: return "Hike"
        case .poolSwim: return "Pool swim"
        case .openWaterSwim: return "Open water swim"
        case .strength: return "Strength"
        case .other: return "Other"
        }
    }

    /// SF Symbol
    var symbolName: String {
        switch self {
        case .walk: return "figure.walk"
        case .indoorRun,
             .run: return "figure.run"
        case .cycle: return "figure.outdoor.cycle"
        case .indoorCycle: return "figure.indoor.cycle"
        case .hike: return "figure.hiking"
        case .poolSwim: return "figure.pool.swim"
        case .openWaterSwim: return "figure.open.water.swim"
        case .strength: return "figure.strengthtraining.traditional"
        case .other: return "figure.mixed.cardio"
        }
    }

    /// nil: neither indoor nor outdoor
    var isOutdoor: Bool? {
        switch self {
        case .cycle,
             .hike,
             .openWaterSwim,
             .run,
             .walk: return true
        case .indoorCycle,
             .indoorRun,
             .poolSwim,
             .strength: return false
        case .other: return nil
        }
    }

    /// nil when the type is not a swim
    var swimmingLocation: WorkoutSwimmingLocation? {
        switch self {
        case .poolSwim: return .pool
        case .openWaterSwim: return .openWater
        default: return nil
        }
    }

    /// nil when the type does not show a distance; an indoor ride measures none
    var distance: WorkoutDistanceKind? {
        switch self {
        case .hike,
             .indoorRun,
             .run,
             .walk: return .walkingRunning
        case .cycle: return .cycling
        case .openWaterSwim,
             .poolSwim: return .swimming
        case .indoorCycle,
             .other,
             .strength: return nil
        }
    }

    /// pace or speed, nil when the type shows neither
    var rateMetric: WorkoutMetric? {
        switch self {
        case .hike,
             .indoorRun,
             .run,
             .walk: return .pace
        case .cycle: return .speed
        case .indoorCycle,
             .openWaterSwim,
             .other,
             .poolSwim,
             .strength: return nil
        }
    }

    /// steps mean nothing in the water
    var showsSteps: Bool { swimmingLocation == nil }

    /// the third metric of the session's first screen: the distance, or the energy for types without one
    var primaryMetric: WorkoutMetric {
        distance != nil ? .distance : .activeEnergy
    }

    static let lastUsedKey = "workoutLastActivity"

    /// the type list's order: the last one started first
    static func ordered(lastUsed: WorkoutActivity?) -> [WorkoutActivity] {
        guard let lastUsed else { return allCases }
        return [lastUsed] + allCases.filter { $0 != lastUsed }
    }

    static func lastUsed(in defaults: UserDefaults = .standard) -> WorkoutActivity? {
        defaults.string(forKey: lastUsedKey).flatMap(WorkoutActivity.init(rawValue:))
    }

    func storeAsLastUsed(in defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.lastUsedKey)
    }

    /// tiles of the summary in reading order; heart rate is the average
    var summaryMetrics: [WorkoutMetric] {
        var metrics: [WorkoutMetric] = [.elapsed]
        if distance != nil { metrics.append(.distance) }
        if let rateMetric { metrics.append(rateMetric) }
        metrics.append(.activeEnergy)
        if showsSteps { metrics.append(.steps) }
        metrics.append(.heartRate)
        return metrics
    }
}

enum WorkoutSwimmingLocation: Sendable {
    case pool
    case openWater
}

/// Lap length of a pool swim; the last one chosen is kept in the watch's UserDefaults.
enum WorkoutPoolLength: String, CaseIterable, Identifiable, Sendable {
    case meters25
    case meters50
    case yards25

    static let defaultsKey = "workoutPoolLength"
    static let standard = WorkoutPoolLength.meters25

    var id: String { rawValue }

    /// in `isYards` units
    var length: Double {
        switch self {
        case .meters25,
             .yards25: return 25
        case .meters50: return 50
        }
    }

    var isYards: Bool { self == .yards25 }

    var title: String {
        switch self {
        case .meters25: return "25 m"
        case .meters50: return "50 m"
        case .yards25: return "25 yd"
        }
    }

    /// the last one chosen first
    static func ordered(last: WorkoutPoolLength?) -> [WorkoutPoolLength] {
        guard let last else { return allCases }
        return [last] + allCases.filter { $0 != last }
    }

    static func stored(in defaults: UserDefaults = .standard) -> WorkoutPoolLength? {
        defaults.string(forKey: defaultsKey).flatMap(WorkoutPoolLength.init(rawValue:))
    }

    func store(in defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }
}

enum WorkoutDistanceKind: Sendable {
    case walkingRunning
    case cycling
    case swimming
}

enum WorkoutMetric: String, CaseIterable, Identifiable, Sendable {
    case elapsed
    case heartRate
    case distance
    case pace
    case speed
    case activeEnergy
    case steps

    var id: String { rawValue }
}

/// Live values of a session; each is nil until its first sample arrives.
struct WorkoutMetrics: Equatable, Codable, Sendable {
    /// latest, beats per minute
    var heartRate: Double?
    /// kcal since the start
    var activeEnergy: Double?
    /// metres since the start
    var distance: Double?
    /// since the start
    var steps: Double?
    /// workout time (pauses excluded) when these values were collected; pace and speed are averages over it
    var elapsed: TimeInterval = 0

    static let empty = WorkoutMetrics()
}

/// Health types a session reads. The swimming distance only for swims: an Action-button start, which cannot show
/// the authorization sheet, must not depend on a type that was added later and never asked for.
enum WorkoutHealthRead: CaseIterable, Sendable {
    case heartRate
    case activeEnergy
    case distanceWalkingRunning
    case distanceCycling
    case distanceSwimming
    case stepCount

    static func types(for activity: WorkoutActivity) -> Set<WorkoutHealthRead> {
        var types = Set(allCases)
        if activity.swimmingLocation == nil { types.remove(.distanceSwimming) }
        return types
    }
}

/// Session phase as the phone sees it.
enum WorkoutSamplePhase: String, Codable, Sendable {
    case running
    case paused
    case ended
}

/// The state of the watch's workout session at one moment, sent to the phone.
/// Only `timestamp` is required when decoding: an unknown activity reads as `.other`, an unknown or
/// missing phase as `.running` (a sample that stops coming goes stale on the phone), missing metrics as nil.
struct WorkoutSample: Equatable, Sendable {
    /// when the watch took the sample
    var timestamp: Date
    var activity: WorkoutActivity
    var phase: WorkoutSamplePhase
    /// latest, beats per minute
    var heartRate: Double?
    /// since the start of the session
    var steps: Double?
    /// kcal since the start
    var activeEnergy: Double?
    /// metres since the start
    var distance: Double?
    /// workout time, pauses excluded
    var elapsed: TimeInterval

    init(
        timestamp: Date,
        activity: WorkoutActivity,
        phase: WorkoutSamplePhase,
        heartRate: Double? = nil,
        steps: Double? = nil,
        activeEnergy: Double? = nil,
        distance: Double? = nil,
        elapsed: TimeInterval = 0
    ) {
        self.timestamp = timestamp
        self.activity = activity
        self.phase = phase
        self.heartRate = heartRate
        self.steps = steps
        self.activeEnergy = activeEnergy
        self.distance = distance
        self.elapsed = elapsed
    }

    init(timestamp: Date, activity: WorkoutActivity, phase: WorkoutSamplePhase, metrics: WorkoutMetrics, elapsed: TimeInterval) {
        self.init(
            timestamp: timestamp,
            activity: activity,
            phase: phase,
            heartRate: metrics.heartRate,
            steps: metrics.steps,
            activeEnergy: metrics.activeEnergy,
            distance: metrics.distance,
            elapsed: elapsed
        )
    }

    /// key of the sample in WatchConnectivity messages and the application context
    static let transferKey = "workout"

    func encoded() -> Data? {
        try? JSONEncoder().encode(self)
    }

    static func decoded(from data: Data) -> WorkoutSample? {
        try? JSONDecoder().decode(WorkoutSample.self, from: data)
    }
}

extension WorkoutSample: Codable {
    private enum CodingKeys: String, CodingKey {
        case timestamp
        case activity
        case phase
        case heartRate
        case steps
        case activeEnergy
        case distance
        case elapsed
    }

    /// The timestamp is seconds since the reference date (2001-01-01 UTC), Date's own representation: it round-trips
    /// exactly, which de-duplication by timestamp relies on, and does not depend on the coders' date strategies.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        timestamp = try Date(timeIntervalSinceReferenceDate: container.decode(Double.self, forKey: .timestamp))
        let activity = try? container.decodeIfPresent(String.self, forKey: .activity)
        self.activity = activity.flatMap(WorkoutActivity.init(rawValue:)) ?? .other
        let phase = try? container.decodeIfPresent(String.self, forKey: .phase)
        self.phase = phase.flatMap(WorkoutSamplePhase.init(rawValue:)) ?? .running
        heartRate = Self.number(container, .heartRate)
        steps = Self.number(container, .steps)
        activeEnergy = Self.number(container, .activeEnergy)
        distance = Self.number(container, .distance)
        elapsed = Self.number(container, .elapsed) ?? 0
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(timestamp.timeIntervalSinceReferenceDate, forKey: .timestamp)
        try container.encode(activity.rawValue, forKey: .activity)
        try container.encode(phase.rawValue, forKey: .phase)
        // JSON cannot hold non-finite numbers: they are left out rather than failing the sample
        try container.encodeIfPresent(Self.finite(heartRate), forKey: .heartRate)
        try container.encodeIfPresent(Self.finite(steps), forKey: .steps)
        try container.encodeIfPresent(Self.finite(activeEnergy), forKey: .activeEnergy)
        try container.encodeIfPresent(Self.finite(distance), forKey: .distance)
        try container.encode(Self.finite(elapsed) ?? 0, forKey: .elapsed)
    }

    private static func finite(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return value
    }

    /// nil when missing, of another type, or not finite
    private static func number(_ container: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Double? {
        guard let value = try? container.decodeIfPresent(Double.self, forKey: key), value.isFinite else { return nil }
        return value
    }
}

enum WorkoutPhase: Equatable, Sendable {
    case idle
    /// authorization and session start in progress
    case starting
    case running
    case paused
    /// the session ended; saving or discarding the workout
    case ending

    /// the session records: running or paused
    var isRecording: Bool {
        switch self {
        case .paused,
             .running: return true
        case .ending,
             .idle,
             .starting: return false
        }
    }

    /// running, paused or ending: the workout screen shows
    var isSessionActive: Bool {
        self == .ending || isRecording
    }
}

/// A choice of the session's end confirmation.
enum WorkoutEndChoice: Hashable, Sendable {
    /// saved to Health or discarded by the setting
    case end
    /// a workout recorded with the save setting off, saved this once
    case endAndSave

    var title: String {
        switch self {
        case .end: return "End"
        case .endAndSave: return "End and save to Health"
        }
    }
}

/// Whether an ended session goes to Health, and what its end confirmation offers. A workout is recorded either way;
/// with the save setting off it is discarded unless saved this once.
enum WorkoutHealthSave {
    /// - Parameters:
    ///   - activity: the session's; nil follows the setting
    ///   - savesThisOne: chosen at the end
    static func saves(_: WorkoutActivity?, setting: Bool, savesThisOne: Bool) -> Bool {
        setting || savesThisOne
    }

    /// a workout with the setting off may be saved this once
    static func offersSave(_: WorkoutActivity, setting: Bool) -> Bool {
        !setting
    }

    /// the end confirmation's buttons, the plain end first
    static func endChoices(_ activity: WorkoutActivity, setting: Bool) -> [WorkoutEndChoice] {
        offersSave(activity, setting: setting) ? [.end, .endAndSave] : [.end]
    }

    /// the controls' line under the buttons
    static func note(_: WorkoutActivity, setting: Bool) -> String {
        setting ? "Saved to Health when it ends" : "Saved to Health only if you choose at the end"
    }
}

/// Feedback when a session starts or stops.
enum WorkoutHaptic: Equatable, Sendable {
    case start
    case stop

    /// Started or resumed: start; paused or ending: stop. A recovered session plays none.
    init?(from old: WorkoutPhase, to new: WorkoutPhase) {
        switch (old, new) {
        case (.paused, .running),
             (.starting, .running):
            self = .start
        case (.paused, .ending),
             (.running, .ending),
             (.running, .paused):
            self = .stop
        default:
            return nil
        }
    }
}

/// The app's root view: the pages without a session, the session's own pages with one.
enum WatchRoot: Equatable, Sendable {
    /// `WatchPage`
    case idle
    /// `WorkoutSessionPage`, while a session runs, is paused or ends
    case session

    init(phase: WorkoutPhase) {
        self = phase.isSessionActive ? .session : .idle
    }

    /// the last session's summary covers the pages once the session is over, until it is dismissed
    static func showsSummary(phase: WorkoutPhase, hasSummary: Bool) -> Bool {
        phase == .idle && hasSummary
    }
}

/// What the main page shows.
enum MainPageContent: Equatable, Sendable {
    /// the classic main screen: header, IOB/COB row, action buttons
    case classic
    /// IOB/COB and glucose, the chart, the display items and the loop status
    case chart

    /// - Parameter showsChart: the chart setting is on and there are readings to draw
    init(showsChart: Bool) {
        self = showsChart ? .chart : .classic
    }

    var showsActionButtons: Bool { self == .classic }
}

/// Pages of the session root, left to right.
enum WorkoutSessionPage: Hashable, CaseIterable, Sendable {
    /// pause or resume, end, Water Lock and the treatments
    case controls
    /// `WorkoutMetricsPage`
    case metrics
    case nowPlaying

    /// A session opens on the metrics, and pausing, resuming or ending (from the controls, the Action button or
    /// the side buttons) returns to them.
    static func selection(
        _ selected: WorkoutSessionPage,
        from old: WorkoutPhase,
        to new: WorkoutPhase
    ) -> WorkoutSessionPage {
        guard old != new else { return selected }
        let started = new.isRecording && !old.isSessionActive
        let pausedOrResumed = old.isRecording && new.isRecording
        return started || pausedOrResumed || new == .ending ? .metrics : selected
    }
}

/// Screens of the session's metrics page, top to bottom, stepped with the crown. Each starts with the same glucose
/// row and status line.
enum WorkoutMetricsPage: Hashable, CaseIterable, Sendable {
    /// the elapsed time, heart rate and the type's primary metric
    case now
    /// the glucose chart with the forecast
    case chart
    /// pace or speed, steps and energy as the type has them, without the primary metric
    case more

    /// Sizes are drawn for a 41 mm screen, 176 points wide, and scale with the screen's width.
    static func scale(screenWidth: CGFloat) -> CGFloat {
        min(1.2, max(0.9, screenWidth / 176))
    }

    func metrics(for activity: WorkoutActivity) -> [WorkoutMetric] {
        switch self {
        case .now:
            return [.elapsed, .heartRate, activity.primaryMetric]
        case .chart:
            return []
        case .more:
            var metrics: [WorkoutMetric] = []
            if let rate = activity.rateMetric { metrics.append(rate) }
            if activity.showsSteps { metrics.append(.steps) }
            metrics.append(.activeEnergy)
            return metrics.filter { $0 != activity.primaryMetric }
        }
    }

    /// A screen's top inset: the room between the page's top and the window's safe-area top (the clock), so a pager
    /// nested in another pager does not add the inset twice; never more than the page's own inset where it reports one.
    /// - Parameter room: the window's safe-area top less the page's top, both global; nil until measured
    static func topInset(pageInset: CGFloat, room: CGFloat?) -> CGFloat {
        guard let room else { return pageInset }
        let fromWindow = max(0, room)
        return pageInset > 0 ? min(pageInset, fromWindow) : fromWindow
    }
}

/// Type sizes of the session's metric screens. Each size comes from the room under the glucose header and the number
/// of lines, then the width limits it; captions and lines are never dropped for the normal sizes.
enum WorkoutMetricsFit {
    /// a value line's height per point of its type: digits have no descenders, so lines sit closer than the font's
    static let lineHeight: CGFloat = 1
    static let maximumSize: CGFloat = 44
    /// a guard only: the screens' heights keep the sizes well above it
    static let minimumSize: CGFloat = 12
    /// below this the captions give their room to the values
    static let captionMinimumSize: CGFloat = 20
    /// the heart rate and the primary metric, per point of the elapsed time
    static let secondaryRatio: CGFloat = 0.88
    /// the heart rate shrinks to this share of the elapsed time before the time shrinks
    static let minimumHeartRateRatio: CGFloat = 0.6
    /// a unit, per point of its value
    static let unitRatio: CGFloat = 0.5
    /// between a value and its unit, per point of the value
    static let unitSpacing: CGFloat = 0.1
    /// the least between the elapsed time and the heart rate, per point of the time
    static let rowSpacing: CGFloat = 0.2
    /// the most added between lines from room left over, per point of the lines' type
    static let maximumLineSpacing: CGFloat = 0.3

    /// the elapsed time's widest form at its length, so its size changes only when the hours appear
    static func timeTemplate(elapsed: TimeInterval) -> String {
        elapsed >= 3600 ? "0:00:00" : "00:00"
    }

    static func spacing(slack: CGFloat, lines: Int, size: CGFloat) -> CGFloat {
        guard lines > 1 else { return 0 }
        return max(0, min(slack / CGFloat(lines), maximumLineSpacing * size))
    }
}

/// The first metrics screen: the elapsed time with the heart rate beside it, then the type's primary metric. The
/// heart rate's unit goes first, then the heart rate shrinks, and only then the time.
struct WorkoutNowFit: Equatable, Sendable {
    let timeSize: CGFloat
    let heartRateSize: CGFloat
    let showsHeartRateUnit: Bool
    let primarySize: CGFloat
    /// between the two rows
    let spacing: CGFloat

    init(timeSize: CGFloat, heartRateSize: CGFloat, showsHeartRateUnit: Bool, primarySize: CGFloat, spacing: CGFloat) {
        self.timeSize = timeSize
        self.heartRateSize = heartRateSize
        self.showsHeartRateUnit = showsHeartRateUnit
        self.primarySize = primarySize
        self.spacing = spacing
    }

    /// Widths are per point of type, zero until measured (then they do not limit).
    /// - Parameters:
    ///   - time: the elapsed time
    ///   - heartRate: the heart symbol, the space and the value, per point of the heart rate's size
    ///   - heartRateUnit: the space and the unit, per point of the heart rate's size
    ///   - primary: the primary metric's value, the space and the unit
    init(width: CGFloat, height: CGFloat, time: CGFloat, heartRate: CGFloat, heartRateUnit: CGFloat, primary: CGFloat) {
        typealias Fit = WorkoutMetricsFit
        let base = max(Fit.minimumSize, min(Fit.maximumSize, height / (Fit.lineHeight * (1 + Fit.secondaryRatio))))
        // the time with the least space after it
        let timeRoom = time + Fit.rowSpacing
        var timeSize = time > 0 ? min(base, width / time) : base
        var heartRateSize = timeSize * Fit.secondaryRatio
        var showsUnit = true
        if timeSize * timeRoom + heartRateSize * (heartRate + heartRateUnit) > width {
            showsUnit = false
            if timeSize * timeRoom + heartRateSize * heartRate > width {
                heartRateSize = heartRate > 0 ? (width - timeSize * timeRoom) / heartRate : heartRateSize
                if heartRateSize < Fit.minimumHeartRateRatio * timeSize {
                    timeSize = width / (timeRoom + Fit.minimumHeartRateRatio * heartRate)
                    heartRateSize = Fit.minimumHeartRateRatio * timeSize
                }
            }
        }
        let rowOne = max(timeSize, heartRateSize) * Fit.lineHeight
        // from the height alone, so the primary metric keeps its size when the hours appear
        let primarySize = max(
            Fit.minimumSize,
            min(
                Fit.secondaryRatio * base,
                primary > 0 ? width / primary : .greatestFiniteMagnitude,
                max(0, height - rowOne) / Fit.lineHeight
            )
        )
        self.init(
            timeSize: timeSize,
            heartRateSize: heartRateSize,
            showsHeartRateUnit: showsUnit,
            primarySize: primarySize,
            spacing: Fit.spacing(slack: height - rowOne - primarySize * Fit.lineHeight, lines: 2, size: primarySize)
        )
    }
}

/// The third metrics screen: one size for every line, a caption under the values that need one. The captions give
/// their room to the values only where the size with them would fall below `captionMinimumSize`.
struct WorkoutMetricLinesFit: Equatable, Sendable {
    let size: CGFloat
    let showsCaptions: Bool
    /// between the lines
    let spacing: CGFloat

    init(size: CGFloat, showsCaptions: Bool, spacing: CGFloat) {
        self.size = size
        self.showsCaptions = showsCaptions
        self.spacing = spacing
    }

    /// - Parameters:
    ///   - widths: each line's value, space and unit per point of type, zero until measured (then it does not limit)
    ///   - captions: how many of the lines have a caption
    ///   - captionHeight: a caption's line, in points
    init(width: CGFloat, height: CGFloat, widths: [CGFloat], captions: Int, captionHeight: CGFloat) {
        typealias Fit = WorkoutMetricsFit
        let lines = max(1, widths.count)
        let widest = widths.max() ?? 0
        let byWidth = widest > 0 ? width / widest : .greatestFiniteMagnitude
        func fitted(captionRoom: CGFloat) -> CGFloat {
            min(Fit.maximumSize, byWidth, max(0, height - captionRoom) / (CGFloat(lines) * Fit.lineHeight))
        }
        let captionRoom = CGFloat(captions) * captionHeight
        let withCaptions = fitted(captionRoom: captionRoom)
        // dropping them only helps where the height, not the width, limits
        let showsCaptions = captions > 0 && (withCaptions >= Fit.captionMinimumSize || fitted(captionRoom: 0) <= withCaptions)
        let size = max(Fit.minimumSize, showsCaptions ? withCaptions : fitted(captionRoom: 0))
        let used = CGFloat(lines) * Fit.lineHeight * size + (showsCaptions ? captionRoom : 0)
        self.init(
            size: size,
            showsCaptions: showsCaptions,
            spacing: Fit.spacing(slack: height - used, lines: lines, size: size)
        )
    }
}

/// How the session's status line shares its width: the temp target's or override's name truncates first, then the
/// optional parts drop, the latest automatic bolus first, then the basal, then COB; IOB always shows.
struct WorkoutStatusLineFit: Equatable, Sendable {
    /// The parts that drop where the line is too narrow, in the order they stay: the last one drops first.
    enum Part: CaseIterable, Hashable, Sendable {
        case cob
        case basal
        case bolus
    }

    /// zero without a temp target or override
    let chipWidth: CGFloat
    let shown: Set<Part>

    init(chipWidth: CGFloat, shown: Set<Part>) {
        self.chipWidth = chipWidth
        self.shown = shown
    }

    /// - Parameters:
    ///   - chip: from the width with the name truncated to an ellipsis to the full width; nil without one
    ///   - fixed: IOB with the spacing before it
    ///   - parts: the widths of the parts there are; each also takes one spacing
    init(width: CGFloat, chip: ClosedRange<CGFloat>?, fixed: CGFloat, parts: [Part: CGFloat], spacing: CGFloat) {
        let chipSpacing: CGFloat = chip == nil ? 0 : spacing
        func fitted(_ room: CGFloat) -> CGFloat {
            guard let chip else { return 0 }
            return min(chip.upperBound, max(chip.lowerBound, room))
        }
        let present = Part.allCases.filter { parts[$0] != nil }
        for count in stride(from: present.count, to: 0, by: -1) {
            let kept = present.prefix(count)
            let used = kept.reduce(CGFloat(0)) { $0 + (parts[$1] ?? 0) + spacing }
            let room = width - fixed - chipSpacing - used
            if room >= (chip?.lowerBound ?? 0) {
                chipWidth = fitted(room)
                shown = Set(kept)
                return
            }
        }
        chipWidth = fitted(width - fixed - chipSpacing)
        shown = []
    }
}

/// The readings taken during a session, oldest first, for the summary's chart and its low and high.
struct WorkoutGlucoseSpan: Equatable, Sendable {
    struct Point: Equatable, Sendable {
        let date: Date
        /// mg/dL
        let glucose: Int16
    }

    let points: [Point]

    /// - Parameter readings: the snapshot's, in any order
    init(readings: ComplicationSnapshot.Series?, from start: Date?, to end: Date?) {
        guard let readings, let start, let end, start <= end else {
            points = []
            return
        }
        points = zip(readings.dates, readings.values)
            .filter { $0.0 >= start && $0.0 <= end }
            .map { Point(date: $0.0, glucose: $0.1) }
            .sorted { $0.date < $1.date }
    }

    /// mg/dL
    var low: Int16? { points.map(\.glucose).min() }
    /// mg/dL
    var high: Int16? { points.map(\.glucose).max() }

    /// mmol/L with one decimal and "." as the separator, as the glucose value reads
    static func text(_ glucose: Int16, mmol: Bool) -> String {
        guard mmol else { return String(glucose) }
        return String(format: "%.1f", Double(glucose) * 0.0555)
    }
}

/// Glucose as the watch showed it, for the summary.
struct WorkoutGlucoseReading: Equatable, Sendable {
    /// a session started before the first state from the phone takes the first glucose that arrives within this time
    static let lateStartWindow: TimeInterval = 5 * 60

    let glucose: String
    let trend: String?

    init(glucose: String, trend: String?) {
        self.glucose = glucose
        self.trend = trend
    }

    /// nil before the first state from the phone, or when that state has no glucose ("--" from the phone)
    init?(glucose: String, trend: String?, isReceived: Bool) {
        guard isReceived, !glucose.isEmpty, glucose != "?", glucose != "--" else { return nil }
        self.glucose = glucose
        guard let trend, !trend.isEmpty, trend != "?", trend != "--" else {
            self.trend = nil
            return
        }
        self.trend = trend
    }

    static func acceptsLateStart(now: Date, sessionStart: Date) -> Bool {
        let age = now.timeIntervalSince(sessionStart)
        return age >= 0 && age <= lateStartWindow
    }
}

/// A finished session, kept in memory until dismissed.
struct WorkoutSummary: Equatable, Sendable {
    var activity: WorkoutActivity
    /// workout time, pauses excluded
    var duration: TimeInterval
    /// metres
    var distance: Double?
    /// kcal
    var activeEnergy: Double?
    var steps: Double?
    /// beats per minute over the session
    var averageHeartRate: Double?
    var glucoseAtStart: WorkoutGlucoseReading?
    var glucoseAtEnd: WorkoutGlucoseReading?
    var start: Date?
    var end: Date?

    var tiles: [WorkoutMetric] { activity.summaryMetrics }

    /// The values in the form the tiles read: heart rate is the average, pace and speed average over the duration,
    /// and types without a distance have none.
    var metrics: WorkoutMetrics {
        WorkoutMetrics(
            heartRate: averageHeartRate,
            activeEnergy: activeEnergy,
            distance: activity.distance != nil ? distance : nil,
            steps: steps,
            elapsed: duration
        )
    }
}

/// Workout time with pauses excluded.
struct WorkoutClock: Equatable, Sendable {
    private(set) var accumulated: TimeInterval
    /// nil while paused or stopped
    private(set) var runningSince: Date?

    static let stopped = WorkoutClock(accumulated: 0, runningSince: nil)

    init(accumulated: TimeInterval, runningSince: Date?) {
        self.accumulated = max(0, accumulated)
        self.runningSince = runningSince
    }

    var isRunning: Bool { runningSince != nil }

    func elapsed(at date: Date) -> TimeInterval {
        guard let runningSince else { return accumulated }
        return accumulated + max(0, date.timeIntervalSince(runningSince))
    }

    mutating func resume(at date: Date) {
        guard runningSince == nil else { return }
        runningSince = date
    }

    mutating func pause(at date: Date) {
        guard let runningSince else { return }
        accumulated += max(0, date.timeIntervalSince(runningSince))
        self.runningSince = nil
    }
}

/// Vertical pages without a session, top to bottom. All are always there, so a selection change never targets
/// a page that is not in the list.
enum WatchPage: Hashable, CaseIterable, Sendable {
    /// `MainPageContent`
    case main
    /// carbs, temp target or override, bolus
    case treatments
    /// the activity types
    case workouts

    /// The selection after the session's phase changed: back from a session the main page shows, under the
    /// summary. Pausing, resuming and a failed start keep the selection.
    static func selection(_ selected: WatchPage, from old: WorkoutPhase, to new: WorkoutPhase) -> WatchPage {
        let started = new.isRecording && !old.isSessionActive
        let endingBegan = new == .ending && old != .ending
        let ended = old == .ending && new == .idle
        return started || endingBegan || ended ? .main : selected
    }
}

/// The entry screen the action buttons open, as one sheet over the pages: no page owns it, so page changes
/// and redraws of the pages cannot dismiss it.
enum WatchEntryScreen: String, Identifiable, Sendable {
    case carbs
    case tempTargets
    case overrides
    case bolus

    var id: String { rawValue }

    /// From the state's flags; bolus first, so the bolus screen after carbs wins should both be set at once.
    init?(carbs: Bool, tempTargets: Bool, overrides: Bool, bolus: Bool) {
        if bolus {
            self = .bolus
        } else if carbs {
            self = .carbs
        } else if tempTargets {
            self = .tempTargets
        } else if overrides {
            self = .overrides
        } else {
            return nil
        }
    }

    /// The treatments on offer, in the treatments page's order: temp targets or overrides, as chosen on the phone.
    static func available(usesTempTargets: Bool) -> [WatchEntryScreen] {
        [.carbs, usesTempTargets ? .tempTargets : .overrides, .bolus]
    }
}

extension WatchQuickAction {
    var entryScreen: WatchEntryScreen? {
        switch self {
        case .empty: return nil
        case .carbs: return .carbs
        case .bolus: return .bolus
        case .tempTarget: return .tempTargets
        case .override: return .overrides
        }
    }
}

/// The main page's quick-action button; nil without an action or with one that is not on offer.
struct WatchQuickButton: Equatable, Sendable {
    static let diameter: Double = 36
    /// between the page's bottom line and the button
    static let spacing: Double = 6
    static let longPressDuration: Double = 0.5

    let screen: WatchEntryScreen
    let trigger: WatchQuickActionTrigger

    init?(action: WatchQuickAction, trigger: WatchQuickActionTrigger, available: [WatchEntryScreen]) {
        guard let screen = action.entryScreen, available.contains(screen) else { return nil }
        self.screen = screen
        self.trigger = trigger
    }

    /// what the page's bottom line gives up at its trailing end
    static func trailingRoom(for button: WatchQuickButton?) -> Double {
        button == nil ? 0 : diameter + spacing
    }
}

/// A day's step count from one source.
struct DayStepCount: Equatable, Sendable {
    /// start of the day the count belongs to
    let day: Date
    let steps: Int
}

enum TodaySteps {
    /// The pedometer's count when it has one for `today` (a start of day), otherwise Health's;
    /// a count from another day is not shown.
    static func value(pedometer: DayStepCount?, health: DayStepCount?, today: Date) -> Int? {
        if let pedometer, pedometer.day == today { return pedometer.steps }
        if let health, health.day == today { return health.steps }
        return nil
    }
}

/// How often the visible app asks the phone for a new state.
enum WatchStateRequestSchedule {
    static let interval: TimeInterval = 10
    /// wrist down / Always On
    static let reducedInterval: TimeInterval = 60
    /// absorbs timer jitter, so a 10-second tick counts as 10 seconds
    private static let tolerance: TimeInterval = 1

    static func isDue(now: Date, lastRequest: Date?, isLuminanceReduced: Bool) -> Bool {
        guard let lastRequest else { return true }
        let interval = isLuminanceReduced ? reducedInterval : interval
        return now.timeIntervalSince(lastRequest) >= interval - tolerance
    }
}

enum WorkoutDistanceUnit: Sendable {
    case kilometers
    case miles

    /// miles for the US and UK measurement systems
    init(locale: Locale) {
        self = locale.measurementSystem == .metric ? .kilometers : .miles
    }

    var meters: Double {
        switch self {
        case .kilometers: return 1000
        case .miles: return 1609.344
        }
    }

    var symbol: String {
        switch self {
        case .kilometers: return "km"
        case .miles: return "mi"
        }
    }

    var speedSymbol: String {
        switch self {
        case .kilometers: return "km/h"
        case .miles: return "mph"
        }
    }
}

/// A metric tile's value over its caption.
struct WorkoutTileText: Equatable, Sendable {
    let value: String
    let caption: String
}

/// Display strings for workout metrics; "--" where there is no value yet.
struct WorkoutFormatter: Sendable {
    static let placeholder = "--"
    /// below this a pace or speed is noise
    static let minimumRateDistance: Double = 10
    /// slower paces show the placeholder
    static let maximumPace: TimeInterval = 100 * 60 - 1

    let unit: WorkoutDistanceUnit
    let locale: Locale

    init(locale: Locale = .autoupdatingCurrent) {
        self.init(unit: WorkoutDistanceUnit(locale: locale), locale: locale)
    }

    init(unit: WorkoutDistanceUnit, locale: Locale) {
        self.unit = unit
        self.locale = locale
    }

    /// rounded down, so a full km or mile shows only once it is reached
    func distance(_ meters: Double?) -> String {
        withUnit(distanceValue(meters), unit.symbol)
    }

    /// `distance` without the unit
    func distanceValue(_ meters: Double?) -> String {
        guard let meters, meters >= 0 else { return Self.placeholder }
        return (meters / unit.meters)
            .formatted(.number.precision(.fractionLength(2)).rounded(rule: .down).locale(locale))
    }

    /// average time per km or mile, "m:ss /km"
    func pace(meters: Double?, seconds: TimeInterval) -> String {
        withUnit(paceValue(meters: meters, seconds: seconds), paceSymbol)
    }

    /// `pace` without the unit, "m:ss"
    func paceValue(meters: Double?, seconds: TimeInterval) -> String {
        guard let meters, meters >= Self.minimumRateDistance, seconds > 0 else { return Self.placeholder }
        let perUnit = (seconds / (meters / unit.meters)).rounded()
        guard perUnit <= Self.maximumPace else { return Self.placeholder }
        let total = Int(perUnit)
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// average km/h or mph
    func speed(meters: Double?, seconds: TimeInterval) -> String {
        withUnit(speedValue(meters: meters, seconds: seconds), unit.speedSymbol)
    }

    /// `speed` without the unit
    func speedValue(meters: Double?, seconds: TimeInterval) -> String {
        guard let meters, meters >= Self.minimumRateDistance, seconds > 0 else { return Self.placeholder }
        let perHour = meters / unit.meters / (seconds / 3600)
        return perHour.formatted(.number.precision(.fractionLength(1)).locale(locale))
    }

    private var paceSymbol: String { "/" + unit.symbol }

    private func withUnit(_ value: String, _ symbol: String) -> String {
        value == Self.placeholder ? value : value + " " + symbol
    }

    func rate(_ metric: WorkoutMetric, metrics: WorkoutMetrics) -> String {
        switch metric {
        case .pace: return pace(meters: metrics.distance, seconds: metrics.elapsed)
        case .speed: return speed(meters: metrics.distance, seconds: metrics.elapsed)
        default: return Self.placeholder
        }
    }

    func energy(_ kilocalories: Double?) -> String {
        withUnit(energyValue(kilocalories), "kcal")
    }

    /// `energy` without the unit
    func energyValue(_ kilocalories: Double?) -> String {
        guard let kilocalories, kilocalories >= 0 else { return Self.placeholder }
        return kilocalories.rounded().formatted(.number.precision(.fractionLength(0)).locale(locale))
    }

    /// A tile's value with the unit as its caption. In a summary the elapsed time is the duration
    /// and the heart rate the average.
    func tile(_ metric: WorkoutMetric, metrics: WorkoutMetrics, isSummary: Bool = false) -> WorkoutTileText {
        switch metric {
        case .elapsed:
            return WorkoutTileText(
                value: Self.elapsed(metrics.elapsed, showsSeconds: true),
                caption: isSummary ? "Duration" : "Time"
            )
        case .heartRate:
            return WorkoutTileText(value: heartRate(metrics.heartRate), caption: isSummary ? "avg bpm" : "bpm")
        case .distance:
            return WorkoutTileText(value: distanceValue(metrics.distance), caption: unit.symbol)
        case .pace:
            return WorkoutTileText(value: paceValue(meters: metrics.distance, seconds: metrics.elapsed), caption: paceSymbol)
        case .speed:
            return WorkoutTileText(
                value: speedValue(meters: metrics.distance, seconds: metrics.elapsed),
                caption: unit.speedSymbol
            )
        case .activeEnergy:
            return WorkoutTileText(value: energyValue(metrics.activeEnergy), caption: "kcal")
        case .steps:
            return WorkoutTileText(value: steps(metrics.steps), caption: "steps")
        }
    }

    func steps(_ steps: Double?) -> String {
        guard let steps, steps >= 0 else { return Self.placeholder }
        return steps.rounded().formatted(.number.precision(.fractionLength(0)).locale(locale))
    }

    func heartRate(_ beatsPerMinute: Double?) -> String {
        guard let beatsPerMinute, beatsPerMinute > 0 else { return Self.placeholder }
        return "\(Int(beatsPerMinute.rounded()))"
    }

    /// "m:ss" or "h:mm:ss"; without seconds (a once-a-minute display) "12m" or "1h 02m"
    static func elapsed(_ seconds: TimeInterval, showsSeconds: Bool) -> String {
        let total = max(0, Int(seconds.isFinite ? seconds : 0))
        let hours = total / 3600
        let minutes = total % 3600 / 60
        let secs = total % 60
        if showsSeconds {
            return hours > 0
                ? String(format: "%d:%02d:%02d", hours, minutes, secs)
                : String(format: "%d:%02d", minutes, secs)
        }
        return hours > 0 ? String(format: "%dh %02dm", hours, minutes) : "\(minutes)m"
    }
}
