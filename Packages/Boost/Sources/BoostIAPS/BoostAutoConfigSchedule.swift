import BoostCore
import Foundation

/// When derive-from-history runs on its own: daily or weekly at a local time.
public enum BoostAutoConfigSchedule {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case off
        case daily
        case weekly
    }

    /// The slot a run was for, and when it ran; `ranAt` nil marks a schedule seen but not run (armed).
    public struct RunRecord: Codable, Equatable, Sendable {
        public var slot: Date
        public var ranAt: Date?
        /// The schedule the slot belongs to; another one re-arms instead of running.
        public var schedule: String

        public init(slot: Date, ranAt: Date?, schedule: String) {
            self.slot = slot
            self.ranAt = ranAt
            self.schedule = schedule
        }
    }

    public enum Decision: Equatable, Sendable {
        case off
        case notDue
        /// A new or edited schedule: record the latest slot without running, so the next slot runs.
        case arm(slot: Date)
        case run(slot: Date)
    }

    /// Two runs at least this far apart, whatever the local days (a time zone change can bring two slots close).
    public static let minimumGap: TimeInterval = 12 * 3600

    public static func signature(_ s: BoostSettings) -> String {
        switch s.autoConfigSchedule {
        case .off: return "off"
        case .daily: return "daily@\(s.autoConfigMinute)"
        case .weekly: return "weekly\(s.autoConfigWeekday)@\(s.autoConfigMinute)"
        }
    }

    /// At most one run per slot; a missed slot runs once when next checked; never twice on one local day.
    public static func decide(settings: BoostSettings, last: RunRecord?, now: Date, timeZone: TimeZone) -> Decision {
        guard let slot = latestSlot(settings: settings, now: now, timeZone: timeZone) else { return .off }
        guard let last, last.schedule == signature(settings) else { return .arm(slot: slot) }
        guard slot > last.slot else { return .notDue }
        if let ranAt = last.ranAt {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            if calendar.isDate(ranAt, inSameDayAs: now) || now.timeIntervalSince(ranAt) < minimumGap { return .notDue }
        }
        return .run(slot: slot)
    }

    /// The latest slot at or before `now` in `timeZone`. A time skipped by a clock change moves to the next valid
    /// time; a repeated one takes its first occurrence.
    public static func latestSlot(settings: BoostSettings, now: Date, timeZone: TimeZone) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let hour = settings.autoConfigMinute / 60
        let minute = settings.autoConfigMinute % 60
        let today = calendar.startOfDay(for: now)
        let days: Int
        switch settings.autoConfigSchedule {
        case .off: return nil
        case .daily: days = 1
        case .weekly: days = 7
        }
        for back in 0 ... days {
            guard let day = calendar.date(byAdding: .day, value: -back, to: today) else { continue }
            if settings.autoConfigSchedule == .weekly, calendar.component(.weekday, from: day) != settings.autoConfigWeekday {
                continue
            }
            guard let slot = calendar.date(
                bySettingHour: hour, minute: minute, second: 0, of: day,
                matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward
            ) else { continue }
            if slot <= now { return slot }
        }
        return nil
    }
}

// MARK: Unattended re-derivation

/// What the unattended re-derivation keeps between runs (AAPS's baseline, pending and written ledgers).
public struct BoostAutoConfigLedger: Codable, Equatable, Sendable {
    /// The derivation at the last write, per tracked knob (`BoostAutoConfigKnob` raw value).
    public var baselines: [String: Double] = [:]
    /// Values waiting to repeat, and the previous window's verdicts for the switches.
    public var pending: [String: Double] = [:]
    /// What auto-config last wrote, per knob; switches as 1 or 0.
    public var written: [String: Double] = [:]
    /// Computed caps a person reverted, at the value reverted to. Re-derivation leaves them while they hold that
    /// value: a revert to the factory value would otherwise read as auto-config's and be recomputed.
    public var keptByPerson: [String: Double] = [:]

    /// The caps re-derivation recomputes rather than tracks.
    static let computedKnobs: Set<BoostAutoConfigKnob> = [.cumulativeSmbCap60Min, .primerCapU]

    public init() {}

    /// Forgets what re-derivation is waiting to see again and its baselines (AAPS MOVEMENT_LEDGERS), so the next run
    /// measures from the settings as they are. The written ledger stays: it is how re-derivation knows a value is
    /// auto-config's.
    public mutating func clearMovement() {
        baselines = [:]
        pending = [:]
    }

    /// Records what a reviewed proposal wrote as auto-config's, so re-derivation keeps following those values.
    public mutating func recordApplied(_ proposal: BoostAutoConfigProposal, settings: BoostSettings) {
        for item in proposal.items where item.isChange {
            switch item.setting.value(in: settings) {
            case let .number(v): written[item.setting.ledgerKey] = v
            case let .flag(b): written[item.setting.ledgerKey] = b ? 1 : 0
            }
        }
    }
}

/// One setting an unattended run changed.
public struct BoostAutoConfigChange: Codable, Equatable, Sendable, Identifiable {
    public var date: Date
    public var setting: BoostDerivedSetting
    public var from: BoostSettingValue
    public var to: BoostSettingValue
    /// The rule that moved it.
    public var basis: String
    public var reverted: Bool = false

    public var id: String { "\(date.timeIntervalSince1970)-\(setting.rawValue)" }

    public init(date: Date, setting: BoostDerivedSetting, from: BoostSettingValue, to: BoostSettingValue, basis: String) {
        self.date = date
        self.setting = setting
        self.from = from
        self.to = to
        self.basis = basis
    }

    /// `settings` with the old value back; nil when the setting no longer holds the value this change wrote.
    public func reverting(_ settings: BoostSettings) -> BoostSettings? {
        guard !reverted, setting.value(in: settings) == to else { return nil }
        var s = settings
        setting.write(from, to: &s)
        return s.clamped()
    }
}

public struct BoostRedriveResult: Sendable {
    public var settings: BoostSettings
    public var ledger: BoostAutoConfigLedger
    public var changes: [BoostAutoConfigChange]
    /// Every knob's outcome, for the log.
    public var notes: [String]
}

extension BoostAutoConfigKnob {
    var setting: BoostDerivedSetting? {
        switch self {
        case .aggression: return .v6Aggression
        case .hypoCaution: return .v6HypoCaution
        case .confirmedCapU: return .v6ConfirmedCapU
        case .committedCapU: return .v6CommittedCapU
        case .cumulativeSmbCap60Min: return .cumulativeSmbCap60Min
        case .boostBolus: return .boostBolus
        case .primerCapU: return .v6PrimerCapU
        case .fastCarbConfirm: return .v6FastCarbConfirm
        case .aggressiveEarlyConfirm: return .v6AggressiveEarlyConfirm
        case .primerTbrFallback: return .primerAsTempBasal
        case .velocityBudgetFloor: return .v6VelocityBudgetFloor
        }
    }

    init?(setting: BoostDerivedSetting) {
        guard let knob = Self.allCases.first(where: { $0.setting == setting }) else { return nil }
        self = knob
    }
}

extension BoostDerivedSetting {
    init?(ledgerKey: String) {
        guard let setting = Self.allCases.first(where: { $0.ledgerKey == ledgerKey }) else { return nil }
        self = setting
    }
}

/// AAPS Boost's scheduled re-derivation (`OpenAPSBoostV5Plugin.maybeRedrive` over
/// `BoostV5AutoConfigApply.redrive`, `resolvePrimerRoute` and `resolveInsulinAddingSwitch`), on Boost's settings.
public enum BoostAutoConfigRedrive {
    /// nil when the history is too thin to derive from (nothing changes, as AAPS's skip).
    public static func run(
        history: BoostHistorySummary,
        settings: BoostSettings,
        ledger: BoostAutoConfigLedger,
        now: Date
    ) -> BoostRedriveResult? {
        guard let suggestion = BoostV5AutoConfig.compute(BoostAutoConfig.prior(history)) else { return nil }
        return run(
            suggestion: suggestion,
            below70Pct: history.fractionBelow70 * 100,
            below54Pct: history.fractionBelow54 * 100,
            bgReadings: history.readingEvidence,
            tranche: history.tranche,
            settings: settings,
            ledger: ledger,
            now: now
        )
    }

    static func run(
        suggestion: BoostV5AutoConfig.Suggestion,
        below70Pct: Double,
        below54Pct: Double,
        bgReadings: Int,
        tranche: BoostTrancheThreshold.Derivation? = nil,
        settings start: BoostSettings,
        ledger startLedger: BoostAutoConfigLedger,
        now: Date
    ) -> BoostRedriveResult {
        var settings = start
        var ledger = startLedger
        let defaults = BoostSettings()
        // a kept value the person has since changed is theirs to the usual rules again
        for (key, value) in ledger.keptByPerson {
            guard let setting = BoostDerivedSetting(ledgerKey: key), setting.value(in: start) == .number(value)
            else {
                ledger.keptByPerson[key] = nil
                continue
            }
        }
        var basis: [BoostDerivedSetting: String] = [:]
        var notes: [String] = []

        func number(_ knob: BoostAutoConfigKnob, in s: BoostSettings) -> Double? {
            guard let setting = knob.setting, case let .number(v) = setting.value(in: s) else { return nil }
            return v
        }
        func flag(_ knob: BoostAutoConfigKnob) -> Bool {
            guard let setting = knob.setting, case let .flag(b) = setting.value(in: settings) else { return false }
            return b
        }
        func defaultFlag(_ knob: BoostAutoConfigKnob) -> Bool {
            guard let setting = knob.setting, case let .flag(b) = setting.value(in: defaults) else { return false }
            return b
        }
        func put(_ knob: BoostAutoConfigKnob, _ value: BoostSettingValue) {
            knob.setting?.write(value, to: &settings)
            settings = settings.clamped()
        }
        func record(_ knob: BoostAutoConfigKnob) {
            switch knob.setting?.value(in: settings) {
            case let .number(v): ledger.written[knob.rawValue] = v
            case let .flag(b): ledger.written[knob.rawValue] = b ? 1 : 0
            case nil: break
            }
        }
        func note(_ knob: BoostAutoConfigKnob, _ reason: String) {
            notes.append("\(knob.rawValue): \(reason)")
            if let setting = knob.setting { basis[setting] = reason }
        }

        let resolutions = BoostV5AutoConfigApply.redrive(
            suggestion: suggestion,
            tbrBelow70Pct: below70Pct,
            timeBelow54Pct: below54Pct,
            storedValue: { number($0, in: settings) },
            currentDefault: { number($0, in: defaults) ?? 0 },
            baselineValue: { ledger.baselines[$0.rawValue] },
            pendingValue: { ledger.pending[$0.rawValue] },
            put: { put($0, .number($1)) },
            setBaseline: { ledger.baselines[$0.rawValue] = $1 },
            setPending: { ledger.pending[$0.rawValue] = $1 },
            isUserTuned: { knob in
                BoostV5AutoConfigApply.isUserTuned(
                    storedValue: number(knob, in: settings),
                    factoryDefaults: [number(knob, in: defaults) ?? 0]
                )
            },
            lastWritten: { ledger.written[$0.rawValue] },
            recordWritten: { knob, _ in record(knob) }
        )
        for r in resolutions { note(r.knob, r.reason) }

        let raiseGuard = BoostV5AutoConfigApply.raiseGuardTripped(tbrBelow70Pct: below70Pct, timeBelow54Pct: below54Pct)
        let routeKnob = BoostAutoConfigKnob.primerTbrFallback
        let route = BoostV5AutoConfigApply.resolvePrimerRoute(
            wellControlled: !suggestion.primerTbrFallback,
            bgReadings: bgReadings,
            previousWellControlled: ledger.pending[BoostV5AutoConfigApply.primerRoutePrevWcKey].map { $0 >= 0.5 },
            stored: flag(routeKnob),
            lastWritten: ledger.written[routeKnob.rawValue].map { $0 >= 0.5 },
            put: { put(routeKnob, .flag($0)) },
            recordWritten: { _ in record(routeKnob) },
            recordWellControlled: { wc in
                ledger.pending[BoostV5AutoConfigApply.primerRoutePrevWcKey] = wc.map { $0 ? 1 : 0 }
            }
        )
        note(routeKnob, route.reason)

        let switches: [(BoostAutoConfigKnob, Bool)] = [
            (.aggressiveEarlyConfirm, suggestion.aggressiveEarlyConfirm),
            (.fastCarbConfirm, suggestion.fastCarbConfirm)
        ]
        for (knob, allowsOn) in switches {
            let verdictKey = BoostV5AutoConfigApply.switchPreviousVerdictKey(knob)
            let written = ledger.written[knob.rawValue]
            let r = BoostV5AutoConfigApply.resolveInsulinAddingSwitch(
                allowsOn: allowsOn,
                raiseGuard: raiseGuard,
                bgReadings: bgReadings,
                previousAllowsOn: ledger.pending[verdictKey].map { $0 >= 0.5 },
                stored: flag(knob),
                defaultValue: defaultFlag(knob),
                lastWritten: written.flatMap { $0 >= 0 ? $0 >= 0.5 : nil },
                userMarked: written == BoostV5AutoConfigApply.switchUserSetMark,
                put: { put(knob, .flag($0)) },
                recordWritten: { _ in record(knob) },
                recordVerdict: { v in ledger.pending[verdictKey] = v.map { $0 ? 1 : 0 } }
            )
            note(knob, r.reason)
        }

        // The tranche threshold, by its own rules, on every run (AAPS resolveTrancheThreshold); not the velocity-budget
        // floor, which AAPS leaves to its live 14-day gate after the first setup
        let trancheKey = BoostTrancheThreshold.ledgerKey
        if ledger.keptByPerson[trancheKey] == nil {
            let r = BoostTrancheThreshold.resolve(
                derivation: tranche,
                stored: settings.v6TrancheThreshold,
                lastWritten: ledger.written[trancheKey],
                below70Pct: below70Pct,
                below54Pct: below54Pct
            )
            if case let .written(value) = r.outcome {
                settings.v6TrancheThreshold = value
                settings = settings.clamped()
                ledger.written[trancheKey] = settings.v6TrancheThreshold
            }
            notes.append("\(trancheKey): \(r.reason)")
            basis[.v6TrancheThreshold] = tranche.map { BoostTrancheThreshold.basis($0) } ?? r.reason
        }

        for (key, value) in ledger.keptByPerson {
            guard let setting = BoostDerivedSetting(ledgerKey: key), setting.value(in: settings) != .number(value)
            else { continue }
            setting.write(.number(value), to: &settings)
            ledger.written[key] = startLedger.written[key]
            notes.append("\(key): kept: reverted by you to \(value)")
            basis[setting] = "kept: reverted by you to \(value)"
        }

        let changes = BoostDerivedSetting.allCases.compactMap { setting -> BoostAutoConfigChange? in
            let before = setting.value(in: start)
            let after = setting.value(in: settings)
            guard before != after else { return nil }
            return BoostAutoConfigChange(date: now, setting: setting, from: before, to: after, basis: basis[setting] ?? "")
        }
        return BoostRedriveResult(settings: settings, ledger: ledger, changes: changes, notes: notes)
    }
}

/// Everything the scheduled derivation keeps, in its own file.
public struct BoostAutoConfigState: Codable, Equatable, Sendable {
    public struct Pending: Codable, Equatable, Sendable {
        public var date: Date
        public var proposal: BoostAutoConfigProposal

        public init(date: Date, proposal: BoostAutoConfigProposal) {
            self.date = date
            self.proposal = proposal
        }
    }

    public var lastRun: BoostAutoConfigSchedule.RunRecord?
    /// What the last scheduled run found, in a line.
    public var lastRunNote: String?
    /// A scheduled proposal waiting for review.
    public var pending: Pending?
    public var ledger = BoostAutoConfigLedger()
    /// Unattended changes, newest first.
    public var changes: [BoostAutoConfigChange] = []

    public static let maxChanges = 50

    public init() {}

    public static let keptNote = "kept: reverted by you — not derived automatically until you change it"

    /// The setting holds the value the person reverted it to, which re-derivation leaves alone until they change it.
    public func isKeptByYou(_ setting: BoostDerivedSetting, in settings: BoostSettings) -> Bool {
        guard let value = ledger.keptByPerson[setting.ledgerKey] else { return false }
        return setting.value(in: settings) == .number(value)
    }

    public mutating func add(_ new: [BoostAutoConfigChange]) {
        changes = Array((new + changes).prefix(Self.maxChanges))
    }

    /// Undoes a change: `settings` with the old value back, or nil when the setting no longer holds the value the
    /// change wrote. A reverted computed cap is kept as the person's (`BoostAutoConfigLedger.keptByPerson`).
    public mutating func revert(_ id: BoostAutoConfigChange.ID, in settings: BoostSettings) -> BoostSettings? {
        guard let index = changes.firstIndex(where: { $0.id == id }),
              let reverted = changes[index].reverting(settings) else { return nil }
        changes[index].reverted = true
        let change = changes[index]
        let kept = change.setting == .v6TrancheThreshold
            || BoostAutoConfigKnob(setting: change.setting).map { BoostAutoConfigLedger.computedKnobs.contains($0) } ?? false
        if kept, case let .number(value) = change.setting.value(in: reverted) {
            ledger.keptByPerson[change.setting.ledgerKey] = value
        }
        return reverted
    }
}
