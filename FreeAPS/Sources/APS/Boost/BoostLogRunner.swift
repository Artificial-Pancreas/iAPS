import BoostIAPS
import CoreMotion
import Foundation

/// Runs Boost: as the dosing algorithm when it is enabled (`dose`), or beside the loop to log its decision next
/// to the enacted one (`record`). Both share one cycle state, read and written one run at a time. Every loop
/// cycle's decision goes to the decision history, and each loop cycle checks the derive-from-history schedule.
actor BoostRunner {
    static let stateFile = "boost/cycle_state.json"

    private let storage: FileStorage
    private let settingsStore: BoostSettingsStore
    let history: BoostDecisionHistoryStore
    let modelLog: BoostModelLogStore
    private let autoConfig: BoostAutoConfigService
    private let glucoseHistory: CoreDataStorage
    /// Reads the running temp target, and sets and cancels Boost's own recovery temp target.
    private let tempTargets: TempTargetsStorage
    /// The stored glucose readings, for the newest manual entry.
    private let appCoordinator: AppCoordinator
    let stepSource = BoostStepSource()
    /// The 14-day low gate, recomputed off the dosing path at most hourly; nil until the first computation.
    private var lowGate: BoostLowExposureGate?
    private var lowGateRefreshing = false
    /// Every read and write of the cycle state, so a clear cannot interleave with a cycle.
    private let serializer = TaskSerializer()
    /// nil until read from the file; held in memory between cycles.
    private var state: BoostCycleState?

    init(
        storage: FileStorage,
        settingsStore: BoostSettingsStore,
        history: BoostDecisionHistoryStore,
        modelLog: BoostModelLogStore,
        autoConfig: BoostAutoConfigService,
        glucoseHistory: CoreDataStorage,
        tempTargets: TempTargetsStorage,
        appCoordinator: AppCoordinator
    ) {
        self.storage = storage
        self.appCoordinator = appCoordinator
        self.tempTargets = tempTargets
        self.glucoseHistory = glucoseHistory
        self.settingsStore = settingsStore
        self.history = history
        self.modelLog = modelLog
        self.autoConfig = autoConfig
        // seeds the Home status bar
        Task.detached(priority: .utility) {
            _ = await history.latest()
            _ = await settingsStore.settings()
        }
    }

    /// Boost's suggestion when Boost is enabled, nil when it is not. With `advancesState` (the loop's own
    /// cycle) the new state is saved before it returns; any other call leaves the state as it was. Throws when
    /// Boost has no decision, so the cycle fails.
    func dose(_ inputs: BoostCycleInputs, context: BoostSuggestionContext, advancesState: Bool) async throws -> Suggestion? {
        let settings = await settingsStore.settings()
        guard settings.enabled else { return nil }
        let inputs =
            await withTempTarget(withLowGate(
                await withSteps(withLastManualGlucose(inputs), settings: settings),
                settings: settings
            ))
        defer { if advancesState { autoConfig.checkSoon() } }
        let (suggestion, decision) = try await serializer.run {
            let prior = await loadState()
            do {
                let (suggestion, decision, newState) = try BoostCycle.dose(
                    inputs, settings: settings, state: prior, context: context, advancesState: advancesState
                )
                let record = BoostDecisionRecord(date: inputs.clock, mode: .dosing, decision: decision, enacted: nil)
                if advancesState {
                    debug(.openAPS, "Boost: \(record.summaryLine) | \(suggestion.reason)")
                    state = newState
                    await storage.save(newState, as: Self.stateFile)
                    history.record(record)
                    if settings.keepModelLog {
                        modelLog.record(.init(record: record, model: decision.model, timeZone: inputs.timeZone))
                    }
                } else {
                    // not the loop's cycle: nothing is enacted from here
                    let computed = record.boost.map(BoostDecisionRecord.doseText) ?? "-"
                    debug(.openAPS, "Boost (state kept), computed only: \(computed) | \(suggestion.reason)")
                }
                return (suggestion, decision)
            } catch {
                let record = BoostDecisionRecord(date: inputs.clock, mode: .dosing, error: "\(error)", enacted: nil)
                if advancesState {
                    debug(.openAPS, "Boost: \(record.summaryLine)")
                    history.record(record)
                } else {
                    debug(.openAPS, "Boost (state kept): no decision: \(error)")
                }
                throw error
            }
        }
        if advancesState { applyRecoveryTarget(decision) }
        return suggestion
    }

    /// Sets or cancels Boost's own recovery temp target as the loop's cycle decided, each only if the running temp
    /// target still allows it. Not awaited: the temp target store publishes the change to the loop.
    private func applyRecoveryTarget(_ decision: BoostDecision) {
        let tempTargets = tempTargets
        if let start = decision.recoveryTargetCancel {
            Task.detached(priority: .userInitiated) {
                let cancelled = await tempTargets.cancelTempTarget(startedAt: start)
                debug(.openAPS, "Boost recovery target: \(cancelled ? "cancelled" : "not running, nothing cancelled")")
            }
        }
        if let request = decision.recoveryTargetRequest {
            Task.detached(priority: .userInitiated) {
                let set = await tempTargets.enactUnlessRunning(request.tempTarget(enteredBy: TempTarget.manual))
                debug(
                    .openAPS,
                    set ? "Boost recovery target: \(request.targetMgdl) mg/dL for \(request.durationMin) min"
                        : "Boost recovery target: a temp target is running, so none is set"
                )
            }
        }
    }

    /// One loop cycle that iAPS's own algorithm decided: its inputs and the suggestion it settled on.
    /// Logs Boost's decision when "Log only" is on, or when Boost is enabled but stood down for Auto ISF.
    nonisolated func record(_ inputs: BoostCycleInputs, enacted: Suggestion) {
        Task.detached(priority: .utility) {
            await self.run(inputs, enacted: enacted)
            self.autoConfig.checkSoon()
        }
    }

    /// Deletes the cycle state, so the next cycle starts as the first.
    func clearState() async {
        await serializer.run {
            state = .initial
            await storage.remove(Self.stateFile)
        }
        debug(.openAPS, "Boost: state cleared")
    }

    private func loadState() async -> BoostCycleState {
        if let state { return state }
        return await storage.retrieve(Self.stateFile, as: BoostCycleState.self) ?? .initial
    }

    private func run(_ inputs: BoostCycleInputs, enacted suggestion: Suggestion) async {
        let settings = await settingsStore.settings()
        guard settings.logOnly || settings.enabled else { return }
        let mode: BoostDecisionRecord.Mode = settings.enabled ? .stoodDown : .logOnly
        let enacted = BoostDecisionRecord.Dose(
            units: suggestion.units.map { NSDecimalNumber(decimal: $0).doubleValue },
            rate: suggestion.rate.map { NSDecimalNumber(decimal: $0).doubleValue },
            duration: suggestion.duration
        )
        let inputs =
            await withTempTarget(withLowGate(
                await withSteps(withLastManualGlucose(inputs), settings: settings),
                settings: settings
            ))
        await serializer.run {
            let prior = await loadState()
            do {
                let (decision, newState) = try BoostCycle.run(inputs, settings: settings, state: prior)
                state = newState
                await storage.save(newState, as: Self.stateFile)
                let record = BoostDecisionRecord(date: inputs.clock, mode: mode, decision: decision, enacted: enacted)
                debug(.openAPS, "Boost: \(record.summaryLine) | \(decision.reason)")
                history.record(record)
                if settings.keepModelLog {
                    modelLog.record(.init(record: record, model: decision.model, timeZone: inputs.timeZone))
                }
            } catch {
                state = prior
                let record = BoostDecisionRecord(date: inputs.clock, mode: mode, error: "\(error)", enacted: enacted)
                debug(.openAPS, "Boost: \(record.summaryLine)")
                history.record(record)
            }
        }
    }

    /// The 14-day low gate as last computed, when a setting reads it. A missing or stale one is recomputed in the
    /// background: the cycle never waits for the 14-day read, and goes on with the gate it has (closed when none).
    private func withLowGate(_ inputs: BoostCycleInputs, settings: BoostSettings) -> BoostCycleInputs {
        guard BoostLowExposureGate.isNeeded(settings) else { return inputs }
        var inputs = inputs
        inputs.lowExposureGate = lowGate
        if lowGate?.isStale(at: Date()) ?? true { refreshLowGate() }
        return inputs
    }

    private func refreshLowGate() {
        guard !lowGateRefreshing else { return }
        lowGateRefreshing = true
        let source = glucoseHistory
        Task.detached(priority: .utility) {
            let gate = await Self.computeLowGate(source, now: Date())
            await self.store(gate)
        }
    }

    private func store(_ gate: BoostLowExposureGate) {
        lowGate = gate
        lowGateRefreshing = false
        debug(.openAPS, "Boost low gate: \(gate.status(at: gate.computedAt)), \(gate.readings) readings")
    }

    /// The gate for the settings screen: computed now when there is none or it is stale.
    func lowExposureGate() async -> BoostLowExposureGate? {
        if let lowGate, !lowGate.isStale(at: Date()) { return lowGate }
        let gate = await Self.computeLowGate(glucoseHistory, now: Date())
        if lowGate.map({ $0.computedAt <= gate.computedAt }) ?? true { lowGate = gate }
        return lowGate
    }

    private static func computeLowGate(_ source: CoreDataStorage, now: Date) async -> BoostLowExposureGate {
        do {
            let points = try await source.fetchGlucosePoints(
                from: now.addingTimeInterval(-.days(BoostLowExposureGate.windowDays)),
                to: now
            )
            return BoostLowExposureGate(computedAt: now, valuesMgdl: points.lazy.map { Double($0.mgdl) })
        } catch {
            return .unreadable(at: now, error.localizedDescription)
        }
    }

    /// The meal times the learner trusts now, for the settings screen.
    func learnedMealTimes(settings: BoostSettings) async -> (times: [BoostPreMeal.LearnedTime], sessions: Int) {
        let current = await serializer.run { await loadState() }
        let offsetMs = Double(TimeZone.current.secondsFromGMT()) * 1000
        return BoostPreMeal.learned(current.mealTimes, settings: settings, localOffsetMs: offsetMs)
    }

    /// The newest manual glucose entry (a finger stick, here or from Nightscout) at or before the clock, for the
    /// calibration SMB block. The cycle's glucose loses it once a CGM reading follows within the 5-minute spacing.
    private func withLastManualGlucose(_ inputs: BoostCycleInputs) -> BoostCycleInputs {
        var inputs = inputs
        let clock = inputs.clock
        // newest -> oldest
        inputs.lastManualGlucose = appCoordinator.glucoseRaw.value.first {
            BoostCycleInputs.isManualGlucoseType($0.type) && $0.dateString <= clock
        }?.dateString
        return inputs
    }

    /// The temp target running now, from which Boost tells its own recovery target.
    private func withTempTarget(_ inputs: BoostCycleInputs) async -> BoostCycleInputs {
        var inputs = inputs
        inputs.activeTempTarget = await tempTargets.current()
        return inputs
    }

    /// The phone's steps when "Use steps" is on, read before the cycle within the step source's time bound.
    private func withSteps(_ inputs: BoostCycleInputs, settings: BoostSettings) async -> BoostCycleInputs {
        var inputs = inputs
        guard settings.useSteps else {
            inputs.steps = .off
            return inputs
        }
        inputs.steps = await stepSource.read(clock: inputs.clock, timeZone: inputs.timeZone)
        inputs.lastStepRead = await stepSource.lastCountsDate
        return inputs
    }
}

extension OverrideSnapshot {
    /// One activation of an override: the preset's id and the activation time, so re-activating a preset is
    /// a change too.
    var boostKey: String {
        "\(id)|\(date.map { String(Int64(($0.timeIntervalSince1970 * 1000).rounded())) } ?? "-")"
    }
}

/// Boost's decision for every loop cycle, newest first, in its own file (one JSON line per cycle). An entry is
/// appended in its own task, so no cycle waits for it; the file is rewritten only to drop expired entries, about
/// once a day. A failed write is logged.
actor BoostDecisionHistoryStore {
    static let file = "boost/decision_history.jsonl"
    /// Expired entries the file may hold before it is rewritten.
    static let compactionSlack = 288

    private let storage: FileStorage
    private var records: [BoostDecisionRecord]?
    private let encoder = JSONEncoder()
    /// Told the entries, newest first, after they change (the Home strip); never on the dosing path.
    private let onChange: @Sendable([BoostDecisionRecord]) -> Void

    init(storage: FileStorage, onChange: @escaping @Sendable([BoostDecisionRecord]) -> Void = { _ in }) {
        self.storage = storage
        self.onChange = onChange
    }

    nonisolated func record(_ entry: BoostDecisionRecord) {
        Task.detached(priority: .utility) {
            await self.append(entry)
        }
    }

    func entries() async -> [BoostDecisionRecord] {
        await loaded()
    }

    func latest() async -> BoostDecisionRecord? {
        await loaded().first
    }

    func clear() async {
        records = []
        await storage.remove(Self.file)
        onChange([])
    }

    private func loaded() async -> [BoostDecisionRecord] {
        if let records { return records }
        let raw = await storage.retrieveRaw(Self.file) ?? ""
        let decoder = JSONDecoder()
        let parsed = raw.split(separator: "\n").compactMap { line in
            try? decoder.decode(BoostDecisionRecord.self, from: Data(line.utf8))
        }
        let pruned = BoostDecisionHistory.pruned(parsed, now: Date())
        // an append may have landed while the file was read
        if let records { return records }
        fileCount = parsed.count
        records = pruned
        onChange(pruned)
        return pruned
    }

    private func append(_ entry: BoostDecisionRecord) async {
        let current = await loaded()
        var all = current
        all.insert(entry, at: all.firstIndex { $0.time <= entry.time } ?? all.endIndex)
        let kept = BoostDecisionHistory.pruned(all, now: Date())
        records = kept
        do {
            guard let url = await storage.urlFor(file: Self.file) else { throw CocoaError(.fileNoSuchFile) }
            let line = try encoder.encode(entry) + Data("\n".utf8)
            let manager = FileManager.default
            if manager.fileExists(atPath: url.path) {
                let handle = try FileHandle(forWritingTo: url)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: line)
            } else {
                try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try line.write(to: url, options: .atomic)
            }
        } catch {
            debug(.openAPS, "Boost history: could not write the entry: \(error)")
        }
        onChange(kept)
        fileCount += 1
        if fileCount > kept.count + Self.compactionSlack {
            await rewrite(kept)
        }
    }

    /// Entries in the file, counted from the load or the last rewrite; expired ones included.
    private var fileCount = 0

    private func rewrite(_ kept: [BoostDecisionRecord]) async {
        let lines = kept.reversed().compactMap { try? String(data: encoder.encode($0), encoding: .utf8) }
        await storage.save(lines.joined(separator: "\n") + "\n", as: Self.file)
        fileCount = kept.count
    }
}

/// The model log (`BoostModelLog`): one CSV file per local day under boost/model_log, kept 120 days. An entry is
/// appended in its own task, so no cycle waits for it; a failed write is logged and dropped. Files older than
/// 120 days are deleted on the first entry of a day. It stays on the phone; only Share sends it anywhere.
actor BoostModelLogStore {
    struct Summary: Sendable {
        var days = 0
        var entries = 0
        var bytes = 0
    }

    private let storage: FileStorage
    /// The day file last written, to prune once a day.
    private var currentFile: String?
    /// The header block each file ends with as far as this process knows.
    private var headers: [String: String] = [:]

    init(storage: FileStorage) {
        self.storage = storage
    }

    nonisolated func record(_ entry: BoostModelLog.Entry) {
        Task.detached(priority: .utility) {
            await self.append(entry)
        }
    }

    private func directory() async -> URL? {
        await storage.urlFor(file: BoostModelLog.directory)
    }

    private func dayFiles(_ dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter(BoostModelLog.isDayFile).sorted()
    }

    private func append(_ entry: BoostModelLog.Entry) async {
        guard let dir = await directory() else { return }
        let name = BoostModelLog.fileName(for: entry.record.date, timeZone: entry.timeZone)
        let url = dir.appendingPathComponent(name)
        let manager = FileManager.default
        do {
            if currentFile != name {
                currentFile = name
                for old in BoostModelLog.expired(dayFiles(dir), now: entry.record.date, timeZone: entry.timeZone) {
                    try? manager.removeItem(at: dir.appendingPathComponent(old))
                }
            }
            let (hypo, meal) = BoostModelIdentity.bundled
            let header = BoostModelLog.header(hypo: hypo, meal: meal)
            var text = ""
            if headers[name] == nil, let existing = try? String(contentsOf: url, encoding: .utf8) {
                headers[name] = BoostModelLog.lastHeader(existing) ?? ""
                // a line torn by a crash ends here, so the next entry starts on its own line
                if !existing.isEmpty, !existing.hasSuffix("\n") { text += "\n" }
            }
            if headers[name] != header {
                text += header
                headers[name] = header
            }
            text += BoostModelLog.line(
                entry, hypoCount: hypo?.featureNames.count ?? 0, mealCount: meal?.featureNames.count ?? 0
            ) + "\n"
            let data = Data(text.utf8)
            if manager.fileExists(atPath: url.path) {
                let handle = try FileHandle(forWritingTo: url)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } else {
                try manager.createDirectory(at: dir, withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
            }
        } catch {
            headers[name] = nil
            debug(.openAPS, "Boost model log: could not write the entry: \(error)")
        }
    }

    /// Days, entries and bytes on the phone.
    func summary() async -> Summary {
        guard let dir = await directory() else { return Summary() }
        var summary = Summary()
        for name in dayFiles(dir) {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(name)) else { continue }
            summary.days += 1
            summary.bytes += data.count
            summary.entries += BoostModelLog.rowCount(data)
        }
        return summary
    }

    /// Every day file in one zip in the temporary directory, for the share sheet; nil when there is none.
    func export() async throws -> URL? {
        guard let dir = await directory(), !dayFiles(dir).isEmpty else { return nil }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("boost-model-log-\(stamp).zip")
        var coordinatorError: NSError?
        var copyError: Error?
        // a directory read "for uploading" comes as a zip of it
        NSFileCoordinator().coordinate(readingItemAt: dir, options: .forUploading, error: &coordinatorError) { zip in
            do {
                try FileManager.default.copyItem(at: zip, to: target)
            } catch {
                copyError = error
            }
        }
        if let error = coordinatorError ?? copyError { throw error }
        return target
    }

    /// The cycles Boost dosed in the last `days` days (`BoostModelLog.dosingCycles`), oldest first, one file in memory at
    /// a time; nil when there is no day file. Reading stops after `maxBytes`, leaving the newest days out.
    func dosingCycles(days: Int, now: Date, maxBytes: Int = 64 << 20) async -> (
        cycles: [(ms: Double, confirmed: Bool)],
        truncated: Bool
    )? {
        guard let dir = await directory() else { return nil }
        let names = BoostModelLog.recent(dayFiles(dir), days: days, now: now, timeZone: .current)
        guard !names.isEmpty else { return nil }
        let since = (now.timeIntervalSince1970 - .days(days)) * 1000
        var cycles: [(ms: Double, confirmed: Bool)] = []
        var bytes = 0
        for name in names {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(name)) else { continue }
            bytes += data.count
            if bytes > maxBytes { return (cycles, true) }
            cycles += BoostModelLog.dosingCycles(String(decoding: data, as: UTF8.self)).filter { $0.ms >= since }
        }
        return (cycles.sorted { $0.ms < $1.ms }, false)
    }

    func clear() async {
        guard let dir = await directory() else { return }
        try? FileManager.default.removeItem(at: dir)
        headers = [:]
        currentFile = nil
        debug(.openAPS, "Boost model log: cleared")
    }
}

/// The phone's step counter (Core Motion) for Boost. Never asks for access from the loop and never guesses: no
/// access, no step counter, an error or a late answer reads "steps unavailable".
actor BoostStepSource {
    enum Status: String, Sendable {
        case authorized
        case notDetermined = "not asked"
        case denied
        case restricted
        case unavailable = "no step counter"
    }

    struct Reading: Sendable {
        let date: Date
        let input: BoostStepInput
    }

    /// Each query's time bound; they run together, so a read takes about this long at most.
    static let queryTimeout: TimeInterval = 1.5
    /// Core Motion keeps seven days.
    static let historyDays = 7

    private let pedometer = CMPedometer()
    private var daily: (dayIndex: Int, totals: [BoostDailySteps])?
    private var dailyRefreshing = false
    private(set) var lastReading: Reading?
    /// The last read that answered every window; in memory, so nil after a launch until the first.
    private(set) var lastCountsDate: Date?

    static var status: Status {
        guard CMPedometer.isStepCountingAvailable() else { return .unavailable }
        switch CMPedometer.authorizationStatus() {
        case .authorized: return .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .notDetermined
        @unknown default: return .notDetermined
        }
    }

    /// The last 5, 15, 30 and 60 minutes and today, up to now; the complete days come from a cache refreshed
    /// once a day in the background.
    func read(clock: Date, timeZone: TimeZone) async -> BoostStepInput {
        let status = Self.status
        guard status == .authorized else {
            return record(.unavailable(reason: status.rawValue))
        }
        let now = Date()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let startOfToday = calendar.startOfDay(for: now)
        async let s5 = steps(from: now.addingTimeInterval(-5 * 60), to: now, timeout: Self.queryTimeout)
        async let s15 = steps(from: now.addingTimeInterval(-15 * 60), to: now, timeout: Self.queryTimeout)
        async let s30 = steps(from: now.addingTimeInterval(-30 * 60), to: now, timeout: Self.queryTimeout)
        async let s60 = steps(from: now.addingTimeInterval(-60 * 60), to: now, timeout: Self.queryTimeout)
        async let today = steps(from: startOfToday, to: now, timeout: Self.queryTimeout)
        let windows = await [s5, s15, s30, s60]
        let todaySteps = await today

        let dayIndex = BoostEnvironment.dayIndex(clock, timeZone: timeZone)
        if daily?.dayIndex != dayIndex, !dailyRefreshing {
            dailyRefreshing = true
            Task { await refreshDaily(dayIndex: dayIndex, calendar: calendar, now: now) }
        }

        var counts: [Int] = []
        for window in windows {
            switch window {
            case let .success(value): counts.append(value)
            case let .failure(failure): return record(.unavailable(reason: failure.reason))
            }
        }
        return record(.counts(BoostStepCounts(
            steps5: counts[0], steps15: counts[1], steps30: counts[2], steps60: counts[3],
            today: try? todaySteps.get(),
            dailyTotals: daily?.totals ?? []
        )))
    }

    /// Asks for motion access (Core Motion asks on the first query); the status after the answer.
    func requestAuthorization() async -> Status {
        guard Self.status == .notDetermined else { return Self.status }
        let now = Date()
        _ = await steps(from: now.addingTimeInterval(-60), to: now, timeout: 120)
        return Self.status
    }

    private func record(_ input: BoostStepInput) -> BoostStepInput {
        let reading = Reading(date: Date(), input: input)
        lastReading = reading
        if input.isAvailable { lastCountsDate = reading.date }
        return input
    }

    /// The last seven complete days. A day that fails is left out and asked again on the next refresh.
    private func refreshDaily(dayIndex: Int, calendar: Calendar, now: Date) async {
        defer { dailyRefreshing = false }
        let startOfToday = calendar.startOfDay(for: now)
        var totals: [BoostDailySteps] = []
        await withTaskGroup(of: BoostDailySteps?.self) { group in
            for back in 1 ... Self.historyDays {
                guard let start = calendar.date(byAdding: .day, value: -back, to: startOfToday),
                      let end = calendar.date(byAdding: .day, value: 1, to: start) else { continue }
                group.addTask {
                    guard case let .success(value) = await self.steps(from: start, to: end, timeout: 10) else { return nil }
                    return BoostDailySteps(dayIndex: dayIndex - back, steps: value)
                }
            }
            for await day in group {
                if let day { totals.append(day) }
            }
        }
        let complete = totals.count == Self.historyDays
        daily = (complete ? dayIndex : -1, totals.sorted { $0.dayIndex < $1.dayIndex })
    }

    struct QueryFailure: Error {
        let reason: String
    }

    private func steps(from start: Date, to end: Date, timeout: TimeInterval) async -> Result<Int, QueryFailure> {
        await withCheckedContinuation { continuation in
            let once = BoostOneShot(continuation)
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
                once.resume(.failure(QueryFailure(reason: "timeout")))
            }
            pedometer.queryPedometerData(from: start, to: end) { data, error in
                if let data {
                    once.resume(.success(data.numberOfSteps.intValue))
                } else {
                    let code = (error as? NSError).map { "error \($0.code)" } ?? "no data"
                    once.resume(.failure(QueryFailure(reason: code)))
                }
            }
        }
    }
}

/// Resumes its continuation once: the first of the answer and the timeout.
private final class BoostOneShot<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Never>?

    init(_ continuation: CheckedContinuation<T, Never>) {
        self.continuation = continuation
    }

    func resume(_ value: T) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: value)
    }
}
