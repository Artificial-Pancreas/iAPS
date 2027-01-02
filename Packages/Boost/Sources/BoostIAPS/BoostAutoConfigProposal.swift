import BoostCore
import Foundation

/// The person's trailing history as Boost auto-configuration reads it.
public struct BoostHistorySummary: Equatable, Sendable {
    public var windowDays: Int
    /// U, one per complete day of the window; a day without pump data is 0 or left out
    public var dailyTotalsU: [Double]
    /// U, every SMB of the window
    public var smbSizesU: [Double]
    /// U, every other bolus of the window
    public var manualBolusSizesU: [Double]
    /// CGM readings starting in the window
    public var readingCount: Int
    /// s of the window the CGM readings cover
    public var cgmCoveredSeconds: Double
    /// shares of the covered CGM time, 0...1
    public var fractionBelow70: Double
    public var fractionBelow63: Double
    public var fractionBelow54: Double
    public var meanGlucoseMgdl: Double?
    /// iAPS's max bolus and max IOB, U
    public var maxBolusU: Double
    public var maxIOBU: Double
    public var current: BoostSettings
    /// The tranche threshold's derivation over `BoostTrancheThreshold.lookbackDays`; nil when it was not read.
    public var tranche: BoostTrancheThreshold.Derivation?
    /// Why it was not read.
    public var trancheUnavailable: String?

    public init(
        windowDays: Int,
        dailyTotalsU: [Double],
        smbSizesU: [Double],
        manualBolusSizesU: [Double],
        readingCount: Int,
        cgmCoveredSeconds: Double,
        fractionBelow70: Double,
        fractionBelow63: Double,
        fractionBelow54: Double,
        meanGlucoseMgdl: Double?,
        maxBolusU: Double,
        maxIOBU: Double,
        current: BoostSettings,
        tranche: BoostTrancheThreshold.Derivation? = nil,
        trancheUnavailable: String? = nil
    ) {
        self.windowDays = windowDays
        self.dailyTotalsU = dailyTotalsU
        self.smbSizesU = smbSizesU
        self.manualBolusSizesU = manualBolusSizesU
        self.readingCount = readingCount
        self.cgmCoveredSeconds = cgmCoveredSeconds
        self.fractionBelow70 = fractionBelow70
        self.fractionBelow63 = fractionBelow63
        self.fractionBelow54 = fractionBelow54
        self.meanGlucoseMgdl = meanGlucoseMgdl
        self.maxBolusU = maxBolusU
        self.maxIOBU = maxIOBU
        self.current = current
        self.tranche = tranche
        self.trancheUnavailable = trancheUnavailable
    }

    /// Days with a positive total.
    public var daysWithData: Int { dailyTotalsU.filter { $0.isFinite && $0 > 0 }.count }

    /// The readings the minimum-data rule counts, in 5-minute readings: the fewer of the readings and the covered
    /// time over 5 minutes, so 1-minute readings don't reach it in a fifth of the time.
    public var readingEvidence: Int {
        guard cgmCoveredSeconds.isFinite, cgmCoveredSeconds > 0 else { return 0 }
        return min(readingCount, Int(cgmCoveredSeconds / 300))
    }
}

/// A Boost setting auto-configuration derives.
public enum BoostDerivedSetting: String, CaseIterable, Codable, Sendable {
    case v6Aggression
    case v6HypoCaution
    case v6ConfirmedCapU
    case v6CommittedCapU
    case cumulativeSmbCap60Min
    case boostBolus
    case v6PrimerCapU
    case v6FastCarbConfirm
    case v6AggressiveEarlyConfirm
    case v6VelocityBudgetFloor
    case v6TrancheThreshold
    case primerAsTempBasal

    public var title: String {
        switch self {
        case .v6Aggression: return "Aggression"
        case .v6HypoCaution: return "Hypo caution"
        case .v6ConfirmedCapU: return "Meal dose cap, confirmed"
        case .v6CommittedCapU: return "Meal dose cap, committed"
        case .cumulativeSmbCap60Min: return "60-minute SMB cap"
        case .boostBolus: return "Standard dose cap"
        case .v6PrimerCapU: return "Primer cap"
        case .v6FastCarbConfirm: return "Fast-carb confirm"
        case .v6AggressiveEarlyConfirm: return "Aggressive early confirm"
        case .primerAsTempBasal: return "Primer as temp basal"
        case .v6VelocityBudgetFloor: return "Velocity-budget floor"
        case .v6TrancheThreshold: return "Tranche release threshold"
        }
    }

    /// The key in the auto-config ledger.
    var ledgerKey: String {
        switch self {
        case .v6TrancheThreshold: return BoostTrancheThreshold.ledgerKey
        default: return BoostAutoConfigKnob(setting: self)?.rawValue ?? rawValue
        }
    }

    /// in units of insulin
    public var isUnits: Bool {
        switch self {
        case .boostBolus,
             .cumulativeSmbCap60Min,
             .v6CommittedCapU,
             .v6ConfirmedCapU,
             .v6PrimerCapU: return true
        default: return false
        }
    }

    public func value(in settings: BoostSettings) -> BoostSettingValue {
        switch self {
        case .v6Aggression: return .number(settings.v6Aggression)
        case .v6HypoCaution: return .number(settings.v6HypoCaution)
        case .v6ConfirmedCapU: return .number(settings.v6ConfirmedCapU)
        case .v6CommittedCapU: return .number(settings.v6CommittedCapU)
        case .cumulativeSmbCap60Min: return .number(settings.cumulativeSmbCap60Min)
        case .boostBolus: return .number(settings.boostBolus)
        case .v6PrimerCapU: return .number(settings.v6PrimerCapU)
        case .v6FastCarbConfirm: return .flag(settings.v6FastCarbConfirm)
        case .v6AggressiveEarlyConfirm: return .flag(settings.v6AggressiveEarlyConfirm)
        case .primerAsTempBasal: return .flag(settings.primerAsTempBasal)
        case .v6VelocityBudgetFloor: return .flag(settings.v6VelocityBudgetFloor)
        case .v6TrancheThreshold: return .number(settings.v6TrancheThreshold)
        }
    }

    /// Sets this setting in `target` to its value in `source`.
    public func copy(from source: BoostSettings, to target: inout BoostSettings) {
        write(value(in: source), to: &target)
    }

    func write(_ value: BoostSettingValue, to settings: inout BoostSettings) {
        switch (self, value) {
        case let (.v6Aggression, .number(v)): settings.v6Aggression = v
        case let (.v6HypoCaution, .number(v)): settings.v6HypoCaution = v
        case let (.v6ConfirmedCapU, .number(v)): settings.v6ConfirmedCapU = v
        case let (.v6CommittedCapU, .number(v)): settings.v6CommittedCapU = v
        case let (.cumulativeSmbCap60Min, .number(v)): settings.cumulativeSmbCap60Min = v
        case let (.boostBolus, .number(v)): settings.boostBolus = v
        case let (.v6PrimerCapU, .number(v)): settings.v6PrimerCapU = v
        case let (.v6FastCarbConfirm, .flag(v)): settings.v6FastCarbConfirm = v
        case let (.v6AggressiveEarlyConfirm, .flag(v)): settings.v6AggressiveEarlyConfirm = v
        case let (.primerAsTempBasal, .flag(v)): settings.primerAsTempBasal = v
        case let (.v6VelocityBudgetFloor, .flag(v)): settings.v6VelocityBudgetFloor = v
        case let (.v6TrancheThreshold, .number(v)): settings.v6TrancheThreshold = v
        default: break
        }
    }
}

public enum BoostSettingValue: Codable, Equatable, Sendable {
    case number(Double)
    case flag(Bool)
}

/// What auto-configuration proposes from a `BoostHistorySummary`; nothing is written until `applied(to:)`.
public struct BoostAutoConfigProposal: Codable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Sendable, Identifiable {
        public let setting: BoostDerivedSetting
        public let current: BoostSettingValue
        /// derived, within the setting's range
        public let proposed: BoostSettingValue
        /// how `proposed` was derived
        public let basis: String
        /// why `proposed` is not applied; nil when it is
        public let heldBecause: String?

        public var id: String { setting.rawValue }
        /// Apply changes it.
        public var isChange: Bool { heldBecause == nil && proposed != current }
    }

    public struct NotDerived: Codable, Equatable, Sendable {
        public let title: String
        public let reason: String
    }

    public let windowDays: Int
    public let daysWithData: Int
    public let readingEvidence: Int
    /// %, of the covered CGM time
    public let below70Pct: Double
    public let below63Pct: Double
    public let below54Pct: Double
    /// CGM readings starting in the window, as counted (not the 5-minute equivalent)
    public let readingCount: Int
    public let smbCount: Int
    public let manualBolusCount: Int
    /// U, over the days with pump data
    public let medianTDDU: Double
    /// why nothing was derived; nil when the history was enough
    public let blockedBecause: String?
    public let items: [Item]
    public let notDerived: [NotDerived]

    public var hasChanges: Bool { items.contains(where: \.isChange) }

    /// The data the proposal was derived from, in one line (glucose in mg/dL).
    public var dataSummary: String {
        "\(windowDays) days: \(daysWithData) with insulin data, \(readingCount) CGM readings, \(smbCount) SMBs, " +
            "\(manualBolusCount) manual boluses, below 70 \(BoostAutoConfig.percent(below70Pct)), " +
            "below 54 \(BoostAutoConfig.percent(below54Pct)), median TDD \(BoostAutoConfig.units(medianTDDU))."
    }

    /// Every item's current value is still the one in `settings`: the proposal was derived against them.
    public func isCurrent(for settings: BoostSettings) -> Bool {
        items.allSatisfy { $0.setting.value(in: settings) == $0.current }
    }

    /// `settings` with the items that change written, the held ones and every other setting left as they are.
    public func applied(to settings: BoostSettings) -> BoostSettings {
        var result = settings
        for item in items where item.isChange {
            item.setting.write(item.proposed, to: &result)
        }
        return result.clamped()
    }
}

/// Boost auto-configuration from the person's history, as AAPS Boost's first-setup derivation
/// (`BoostV5AutoConfig.compute`, then `BoostV5AutoConfigApply.applyAutoConfig`'s rules) for a person who reviews
/// it: no per-setting resolution and no user-tuned skip, since nothing is written without Apply.
public enum BoostAutoConfig {
    public static func propose(_ history: BoostHistorySummary) -> BoostAutoConfigProposal {
        let current = history.current
        let window = history.windowDays
        let totals = history.dailyTotalsU.filter { $0.isFinite && $0 > 0 }
        let tddMedian = BoostV5AutoConfig.percentile(totals, 50)
        let evidence = history.readingEvidence
        let below70 = history.fractionBelow70 * 100
        let below63 = history.fractionBelow63 * 100
        let below54 = history.fractionBelow54 * 100
        let smbCount = history.smbSizesU.filter { $0.isFinite && $0 > 0 }.count
        let manualCount = history.manualBolusSizesU.filter { $0.isFinite && $0 > 0 }.count

        var notDerived = [
            BoostAutoConfigProposal.NotDerived(
                title: "Boost max IOB",
                reason: "Not derived: the lower of it and max IOB (\(units(history.maxIOBU))) applies."
            )
        ]
        if history.tranche?.threshold == nil {
            let why = history.tranche?.shortfallText ?? history.trancheUnavailable ?? "no confirm history was read"
            notDerived.append(BoostAutoConfigProposal.NotDerived(
                title: BoostDerivedSetting.v6TrancheThreshold.title,
                reason: "Not derived: \(why)."
            ))
        }

        func proposal(blocked: String?, items: [BoostAutoConfigProposal.Item]) -> BoostAutoConfigProposal {
            BoostAutoConfigProposal(
                windowDays: window, daysWithData: totals.count, readingEvidence: evidence,
                below70Pct: below70, below63Pct: below63, below54Pct: below54,
                readingCount: history.readingCount, smbCount: smbCount, manualBolusCount: manualCount,
                medianTDDU: tddMedian.isFinite ? tddMedian : 0,
                blockedBecause: blocked, items: items, notDerived: notDerived
            )
        }

        guard let s = BoostV5AutoConfig.compute(prior(history)) else {
            return proposal(
                blocked: "Needs \(BoostV5AutoConfig.minDays) days with pump data and " +
                    "\(BoostV5AutoConfig.minBgReadings) CGM readings (5-minute) in the last \(window) days; " +
                    "found \(totals.count) days and \(evidence) readings.",
                items: []
            )
        }

        let hypoProne = below54 > BoostV5AutoConfig.sev54HypoProne || below70 > BoostV5AutoConfig.tbr70HypoProne
        let wellControlled = !s.primerTbrFallback
        let guardTripped = BoostV5AutoConfigApply.raiseGuardTripped(tbrBelow70Pct: below70, timeBelow54Pct: below54)
        let guardReason: String = {
            var parts: [String] = []
            if below70 > BoostV5AutoConfigApply.tbrRaiseGuardPct {
                parts
                    .append(
                        "time below 70 mg/dL is \(percent(below70)) (over \(percent(BoostV5AutoConfigApply.tbrRaiseGuardPct)))"
                    )
            }
            if below54 >= BoostV5AutoConfigApply.tbr54RaiseGuardPct {
                parts.append(
                    "time below 54 mg/dL is \(percent(below54)) (\(percent(BoostV5AutoConfigApply.tbr54RaiseGuardPct)) or more)"
                )
            }
            return "Adds insulin while " + parts.joined(separator: " and ")
        }()
        let lows = "below 70 \(percent(below70)), below 54 \(percent(below54))"

        var items: [BoostAutoConfigProposal.Item] = []
        var after = current

        /// `loosening`: the move adds insulin, so the hypo guard holds it
        func addNumber(
            _ setting: BoostDerivedSetting,
            _ derived: Double,
            basis: String,
            loosening: (_ current: Double, _ proposed: Double) -> Bool
        ) {
            guard case let .number(now) = setting.value(in: current) else { return }
            var probe = current
            setting.write(.number(derived), to: &probe)
            guard case let .number(bounded) = setting.value(in: probe.clamped()) else { return }
            let basis = abs(bounded - derived) > BoostV5AutoConfigApply
                .defaultEps ? basis + "; held to the setting's range" : basis
            let held = abs(bounded - now) > BoostV5AutoConfigApply.defaultEps && loosening(now, bounded) && guardTripped
            items.append(BoostAutoConfigProposal.Item(
                setting: setting, current: .number(now), proposed: .number(bounded), basis: basis,
                heldBecause: held ? guardReason : nil
            ))
            if !held { setting.write(.number(bounded), to: &after) }
        }

        func addFlag(_ setting: BoostDerivedSetting, _ derived: Bool, basis: String, addsInsulinWhen on: Bool) {
            guard case let .flag(now) = setting.value(in: current) else { return }
            let held = derived != now && derived == on && guardTripped
            items.append(BoostAutoConfigProposal.Item(
                setting: setting, current: .flag(now), proposed: .flag(derived), basis: basis,
                heldBecause: held ? guardReason : nil
            ))
        }

        func raises(_ current: Double, _ proposed: Double) -> Bool { proposed > current }

        addNumber(
            .v6Aggression, s.aggression,
            basis: "0.85 if hypo-prone, 0.92 if below 70 is over 4%, else 1.0; \(lows) over \(window) days",
            loosening: raises
        )
        addNumber(
            .v6HypoCaution, s.hypoCaution,
            basis: "1 + (below 70 − 4%) / 4 + (below 54 − 1%) × 0.5, within 1–2; \(lows) over \(window) days",
            loosening: { current, proposed in proposed < current }
        )

        let smbP95 = BoostV5AutoConfig.percentile(history.smbSizesU, 95)
        let confirmedBasis: String
        if manualCount >= BoostV5AutoConfig.minManualBolusSamples {
            let manualP90 = BoostV5AutoConfig.percentile(history.manualBolusSizesU, 90)
            confirmedBasis = "Larger of the 90th percentile of \(manualCount) manual boluses (\(units(manualP90))) " +
                "and the 95th percentile of \(smbCount) SMBs (\(units(smbP95))) over \(window) days, within 1.5–7.5 U"
        } else {
            confirmedBasis = "95th percentile of \(smbCount) SMBs (\(units(smbP95))) over \(window) days, within 1.5–7.5 U; " +
                "\(manualCount) manual boluses, \(BoostV5AutoConfig.minManualBolusSamples) needed to count them"
        }
        addNumber(.v6ConfirmedCapU, s.confirmedCapU, basis: confirmedBasis, loosening: raises)

        let smbP75 = BoostV5AutoConfig.percentile(history.smbSizesU, 75)
        addNumber(
            .v6CommittedCapU, s.committedCapU,
            basis: "Larger of the 75th percentile of \(smbCount) SMBs (\(units(smbP75))) and the median TDD / 40 " +
                "(\(units(tddMedian)) over \(totals.count) days), within 0.25–5 U",
            loosening: raises
        )

        // from the caps in effect after Apply, as AAPS recomputes it from the operative caps
        addNumber(
            .cumulativeSmbCap60Min,
            BoostV5AutoConfig.cumulativeCap60Min(confirmedCapU: after.v6ConfirmedCapU, committedCapU: after.v6CommittedCapU),
            basis: "Meal dose cap, confirmed + 2 × Meal dose cap, committed, as they are after Apply, within 1–10 U",
            loosening: { current, proposed in current > 0 && proposed > current } // 0 is no cap
        )
        addNumber(
            .boostBolus, s.bolusCapU,
            basis: "iAPS max bolus (\(units(history.maxBolusU))), within 0.1–10 U",
            loosening: raises
        )

        let committedAfter = after.v6CommittedCapU
        let primer = min(
            max((committedAfter * s.primerFrac * 100).rounded() / 100, 0),
            min(committedAfter, BoostV5AutoConfig.primerCapMaxU)
        )
        let fraction = hypoProne ? "hypo-prone" : wellControlled ? "well controlled" : "neither hypo-prone nor well controlled"
        addNumber(
            .v6PrimerCapU, primer,
            basis: "Meal dose cap, committed after Apply (\(units(committedAfter))) × \(Self.number(s.primerFrac)) (\(fraction)), " +
                "at most the committed meal dose cap and 2.5 U",
            // provisioning from off is not held: the primer then goes as a temp basal (below)
            loosening: { current, proposed in current > 0 && proposed > current }
        )

        addFlag(
            .v6FastCarbConfirm, s.fastCarbConfirm,
            basis: "Off when hypo-prone (below 54 over 1.5% or below 70 over 6%); \(lows)",
            addsInsulinWhen: true
        )
        addFlag(
            .v6AggressiveEarlyConfirm, s.aggressiveEarlyConfirm,
            basis: "On only when well controlled (below 70 under 1.5% and below 54 under 0.3%); \(lows)",
            addsInsulinWhen: true
        )
        addFlag(
            .v6VelocityBudgetFloor, s.velocityBudgetFloor,
            basis: "On only when well controlled (below 70 under 1.5% and below 54 under 0.3%); \(lows)",
            addsInsulinWhen: true
        )
        if let tranche = history.tranche, let derived = tranche.threshold {
            let range = BoostSettingsLimits.v6TrancheThreshold
            let target = (min(max(derived, range.lowerBound), range.upperBound) * 100).rounded() / 100
            let now = current.v6TrancheThreshold
            let lowers = target < now - BoostV5AutoConfigApply.defaultEps
            items.append(BoostAutoConfigProposal.Item(
                setting: .v6TrancheThreshold, current: .number(now), proposed: .number(target),
                basis: BoostTrancheThreshold.basis(tranche),
                heldBecause: lowers ? "A lower threshold releases more insulin; AAPS only raises it" : nil
            ))
        }
        addFlag(
            .primerAsTempBasal, s.primerTbrFallback,
            basis: "Temp basal unless well controlled (below 70 under 1.5% and below 54 under 0.3%); \(lows)",
            addsInsulinWhen: false
        )

        return proposal(blocked: nil, items: items)
    }

    /// The derivation's input from the history.
    static func prior(_ history: BoostHistorySummary) -> BoostV5AutoConfig.PriorDosing {
        let totals = history.dailyTotalsU.filter { $0.isFinite && $0 > 0 }
        return BoostV5AutoConfig.PriorDosing(
            daysWithData: totals.count, bgReadingCount: history.readingEvidence,
            tddMedianU: BoostV5AutoConfig.percentile(totals, 50),
            manualBolusesU: history.manualBolusSizesU, smbAmountsU: history.smbSizesU,
            tbrBelow70Pct: history.fractionBelow70 * 100, timeBelow54Pct: history.fractionBelow54 * 100,
            meanGlucoseMgdl: history.meanGlucoseMgdl ?? 0, currentMaxBolusU: history.maxBolusU
        )
    }

    /// up to 2 decimals, no trailing zeros
    static func number(_ x: Double) -> String {
        var s = String(format: "%.2f", (x * 100).rounded() / 100)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    static func units(_ x: Double) -> String { "\(number(x)) U" }

    static func percent(_ x: Double) -> String { String(format: "%.1f%%", x) }
}

/// Reset auto-config values (AAPS 6.3.4): every derived setting that gives more insulin than its factory default goes
/// back to the default; one at or on the less-insulin side of it, such as one lowered by hand, stays.
public enum BoostAutoConfigReset {
    public struct Row: Equatable, Sendable, Identifiable {
        public let setting: BoostDerivedSetting
        public let now: BoostSettingValue
        public let after: BoostSettingValue

        public var id: String { setting.rawValue }
        public var isChange: Bool { now != after }
    }

    /// Each derived setting now and after the reset.
    public static func rows(_ settings: BoostSettings) -> [Row] {
        let defaults = BoostSettings()
        return BoostDerivedSetting.allCases.map { setting in
            let now = setting.value(in: settings)
            return Row(setting: setting, now: now, after: resetValue(setting, now, default: setting.value(in: defaults)))
        }
    }

    /// `settings` with the raised derived settings at their default, every other setting as it is.
    public static func reset(_ settings: BoostSettings) -> BoostSettings {
        var result = settings
        for row in rows(settings) where row.isChange {
            row.setting.write(row.after, to: &result)
        }
        return result.clamped()
    }

    static func resetValue(
        _ setting: BoostDerivedSetting,
        _ now: BoostSettingValue,
        default value: BoostSettingValue
    ) -> BoostSettingValue {
        switch (now, value) {
        case let (.number(current), .number(defaultValue)):
            guard let knob = BoostAutoConfigKnob(setting: setting) else {
                // the tranche threshold releases more insulin when lower (AAPS moreInsulinWhenHigher)
                return .number(current < defaultValue - BoostV5AutoConfigApply.defaultEps ? defaultValue : current)
            }
            return .number(BoostV5AutoConfigApply.resetValue(knob, current: current, defaultValue: defaultValue))
        case let (.flag(current), .flag(defaultValue)):
            guard let knob = BoostAutoConfigKnob(setting: setting) else { return now }
            return .flag(BoostV5AutoConfigApply.resetSwitch(knob, current: current, defaultValue: defaultValue))
        default:
            return now
        }
    }
}
