import LoopKitUI
import SwiftMessages
import SwiftUI
import Swinject
import UIKit

extension Main {
    final class StateModel: BaseStateModel<Provider> {
        @Injected() var broadcaster: Broadcaster!
        @Injected() private var appCoordinator: AppCoordinator!
        @Injected() private var deviceAlertManager: DeviceAlertManager!

        private var alertCardMenus: [String: DeviceAlertCardMenu] = [:]

        private var alertCardIdentifiers: [AlertIdentity: String] = [:]
        private var alertCardCounter: UInt64 = 0

        private(set) var modal: Modal?
        @Published var isModalPresented = false
        @Published var isSecondaryModalPresented = false
        @Published var secondaryModalView: AnyView? = nil
        @Published var lightMode = LightMode.auto
        @Published var shouldPreventModalDismiss = false

        override func subscribe() {
            lightMode = settingsManager.settings.lightMode

            router.mainModalScreen
                .map { $0?.modal(resolver: self.resolver) }
                .removeDuplicates { $0?.id == $1?.id }
                .receive(on: DispatchQueue.main)
                .sink { modal in
                    // Keep the last modal on dismissal: the sheet content can be evaluated
                    // again while the sheet is going away.
                    if let modal { self.modal = modal }
                    self.isModalPresented = modal != nil
                }
                .store(in: &lifetime)

            $isModalPresented
                .filter { !$0 }
                .sink { _ in
                    self.router.mainModalScreen.send(nil)
                }
                .store(in: &lifetime)

            router.alertMessage
                .receive(on: DispatchQueue.main)
                .sink { [weak self] message in
                    self?.alertMessageReceived(message)
                }
                .store(in: &lifetime)

            appCoordinator.alertMessages
                .receive(on: DispatchQueue.main)
                .sink { [weak self] message in
                    switch message {
                    case let .show(content): self?.alertMessageReceived(content)
                    case let .dismiss(identity): self?.alertDismissed(identity)
                    }
                }
                .store(in: &lifetime)

            router.mainSecondaryModalView
                .receive(on: DispatchQueue.main)
                .sink { view in
                    self.secondaryModalView = view
                    self.isSecondaryModalPresented = view != nil
                }
                .store(in: &lifetime)

            $isSecondaryModalPresented
                .removeDuplicates()
                .filter { !$0 }
                .sink { _ in
                    self.router.mainSecondaryModalView.send(nil)
                }
                .store(in: &lifetime)

            broadcaster.register(SettingsObserver.self, observer: self)

            appCoordinator.setAlertPresentationReady()
        }

        private func acknowledgeAlert(for message: MessageContent) {
            guard let identity = message.alertIdentity else { return }
            if let messageIdentifier = alertCardIdentifiers.removeValue(forKey: identity) {
                alertCardMenus[messageIdentifier] = nil
            }
            deviceAlertManager.alertCardDismissed(identity)
            let deviceManager = provider.deviceManager
            Task { await deviceManager?.acknowledgeDeviceAlert(identity, recordIdentifier: nil) }
        }

        /// The alert is over - retracted by the device, or acknowledged somewhere else
        private func alertDismissed(_ identity: AlertIdentity) {
            guard let messageIdentifier = alertCardIdentifiers.removeValue(forKey: identity) else { return }
            alertCardMenus[messageIdentifier] = nil
            SwiftMessages.hide(id: messageIdentifier)
        }

        private func dismissAllAlerts(from managerIdentifier: String) {
            warning(.deviceManager, "User dismissed all alerts of '\(managerIdentifier)' from the alert card")
            deviceAlertManager.retractAllAlerts(managerIdentifier: managerIdentifier)
        }

        private func deviceName(for managerIdentifier: String) -> String {
            if let pump = provider.deviceManager.pumpManager, pump.pluginIdentifier == managerIdentifier {
                return pump.localizedTitle
            }
            if let cgm = provider.deviceManager.cgmManager, cgm.pluginIdentifier == managerIdentifier {
                return cgm.localizedTitle
            }
            return managerIdentifier
        }

        private func alertMessageReceived(_ message: MessageContent) {
            var config = SwiftMessages.defaultConfig
            let view = MessageView.viewFromNib(layout: .cardView)

            let titleContent: String
            /// What the card's button - and, for a device alert, the card itself - does when tapped.
            var acknowledgeAction: (() -> Void)?

            view.configureContent(
                title: "title",
                body: NSLocalizedString(message.content, comment: "Info message"),
                iconImage: nil,
                iconText: nil,
                buttonImage: nil,
                buttonTitle: nil,
                buttonTapHandler: nil
            )

            // Not SwiftMessages' `.warning` / `.error` themes: those put white text on a light amber (1.6:1)
            // and a light red (3.6:1). Same layout and icons, but palette fills with AA-contrast text, and a
            // card that follows dark mode for info (the nib's card is a fixed white with black text).
            switch message.type {
            case .info:
                view.backgroundView.backgroundColor = .secondarySystemGroupedBackground
                view.titleLabel?.textColor = .label
                view.bodyLabel?.textColor = .label
                config.duration = .automatic

                titleContent = NSLocalizedString("Info", comment: "Info title")
            case .warning:
                view.configureTheme(
                    backgroundColor: UIColor(resource: .loopYellow),
                    foregroundColor: .black,
                    iconImage: Icon.warningSubtle.image
                )
                config.duration = .forever
                view.button?.setImage(Icon.warningSubtle.image, for: .normal)
                titleContent = NSLocalizedString("Warning", comment: "Warning title")
                acknowledgeAction = { [weak self] in
                    SwiftMessages.hide()
                    self?.acknowledgeAlert(for: message)
                }
            case .errorPump:
                view.configureTheme(
                    backgroundColor: UIColor(resource: .darkRed),
                    foregroundColor: .white,
                    iconImage: Icon.errorSubtle.image
                )
                config.duration = .forever
                view.button?.setImage(Icon.errorSubtle.image, for: .normal)
                titleContent = NSLocalizedString("Error", comment: "Error title")
                acknowledgeAction = { [weak self] in
                    SwiftMessages.hide()
                    guard let self else { return }
                    self.acknowledgeAlert(for: message)
                    // display the pump configuration immediatly
                    if let pump = self.provider.deviceManager.pumpManager
                    {
                        let view = PumpConfig.PumpSettingsView(
                            pumpManager: pump,
                            deviceManager: self.provider.deviceManager,
                            completionDelegate: self
                        ).asAny()
                        self.router.mainSecondaryModalView.send(view)
                    }
                }
            }

            view.buttonTapHandler = acknowledgeAction.map { action in { _ in action() } }

            view.titleLabel?.text = titleContent
            config.dimMode = .gray(interactive: true)
            if let identity = message.alertIdentity {
                if let replaced = alertCardIdentifiers[identity] {
                    alertCardMenus[replaced] = nil
                    SwiftMessages.hide(id: replaced)
                }
                alertCardCounter &+= 1
                let messageIdentifier =
                    "device-alert:\(identity.managerIdentifier).\(identity.alertIdentifier)#\(alertCardCounter)"
                alertCardIdentifiers[identity] = messageIdentifier
                view.id = messageIdentifier
                view.button?.setImage(nil, for: .normal)
                view.button?.setTitle(
                    message.acknowledgeButtonLabel ?? NSLocalizedString("OK", comment: "Acknowledge a device alert"),
                    for: .normal
                )
                view.tapHandler = acknowledgeAction.map { action in { _ in action() } }

                config.dimMode = .gray(interactive: false)
                config.interactiveHide = false

                let menu = DeviceAlertCardMenu(
                    identity: identity,
                    deviceName: deviceName(for: identity.managerIdentifier),
                    dismissAll: { [weak self] managerIdentifier in
                        self?.dismissAllAlerts(from: managerIdentifier)
                    }
                )
                alertCardMenus[messageIdentifier] = menu
                view.addInteraction(UIContextMenuInteraction(delegate: menu))
            }

            SwiftMessages.show(config: config, view: view)
        }
    }
}

/// The long-press menu on a device alert's card. The card is SwiftMessages' UIKit `MessageView`, not a
/// SwiftUI view, so this is a `UIContextMenuInteraction` rather than `.contextMenu` - and a context
/// menu rather than an action sheet, which would need a view controller to present from inside
/// SwiftMessages' own window.
private final class DeviceAlertCardMenu: NSObject, UIContextMenuInteractionDelegate {
    private let identity: AlertIdentity
    private let deviceName: String
    private let dismissAll: (String) -> Void

    // Created from a Combine sink that runs on the main queue but is not statically main-actor isolated.
    nonisolated init(identity: AlertIdentity, deviceName: String, dismissAll: @escaping (String) -> Void) {
        self.identity = identity
        self.deviceName = deviceName
        self.dismissAll = dismissAll
    }

    func contextMenuInteraction(
        _: UIContextMenuInteraction,
        configurationForMenuAtLocation _: CGPoint
    ) -> UIContextMenuConfiguration? {
        UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [identity, deviceName, dismissAll] _ in
            let confirm = UIAction(
                title: NSLocalizedString("Dismiss", comment: "Confirm dismissing all alerts of a device"),
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { _ in
                dismissAll(identity.managerIdentifier)
            }
            // The confirmation step: the destructive action only appears once this is opened.
            let confirmation = UIMenu(
                title: NSLocalizedString(
                    "Dismiss all alerts from this device?",
                    comment: "Confirmation for dismissing all alerts of a device"
                ),
                options: .destructive,
                children: [confirm]
            )
            return UIMenu(
                title: String(
                    format: NSLocalizedString(
                        "Dismiss all alerts from %@",
                        comment: "Long-press menu on a device alert card"
                    ),
                    deviceName
                ),
                subtitle: NSLocalizedString(
                    "Clears these alerts on the phone only. The device is not told, and may keep alarming until it is reset or reconnected.",
                    comment: "Explanation of dismissing all alerts of a device"
                ),
                children: [confirmation]
            )
        }
    }
}

extension Main.StateModel: CompletionDelegate {
    func completionNotifyingDidComplete(_: CompletionNotifying) {
        // close the window
        router.mainSecondaryModalView.send(nil)
    }
}

extension Main.StateModel: SettingsObserver {
    func settingsDidChange(_: FreeAPSSettings) {
        lightMode = settingsManager.settings.lightMode
    }
}
