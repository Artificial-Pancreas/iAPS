import AudioToolbox
import Foundation
import LoopKit
import SwiftUI
import Swinject
import UIKit
import UserNotifications

protocol UserNotificationsManager {}

enum GlucoseSourceKey: String {
    case transmitterBattery
    case nightscoutPing
    case description
}

enum NotificationAction: String {
    static let key = "action"

    case snooze
}

protocol BolusFailureObserver {
    func bolusDidFail()
}

final class BaseUserNotificationsManager: NSObject, UserNotificationsManager, Injectable {
    private enum Identifier: String {
        case glucocoseNotification = "FreeAPS.glucoseNotification"
        case carbsRequiredNotification = "FreeAPS.carbsRequiredNotification"
        case noLoopFirstNotification = "FreeAPS.noLoopFirstNotification"
        case noLoopSecondNotification = "FreeAPS.noLoopSecondNotification"
        case bolusFailedNotification = "FreeAPS.bolusFailedNotification"
    }

    @Injected() private var settingsManager: SettingsManager!
    @Injected() private var broadcaster: Broadcaster!
    @Injected() private var glucoseStorage: GlucoseStorage!
    @Injected() private var apsManager: APSManager!
    @Injected() private var deviceDataManager: DeviceDataManager!
    @Injected() private var router: Router!
    @Injected() private var deviceAlertManager: DeviceAlertManager!
    @Injected() private var userNotificationCenterDelegate: UserNotificationCenterDelegate!

    @Persisted(key: "UserNotificationsManager.snoozeUntilDate") private var snoozeUntilDate: Date = .distantPast

    private let center = UNUserNotificationCenter.current()
    private var lifetime = Lifetime()

    init(resolver: Resolver) {
        super.init()
        injectServices(resolver)
        // The delegate is installed on the center in AppDelegate at launch (so a response that launched
        // the app is not lost); only the back-reference to this manager is wired here. Responses that
        // arrived before this point were buffered by the delegate and are flushed by `attach`.
        userNotificationCenterDelegate.attach(manager: self)
        registerDeviceAlertCategory()
        broadcaster.register(GlucoseObserver.self, observer: self)
        broadcaster.register(SuggestionObserver.self, observer: self)
        broadcaster.register(BolusFailureObserver.self, observer: self)

        requestNotificationPermissionsIfNeeded()
        sendGlucoseNotification()
        subscribeOnLoop()
    }

    private func subscribeOnLoop() {
        apsManager.lastLoopDateSubject
            .sink { [weak self] date in
                self?.scheduleMissingLoopNotifiactions(date: date)
            }
            .store(in: &lifetime)
    }

    private func registerDeviceAlertCategory() {
        let acknowledgeAction = UNNotificationAction(
            identifier: DeviceAlertNotification.acknowledgeActionIdentifier,
            title: NSLocalizedString("OK", comment: "Acknowledge a device alert"),
            options: []
        )
        let category = UNNotificationCategory(
            identifier: DeviceAlertNotification.categoryIdentifier,
            actions: [acknowledgeAction],
            intentIdentifiers: [],
            options: .customDismissAction
        )
        // The only category the app registers, so replace the set outright rather than read and merge.
        center.setNotificationCategories([category])
    }

    /// Both only hand the record to `DeviceAlertManager`, which queues it, so the notification delegate
    /// can stay synchronous and call its completion handler on the main thread it was invoked on, which
    /// UIKit requires.
    fileprivate func deviceAlertWillPresent(recordIdentifier: String) {
        deviceAlertManager.notificationWillPresent(recordIdentifier: recordIdentifier)
    }

    fileprivate func deviceAlertWasOpened(recordIdentifier: String) {
        deviceAlertManager.notificationWasOpened(recordIdentifier: recordIdentifier)
    }

    fileprivate func acknowledgeDeviceAlert(recordIdentifier: String, identity: AlertIdentity?) async {
        guard let identity else {
            // No identity to route back to a device; all that is left is to record the delivery.
            deviceAlertManager.notificationWillPresent(recordIdentifier: recordIdentifier)
            return
        }
        await deviceDataManager.acknowledgeDeviceAlert(identity, recordIdentifier: recordIdentifier)
    }

    fileprivate func handleNotificationAction(_ action: NotificationAction) {
        switch action {
        case .snooze:
            router.mainModalScreen.send(.snooze)
        }
    }

    private func addAppBadge(glucose: Int?) {
        guard let glucose = glucose, settingsManager.settings.glucoseBadge else {
            DispatchQueue.main.async {
                UIApplication.shared.applicationIconBadgeNumber = 0
            }
            return
        }

        let badge: Int
        if settingsManager.settings.units == .mmolL {
            badge = Int(round(Double((glucose * 10).asMmolL)))
        } else {
            badge = glucose
        }

        DispatchQueue.main.async {
            UIApplication.shared.applicationIconBadgeNumber = badge
        }
    }

    private func notifyCarbsRequired(_ carbs: Int) {
        guard settingsManager.settings.carbsRequiredAlert,
              Decimal(carbs) >= settingsManager.settings.carbsRequiredThreshold
        else { return
        }
        let sound = settingsManager.settings.carbSound

        ensureCanSendNotification {
            var titles: [String] = []

            let content = UNMutableNotificationContent()

            if self.snoozeUntilDate > Date() {
                titles.append(NSLocalizedString("(Snoozed)", comment: "(Snoozed)"))
            } else {
                if sound == "Default" {
                    if self.settingsManager.settings.useAlarmSound {
                        content.sound = .default
                    }
                } else if sound != "Silent" {
                    self.playSoundIfNeeded(sound: sound)
                }
            }

            titles.append(String(format: NSLocalizedString("Carbs required: %d g", comment: "Carbs required"), carbs))

            content.interruptionLevel = .timeSensitive
            content.title = titles.joined(separator: " ")
            content.body = String(
                format: NSLocalizedString(
                    "To prevent LOW required %d g of carbs",
                    comment: "To prevent LOW required %d g of carbs"
                ),
                carbs
            )

            self.addRequest(identifier: .carbsRequiredNotification, content: content, deleteOld: true)
        }
    }

    private func scheduleMissingLoopNotifiactions(date _: Date) {
        let sound = settingsManager.settings.missingLoops
        ensureCanSendNotification {
            let title = NSLocalizedString("iAPS not active", comment: "iAPS not active")
            let body = NSLocalizedString("Last loop was more than %d min ago", comment: "Last loop was more than %d min ago")

            let firstInterval = 20 // min
            let secondInterval = 40 // min

            let firstContent = UNMutableNotificationContent()
            firstContent.interruptionLevel = .timeSensitive
            firstContent.title = title
            firstContent.body = String(format: body, firstInterval)
            if sound { firstContent.sound = .default }

            let secondContent = UNMutableNotificationContent()
            secondContent.interruptionLevel = .timeSensitive
            secondContent.title = title
            secondContent.body = String(format: body, secondInterval)
            if sound { secondContent.sound = .default }

            let firstTrigger = UNTimeIntervalNotificationTrigger(timeInterval: 60 * TimeInterval(firstInterval), repeats: false)
            let secondTrigger = UNTimeIntervalNotificationTrigger(timeInterval: 60 * TimeInterval(secondInterval), repeats: false)

            self.addRequest(
                identifier: .noLoopFirstNotification,
                content: firstContent,
                deleteOld: true,
                trigger: firstTrigger
            )
            self.addRequest(
                identifier: .noLoopSecondNotification,
                content: secondContent,
                deleteOld: true,
                trigger: secondTrigger
            )
        }
    }

    private func notifyBolusFailure() {
        let sound = settingsManager.settings.bolusFailure
        ensureCanSendNotification {
            let title = NSLocalizedString("Bolus failed", comment: "Bolus failed")
            let body = NSLocalizedString(
                "Bolus failed or inaccurate. Check pump history before repeating.",
                comment: "Bolus failed or inaccurate. Check pump history before repeating."
            )

            let content = UNMutableNotificationContent()
            content.interruptionLevel = .timeSensitive
            content.title = title
            content.body = body
            if sound == "Default" {
                if self.settingsManager.settings.useAlarmSound {
                    content.sound = .default
                }
            } else if sound != "Silent" {
                self.playSoundIfNeeded(sound: sound)
            }

            self.addRequest(
                identifier: .bolusFailedNotification,
                content: content,
                deleteOld: true
            )
        }
    }

    private func sendGlucoseNotification() {
        addAppBadge(glucose: nil)

        let glucose = glucoseStorage.retrieveRaw()
        guard let lastGlucose = glucose.last, let glucoseValue = lastGlucose.glucose else { return }

        addAppBadge(glucose: lastGlucose.glucose)

        guard glucoseStorage.alarm != nil || settingsManager.settings.glucoseNotificationsAlways else {
            return
        }

        ensureCanSendNotification {
            var titles: [String] = []
            var sound: String = "New/Anticipalte.caf"
            var alert = true

            switch self.glucoseStorage.alarm {
            case .none:
                titles.append(NSLocalizedString("Glucose", comment: "Glucose"))
                sound = "Silent"
            case .low:
                titles.append(NSLocalizedString("LOWALERT!", comment: "LOWALERT!"))
                sound = self.settingsManager.settings.hypoSound
                alert = self.settingsManager.settings.lowAlert
            case .high:
                titles.append(NSLocalizedString("HIGHALERT!", comment: "HIGHALERT!"))
                sound = self.settingsManager.settings.hyperSound
                alert = self.settingsManager.settings.highAlert
            case .ascending:
                titles.append(NSLocalizedString("RAPIDLY ASCENDING GLUCOSE!", comment: "RAPIDLY ASCENDING GLUCOSE!"))
                sound = self.settingsManager.settings.ascending
                alert = self.settingsManager.settings.ascendingAlert
            case .descending:
                titles.append(NSLocalizedString("RAPIDLY DESCENDING GLUCOSE!", comment: "RAPIDLY DESCENDING GLUCOSE!"))
                sound = self.settingsManager.settings.descending
                alert = self.settingsManager.settings.descendingAlert
            }

            let delta = glucose.count >= 2 ? glucoseValue - (glucose[glucose.count - 2].glucose ?? 0) : nil
            let body = self.glucoseText(glucoseValue: glucoseValue, delta: delta, direction: lastGlucose.direction) + self
                .infoBody()

            if self.snoozeUntilDate > Date() {
                titles.append(NSLocalizedString("(Snoozed)", comment: "(Snoozed)"))
            } else if alert {
                let content = UNMutableNotificationContent()
                // Only an actual alarm earns the right to break through Focus. The `.none` case is
                // the routine reading posted by `glucoseNotificationsAlways`, which arrives every
                // cycle and stays an ordinary notification.
                content.interruptionLevel = self.glucoseStorage.alarm == nil ? .active : .timeSensitive
                content.title = titles.joined(separator: " ")
                content.body = body

                if sound != "Silent", self.settingsManager.settings.useAlarmSound {
                    content.userInfo[NotificationAction.key] = NotificationAction.snooze.rawValue
                    if sound == "Default" {
                        content.sound = .default
                    } else {
                        self.playSoundIfNeeded(sound: sound)
                    }
                }

                self.addRequest(identifier: .glucocoseNotification, content: content, deleteOld: true)
            }
        }
    }

    private func glucoseText(glucoseValue: Int, delta: Int?, direction: BloodGlucose.Direction?) -> String {
        let units = settingsManager.settings.units
        let glucoseText = glucoseFormatter
            .string(from: Double(
                units == .mmolL ? glucoseValue
                    .asMmolL : Decimal(glucoseValue)
            ) as NSNumber)! + " " + NSLocalizedString(units.rawValue, comment: "units")
        let directionText = direction?.symbol ?? "↔︎"
        let deltaText = delta
            .map {
                self.deltaFormatter
                    .string(from: Double(
                        units == .mmolL ? $0
                            .asMmolL : Decimal($0)
                    ) as NSNumber)!
            } ?? "--"

        return glucoseText + " " + directionText + " " + deltaText
    }

    private func infoBody() -> String {
        guard settingsManager.settings.addSourceInfoToGlucoseNotifications,
              let info = deviceDataManager.cgmInfo()
        else {
            return ""
        }

        var body = ""

        // Description
        if let description = info.description {
            body.append("\n" + description)
        }

        // Transmitter battery
        if let transmitterBattery = info.transmitterBattery {
            body.append(
                "\n"
                    + String(
                        format: NSLocalizedString("Transmitter: %@%%", comment: "Transmitter: %@%%"),
                        "\(transmitterBattery)"
                    )
            )
        }

        return body
    }

    private func requestNotificationPermissionsIfNeeded() {
        center.getNotificationSettings { settings in
            debug(.service, "UNUserNotificationCenter.authorizationStatus: \(String(describing: settings.authorizationStatus))")
            if ![.authorized, .provisional].contains(settings.authorizationStatus) {
                self.requestNotificationPermissions()
            }
        }
    }

    private func requestNotificationPermissions() {
        debug(.service, "requestNotificationPermissions")
        center.requestAuthorization(options: [.badge, .sound, .alert]) { granted, error in
            if granted {
                debug(.service, "requestNotificationPermissions was granted")
            } else {
                warning(.service, "requestNotificationPermissions failed", error: error)
            }
        }
    }

    private func ensureCanSendNotification(_ completion: @escaping () -> Void) {
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
                warning(.service, "ensureCanSendNotification failed, authorization denied")
                return
            }

            debug(.service, "Sending notification was allowed")

            completion()
        }
    }

    private func addRequest(
        identifier: Identifier,
        content: UNMutableNotificationContent,
        deleteOld: Bool = false,
        trigger: UNNotificationTrigger? = nil
    ) {
        let request = UNNotificationRequest(identifier: identifier.rawValue, content: content, trigger: trigger)

        if deleteOld {
            DispatchQueue.main.async {
                self.center.removeDeliveredNotifications(withIdentifiers: [identifier.rawValue])
                self.center.removePendingNotificationRequests(withIdentifiers: [identifier.rawValue])
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            self.center.add(request) { error in
                if let error = error {
                    warning(.service, "Unable to addNotificationRequest", error: error)
                    return
                }

                debug(.service, "Sending \(identifier) notification")
            }
        }
    }

    private func playSoundIfNeeded(sound: String) {
        guard settingsManager.settings.useAlarmSound, snoozeUntilDate < Date() else { return }
        guard sound != "Silent" else { return }

        Self.stopPlaying = false
        playSound(sound: sound)
    }

    private func playSoundWithoutSnooze(_ sound: String) {
        guard settingsManager.settings.useAlarmSound else { return }
        guard sound != "Silent" else { return }

        Self.stopPlaying = false
        playSound(sound: sound)
    }

    static var soundID: UInt32 = 1336
    private static var stopPlaying = false

    private func playSound(times: Int = 1, sound: String) {
        guard times > 0, !Self.stopPlaying else {
            return
        }
        let path = "/System/Library/Audio/UISounds/" + sound
        let soundURL = URL(string: path)
        AudioServicesCreateSystemSoundID(soundURL! as CFURL, &Self.soundID)

        AudioServicesPlaySystemSoundWithCompletion(SystemSoundID(Self.soundID)) {
            self.playSound(times: times - 1, sound: sound)
        }
    }

    static func stopSound() {
        stopPlaying = true
        AudioServicesDisposeSystemSoundID(soundID)
    }

    private var glucoseFormatter: NumberFormatter {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 0
        if settingsManager.settings.units == .mmolL {
            formatter.minimumFractionDigits = 1
            formatter.maximumFractionDigits = 1
        }
        formatter.roundingMode = .halfUp
        return formatter
    }

    private var deltaFormatter: NumberFormatter {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 1
        formatter.positivePrefix = "+"
        return formatter
    }
}

extension BaseUserNotificationsManager: GlucoseObserver {
    func glucoseDidUpdate(_: [BloodGlucose]) {
        sendGlucoseNotification()
    }
}

extension BaseUserNotificationsManager: SuggestionObserver {
    func suggestionDidUpdate(_ suggestion: Suggestion) {
        guard let carndRequired = suggestion.carbsReq else { return }
        notifyCarbsRequired(Int(carndRequired))
    }
}

extension BaseUserNotificationsManager: BolusFailureObserver {
    func bolusDidFail() {
        notifyBolusFailure()
    }
}

/// UIKit hands the delegate a plain, non-Sendable closure, and `UNUserNotificationCenterDelegate` is
/// not main-actor annotated, so carrying one across an `await` needs a box. Safe as unchecked: the
/// handler is called exactly once and nothing else ever reads it. `callAsFunction` is `@MainActor`
/// because UIKit asserts if these are called anywhere else - that way it cannot be called wrongly.
private final class NotificationCompletion: @unchecked Sendable {
    private let handler: () -> Void

    init(_ handler: @escaping () -> Void) {
        self.handler = handler
    }

    @MainActor func callAsFunction() {
        handler()
    }
}

/// Keeps the app running while a device alert acknowledged from a notification action is on its way
/// to the device (the app is in the background then, and an Omnipod round trip takes seconds).
///
/// `end()` is idempotent: both the normal completion and the expiration handler call it, and the
/// identifier is invalidated before `endBackgroundTask`, so the task is ended exactly once.
@MainActor private final class DeviceAlertBackgroundTask {
    private var identifier: UIBackgroundTaskIdentifier = .invalid

    func begin() {
        identifier = UIApplication.shared.beginBackgroundTask(withName: "acknowledge device alert") { [weak self] in
            // UIKit calls the expiration handler on the main thread and may terminate the app if the
            // task is still open when the handler returns, so it is ended synchronously, right here.
            MainActor.assumeIsolated {
                self?.end()
            }
        }
    }

    func end() {
        let identifier = self.identifier
        guard identifier != .invalid else { return }
        self.identifier = .invalid
        UIApplication.shared.endBackgroundTask(identifier)
    }
}

/// Shared between `AppDelegate`, which installs it at launch, and `BaseUserNotificationsManager`, which
/// wires itself in once created (the services are only built once protected data is available, so
/// responses - including the one that launched the app - can arrive first). Only device-alert responses
/// are buffered and replayed by `attach(manager:)`: those carry an acknowledgement that must reach the
/// device. Every other response (glucose/loop notifications, snooze actions, ...) arriving before the
/// manager is completed at once and dropped, as it was before the buffer existed.
///
/// `@unchecked Sendable` invariant: every piece of mutable state (`_manager`, `pendingResponses`) is
/// touched only inside `lock`, and nothing is handed out of the lock except values the caller then owns.
/// The lock is never held across a call into the manager or a completion handler.
final class UserNotificationCenterDelegate: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    private let lock = NSLock(label: "UserNotificationCenterDelegate")
    private weak var _manager: BaseUserNotificationsManager?
    /// Device-alert responses received before the manager was wired, oldest first. Their completion
    /// handlers are deliberately *not* called while they sit here - iOS waits for the answer until the
    /// response has actually been handled. If the manager is never wired (startup failed) they are never
    /// called and iOS eventually logs a warning; that is accepted rather than papered over with a timer,
    /// because calling the handler early would silently drop a device-alert acknowledgement. Only
    /// device-alert responses are held to that standard; the rest are completed immediately.
    private var pendingResponses: [(response: UNNotificationResponse, completion: NotificationCompletion)] = []

    private var manager: BaseUserNotificationsManager? {
        lock.perform { _manager }
    }

    /// Stores the back-reference and replays anything that arrived before it, in order.
    func attach(manager: BaseUserNotificationsManager) {
        let pending: [(response: UNNotificationResponse, completion: NotificationCompletion)] = lock.perform {
            _manager = manager
            let pending = pendingResponses
            pendingResponses = []
            return pending
        }
        for entry in pending {
            handle(response: entry.response, completion: entry.completion, manager: manager)
        }
    }

    func userNotificationCenter(
        _: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        if let recordIdentifier = DeviceAlertNotification.recordIdentifier(from: notification.request.content) {
            // iOS needs the presentation options right now, so this cannot be buffered. Without a manager
            // the delivery simply is not recorded; the notification is still presented as usual.
            manager?.deviceAlertWillPresent(recordIdentifier: recordIdentifier)
            // `.list` is what keeps a notification delivered in the foreground in Notification Centre
            // and on the lock screen; without it iOS shows the banner once and discards it, leaving
            // nothing to act on later. An alert with no foreground content is not bannered over the app
            // (the in-app card is the foreground surface) but is still listed, as Loop does.
            completionHandler(
                DeviceAlertNotification.hasForegroundContent(notification.request.content) ?
                    [.banner, .badge, .sound, .list] : [.badge, .sound, .list]
            )
            return
        }
        completionHandler([.banner, .badge, .sound])
    }

    func userNotificationCenter(
        _: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let completion = NotificationCompletion(completionHandler)
        let isDeviceAlert = DeviceAlertNotification.recordIdentifier(from: response.notification.request.content) != nil
        // Checked and buffered under one lock so a response cannot slip between the check and `attach`.
        // Only device-alert responses are worth waiting for; anything else is answered right away.
        let manager: BaseUserNotificationsManager? = lock.perform {
            if let _manager { return _manager }
            if isDeviceAlert {
                pendingResponses.append((response: response, completion: completion))
            }
            return nil
        }
        guard let manager else {
            if !isDeviceAlert { Task { await completion() } }
            return
        }
        handle(response: response, completion: completion, manager: manager)
    }

    /// The one place a response is acted on, used both live and when replaying the buffer. Callable from
    /// any thread: it never touches UIKit itself, and `NotificationCompletion` hops to the main actor.
    private func handle(
        response: UNNotificationResponse,
        completion: NotificationCompletion,
        manager: BaseUserNotificationsManager
    ) {
        if let recordIdentifier = DeviceAlertNotification.recordIdentifier(from: response.notification.request.content) {
            if response.actionIdentifier == DeviceAlertNotification.acknowledgeActionIdentifier ||
                response.actionIdentifier == UNNotificationDismissActionIdentifier
            {
                let identity = DeviceAlertNotification.alertIdentity(from: response.notification.request.content)
                // device acknowledgement can take a while
                Task { @MainActor in
                    let backgroundTask = DeviceAlertBackgroundTask()
                    backgroundTask.begin()
                    await manager.acknowledgeDeviceAlert(
                        recordIdentifier: recordIdentifier,
                        identity: identity
                    )
                    backgroundTask.end()
                    completion()
                }
            } else {
                // Opening the notification is an explicit request to see the alert
                manager.deviceAlertWasOpened(recordIdentifier: recordIdentifier)
                Task { await completion() }
            }
            return
        }

        if let actionRaw = response.notification.request.content.userInfo[NotificationAction.key] as? String,
           let action = NotificationAction(rawValue: actionRaw)
        {
            Task { @MainActor in manager.handleNotificationAction(action) }
        }
        Task { await completion() }
    }
}
