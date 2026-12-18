import Combine
import LoopKit
import SwiftUI

extension AutotuneConfig {
    final class StateModel: BaseStateModel<Provider> {
        @Injected() var deviceManager: DeviceDataManager!
        @Injected() var apsManager: APSManager!
        @Injected() private var storage: FileStorage!
        @Injected() private var basalProfileStorage: BasalProfileStorage!
        @Injected() private var autotuneStorage: AutotuneStorage!

        private let coreDataStorage = CoreDataStorage()

        @Published var useAutotune = false
        @Published var onlyAutotuneBasals = false
        @Published var autotune: Profile?
        private(set) var units: GlucoseUnits = .mmolL
        @Published var publishedDate = Date()
        @Published var increment: Double = 0.1
        @Published var running: Bool = false
        @Published private(set) var replacing = false
        @Published private(set) var replaced = false
        /// Why the basals couldn't be replaced; stays until the next try
        @Published private(set) var replaceError: String?
        @Published private(set) var replaceErrorTitle = ""

        @Persisted(key: "lastAutotuneDate") private var lastAutotuneDate = Date() {
            didSet {
                DispatchQueue.main.async {
                    self.publishedDate = self.lastAutotuneDate
                }
            }
        }

        @Published var currentProfile: [BasalProfileEntry] = []
        @Published var currentTotal: Decimal = 0.0

        override func subscribe() async {
            let settings = await settingsManager.settings
            let preferences = await settingsManager.preferences
            autotune = appCoordinator.autotune.value
            units = settings.units
            useAutotune = settings.useAutotune
            publishedDate = lastAutotuneDate
            increment = Double(preferences.bolusIncrement)
            subscribeSetting(\.onlyAutotuneBasals, on: $onlyAutotuneBasals) { self.onlyAutotuneBasals = $0 }

            currentProfile = appCoordinator.basalProfile.value
            calcTotal()

            $useAutotune
                .removeDuplicates()
                .sink { [weak self] use in
                    self?.setUseAutotune(use)
                }
                .store(in: lifetime)
        }

        private func setUseAutotune(_ use: Bool) {
            Task {
                await self.settingsManager.updateSettings { settings in
                    var updated = settings
                    updated.useAutotune = use
                    return updated
                }
                _ = try? await self.apsManager.makeProfiles()
            }
        }

        func calcTotal() {
            var profileWith24hours = currentProfile.map(\.minutes)
            profileWith24hours.append(24 * 60)
            let pr2 = zip(currentProfile, profileWith24hours.dropFirst())
            currentTotal = pr2.reduce(0) { $0 + (Decimal($1.1 - $1.0.minutes) / 60) * $1.0.rate }
        }

        func run() {
            running.toggle()
            Task {
                self.autotune = await runAutotune()

                if var tuned = self.autotune
                {
                    tuned.basalProfile = await roundedBasals(tuned.basalProfile)
                    self.autotune = tuned
                }
                replaced = false
                replaceError = nil

                _ = try? await self.apsManager.makeProfiles()

                self.lastAutotuneDate = Date()
                self.running.toggle()
            }
        }

        func delete() {
            Task {
                await deleteAutotune()
                autotune = nil
                _ = try? await apsManager.makeProfiles()
            }
        }

        private func readConcentration() async -> Double {
            await coreDataStorage.insulinConcentration().concentration
        }

        /// With a pump: the nearest rates it can deliver at the current insulin concentration (what a save would
        /// send). Without one: the increment setting.
        private func roundedBasals(_ basals: [BasalProfileEntry]) async -> [BasalProfileEntry] {
            if let supportedBasalRates = appCoordinator.pumpStatus.value?.supportedBasalRates, supportedBasalRates.isNotEmpty {
                return basals.roundedForPump(
                    supportedBasalRates: supportedBasalRates,
                    concentration: await readConcentration()
                )
            }
            return basals.map {
                BasalProfileEntry(
                    start: $0.start,
                    minutes: $0.minutes,
                    rate: $0.rate.roundBolusIncrements(increment: increment)
                )
            }
        }

        func replace() {
            guard let autotunedBasals = autotune, !replacing else { return }
            replacing = true
            replaced = false
            replaceError = nil
            Task {
                let basals = await roundedBasals(autotunedBasals.basalProfile)
                    .map { BasalProfileEntry(start: String($0.start.prefix(5)), minutes: $0.minutes, rate: $0.rate) }
                let concentration = await readConcentration()
                do {
                    try basals.checkSchedule()
                    if let adjustedBasals = try await deviceManager.syncBasalRateSchedule(
                        items: basals,
                        concentration: concentration
                    ) {
                        await self.basalProfileStorage.updateBasalProfile(adjustedBasals)
                    } else {
                        // no pump configured
                        await self.basalProfileStorage.updateBasalProfile(basals)
                    }
                    currentProfile = appCoordinator.basalProfile.value
                    calcTotal()
                    replaced = true
                    debug(.service, "Basals have been replaced with Autotuned Basals by user.")
                } catch {
                    replaceErrorTitle = error is BasalScheduleError
                        ? NSLocalizedString("Not saved", comment: "Basal profile save error title")
                        : NSLocalizedString(
                            "Couldn't save to pump. Try again when pump isn't busy bolusing.",
                            comment: "Basal profile save error title"
                        )
                    replaceError = error.localizedDescription
                    debug(.service, "Basals couldn't be saved to pump: \(error)")
                }
                replacing = false
            }
        }

        private func deleteAutotune() async {
            await autotuneStorage.updateAutotune(nil)
        }

        private func runAutotune() async -> Profile? {
            await apsManager.autotune()
        }
    }
}
