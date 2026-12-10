import LoopKit
import OrefCore
import SwiftUI

extension BasalProfileEditor {
    final class StateModel: BaseStateModel<Provider>, UIBindingOwner {
        @Injected() private var storage: FileStorage!
        @Injected() private var deviceManager: DeviceDataManager!
        @Injected() private var basalProfileStorage: BasalProfileStorage!

        private let coreDataStorage = CoreDataStorage()
        let uiBindings = UIBindings()

        @Published var syncInProgress = false
        @Published var items: [Item] = []
        @Published var total: Decimal = 0.0
        @Published var saved = false
        @Published var allowDilution = false
        /// The stored schedule has a rate a schedule may not have; what is shown instead is not saved yet.
        @Published private(set) var storedRateReplaced = false

        let timeValues = stride(from: 0.0, to: TimeInterval.hours(24), by: TimeInterval.minutes(30)).map { $0 }

        private(set) var rateValues: [Decimal] = []

        var canAdd: Bool {
            guard let lastItem = items.last else { return true }
            return lastItem.timeIndex < timeValues.count - 1
        }

        private static let profileFormatter = {
            let formatter = DateFormatter()
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "HH:mm:ss"
            return formatter
        }()

        override func subscribe() async {
            updateSupportedBasalRates(appCoordinator.pumpStatus.value)
            validate()
            calcTotal()
            allowDilution = appCoordinator.settings.value.allowDilution
            observeUI(appCoordinator.pumpStatus) { me, pumpStatus in
                me.updateSupportedBasalRates(pumpStatus)
            }
        }

        private func currentProfile() -> [BasalProfileEntry] {
            items.map { item in
                let date = Date(timeIntervalSince1970: timeValues[item.timeIndex])
                return BasalProfileEntry(
                    start: Self.profileFormatter.string(from: date),
                    minutes: Int(date.timeIntervalSince1970 / 60),
                    rate: rateValues[item.rateIndex]
                )
            }
        }

        func calcTotal() {
            let profile = currentProfile()
            var profileWith24hours = profile.map(\.minutes)
            profileWith24hours.append(24 * 60)
            let pr2 = zip(profile, profileWith24hours.dropFirst())
            total = pr2.reduce(0) { $0 + (Decimal($1.1 - $1.0.minutes) / 60) * $1.0.rate }
        }

        func add() {
            var time = 0
            var rate = 0
            if let last = items.last {
                time = last.timeIndex + 1
                rate = last.rateIndex
            }

            let newItem = Item(rateIndex: rate, timeIndex: time)

            items.append(newItem)
            calcTotal()
        }

        func save() {
            guard beginSync() else { return }
            Task {
                await syncProfile()
            }
        }

        /// Saves the new concentration, then syncs the basal schedule with it.
        func saveConcentration(_ concentration: Double) {
            guard beginSync() else { return }
            Task {
                await coreDataStorage.saveConcentration(
                    concentration,
                    increment: appCoordinator.preferences.value.bolusIncrement
                )
                await syncProfile()
            }
        }

        /// Before the Task: the buttons are disabled (no second tap) and the footer is neutral right away
        private func beginSync() -> Bool {
            guard !syncInProgress else { return false }
            saved = false
            syncInProgress = true
            return true
        }

        private func syncProfile() async {
            let profile = currentProfile()
            guard !ProfileLookup.hasBasalRateBelowMinimum(profile) else {
                syncInProgress = false
                return
            }

            do {
                try await saveProfile(profile)
                items.forEach { $0.rateReplaced = false }
                storedRateReplaced = false
            } catch {
                // TODO: show the error in the UI?
                debug(.default, "failed to save profile: \(error.localizedDescription)")
            }
            syncInProgress = false
            saved = true
        }

        func validate() {
            let uniq = Array(Set(items))
            let sorted = uniq.sorted { $0.timeIndex < $1.timeIndex }
            sorted.first?.timeIndex = 0
            items = sorted
        }

        private func updateSupportedBasalRates(_ pumpStatus: PumpDisplayStatus?) {
            let newRateValues = Rates.offered(
                from: pumpStatus?.supportedBasalRates.map { Decimal($0) } ??
                    stride(from: 5.0, to: 1001.0, by: 5.0).map { Decimal($0) / 100 }
            )
            if newRateValues != rateValues {
                rateValues = newRateValues
                items = appCoordinator.basalProfile.value.map { value in
                    let timeIndex = timeValues.firstIndex(of: Double(value.minutes * 60)) ?? 0
                    let rate = Rates.position(of: value.rate, in: rateValues)
                    return Item(rateIndex: rate.index, timeIndex: timeIndex, rateReplaced: rate.replaced)
                }
                storedRateReplaced = items.contains(where: \.rateReplaced)
            }
        }

        private func readConcentration() async -> Double {
            await coreDataStorage.insulinConcentration().concentration
        }

        private func saveProfile(_ profile: [BasalProfileEntry]) async throws {
            let concentration = await readConcentration()

            if let adjustedProfile = try await deviceManager.syncBasalRateSchedule(items: profile, concentration: concentration) {
                await basalProfileStorage.updateBasalProfile(adjustedProfile)
            } else {
                // no pump configured
                await basalProfileStorage.updateBasalProfile(profile)
            }
        }
    }
}
