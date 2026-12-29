import Foundation

struct WatchState: Codable {
    var glucose: String?
    var trend: String?
    var trendRaw: String?
    var delta: String?
    var glucoseDate: Date?
    var glucoseDateInterval: UInt64?
    var lastLoopDate: Date?
    var lastLoopDateInterval: UInt64?
    var bolusIncrement: Decimal?
    var maxCOB: Decimal?
    var maxBolus: Decimal?
    var carbsRequired: Decimal?
    var bolusRecommended: Decimal?
    var iob: Decimal?
    var cob: Decimal?
    var tempTargets: [TempTargetWatchPreset] = []
    var overrides: [OverridePresets_] = []
    var bolusAfterCarbs: Bool?
    var eventualBG: String?
    var eventualBGRaw: String?
    var displayOnWatch: AwConfig?
    var displayFatAndProteinOnWatch: Bool?
    var confirmBolusFaster: Bool?
    var profilesOrTempTargets: Bool?
    var useNewCalc: Bool?
    var isf: Decimal?
    var override: String?
    var target: Decimal?
    var carbRatio: Decimal?
    var eventualGlucose: Decimal?
    var deltaBG: Decimal?
    var minPredBG: Decimal?
    /// the watch app's main-screen chart; nil (an older phone app) means on
    var showChart: Bool?
    /// save workouts recorded on the watch to Health; nil (an older phone app) means off
    var saveWorkouts: Bool?
    /// `WatchDisplayItem` raw value of the second item under the chart; nil or unknown (an older phone's "delta")
    /// means none
    var secondDisplayOnWatch: String?
    /// the delta in the watch app's glucose rows; nil (an older phone app) means off
    var showDelta: Bool?
    /// the eventual glucose over the watch app's chart; nil (an older phone app) means on
    var showEventual: Bool?
    /// `WatchQuickAction` raw value of the main page's button; nil (an older phone app) or unknown means none
    var quickAction: String?
    /// `WatchQuickActionTrigger` raw value; nil or unknown means a tap
    var quickActionTrigger: String?
    /// the basal and the latest automatic bolus for the dosing line; nil from an older phone app
    var dosing: WatchDosing?
    /// the phone's glucose units are mmol/L; nil from an older phone app
    var glucoseMmol: Bool?
    /// the temp target running on the phone, preset or not; nil without one or from an older phone app
    var runningTempTarget: WatchRunningTempTarget?
    /// overrides go up to 400 % instead of 200 %; nil (an older phone app) means no
    var extendedOverrides: Bool?
    /// the last `GlucoseChartTreatments.lookBack` of boluses and temp basals for the watch app's charts; only to the
    /// watch, not to Garmin. Nil from an older phone app
    var chartTreatments: GlucoseChartTreatments?

    var showsChart: Bool { showChart ?? true }
    var savesWorkouts: Bool { saveWorkouts ?? false }
    var showsDelta: Bool { showDelta ?? false }
    var showsEventual: Bool { showEventual ?? true }
    var secondDisplayItem: WatchDisplayItem {
        secondDisplayOnWatch.flatMap(WatchDisplayItem.init(rawValue:)) ?? .empty
    }

    var chosenQuickAction: WatchQuickAction { WatchQuickAction(stored: quickAction) }
    var chosenQuickActionTrigger: WatchQuickActionTrigger { WatchQuickActionTrigger(stored: quickActionTrigger) }
}

/// The pump's basal and the loop's latest automatic bolus, for the watch app's dosing line; display only.
/// Each field decodes on its own, so phone and watch builds of different ages keep working.
struct WatchDosing: Codable, Equatable, Sendable {
    /// U/h of the running temp basal; nil when none runs
    var tempBasalRate: Decimal?
    /// when that temp basal runs out
    var tempBasalEnd: Date?
    /// U/h the basal profile has now
    var scheduledBasalRate: Decimal?
    var isSuspended: Bool?
    /// units of the newest automatic bolus (SMB) within `bolusLookBack`
    var bolusAmount: Decimal?
    var bolusDate: Date?

    /// how far back the phone looks for an automatic bolus, and how long the watch shows it
    static let bolusLookBack: TimeInterval = 3 * 60 * 60

    init(
        tempBasalRate: Decimal? = nil,
        tempBasalEnd: Date? = nil,
        scheduledBasalRate: Decimal? = nil,
        isSuspended: Bool? = nil,
        bolusAmount: Decimal? = nil,
        bolusDate: Date? = nil
    ) {
        self.tempBasalRate = tempBasalRate
        self.tempBasalEnd = tempBasalEnd
        self.scheduledBasalRate = scheduledBasalRate
        self.isSuspended = isSuspended
        self.bolusAmount = bolusAmount
        self.bolusDate = bolusDate
    }

    private enum CodingKeys: String, CodingKey {
        case tempBasalRate
        case tempBasalEnd
        case scheduledBasalRate
        case isSuspended
        case bolusAmount
        case bolusDate
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tempBasalRate = try? container.decodeIfPresent(Decimal.self, forKey: .tempBasalRate)
        tempBasalEnd = try? container.decodeIfPresent(Date.self, forKey: .tempBasalEnd)
        scheduledBasalRate = try? container.decodeIfPresent(Decimal.self, forKey: .scheduledBasalRate)
        isSuspended = try? container.decodeIfPresent(Bool.self, forKey: .isSuspended)
        bolusAmount = try? container.decodeIfPresent(Decimal.self, forKey: .bolusAmount)
        bolusDate = try? container.decodeIfPresent(Date.self, forKey: .bolusDate)
    }
}

/// The dosing line at one moment: the basal and the latest automatic bolus, each nil where it is not known.
struct WatchDosingGlance: Equatable, Sendable {
    enum Basal: Equatable, Sendable {
        /// a temp basal runs at this rate
        case temp(String)
        /// no temp basal: the profile's rate
        case scheduled(String)
        case suspended
    }

    struct Bolus: Equatable, Sendable {
        let amount: String
        let age: String
    }

    static let none = WatchDosingGlance(basal: nil, bolus: nil)

    let basal: Basal?
    let bolus: Bolus?

    init(basal: Basal?, bolus: Bolus?) {
        self.basal = basal
        self.bolus = bolus
    }

    /// A temp basal past its end gives way to the scheduled rate; a bolus older than `WatchDosing.bolusLookBack`
    /// (or more than a minute ahead, a clock out of step) is not shown.
    init(_ dosing: WatchDosing?, now: Date) {
        guard let dosing else {
            self = .none
            return
        }
        if dosing.isSuspended == true {
            basal = .suspended
        } else if let rate = dosing.tempBasalRate, rate >= 0, (dosing.tempBasalEnd ?? .distantFuture) > now {
            basal = .temp(Self.rateText(rate))
        } else if let rate = dosing.scheduledBasalRate, rate >= 0 {
            basal = .scheduled(Self.rateText(rate))
        } else {
            basal = nil
        }
        if let amount = dosing.bolusAmount, amount > 0, let date = dosing.bolusDate {
            let age = now.timeIntervalSince(date)
            bolus = age >= -60 && age <= WatchDosing.bolusLookBack
                ? Bolus(amount: Self.amountText(amount), age: Self.ageText(since: date, now: now))
                : nil
        } else {
            bolus = nil
        }
    }

    var isEmpty: Bool { basal == nil && bolus == nil }

    /// at most two decimals, "." as the separator: "0.85", "1.2", "0"
    static func rateText(_ rate: Decimal) -> String {
        rate.formatted(.number.precision(.fractionLength(0 ... 2)).grouping(.never).locale(pointLocale))
    }

    /// at most two decimals, "." as the separator: "0.3", "0.05", "1"
    static func amountText(_ amount: Decimal) -> String {
        amount.formatted(.number.precision(.fractionLength(0 ... 2)).grouping(.never).locale(pointLocale))
    }

    /// "now", "12m", "1h 05m"
    static func ageText(since date: Date, now: Date) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
        guard minutes > 0 else { return "now" }
        guard minutes >= 60 else { return "\(minutes)m" }
        return String(format: "%dh %02dm", minutes / 60, minutes % 60)
    }

    private static let pointLocale = Locale(identifier: "en_US_POSIX")
}

/// An item in the row under the chart of the watch app's main screen.
enum WatchDisplayItem: String, CaseIterable, Codable, Identifiable, Sendable {
    case empty = "none"
    case heartRate
    case eventualBG
    case steps
    case isf
    case override

    var id: String { rawValue }

    init(_ config: AwConfig) {
        switch config {
        case .HR: self = .heartRate
        case .BGTarget: self = .eventualBG
        case .steps: self = .steps
        case .isf: self = .isf
        case .override: self = .override
        }
    }

    /// The items under the chart in order: `displayOnWatch`, then the second setting unless it is none
    /// or the same item.
    static func chartItems(first: AwConfig, second: WatchDisplayItem) -> [WatchDisplayItem] {
        let first = WatchDisplayItem(first)
        return second == .empty || second == first ? [first] : [first, second]
    }
}

/// What the button on the watch app's main page opens.
enum WatchQuickAction: String, CaseIterable, Identifiable, Sendable {
    case empty = "none"
    case carbs
    case bolus
    case tempTarget
    case override

    var id: String { rawValue }

    /// none without a value or with one this version does not know
    init(stored: String?) {
        self = stored.flatMap(WatchQuickAction.init(rawValue:)) ?? .empty
    }
}

/// How the button on the watch app's main page is pressed.
enum WatchQuickActionTrigger: String, CaseIterable, Identifiable, Sendable {
    case tap
    case longPress

    var id: String { rawValue }

    init(stored: String?) {
        self = stored.flatMap(WatchQuickActionTrigger.init(rawValue:)) ?? .tap
    }
}

/// A glucose reading as the watch app's glance rows draw it, with "." as the decimal separator.
/// The placeholder has no date and is never styled as a reading.
struct WatchGlucoseGlance: Equatable, Sendable {
    /// one CGM cycle plus a grace minute, as the complication
    static let staleAfterMinutes = 6
    /// past this the trend no longer says where glucose is heading
    static let trendHiddenAfterMinutes = 15
    static let placeholder = "--"
    static let none = WatchGlucoseGlance(value: placeholder, trend: nil, delta: nil, date: nil)

    enum Freshness: Equatable, Sendable {
        /// the placeholder
        case none
        case fresh
        /// older than one CGM cycle
        case stale
        /// stale, with the trend hidden
        case old
    }

    let value: String
    let trend: String?
    let delta: String?
    /// nil for the placeholder
    let date: Date?
    /// nil while the watch does not read the sensor itself
    var source: GlucoseSource?

    init(value: String, trend: String?, delta: String?, date: Date?) {
        self.value = value
        self.trend = trend
        self.delta = delta
        self.date = date
    }

    /// nil without a value or a date; the phone sends "--" and the distant past when it has no reading
    init?(glucose: String?, trend: String?, delta: String?, date: Date?) {
        guard let value = Self.text(glucose).map(Self.pointDecimal), let date, date.timeIntervalSince1970 > 0
        else { return nil }
        self.init(
            value: value,
            trend: Self.text(trend),
            delta: Self.text(delta).map { Self.delta(Self.pointDecimal($0), value: value) },
            date: date
        )
    }

    init?(snapshot: ComplicationSnapshot) {
        self.init(glucose: snapshot.bg, trend: snapshot.direction, delta: snapshot.change, date: snapshot.glucoseDate)
    }

    /// The newest reading, the earlier argument winning a tie; the placeholder without any.
    static func newest(_ candidates: WatchGlucoseGlance?...) -> WatchGlucoseGlance {
        var newest: WatchGlucoseGlance?
        for case let candidate? in candidates {
            guard let date = candidate.date else { continue }
            if let current = newest?.date, current >= date { continue }
            newest = candidate
        }
        return newest ?? .none
    }

    var isReading: Bool { date != nil }

    /// whole minutes since the reading; a second of slack absorbs rounding, as the complication
    func ageMinutes(at now: Date) -> Int? {
        guard let date else { return nil }
        return max(0, Int((now.timeIntervalSince(date) + 1) / 60))
    }

    func freshness(at now: Date) -> Freshness {
        guard let minutes = ageMinutes(at: now) else { return .none }
        if minutes >= Self.trendHiddenAfterMinutes { return .old }
        if minutes >= Self.staleAfterMinutes { return .stale }
        return .fresh
    }

    /// "now", "4 min", "2 h", "3 d"; empty for the placeholder
    func ageText(at now: Date) -> String {
        guard let minutes = ageMinutes(at: now) else { return "" }
        switch minutes {
        case 0: return "now"
        case ..<60: return "\(minutes) min"
        case ..<(24 * 60): return "\(minutes / 60) h"
        default: return "\(minutes / (24 * 60)) d"
        }
    }

    /// the delta when the delta setting is on
    enum Range: Equatable, Sendable {
        case low
        case inRange
        case high
    }

    /// Against the thresholds in mg/dL (unset ones, zero, read as 70 and 180, as on the chart); nil for the placeholder.
    func range(lowThreshold: Int16, highThreshold: Int16, mmol: Bool) -> Range? {
        guard isReading, let reading = Double(value) else { return nil }
        let conversion = mmol ? 0.0555 : 1
        let low = Double(lowThreshold > 0 ? lowThreshold : 70) * conversion
        let high = Double(highThreshold > 0 ? highThreshold : 180) * conversion
        if reading < low { return .low }
        if reading > high { return .high }
        return .inRange
    }

    func shownDelta(_ showsDelta: Bool) -> String? {
        showsDelta ? delta : nil
    }

    /// hidden once the reading is old
    func visibleTrend(at now: Date) -> String? {
        freshness(at: now) == .old ? nil : trend
    }

    private static func text(_ string: String?) -> String? {
        guard let string, !string.isEmpty, string != "?", string != placeholder else { return nil }
        return string
    }

    /// A mmol/L delta (the value has a decimal) always with one decimal, like the value: the phone's state drops
    /// a trailing zero ("+1", "0") where the snapshot keeps it ("+1.0", "0.0").
    private static func delta(_ delta: String, value: String) -> String {
        guard value.contains("."), !delta.contains("."), delta.last?.isNumber == true else { return delta }
        return delta + ".0"
    }

    private static func pointDecimal(_ string: String) -> String {
        string.replacingOccurrences(of: ",", with: ".")
    }
}

/// How far a row (an `HStack` centring its items) may move up into its own empty top band: the least distance from the
/// row's top to any item's ink, less `margin`, never below zero. Text's ink starts at its cap height: digits, arrows and
/// signs reach it and do not pass it by more than their overshoot, which the margin covers.
enum WatchRowHeadroom {
    struct Item: Equatable, Sendable {
        var height: Double
        /// from the item's top to its highest ink
        var inkTop: Double

        /// One line of text from its font's metrics; `descender` is negative. Any leading is taken as below the line,
        /// which can only place the ink lower than this.
        static func line(ascender: Double, descender: Double, leading: Double, capHeight: Double) -> Item {
            Item(height: ascender - descender + max(0, leading), inkTop: max(0, ascender - capHeight))
        }

        /// Lines stacked without spacing: the ink of the first.
        static func stack(_ lines: [Item]) -> Item {
            Item(height: lines.reduce(0) { $0 + $1.height }, inkTop: lines.first?.inkTop ?? 0)
        }
    }

    static let defaultMargin: Double = 1

    static func pull(_ items: [Item], margin: Double = defaultMargin) -> Double {
        guard let rowHeight = items.map(\.height).max() else { return 0 }
        let room = items.map { (rowHeight - $0.height) / 2 + $0.inkTop }.min() ?? 0
        return max(0, room - margin)
    }
}

/// An active temp target or override, for the status chips.
struct WatchActiveAdjustment: Equatable, Identifiable, Sendable {
    enum Kind: Hashable, Sendable {
        case tempTarget
        case override
    }

    /// past this the remaining time reads "> 48h"
    static let longRemaining: TimeInterval = 48 * 60 * 60

    let kind: Kind
    let name: String
    let until: Date
    /// the temp target's target, "7.0 mmol/L"; nil when not known
    var detail: String? = nil
    /// the percentage of an override without a name of its own; nil for a named one and from an older phone app
    var unnamedPercentage: Int? = nil

    var id: Kind { kind }

    /// The active temp target, then the active override. The running temp target the phone sends wins; from an
    /// older phone the preset marked running stands in.
    static func active(
        tempTargets: [TempTargetWatchPreset],
        running: WatchRunningTempTarget? = nil,
        overrides: [OverridePresets_],
        now: Date
    ) -> [WatchActiveAdjustment] {
        var active: [WatchActiveAdjustment] = []
        if let running {
            if running.until > now {
                active.append(WatchActiveAdjustment(
                    kind: .tempTarget,
                    name: running.name,
                    until: running.until,
                    detail: running.targetText
                ))
            }
        } else if let target = tempTargets.first(where: { ($0.until ?? .distantPast) > now }), let until = target.until {
            active.append(WatchActiveAdjustment(kind: .tempTarget, name: target.name, until: until))
        }
        if let override = overrides.first(where: { ($0.until ?? .distantPast) > now }), let until = override.until {
            active.append(WatchActiveAdjustment(
                kind: .override,
                name: override.name,
                until: until,
                unnamedPercentage: override.unnamedPercentage
            ))
        }
        return active
    }

    /// "48m", "1h 05m", "> 48h"; rounded up, so the last minute reads "1m"
    static func remainingText(until: Date, now: Date) -> String {
        let remaining = until.timeIntervalSince(now)
        guard remaining <= longRemaining else { return "> 48h" }
        let minutes = max(0, Int((remaining / 60).rounded(.up)))
        guard minutes >= 60 else { return "\(minutes)m" }
        return String(format: "%dh %02dm", minutes / 60, minutes % 60)
    }

    /// From an hour on the whole hours, "~3h"; below that and past `longRemaining` as `remainingText`.
    static func shortRemainingText(until: Date, now: Date) -> String {
        let remaining = until.timeIntervalSince(now)
        let minutes = Int((remaining / 60).rounded(.up))
        guard remaining <= longRemaining, minutes >= 60 else { return remainingText(until: until, now: now) }
        return "~\(Int((Double(minutes) / 60).rounded()))h"
    }

    /// the remaining time, `short` as `shortRemainingText`; nil for one without an end, which the phone sends as
    /// `distantFuture`
    func chipTime(at now: Date, short: Bool = false) -> String? {
        guard until != .distantFuture else { return nil }
        return short ? Self.shortRemainingText(until: until, now: now) : Self.remainingText(until: until, now: now)
    }
}

/// How much of a temp target or override its chip shows, the most first. The chips of a line take the first step
/// at which all of them fit; the icon shows where a chip has no name, emoji, target or percentage.
enum WatchChipStep: CaseIterable, Hashable, Sendable {
    case full
    /// as `full` with the remaining time in whole hours
    case shortTime
    /// the emoji an override's name starts with and the short time; otherwise as `single`
    case emojiTime
    /// one text beside the icon: a target, a percentage or an override's name, otherwise the remaining time
    case single
    /// the emoji an override's name starts with, or without one the name truncated, down to
    /// `WatchChipContent.shortestText`; otherwise as `single`
    case shortName
    case icon
}

/// The texts beside a chip's icon at one step.
struct WatchChipContent: Equatable, Sendable {
    /// the temp target's target without its unit, the override's name or its leading emoji, or the percentage of an
    /// override without a name
    let text: String?
    /// the least a name truncates to; nil where the text shows whole
    let shortestText: String?
    /// after a text; with a separator after a target or percentage
    let time: String?

    init(_ adjustment: WatchActiveAdjustment, step: WatchChipStep, now: Date) {
        let label = Label(adjustment)
        let remaining = adjustment.chipTime(at: now, short: step != .full)
        switch (step, label) {
        case (.icon, _):
            text = nil
            shortestText = nil
            time = nil
        case (_, .absent):
            text = nil
            shortestText = nil
            time = remaining
        case let (.full, .value(label)),
             let (.shortTime, .value(label)):
            text = label
            shortestText = nil
            // two numbers side by side want a separator
            time = remaining.map { "· " + $0 }
        case let (.full, .name(label)),
             let (.shortTime, .name(label)):
            text = label
            shortestText = nil
            time = remaining
        case let (.emojiTime, .name(name)):
            let emoji = Self.leadingEmoji(name)
            text = emoji ?? name
            shortestText = nil
            time = emoji == nil ? nil : remaining
        case let (_, .value(label)),
             let (.single, .name(label)):
            text = label
            shortestText = nil
            time = nil
        case let (_, .name(name)):
            // a name with an emoji is not truncated: the emoji stands for it
            let emoji = Self.leadingEmoji(name)
            text = emoji ?? name
            shortestText = emoji == nil ? Self.shortest(name) : nil
            time = nil
        }
    }

    /// what tells the temp target or override apart
    private enum Label {
        /// outlasts the remaining time, then truncates
        case name(String)
        /// outlasts the remaining time, never truncated
        case value(String)
        case absent

        init(_ adjustment: WatchActiveAdjustment) {
            switch adjustment.kind {
            case .tempTarget:
                self = adjustment.detail.flatMap(WatchChipContent.withoutUnit).map(Label.value) ?? .absent
            case .override:
                if let percentage = adjustment.unnamedPercentage {
                    self = percentage == 100 ? .absent : .value("\(percentage)%")
                } else {
                    let name = adjustment.name.trimmingCharacters(in: .whitespaces)
                    self = name.isEmpty ? .absent : .name(name)
                }
            }
        }
    }

    /// "7.0" of "7.0 mmol/L", "100–120" of "100–120 mg/dL": what stands before the first letter; nil without a digit
    private static func withoutUnit(_ target: String) -> String? {
        let value = target.prefix { !$0.isLetter }.trimmingCharacters(in: .whitespaces)
        return value.contains(where: \.isNumber) ? value : nil
    }

    /// The first character of the name where it shows as an emoji, with its skin tone, joined parts or flag. Digits,
    /// "#", "*" and symbols such as "❤" count only with the emoji variation selector or a keycap.
    static func leadingEmoji(_ name: String) -> String? {
        guard let first = name.trimmingCharacters(in: .whitespaces).first else { return nil }
        let scalars = first.unicodeScalars
        guard let base = scalars.first?.properties, base.isEmoji else { return nil }
        let textSelector: Unicode.Scalar = "\u{FE0E}"
        guard !scalars.contains(textSelector) else { return nil }
        let isEmoji = base.isEmojiPresentation || scalars.dropFirst().contains { scalar in
            // the emoji variation selector, the keycap, a skin tone
            scalar == "\u{FE0F}" || scalar == "\u{20E3}" || scalar.properties.isEmojiModifier
        }
        return isEmoji ? String(first) : nil
    }

    /// three letters and an ellipsis; a name of up to four letters stays whole
    private static func shortest(_ name: String) -> String {
        name.count > 4 ? name.prefix(3) + "…" : name
    }
}

/// A temp target entered on the watch: the target in the user's units and the duration in minutes. The phone checks
/// it again with the same rules before storing it.
struct WatchCustomTempTarget: Equatable, Sendable {
    /// oref0 bounds every target, temp targets included, to this (`bound_target_range`); the phone's temp target
    /// editor enforces no range of its own, only a duration above zero
    static let mgdlRange: ClosedRange<Double> = 80 ... 200
    /// mmol/L per mg/dL, as `GlucoseUnits.exchangeRate`
    static let mmolPerMgdl = 0.0555
    static let durationStep: Double = 5
    /// the phone's editor has no maximum; a day bounds the crown
    static let maxDuration: Double = 24 * 60
    static let quickDurations: [Double] = [30, 60, 120]
    static let defaultMgdl: Double = 140
    static let defaultDuration: Double = 60
    /// key of the entry in the watch's message, and of the phone's acknowledgement in its answer: an older phone
    /// answers without it
    static let messageKey = "tempTargetCustom"

    /// in mmol/L or mg/dL as `mmol` says, on the step of its unit
    let target: Double
    let mmol: Bool
    let minutes: Double

    init(target: Double, mmol: Bool, minutes: Double) {
        let step = Self.targetStep(mmol: mmol)
        self.target = (target / step).rounded() * step
        self.mmol = mmol
        self.minutes = minutes.rounded()
    }

    /// nil without the entry or with a field missing
    init?(message: [String: Any]) {
        guard let entry = message[Self.messageKey] as? [String: Any],
              let target = (entry["target"] as? NSNumber)?.doubleValue,
              let mmol = entry["mmol"] as? Bool,
              let minutes = (entry["minutes"] as? NSNumber)?.doubleValue
        else { return nil }
        self.init(target: target, mmol: mmol, minutes: minutes)
    }

    var message: [String: Any] {
        [Self.messageKey: ["target": target, "mmol": mmol, "minutes": minutes] as [String: Any]]
    }

    /// The crown's range in the unit: the whole steps whose mg/dL value lies within `mgdlRange`.
    static func targetRange(mmol: Bool) -> ClosedRange<Double> {
        guard mmol else { return mgdlRange }
        let lower = (mgdlRange.lowerBound * mmolPerMgdl * 10 - 1E-9).rounded(.up) / 10
        let upper = (mgdlRange.upperBound * mmolPerMgdl * 10 + 1E-9).rounded(.down) / 10
        return lower ... upper
    }

    static func targetStep(mmol: Bool) -> Double {
        mmol ? 0.1 : 1
    }

    static func durationRange() -> ClosedRange<Double> {
        durationStep ... maxDuration
    }

    /// as the phone's editor converts it: mmol/L ÷ exchange rate, rounded to whole mg/dL
    var mgdl: Double {
        mmol ? (target / Self.mmolPerMgdl).rounded() : target.rounded()
    }

    var isValid: Bool {
        Self.mgdlRange.contains(mgdl) && minutes > 0 && minutes <= Self.maxDuration
    }

    /// "7.0 mmol/L", "140 mg/dL"
    var targetText: String {
        mmol ? String(format: "%.1f mmol/L", target) : "\(Int(target)) mg/dL"
    }

    /// "45 min", "1 h", "1 h 30 min"
    static func durationText(_ minutes: Double) -> String {
        let total = max(0, Int(minutes.rounded()))
        guard total >= 60 else { return "\(total) min" }
        let rest = total % 60
        return rest == 0 ? "\(total / 60) h" : "\(total / 60) h \(rest) min"
    }

    /// The crown's starting target in the unit: the last one entered (kept in mg/dL, so a change of units keeps it),
    /// otherwise `defaultMgdl`, within the range.
    static func initialTarget(lastMgdl: Double?, mmol: Bool) -> Double {
        let mgdl = lastMgdl ?? defaultMgdl
        let value = mmol ? mgdl * mmolPerMgdl : mgdl
        let step = targetStep(mmol: mmol)
        let range = targetRange(mmol: mmol)
        return min(max((value / step).rounded() * step, range.lowerBound), range.upperBound)
    }

    /// the last duration entered, otherwise `defaultDuration`, on the step within the range
    static func initialDuration(last: Double?) -> Double {
        let value = ((last ?? defaultDuration) / durationStep).rounded() * durationStep
        return min(max(value, durationRange().lowerBound), durationRange().upperBound)
    }

    /// what the watch tells the user from the phone's answer
    enum Outcome: Equatable, Sendable {
        case confirmed
        case denied
        /// an older phone app that does not know the entry
        case phoneTooOld

        /// `key`: the entry's key in the message and in the answer
        init(reply: [String: Any], key: String = WatchCustomTempTarget.messageKey) {
            guard reply[key] != nil else {
                self = .phoneTooOld
                return
            }
            self = (reply["confirmation"] as? Bool) == true ? .confirmed : .denied
        }
    }
}

/// An override entered on the watch: a percentage, a duration or none, and whether SMBs are off. The phone checks it
/// again with the same rules; everything else of the override is what its override form starts with.
struct WatchCustomOverride: Equatable, Sendable {
    /// the step of the phone's slider
    static let percentageStep: Double = 1
    /// what the phone's form starts with
    static let defaultPercentage: Double = 100
    /// key of the entry in the watch's message, and of the phone's acknowledgement in its answer: an older phone
    /// answers without it
    static let messageKey = "overrideCustom"

    let percentage: Double
    /// nil without an end
    let minutes: Double?
    let smbIsOff: Bool

    init(percentage: Double, minutes: Double?, smbIsOff: Bool) {
        self.percentage = percentage.rounded()
        self.minutes = minutes?.rounded()
        self.smbIsOff = smbIsOff
    }

    /// From the duration's crown: on the step, 0 is no end.
    init(percentage: Double, crownMinutes: Double, smbIsOff: Bool) {
        let step = WatchCustomTempTarget.durationStep
        let minutes = (crownMinutes / step).rounded() * step
        self.init(percentage: percentage, minutes: minutes > 0 ? minutes : nil, smbIsOff: smbIsOff)
    }

    /// nil without the entry or with a field missing; no end is always explicit
    init?(message: [String: Any]) {
        guard let entry = message[Self.messageKey] as? [String: Any],
              let percentage = (entry["percentage"] as? NSNumber)?.doubleValue,
              let indefinite = entry["indefinite"] as? Bool,
              let smbIsOff = entry["smbIsOff"] as? Bool
        else { return nil }
        let minutes = (entry["minutes"] as? NSNumber)?.doubleValue
        guard indefinite || minutes != nil else { return nil }
        self.init(percentage: percentage, minutes: indefinite ? nil : minutes, smbIsOff: smbIsOff)
    }

    var message: [String: Any] {
        var entry: [String: Any] = ["percentage": percentage, "indefinite": minutes == nil, "smbIsOff": smbIsOff]
        entry["minutes"] = minutes
        return [Self.messageKey: entry]
    }

    /// the phone's slider; `extended` is its "Max Override 400%" setting
    static func percentageRange(extended: Bool) -> ClosedRange<Double> {
        10 ... (extended ? 400 : 200)
    }

    /// the crown's: 0 is no end
    static func durationRange() -> ClosedRange<Double> {
        0 ... WatchCustomTempTarget.maxDuration
    }

    /// As the phone's form allows a start: something differs from the profile, and an end is after the start. A day
    /// bounds the duration as it does the crown.
    func isValid(extended: Bool) -> Bool {
        guard Self.percentageRange(extended: extended).contains(percentage) else { return false }
        guard percentage != Self.defaultPercentage || smbIsOff else { return false }
        guard let minutes else { return true }
        return minutes > 0 && minutes <= WatchCustomTempTarget.maxDuration
    }

    /// "130 %"
    var percentageText: String { "\(Int(percentage)) %" }

    /// "1 h 30 min", "Indefinite"
    var durationText: String {
        minutes.map(WatchCustomTempTarget.durationText) ?? "Indefinite"
    }

    /// "130 % for 1 h, SMBs off", "130 % indefinitely"
    var summary: String {
        percentageText + (minutes == nil ? " indefinitely" : " for " + durationText) + (smbIsOff ? ", SMBs off" : "")
    }
}

/// The temp target running on the phone, whatever started it (a preset, the phone's editor, the watch, Nightscout);
/// display only. Each field decodes on its own.
struct WatchRunningTempTarget: Codable, Equatable, Sendable {
    let name: String
    let until: Date
    /// preformatted in the phone's units, "7.0 mmol/L" or "100–120 mg/dL"; nil when not known
    let targetText: String?

    init(name: String, until: Date, targetText: String?) {
        self.name = name
        self.until = until
        self.targetText = targetText
    }

    private enum CodingKeys: String, CodingKey {
        case name
        case until
        case targetText
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = (try? container.decode(String.self, forKey: .name)) ?? "Temp target"
        // without an end it never shows as running
        until = (try? container.decode(Date.self, forKey: .until)) ?? .distantPast
        targetText = try? container.decode(String.self, forKey: .targetText)
    }
}

struct TempTargetWatchPreset: Codable, Identifiable {
    let name: String
    let id: String
    let description: String
    let until: Date?
}

struct OverridePresets_: Codable, Identifiable {
    let name: String
    let id: String
    let until: Date?
    let description: String
    /// the percentage of a running override without a name of its own, where `name` is a placeholder or empty; nil for
    /// a named one, one not running, and from an older phone app
    var unnamedPercentage: Int? = nil
    /// a running override that is not a stored preset, so it cannot be started by its id; nil otherwise and from an
    /// older phone app
    var isCustom: Bool? = nil
}

extension OverridePresets_ {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        id = try container.decode(String.self, forKey: .id)
        until = try container.decodeIfPresent(Date.self, forKey: .until)
        description = try container.decode(String.self, forKey: .description)
        unnamedPercentage = try? container.decode(Int.self, forKey: .unnamedPercentage)
        isCustom = try? container.decode(Bool.self, forKey: .isCustom)
    }

    /// the row's title in the overrides list
    var title: String {
        guard isCustom == true else { return name }
        return percentageText.map { "Custom · " + $0 } ?? "Custom"
    }

    /// the row's second line; nil for a custom override with nothing but the percentage of the title
    var detail: String? {
        guard isCustom == true else { return description }
        return description.isEmpty || description == percentageText ? nil : description
    }

    private var percentageText: String? {
        unnamedPercentage.map { "\($0)%" }
    }

    func isRunning(at now: Date) -> Bool {
        (until ?? .distantPast) > now
    }

    /// A tap on the running override's row asks to cancel it; on any other row it starts that preset.
    func cancelsOnTap(at now: Date) -> Bool {
        isCustom == true || isRunning(at: now)
    }

    /// The running override first, the others in their order.
    static func runningFirst(_ overrides: [OverridePresets_], now: Date) -> [OverridePresets_] {
        overrides.filter { $0.isRunning(at: now) } + overrides.filter { !$0.isRunning(at: now) }
    }
}

/// Heart rate and steps of the watch at one moment, sent to the phone also outside workouts; display only.
/// Only `timestamp` is required when decoding, so watch and phone builds of different ages keep working:
/// a missing or unknown source reads as `.unknown`, missing or invalid values as nil.
struct WatchActivitySample: Equatable, Sendable {
    enum Source: String, CaseIterable, Sendable {
        /// during a workout session, with the workout's samples
        case workout
        /// while the app is in front
        case foreground
        /// in runtime the system gave the app in the background
        case background
        /// a tag this build does not know
        case unknown
    }

    /// when the watch built the sample; the phone keeps one sample per timestamp
    var timestamp: Date
    var source: Source
    /// beats per minute of the newest heart-rate measurement
    var heartRate: Double?
    /// when that measurement was taken
    var heartRateDate: Date?
    /// steps counted from `stepsDayStart` up to `stepsDate`
    var steps: Int?
    var stepsDate: Date?
    /// Start of the watch's day the count runs from. Counts are comparable only within one day start;
    /// a new day start means the counter restarted from zero at that moment.
    var stepsDayStart: Date?
    /// the steps of the hour before the watch read them, with the interval they cover; nil from an older watch app
    /// or when the pedometer did not answer
    var lastHourSteps: WatchStepInterval?
    /// Every heart-rate measurement of this watch since the previous sample (`WatchHeartRateBatch`), oldest first;
    /// nil from an older watch app, which sends only the newest one above.
    var heartRates: [WatchHeartRateSample]?

    // How the watch app came to send the sample, for the phone's statistics; no health values.

    /// `WatchWakeKind` raw value; kept as text so a newer kind still reaches the statistics
    var wake: String?
    /// the first wake since the app process started
    var launched: Bool?
    /// for a scheduled refresh: the date it was requested for; `timestamp` is when it ran
    var refreshPreferredDate: Date?
    /// for a scheduled refresh: its place in the chain (`WatchRefreshSchedule`), 0 for the first after a reset
    var refreshChain: Int?
    /// the newest pull of the phone's state that had finished when the sample was built
    var lastPull: WatchPullOutcome?
    /// `WatchActivityRoute` raw value; nil beside a workout's sample, with a pull and from an older watch app
    var route: String?

    init(
        timestamp: Date,
        source: Source,
        heartRate: Double? = nil,
        heartRateDate: Date? = nil,
        steps: Int? = nil,
        stepsDate: Date? = nil,
        stepsDayStart: Date? = nil,
        lastHourSteps: WatchStepInterval? = nil,
        heartRates: [WatchHeartRateSample]? = nil,
        wake: WatchWakeKind? = nil,
        launched: Bool? = nil,
        refreshPreferredDate: Date? = nil,
        refreshChain: Int? = nil,
        lastPull: WatchPullOutcome? = nil
    ) {
        self.timestamp = timestamp
        self.source = source
        self.heartRate = heartRate
        self.heartRateDate = heartRateDate
        self.steps = steps
        self.stepsDate = stepsDate
        self.stepsDayStart = stepsDayStart
        self.lastHourSteps = lastHourSteps
        self.heartRates = heartRates
        self.wake = wake?.rawValue
        self.launched = launched
        self.refreshPreferredDate = refreshPreferredDate
        self.refreshChain = refreshChain
        self.lastPull = lastPull
    }

    /// key of the sample in WatchConnectivity messages, user info and the application context
    static let transferKey = "activity"

    /// the heart rate with its measurement time; nil unless both are there and the rate is positive
    var heartRateReading: (bpm: Double, date: Date)? {
        guard let heartRate, heartRate > 0, let heartRateDate else { return nil }
        return (heartRate, heartRateDate)
    }

    /// the step count with its time and day start; nil unless all three are there and consistent
    var stepCount: WatchStepCount? {
        guard let steps, steps >= 0, let stepsDate, let stepsDayStart, stepsDayStart <= stepsDate else { return nil }
        return WatchStepCount(count: steps, date: stepsDate, dayStart: stepsDayStart)
    }

    func encoded() -> Data? {
        try? JSONEncoder().encode(self)
    }

    static func decoded(from data: Data) -> WatchActivitySample? {
        try? JSONDecoder().decode(WatchActivitySample.self, from: data)
    }
}

extension WatchActivitySample: Codable {
    private enum CodingKeys: String, CodingKey {
        case timestamp
        case source
        case heartRate
        case heartRateDate
        case steps
        case stepsDate
        case stepsDayStart
        case lastHourSteps
        case heartRates
        case wake
        case launched
        case refreshPreferredDate
        case refreshChain
        case lastPull
        case route
    }

    /// Dates are seconds since the reference date, Date's own representation: they round-trip exactly,
    /// which de-duplication by timestamp relies on.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        timestamp = try Date(timeIntervalSinceReferenceDate: container.decode(Double.self, forKey: .timestamp))
        let source = try? container.decodeIfPresent(String.self, forKey: .source)
        self.source = source.flatMap(Source.init(rawValue:)) ?? .unknown
        heartRate = Self.number(container, .heartRate)
        heartRateDate = Self.date(container, .heartRateDate)
        steps = try? container.decodeIfPresent(Int.self, forKey: .steps)
        stepsDate = Self.date(container, .stepsDate)
        stepsDayStart = Self.date(container, .stepsDayStart)
        lastHourSteps = Self.valid(try? container.decodeIfPresent(WatchStepInterval.self, forKey: .lastHourSteps))
        heartRates = try? container.decodeIfPresent([WatchHeartRateSample].self, forKey: .heartRates)
        wake = try? container.decodeIfPresent(String.self, forKey: .wake)
        launched = try? container.decodeIfPresent(Bool.self, forKey: .launched)
        refreshPreferredDate = Self.date(container, .refreshPreferredDate)
        refreshChain = try? container.decodeIfPresent(Int.self, forKey: .refreshChain)
        lastPull = try? container.decodeIfPresent(WatchPullOutcome.self, forKey: .lastPull)
        route = try? container.decodeIfPresent(String.self, forKey: .route)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(timestamp.timeIntervalSinceReferenceDate, forKey: .timestamp)
        try container.encode(source.rawValue, forKey: .source)
        // JSON cannot hold non-finite numbers: they are left out rather than failing the sample
        if let heartRate, heartRate.isFinite {
            try container.encode(heartRate, forKey: .heartRate)
        }
        try container.encodeIfPresent(heartRateDate?.timeIntervalSinceReferenceDate, forKey: .heartRateDate)
        try container.encodeIfPresent(steps, forKey: .steps)
        try container.encodeIfPresent(stepsDate?.timeIntervalSinceReferenceDate, forKey: .stepsDate)
        try container.encodeIfPresent(stepsDayStart?.timeIntervalSinceReferenceDate, forKey: .stepsDayStart)
        try container.encodeIfPresent(Self.valid(lastHourSteps), forKey: .lastHourSteps)
        try container.encodeIfPresent(heartRates?.filter(\.isValid), forKey: .heartRates)
        try container.encodeIfPresent(wake, forKey: .wake)
        try container.encodeIfPresent(launched, forKey: .launched)
        try container.encodeIfPresent(refreshPreferredDate?.timeIntervalSinceReferenceDate, forKey: .refreshPreferredDate)
        try container.encodeIfPresent(refreshChain, forKey: .refreshChain)
        try container.encodeIfPresent(lastPull, forKey: .lastPull)
        try container.encodeIfPresent(route, forKey: .route)
    }

    /// nil when missing, of another type, or not finite
    private static func number(_ container: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Double? {
        guard let value = try? container.decodeIfPresent(Double.self, forKey: key), value.isFinite else { return nil }
        return value
    }

    private static func date(_ container: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Date? {
        number(container, key).map(Date.init(timeIntervalSinceReferenceDate:))
    }

    /// nil unless valid: an invalid interval is left out, the sample kept
    private static func valid(_ interval: WatchStepInterval?) -> WatchStepInterval? {
        guard let interval, interval.isValid else { return nil }
        return interval
    }
}

/// One heart-rate measurement: when it was taken and beats per minute.
struct WatchHeartRateSample: Codable, Equatable, Sendable {
    let date: Date
    let bpm: Double

    private enum CodingKeys: String, CodingKey {
        case date = "t"
        case bpm = "b"
    }

    /// positive and finite: JSON cannot hold the others
    var isValid: Bool { bpm.isFinite && bpm > 0 }
}

/// Which heart-rate measurements a wake sends: all of this watch's since the previous sample sent, at most the last
/// hour, and at most `limit` of them, the newest kept. A consumer can then tell measurements minutes apart (a live
/// feed) from one value per wake.
enum WatchHeartRateBatch {
    static let lookBack: TimeInterval = 60 * 60
    static let limit = 60

    /// the start of the query: the previous sample's time or an hour ago, whichever is later
    static func start(lastSent: Date?, now: Date) -> Date {
        max(lastSent ?? .distantPast, now.addingTimeInterval(-lookBack))
    }

    /// Valid measurements at or after `start`, one per time, oldest first, the newest `limit` kept.
    static func batch(_ samples: [WatchHeartRateSample], start: Date, limit: Int = limit) -> [WatchHeartRateSample] {
        var seen = Set<Date>()
        let unique = samples.filter { $0.isValid && $0.date >= start }
            .sorted { $0.date > $1.date }
            .filter { seen.insert($0.date).inserted }
        return Array(unique.prefix(max(0, limit)).reversed())
    }
}

/// A watch day's cumulative step count at one moment.
struct WatchStepCount: Equatable, Sendable {
    let count: Int
    let date: Date
    /// the count is zero at this moment
    let dayStart: Date
}

/// Steps this watch's pedometer counted from `start` to `end`; `end` is when it was read.
struct WatchStepInterval: Codable, Equatable, Sendable {
    /// the interval the watch reports with each activity sample, up to the moment it reads it
    static let lastHour: TimeInterval = 60 * 60

    let count: Int
    let start: Date
    let end: Date

    /// a count of zero or more over finite dates in order; JSON cannot hold non-finite ones
    var isValid: Bool {
        count >= 0 && start.timeIntervalSinceReferenceDate.isFinite && end.timeIntervalSinceReferenceDate.isFinite &&
            start <= end
    }
}

/// When the watch app sends an activity sample on its own. During a recorded workout the workout's samples
/// carry it instead.
enum WatchActivitySendSchedule {
    enum Trigger: Sendable {
        /// the app came to the front
        case becameActive
        /// the root's periodic tick while the app is in front, or behind it during a recorded workout
        case tick
        /// runtime the system gave the app for a complication push from the phone
        case push
        /// runtime the system gave the app for WatchConnectivity without a complication push
        case connectivity
        /// a Bluetooth wake or a reading behind the front, of the sensor the watch reads itself
        case sensorReading
        /// the background refresh the app scheduled
        case refresh

        var wakeKind: WatchWakeKind {
            switch self {
            case .becameActive,
                 .tick: return .foreground
            case .push: return .push
            case .connectivity: return .connectivity
            case .sensorReading: return .bluetooth
            case .refresh: return .refresh
            }
        }

        /// A wake that finds a reading in flight waits for it and then reads and sends its own: the refresh's pull
        /// and record must not be lost. A tick or a return to the front is dropped instead.
        var waitsForReadingInFlight: Bool {
            switch self {
            case .becameActive,
                 .tick: return false
            case .connectivity,
                 .push,
                 .refresh,
                 .sensorReading: return true
            }
        }
    }

    /// at most one sample a minute
    static let interval: TimeInterval = 60
    /// absorbs tick jitter
    static let tolerance: TimeInterval = 1
    /// a return to the front this soon after a send does not send again
    static let activationGap: TimeInterval = 15

    static func isDue(_ trigger: Trigger, now: Date, lastSent: Date?, isWorkoutRecording: Bool) -> Bool {
        guard !isWorkoutRecording else { return false }
        guard let lastSent else { return true }
        let age = now.timeIntervalSince(lastSent)
        // a clock set back would otherwise hold the samples until it catches up
        guard age >= 0 else { return true }
        switch trigger {
        case .becameActive: return age >= activationGap
        case .connectivity,
             .push,
             .sensorReading,
             .tick: return age >= interval - tolerance
        // the pull it carries is its purpose, and refreshes come minutes apart
        case .refresh: return true
        }
    }
}

extension WatchActivitySendSchedule {
    /// Whether the root view's tick sends an activity sample and asks the phone for state: in front, lit or not
    /// (Always On with the app frontmost is inactive), and behind it during a recorded workout, whose session keeps
    /// the app running and whose samples carry the reading and the glucose these keep current. Otherwise the timer
    /// fires behind the front only when the system resumes the app for a refresh or a push, which send their own.
    static func tickReachesPhone(appState: WatchAppState, isWorkoutRecording: Bool) -> Bool {
        appState != .background || isWorkoutRecording
    }
}

/// The watch app's state as `WKApplication` reports it.
enum WatchAppState: Sendable {
    case active
    case inactive
    case background
}

/// One wake's reading and send at a time. Work that finds other work in flight either waits for it and then runs, or
/// is dropped (`WatchActivitySendSchedule.Trigger.waitsForReadingInFlight`).
@MainActor final class WatchWakeSerializer {
    private var inFlight: (id: Int, task: Task<Void, Never>)?
    private var lastID = 0

    /// Runs `work` if `start` allows it: at once when nothing is in flight, else after the work in flight when
    /// `waitsForInFlight`, `start` checked then. Nil when it does not run.
    /// - Returns: the task, which ends with `work`
    func run(
        waitsForInFlight: Bool,
        start: @escaping @MainActor() -> Bool,
        work: @escaping @MainActor() async -> Void
    ) -> Task<Void, Never>? {
        let previous = inFlight?.task
        if previous == nil {
            guard start() else { return nil }
        } else if !waitsForInFlight {
            return nil
        }
        lastID += 1
        let id = lastID
        let task = Task { @MainActor [weak self] in
            if let previous {
                await previous.value
                guard start() else {
                    self?.finished(id)
                    return
                }
            }
            await work()
            self?.finished(id)
        }
        inFlight = (id, task)
        return task
    }

    private func finished(_ id: Int) {
        guard inFlight?.id == id else { return }
        inFlight = nil
    }
}

/// Activity samples queued with `transferUserInfo` while the phone is not reachable: only the newest few are kept,
/// so a long absence of the phone does not build a backlog. Each sample carries the day's cumulative step count,
/// so a dropped one loses no steps, only a heart-rate reading.
enum WatchActivityTransferQueue {
    /// queued samples kept, the new one included
    static let limit = 5

    /// Indices (ascending) of the queued samples to cancel before one more is queued, the oldest first, so that
    /// at most `limit` remain with the new one. A nil timestamp (an unreadable sample) counts as the oldest.
    static func cancellations(queued timestamps: [Date?], limit: Int = limit) -> [Int] {
        let excess = timestamps.count - (max(1, limit) - 1)
        guard excess > 0 else { return [] }
        let oldestFirst = timestamps.indices.sorted {
            (timestamps[$0] ?? .distantPast, $0) < (timestamps[$1] ?? .distantPast, $1)
        }
        return oldestFirst.prefix(excess).sorted()
    }
}

/// How the watch app hands a sample to WatchConnectivity.
enum WatchActivityRoute: String, CaseIterable, Sendable {
    /// `sendMessage`, the phone reachable
    case direct
    /// `transferUserInfo`: the phone not reachable, or a wake that always queues
    case queued
    /// `transferUserInfo` after `sendMessage` failed
    case queuedAfterFailure

    /// A sensor reading's sample goes directly when it can, to be on the phone as it handles the same reading: the
    /// queue usually delivers later than that. The other background wakes have no such hurry, and the system may
    /// suspend the app before a message's outcome.
    init(trigger: WatchActivitySendSchedule.Trigger, isReachable: Bool) {
        switch trigger {
        case .becameActive,
             .sensorReading,
             .tick: self = isReachable ? .direct : .queued
        case .connectivity,
             .push,
             .refresh: self = .queued
        }
    }

    /// the route after this one failed; nil when WatchConnectivity keeps the sample itself
    var fallback: WatchActivityRoute? {
        self == .direct ? .queuedAfterFailure : nil
    }
}

/// Why the watch app ran when it sent an activity sample.
enum WatchWakeKind: String, CaseIterable, Codable, Sendable {
    /// a background refresh the app scheduled
    case refresh
    /// a transfer from the phone (a complication push)
    case push
    /// a WatchConnectivity background task that brought no complication push
    case connectivity
    /// Bluetooth, for the sensor the watch reads itself
    case bluetooth
    /// the app in front: becoming active or its once-a-minute tick
    case foreground
    /// beside a recorded workout's sample
    case workout
}

/// Whether a background wake pulls the phone's state for the complication. A refresh always does; a push or another
/// WatchConnectivity wake does when the stored snapshot's reading is past one CGM cycle and the phone has not
/// confirmed it for `confirmedWithin` (it had nothing newer then, as in a CGM gap). In front the state requests
/// bring it. A Bluetooth wake never does: its runtime is the sensor's.
enum WatchSnapshotPull {
    static let confirmedWithin: TimeInterval = 5 * 60

    static func isDue(_ trigger: WatchActivitySendSchedule.Trigger, stored: ComplicationSnapshot?, now: Date) -> Bool {
        switch trigger {
        case .refresh: return true
        case .becameActive,
             .sensorReading,
             .tick: return false
        case .connectivity,
             .push:
            guard let stored else { return true }
            let sinceSent = now.timeIntervalSince(stored.sentAt)
            // a sending clock far ahead must not hold the pulls
            let unconfirmed = sinceSent >= confirmedWithin || sinceSent < -confirmedWithin
            return stored.readingAge(at: now) != .fresh && unconfirmed
        }
    }
}

/// The result of one pull of the phone's state in a background refresh. Times only.
struct WatchPullOutcome: Codable, Equatable, Sendable {
    /// when the pull started
    let at: Date
    /// the phone answered within the wait
    let replied: Bool
    /// seconds to the answer or to giving up; nil when the phone was not reachable and nothing was sent
    let duration: TimeInterval?
    /// the answer changed the stored complication and its timeline was reloaded; nil without an answer
    let reloaded: Bool?
}

/// The watch app's chain of background refreshes (only one is ever pending). A push from the phone, leaving the
/// front or a launch resets it and asks for a refresh in 10 minutes; the first refresh asks for another in 10, the
/// second for a fallback in 30, and each fallback for the next in 30, while the phone's push restarts the chain.
/// The system may never deliver a refresh, so every other wake restarts a chain whose refresh is overdue.
enum WatchRefreshSchedule {
    /// the `appRefresh` task identifier, passed as the refresh's user info
    static let identifier = "activityFeedRefresh"
    /// ahead of the refreshes at the start of the chain
    static let interval: TimeInterval = 10 * 60
    /// ahead of the fallback refreshes, once the phone's push is due
    static let fallbackInterval: TimeInterval = 30 * 60
    /// refreshes 10 minutes apart after a reset
    static let refreshesBeforeFallback = 2

    /// a pending refresh this far past its date counts as dropped: the system runs refreshes some minutes late,
    /// rarely this late
    static let overdueAfter: TimeInterval = 15 * 60
    /// at launch a pending refresh counts as dropped only this far past its date: a late refresh that launched the
    /// app must still find its date and its place in the chain
    static let droppedAtLaunchAfter: TimeInterval = 60 * 60

    enum Step: Equatable, Sendable {
        case restart
        case advance
        case restartIfOverdue
    }

    /// What a wake does to the chain. Only a push restarts it at once: the other wakes can come every few minutes and
    /// would keep moving the refresh away. Refreshes do not run in front, and leaving it restarts the chain.
    static func step(on trigger: WatchActivitySendSchedule.Trigger) -> Step {
        switch trigger {
        case .push: return .restart
        case .refresh: return .advance
        case .becameActive,
             .connectivity,
             .sensorReading,
             .tick: return .restartIfOverdue
        }
    }

    /// The delay of the refresh to ask for after `count` refreshes in a row (0 after a reset).
    static func delay(afterRefreshes count: Int) -> TimeInterval {
        count < refreshesBeforeFallback ? interval : fallbackInterval
    }

    /// Whether a wake other than the refresh itself restarts the chain: none recorded as pending, the pending one
    /// `margin` past its date, or one further ahead than the chain ever asks for (a clock set back).
    static func restartsChain(pending: Date?, now: Date, margin: TimeInterval = overdueAfter) -> Bool {
        guard let pending else { return true }
        let late = now.timeIntervalSince(pending)
        return late >= margin || -late > fallbackInterval + margin
    }
}

/// The phone's answer to a pull from a background refresh (`requestKey` in a message with a reply handler).
enum WatchPullResult: Equatable, Sendable {
    /// key of the pull in the watch's message, beside the activity sample
    static let requestKey = "complicationRequest"
    /// key of the complication snapshot in the phone's answer, as in its pushes
    static let complicationKey = "complication"
    /// the watch state, in the answer to a state request
    static let stateKey = "state"
    /// how long a background refresh waits for the answer
    static let timeout: TimeInterval = 5

    /// a complication snapshot to store
    case complication(Data)
    /// an answer without one, for example from an older phone app
    case replyWithoutComplication
    /// an error, no answer within the wait, or the refresh's time running out
    case noReply

    init(reply: [String: Any]) {
        if let data = reply[Self.complicationKey] as? Data {
            self = .complication(data)
        } else {
            self = .replyWithoutComplication
        }
    }

    var replied: Bool { self != .noReply }
    /// without an answer the sample goes by the queued route, which the phone takes when it can
    var queuesSample: Bool { self == .noReply }
}
