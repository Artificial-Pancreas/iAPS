import Foundation

/// A major Boost moment, read from the change between consecutive decisions; never stored.
public struct BoostEvent: Equatable, Hashable, Sendable, Identifiable {
    public enum Kind: String, CaseIterable, Sendable {
        case mealConfirmed
        /// A confirmed meal that got no insulin at confirmation, nor from the confirm tranche's hold.
        case mealDetected
        case capReached
        case asleep
        case woke
        case lieIn
        case lieInEnded
        case nightModeOn
        case nightModeOff
        case exercise
        case recovery
        case afterLow

        /// Shown in the chart's event lane as well as in the list.
        public var onChart: Bool {
            switch self {
            case .afterLow,
                 .asleep,
                 .capReached,
                 .lieIn,
                 .lieInEnded,
                 .mealConfirmed,
                 .woke: return true
            case .exercise,
                 .mealDetected,
                 .nightModeOff,
                 .nightModeOn,
                 .recovery: return false
            }
        }

        /// The title without a dose.
        public var title: String {
            switch self {
            case .mealConfirmed: return "Meal confirmed"
            case .mealDetected: return "Meal detected"
            case .capReached: return "60-min SMB cap reached"
            case .asleep: return "Asleep"
            case .woke: return "Woke"
            case .lieIn: return "Lie-in"
            case .lieInEnded: return "Lie-in ended"
            case .nightModeOn: return "Night mode on"
            case .nightModeOff: return "Night mode off"
            case .exercise: return "Exercise"
            case .recovery: return "Recovery"
            case .afterLow: return "After low"
            }
        }

        public var symbol: String {
            switch self {
            case .mealConfirmed: return "fork.knife"
            case .mealDetected: return "eye"
            case .capReached: return "arrow.down.to.line"
            case .asleep: return "moon.zzz"
            case .woke: return "sun.max"
            case .lieIn: return "bed.double"
            case .lieInEnded: return "sunrise"
            case .nightModeOn: return "moon.stars"
            case .nightModeOff: return "sun.horizon"
            case .exercise: return "figure.run"
            case .recovery: return "figure.cooldown"
            case .afterLow: return "lifepreserver"
            }
        }

        /// The strip's colour: the meal engine's for a meal, the limit's for the cap and after a low, the pause's
        /// for sleep and night, the idle grey for activity.
        public var category: BoostHourStrip.Category {
            switch self {
            case .mealConfirmed,
                 .mealDetected: return .watching
            case .afterLow,
                 .capReached: return .limited
            case .asleep,
                 .lieIn,
                 .lieInEnded,
                 .nightModeOff,
                 .nightModeOn,
                 .woke: return .paused
            case .exercise,
                 .recovery: return .idle
            }
        }

        /// Of Boost events drawn as one symbol, the highest shows.
        public var priority: Int {
            switch self {
            case .mealConfirmed: return 5
            case .capReached: return 4
            case .asleep,
                 .woke: return 3
            case .lieIn,
                 .lieInEnded: return 2
            case .afterLow,
                 .exercise,
                 .mealDetected,
                 .nightModeOff,
                 .nightModeOn,
                 .recovery: return 1
            }
        }
    }

    public let kind: Kind
    /// Epoch seconds: the cycle it was read at.
    public let time: Int
    /// A meal's SMB given at confirmation, U: the confirming cycle's, or the meal engine's first within
    /// `BoostEvents.mealDoseLookahead` (a tranche release in it left out).
    public let units: Double?
    /// One line for the list; nil without one.
    public let detail: String?
    /// The cycle it was read at.
    public let record: BoostDecisionRecord

    public init(kind: Kind, record: BoostDecisionRecord, units: Double? = nil, detail: String? = nil) {
        self.kind = kind
        time = record.time
        self.units = units
        self.detail = detail
        self.record = record
    }

    public var id: String { "boost-\(kind.rawValue)-\(time)" }
    public var date: Date { Date(timeIntervalSince1970: TimeInterval(time)) }

    /// "Meal confirmed · 1.2 U", "Asleep".
    public var title: String {
        guard let units, units > 0 else { return kind.title }
        return "\(kind.title) · \(BoostHourStrip.unitsText(units))"
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

/// Boost events from the decision history: transitions between consecutive dosing cycles, denoised so the chart's
/// lane stays calm. Log-only, stood-down and failed cycles carry no state: they break a run as a missing cycle does.
public enum BoostEvents {
    /// The span shown, before now.
    public static let window: TimeInterval = 24 * 3600
    /// A meal episode ends this long after its last confirmed, committed or recovering cycle; a confirmation before
    /// that is the same meal.
    public static let mealQuietPeriod: TimeInterval = 60 * 60
    /// The cap is reached again only after it has been clear this long.
    public static let capQuietPeriod: TimeInterval = 60 * 60
    /// A state starts or ends once it holds this many consecutive cycles.
    public static let stateHoldCycles = 2
    /// Cycles further apart than this many typical intervals are not consecutive (a gap).
    public static let gapFactor = 1.5
    /// A meal confirmed without an SMB takes the meal engine's first SMB within this.
    public static let mealDoseLookahead: TimeInterval = 15 * 60
    /// What became of a confirm tranche's hold is read for this long after it: the tranche decides by 30 minutes.
    public static let holdFollowUp: TimeInterval = (BoostTrancheState.expiryMinutes + 5) * 60

    /// From the decision history, newest first: the events of `window` before `now`, newest first. Read from the whole
    /// history, so the window's edge does not invent events; decisions more than `BoostHourStrip.futureTolerance` ahead
    /// of `now` are left out.
    public static func make(
        _ history: [BoostDecisionRecord],
        now: Date,
        window: TimeInterval = window
    ) -> [BoostEvent] {
        let latest = now.timeIntervalSince1970 + BoostHourStrip.futureTolerance
        let start = now.timeIntervalSince1970 - window
        let events = derive(history.filter { TimeInterval($0.time) <= latest })
        return events.filter { TimeInterval($0.time) >= start }.reversed()
    }

    /// The events of `records` (any order), oldest first. The first usable cycle only sets the starting state.
    public static func derive(_ records: [BoostDecisionRecord]) -> [BoostEvent] {
        let ascending = records.sorted { $0.time < $1.time }
        let gapLimit = gapFactor * cadence(ascending.map(\.time))

        var events: [BoostEvent] = []
        var trackers = States()
        var meal = MealEpisode()
        var note: MealNote?
        var cap = CapEpisode()
        var previous: BoostDecisionRecord?
        // a cycle without state since the previous usable one
        var broken = false
        // each usable cycle's place in the run, for "the same or the next cycle"
        var ordinal: [Int: Int] = [:]

        for r in ascending {
            guard usable(r) else {
                broken = true
                continue
            }
            if ordinal[r.time] == nil { ordinal[r.time] = ordinal.count }
            guard let last = previous else {
                trackers.start(r)
                meal.start(r)
                cap.start(r)
                previous = r
                broken = false
                continue
            }
            let afterBreak = broken || TimeInterval(r.time - last.time) > gapLimit
            broken = false
            previous = r

            events.append(contentsOf: trackers.step(r, afterBreak: afterBreak))
            if var open = note {
                if open.step(r) { events[open.index] = open.event }
                note = open.isOpen(at: r.time) ? open : nil
            }
            if meal.step(r) {
                let new = MealNote(confirm: r, index: events.count)
                events.append(new.event)
                note = new
            }
            if cap.step(r) { events.append(BoostEvent(kind: .capReached, record: r)) }
        }
        // a change is dated at the first cycle it held: stable by time, simultaneous events in the order found
        let sorted = events.enumerated()
            .sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }
            .map(\.element)
        return withoutRedundantNightMode(sorted, ordinal: ordinal)
    }

    /// Night mode's start next to falling asleep or a lie-in, and its end next to waking or a lie-in's end (the
    /// same or the adjacent cycle), say the same thing: the sleep event stays.
    static func withoutRedundantNightMode(_ events: [BoostEvent], ordinal: [Int: Int]) -> [BoostEvent] {
        func coincides(_ event: BoostEvent, with kinds: Set<BoostEvent.Kind>) -> Bool {
            guard let at = ordinal[event.time] else { return false }
            return events.contains { other in
                guard kinds.contains(other.kind), let near = ordinal[other.time] else { return false }
                return abs(near - at) <= 1
            }
        }
        return events.filter { event in
            switch event.kind {
            case .nightModeOn: return !coincides(event, with: [.asleep, .lieIn])
            case .nightModeOff: return !coincides(event, with: [.woke, .lieInEnded])
            default: return true
            }
        }
    }

    // MARK: Cycles

    /// A dosing cycle with a decision.
    static func usable(_ r: BoostDecisionRecord) -> Bool {
        r.mode == .dosing && r.error == nil
    }

    /// The typical (median) cycle interval, within `BoostChartTimeline.cadenceRange`.
    static func cadence(_ ascendingTimes: [Int]) -> TimeInterval {
        let gaps = zip(ascendingTimes, ascendingTimes.dropFirst()).map { $1 - $0 }.filter { $0 > 0 }.sorted()
        let range = BoostChartTimeline.cadenceRange
        let median = gaps.isEmpty ? range.upperBound : TimeInterval(gaps[gaps.count / 2])
        return min(max(median, range.lowerBound), range.upperBound)
    }

    /// The meal engine gave this cycle's SMB.
    private static func mealSMB(_ r: BoostDecisionRecord) -> Double? {
        guard r.mealEngineGaveSMB, let units = r.boost?.units, units > 0 else { return nil }
        return units
    }

    /// Why a cycle gave no SMB, in the strip's words: "night", "asleep", "60-min cap"; nil without a reason kept.
    static func noDoseReason(_ r: BoostDecisionRecord) -> String? {
        if r.error != nil { return "no decision" }
        if r.lowSuspend == true { return "low predicted" }
        if let blocked = r.smbBlocked {
            switch blocked {
            case "SMB preferences off": return blocked
            case BoostDecisionRecord.calibrationBlocked: return "SMBs off (manual glucose)"
            default: return "SMBs off (override)"
            }
        }
        if r.nightMode == true { return "night mode" }
        if let gate = r.gateClosedBy {
            if let kind = BoostHourStrip.mode(r), BoostHourStrip.explains(kind, r) { return kind.caption }
            switch gate {
            case "sleep": return "asleep"
            case "high temp target": return "high TT"
            case "high override target": return "high override"
            case "closed": return "gate closed"
            default: return gate
            }
        }
        if r.capReached == true || r.tier == "CUMULATIVE_SMB_CAP" { return "60-min cap" }
        if let limit = r.limits?
            .first(where: { $0 == "max IOB" || $0 == "max bolus" || $0 == "recovery target" || $0 == "smb interval" })
        {
            return limit == "smb interval" ? "SMB interval" : limit
        }
        return nil
    }

    /// The units in a tranche note that starts with `prefix`: "held 0.8 U" → 0.8.
    static func trancheUnits(_ note: String?, _ prefix: String) -> Double? {
        guard let note, note.hasPrefix(prefix) else { return nil }
        return note.dropFirst(prefix.count).split(separator: " ").first.flatMap { Double($0) }
    }

    /// The units a cycle's tranche split held back; a record from before `trancheHeld` was kept reads its note.
    static func trancheHeld(_ r: BoostDecisionRecord) -> Double? {
        r.trancheHeld ?? trancheUnits(r.tranche, "held ")
    }

    /// A cycle's tranche release.
    enum TrancheRelease: Equatable {
        /// The final SMB carried this much of it (0: a limit withheld it).
        case delivered(Double)
        /// A record from before `trancheReleased` was kept whose SMB was smaller than the release: a limit cut it,
        /// and how much was given cannot be told apart from the cycle's own SMB.
        case untold
    }

    /// nil without a release.
    static func trancheRelease(_ r: BoostDecisionRecord) -> TrancheRelease? {
        if let delivered = r.trancheReleased { return .delivered(delivered) }
        guard let note = trancheUnits(r.tranche, "released ") else { return nil }
        return (r.boost?.units ?? 0) + 0.0005 >= note ? .delivered(note) : .untold
    }

    // MARK: Night mode

    /// Inside night mode's period, which a glucose rise, carbs or a low temp target do not end. A record from before
    /// the period was kept reads night mode itself, held on while the gate stays closed by the night window, sleep
    /// or a lie-in, so a glucose excursion inside the night does not end it.
    static func inNightPeriod(_ r: BoostDecisionRecord, wasOn: Bool) -> Bool {
        if let period = r.nightPeriod { return period }
        if r.nightMode == true { return true }
        guard wasOn else { return false }
        let tags = r.environment ?? []
        return ["night window", "sleep", "lie-in"].contains(r.gateClosedBy ?? "")
            || tags.contains("lie-in") || tags.contains("lie-in (woke)")
    }

    // MARK: State pairs

    /// A two-valued state that changes only after holding `stateHoldCycles` consecutive cycles, dated at the first.
    struct Debounced {
        private(set) var value = false
        private var pendingStart: BoostDecisionRecord?
        private var pendingCount = 0

        init() {}

        mutating func start(_ initial: Bool) {
            value = initial
            pendingStart = nil
            pendingCount = 0
        }

        /// The cycle the change is dated at, once it holds.
        mutating func step(_ observed: Bool, _ r: BoostDecisionRecord, afterBreak: Bool) -> BoostDecisionRecord? {
            if afterBreak {
                pendingStart = nil
                pendingCount = 0
            }
            guard observed != value else {
                pendingStart = nil
                pendingCount = 0
                return nil
            }
            let first = pendingStart ?? r
            pendingStart = first
            pendingCount += 1
            guard pendingCount >= BoostEvents.stateHoldCycles else { return nil }
            value = observed
            pendingStart = nil
            pendingCount = 0
            return first
        }
    }

    /// The state pairs, each with the events its start and end give (nil: none).
    private struct States {
        struct Pair {
            /// The state at a cycle, given the current one.
            let read: (BoostDecisionRecord, Bool) -> Bool
            let started: BoostEvent.Kind?
            let ended: BoostEvent.Kind?
            let detail: (BoostDecisionRecord) -> String?
            var state = Debounced()
        }

        var pairs: [Pair] = [
            Pair(read: { r, _ in BoostHourStrip.applies(.asleep, r) }, started: .asleep, ended: .woke, detail: { _ in nil }),
            Pair(
                read: { r, _ in BoostHourStrip.applies(.lieIn, r) },
                started: .lieIn,
                ended: .lieInEnded,
                detail: { _ in nil }
            ),
            Pair(read: BoostEvents.inNightPeriod, started: .nightModeOn, ended: .nightModeOff, detail: { _ in nil }),
            Pair(
                read: { r, _ in BoostHourStrip.applies(.exercise, r) },
                started: .exercise,
                ended: nil,
                detail: BoostEvents.exerciseDetail
            ),
            Pair(
                read: { r, _ in BoostHourStrip.applies(.recovery, r) },
                started: .recovery,
                ended: nil,
                detail: BoostEvents.recoveryDetail
            ),
            Pair(
                read: { r, _ in BoostHourStrip.applies(.afterLow, r) },
                started: .afterLow,
                ended: nil,
                detail: { _ in "a low in the last 45 min" }
            )
        ]

        mutating func start(_ r: BoostDecisionRecord) {
            for i in pairs.indices {
                pairs[i].state.start(pairs[i].read(r, false))
            }
        }

        mutating func step(_ r: BoostDecisionRecord, afterBreak: Bool) -> [BoostEvent] {
            var events: [BoostEvent] = []
            for i in pairs.indices {
                let observed = pairs[i].read(r, pairs[i].state.value)
                guard let at = pairs[i].state.step(observed, r, afterBreak: afterBreak),
                      let kind = observed ? pairs[i].started : pairs[i].ended
                else { continue }
                events.append(BoostEvent(kind: kind, record: at, detail: pairs[i].detail(at)))
            }
            return events
        }
    }

    /// "vigorousAerobic 80%" from the activity tag.
    private static func exerciseDetail(_ r: BoostDecisionRecord) -> String? {
        guard let tag = r.environment?.first(where: { $0.hasPrefix("activity ") && !$0.hasPrefix("activity target") })
        else { return nil }
        return String(tag.dropFirst("activity ".count))
    }

    /// "SMBs ×0.8" from the recovery tag.
    private static func recoveryDetail(_ r: BoostDecisionRecord) -> String? {
        guard let tag = r.environment?.first(where: { $0.hasPrefix("recovery ") }) else { return nil }
        return "SMBs " + tag.dropFirst("recovery ".count)
    }

    // MARK: Episodes

    /// A meal from its first confirmed cycle until `mealQuietPeriod` has passed since its last CONFIRMED, COMMITTED
    /// or RECOVERING cycle. Any other time counts as quiet: idle or observing cycles, cycles without state, and gaps.
    private struct MealEpisode {
        /// The open episode's last meal cycle; nil: none open.
        var lastMealCycle: Int?

        static func isConfirmed(_ r: BoostDecisionRecord) -> Bool {
            r.v6State == "CONFIRMED" || r.v6State == "COMMITTED"
        }

        /// A meal already under way is not a new one; RECOVERING follows a meal.
        mutating func start(_ r: BoostDecisionRecord) {
            lastMealCycle = (Self.isConfirmed(r) || r.v6State == "RECOVERING") ? r.time : nil
        }

        /// A new episode starts at this cycle.
        mutating func step(_ r: BoostDecisionRecord) -> Bool {
            if let last = lastMealCycle, TimeInterval(r.time - last) >= BoostEvents.mealQuietPeriod {
                lastMealCycle = nil
            }
            if Self.isConfirmed(r) {
                let new = lastMealCycle == nil
                lastMealCycle = r.time
                return new
            }
            // RECOVERING keeps an open episode but does not open one
            if r.v6State == "RECOVERING", lastMealCycle != nil { lastMealCycle = r.time }
            return false
        }
    }

    /// A meal's event while later cycles can still change it: the insulin given at confirmation, the confirm
    /// tranche's hold and what became of it. The record says what the tranche held back and what the final SMB
    /// carried of a release; the cycle's SMB is the part given.
    private struct MealNote {
        enum Outcome: Equatable {
            /// `units` of it given, this many seconds after the confirmation.
            case released(units: Double, after: Int)
            /// Withheld, dropped, a release a limit withheld, or, in a record from before the replaced units were
            /// kept, replaced by a later confirming cycle's split.
            case notReleased
            /// Replaced by a later confirming cycle's split, this many seconds after the confirmation; never given.
            case replaced(after: Int)
            /// A release a limit cut in a record from before the delivered part was kept, or no outcome within
            /// `holdFollowUp`: not told.
            case unknown
        }

        struct Hold {
            var units: Double
            var time: Int
            var outcome: Outcome?
        }

        /// The event's place in the list.
        let index: Int
        let confirm: BoostDecisionRecord
        /// Given at confirmation: the confirming cycle's SMB, or the meal engine's first within the look-ahead
        /// less a release in it.
        var units: Double?
        /// The hold whose outcome is still read.
        var hold: Hold?
        /// Holds later splits replaced, oldest first.
        var replaced: [Hold] = []

        init(confirm r: BoostDecisionRecord, index: Int) {
            self.index = index
            confirm = r
            units = r.dosed ? r.boost?.units : nil
            hold = BoostEvents.trancheHeld(r).map { Hold(units: $0, time: r.time) }
        }

        func isOpen(at time: Int) -> Bool {
            lookingAhead(at: time) || (hold != nil && hold?.outcome == nil)
        }

        private func lookingAhead(at time: Int) -> Bool {
            units == nil && TimeInterval(time - confirm.time) <= BoostEvents.mealDoseLookahead
        }

        /// A later cycle of the meal; true when it changed the event.
        mutating func step(_ r: BoostDecisionRecord) -> Bool {
            let release = BoostEvents.trancheRelease(r)
            var released: Double?
            if case let .delivered(units) = release { released = units }
            let heldNote = BoostEvents.trancheHeld(r)
            var changed = false
            if lookingAhead(at: r.time), let smb = BoostEvents.mealSMB(r) {
                let own = BoostDecisionRecord.round(smb - (released ?? 0), 3)
                if own > 0 {
                    units = own
                    changed = true
                    // this cycle's split takes the place of the confirming cycle's hold; one the record says replaced an
                    // open hold is told below
                    if let heldNote, r.trancheReplaced == nil || hold == nil || hold?.outcome != nil {
                        hold = Hold(units: heldNote, time: r.time)
                        return true
                    }
                }
            }
            guard var h = hold, h.outcome == nil else { return changed }
            if r.trancheReplaced != nil, let heldNote {
                // this cycle's split replaced the hold, whether or not a limit withheld its part now
                h.outcome = .replaced(after: r.time - confirm.time)
                replaced.append(h)
                hold = Hold(units: heldNote, time: r.time)
                return true
            }
            if heldNote != nil {
                h.outcome = .notReleased
            } else if let released {
                h.outcome = released > 0.0005 ? .released(units: released, after: r.time - confirm.time) : .notReleased
            } else if release != nil {
                h.outcome = .unknown
            } else if r.tranche == "withheld" || r.tranche?.hasPrefix("dropped ") == true {
                h.outcome = .notReleased
            } else if TimeInterval(r.time - h.time) > BoostEvents.holdFollowUp {
                h.outcome = .unknown
            } else {
                return changed
            }
            hold = h
            return true
        }

        /// "Meal confirmed · 0.7 U" with "0.8 U held (tranche), released 10 min later" (part of it: "0.8 U held
        /// (tranche), 0.5 U released 10 min later"; replaced: "0.8 U held (tranche), replaced 5 min later; 1.3 U held
        /// (tranche), …"); without insulin given at confirmation or released, "Meal detected" with "no dose: night".
        var event: BoostEvent {
            func minutes(_ seconds: Int) -> Int { Int((Double(seconds) / 60).rounded()) }
            var releasedLater = false
            let texts = (replaced + (hold.map { [$0] } ?? [])).map { (h: Hold) -> String in
                var text = "\(BoostHourStrip.unitsText(h.units)) held (tranche)"
                switch h.outcome {
                case let .released(units, after):
                    let part = units + 0.0005 < h.units ? " \(BoostHourStrip.unitsText(units))" : ""
                    text += ",\(part) released \(minutes(after)) min later"
                    releasedLater = true
                case .notReleased: text += ", not released"
                case let .replaced(after): text += ", replaced \(minutes(after)) min later"
                case .none,
                     .unknown: break
                }
                return text
            }
            let holdText = texts.isEmpty ? nil : texts.joined(separator: "; ")
            if let units { return BoostEvent(kind: .mealConfirmed, record: confirm, units: units, detail: holdText) }
            if releasedLater, let holdText {
                return BoostEvent(kind: .mealConfirmed, record: confirm, detail: "none at once: " + holdText)
            }
            let parts = [BoostEvents.noDoseReason(confirm), holdText].compactMap { $0 }
            let detail = parts.isEmpty ? "no dose" : "no dose: " + parts.joined(separator: "; ")
            return BoostEvent(kind: .mealDetected, record: confirm, detail: detail)
        }
    }

    /// The cap from its first capped cycle until it has been clear `capQuietPeriod`.
    private struct CapEpisode {
        var active = false
        var clearSince: Int?

        static func isCapped(_ r: BoostDecisionRecord) -> Bool {
            r.capReached == true || r.tier == "CUMULATIVE_SMB_CAP"
        }

        mutating func start(_ r: BoostDecisionRecord) {
            active = Self.isCapped(r)
            clearSince = active ? nil : r.time
        }

        /// The cap is reached anew at this cycle.
        mutating func step(_ r: BoostDecisionRecord) -> Bool {
            guard Self.isCapped(r) else {
                if clearSince == nil { clearSince = r.time }
                return false
            }
            if let since = clearSince, TimeInterval(r.time - since) >= BoostEvents.capQuietPeriod { active = false }
            clearSince = nil
            guard !active else { return false }
            active = true
            return true
        }
    }
}
