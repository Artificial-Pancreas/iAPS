import LoopKit
import LoopKitUI
import SwiftUI

extension PumpConfig {
    final class StateModel: BaseStateModel<Provider>, UIBindingOwner {
        @Injected() var deviceManager: DeviceDataManager!
        @Injected() private var basalProfileStorage: BasalProfileStorage!

        private let coreDataStorage = CoreDataStorage()
        let uiBindings = UIBindings()

        @Published var pumpSetupPresented: Bool = false
        @Published var pumpSettingsPresented: Bool = false
        @Published private(set) var pumpIdentifierToSetUp: String? = nil

        /// What a new pump is set up with. nil: there is no valid saved basal profile, and no pump can be added.
        @Published private(set) var initialSettings: PumpInitialSettings? = nil
        /// Why the pump that was tapped can't be set up with the saved profile
        @Published private(set) var setupError: String?
        /// False until the saved profile has been read: nothing is offered or warned about before that
        @Published private(set) var loaded = false
        /// The pump can't deliver some of the saved rates as they are: the profile has to be saved again
        @Published private(set) var profileNeedsSaving = false

        override func subscribe() async {
            await refresh()
            observeUI(appCoordinator.basalProfile, dropInitial: true) { me, _ in await me.refresh() }
            observeUI(appCoordinator.pumpStatus, map: { $0?.supportedBasalRates }, dropInitial: true) { me, _ in
                await me.refresh()
            }
        }

        /// Reads what setup depends on. Also on appear: the basal editor is opened from this screen.
        func refresh() async {
            if !pumpSetupPresented {
                // not under an open setup: it was given its settings at the tap
                setupError = nil
                initialSettings = try? await loadInitialSettings(forPumpIdentifier: nil)
            }
            let concentration = await readConcentration()
            if let supportedBasalRates = appCoordinator.pumpStatus.value?.supportedBasalRates {
                profileNeedsSaving = !appCoordinator.basalProfile.value
                    .isDeliverable(supportedBasalRates: supportedBasalRates, concentration: concentration)
            } else {
                profileNeedsSaving = false
            }
            loaded = true
        }

        /// With an identifier: for that kind of pump, the rates moved to the nearest ones it can be given
        private func loadInitialSettings(forPumpIdentifier identifier: String?) async throws -> PumpInitialSettings? {
            let concentration = await readConcentration()
            let limits = identifier.flatMap { deviceManager.onboardingBasalLimits(forPumpIdentifier: $0) }
            guard let basalSchedule = try PumpConfig.initialBasalSchedule(
                from: await basalProfileStorage.savedBasalProfile,
                concentration: concentration,
                supportedBasalRates: limits?.supportedBasalRates ?? [],
                maximumEntryCount: limits?.maximumEntryCount
            ) else { return nil }

            let pumpSettings = await settingsManager.pumpSettings
            return PumpInitialSettings(
                maxBolusUnits: Double(pumpSettings.maxBolus),
                maxBasalRateUnitsPerHour: Double(pumpSettings.maxBasal),
                basalSchedule: basalSchedule
            )
        }

        private func readConcentration() async -> Double {
            await coreDataStorage.insulinConcentration().concentration
        }

        func showCurrentPumpSettings() {
            pumpIdentifierToSetUp = nil
            pumpSettingsPresented = true
            pumpSetupPresented = false
        }

        func setupNewPump(_ identifier: String) {
            Task {
                // read again at the tap: the pump is given what is saved now
                setupError = nil
                do {
                    initialSettings = try await loadInitialSettings(forPumpIdentifier: identifier)
                } catch {
                    initialSettings = try? await loadInitialSettings(forPumpIdentifier: nil)
                    setupError = error.localizedDescription
                }
                guard initialSettings != nil, setupError == nil else {
                    debug(.deviceManager, "Pump setup refused: \(setupError ?? "no valid saved basal profile")")
                    return
                }
                pumpIdentifierToSetUp = identifier
                pumpSettingsPresented = false
                pumpSetupPresented = true
            }
        }

        func removePump() {
            Task {
                await deviceManager.removePump()
            }
        }

        /// Acknowledges every outstanding alert.
        func ack() {
            Task { [deviceManager] in await deviceManager?.acknowledgeAllDeviceAlerts() }
        }
    }
}

extension PumpConfig.StateModel: CompletionDelegate {
    func completionNotifyingDidComplete(_: CompletionNotifying) {
        Task { @MainActor in
            pumpSetupPresented = false
            pumpSettingsPresented = false
            pumpIdentifierToSetUp = nil
            await refresh()
        }
    }
}
