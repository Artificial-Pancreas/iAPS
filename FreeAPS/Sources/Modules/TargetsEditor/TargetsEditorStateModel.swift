import SwiftUI

extension TargetsEditor {
    final class StateModel: BaseStateModel<Provider> {
        @Injected() private var bgTargetsScheduleStorage: BgTargetsScheduleStorage!

        @Published var items: [Item] = []

        let timeValues = stride(from: 0.0, to: TimeInterval.hours(24), by: TimeInterval.minutes(30)).map { $0 }

        var rateValues: [Decimal] {
            switch units {
            case .mgdL:
                return stride(from: 72, to: 180.01, by: 1.0).map { $0 }
            case .mmolL:
                return stride(from: 4.0, to: 10.01, by: 0.1).map { $0 }
            }
        }

        var canAdd: Bool {
            guard let lastItem = items.last else { return true }
            return lastItem.timeIndex < timeValues.count - 1
        }

        private(set) var units: GlucoseUnits = .mmolL

        override func subscribe() async {
            let profile = appCoordinator.bgTargetsSchedule.value
            units = profile.units
            items = profile.targets.map { value in
                let timeIndex = timeValues.firstIndex(of: Double(value.offset * 60)) ?? 0
                let lowIndex = rateValues.firstIndex(of: value.low) ?? 0
                let highIndex = rateValues.firstIndex(of: value.high) ?? 0
                return Item(lowIndex: lowIndex, highIndex: highIndex, timeIndex: timeIndex)
            }
            validate()
        }

        func add() {
            var time = 0
            var low = 0
            var high = 0
            if let last = items.last {
                time = last.timeIndex + 1
                low = last.lowIndex
                high = low
            }

            let newItem = Item(lowIndex: low, highIndex: high, timeIndex: time)

            items.append(newItem)
        }

        /// Puts the rows in order and returns them as the schedule to save
        func orderedSchedule() -> [BGTargetEntry] {
            validate()
            return items.map { item in
                let formatter = DateFormatter()
                formatter.timeZone = TimeZone(secondsFromGMT: 0)
                formatter.dateFormat = "HH:mm:ss"
                let date = Date(timeIntervalSince1970: timeValues[item.timeIndex])
                let minutes = Int(date.timeIntervalSince1970 / 60)
                let low = rateValues[item.lowIndex]
                let high = low
                return BGTargetEntry(low: low, high: high, start: formatter.string(from: date), offset: minutes)
            }
        }

        func save() {
            let targets = orderedSchedule()
            Task {
                let settings = await settingsManager.settings
                let profile = BGTargets(units: units, userPreferredUnits: settings.units, targets: targets)
                await bgTargetsScheduleStorage.updateBgTargetsSchedule(profile)
            }
        }

        func validate() {
            let uniq = Array(Set(items))
            let sorted = uniq.sorted { $0.timeIndex < $1.timeIndex }
            // the same items, so the rows keep their identity
            sorted.forEach { $0.highIndex = $0.lowIndex }
            sorted.first?.timeIndex = 0

            items = sorted

            if items.isEmpty {
                let settings = appCoordinator.settings.value
                units = settings.units
            }
        }
    }
}
