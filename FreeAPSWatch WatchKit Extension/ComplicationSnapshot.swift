import Foundation

/// Where a glucose on the screen came from, while the watch reads the sensor itself.
enum GlucoseSource: String, Codable, Equatable, Sendable {
    case watch
    case phone

    var symbolName: String {
        switch self {
        case .watch: return "applewatch"
        case .phone: return "iphone"
        }
    }
}

/// Everything the watch-face complication draws, built on the phone and stored on the watch.
/// Field meaning and units follow `LiveActivityAttributes.ContentState`.
struct ComplicationSnapshot: Codable, Equatable, Sendable {
    struct Series: Codable, Equatable, Sendable {
        let dates: [Date]
        /// mg/dL
        let values: [Int16]
    }

    struct Predictions: Codable, Equatable, Sendable {
        let iob: Series?
        let zt: Series?
        let cob: Series?
        let uam: Series?
    }

    /// 2 h of 5-minute points; keeps the encoded payload at a few kB
    static let maxPredictionPoints = 24

    /// preformatted in the user's units
    let bg: String
    let direction: String?
    /// preformatted, signed
    let change: String
    let iob: String
    let cob: String
    let eventual: String
    /// newest reading, mg/dL
    let glucose: Int16
    let glucoseDate: Date
    let loopDate: Date
    let mmol: Bool
    /// about 3 h, newest first
    let readings: Series?
    let predictions: Predictions?
    /// mg/dL
    let lowThreshold: Int16
    /// mg/dL
    let highThreshold: Int16

    var sentAt: Date
    /// when the phone expects to push next by schedule; nil when it cannot promise one
    var nextPlannedPush: Date?

    /// For drawing only: set by `withDirect`, never by the phone and never in the stored snapshot. Nil while the watch does
    /// not read the sensor itself.
    var glucoseSource: GlucoseSource?
    /// For drawing only, as `glucoseSource`: the phone's own reading date once `withDirect` has put a direct reading in its
    /// place. IOB and COB go by it.
    var phoneGlucoseDate: Date?

    /// Equal apart from `sentAt` and `nextPlannedPush`.
    func hasSameContent(as other: ComplicationSnapshot) -> Bool {
        var other = other
        other.sentAt = sentAt
        other.nextPlannedPush = nextPlannedPush
        return self == other
    }

    /// Ordered by glucose date, then by `sentAt`; queued transfers can arrive late and out of order.
    func isNewer(than other: ComplicationSnapshot?) -> Bool {
        guard let other else { return true }
        guard glucoseDate == other.glucoseDate else { return glucoseDate > other.glucoseDate }
        return sentAt > other.sentAt
    }

    /// What the watch does with a snapshot from the phone.
    enum StoreDecision: Equatable, Sendable {
        /// the stored one is as new or newer
        case ignore
        /// stored; whether the complication's timeline is rebuilt from it
        case store(reloadsTimeline: Bool)
    }

    /// Past the `sentAt` the timeline was built from, a resend of the same content reloads it: the loop status, shown
    /// up to `loopStatusShownFor` after sending, stays up while the phone keeps confirming, without spending the
    /// reload budget on the watch app's state requests every 10 s.
    static let confirmationReloadAfter: TimeInterval = 5 * 60

    /// Newer content is stored and reloads the timeline. The same content again still stores its newer `sentAt`,
    /// and reloads only past `confirmationReloadAfter` since `timelineSentAt` (the `sentAt` the timeline was last
    /// built from), or when the loop status as of sending changed.
    func storeDecision(stored: ComplicationSnapshot?, timelineSentAt: Date?) -> StoreDecision {
        guard isNewer(than: stored) else { return .ignore }
        guard let stored, hasSameContent(as: stored), let timelineSentAt else { return .store(reloadsTimeline: true) }
        let isDue = sentAt.timeIntervalSince(timelineSentAt) > Self.confirmationReloadAfter
        let statusChanged = WatchLoopStatus(lastLoop: loopDate, now: sentAt) !=
            WatchLoopStatus(lastLoop: loopDate, now: timelineSentAt)
        return .store(reloadsTimeline: isDue || statusChanged)
    }
}

/// The loop's age as the watch app's status shows it.
enum WatchLoopStatus: Equatable, Sendable {
    /// no loop yet
    case none
    case fresh
    /// more than 5 minutes
    case late
    /// more than 10 minutes
    case stale

    /// grace before the loop's age counts
    static let lag: TimeInterval = 30

    init(lastLoop: Date?, now: Date) {
        guard let lastLoop, lastLoop.timeIntervalSince1970 > 0 else {
            self = .none
            return
        }
        let age = now.timeIntervalSince(lastLoop) - Self.lag
        if age <= 5 * 60 {
            self = .fresh
        } else if age <= 10 * 60 {
            self = .late
        } else {
            self = .stale
        }
    }

    /// Whole minutes since the loop, 0 in its first minute; nil without a loop or after a day.
    static func minutes(lastLoop: Date?, now: Date) -> Int? {
        guard let lastLoop, lastLoop.timeIntervalSince1970 > 0 else { return nil }
        let minutes = Int(now.timeIntervalSince(lastLoop) / 60)
        return minutes > 24 * 60 ? nil : max(0, minutes)
    }

    /// one symbol shape per status, so the status reads also where colour collapses (accented faces)
    var symbolName: String {
        switch self {
        case .none: return "circle.dashed"
        case .fresh: return "checkmark.circle"
        case .late: return "exclamationmark.circle"
        case .stale: return "exclamationmark.triangle"
        }
    }

    /// The age beside the status symbol: nothing in the loop's first minute, where the symbol says it all.
    static func ageText(lastLoop: Date?, now: Date, placeholder: String) -> String? {
        guard let minutes = minutes(lastLoop: lastLoop, now: now) else { return placeholder }
        return minutes == 0 ? nil : "\(minutes)m"
    }
}

extension ComplicationSnapshot {
    /// how long after `sentAt` the complication shows the loop status
    static let loopStatusShownFor: TimeInterval = 11 * 60

    /// The loop status as the phone knew it when it sent the snapshot, frozen there rather than ageing with the
    /// entry; nil without a loop date, and from `loopStatusShownFor` after sending.
    func loopStatus(at date: Date) -> WatchLoopStatus? {
        guard date.timeIntervalSince(sentAt) < Self.loopStatusShownFor else { return nil }
        let status = WatchLoopStatus(lastLoop: loopDate, now: sentAt)
        return status == .none ? nil : status
    }

    /// the widget asks the system for a new timeline this long after the snapshot, so a dropped reload ends
    static let timelineReloadAfter: TimeInterval = 15 * 60

    /// When the timeline ends (`.after`): `timelineReloadAfter` past sending, or past `now` for an older snapshot.
    /// Its entries run longer, for a system that reloads late.
    static func timelineReloadDate(sentAt: Date, now: Date) -> Date {
        max(sentAt, now).addingTimeInterval(timelineReloadAfter)
    }

    /// How the complication draws its reading, as the watch app's glucose row: grey from one CGM cycle, without
    /// the trend and with IOB/COB grey from three.
    enum ReadingAge: Equatable, Sendable {
        case fresh
        case stale
        case old

        /// one CGM cycle plus a grace minute
        static let staleAfterMinutes = 6
        static let oldAfterMinutes = 15

        init(minutes: Int) {
            if minutes >= Self.oldAfterMinutes {
                self = .old
            } else if minutes >= Self.staleAfterMinutes {
                self = .stale
            } else {
                self = .fresh
            }
        }
    }

    /// whole minutes from the reading to `date`
    func readingAgeMinutes(at date: Date) -> Int {
        Self.minutes(from: glucoseDate, to: date)
    }

    /// a second of slack absorbs floating-point entry dates
    private static func minutes(from reading: Date, to date: Date) -> Int {
        max(0, Int((date.timeIntervalSince(reading) + 1) / 60))
    }

    func readingAge(at date: Date) -> ReadingAge {
        ReadingAge(minutes: readingAgeMinutes(at: date))
    }

    /// The age IOB and COB are drawn by: that of the phone's reading they came with, also under a direct one.
    func dosingAge(at date: Date) -> ReadingAge {
        ReadingAge(minutes: Self.minutes(from: phoneGlucoseDate ?? glucoseDate, to: date))
    }

    /// The complication's timeline: `now`, then every minute for the first 20 minutes after the reading and every
    /// 5 minutes up to 60, and the moment the loop status hides.
    static func timelineDates(readingDate: Date, sentAt: Date, now: Date) -> [Date] {
        func date(_ minutes: Int) -> Date {
            readingDate.addingTimeInterval(TimeInterval(minutes * 60))
        }
        let minutes = Array(0 ... 20) + Array(stride(from: 25, through: 60, by: 5))
        var dates = minutes.map(date).filter { $0 > now }
        if dates.isEmpty {
            // older than an hour: keep counting in 5-minute steps for another hour instead of reloading at once
            let next = (Int(now.timeIntervalSince(readingDate) / 60) / 5 + 1) * 5
            dates = stride(from: next, through: next + 55, by: 5).map(date)
        }
        let hides = sentAt.addingTimeInterval(loopStatusShownFor)
        if hides > now, !dates.contains(where: { abs($0.timeIntervalSince(hides)) < 1 }) {
            dates.append(hides)
            dates.sort()
        }
        return [now] + dates
    }
}

extension ComplicationSnapshot {
    /// The reading as the circular, corner and inline complications draw it, by the rectangular one's rules: grey
    /// with its age from one CGM cycle, without the trend (and here the delta) once old. "." is the decimal separator,
    /// as the rectangular one draws it; a trend or delta the snapshot lacks is left out.
    struct SmallFamilyText: Equatable, Sendable {
        static let placeholder = "--"

        /// the placeholder without a snapshot
        let value: String
        /// nil once the reading is old
        let trend: String?
        /// nil once the reading is old
        let delta: String?
        /// whole minutes since the reading as "7m", from stale on
        let age: String?
        /// grey from stale on
        let isDimmed: Bool
        /// nil from stale on: the age takes its room
        let source: GlucoseSource?

        init(_ snapshot: ComplicationSnapshot?, at date: Date) {
            guard let snapshot else {
                value = Self.placeholder
                trend = nil
                delta = nil
                age = nil
                isDimmed = false
                source = nil
                return
            }
            let minutes = snapshot.readingAgeMinutes(at: date)
            let readingAge = ComplicationSnapshot.ReadingAge(minutes: minutes)
            value = Self.text(snapshot.bg).map(Self.pointDecimal) ?? Self.placeholder
            trend = readingAge == .old ? nil : Self.text(snapshot.direction)
            delta = readingAge == .old ? nil : Self.text(snapshot.change).map(Self.pointDecimal)
            age = readingAge == .fresh ? nil : "\(minutes)m"
            isDimmed = readingAge != .fresh
            source = readingAge == .fresh ? snapshot.glucoseSource : nil
        }

        /// The corner's label: trend and delta, then the age; "↗ +0.3", "↗ +0.3 · 7m", "20m". Empty when there is
        /// none of them.
        var cornerLabel: String {
            let change = [trend, delta].compactMap { $0 }.joined(separator: " ")
            return [change, age ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        }

        /// The inline line: "104 ↗ +2", "104 ↗ +2 · 7m", "104 · 20m"; the placeholder without a snapshot.
        var inlineText: String {
            let reading = [value, trend, delta].compactMap { $0 }.joined(separator: " ")
            guard let age else { return reading }
            return reading + " · " + age
        }

        /// nil for an empty or unknown value
        private static func text(_ string: String?) -> String? {
            guard let string, !string.isEmpty, string != "?", string != placeholder else { return nil }
            return string
        }

        private static func pointDecimal(_ string: String) -> String {
            let separators = [Locale.current.decimalSeparator, ","].compactMap { $0 }.filter { $0 != "." }
            return separators.reduce(string) { $0.replacingOccurrences(of: $1, with: ".") }
        }
    }
}

extension ComplicationSnapshot {
    /// The families of the glucose complication, one view each in the widget.
    enum Family: String, CaseIterable, Sendable {
        case rectangular
        case circular
        case corner
        case inline
    }

    /// Whether the family's view draws the same from both, now and in the entries to come. Follows what the views read:
    /// the rectangular one counts as drawing everything, the small ones draw `SmallFamilyText` and the reading's age. The
    /// date of one reading differs a little between the sensor's clock and the phone's; within `sameReading` it counts as
    /// the same.
    func drawsSame(as other: ComplicationSnapshot, in family: Family) -> Bool {
        let sameDate = abs(glucoseDate.timeIntervalSince(other.glucoseDate)) <= DirectSensorReading.sameReading
        // at its own date a reading is fresh, which leaves nothing out
        let mine = SmallFamilyText(self, at: glucoseDate)
        let others = SmallFamilyText(other, at: other.glucoseDate)
        switch family {
        case .rectangular:
            return self == other
        case .circular:
            return sameDate && mine.value == others.value && mine.trend == others.trend && mine.source == others.source
        case .corner:
            return sameDate && mine.value == others.value && mine.cornerLabel == others.cornerLabel
        case .inline:
            return sameDate && mine.inlineText == others.inlineText && mine.source == others.source
        }
    }

    /// Whether a reload would change any complication on a watch face. Both as drawn, after `withDirect`.
    /// - Parameters:
    ///   - drawn: what the last reload drew; nil when unknown
    ///   - installed: the families on the faces; nil when unknown, which counts as a change
    func changesComplication(drawn: ComplicationSnapshot?, installed: Set<Family>?) -> Bool {
        guard let installed else { return true }
        guard let drawn else { return !installed.isEmpty }
        return installed.contains { !drawsSame(as: drawn, in: $0) }
    }
}

extension ComplicationSnapshot {
    /// The same snapshot with only the readings at or after `start`, for a chart that starts there; itself when
    /// none is older.
    func keepingReadings(from start: Date) -> ComplicationSnapshot {
        guard let readings, readings.dates.contains(where: { $0 < start }) else { return self }
        let kept = zip(readings.dates, readings.values).filter { $0.0 >= start }
        return ComplicationSnapshot(
            bg: bg,
            direction: direction,
            change: change,
            iob: iob,
            cob: cob,
            eventual: eventual,
            glucose: glucose,
            glucoseDate: glucoseDate,
            loopDate: loopDate,
            mmol: mmol,
            readings: kept.isEmpty ? nil : Series(dates: kept.map(\.0), values: kept.map(\.1)),
            predictions: predictions,
            lowThreshold: lowThreshold,
            highThreshold: highThreshold,
            sentAt: sentAt,
            nextPlannedPush: nextPlannedPush,
            glucoseSource: glucoseSource,
            phoneGlucoseDate: phoneGlucoseDate
        )
    }
}

/// Boluses and temp basals for the watch app's charts, from the phone; display only, insulin units. Compact: minute
/// offsets from `start` and hundredths of units in parallel arrays, so three hours stay around a kilobyte. Every
/// array decodes on its own; mismatched lengths keep the common part.
struct GlucoseChartTreatments: Codable, Equatable, Sendable {
    /// as far back as the main page's chart
    static let lookBack: TimeInterval = 3 * 60 * 60

    struct Bolus: Equatable, Sendable {
        let date: Date
        /// U
        let amount: Double
        /// a super micro bolus of the loop
        let isAutomatic: Bool
    }

    struct TempBasal: Equatable, Sendable {
        let start: Date
        let end: Date
        /// U/h
        let rate: Double
    }

    let start: Date
    private let bolusMinutes: [Int]
    private let bolusHundredths: [Int]
    private let bolusAutomatic: [Bool]
    private let basalMinutes: [Int]
    private let basalDurations: [Int]
    /// hundredths of a U/h
    private let basalRates: [Int]

    private enum CodingKeys: String, CodingKey {
        case start = "s"
        case bolusMinutes = "bm"
        case bolusHundredths = "bu"
        case bolusAutomatic = "ba"
        case basalMinutes = "tm"
        case basalDurations = "td"
        case basalRates = "tr"
    }

    /// Rounded to whole minutes and hundredths; boluses and temp basals before `start` are dropped, a temp basal that
    /// began before it starts there.
    init(start: Date, boluses: [Bolus], tempBasals: [TempBasal]) {
        self.start = start
        func minutes(_ date: Date) -> Int { Int((date.timeIntervalSince(start) / 60).rounded()) }
        func hundredths(_ value: Double) -> Int { Int((value * 100).rounded()) }
        let boluses = boluses.filter { $0.date >= start }.sorted { $0.date < $1.date }
        bolusMinutes = boluses.map { minutes($0.date) }
        bolusHundredths = boluses.map { hundredths($0.amount) }
        bolusAutomatic = boluses.map(\.isAutomatic)
        let basals = tempBasals.filter { $0.end > start }.sorted { $0.start < $1.start }
        basalMinutes = basals.map { minutes(max($0.start, start)) }
        basalDurations = basals.map { minutes($0.end) - minutes(max($0.start, start)) }
        basalRates = basals.map { hundredths($0.rate) }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // without a start nothing falls in a chart's window
        start = (try? container.decode(Date.self, forKey: .start)) ?? .distantPast
        bolusMinutes = (try? container.decode([Int].self, forKey: .bolusMinutes)) ?? []
        bolusHundredths = (try? container.decode([Int].self, forKey: .bolusHundredths)) ?? []
        bolusAutomatic = (try? container.decode([Bool].self, forKey: .bolusAutomatic)) ?? []
        basalMinutes = (try? container.decode([Int].self, forKey: .basalMinutes)) ?? []
        basalDurations = (try? container.decode([Int].self, forKey: .basalDurations)) ?? []
        basalRates = (try? container.decode([Int].self, forKey: .basalRates)) ?? []
    }

    private func date(_ minutes: Int) -> Date {
        start.addingTimeInterval(TimeInterval(minutes * 60))
    }

    /// oldest first
    var boluses: [Bolus] {
        zip(zip(bolusMinutes, bolusHundredths), bolusAutomatic).map {
            Bolus(date: date($0.0.0), amount: Double($0.0.1) / 100, isAutomatic: $0.1)
        }
    }

    /// oldest first; none of zero length
    var tempBasals: [TempBasal] {
        zip(zip(basalMinutes, basalDurations), basalRates).compactMap {
            guard $0.0.1 > 0 else { return nil }
            return TempBasal(start: date($0.0.0), end: date($0.0.0 + $0.0.1), rate: Double($0.1) / 100)
        }
    }

    var isEmpty: Bool { bolusMinutes.isEmpty && basalMinutes.isEmpty }
}
