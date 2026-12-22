import Foundation

/// Decides whether a complication snapshot is worth one of the daily `transferCurrentComplicationUserInfo` transfers:
/// only when the watch has gone without a snapshot for a while, and not more often than the budget lasts a day.
/// A sample or state request from the watch is contact (Home's watch row), not delivery: a watch that keeps sending
/// samples without pulling still starves its complication.
struct ComplicationPushGate: Sendable {
    /// a snapshot delivered with `sendMessage`
    struct FreeSend: Equatable, Sendable {
        var date: Date
        var glucoseDate: Date
        var glucose: Int16

        init(date: Date, glucoseDate: Date, glucose: Int16) {
            self.date = date
            self.glucoseDate = glucoseDate
            self.glucose = glucose
        }

        init(_ snapshot: ComplicationSnapshot, at date: Date) {
            self.init(date: date, glucoseDate: snapshot.glucoseDate, glucose: snapshot.glucose)
        }
    }

    /// the last push, a free send after it (a snapshot message or a pull's answer), and the last contact from the watch
    struct State: Equatable, Sendable {
        var lastPushDate: Date?
        /// the reading the last push carried
        var lastGlucoseDate: Date?
        /// counts as delivered glucose and as a delivered snapshot
        var lastFreeSend: FreeSend?
        /// the newest activity sample, state request or workout sample from the watch; not a delivery
        var lastContactDate: Date?

        func recordingPush(of snapshot: ComplicationSnapshot, at date: Date) -> State {
            State(lastPushDate: date, lastGlucoseDate: snapshot.glucoseDate, lastContactDate: lastContactDate)
        }

        /// keeps the newer contact
        func recordingContact(at date: Date) -> State {
            guard date > lastContactDate ?? .distantPast else { return self }
            var state = self
            state.lastContactDate = date
            return state
        }

        func recordingFreeSend(_ send: FreeSend) -> State {
            var state = self
            state.lastFreeSend = send
            return state
        }

        /// Forgets `send` if it is still the last free send.
        func revertingFreeSend(_ send: FreeSend) -> State {
            guard lastFreeSend == send else { return self }
            var state = self
            state.lastFreeSend = nil
            return state
        }

        /// The watch last got a snapshot: the newer of the last push and free send.
        var lastSnapshotDelivery: Date? {
            [lastPushDate, lastFreeSend?.date].compactMap { $0 }.max()
        }

        /// the newer of the last push's reading and a later free send's
        var lastDeliveredGlucoseDate: Date? {
            [lastGlucoseDate, lastFreeSend?.glucoseDate].compactMap { $0 }.max()
        }
    }

    enum PushReason: String, CaseIterable, Equatable, Sendable {
        /// the watch has gone without a snapshot for `silence`
        case watchSilent
    }

    enum SkipReason: Equatable, Sendable {
        /// the user turned pushes off
        case disabled
        case noTransfersLeft
        case noNewGlucose
        /// the watch got a snapshot within `silence`
        case watchInTouch
        /// the last push was within `spacing`
        case spaced
    }

    enum Decision: Equatable, Sendable {
        case push(PushReason)
        case skip(SkipReason)
    }

    /// the system's daily `transferCurrentComplicationUserInfo` allowance
    static let dailyTransfers = 50
    /// a push only after the watch has gone this long without a snapshot: its own refreshes pull every 10 minutes
    static let silence: TimeInterval = .minutes(10)
    /// pushes at least this far apart: 24 h / 50 transfers, so the day's budget lasts around the clock
    static let spacing: TimeInterval = .minutes(29)

    /// off: never push
    let isEnabled: Bool

    init(isEnabled: Bool = true) {
        self.isEnabled = isEnabled
    }

    static func stored(in defaults: UserDefaults = .standard) -> ComplicationPushGate {
        ComplicationPushGate(isEnabled: ComplicationPushStore.isEnabled(in: defaults))
    }

    /// - Parameter remaining: `remainingComplicationUserInfoTransfers`
    func decide(_ snapshot: ComplicationSnapshot, state: State, remaining: Int, now: Date) -> Decision {
        guard isEnabled else { return .skip(.disabled) }
        guard remaining > 0 else { return .skip(.noTransfersLeft) }
        if let delivered = state.lastDeliveredGlucoseDate, snapshot.glucoseDate <= delivered {
            return .skip(.noNewGlucose)
        }
        guard Self.hasPassed(Self.silence, since: state.lastSnapshotDelivery, at: now) else { return .skip(.watchInTouch) }
        guard Self.hasPassed(Self.spacing, since: state.lastPushDate, at: now) else { return .skip(.spaced) }
        return .push(.watchSilent)
    }

    /// The earliest a push can come without further contact, not before `now`; nil when pushes are off.
    func nextPlannedPush(state: State, now: Date) -> Date? {
        guard isEnabled else { return nil }
        let dates = [
            state.lastSnapshotDelivery?.addingTimeInterval(Self.silence),
            state.lastPushDate?.addingTimeInterval(Self.spacing)
        ].compactMap { $0 }
        return max(now, dates.max() ?? now)
    }

    /// without an earlier date, or a clock set back past it (which must not stall pushes)
    private static func hasPassed(_ interval: TimeInterval, since date: Date?, at now: Date) -> Bool {
        guard let date else { return true }
        let elapsed = now.timeIntervalSince(date)
        return elapsed < 0 || elapsed >= interval
    }
}

/// The watch's contacts for Home's watch row; display only.
struct WatchContact: Equatable, Sendable {
    /// `ComplicationPushGate.State.lastContactDate`; nil before the first contact
    var lastContact: Date?
    /// when the newest contact reached the phone, whatever its own time; changes with every contact, nil until one
    /// in this process
    var arrivedAt: Date?
}

/// Persists `ComplicationPushGate.State` across launches, and the on/off flag.
enum ComplicationPushStore {
    private static let enabledKey = "watchComplication.enabled"
    private static let lastPushDateKey = "watchComplication.lastPush.date"
    private static let lastGlucoseDateKey = "watchComplication.lastPush.glucoseDate"
    private static let freeSendDateKey = "watchComplication.freeSend.date"
    private static let freeSendGlucoseDateKey = "watchComplication.freeSend.glucoseDate"
    private static let freeSendGlucoseKey = "watchComplication.freeSend.glucose"
    private static let lastContactKey = "watchComplication.lastContact"
    /// settings and state of earlier push rules, removed at load
    private static let removedKeys = [
        "watchComplication.schedule",
        "watchComplication.lastPush.glucose",
        "watchComplication.significantChange.pushes",
        "watchComplication.significantChange.enabled",
        "watchComplication.significantChange.threshold",
        "watchComplication.lastObservedRemaining",
        "watchComplication.rapidChangeReserve"
    ]

    /// a persisted free send with the same glucose, or a persisted contact, may lag the in-memory one by less than this
    static let freeSendSaveInterval: TimeInterval = .minutes(1)

    /// Whether `state` differs enough from the `persisted` one to save. A free send or a contact that only moves
    /// its clock (the watch asks for state every 10 s while open) is saved at most once a minute; after a relaunch
    /// those clocks may then be up to that much earlier.
    static func needsSave(_ state: ComplicationPushGate.State, persisted: ComplicationPushGate.State) -> Bool {
        guard state != persisted else { return false }
        guard clockless(state) == clockless(persisted) else { return true }
        return movedFar(state.lastFreeSend?.date, persisted.lastFreeSend?.date) ||
            movedFar(state.lastContactDate, persisted.lastContactDate)
    }

    private static func clockless(_ state: ComplicationPushGate.State) -> ComplicationPushGate.State {
        var state = state
        state.lastFreeSend?.date = .distantPast
        state.lastContactDate = state.lastContactDate.map { _ in .distantPast }
        return state
    }

    private static func movedFar(_ date: Date?, _ persisted: Date?) -> Bool {
        guard let date, let persisted else { return date != persisted }
        return abs(date.timeIntervalSince(persisted)) >= freeSendSaveInterval
    }

    static func load(from defaults: UserDefaults = .standard) -> ComplicationPushGate.State {
        for key in removedKeys where defaults.object(forKey: key) != nil {
            defaults.removeObject(forKey: key)
        }
        var freeSend: ComplicationPushGate.FreeSend?
        if let date = defaults.object(forKey: freeSendDateKey) as? Date,
           let glucoseDate = defaults.object(forKey: freeSendGlucoseDateKey) as? Date,
           let glucose = (defaults.object(forKey: freeSendGlucoseKey) as? NSNumber).map({ Int16(clamping: $0.intValue) })
        {
            freeSend = ComplicationPushGate.FreeSend(date: date, glucoseDate: glucoseDate, glucose: glucose)
        }
        return ComplicationPushGate.State(
            lastPushDate: defaults.object(forKey: lastPushDateKey) as? Date,
            lastGlucoseDate: defaults.object(forKey: lastGlucoseDateKey) as? Date,
            lastFreeSend: freeSend,
            lastContactDate: defaults.object(forKey: lastContactKey) as? Date
        )
    }

    static func save(_ state: ComplicationPushGate.State, to defaults: UserDefaults = .standard) {
        defaults.set(state.lastPushDate, forKey: lastPushDateKey)
        defaults.set(state.lastGlucoseDate, forKey: lastGlucoseDateKey)
        defaults.set(state.lastFreeSend?.date, forKey: freeSendDateKey)
        defaults.set(state.lastFreeSend?.glucoseDate, forKey: freeSendGlucoseDateKey)
        defaults.set(state.lastFreeSend.map { Int($0.glucose) }, forKey: freeSendGlucoseKey)
        defaults.set(state.lastContactDate, forKey: lastContactKey)
    }

    /// on unless the user turned it off
    static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: enabledKey) as? Bool ?? true
    }

    static func setEnabled(_ enabled: Bool, in defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: enabledKey)
    }
}

/// One budgeted complication push, for the statistics. No glucose.
struct ComplicationPushRecord: Codable, Equatable, Sendable {
    let at: Date
    /// `ComplicationPushGate.PushReason` raw value; earlier builds wrote others ("gapFill", "significantChange", …)
    let reason: String
    /// `remainingComplicationUserInfoTransfers` after the push
    let remainingAfter: Int
    /// since the last contact from the watch; nil without one
    let sinceContact: TimeInterval?
}

/// The most recent pushes, oldest first, none older than `maxAge` before the newest.
struct ComplicationPushLog: Equatable, Sendable {
    static let capacity = 1000
    static let maxAge: TimeInterval = .days(8)

    private(set) var records: [ComplicationPushRecord]

    /// Bounded as `record` bounds them, also a log a build with other bounds saved.
    init(records: [ComplicationPushRecord] = []) {
        let cutoff = records.last.map { $0.at.addingTimeInterval(-Self.maxAge) } ?? .distantPast
        self.records = Array(records.filter { $0.at >= cutoff }.suffix(Self.capacity))
    }

    mutating func record(_ record: ComplicationPushRecord) {
        records.append(record)
        let cutoff = record.at.addingTimeInterval(-Self.maxAge)
        records.removeAll { $0.at < cutoff }
        if records.count > Self.capacity {
            records.removeFirst(records.count - Self.capacity)
        }
    }
}

/// The push log in UserDefaults.
enum ComplicationPushLogStore {
    private static let key = "watchComplication.pushLog"

    static func load(from defaults: UserDefaults = .standard) -> ComplicationPushLog {
        guard let data = defaults.data(forKey: key),
              let records = try? JSONDecoder().decode([ComplicationPushRecord].self, from: data)
        else { return ComplicationPushLog() }
        return ComplicationPushLog(records: records)
    }

    static func save(_ log: ComplicationPushLog, to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(log.records) else { return }
        defaults.set(data, forKey: key)
    }
}
