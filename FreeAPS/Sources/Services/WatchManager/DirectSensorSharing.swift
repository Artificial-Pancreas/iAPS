import Combine
import Foundation
import G7SensorKit
import Swinject
import WatchConnectivity

// The watch reads the phone's Dexcom sensor itself, beside the phone: the phone's side. It hands the watch the sensor's
// name and pairing code and hears back how the watch gets on. Both are secrets: they go to the watch only with
// `sendMessage`, and are never logged, stored here or put into error text.

/// The phone's sensor, as its driver exports it. Secret: it prints as "redacted".
struct DirectSensorExport: Equatable, Sendable {
    var sensorName: String?
    var code: String?
    var activatedAt: Date?
}

extension DirectSensorExport: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "redacted" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [:], displayStyle: .struct) }
}

/// The phone's CGM, as this feature needs it.
@MainActor protocol DirectSensorSource: AnyObject {
    /// nil: the active CGM is not one whose sensor can be read on the watch
    var export: DirectSensorExport? { get }
    /// the driver's own copy of the setting
    func setSharing(_ enabled: Bool)
    var onChange: (@MainActor() -> Void)? { get set }
}

/// The watch app.
@MainActor protocol DirectSensorLink {
    var isReachable: Bool { get }
    func send(_ command: DirectSensorCommand, timeout: TimeInterval) async throws -> DirectSensorStatus
    /// Delivered later also while the watch is away; refuses a command with a configuration.
    /// - Returns: false when it was not queued
    func queue(_ command: DirectSensorCommand) -> Bool
}

enum DirectSensorLinkError: Error, Equatable {
    case notReachable
    case encodingFailed
    case timedOut
    /// no status in the reply that this app can read: a watch app of another version
    case unreadableReply
    case failed
}

/// The user's setting, what the watch should do because of it, and what the watch answered.
@MainActor final class DirectSensorSharing: ObservableObject {
    static let shared = DirectSensorSharing()

    /// a command goes directly at most this often until the watch confirms it
    static let resendInterval: TimeInterval = .minutes(1)
    private static let sendTimeout: TimeInterval = 10

    enum Delivery: Equatable {
        case notNeeded
        case pending
        case acknowledged(Date)
        case watchAppTooOld
    }

    private enum Key {
        static let enabled = "directSensor.enabled"
        static let seq = "directSensor.seq"
        /// whether the command `seq` was an "on"
        static let sentOn = "directSensor.sentOn"
        static let ackedSeq = "directSensor.ackedSeq"
        static let ackedAt = "directSensor.ackedAt"
        static let lastStatus = "directSensor.lastStatus"
    }

    /// the user's setting, off by default
    @Published private(set) var isEnabled: Bool
    /// the active CGM's sensor can be read on the watch
    @Published private(set) var isOffered = false
    @Published private(set) var desired: DirectSensorPhoneRules.Desired = .off(.settingOff)
    /// the watch's last answer, kept across launches
    @Published private(set) var watchStatus: DirectSensorStatus?
    @Published private(set) var delivery: Delivery = .notNeeded

    private let defaults: UserDefaults
    private let now: () -> Date
    private var source: DirectSensorSource?
    private var link: DirectSensorLink
    private var cgmChanges: AnyCancellable?

    private var seq: Int
    /// the decision the command `seq` was made from, with the configuration; nil since launch until the first one
    private var sent: DirectSensorPhoneRules.Decision?
    /// when the command `seq` last went directly
    private var sentAt: Date?
    /// The watch confirmed the "on" before this launch, with the same content as far as this side knows: it is asked,
    /// without the code, whether it still has it.
    private var needsConfirmation = false
    /// The user switched it on in this launch and the watch has not confirmed an "on" since: the command says so.
    private var isSwitchedOn = false
    /// the "off" handed to the system's queue
    private var queuedSeq: Int?
    /// when the watch was last asked in place of a command
    private var askedAt: Date?
    private var retry: Task<Void, Never>?

    init(
        defaults: UserDefaults = .standard,
        source: DirectSensorSource? = nil,
        link: DirectSensorLink? = nil,
        now: @escaping () -> Date = Date.init
    ) {
        self.defaults = defaults
        self.now = now
        self.link = link ?? WCSessionDirectSensorLink()
        isEnabled = defaults.bool(forKey: Key.enabled)
        seq = defaults.integer(forKey: Key.seq)
        watchStatus = defaults.data(forKey: Key.lastStatus)
            .flatMap { try? JSONDecoder().decode(DirectSensorStatus.self, from: $0) }
        if let source { attach(source) }
    }

    /// Once the phone's devices are restored: before, a missing CGM would read as a removed one.
    func start(resolver: Resolver) {
        guard source == nil, let deviceDataManager = resolver.resolve(DeviceDataManager.self) else { return }
        attach(G7DirectSensorSource(deviceDataManager: deviceDataManager))
        cgmChanges = resolver.resolve(AppCoordinator.self)?.cgmInfo
            .map { _ in () }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                MainActor.assumeIsolated { self?.evaluate() }
            }
    }

    private func attach(_ source: DirectSensorSource) {
        self.source = source
        source.onChange = { [weak self] in self?.evaluate() }
        // where the command from before this launch stands; an "on" the watch has not confirmed is made anew
        if let acknowledgedAt {
            delivery = .acknowledged(acknowledgedAt)
            needsConfirmation = defaults.bool(forKey: Key.sentOn)
        } else if seq > 0, !defaults.bool(forKey: Key.sentOn) {
            delivery = .pending
        }
        evaluate()
    }

    private var acknowledgedAt: Date? {
        guard seq > 0, defaults.integer(forKey: Key.ackedSeq) == seq else { return nil }
        return defaults.object(forKey: Key.ackedAt) as? Date
    }

    // MARK: - The setting

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        defaults.set(enabled, forKey: Key.enabled)
        isSwitchedOn = enabled
        evaluate()
    }

    // MARK: - What the watch should do

    /// Works out what the watch should do and sends what it has not confirmed.
    func evaluate() {
        guard let source else { return }
        let export = source.export
        if isOffered != (export != nil) { isOffered = export != nil }
        if export != nil { source.setSharing(isEnabled) }

        let decision = DirectSensorPhoneRules.decision(
            enabled: isEnabled,
            isSupported: export != nil,
            sensorName: export?.sensorName,
            code: export?.code,
            activatedAt: export?.activatedAt
        )
        if desired != decision.desired { desired = decision.desired }
        let changed: Bool
        if sent != nil {
            changed = DirectSensorPhoneRules.changes(decision, from: sent)
        } else if decision.configuration == nil {
            // the first look since launch: an "on" sent before is taken back
            changed = defaults.bool(forKey: Key.sentOn)
        } else {
            // and one the watch confirmed stands, so the code does not travel again
            changed = !needsConfirmation
        }
        if changed {
            take(decision)
        } else if sent == nil || decision.configuration == nil {
            sent = decision
        }
        sendPending()
    }

    /// A new command for `decision`, above every number either side has seen.
    private func take(_ decision: DirectSensorPhoneRules.Decision) {
        seq = DirectSensorPhoneRules.nextSeq(last: max(seq, watchStatus?.seq ?? 0), now: now())
        sent = decision
        sentAt = nil
        needsConfirmation = false
        defaults.set(seq, forKey: Key.seq)
        defaults.set(decision.configuration != nil, forKey: Key.sentOn)
        if delivery != .pending { delivery = .pending }
        debug(.service, "Dexcom on the watch: \(decision.configuration == nil ? "off" : "on"), command \(seq)")
    }

    private func sendPending() {
        guard let sent else { return }
        if let configuration = sent.configuration {
            switch delivery {
            case .pending:
                sendOn(configuration)
            case .watchAppTooOld:
                // asked without the code until it answers
                ask()
            case .acknowledged:
                if needsConfirmation { ask() }
            case .notNeeded:
                return
            }
        } else if delivery == .pending {
            sendOff()
        }
    }

    private func ask() {
        guard link.isReachable, isDue(askedAt) else { return }
        askedAt = now()
        Task { await requestStatus() }
    }

    private func isDue(_ last: Date?) -> Bool {
        guard let last else { return true }
        return now().timeIntervalSince(last) >= Self.resendInterval
    }

    /// Only by a direct message, while the watch has not confirmed it.
    private func sendOn(_ configuration: DirectSensorConfiguration) {
        sendDirectly(.on(seq: seq, configuration, switchedOn: isSwitchedOn))
    }

    /// Queued once, so it arrives also at a watch that is away now, and sent directly to one that is not: the queue can
    /// take long.
    private func sendOff() {
        let command = DirectSensorCommand.off(seq: seq)
        if queuedSeq != seq, link.queue(command) { queuedSeq = seq }
        sendDirectly(command)
    }

    private func sendDirectly(_ command: DirectSensorCommand) {
        guard link.isReachable else { return }
        scheduleRetry()
        guard isDue(sentAt) else { return }
        sentAt = now()
        deliver(command)
    }

    private func deliver(_ command: DirectSensorCommand) {
        Task {
            do {
                handle(try await link.send(command, timeout: Self.sendTimeout))
            } catch DirectSensorLinkError.unreadableReply {
                watchDidNotUnderstand(command)
            } catch {
                // stays pending
            }
        }
    }

    private func watchDidNotUnderstand(_ command: DirectSensorCommand) {
        guard command.seq == seq, let sent else { return }
        // a watch app that does not know the command reads no sensor: nothing to switch off
        let outcome: Delivery = sent.configuration == nil ? .notNeeded : .watchAppTooOld
        if delivery != outcome { delivery = outcome }
    }

    /// The watch can stay reachable without an answer, with nothing else to start the next try.
    private func scheduleRetry() {
        guard retry == nil else { return }
        retry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((Self.resendInterval + 1) * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.retry = nil
            self.sendPending()
        }
    }

    // MARK: - What the watch answers

    /// Asks the watch how it gets on, without the sensor's code; an answer to an older command makes the current one
    /// pending again.
    /// - Returns: nil when the watch was not reached
    @discardableResult func requestStatus(timeout: TimeInterval = 10) async -> DirectSensorStatus? {
        let query = DirectSensorCommand.statusQuery(seq: seq)
        do {
            let status = try await link.send(query, timeout: timeout)
            handle(status)
            return status
        } catch DirectSensorLinkError.unreadableReply {
            watchDidNotUnderstand(query)
        } catch {
            // the last answer stays
        }
        return nil
    }

    /// - Parameter queued: it waited in the system's queue, and a newer one may have come before it
    func handle(_ status: DirectSensorStatus, queued: Bool = false) {
        if queued, let last = watchStatus, status.seq < last.seq { return }
        if !queued { needsConfirmation = false }
        if watchStatus != status {
            watchStatus = status
            defaults.set(try? JSONEncoder().encode(status), forKey: Key.lastStatus)
        }
        guard let sent else { return }

        if status.seq == seq {
            if sent.configuration != nil { isSwitchedOn = false }
            if case .acknowledged = delivery { return }
            guard seq > 0 else { return }
            retry?.cancel()
            retry = nil
            let at = now()
            defaults.set(seq, forKey: Key.ackedSeq)
            defaults.set(at, forKey: Key.ackedAt)
            delivery = .acknowledged(at)
            return
        }
        if sent.configuration != nil {
            // a number above ours is another installation's: only a higher one is taken
            if status.seq > seq { take(sent) }
            if delivery != .pending { delivery = .pending }
            sendPending()
        } else if status.state != .off, status.seq > seq {
            // reading for a phone app that no longer knows of it
            take(sent)
            sendPending()
        }
    }

    /// the watch applied the current "on" and is neither stopped nor off
    var isActiveOnWatch: Bool { Self.isActive(desired: desired, seq: seq, status: watchStatus) }

    static func isActive(desired: DirectSensorPhoneRules.Desired, seq: Int, status: DirectSensorStatus?) -> Bool {
        guard desired == .on, let status, status.seq == seq else { return false }
        return status.state != .off && status.state != .stopped
    }

    /// `statusText` is the watch's stop, not what the phone still waits for.
    var isStopShown: Bool {
        guard desired == .on, watchStatus?.state == .stopped, case .acknowledged = delivery else { return false }
        return true
    }

    /// One line: why it is off, how far the command got, or how the watch gets on.
    func statusText(now: Date) -> String {
        if case let .off(reason) = desired, reason != .settingOff { return reason.text }
        switch delivery {
        case .pending: return desired == .on ? "Waiting for the watch: open iAPS on it" : "Off; the watch has not confirmed yet"
        case .watchAppTooOld: return "Update iAPS on the watch"
        case .acknowledged,
             .notNeeded:
            guard desired == .on else { return DirectSensorPhoneRules.Off.settingOff.text }
            return watchStatus?.aged(now: now).text ?? "Waiting for the watch: open iAPS on it"
        }
    }

    // MARK: - From the relay

    func sessionActivated() {
        evaluate()
    }

    func reachabilityChanged(_ reachable: Bool) {
        guard reachable else { return }
        evaluate()
    }
}

/// For `WatchSessionDelegate`, on WatchConnectivity's queue.
enum DirectSensorRelay {
    /// - Parameter queued: it came from the system's queue, not as a direct message
    /// - Returns: true when the message was the watch's status, also one that cannot be read
    static func receive(_ message: [String: Any], reply: (([String: Any]) -> Void)?, queued: Bool = false) -> Bool {
        guard message[DirectSensorStatus.transferKey] != nil else { return false }
        reply?([:])
        guard let status = DirectSensorStatus.decoded(fromMessage: message) else { return true }
        onMain {
            $0.handle(status, queued: queued)
            $0.evaluate()
        }
        return true
    }

    static func sessionActivated() {
        onMain { $0.sessionActivated() }
    }

    static func reachabilityChanged(_ reachable: Bool) {
        onMain { $0.reachabilityChanged(reachable) }
    }

    /// in delivery order, which separate tasks would not keep
    private static func onMain(_ action: @escaping @MainActor @Sendable(DirectSensorSharing) -> Void) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated { action(.shared) }
        }
    }
}

/// The active CGM, when it is the Dexcom driver's: the one manager several controllers can use at once
/// (`ShareableDeviceControl`), and the one the watch app has too. It reads every sensor of the G7 family.
@MainActor private final class G7DirectSensorSource: DirectSensorSource {
    var onChange: (@MainActor() -> Void)?

    private let deviceDataManager: DeviceDataManager
    private lazy var observer = G7DirectSensorObserver(owner: self)
    private weak var observed: G7CGMManager?

    init(deviceDataManager: DeviceDataManager) {
        self.deviceDataManager = deviceDataManager
    }

    /// The manager of now, observed from the first look at it.
    private var manager: G7CGMManager? {
        let manager = deviceDataManager.activeCGMManager() as? G7CGMManager
        if manager !== observed {
            observed?.removeStateObserver(observer)
            manager?.addStateObserver(observer, queue: .main)
            observed = manager
        }
        return manager
    }

    var export: DirectSensorExport? {
        manager.map {
            let state = $0.state
            return DirectSensorExport(sensorName: state.sensorID, code: state.pairingCode, activatedAt: state.activatedAt)
        }
    }

    func setSharing(_ enabled: Bool) {
        manager?.setWatchDirectReadEnabled(enabled)
    }
}

/// The driver calls it on the queue it was added with, outside any actor. The state it is given is not looked at.
private final class G7DirectSensorObserver: G7StateObserver, @unchecked Sendable {
    private weak var owner: G7DirectSensorSource?

    @MainActor init(owner: G7DirectSensorSource) {
        self.owner = owner
    }

    func g7StateDidUpdate(_: G7CGMManagerState?) {
        changed()
    }

    func g7ConnectionStatusDidChange() {}

    private func changed() {
        Task { @MainActor in owner?.onChange?() }
    }
}

/// `WCSession.default`, the session `BaseWatchManager` activates.
@MainActor private struct WCSessionDirectSensorLink: DirectSensorLink {
    var isReachable: Bool {
        guard WCSession.isSupported() else { return false }
        let session = WCSession.default
        return session.activationState == .activated && session.isWatchAppInstalled && session.isReachable
    }

    func send(_ command: DirectSensorCommand, timeout: TimeInterval) async throws -> DirectSensorStatus {
        guard let message = command.message() else { throw DirectSensorLinkError.encodingFailed }
        guard isReachable else { throw DirectSensorLinkError.notReachable }
        let pending = DirectSensorPendingReply()
        return try await withCheckedThrowingContinuation { continuation in
            pending.set(continuation)
            Self.deliver(message, to: pending, timeout: timeout)
        }
    }

    /// Nonisolated, so the handlers are not main-actor closures: WatchConnectivity calls them on its own queue.
    private nonisolated static func deliver(
        _ message: [String: Any],
        to pending: DirectSensorPendingReply,
        timeout: TimeInterval
    ) {
        WCSession.default.sendMessage(message, replyHandler: { reply in
            if let status = DirectSensorStatus.decoded(fromMessage: reply) {
                pending.finish(.success(status))
            } else {
                pending.finish(.failure(DirectSensorLinkError.unreadableReply))
            }
        }, errorHandler: { _ in
            pending.finish(.failure(DirectSensorLinkError.failed))
        })
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
            pending.finish(.failure(DirectSensorLinkError.timedOut))
        }
    }

    func queue(_ command: DirectSensorCommand) -> Bool {
        guard command.configuration == nil, WCSession.isSupported(), let message = command.message() else { return false }
        let session = WCSession.default
        guard session.activationState == .activated, session.isWatchAppInstalled else { return false }
        session.transferUserInfo(message)
        return true
    }
}

/// Resumes its continuation once: with the reply, the send error or the timeout, whichever comes first.
private final class DirectSensorPendingReply: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<DirectSensorStatus, Error>?

    func set(_ continuation: CheckedContinuation<DirectSensorStatus, Error>) {
        lock.withLock { self.continuation = continuation }
    }

    func finish(_ result: Result<DirectSensorStatus, Error>) {
        let continuation = lock.withLock { () -> CheckedContinuation<DirectSensorStatus, Error>? in
            defer { self.continuation = nil }
            return self.continuation
        }
        continuation?.resume(with: result)
    }
}
