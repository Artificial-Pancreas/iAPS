import Foundation
import HealthKit
import LoopKitUI
import Swinject

final class ServiceAssembly: Assembly {
    func assemble(container: Container) {
        container.register(AppCoordinator.self) { _ in AppCoordinator() }
        container
            .register(DisplayGlucosePreference.self) { _ in
                DisplayGlucosePreference(displayGlucoseUnit: .milligramsPerDeciliter) }
        container.register(NotificationCenter.self) { _ in Foundation.NotificationCenter.default }
        container.register(Broadcaster.self) { _ in BaseBroadcaster() }
        container.register(GroupedIssueReporter.self) { _ in
            let reporter = CollectionIssueReporter()
            reporter.add(reporters: [
                SimpleLogReporter()
            ])
            reporter.setup()
            return reporter
        }
        container.register(CalendarManager.self) { r in BaseCalendarManager(resolver: r) }
        container.register(HKHealthStore.self) { _ in HKHealthStore() }
        container.register(HealthKitManager.self) { r in BaseHealthKitManager(resolver: r) }
        container.register(DeviceAlertManager.self) { r in
            BaseDeviceAlertManager(
                alertHistoryStorage: r.resolve(AlertHistoryStorage.self)!,
                appCoordinator: r.resolve(AppCoordinator.self)!
            )
        }
        container.register(UserNotificationCenterDelegate.self) { _ in UserNotificationCenterDelegate() }
        container.register(UserNotificationsManager.self) { r in BaseUserNotificationsManager(resolver: r) }
        container.register(WatchManager.self) { r in BaseWatchManager(resolver: r) }
        container.register(GarminManager.self) { r in BaseGarminManager(resolver: r) }
        container.register(ContactTrickManager.self) { r in BaseContactTrickManager(resolver: r) }
        container.register(LiveActivityBridge.self) { r in LiveActivityBridge(resolver: r) }
        container.register(CoreDataStorageGlucoseSaver.self) { r in CoreDataStorageGlucoseSaver(resolver: r) }
    }
}
