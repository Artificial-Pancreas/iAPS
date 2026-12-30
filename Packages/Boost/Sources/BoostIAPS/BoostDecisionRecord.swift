import Foundation

/// One loop cycle's Boost decision as the decision history keeps it. Short keys and rounded numbers keep an
/// entry small; glucose in mg/dL.
public struct BoostDecisionRecord: Codable, Equatable, Sendable, Identifiable {
    public enum Mode: String, Codable, Sendable {
        case dosing = "d"
        case logOnly = "l"
        /// Boost is enabled but Auto ISF ran this cycle.
        case stoodDown = "s"

        public var title: String {
            switch self {
            case .dosing: return "Boost dosing"
            case .logOnly: return "log only"
            case .stoodDown: return "Boost stood down (Auto ISF)"
            }
        }
    }

    public struct Dose: Codable, Equatable, Sendable {
        /// SMB, U
        public var units: Double?
        /// temp basal, U/h, and its minutes
        public var rate: Double?
        public var duration: Int?

        public init(units: Double?, rate: Double?, duration: Int?) {
            self.units = units.flatMap { BoostDecisionRecord.finite($0, 3) }
            self.rate = rate.flatMap { BoostDecisionRecord.finite($0, 3) }
            self.duration = duration
        }

        enum CodingKeys: String, CodingKey {
            case units = "u"
            case rate = "r"
            case duration = "d"
        }
    }

    /// Epoch seconds.
    public var time: Int
    public var mode: Mode
    /// What iAPS enacted, when Boost did not dose.
    public var enacted: Dose?
    /// Boost's answer; nil without a decision.
    public var boost: Dose?
    public var tier: String?
    public var v1Units: Double?
    public var v6State: String?
    public var v6Score: Double?
    public var v6Dose: Double?
    public var v6Drove: Bool?
    /// nil: the gate was open.
    public var gateClosedBy: String?
    public var nightMode: Bool?
    /// Inside night mode's period, whatever glucose, COB or a low temp target did to night mode itself; nil with
    /// night mode off, or a record from before this was kept.
    public var nightPeriod: Bool?
    public var limits: [String]?
    /// The 60-minute SMB cap was reached (nil: not).
    public var capReached: Bool?
    /// Why no SMB was allowed at all, other than night mode: "SMB preferences off" or "SMB off" (an override).
    public var smbBlocked: String?
    /// `smbBlocked` for the 15 minutes after a manual glucose entry.
    public static let calibrationBlocked = "manual glucose"
    /// V1 suspended for a low, so no SMB (nil: not, or a record from before this was kept).
    public var lowSuspend: Bool?
    /// The activity classifier read exercise (nil: not, or a record from before this was kept).
    public var exercise: Bool?
    /// A low in the last 45 minutes held Boost back (nil: not, or a record from before this was kept).
    public var postRescue: Bool?
    public var glucose: Double?
    public var delta: Double?
    public var iob: Double?
    public var cob: Double?
    public var eventualBG: Double?
    public var insulinReq: Double?
    /// The dosing ISF, mg/dL.
    public var isf: Double?
    /// The ISF's chain to `isf`: the profile ISF after the override, mg/dL; the ratio it is divided by and where
    /// that came from; then the activity profile % (nil: none) and the activity state behind it.
    public var profileISF: Double?
    public var sensitivityRatio: Double?
    public var sensitivitySource: BoostSensitivitySource?
    public var profilePercent: Double?
    public var profileCause: String?
    /// The current basal after the override, then after the activity profile %, U/h.
    public var profileBasal: Double?
    public var dosingBasal: Double?
    public var target: Double?
    public var mlHypoRisk: Double?
    public var mlMealLikely: Double?
    /// Steps, activity and sleep.
    public var environment: [String]?
    /// The confirm tranche: "held 0.6 U", "released 0.6 U", "dropped 0.6 U (state)". A record from before
    /// `trancheReleased` was kept quotes a release before the limits.
    public var tranche: String?
    /// The units this cycle's tranche split held back, whether or not the part now survived the limits; nil without a
    /// split, or a record from before this was kept.
    public var trancheHeld: Double?
    /// The units of an earlier hold this cycle's split replaced, U; nil without one, or a record from before this was
    /// kept.
    public var trancheReplaced: Double?
    /// What the final SMB carried of this cycle's tranche release, U (0: a limit withheld it); nil without a release,
    /// or a record from before this was kept.
    public var trancheReleased: Double?
    /// The meal engine's floors that raised its dose: "brake floor +0.3 U".
    public var floors: [String]?
    /// The pre-meal target: "72 (meal ~12:40 in 55 min)", "suppressed: temp target".
    public var preMeal: String?
    /// The 14-day low gate, when a setting reads it: "open (…)", "closed: …".
    public var lowGate: String?
    public var reason: String
    /// Why there was no decision.
    public var error: String?

    /// The longest reason kept, characters.
    public static let maxReasonLength = 2000

    public var id: String { "\(time)\(mode.rawValue)" }
    public var date: Date { Date(timeIntervalSince1970: TimeInterval(time)) }

    /// A non-finite number is left out (JSON has none).
    public init(date: Date, mode: Mode, decision: BoostDecision, enacted: Dose?) {
        time = Int(date.timeIntervalSince1970.rounded(.down))
        self.mode = mode
        self.enacted = enacted
        boost = Dose(units: decision.units, rate: decision.rate, duration: decision.duration)
        tier = decision.tier
        v1Units = decision.v1Units.flatMap { Self.finite($0, 3) }
        v6State = decision.v6State.rawValue
        v6Score = Self.finite(decision.v6Score, 3)
        v6Dose = Self.finite(decision.v6FinalDose, 3)
        v6Drove = decision.v6Drove ? true : nil
        gateClosedBy = decision.boostActive ? nil : (decision.gateClosedBy ?? "closed")
        nightMode = decision.nightModeActive ? true : nil
        nightPeriod = decision.nightModePeriod
        limits = decision.limits.isEmpty ? nil : decision.limits
        capReached = decision.cumulativeCapReached ? true : nil
        if decision.smbPreferencesOff {
            smbBlocked = "SMB preferences off"
        } else if decision.calibrationBlockMinutes != nil {
            smbBlocked = Self.calibrationBlocked
        } else if !decision.microBolusAllowed, !decision.nightModeActive {
            smbBlocked = "SMB off"
        }
        lowSuspend = decision.v1LowSuspend ? true : nil
        exercise = decision.exerciseActive ? true : nil
        postRescue = decision.postRescueWindow ? true : nil
        glucose = Self.finite(decision.glucose, 0)
        delta = Self.finite(decision.delta, 1)
        iob = decision.v1.iob.flatMap { Self.finite($0, 2) }
        cob = decision.v1.cob.flatMap { Self.finite($0, 0) }
        eventualBG = decision.eventualBG.flatMap { Self.finite($0, 0) }
        insulinReq = decision.insulinReq.flatMap { Self.finite($0, 2) }
        isf = Self.finite(decision.effectiveISF, 1)
        profileISF = Self.finite(decision.profileISF, 1)
        sensitivityRatio = decision.sensitivityRatio.flatMap { Self.finite($0, 2) }
        sensitivitySource = decision.sensitivityRatio == nil ? nil : decision.sensitivitySource
        if decision.profilePercent != 100 {
            profilePercent = Self.finite(decision.profilePercent, 0)
            profileCause = decision.profileCause
        }
        profileBasal = Self.finite(decision.profileBasal, 3)
        dosingBasal = Self.finite(decision.dosingBasal, 3)
        target = Self.finite(decision.targetBG, 0)
        mlHypoRisk = decision.mlHypoRisk.flatMap { Self.finite($0, 3) }
        mlMealLikely = decision.mlMealLikely.flatMap { Self.finite($0, 3) }
        environment = decision.environmentTags.isEmpty ? nil : decision.environmentTags
        tranche = decision.tranche?.shortText
        if let t = decision.tranche {
            trancheHeld = t.action == .held ? Self.finite(t.heldU, 3) : nil
            trancheReplaced = t.action == .held ? t.replacedU.flatMap { Self.finite($0, 3) } : nil
            trancheReleased = t.deliveredReleaseU.flatMap { Self.finite($0, 3) }
        }
        floors = decision.floorsApplied.isEmpty ? nil : decision.floorsApplied
        preMeal = decision.preMealNote
        lowGate = decision.lowExposureGate
        reason = Self.bounded(decision.reason)
    }

    public init(date: Date, mode: Mode, error: String, enacted: Dose?) {
        time = Int(date.timeIntervalSince1970.rounded(.down))
        self.mode = mode
        self.enacted = enacted
        reason = ""
        self.error = Self.bounded(error)
    }

    /// Boost's SMB and the enacted one differ (only where iAPS enacted its own decision).
    public var smbDiffers: Bool {
        guard let enacted else { return false }
        return abs((boost?.units ?? 0) - (enacted.units ?? 0)) > 0.0005
    }

    /// Boost's answer had an SMB, enacted or computed only.
    public var dosed: Bool { (boost?.units ?? 0) > 0 }

    /// Boost was enacted and its answer had an SMB.
    public var boostDosed: Bool { mode == .dosing && dosed }

    /// One line, for the log: who enacted what, what the other would have done, then Boost's internals.
    public var summaryLine: String {
        var parts = [enactedLine, otherLine]
        guard error == nil else { return parts.joined(separator: " | ") }
        parts.append("tier \(tier ?? "-")")
        if let readings = readingsText { parts.append(readings) }
        parts.append("meal state \(v6State ?? "-")" + (v6Drove == true ? ", meal engine drove the SMB" : ""))
        parts.append("gate " + (gateClosedBy.map { "closed: \($0)" } ?? "open"))
        if nightMode == true { parts.append("night mode") }
        if let limits { parts.append("limited by \(limits.joined(separator: ", "))") }
        if let environment { parts.append(environment.joined(separator: ", ")) }
        if let tranche { parts.append("tranche \(tranche)") }
        if let floors { parts.append(floors.joined(separator: ", ")) }
        if let preMeal { parts.append("pre-meal \(preMeal)") }
        if let lowGate { parts.append("low gate \(lowGate)") }
        return parts.joined(separator: " | ")
    }

    /// What the cycle read, for the log: "glucose 123, delta +2.0, IOB 1.25 U" (mg/dL; a missing number is left out).
    /// A cycle Boost doses has no iAPS suggestion in the log, so this is the only place they are.
    var readingsText: String? {
        var items: [String] = []
        if let glucose { items.append(String(format: "glucose %.0f", glucose)) }
        if let delta { items.append(String(format: "delta %+.1f", delta)) }
        if let iob { items.append(String(format: "IOB %.2f U", iob)) }
        return items.isEmpty ? nil : items.joined(separator: ", ")
    }

    static func round(_ x: Double, _ digits: Int) -> Double {
        guard x.isFinite else { return x }
        let scale = pow(10.0, Double(digits))
        return (x * scale).rounded() / scale
    }

    /// Rounded; nil when not finite.
    static func finite(_ x: Double, _ digits: Int) -> Double? {
        x.isFinite ? round(x, digits) : nil
    }

    static func bounded(_ text: String) -> String {
        text.count > maxReasonLength ? String(text.prefix(maxReasonLength)) + "…" : text
    }

    enum CodingKeys: String, CodingKey {
        case time = "t"
        case mode = "m"
        case enacted = "e"
        case boost = "b"
        case tier = "ti"
        case v1Units = "v1"
        case v6State = "vs"
        case v6Score = "vc"
        case v6Dose = "vd"
        case v6Drove = "vx"
        case gateClosedBy = "gc"
        case nightMode = "nm"
        case nightPeriod = "np"
        case limits = "li"
        case capReached = "cr"
        case smbBlocked = "sb"
        case lowSuspend = "ls"
        case exercise = "ex"
        case postRescue = "pr"
        case glucose = "bg"
        case delta = "dl"
        case iob = "io"
        case cob = "co"
        case eventualBG = "ev"
        case insulinReq = "ir"
        case isf = "is"
        case profileISF = "pi"
        case sensitivityRatio = "sr"
        case sensitivitySource = "ss"
        case profilePercent = "pp"
        case profileCause = "pc"
        case profileBasal = "pb"
        case dosingBasal = "db"
        case target = "tg"
        case mlHypoRisk = "mh"
        case mlMealLikely = "mm"
        case environment = "en"
        case tranche = "tr"
        case trancheHeld = "th"
        case trancheReplaced = "tp"
        case trancheReleased = "tl"
        case floors = "fa"
        case preMeal = "pm"
        case lowGate = "lg"
        case reason = "rs"
        case error = "er"
    }
}

// MARK: The ISF and the basal

public extension BoostDecisionRecord {
    /// "inactive 130%"; nil without an activity profile %.
    var activityProfileText: String? {
        profilePercent.map { "\(BoostDecision.activityWord(profileCause)) \(Self.numberText($0))%" }
    }

    /// "54 → 37 mg/dL (dynamic ISF ratio 1.12, inactive 130%)", or the dosing ISF alone when neither the ratio
    /// nor a profile % changed it; nil for a record from before the chain was kept. `glucose` formats mg/dL
    /// in the user's units, with or without the unit.
    func isfChain(_ glucose: (Double, Bool) -> String) -> String? {
        guard let isf, let profileISF else { return nil }
        var notes: [String] = []
        if let ratio = sensitivityRatio, abs(ratio - 1) > 0.0005 {
            notes.append("\(sensitivitySource?.ratioTitle ?? "ratio") \(String(format: "%.2f", ratio))")
        }
        if let activity = activityProfileText { notes.append(activity) }
        guard !notes.isEmpty else { return glucose(isf, true) }
        return "\(glucose(profileISF, false)) → \(glucose(isf, true)) (\(notes.joined(separator: ", ")))"
    }

    /// "0.80 → 1.04 U/h (inactive 130%)", or the basal alone without a profile %; nil for an older record.
    var basalChain: String? {
        guard let profileBasal, let dosingBasal else { return nil }
        guard let activity = activityProfileText else { return String(format: "%.2f U/h", dosingBasal) }
        return String(format: "%.2f → %.2f U/h", profileBasal, dosingBasal) + " (\(activity))"
    }
}

// MARK: Who did what

public extension BoostDecisionRecord {
    enum Actor: String, Sendable {
        case iAPS
        case boost = "Boost"
    }

    /// Whose suggestion the loop enacted; nil when Boost was dosing and had no decision (the cycle failed).
    var enactedBy: Actor? {
        switch mode {
        case .dosing: return error == nil ? .boost : nil
        case .logOnly,
             .stoodDown: return .iAPS
        }
    }

    /// iAPS's suggestion; nil when Boost dosed, as iAPS's algorithm did not run.
    var iapsDose: Dose? { mode == .dosing ? nil : enacted }

    /// The enacted suggestion, whoever made it.
    var enactedDose: Dose? { mode == .dosing ? boost : enacted }

    /// Boost's answer on a cycle iAPS enacted: computed only.
    var boostWouldHave: Dose? { mode == .dosing ? nil : boost }

    /// "SMB 0.40 U · temp 1.20 U/h × 30 min"; no temp means the running temp is left as it is.
    static func doseText(_ dose: Dose) -> String {
        "\(smbText(dose.units)) · \(tempText(dose))"
    }

    static func smbText(_ units: Double?) -> String {
        guard let units, units > 0 else { return "no SMB" }
        return String(format: "SMB %.2f U", units)
    }

    static func tempText(_ dose: Dose) -> String {
        guard let rate = dose.rate else { return "temp unchanged" }
        return String(format: "temp %.2f U/h", rate) + (dose.duration.map { " × \($0) min" } ?? "")
    }

    /// "Enacted by iAPS: …", or why nothing was.
    var enactedLine: String {
        switch enactedBy {
        case .boost: return "Enacted by Boost: \(boost.map(Self.doseText) ?? "-")"
        case .iAPS: return "Enacted by iAPS: \(enacted.map(Self.doseText) ?? "-")"
        case nil: return "Nothing enacted: Boost had no decision, the loop cycle failed"
        }
    }

    /// The side that was not enacted: iAPS did not run, or what Boost would have done.
    var otherLine: String {
        if mode == .dosing { return error.map { "iAPS not run; Boost: \($0)" } ?? "iAPS not run" }
        if let error { return "Boost would have: no decision (\(error))" }
        guard let boost else { return "Boost would have: -" }
        return "Boost would have: \(Self.doseText(boost))" + (differenceShort.map { " (\($0))" } ?? "")
    }

    /// Boost's SMB minus iAPS's, where iAPS enacted and Boost decided.
    var smbDifference: Double? {
        guard let iapsDose, let boost = boostWouldHave else { return nil }
        return Self.round((boost.units ?? 0) - (iapsDose.units ?? 0), 3)
    }

    /// Boost's temp rate minus iAPS's, when both set a temp.
    var rateDifference: Double? {
        guard let iaps = iapsDose?.rate, let boost = boostWouldHave?.rate else { return nil }
        return Self.round(boost - iaps, 3)
    }

    /// "SMB +0.40 U, temp −0.20 U/h"; nil when Boost would have done the same.
    var differenceShort: String? {
        guard let iapsDose, let boost = boostWouldHave else { return nil }
        var parts: [String] = []
        if let smb = smbDifference, abs(smb) > 0.0005 { parts.append(String(format: "SMB %+.2f U", smb)) }
        if let rate = rateDifference {
            if abs(rate) > 0.0005 { parts.append(String(format: "temp %+.2f U/h", rate)) }
        } else if (iapsDose.rate == nil) != (boost.rate == nil) {
            parts.append(boost.rate == nil ? "temp left unchanged" : "temp set")
        }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// "Boost would have given 0.40 U more SMB, and a temp of 1.20 U/h × 30 min instead of a temp of 0.80 U/h × 30 min."
    var differenceSentence: String? {
        guard let iapsDose, let boost = boostWouldHave else { return nil }
        let smb = smbDifference ?? 0
        var sentence: String
        if abs(smb) <= 0.0005 {
            sentence = "Boost would have given the same SMB"
        } else {
            sentence = String(format: "Boost would have given %.2f U %@ SMB", abs(smb), smb > 0 ? "more" : "less")
        }
        let iapsTemp = Self.tempText(iapsDose)
        let boostTemp = Self.tempText(boost)
        if iapsTemp == boostTemp {
            sentence += " and the same temp"
        } else {
            func plain(_ t: String) -> String {
                t == "temp unchanged" ? "leaving the temp unchanged" : "a temp of " + t.dropFirst("temp ".count)
            }
            sentence += ", and \(plain(boostTemp)) instead of \(plain(iapsTemp))"
        }
        return sentence + "."
    }
}

// MARK: Fields and export

public extension BoostDecisionRecord {
    struct Field: Sendable {
        public let name: String
        public let title: String
        public let value: Value
    }

    enum Value: Sendable {
        case text(String)
        case number(Double)
        /// mg/dL
        case glucose(Double)
        case flag(Bool)
        case none
    }

    /// Every field, in the export's column order.
    var fields: [Field] {
        func asNumber(_ x: Double?) -> Value { x.map { .number($0) } ?? .none }
        func asGlucose(_ x: Double?) -> Value { x.map { .glucose($0) } ?? .none }
        func asText(_ x: String?) -> Value { x.map { .text($0) } ?? .none }
        return [
            Field(name: "time", title: "Time", value: .text(ISO8601DateFormatter().string(from: date))),
            Field(name: "mode", title: "Mode", value: .text(mode.title)),
            Field(name: "enacted_by", title: "Enacted by", value: .text(enactedBy?.rawValue ?? "nothing")),
            Field(name: "iaps_run", title: "iAPS run", value: .flag(mode != .dosing)),
            Field(name: "iaps_smb", title: "iAPS SMB", value: asNumber(iapsDose?.units)),
            Field(name: "iaps_rate", title: "iAPS temp", value: asNumber(iapsDose?.rate)),
            Field(name: "iaps_duration", title: "iAPS temp minutes", value: asNumber(iapsDose?.duration.map(Double.init))),
            Field(name: "boost_enacted", title: "Boost enacted", value: .flag(enactedBy == .boost)),
            Field(name: "boost_smb", title: "Boost SMB", value: asNumber(boost?.units)),
            Field(name: "boost_rate", title: "Boost temp", value: asNumber(boost?.rate)),
            Field(name: "boost_duration", title: "Boost temp minutes", value: asNumber(boost?.duration.map(Double.init))),
            Field(name: "boost_minus_iaps_smb", title: "Boost − iAPS SMB", value: asNumber(smbDifference)),
            Field(name: "tier", title: "Tier", value: asText(tier)),
            Field(name: "v1_smb", title: "Tier engine SMB (V1)", value: asNumber(v1Units)),
            Field(name: "v6_state", title: "Meal state (V6)", value: asText(v6State)),
            Field(name: "v6_score", title: "Meal score", value: asNumber(v6Score)),
            Field(name: "v6_dose", title: "Meal engine dose", value: asNumber(v6Dose)),
            Field(name: "v6_drove", title: "Meal engine drove the SMB", value: boost == nil ? .none : .flag(v6Drove ?? false)),
            Field(
                name: "gate",
                title: "Gate",
                value: boost == nil ? .none : .text(gateClosedBy.map { "closed: \($0)" } ?? "open")
            ),
            Field(name: "night_mode", title: "Night mode", value: boost == nil ? .none : .flag(nightMode ?? false)),
            Field(name: "limits", title: "Limits", value: asText(limits?.joined(separator: ", "))),
            Field(name: "cap_reached", title: "60-minute cap reached", value: boost == nil ? .none : .flag(capReached ?? false)),
            Field(name: "smb_blocked", title: "SMB not allowed", value: asText(smbBlocked)),
            Field(name: "glucose_mgdl", title: "Glucose", value: asGlucose(glucose)),
            Field(name: "delta_mgdl", title: "Delta", value: asGlucose(delta)),
            Field(name: "iob", title: "IOB", value: asNumber(iob)),
            Field(name: "cob", title: "COB", value: asNumber(cob)),
            Field(name: "eventual_bg_mgdl", title: "Eventual BG", value: asGlucose(eventualBG)),
            Field(name: "insulin_req", title: "Insulin required", value: asNumber(insulinReq)),
            Field(name: "isf_mgdl", title: "ISF", value: asGlucose(isf)),
            Field(name: "target_mgdl", title: "Target", value: asGlucose(target)),
            Field(name: "ml_hypo_risk", title: "Hypo risk (model)", value: asNumber(mlHypoRisk)),
            Field(name: "ml_meal_likely", title: "Meal likely (model)", value: asNumber(mlMealLikely)),
            Field(name: "activity", title: "Steps, activity, sleep", value: asText(environment?.joined(separator: ", "))),
            Field(name: "error", title: "No decision", value: asText(error)),
            Field(name: "reason", title: "Reason", value: asText(reason.isEmpty ? nil : reason))
        ]
    }

    /// CSV with a header row, glucose in mg/dL.
    static func csv(_ records: [BoostDecisionRecord]) -> String {
        let header = (records.first?.fields ?? BoostDecisionRecord(date: Date(), mode: .logOnly, error: "", enacted: nil).fields)
            .map(\.name)
        var lines = [header.joined(separator: ",")]
        for record in records {
            lines.append(record.fields.map { csvCell($0.value) }.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// An array of objects keyed by the field names, glucose in mg/dL; empty fields left out.
    static func json(_ records: [BoostDecisionRecord]) throws -> Data {
        let objects: [[String: Any]] = records.map { record in
            var object: [String: Any] = [:]
            for field in record.fields {
                switch field.value {
                case let .text(s): object[field.name] = s
                case let .glucose(x),
                     let .number(x): object[field.name] = x
                case let .flag(b): object[field.name] = b
                case .none: break
                }
            }
            return object
        }
        return try JSONSerialization.data(withJSONObject: objects, options: [.prettyPrinted, .sortedKeys])
    }

    private static func csvCell(_ value: Value) -> String {
        let text: String
        switch value {
        case let .text(s): text = s
        case let .glucose(x),
             let .number(x): text = numberText(x)
        case let .flag(b): text = b ? "true" : "false"
        case .none: text = ""
        }
        guard text.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return text }
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// Up to 3 decimals, no trailing zeros, "." as the separator.
    static func numberText(_ x: Double) -> String {
        guard x.isFinite else { return "" }
        var s = String(format: "%.3f", x)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s == "-0" ? "0" : s
    }
}

/// The decision history's retention: newest first, at most `maxAge` old and `maxCount` long.
public enum BoostDecisionHistory {
    public static let maxAge: TimeInterval = 7 * 86400
    /// 7 days of 5-minute cycles with room to spare; with more frequent loops this bounds the file first.
    public static let maxCount = 3000

    public static func pruned(_ records: [BoostDecisionRecord], now: Date) -> [BoostDecisionRecord] {
        let cutoff = Int((now.timeIntervalSince1970 - maxAge).rounded(.down))
        return Array(records.sorted { $0.time > $1.time }.prefix { $0.time >= cutoff }.prefix(maxCount))
    }
}
