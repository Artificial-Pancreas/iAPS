import LoopKit
import LoopKitUI
import SwiftDate
import SwiftUI

extension PumpConfig {
    final class StateModel: BaseStateModel<Provider> {
        @Injected() var deviceManager: DeviceDataManager!

        @Published var pumpSetupPresented: Bool = false
        @Published private(set) var pumpIdentifierToSetUp: String? = nil
        @Published private(set) var pumpManagerStatus: PumpManagerStatus? = nil

        /// nil: there is no valid saved basal profile, a new pump can't be set up
        @Published private(set) var initialSettings: PumpInitialSettings? = nil
        @Published var alertNotAck: Bool = false

        override func subscribe() {
            alertNotAck = provider.initialAlertNotAck()
            provider.alertNotAck
                .receive(on: DispatchQueue.main)
                .assign(to: \.alertNotAck, on: self)
                .store(in: &lifetime)

            deviceManager.pumpManagerStatus
                .receive(on: DispatchQueue.main)
                .assign(to: \.pumpManagerStatus, on: self)
                .store(in: &lifetime)

            loadInitialSettings()
        }

        func loadInitialSettings() {
            guard let basalSchedule = provider.initialBasalSchedule() else {
                initialSettings = nil
                return
            }

            let pumpSettings = provider.pumpSettings()

            initialSettings = PumpInitialSettings(
                maxBolusUnits: Double(pumpSettings.maxBolus),
                maxBasalRateUnitsPerHour: Double(pumpSettings.maxBasal),
                basalSchedule: basalSchedule
            )
        }

        /// Sets up a new pump with the settings as they are now, not as they were when the screen opened.
        func addPump(_ identifier: String) {
            loadInitialSettings()
            guard initialSettings != nil else {
                debug(.deviceManager, "Pump setup blocked: no valid saved basal profile")
                return
            }
            setupPump(identifier)
        }

        func setupPump(_ identifier: String?) {
            pumpIdentifierToSetUp = identifier
            pumpSetupPresented = identifier != nil
        }

        func removePump() {
            deviceManager.removePump()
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
            setupPump(nil)
        }
    }
}
