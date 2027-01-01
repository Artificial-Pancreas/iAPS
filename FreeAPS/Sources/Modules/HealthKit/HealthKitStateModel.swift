import Combine
import SwiftUI

extension AppleHealthKit {
    final class StateModel: BaseStateModel<Provider> {
        @Injected() var healthKitManager: HealthKitManager!

        @Published var useAppleHealth = false
        @Published var logHealthSleepWorkouts = false
        @Published var needShowInformationTextForSetPermissions = false

        override func subscribe() {
            useAppleHealth = settingsManager.settings.useAppleHealth

            needShowInformationTextForSetPermissions = healthKitManager.areAllowAllPermissions

            subscribeSetting(\.useAppleHealth, on: $useAppleHealth) {
                useAppleHealth = $0
            } didSet: { [weak self] value in
                guard let self = self else { return }

                guard value else {
                    self.needShowInformationTextForSetPermissions = false
                    return
                }

                self.healthKitManager.requestPermission { ok, error in
                    self.needShowInformationTextForSetPermissions = !self.healthKitManager.checkAvailabilitySaveBG()

                    guard ok, error == nil else {
                        warning(.service, "Permission not granted for HealthKitManager", error: error)
                        return
                    }

                    debug(.service, "Permission  granted HealthKitManager")
                }
            }

            subscribeSetting(\.logHealthSleepWorkouts, on: $logHealthSleepWorkouts) {
                logHealthSleepWorkouts = $0
            } didSet: { [weak self] value in
                guard let self = self, value else { return }

                // Read access only. iOS does not tell an app whether it was granted.
                self.healthKitManager.requestSleepAndWorkoutReadPermission { ok, error in
                    guard ok, error == nil else {
                        warning(.service, "Sleep and workout read permission request failed", error: error)
                        return
                    }
                    debug(.service, "Sleep and workout read permission requested")
                }
            }
        }
    }
}
