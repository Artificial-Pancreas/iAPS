import BoostIAPS
import Foundation
import Swinject

extension BoostConfig {
    final class Provider: BaseProvider, BoostConfigProvider {
        let history: BoostHistoryReader

        required init(resolver: Resolver) {
            history = BoostHistoryReader(
                insulinStats: resolver.resolve(InsulinStatsService.self)!,
                glucoseStatistics: resolver.resolve(GlucoseStatistics.self)!,
                coreData: CoreDataStorage(),
                modelLog: resolver.resolve(BoostModelLogStore.self)!
            )
            super.init(resolver: resolver)
        }
    }
}

/// The history Boost auto-configuration derives from, read through the statistics off the main actor. Nothing on the
/// dosing path calls it.
struct BoostHistoryReader: Sendable {
    let insulinStats: InsulinStatsService
    let glucoseStatistics: GlucoseStatistics
    let coreData: CoreDataStorage
    let modelLog: BoostModelLogStore

    /// The proposal from the last `windowDays` days.
    /// - Throws: when the pump events or the insulin days could not be read
    func proposal(
        windowDays: Int,
        maxBolusU: Double,
        maxIOBU: Double,
        current: BoostSettings
    ) async throws -> BoostAutoConfigProposal {
        let history = try await summary(windowDays: windowDays, maxBolusU: maxBolusU, maxIOBU: maxIOBU, current: current)
        return BoostAutoConfig.propose(history)
    }

    /// - TDD: the complete days of the window (today left out), each day with at least half of it covered by pump data
    ///   as the Insulin tab's TDD counts it (`DayInsulin.scaledTotal`), 0 for the others.
    /// - Boluses: every final bolus of `[now - window, now)`, the Nightscout copies of pump events dropped.
    /// - CGM: the window before the newest reading, time-weighted (`GlucoseStatistics.summary(rolling:)`).
    /// - Tranche threshold: the model log's dosing cycles and the CGM readings of the last
    ///   `BoostTrancheThreshold.lookbackDays` days.
    func summary(
        windowDays: Int,
        maxBolusU: Double,
        maxIOBU: Double,
        current: BoostSettings,
        now: Date = Date()
    ) async throws -> BoostHistorySummary {
        let start = now.addingTimeInterval(-.days(windowDays))
        async let events = coreData.fetchPumpEvents(from: start, to: now)
        async let coverage = coreData.fetchCoverage(from: start, to: now)
        async let days = insulinStats.days(last: windowDays + 1)
        async let glucose = glucoseStatistics.summary(
            rolling: .days(windowDays),
            bands: StatsBands(low: 70, high: 180, units: .mgdL)
        )

        let boluses = try await InsulinStatsEngine.usableEvents(events, coverage: coverage)
            .filter { $0.kind == .bolus && !$0.isMutable && $0.units > 0 }
        let totals = try await days.filter { !$0.isToday }.map { $0.isHeadline ? $0.scaledTotal : 0 }
        let histogram = await glucose.histogram
        let (tranche, trancheUnavailable) = await trancheDerivation(keepsModelLog: current.keepModelLog, now: now)
        let covered = histogram.totalSeconds
        func share(below mgdl: Int) -> Double {
            covered > 0 ? histogram.seconds(in: 0 ... mgdl - 1) / covered : 0
        }

        return BoostHistorySummary(
            windowDays: windowDays,
            dailyTotalsU: totals,
            smbSizesU: boluses.filter(\.isSMB).map(\.units),
            manualBolusSizesU: boluses.filter { !$0.isSMB }.map(\.units),
            readingCount: histogram.readingCount,
            cgmCoveredSeconds: covered,
            fractionBelow70: share(below: 70),
            fractionBelow63: share(below: 63),
            fractionBelow54: share(below: 54),
            meanGlucoseMgdl: histogram.mean,
            maxBolusU: maxBolusU,
            maxIOBU: maxIOBU,
            current: current,
            tranche: tranche,
            trancheUnavailable: trancheUnavailable
        )
    }

    private func trancheDerivation(
        keepsModelLog: Bool,
        now: Date
    ) async -> (BoostTrancheThreshold.Derivation?, String?) {
        let days = BoostTrancheThreshold.lookbackDays
        guard let read = await modelLog.dosingCycles(days: days, now: now) else {
            return (nil, keepsModelLog ? "the model log has no days yet" : "the model log is off and has no days")
        }
        if read.truncated { return (nil, "the model log of \(days) days is too large to read") }
        let confirms = BoostTrancheThreshold.confirmOnsets(read.cycles)
        guard !confirms.isEmpty else {
            return (BoostTrancheThreshold.fromEpisodes([], confirms: 0), nil)
        }
        do {
            let points = try await coreData.fetchGlucosePoints(from: now.addingTimeInterval(-.days(days)), to: now)
            let glucose = points.map { (ms: $0.time.timeIntervalSince1970 * 1000, mgdl: Double($0.mgdl)) }
            return (BoostTrancheThreshold.derive(confirmTimesMs: confirms, glucose: glucose), nil)
        } catch {
            return (nil, "could not read the CGM history: \(error.localizedDescription)")
        }
    }
}

/// Derive from history on the schedule in Boost's settings, checked after loop cycles and when the Boost screen
/// opens, never on the dosing path. Without "Apply automatically" a run leaves a proposal for review; with it, AAPS's
/// re-derivation rules change the derived settings unattended and every change is listed, to be reverted.
actor BoostAutoConfigService {
    static let file = "boost/auto_config.json"
    /// Days with insulin data in the 28-day window for it to be used; else 14 days.
    static let longWindowMinDays = 21

    private let storage: FileStorage
    private let settingsStore: BoostSettingsStore
    private let reader: BoostHistoryReader
    private let appCoordinator: AppCoordinator
    private var state: BoostAutoConfigState?
    private var running = false

    init(storage: FileStorage, settingsStore: BoostSettingsStore, reader: BoostHistoryReader, appCoordinator: AppCoordinator) {
        self.storage = storage
        self.settingsStore = settingsStore
        self.reader = reader
        self.appCoordinator = appCoordinator
    }

    nonisolated func checkSoon() {
        Task.detached(priority: .utility) {
            await self.runIfDue()
        }
    }

    func current() async -> BoostAutoConfigState {
        if let state { return state }
        let loaded = await storage.retrieve(Self.file, as: BoostAutoConfigState.self) ?? BoostAutoConfigState()
        if let state { return state }
        state = loaded
        return loaded
    }

    func runIfDue(now: Date = Date()) async {
        guard !running else { return }
        running = true
        defer { running = false }
        let settings = await settingsStore.settings()
        var st = await current()
        let signature = BoostAutoConfigSchedule.signature(settings)
        switch BoostAutoConfigSchedule.decide(settings: settings, last: st.lastRun, now: now, timeZone: .current) {
        case .notDue,
             .off:
            return
        case let .arm(slot):
            st.lastRun = BoostAutoConfigSchedule.RunRecord(slot: slot, ranAt: nil, schedule: signature)
            await save(st)
        case let .run(slot):
            // stamped first: a run that fails is not retried before the next slot
            st.lastRun = BoostAutoConfigSchedule.RunRecord(slot: slot, ranAt: now, schedule: signature)
            await save(st)
            await derive(settings: settings, now: now)
        }
    }

    private func derive(settings: BoostSettings, now: Date) async {
        var st = await current()
        let maxBolusU = NSDecimalNumber(decimal: appCoordinator.pumpSettings.value.maxBolus).doubleValue
        let maxIOBU = NSDecimalNumber(decimal: appCoordinator.preferences.value.maxIOB).doubleValue
        do {
            var history = try await reader.summary(
                windowDays: 28,
                maxBolusU: maxBolusU,
                maxIOBU: maxIOBU,
                current: settings,
                now: now
            )
            if history.daysWithData < Self.longWindowMinDays {
                history = try await reader.summary(
                    windowDays: 14,
                    maxBolusU: maxBolusU,
                    maxIOBU: maxIOBU,
                    current: settings,
                    now: now
                )
            }
            let proposal = BoostAutoConfig.propose(history)
            if let blocked = proposal.blockedBecause {
                st.lastRunNote = blocked
            } else if settings.autoConfigApplyAutomatically {
                guard let result = BoostAutoConfigRedrive.run(history: history, settings: settings, ledger: st.ledger, now: now)
                else {
                    st.lastRunNote = "Not enough history."
                    await save(st)
                    return
                }
                let derived = BoostDerivedSetting.allCases
                let saved = await settingsStore.update { s in
                    // only onto the settings the run read: an edit in the meantime wins
                    guard derived.allSatisfy({ $0.value(in: s) == $0.value(in: settings) }) else { return }
                    for setting in derived {
                        setting.copy(from: result.settings, to: &s)
                    }
                }
                if derived.allSatisfy({ $0.value(in: saved) == $0.value(in: result.settings) }) {
                    st.ledger = result.ledger
                    st.add(result.changes)
                    st.lastRunNote = (result.changes.isEmpty ? "Nothing changed. " : "Changed \(result.changes.count). ") +
                        proposal.dataSummary
                } else {
                    st.lastRunNote = "Boost's settings were edited during the run; nothing changed."
                }
                result.notes.forEach { debug(.openAPS, "Boost re-derivation: \($0)") }
            } else if proposal.hasChanges {
                st.pending = BoostAutoConfigState.Pending(date: now, proposal: proposal)
                st.lastRunNote = "New proposal. " + proposal.dataSummary
            } else {
                st.lastRunNote = "Nothing to change. " + proposal.dataSummary
            }
        } catch {
            st.lastRunNote = "Could not read the history: \(error.localizedDescription)"
        }
        debug(.openAPS, "Boost scheduled derivation: \(st.lastRunNote ?? "")")
        await save(st)
    }

    /// Writes the pending proposal's changes unless a derived setting changed since; the settings after.
    func applyPending() async -> (settings: BoostSettings, applied: Bool)? {
        var st = await current()
        guard let pending = st.pending else { return nil }
        let (saved, applied) = await apply(pending.proposal)
        st = await current()
        st.pending = nil
        await save(st)
        return (saved, applied)
    }

    func dismissPending() async {
        var st = await current()
        st.pending = nil
        await save(st)
    }

    /// Writes a reviewed proposal and records its values as auto-config's.
    func apply(_ proposal: BoostAutoConfigProposal) async -> (settings: BoostSettings, applied: Bool) {
        let saved = await settingsStore.update { settings in
            guard proposal.isCurrent(for: settings) else { return }
            settings = proposal.applied(to: settings)
        }
        let changes = proposal.items.filter(\.isChange)
        let applied = changes.allSatisfy { $0.setting.value(in: saved) == $0.proposed }
        if applied {
            var st = await current()
            st.ledger.recordApplied(proposal, settings: saved)
            await save(st)
        }
        return (saved, applied)
    }

    /// Reset auto-config values (`BoostAutoConfigReset`), then clears the re-derivation's movement ledgers so the next
    /// unattended run measures from the new values. The settings after; nil while a scheduled run is in progress.
    func resetValues() async -> BoostSettings? {
        guard !running else { return nil }
        running = true
        defer { running = false }
        let saved = await settingsStore.update { $0 = BoostAutoConfigReset.reset($0) }
        var st = await current()
        st.ledger.clearMovement()
        await save(st)
        debug(.openAPS, "Boost auto-config: raised values reset by the user")
        return saved
    }

    /// Undoes an unattended change; the settings after, nil when the setting no longer holds the changed value.
    func revert(_ id: BoostAutoConfigChange.ID) async -> BoostSettings? {
        var st = await current()
        let before = await settingsStore.settings()
        guard let reverted = st.revert(id, in: before) else { return nil }
        guard let change = st.changes.first(where: { $0.id == id }) else { return nil }
        let saved = await settingsStore.update { s in
            guard change.setting.value(in: s) == change.setting.value(in: before) else { return }
            change.setting.copy(from: reverted, to: &s)
        }
        guard change.setting.value(in: saved) == change.setting.value(in: reverted) else { return nil }
        await save(st)
        return saved
    }

    private func save(_ st: BoostAutoConfigState) async {
        state = st
        await storage.save(st, as: Self.file)
    }
}
