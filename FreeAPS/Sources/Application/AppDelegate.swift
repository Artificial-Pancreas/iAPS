import SwiftUI
import UIKit
import UserNotifications

class AppDelegate: NSObject, UIApplicationDelegate, ObservableObject {
    /** create the object graph from here rather than from a SwiftUI view */
    func application(
        _: UIApplication,
        didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // iOS delivers a notification response that launched the app only to a delegate that is already
        // set when launch finishes, so it must be installed synchronously here. The delegate has no
        // dependencies, so resolving it does not need protected data: it buffers device-alert responses
        // until the services exist and `UserNotificationsManager` attaches itself.
        UNUserNotificationCenter.current().delegate = FreeAPSApp.resolver.resolve(UserNotificationCenterDelegate.self)!
        AppLauncher.shared.startIfNeeded()
        return true
    }

    func applicationProtectedDataDidBecomeAvailable(_: UIApplication) {
        debug(.default, "Protected data did become available")
        AppLauncher.shared.startIfNeeded()
    }

    func applicationProtectedDataWillBecomeUnavailable(_: UIApplication) {
        debug(.default, "Protected data will become unavailable")
    }
}
