import Foundation
import OrefModels

/// What the Home screen knows of Boost: the last hour of its decisions, the chart's 24 hours of them, and the
/// settings that decide whether either shows. Published after the fact; nothing on the dosing path waits for it.
public struct BoostHomeState: Equatable, Sendable {
    /// Newest first: the decisions of the hour before the last update and the newest one before that hour
    /// (`BoostHourStrip.window`).
    public var recent: [BoostDecisionRecord] = []
    /// Boost doses (log only does not count: the Home row stays as without Boost).
    public var enabled = false
    public var useSteps = false
    /// Built whether or not Boost doses: the settings may change before the next decision.
    public var timeline = BoostChartTimeline()
    /// Newest first, the last `BoostEvents.window`; built whether or not Boost doses.
    public var events: [BoostEvent] = []

    public init() {}

    public var latest: BoostDecisionRecord? { recent.first }

    /// The Home chart's; nil unless Boost is enabled.
    public var chartTimeline: BoostChartTimeline? { enabled ? timeline : nil }

    /// The event list's: empty unless Boost is enabled.
    public var shownEvents: [BoostEvent] { enabled ? events : [] }

    /// The chart lane's: the shown events the lane draws.
    public var chartEvents: [BoostEvent] { shownEvents.filter(\.kind.onChart) }

    public mutating func apply(_ settings: BoostSettings) {
        enabled = settings.enabled
        useSteps = settings.useSteps
    }

    /// From the whole decision history, newest first.
    public mutating func update(history: [BoostDecisionRecord], now: Date) {
        recent = BoostHourStrip.window(history, now: now)
        timeline = BoostChartTimeline.make(history, now: now)
        events = BoostEvents.make(history, now: now)
    }
}

/// The Home strip: Boost now (the latest decision, or how long there has been none), the mode it runs in, the SMBs
/// in pump history in the last 60 minutes; with steps on, the steps and the activity profile %. The view only lays
/// this out.
public struct BoostHourStrip: Equatable, Sendable {
    /// One colour each: nothing happening, dosing, the meal engine watching, paused on purpose, a limit held the
    /// SMB back, needs attention.
    public enum Category: CaseIterable, Equatable, Sendable {
        case idle
        case acting
        case watching
        case paused
        case limited
        case problem
    }

    /// What Boost does: the value and a caption saying who gave the dose or why there was none, with a shorter
    /// caption for a narrow column.
    public struct Now: Equatable, Sendable {
        public var symbol: String
        /// A state word or the dose.
        public var value: String
        public var caption: String
        public var shortCaption: String
        public var category: Category

        init(symbol: String, value: String, caption: String, short: String? = nil, category: Category) {
            self.symbol = symbol
            self.value = value
            self.caption = caption
            shortCaption = short ?? caption
            self.category = category
        }
    }

    /// A mode the environment or the targets put Boost in that changes what it does. In precedence order: the first
    /// that applies is shown.
    public enum ModeKind: CaseIterable, Equatable, Sendable {
        case asleep
        case lieIn
        case preSleep
        case nightWindow
        case highTempTarget
        case exercise
        case afterLow
        case recovery
        case preMeal

        public var symbol: String {
            switch self {
            case .asleep: return "moon.zzz"
            case .lieIn: return "bed.double"
            case .preSleep: return "powersleep"
            case .nightWindow: return "moon.stars"
            case .highTempTarget: return "scope"
            case .exercise: return "figure.run"
            case .afterLow: return "lifepreserver"
            case .recovery: return "figure.cooldown"
            case .preMeal: return "fork.knife.circle"
            }
        }

        public var caption: String {
            switch self {
            case .asleep: return "asleep"
            case .lieIn: return "lie-in"
            case .preSleep: return "pre-sleep"
            case .nightWindow: return "night"
            case .highTempTarget: return "high target"
            case .exercise: return "exercise"
            case .afterLow: return "after low"
            case .recovery: return "recovery"
            case .preMeal: return "pre-meal"
            }
        }
    }

    public struct Mode: Equatable, Sendable {
        public var kind: ModeKind
        /// The mode is why the now part reads paused: drawn in the paused colour.
        public var pausing: Bool
    }

    public struct Steps: Equatable, Sendable {
        public var symbol: String
        public var value: String
        /// The step counter gave no answer.
        public var unavailable: Bool
    }

    /// The activity profile %: the activity section's second row.
    public struct Profile: Equatable, Sendable {
        /// "130%", "100%"; the placeholder without an environment.
        public var value: String
        /// "130% inactive"; the placeholder without an environment; nil at 100% (no second row).
        public var line: String?
        /// "130% inact".
        public var shortLine: String?
        /// Other than 100: emphasised.
        public var changed: Bool
    }

    public static let hour: TimeInterval = 60 * 60
    /// A latest decision older than this is stale.
    public static let staleAfter: TimeInterval = 12 * 60
    /// A decision at most this far ahead of `now` counts as now (the caller's clock may lag the record's);
    /// one further ahead is ignored.
    public static let futureTolerance: TimeInterval = 60
    /// What an empty value shows.
    public static let placeholder = "\u{2013}"
    public static let totalCaption = "60 min"

    public var now: Now
    /// nil: none applies, or no decision.
    public var mode: Mode?
    /// The SMBs in pump history in the last 60 minutes, whoever decided them, U: what the 60-minute SMB cap counts.
    public var hourTotal: Double
    /// Both present exactly when steps are on.
    public var steps: Steps?
    public var profile: Profile?
    public var stale: Bool
    /// The decision `now` describes; nil before the first.
    public var latest: BoostDecisionRecord?

    /// The total's figure: "0.5"; the placeholder (drawn dim) without an SMB in pump history in the hour.
    public var totalValue: String { hourTotal > 0 ? Self.number(hourTotal) : Self.placeholder }

    /// "U", nil with the placeholder.
    public var totalUnit: String? { hourTotal > 0 ? "U" : nil }

    /// nil unless Boost is enabled. `pumpHistory` in any order; only its SMBs count (`smbs`).
    public static func make(_ home: BoostHomeState, pumpHistory: [PumpHistoryEvent], now: Date) -> BoostHourStrip? {
        guard home.enabled else { return nil }
        return make(home.recent, pumpHistory: pumpHistory, now: now, useSteps: home.useSteps)
    }

    /// The SMBs among pump history events, as the 60-minute SMB cap counts them.
    public static func smbs(_ pumpHistory: [PumpHistoryEvent]) -> [PumpHistoryEvent] {
        pumpHistory.filter(BoostInputAssembly.isSMB)
    }

    public static func make(
        _ records: [BoostDecisionRecord],
        pumpHistory: [PumpHistoryEvent],
        now: Date,
        useSteps: Bool
    ) -> BoostHourStrip {
        let usable = records
            .filter { $0.date.timeIntervalSince(now) <= futureTolerance }
            .sorted { $0.time < $1.time }
        let latest = usable.last
        var current = latest.map(nowPart) ?? Now(
            symbol: "hourglass", value: "Waiting", caption: "no decision yet", short: "no decision", category: .idle
        )
        var stale = false
        if let latest, now.timeIntervalSince(latest.date) > staleAfter {
            stale = true
            current = Now(
                symbol: "clock", value: ageText(now.timeIntervalSince(latest.date)), caption: "no new decision",
                short: "no update", category: .problem
            )
        }
        let delivered = BoostInputAssembly.smbHistory(pumpHistory, nowMs: now.timeIntervalSince1970 * 1000).volume60Min
        return BoostHourStrip(
            now: current,
            mode: latest.flatMap(modePart),
            hourTotal: BoostDecisionRecord.round(delivered, 3),
            steps: useSteps ? stepsPart(latest) : nil,
            profile: useSteps ? profilePart(latest) : nil,
            stale: stale,
            latest: latest
        )
    }

    /// The entries of the hour before `now` from a history sorted newest first, and the newest one before that
    /// hour: the latest decision when the hour has none.
    public static func window(_ newestFirst: [BoostDecisionRecord], now: Date) -> [BoostDecisionRecord] {
        let start = Int((now.timeIntervalSince1970 - hour).rounded(.down))
        let inHour = newestFirst.prefix { $0.time >= start }
        return Array(newestFirst.prefix(inHour.count + 1))
    }

    // MARK: Now

    /// A failure, a stand-down or log only, a dose, then why there was none: a low predicted, SMBs off, a pause
    /// (night mode, the gate), a cap; else the meal engine watching, or idle. A pause the mode section explains
    /// says what Boost still does; one it does not names its cause.
    static func nowPart(_ r: BoostDecisionRecord) -> Now {
        if r.error != nil {
            return Now(symbol: "exclamationmark.triangle", value: "Failed", caption: "no decision", category: .problem)
        }
        switch r.mode {
        case .stoodDown:
            return Now(
                symbol: "pause.circle", value: "Paused", caption: "Auto ISF running", short: "Auto ISF",
                category: .paused
            )
        case .logOnly:
            return Now(
                symbol: "pause.circle", value: "Log only", caption: "Boost not dosing", short: "not dosing",
                category: .paused
            )
        case .dosing: break
        }
        if let units = r.boost?.units, units > 0 { return dosePart(r, units: units) }
        if r.lowSuspend == true {
            return Now(
                symbol: "arrow.down.right.circle", value: "No SMB", caption: "low predicted", short: "low ahead",
                category: .limited
            )
        }
        if let blocked = r.smbBlocked {
            if blocked == "SMB preferences off" {
                return Now(
                    symbol: "nosign", value: "SMBs off", caption: "SMB preferences", short: "SMB prefs", category: .limited
                )
            }
            if blocked == BoostDecisionRecord.calibrationBlocked {
                return Now(
                    symbol: "nosign", value: "SMBs off", caption: "manual glucose", short: "manual BG", category: .limited
                )
            }
            return Now(symbol: "nosign", value: "SMBs off", caption: "by an override", short: "override", category: .limited)
        }
        if r.nightMode == true {
            return Now(symbol: "pause.circle", value: "Paused", caption: "night mode", category: .paused)
        }
        if let gate = r.gateClosedBy {
            if let kind = mode(r), explains(kind, r) {
                return Now(symbol: "pause.circle", value: "Paused", caption: "oref1 only", category: .paused)
            }
            switch gate {
            case "sleep": return Now(symbol: "pause.circle", value: "Paused", caption: "asleep", category: .paused)
            case "high temp target":
                return Now(
                    symbol: "pause.circle",
                    value: "Paused",
                    caption: "high temp target",
                    short: "high TT",
                    category: .paused
                )
            case "high override target":
                return Now(
                    symbol: "pause.circle",
                    value: "Paused",
                    caption: "high override target",
                    short: "high override",
                    category: .paused
                )
            case "closed": return Now(symbol: "pause.circle", value: "Paused", caption: "gate closed", category: .paused)
            default: return Now(symbol: "pause.circle", value: "Paused", caption: gate, category: .paused)
            }
        }
        if r.capReached == true || r.tier == "CUMULATIVE_SMB_CAP" {
            return Now(
                symbol: "arrow.down.to.line", value: "Capped", caption: "60-min SMB cap", short: "60-min cap",
                category: .limited
            )
        }
        if let limit = r.limits?.first(where: { $0 == "max IOB" || $0 == "max bolus" || $0 == "recovery target" }) {
            return Now(symbol: "arrow.down.to.line", value: "Capped", caption: limit, category: .limited)
        }
        if let state = r.v6State, state != "IDLE" {
            switch state {
            case "OBSERVING":
                return Now(symbol: "eye", value: "Watching", caption: "possible meal", short: "maybe meal", category: .watching)
            case "CONFIRMED":
                return Now(symbol: "fork.knife", value: "Meal", caption: "confirmed", category: .watching)
            case "COMMITTED":
                return Now(symbol: "fork.knife", value: "Committed", caption: "meal", category: .watching)
            case "RECOVERING":
                return Now(
                    symbol: "fork.knife", value: "Recovering", caption: "after a meal", short: "after meal",
                    category: .watching
                )
            default:
                return Now(symbol: "fork.knife", value: state.capitalized, caption: "meal", category: .watching)
            }
        }
        if r.limits?.contains("smb interval") == true {
            return Now(symbol: "bolt", value: "Idle", caption: "SMB interval", short: "interval", category: .idle)
        }
        return Now(symbol: "bolt", value: "Idle", caption: "no SMB needed", short: "none needed", category: .idle)
    }

    /// The dose, and who gave it: the meal engine with its state, or the tier; a cap that cut it named after, and
    /// alone in the short caption.
    private static func dosePart(_ r: BoostDecisionRecord, units: Double) -> Now {
        var caption: String
        var short: String
        let symbol: String
        if r.mealEngineGaveSMB {
            symbol = "fork.knife"
            switch r.v6State {
            case "COMMITTED",
                 "CONFIRMED",
                 "OBSERVING",
                 "RECOVERING": caption = "meal " + (r.v6State ?? "").lowercased()
            default: caption = "meal engine"
            }
            short = "meal"
        } else {
            symbol = tierSymbol(r.tier)
            let tier = shortTier(r.tier)
            caption = tier.map { "SMB · \($0)" } ?? "SMB"
            short = tier ?? "SMB"
        }
        if let limit = r.limits?.first(where: { $0 == "max IOB" || $0 == "max bolus" || $0 == "recovery target" }) {
            caption += " · \(limit)"
            short = limit
        }
        return Now(symbol: symbol, value: unitsText(units), caption: caption, short: short, category: .acting)
    }

    // MARK: Mode

    /// The first mode in `ModeKind` order that applies to the decision.
    public static func mode(_ r: BoostDecisionRecord) -> ModeKind? {
        ModeKind.allCases.first { applies($0, r) }
    }

    static func modePart(_ r: BoostDecisionRecord) -> Mode? {
        guard let kind = mode(r) else { return nil }
        let pausedByIt = r.error == nil && r.mode == .dosing && nowPart(r).category == .paused
            && (r.nightMode == true || r.gateClosedBy != nil) && explains(kind, r)
        return Mode(kind: kind, pausing: pausedByIt)
    }

    /// From the gate's cause, the sleep and lie-in tags, the exercise flag (or, in an older record, an exercise
    /// state's tag), the recovery tag, the post-rescue flag and the pre-meal target's note.
    static func applies(_ kind: ModeKind, _ r: BoostDecisionRecord) -> Bool {
        let tags = r.environment ?? []
        switch kind {
        case .asleep:
            // the detector's hold after a boundary exit closes the gate as sleep does
            return tags.contains("sleep sleeping") || tags.contains("sleep hold")
                || (r.gateClosedBy == "sleep" && !tags.contains("sleep preSleep"))
        case .lieIn:
            // a lie-in after getting up still holds night mode
            return tags.contains("lie-in") || r.gateClosedBy == "lie-in"
                || (tags.contains("lie-in (woke)") && r.nightMode == true)
        case .preSleep: return tags.contains("sleep preSleep")
        case .nightWindow: return r.gateClosedBy == "night window"
        case .highTempTarget: return isHighTarget(r.gateClosedBy)
        case .exercise: return r.exercise == true || tags.contains(where: isExerciseTag)
        case .afterLow: return r.postRescue == true
        case .recovery: return tags.contains { $0.hasPrefix("recovery ") }
        case .preMeal: return r.preMeal?.first?.isNumber == true
        }
    }

    /// A high temp target, or an override's target without one, closed the gate.
    static func isHighTarget(_ gateClosedBy: String?) -> Bool {
        gateClosedBy == "high temp target" || gateClosedBy == "high override target"
    }

    /// The mode on its own closes the gate or starts night mode, as the record's pause says.
    static func explains(_ kind: ModeKind, _ r: BoostDecisionRecord) -> Bool {
        switch kind {
        case .asleep,
             .lieIn,
             .nightWindow: return true
        case .preSleep: return r.gateClosedBy == "sleep" || r.nightMode == true
        case .highTempTarget: return isHighTarget(r.gateClosedBy)
        case .afterLow,
             .exercise,
             .preMeal,
             .recovery: return false
        }
    }

    /// "activity active 80%", "activity vigorousAerobic": not the target, not a % an override held.
    private static func isExerciseTag(_ tag: String) -> Bool {
        guard tag.hasPrefix("activity "), !tag.hasPrefix("activity target"), !tag.contains("held") else { return false }
        let state = tag.dropFirst("activity ".count).split(separator: " ").first.map(String.init) ?? ""
        return ["active", "vigorousAerobic", "moderateAerobic", "lightAerobic", "resistance"].contains(state)
    }

    // MARK: Steps and the profile %

    /// The steps in the last hour from the latest decision's "steps 5/15/30/60" tag.
    static func stepsPart(_ r: BoostDecisionRecord?) -> Steps {
        let tags = r?.environment ?? []
        if tags.contains(where: { $0.hasPrefix("steps unavailable") }) {
            return Steps(symbol: "figure.walk.motion.trianglebadge.exclamationmark", value: placeholder, unavailable: true)
        }
        let count = r.flatMap(steps).map(String.init) ?? placeholder
        return Steps(symbol: "figure.walk", value: count, unavailable: false)
    }

    /// The profile % the latest decision dosed with and the activity state behind it; a % an override held is 100
    /// under it.
    static func profilePart(_ r: BoostDecisionRecord?) -> Profile {
        guard let r, !(r.environment ?? []).isEmpty else {
            return Profile(value: placeholder, line: placeholder, shortLine: placeholder, changed: false)
        }
        guard let percent = r.profilePercent else {
            return Profile(value: "100%", line: nil, shortLine: nil, changed: false)
        }
        let value = "\(BoostDecisionRecord.numberText(percent))%"
        let word = BoostDecision.activityWord(r.profileCause)
        let short = word == "inactive" ? "inact" : word
        return Profile(value: value, line: "\(value) \(word)", shortLine: "\(value) \(short)", changed: true)
    }

    /// Steps in the last hour, from the cycle's "steps 5/15/30/60" tag.
    static func steps(_ r: BoostDecisionRecord) -> Int? {
        guard let tag = r.environment?.first(where: { $0.hasPrefix("steps ") && !$0.hasPrefix("steps unavailable") })
        else { return nil }
        let counts = tag.dropFirst("steps ".count).split(separator: "/").compactMap { Int($0) }
        guard counts.count == 4 else { return nil }
        return counts[3]
    }

    // MARK: Text

    /// V1's tier names, short.
    public static func shortTier(_ tier: String?) -> String? {
        guard let tier, tier != "NONE", !tier.isEmpty else { return nil }
        switch tier {
        case "COB_PRIMARY": return "COB 1"
        case "COB_SECONDARY": return "COB 2"
        case "UAM_BOOST": return "UAM"
        case "UAM_HIGH_BOOST": return "UAM high"
        case "PERCENT_SCALE": return "% scale"
        case "ACCELERATION": return "accel"
        case "ENHANCED_OREF1": return "oref1+"
        case "REGULAR_OREF1": return "oref1"
        case "CUMULATIVE_SMB_CAP": return "60m cap"
        default: return tier.lowercased().replacingOccurrences(of: "_", with: " ")
        }
    }

    /// The tier's level as a gauge's needle: low for regular oref1, middle for enhanced oref1 and the percent
    /// scale, high for the UAM, acceleration and carb tiers.
    public static func tierSymbol(_ tier: String?) -> String {
        switch tier {
        case "REGULAR_OREF1": return "gauge.low"
        case "ACCELERATION",
             "COB_PRIMARY",
             "COB_SECONDARY",
             "UAM_BOOST",
             "UAM_HIGH_BOOST": return "gauge.high"
        default: return "gauge.medium"
        }
    }

    /// "0.7 U", "0.35 U", "1.0 U".
    static func unitsText(_ units: Double) -> String {
        number(units) + " U"
    }

    /// "0.7", "0.35", "1.0".
    static func number(_ units: Double) -> String {
        var text = String(format: "%.2f", units)
        if text.hasSuffix("0") { text.removeLast() }
        return text
    }

    /// "12 min", "2 h", "3 d".
    static func ageText(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        if minutes < 60 { return "\(minutes) min" }
        if minutes < 24 * 60 { return "\(minutes / 60) h" }
        return "\(minutes / (24 * 60)) d"
    }
}

public extension BoostDecisionRecord {
    /// The meal engine gave this cycle's SMB rather than the tier: it drove the SMB in a meal state, raised it
    /// above V1's, or V1 had no tier.
    var mealEngineGaveSMB: Bool {
        guard boostDosed, v6Drove == true else { return false }
        if v6State == "CONFIRMED" || v6State == "COMMITTED" { return true }
        if BoostHourStrip.shortTier(tier) == nil { return true }
        return (boost?.units ?? 0) > (v1Units ?? 0) + 0.0005
    }

    /// The first reason that kept Boost from dosing: no decision, the SMB switches, night mode, the gate, the
    /// 60-minute cap, then a max IOB or max bolus limit. The history's "Blocked" filter and the model log's
    /// `blocked` column.
    var blockedReason: String? {
        if error != nil { return "no decision" }
        if smbBlocked == "SMB preferences off" { return "SMB prefs off" }
        if let smbBlocked { return smbBlocked }
        if nightMode == true { return "night mode" }
        if let gate = gateClosedBy {
            switch gate {
            case "night window": return "gate: night"
            case "sleep": return "gate: asleep"
            case "high temp target": return "gate: high TT"
            case "high override target": return "gate: high override"
            default: return "gate: \(gate)"
            }
        }
        if capReached == true || tier == "CUMULATIVE_SMB_CAP" { return "60m cap" }
        if let limit = limits?.first(where: { $0 == "max IOB" || $0 == "max bolus" || $0 == "recovery target" }) { return limit }
        return nil
    }
}
