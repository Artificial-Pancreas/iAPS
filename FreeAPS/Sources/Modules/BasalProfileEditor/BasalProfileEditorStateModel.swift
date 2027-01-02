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
        /// Why the last save failed; stays until the next one
        @Published private(set) var saveError: String?
        @Published private(set) var saveErrorTitle = ""
        /// The last concentration change moved some rates to the nearest ones the pump can deliver with it
        @Published private(set) var ratesMoved = false
        /// Some saved rates are not ones the pump can deliver: the nearest are shown, and are not saved yet
        @Published private(set) var ratesAdjusted = false
        @Published var allowDilution = false
        /// The stored schedule has a rate a schedule may not have; what is shown instead is not saved yet.
        @Published private(set) var storedRateReplaced = false

        let timeValues = stride(from: 0.0, to: TimeInterval.hours(24), by: TimeInterval.minutes(30)).map { $0 }

        private(set) var rateValues: [Decimal] = []
        private var concentration: Double = 1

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
            concentration = await readConcentration()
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
            saved = false // called on every edit: what is on the screen is not saved
            total = Self.total(of: currentProfile())
        }

        private static func total(of profile: [BasalProfileEntry]) -> Decimal {
            var profileWith24hours = profile.map(\.minutes)
            profileWith24hours.append(24 * 60)
            let pr2 = zip(profile, profileWith24hours.dropFirst())
            return pr2.reduce(0) { $0 + (Decimal($1.1 - $1.0.minutes) / 60) * $1.0.rate }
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
                await syncProfile(newConcentration: nil)
            }
        }

        /// Syncs the basal schedule scaled to the new concentration, then saves the concentration.
        /// In this order: when the pump refuses, nothing has changed and the old concentration still matches its schedule.
        func saveConcentration(_ concentration: Double) {
            guard beginSync() else { return }
            Task {
                await syncProfile(newConcentration: concentration)
            }
        }

        /// Before the Task: the buttons are disabled (no second tap) and the footer is neutral right away
        private func beginSync() -> Bool {
            guard !syncInProgress else { return false }
            saved = false
            saveError = nil
            ratesMoved = false
            syncInProgress = true
            return true
        }

        private func syncProfile(newConcentration: Double?) async {
            await syncProfile(newConcentration: newConcentration) { profile, concentration in
                try await self.deviceManager.syncBasalRateSchedule(items: profile, concentration: concentration)
            }
        }

        /// `sync` sends the profile to the pump: it returns what the pump runs, or nil without a pump.
        func syncProfile(
            newConcentration: Double?,
            sync: ([BasalProfileEntry], Double) async throws -> [BasalProfileEntry]?
        ) async {
            defer {
                total = Self.total(of: currentProfile())
                syncInProgress = false
            }
            validate()
            let previous = (
                concentration: concentration,
                rateValues: rateValues,
                indexes: items.map(\.rateIndex),
                profile: currentProfile()
            )
            func restorePrevious() {
                concentration = previous.concentration
                rateValues = previous.rateValues
                for (item, index) in zip(items, previous.indexes) {
                    item.rateIndex = index
                }
            }

            // The profile stays the same in real units: with a new concentration it moves to the nearest rates
            // the pump can deliver with it.
            if let newConcentration {
                let supportedBasalRates = appCoordinator.pumpStatus.value?.supportedBasalRates
                do {
                    // before anything changes: a rate the pump can't reach with the new concentration is not
                    // lowered to its highest one
                    _ = try previous.profile.checkedForPump(
                        supportedBasalRates: supportedBasalRates ?? [],
                        concentration: newConcentration
                    )
                } catch {
                    fail(error)
                    return
                }
                concentration = newConcentration
                rateValues = BasalProfileEditor.rateValues(
                    supportedBasalRates: supportedBasalRates,
                    concentration: newConcentration
                )
                for (item, entry) in zip(items, previous.profile) {
                    item.rateIndex = BasalProfileEditor.rateIndex(for: entry.rate, in: rateValues)
                }
            }

            let profile = currentProfile()
            var pumpSynced = false
            do {
                try profile.checkSchedule()
                let pumpProfile = try await sync(profile, concentration)
                pumpSynced = pumpProfile != nil
                if let newConcentration {
                    try await coreDataStorage.saveConcentration(
                        newConcentration,
                        increment: appCoordinator.preferences.value.bolusIncrement
                    )
                }
                let savedProfile = pumpProfile ?? profile
                await basalProfileStorage.updateBasalProfile(savedProfile)
                ratesAdjusted = false
                items.forEach { $0.rateReplaced = false }
                storedRateReplaced = false
                ratesMoved = newConcentration != nil && !savedProfile.sameSchedule(as: previous.profile)
                // not edited while saving: the screen shows what was saved, also when the pump changed it
                if currentProfile() == profile, !savedProfile.sameSchedule(as: profile) {
                    show(savedProfile)
                }
                saved = currentProfile().sameSchedule(as: savedProfile)
            } catch {
                debug(.service, "Basals couldn't be saved to pump: \(error)")
                guard pumpSynced else {
                    if newConcentration != nil { restorePrevious() }
                    fail(error)
                    return
                }
                // The pump has the schedule for the new concentration, which couldn't be saved: the pump is given
                // the old schedule back.
                if (try? await sync(previous.profile, previous.concentration)) != nil {
                    restorePrevious()
                    saveErrorTitle = NSLocalizedString("Not saved", comment: "Basal profile save error title")
                    saveError = NSLocalizedString(
                        "The insulin concentration couldn't be saved. Nothing was changed.",
                        comment: "Insulin concentration save error"
                    )
                } else {
                    // They disagree until a save goes through: the screen stays on the new concentration.
                    saveErrorTitle = NSLocalizedString(
                        "Insulin concentration not saved",
                        comment: "Basal profile save error title"
                    )
                    saveError = NSLocalizedString(
                        "The pump has the new schedule, but the insulin concentration couldn't be saved. Save again now.",
                        comment: "Insulin concentration save error"
                    )
                }
            }
        }

        private func fail(_ error: Error) {
            saveErrorTitle = error is BasalScheduleError
                ? NSLocalizedString("Not saved", comment: "Basal profile save error title")
                : NSLocalizedString(
                    "Couldn't save to pump. Try again when pump isn't busy bolusing.",
                    comment: "Basal profile save error title"
                )
            saveError = error.localizedDescription
        }

        /// Shows a saved profile: each rate where it is in the list, or the nearest one with the note that it differs
        private func show(_ profile: [BasalProfileEntry]) {
            items = profile.map { value in
                let timeIndex = timeValues.firstIndex(of: Double(value.minutes * 60)) ?? 0
                let rate = Rates.position(of: value.rate, in: rateValues)
                return Item(rateIndex: rate.index, timeIndex: timeIndex, rateReplaced: rate.replaced)
            }
            storedRateReplaced = items.contains(where: \.rateReplaced)
            // a rate under the minimum has its own notice
            ratesAdjusted = profile.contains {
                ProfileLookup.isSupportedBasalRate($0.rate) && !rateValues.contains($0.rate.roundedBasalRate)
            }
            total = Self.total(of: currentProfile())
        }

        func validate() {
            let uniq = Array(Set(items))
            let sorted = uniq.sorted { $0.timeIndex < $1.timeIndex }
            sorted.first?.timeIndex = 0
            items = sorted
        }

        /// When the pickers of an entry close
        func orderAfterEdit() {
            let edited = currentProfile()
            validate()
            if currentProfile() != edited {
                calcTotal()
            }
        }

        private func updateSupportedBasalRates(_ pumpStatus: PumpDisplayStatus?) {
            let newRateValues = BasalProfileEditor.rateValues(
                supportedBasalRates: pumpStatus?.supportedBasalRates,
                concentration: concentration
            )
            // not while saving: a concentration change is working with its own list
            if newRateValues != rateValues, !syncInProgress {
                rateValues = newRateValues
                show(appCoordinator.basalProfile.value)
            }
        }

        private func readConcentration() async -> Double {
            await coreDataStorage.insulinConcentration().concentration
        }
    }
}
