import Combine
import SwiftUI

extension BasalProfileEditor {
    final class StateModel: BaseStateModel<Provider> {
        @Published var syncInProgress = false
        @Published var items: [Item] = []
        @Published var total: Decimal = 0.0
        @Published var saved = false
        /// Why the last save failed; stays until the next one
        @Published private(set) var saveError: String?
        @Published var allowDilution = false

        let timeValues = stride(from: 0.0, to: 1.days.timeInterval, by: 30.minutes.timeInterval).map { $0 }

        private(set) var rateValues: [Decimal] = []

        var canAdd: Bool {
            guard let lastItem = items.last else { return true }
            return lastItem.timeIndex < timeValues.count - 1
        }

        override func subscribe() {
            rateValues = BasalProfileEditor.rateValues(
                supportedBasalRates: provider.supportedBasalRates,
                concentration: provider.concentration
            )
            items = provider.profile.map { value in
                let timeIndex = timeValues.firstIndex(of: Double(value.minutes * 60)) ?? 0
                let rateIndex = BasalProfileEditor.rateIndex(for: value.rate, in: rateValues)
                return Item(rateIndex: rateIndex, timeIndex: timeIndex)
            }
            calcTotal()
            allowDilution = settingsManager.settings.allowDilution
        }

        /// The insulin concentration is being changed: the profile stays the same in real units, moved to the nearest
        /// rates the pump can deliver with the new concentration.
        func updateRates(concentration: Double) {
            let profile = currentProfile()
            rateValues = BasalProfileEditor.rateValues(
                supportedBasalRates: provider.supportedBasalRates,
                concentration: concentration
            )
            for (item, entry) in zip(items, profile) {
                item.rateIndex = BasalProfileEditor.rateIndex(for: entry.rate, in: rateValues)
            }
            calcTotal()
        }

        private func currentProfile() -> [BasalProfileEntry] {
            items.map { item -> BasalProfileEntry in
                let fotmatter = DateFormatter()
                fotmatter.timeZone = TimeZone(secondsFromGMT: 0)
                fotmatter.dateFormat = "HH:mm:ss"
                let date = Date(timeIntervalSince1970: self.timeValues[item.timeIndex])
                let minutes = Int(date.timeIntervalSince1970 / 60)
                let rate = self.rateValues[item.rateIndex]
                return BasalProfileEntry(start: fotmatter.string(from: date), minutes: minutes, rate: rate)
            }
        }

        func calcTotal() {
            saved = false // the changes are not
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
            save(with: provider.saveProfile)
        }

        func save(with sync: ([BasalProfileEntry]) -> AnyPublisher<Void, Error>) {
            saved = false
            saveError = nil
            syncInProgress = true
            let profile = currentProfile()
            sync(profile)
                .receive(on: DispatchQueue.main)
                .sink { completion in
                    self.syncInProgress = false
                    if case let .failure(error) = completion {
                        debug(.service, "Basals couldn't be saved to pump: \(error)")
                        self.saveError = error.localizedDescription
                    }
                } receiveValue: {
                    // edited while saving: what's on the screen is not what was saved
                    self.saved = self.currentProfile() == profile
                }
                .store(in: &lifetime)
        }

        func validate() {
            DispatchQueue.main.async {
                let uniq = Array(Set(self.items))
                let sorted = uniq.sorted { $0.timeIndex < $1.timeIndex }
                sorted.first?.timeIndex = 0
                self.items = sorted
            }
        }
    }
}
