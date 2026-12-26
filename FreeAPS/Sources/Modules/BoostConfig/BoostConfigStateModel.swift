import BoostIAPS
import SwiftUI

extension BoostConfig {
    final class StateModel: BaseStateModel<Provider> {
        @Injected() var boostSettingsStore: BoostSettingsStore!
        @Injected() var boostRunner: BoostRunner!
        @Injected() var boostAutoConfig: BoostAutoConfigService!

        /// Boost's settings as shown; every change is clamped here and saved whole.
        @Published var values = BoostSettings()
        /// The Auto ISF setting: Boost cannot be enabled while it is on.
        @Published var autoISF = false
        @Published var units: GlucoseUnits = .mgdL
        /// iAPS's max IOB, for Boost max IOB's effective value.
        @Published var maxIOB: Decimal = 0
        /// iAPS's enable-SMB preferences as Boost reads them.
        @Published var smbPreferences = BoostSmbPreferences.used
        @Published var lastDecision: BoostDecisionRecord?
        /// The step counter's access, and the last reading (a loop cycle's, or Read now).
        @Published var stepStatus = BoostStepSource.status
        @Published var stepReading = "No reading yet"
        @Published var readingSteps = false
        @Published var clearing = false
        /// The model log on the phone, its export for the share sheet and why an export failed.
        @Published var modelLog = BoostModelLogStore.Summary()
        @Published var modelLogExport: URL?
        @Published var modelLogError: String?
        @Published var exportingModelLog = false

        /// Derive from history: the window, days
        @Published var deriveWindowDays = 14
        @Published var deriving = false
        @Published var applying = false
        @Published var proposal: BoostAutoConfigProposal?
        @Published var deriveNote: String?
        @Published var lastDerived: Date?
        /// The scheduled derivation: its pending proposal, its changes and the last run.
        @Published var autoConfig = BoostAutoConfigState()
        @Published var autoConfigNote: String?
        /// The 14-day low gate as the runner last computed it.
        @Published var lowGate: BoostLowExposureGate?
        @Published var learnedMealTimes: [BoostPreMeal.LearnedTime] = []
        @Published var learnedMealSessions = 0

        private static let lastDerivedKey = "boost.autoConfig.lastDerived"

        private static let dateFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.dateStyle = .none
            formatter.timeStyle = .short
            return formatter
        }()

        override func subscribe() async {
            values = await boostSettingsStore.settings()
            autoISF = appCoordinator.settings.value.autoisf
            units = appCoordinator.settings.value.units
            maxIOB = appCoordinator.preferences.value.maxIOB
            smbPreferences = BoostSmbPreferences(appCoordinator.preferences.value)
            lastDerived = UserDefaults.standard.object(forKey: Self.lastDerivedKey) as? Date
            await refreshLastDecision()
            await refreshSteps()
            await refreshAutoConfig()
        }

        /// Runs a due scheduled derivation, then shows its state.
        func refreshAutoConfig() async {
            await boostAutoConfig.runIfDue()
            autoConfig = await boostAutoConfig.current()
            values = await boostSettingsStore.settings()
        }

        func applyPending() {
            guard !applying, let pending = autoConfig.pending else { return }
            applying = true
            let service = boostAutoConfig!
            Task {
                if let result = await service.applyPending() {
                    values = result.settings
                    let count = pending.proposal.items.filter(\.isChange).count
                    autoConfigNote = result.applied
                        ? "Applied \(count) setting\(count == 1 ? "" : "s")."
                        : "Boost's settings changed since the proposal; nothing was applied."
                }
                autoConfig = await service.current()
                applying = false
            }
        }

        func dismissPending() {
            let service = boostAutoConfig!
            Task {
                await service.dismissPending()
                autoConfig = await service.current()
                autoConfigNote = nil
            }
        }

        func revert(_ change: BoostAutoConfigChange) {
            let service = boostAutoConfig!
            Task {
                if let saved = await service.revert(change.id) {
                    values = saved
                    autoConfigNote = "Reverted \(change.setting.title)."
                } else {
                    autoConfigNote = "\(change.setting.title) has changed since; nothing was reverted."
                }
                autoConfig = await service.current()
            }
        }

        /// Turning it on asks for motion access; the loop never asks.
        func setUseSteps(_ on: Bool) {
            set(\.useSteps, on)
            guard on else { return }
            let source = boostRunner.stepSource
            Task {
                stepStatus = await source.requestAuthorization()
            }
        }

        func readStepsNow() {
            guard !readingSteps else { return }
            readingSteps = true
            let source = boostRunner.stepSource
            Task {
                _ = await source.read(clock: Date(), timeZone: .current)
                await refreshSteps()
                readingSteps = false
            }
        }

        func refreshSteps() async {
            stepStatus = BoostStepSource.status
            guard let reading = await boostRunner.stepSource.lastReading else { return }
            let time = Self.dateFormatter.string(from: reading.date)
            switch reading.input {
            case let .counts(c):
                stepReading = "\(time): \(c.steps5) / \(c.steps15) / \(c.steps30) / \(c.steps60) in 5 / 15 / 30 / 60 min, "
                    + "today \(c.today.map(String.init) ?? "-"), \(c.dailyTotals.count) past days"
            case let .unavailable(reason):
                stepReading = "\(time): unavailable (\(reason))"
            }
        }

        func set<Value>(_ keyPath: WritableKeyPath<BoostSettings, Value>, _ value: Value) {
            var changed = values
            changed[keyPath: keyPath] = value
            save(changed)
        }

        func resetToDefaults() {
            save(values.resetToDefaults())
        }

        private func save(_ settings: BoostSettings) {
            let clamped = settings.clamped()
            values = clamped
            if let proposal, !proposal.isCurrent(for: clamped) {
                self.proposal = nil
                deriveNote = "A derived setting was edited; derive again."
            }
            Task {
                await boostSettingsStore.update { $0 = clamped }
            }
        }

        /// Reads the history off the main actor and shows what it proposes; writes nothing.
        func derive() {
            guard !deriving else { return }
            deriving = true
            proposal = nil
            deriveNote = nil
            let window = deriveWindowDays
            let maxBolusU = NSDecimalNumber(decimal: appCoordinator.pumpSettings.value.maxBolus).doubleValue
            let maxIOBU = NSDecimalNumber(decimal: maxIOB).doubleValue
            let reader = provider.history
            let store = boostSettingsStore!
            Task {
                let current = await store.settings()
                do {
                    let derived = try await reader.proposal(
                        windowDays: window, maxBolusU: maxBolusU, maxIOBU: maxIOBU, current: current
                    )
                    proposal = derived
                    let now = Date()
                    lastDerived = now
                    UserDefaults.standard.set(now, forKey: Self.lastDerivedKey)
                } catch {
                    deriveNote = "Could not read the history: \(error.localizedDescription)"
                }
                deriving = false
            }
        }

        /// Writes the proposal's changes, unless a derived setting changed since it was derived.
        func applyProposal() {
            guard let proposal, proposal.hasChanges, !applying else { return }
            applying = true
            let service = boostAutoConfig!
            Task {
                let (saved, applied) = await service.apply(proposal)
                let changes = proposal.items.filter(\.isChange)
                values = saved
                self.proposal = nil
                deriveNote = applied
                    ? "Applied \(changes.count) setting\(changes.count == 1 ? "" : "s")."
                    : "Boost's settings changed since the derivation; nothing was applied. Derive again."
                applying = false
            }
        }

        /// The derived settings Reset auto-config values would change.
        var resetChanges: [BoostAutoConfigReset.Row] {
            BoostAutoConfigReset.rows(values).filter(\.isChange)
        }

        func resetAutoConfigValues() {
            guard !applying else { return }
            let count = resetChanges.count
            applying = true
            let service = boostAutoConfig!
            Task {
                if let saved = await service.resetValues() {
                    values = saved
                    if let proposal, !proposal.isCurrent(for: saved) {
                        self.proposal = nil
                    }
                    deriveNote = "Reset \(count) setting\(count == 1 ? "" : "s") to the default."
                } else {
                    deriveNote = "A scheduled derivation is running; nothing was reset. Try again."
                }
                autoConfig = await service.current()
                applying = false
            }
        }

        func refreshLastDecision() async {
            guard let last = await boostRunner.history.latest() else { return }
            lastDecision = last
        }

        func clearState() {
            clearing = true
            Task {
                await boostRunner.clearState()
                clearing = false
            }
        }

        /// Computes the gate now when it is stale (off the main actor, in the runner).
        func refreshLowGate() async {
            lowGate = await boostRunner.lowExposureGate()
        }

        func refreshLearnedMealTimes() async {
            let learned = await boostRunner.learnedMealTimes(settings: values)
            learnedMealTimes = learned.times
            learnedMealSessions = learned.sessions
        }

        func refreshModelLog() async {
            modelLog = await boostRunner.modelLog.summary()
        }

        func exportModelLog() {
            exportingModelLog = true
            Task {
                do {
                    modelLogExport = try await boostRunner.modelLog.export()
                } catch {
                    modelLogError = error.localizedDescription
                }
                exportingModelLog = false
            }
        }

        /// Deletes the zip once the share sheet closes.
        func removeModelLogExport() {
            if let modelLogExport {
                try? FileManager.default.removeItem(at: modelLogExport)
            }
            modelLogExport = nil
        }

        func clearModelLog() {
            Task {
                await boostRunner.modelLog.clear()
                await refreshModelLog()
            }
        }
    }
}
