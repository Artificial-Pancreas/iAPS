import Combine
import Foundation
import HealthKit
import LibreTransmitter
import LoopKit
import LoopKitUI
import Swinject

public class AppGroupCGM: CGMManager {
    /// Keys the saved manager state: never change it.
    public static let managerIdentifier = "AppGroupCGM"

    public let pluginIdentifier = AppGroupCGM.managerIdentifier

    public static let localizedTitle = NSLocalizedString(
        "Shared App Group CGM",
        comment: "Title for the Shared App Group CGM option"
    )

    public var localizedTitle: String {
        AppGroupCGM.localizedTitle
    }

    public var glucoseDisplay: GlucoseDisplayable? { nil }

    public var cgmManagerStatus: CGMManagerStatus {
        .init(hasValidSensorSession: isOnboarded, device: nil)
    }

    public var isOnboarded: Bool {
        true
    }

    public var inSignalLoss: Bool { false }

    public var isInoperable: Bool { false }

    public let delegate = WeakSynchronizedDelegate<CGMManagerDelegate>()

    public var cgmManagerDelegate: CGMManagerDelegate? {
        get { delegate.delegate }
        set { delegate.delegate = newValue }
    }

    public var providesBLEHeartbeat: Bool {
        appGroupSource.deviceAddress != nil
    }

    public var managedDataInterval: TimeInterval?

    public var shouldSyncToRemoteService = false

    private let processQueue = DispatchQueue(label: "AppGroupCGM.processQueue")

    private let lockedState: Locked<AppGroupCGMState>

    public var state: AppGroupCGMState {
        lockedState.value
    }

    let appGroupSource = AppGroupSource()

    public init() {
        lockedState = Locked(AppGroupCGMState())
        updateTimer = DispatchTimer(timeInterval: 10, queue: processQueue)
        scheduleUpdateTimer()
    }

    public required init?(rawState: RawStateValue) {
        lockedState = Locked(AppGroupCGMState(rawValue: rawState))
        updateTimer = DispatchTimer(timeInterval: 10, queue: processQueue)
        scheduleUpdateTimer()
    }

    public var rawState: RawStateValue {
        state.rawValue
    }

    public func fetchNewDataIfNeeded(_ completion: @escaping (CGMReadingResult) -> Void) {
        completion(appGroupSource.fetch())
    }

    public var debugDescription: String {
        "## SharedAppGroupCGM\n"
    }

    public var appURL: URL? {
        appGroupSource.latestReadingFrom?.appURL
    }

    private let updateTimer: DispatchTimer

    func deleted() {
        appGroupSource.heartBeatDelegate = nil
    }

    private func scheduleUpdateTimer() {
        appGroupSource.heartBeatDelegate = HeartbeatRelay { [weak self] in self?.fireUpdate() }
        updateTimer.suspend()
        updateTimer.eventHandler = { [weak self] in
            guard let self = self else { return }
            self.fetchNewDataIfNeeded { result in
                guard case .newData = result else { return }
                self.delegate.notify { delegate in
                    await delegate?.cgmManager(self, hasNew: result)
                }
            }
        }
        updateTimer.resume()
        updateTimer.fire()
    }
}

extension AppGroupCGM {
    func fireUpdate() { updateTimer.fire() }
}

private final class HeartbeatRelay: AppGroupCGMHeartBeatDelegate, @unchecked Sendable {
    private let onHeartbeat: () -> Void
    init(onHeartbeat: @escaping () -> Void) { self.onHeartbeat = onHeartbeat }
    func heartbeat() { onHeartbeat() }
}

// MARK: - AlertResponder implementation

public extension AppGroupCGM {
    func acknowledgeAlert(alertIdentifier _: Alert.AlertIdentifier) async throws {}
}

// MARK: - AlertSoundVendor implementation

public extension AppGroupCGM {
    func getSoundBaseURL() -> URL? { nil }
    func getSounds() -> [Alert.Sound] { [] }
}

// ----------------------------------------

public struct AppGroupCGMState: RawRepresentable, Equatable {
    public typealias RawValue = CGMManager.RawStateValue

    init() {}

    public init(rawValue _: RawValue) {}

    public var rawValue: RawValue {
        let rawValue: RawValue = [:]
        return rawValue
    }
}
