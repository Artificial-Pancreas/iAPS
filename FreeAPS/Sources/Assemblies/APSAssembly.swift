import Foundation
import Swinject

final class APSAssembly: Assembly {
    func assemble(container: Container) {
        container.register(CalibrationService.self) { r in BaseCalibrationService(resolver: r) }
        container.register(BloodGlucoseManager.self) { r in BloodGlucoseManager(resolver: r) }
        container.register(DeviceDataManager.self) { r in
            BaseDeviceDataManager(
                pumpHistoryStorage: r.resolve(PumpHistoryStorage.self)!,
                deviceAlertManager: r.resolve(DeviceAlertManager.self)!,
                storage: r.resolve(FileStorage.self)!,
                glucoseStorage: r.resolve(GlucoseStorage.self)!,
                settingsManager: r.resolve(SettingsManager.self)!,
                bloodGlucoseManager: r.resolve(BloodGlucoseManager.self)!,
                bluetoothProvider: r.resolve(BluetoothStateManager.self)!,
                calibrationService: r.resolve(CalibrationService.self)!,
                router: r.resolve(Router.self)!,
                appCoordinator: r.resolve(AppCoordinator.self)!,
                loopEventsStorage: r.resolve(LoopEventsStorage.self)!,
                cgmSessionStore: r.resolve(CGMSessionStore.self)!
            )
        }
        container.register(OverrideManager.self) { r in
            BaseOverrideManager(
                overrideStorage: r.resolve(OverrideStorage.self)!,
                nightscoutManager: r.resolve(NightscoutManager.self)!,
                appCoordinator: r.resolve(AppCoordinator.self)!
            )
        }
        container.register(DynamicStateManager.self) { r in
            BaseDynamicStateManager(
                appCoordinator: r.resolve(AppCoordinator.self)!,
                overrideStorage: r.resolve(OverrideStorage.self)!
            )
        }
        container.register(BoostSettingsStore.self) { r in
            let coordinator = r.resolve(AppCoordinator.self)!
            return BoostSettingsStore(storage: r.resolve(FileStorage.self)!) { settings in
                coordinator.updateBoostHome { $0.apply(settings) }
            }
        }
        container.register(BoostDecisionHistoryStore.self) { r in
            let coordinator = r.resolve(AppCoordinator.self)!
            return BoostDecisionHistoryStore(storage: r.resolve(FileStorage.self)!) { history in
                coordinator.updateBoostHome { $0.update(history: history, now: Date()) }
            }
        }
        container.register(BoostModelLogStore.self) { r in BoostModelLogStore(storage: r.resolve(FileStorage.self)!) }
        container.register(BoostAutoConfigService.self) { r in
            BoostAutoConfigService(
                storage: r.resolve(FileStorage.self)!,
                settingsStore: r.resolve(BoostSettingsStore.self)!,
                reader: BoostHistoryReader(
                    insulinStats: r.resolve(InsulinStatsService.self)!,
                    glucoseStatistics: r.resolve(GlucoseStatistics.self)!,
                    coreData: CoreDataStorage(),
                    modelLog: r.resolve(BoostModelLogStore.self)!
                ),
                appCoordinator: r.resolve(AppCoordinator.self)!
            )
        }
        container.register(BoostRunner.self) { r in
            BoostRunner(
                storage: r.resolve(FileStorage.self)!,
                settingsStore: r.resolve(BoostSettingsStore.self)!,
                history: r.resolve(BoostDecisionHistoryStore.self)!,
                modelLog: r.resolve(BoostModelLogStore.self)!,
                autoConfig: r.resolve(BoostAutoConfigService.self)!,
                glucoseHistory: CoreDataStorage(),
                tempTargets: r.resolve(TempTargetsStorage.self)!,
                appCoordinator: r.resolve(AppCoordinator.self)!
            )
        }
        container.register(OpenAPS.self) { r in
            OpenAPS(
                storage: r.resolve(FileStorage.self)!,
                glucoseStorage: r.resolve(GlucoseStorage.self)!,
                pumpStorage: r.resolve(PumpHistoryStorage.self)!,
                settingsManager: r.resolve(SettingsManager.self)!,
                appCoordinator: r.resolve(AppCoordinator.self)!,
                boostRunner: r.resolve(BoostRunner.self)!
            )
        }
        container.register(APSManager.self) { r in
            BaseAPSManager(
                appCoordinator: r.resolve(AppCoordinator.self)!,
                storage: r.resolve(FileStorage.self)!,
                pumpHistoryStorage: r.resolve(PumpHistoryStorage.self)!,
                glucoseStorage: r.resolve(GlucoseStorage.self)!,
                tempTargetsStorage: r.resolve(TempTargetsStorage.self)!,
                carbsStorage: r.resolve(CarbsStorage.self)!,
                announcementsStorage: r.resolve(AnnouncementsStorage.self)!,
                deviceDataManager: r.resolve(DeviceDataManager.self)!,
                settingsManager: r.resolve(SettingsManager.self)!,
                autotuneStorage: r.resolve(AutotuneStorage.self)!,
                openAPS: r.resolve(OpenAPS.self)!,
                overrideStorage: r.resolve(OverrideStorage.self)!,
                overrideManager: r.resolve(OverrideManager.self)!,
                dynamicStateManager: r.resolve(DynamicStateManager.self)!,
                loopEventsStorage: r.resolve(LoopEventsStorage.self)!,
                loopStatRecordStorage: r.resolve(LoopStatRecordStorage.self)!
            )
        }
        container.register(FetchTreatmentsManager.self) { r in
            let nightscoutManager = r.resolve(NightscoutManager.self)!
            let tempTargetsStorage = r.resolve(TempTargetsStorage.self)!
            let carbsStorage = r.resolve(CarbsStorage.self)!
            let appCoordinator = r.resolve(AppCoordinator.self)!
            let settingsManager = r.resolve(SettingsManager.self)!

            return BaseFetchTreatmentsManager(
                nightscoutManager: nightscoutManager,
                tempTargetsStorage: tempTargetsStorage,
                carbsStorage: carbsStorage,
                appCoordinator: appCoordinator,
                settingsManager: settingsManager
            )
        }
        container.register(FetchAnnouncementsManager.self) { r in
            let announcementsStorage = r.resolve(AnnouncementsStorage.self)!
            let nightscoutManager = r.resolve(NightscoutManager.self)!
            let apsManager = r.resolve(APSManager.self)!
            let settingsManager = r.resolve(SettingsManager.self)!
            let appCoordinator = r.resolve(AppCoordinator.self)!

            return BaseFetchAnnouncementsManager(
                announcementsStorage: announcementsStorage,
                nightscoutManager: nightscoutManager,
                apsManager: apsManager,
                settingsManager: settingsManager,
                appCoordinator: appCoordinator
            )
        }
        container.register(BluetoothStateManager.self) { _ in BaseBluetoothStateManager() }
    }
}
