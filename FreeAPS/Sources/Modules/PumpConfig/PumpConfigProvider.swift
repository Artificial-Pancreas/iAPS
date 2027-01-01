import Combine
import LoopKit
import LoopKitUI
import RileyLinkBLEKit

extension PumpConfig {
    final class Provider: BaseProvider, PumpConfigProvider {
        @Injected() var apsManager: APSManager!

        /// From the profile the basal editor saves, not the generated `pumpProfile`, which can be missing or out of date.
        func initialBasalSchedule() -> BasalRateSchedule? {
            PumpConfig.initialBasalSchedule(
                from: storage.retrieve(OpenAPS.Settings.basalProfile, as: [BasalProfileEntry].self),
                concentration: CoreDataStorage().insulinConcentration().concentration
            )
        }

        func pumpSettings() -> PumpSettings {
            storage.retrieve(OpenAPS.Settings.settings, as: PumpSettings.self)
                ?? PumpSettings(from: OpenAPS.defaults(for: OpenAPS.Settings.settings))
                ?? PumpSettings(insulinActionCurve: 6, maxBolus: 10, maxBasal: 4)
        }

        var alertNotAck: AnyPublisher<Bool, Never> {
            deviceManager.alertHistoryStorage.alertNotAck.eraseToAnyPublisher()
        }

        func initialAlertNotAck() -> Bool {
            deviceManager.alertHistoryStorage.hasUnacknowledgedAlerts()
        }
    }
}
