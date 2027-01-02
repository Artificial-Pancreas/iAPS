import ConnectIQ
import SwiftUI

enum AwConfig: String, JSON, CaseIterable, Identifiable, Codable {
    var id: String { rawValue }
    case HR
    case BGTarget
    case steps
    case isf
    case override

    var displayName: String {
        switch self {
        case .BGTarget:
            return NSLocalizedString("Eventual Glucose", comment: "")
        case .HR:
            return NSLocalizedString("Heart Rate", comment: "")
        case .steps:
            return NSLocalizedString("Steps", comment: "")
        case .isf:
            return NSLocalizedString("ISF", comment: "")
        case .override:
            return NSLocalizedString("% Override", comment: "")
        }
    }
}

extension WatchDisplayItem {
    var displayName: String {
        switch self {
        case .empty: return NSLocalizedString("None", comment: "")
        case .heartRate: return AwConfig.HR.displayName
        case .eventualBG: return AwConfig.BGTarget.displayName
        case .steps: return AwConfig.steps.displayName
        case .isf: return AwConfig.isf.displayName
        case .override: return AwConfig.override.displayName
        }
    }
}

extension WatchQuickAction {
    var displayName: String {
        switch self {
        case .empty: return "None"
        case .carbs: return "Carbs"
        case .bolus: return "Bolus"
        case .tempTarget: return "Temp target"
        case .override: return "Override"
        }
    }
}

extension WatchQuickActionTrigger {
    var displayName: String {
        switch self {
        case .tap: return "Tap"
        case .longPress: return "Long press"
        }
    }
}

extension WatchConfig {
    final class StateModel: BaseStateModel<Provider> {
        @Injected() private var garmin: GarminManager!
        @Injected() private var watchManager: WatchManager!

        @Published var devices: [CodableDevice] = []
        @Published var selectedAwConfig: AwConfig = .HR
        @Published var displayFatAndProteinOnWatch = false
        @Published var confirmBolusFaster = false
        @Published var profilesOrTempTargets = false

        @Published var showChartOnWatch = WatchAppSettingsStore.showsChart() {
            didSet {
                guard showChartOnWatch != oldValue else { return }
                WatchAppSettingsStore.setShowsChart(showChartOnWatch)
                let watchManager = self.watchManager
                Task { await watchManager?.watchAppSettingsChanged() }
            }
        }

        @Published var secondDisplayOnWatch = WatchAppSettingsStore.secondDisplayItem() {
            didSet {
                guard secondDisplayOnWatch != oldValue else { return }
                WatchAppSettingsStore.setSecondDisplayItem(secondDisplayOnWatch)
                let watchManager = self.watchManager
                Task { await watchManager?.watchAppSettingsChanged() }
            }
        }

        @Published var showDeltaOnWatch = WatchAppSettingsStore.showsDelta() {
            didSet {
                guard showDeltaOnWatch != oldValue else { return }
                WatchAppSettingsStore.setShowsDelta(showDeltaOnWatch)
                let watchManager = self.watchManager
                Task { await watchManager?.watchAppSettingsChanged() }
            }
        }

        @Published var showEventualOnWatch = WatchAppSettingsStore.showsEventual() {
            didSet {
                guard showEventualOnWatch != oldValue else { return }
                WatchAppSettingsStore.setShowsEventual(showEventualOnWatch)
                let watchManager = self.watchManager
                Task { await watchManager?.watchAppSettingsChanged() }
            }
        }

        @Published var quickActionOnWatch = WatchAppSettingsStore.quickAction() {
            didSet {
                guard quickActionOnWatch != oldValue else { return }
                WatchAppSettingsStore.setQuickAction(quickActionOnWatch)
                let watchManager = self.watchManager
                Task { await watchManager?.watchAppSettingsChanged() }
            }
        }

        @Published var quickActionTriggerOnWatch = WatchAppSettingsStore.quickActionTrigger() {
            didSet {
                guard quickActionTriggerOnWatch != oldValue else { return }
                WatchAppSettingsStore.setQuickActionTrigger(quickActionTriggerOnWatch)
                let watchManager = self.watchManager
                Task { await watchManager?.watchAppSettingsChanged() }
            }
        }

        @Published var saveWorkoutsToHealth = WatchAppSettingsStore.savesWorkouts() {
            didSet {
                guard saveWorkoutsToHealth != oldValue else { return }
                WatchAppSettingsStore.setSavesWorkouts(saveWorkoutsToHealth)
                let watchManager = self.watchManager
                Task { await watchManager?.watchAppSettingsChanged() }
            }
        }

        @Published var complicationPushesEnabled = true {
            didSet { ComplicationPushStore.setEnabled(complicationPushesEnabled) }
        }

        @Published private(set) var units: GlucoseUnits = .mmolL

        override func subscribe() async {
            subscribeSetting(\.displayFatAndProteinOnWatch, on: $displayFatAndProteinOnWatch) {
                self.displayFatAndProteinOnWatch = $0 }
            subscribeSetting(\.confirmBolusFaster, on: $confirmBolusFaster) { self.confirmBolusFaster = $0 }
            subscribeSetting(\.profilesOrTempTargets, on: $profilesOrTempTargets) { self.profilesOrTempTargets = $0 }
            subscribeSetting(
                \.displayOnWatch, on: $selectedAwConfig,
                initial: { self.selectedAwConfig = $0 },
                didSet: { value in
                    Task { [weak self] in
                        guard let self else { return }
                        // for compatibility with old displayHR
                        await settingsManager.updateSettings { settings in
                            var updated = settings
                            switch value {
                            case .HR:
                                updated.displayHR = true
                            default:
                                updated.displayHR = false
                            }
                            return updated
                        }
                    }
                }
            )

            devices = garmin.devices

            complicationPushesEnabled = ComplicationPushStore.isEnabled()
            units = await settingsManager.settings.units
        }

        func selectGarminDevices() {
            Task {
                self.devices = await garmin.selectDevices()
            }
        }

        func deleteGarminDevice() {
            garmin.updateListDevices(devices: devices)
        }
    }
}
