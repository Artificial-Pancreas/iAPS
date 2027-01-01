import Combine
import LoopKit
import SwiftUI

extension AutotuneConfig {
    final class StateModel: BaseStateModel<Provider> {
        @Injected() var deviceManager: DeviceDataManager!
        @Injected() var apsManager: APSManager!
        @Injected() private var storage: FileStorage!
        @Published var useAutotune = false
        @Published var onlyAutotuneBasals = false
        @Published var autotune: Autotune?
        private(set) var units: GlucoseUnits = .mmolL
        @Published var publishedDate = Date()
        @Published var increment: Double = 0.1
        @Published var running: Bool = false

        @Persisted(key: "lastAutotuneDate") private var lastAutotuneDate = Date() {
            didSet {
                DispatchQueue.main.async {
                    self.publishedDate = self.lastAutotuneDate
                }
            }
        }

        @Published var currentProfile: [BasalProfileEntry] = []
        @Published var currentTotal: Decimal = 0.0

        override func subscribe() {
            autotune = provider.autotune
            units = settingsManager.settings.units
            useAutotune = settingsManager.settings.useAutotune
            publishedDate = lastAutotuneDate
            increment = Double(settingsManager.preferences.bolusIncrement)
            subscribeSetting(\.onlyAutotuneBasals, on: $onlyAutotuneBasals) { onlyAutotuneBasals = $0 }

            currentProfile = provider.profile
            calcTotal()

            $useAutotune
                .removeDuplicates()
                .flatMap { [weak self] use -> AnyPublisher<Bool, Never> in
                    guard let self = self else {
                        return Just(false).eraseToAnyPublisher()
                    }
                    self.settingsManager.settings.useAutotune = use
                    return self.apsManager.makeProfiles()
                }
                .cancellable()
                .store(in: &lifetime)
        }

        func calcTotal() {
            var profileWith24hours = currentProfile.map(\.minutes)
            profileWith24hours.append(24 * 60)
            let pr2 = zip(currentProfile, profileWith24hours.dropFirst())
            currentTotal = pr2.reduce(0) { $0 + (Decimal($1.1 - $1.0.minutes) / 60) * $1.0.rate }
        }

        @MainActor func run() {
            running.toggle()
            provider.runAutotune()
                .receive(on: DispatchQueue.main)
                .flatMap { [weak self] result -> AnyPublisher<Bool, Never> in
                    guard let self = self else {
                        return Just(false).eraseToAnyPublisher()
                    }
                    self.autotune = result

                    // Round
                    if var tuned = self.autotune {
                        tuned.basalProfile = self.roundedBasals(tuned.basalProfile)
                        self.autotune = tuned
                    }

                    return self.apsManager.makeProfiles()
                }
                .sink { [weak self] _ in
                    DispatchQueue.main.async {
                        self?.lastAutotuneDate = Date()
                        self?.running.toggle()
                    }
                }.store(in: &lifetime)
        }

        /// With a pump: the nearest rates it can deliver at the current insulin concentration.
        /// Without one: the increment setting, as before.
        private func roundedBasals(_ basals: [BasalProfileEntry]) -> [BasalProfileEntry] {
            let concentration = CoreDataStorage().insulinConcentration().concentration
            if let pump = deviceManager.pumpManager, pump.supportedBasalRates.isNotEmpty, concentration > 0 {
                return basals.roundedForPump(supportedBasalRates: pump.supportedBasalRates, concentration: concentration)
            }
            return basals.map {
                BasalProfileEntry(
                    start: $0.start,
                    minutes: $0.minutes,
                    rate: $0.rate.roundBolusIncrements(increment: increment)
                )
            }
        }

        func delete() {
            provider.deleteAutotune()
            autotune = nil
            apsManager.makeProfiles()
                .cancellable()
                .store(in: &lifetime)
        }

        func replace() {
            if let autotunedBasals = autotune {
                let basals = roundedBasals(autotunedBasals.basalProfile)
                    .map { BasalProfileEntry(start: String($0.start.prefix(5)), minutes: $0.minutes, rate: $0.rate) }
                guard let pump = deviceManager.pumpManager else {
                    storage.save(basals, as: OpenAPS.Settings.basalProfile)
                    debug(.service, "Basals have been replaced with Autotuned Basals by user.")
                    return
                }
                // The pump delivers volume, so rates are scaled by the insulin concentration, as in the basal editor.
                let concentration = CoreDataStorage().insulinConcentration().concentration
                guard concentration > 0 else {
                    debug(.service, "Basals couldn't be saved to pump: invalid insulin concentration")
                    return
                }
                let syncValues = basals.map {
                    RepeatingScheduleValue(startTime: TimeInterval($0.minutes * 60), value: Double($0.rate) / concentration)
                }
                pump.syncBasalRateSchedule(items: syncValues) { result in
                    switch result {
                    case .success:
                        self.storage.save(basals, as: OpenAPS.Settings.basalProfile)
                        debug(.service, "Basals saved to pump!")
                    case .failure:
                        debug(.service, "Basals couldn't be saved to pump")
                    }
                }
            }
        }
    }
}
