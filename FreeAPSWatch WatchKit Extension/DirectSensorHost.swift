import Foundation
import Security
import WatchConnectivity
#if canImport(G7SensorKit)
    import G7SensorKit
    import HealthKit
    import LoopKit
#endif

// The watch reads the phone's Dexcom sensor itself. `DirectSensorWatchMachine` decides; this host runs its effects: the
// sensor's configuration and the driver's saved state in the Keychain (both secret), the decisions' state and the event
// names in user defaults (no secret, no glucose), the readings in the App Group file.

/// What the screens draw.
struct DirectSensorDisplayState: Equatable, Sendable {
    var status: DirectSensorStatus
    var series: DirectSensorSeries?
}

/// Never on the main actor. Everything runs on one serial queue; what other threads read is behind a lock.
///
/// The driver makes its Bluetooth central with its manager, under a fixed restore identifier, and a process can have
/// only one. So at most one manager exists for the life of the process: it is parked and given another sensor, never
/// released.
final class DirectSensorHost: @unchecked Sendable {
    static let shared = DirectSensorHost()

    private static let eventsKey = "directSensor.events"
    private static let keptEvents = 80
    /// how long a Bluetooth wake waits for a reading
    private static let wakeTimeout: TimeInterval = 25

    private struct Published {
        var state = DirectSensorWatchState()
        var series = DirectSensorSeries()
        var events: [DirectSensorEventLine] = []
        /// a manager exists and is not parked
        var isReading = false
    }

    private let queue = DispatchQueue(label: "iAPS.directSensor", qos: .userInitiated)
    private let defaults = UserDefaults.standard
    private let lock = NSLock()
    /// written on the queue, read anywhere
    private var published = Published()
    private var displaySink: (@Sendable(DirectSensorDisplayState) -> Void)?

    // MARK: On the queue only

    private lazy var kit = DirectSensorKit(host: self)
    private var isFront = false
    /// the Keychain's copy, also when it could not be written
    private var configuration: DirectSensorConfiguration?
    private var savedManagerState: Data?
    private var wakes: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var displayed: DirectSensorDisplayState?
    /// what the readings' file holds; nil while the reader is off
    private var storedSeries: DirectSensorSeries?
    /// what the phone was told last
    private var told: DirectSensorStatus?

    /// What was kept is there before the first message or wake can be handled, whichever comes first.
    private init() {
        published.state = defaults.data(forKey: DirectSensorWatchState.defaultsKey)
            .flatMap { try? JSONDecoder().decode(DirectSensorWatchState.self, from: $0) } ?? DirectSensorWatchState()
        published.events = defaults.data(forKey: Self.eventsKey)
            .flatMap { try? JSONDecoder().decode([DirectSensorEventLine].self, from: $0) } ?? []
        // off keeps none
        if published.state.mode != .off {
            storedSeries = DirectSensorStore.read()
            published.series = storedSeries ?? DirectSensorSeries()
        }
    }

    // MARK: Read from any thread

    var status: DirectSensorStatus {
        lock.withLock {
            DirectSensorWatchMachine.status(
                published.state,
                searching: published.isReading,
                events: published.events,
                now: Date()
            )
        }
    }

    /// Called on the host's queue with every change of what the screens draw.
    var onDisplay: (@Sendable(DirectSensorDisplayState) -> Void)? {
        get { lock.withLock { displaySink } }
        set { lock.withLock { displaySink = newValue } }
    }

    // MARK: From the app

    /// At every launch, before the app's init returns and before the phone's session is up: a launch by Bluetooth hands
    /// the link to a manager that exists, and the phone's commands find it.
    func launched() {
        queue.sync {
            if published.state.reads {
                run(.launched(saved: savedState(), hasConfiguration: hasConfiguration, at: Date()))
            }
            storeReadings()
            kickManager()
            display()
        }
    }

    /// - Parameter background: the app left the screen. Neither active nor in the background is a dimmed app or one under
    ///   a system prompt, such as the sensor's pairing request: that changes nothing.
    func appPhaseChanged(active: Bool, background: Bool) {
        queue.async { [self] in
            let cameToFront = active && !isFront
            isFront = active
            if background, published.isReading { run(.leftFront(hasKey: kit.hasKey)) }
            guard cameToFront else { return }
            if published.state.reads || published.state.mode == .stopped {
                run(.cameToFront(
                    saved: kit.exists ? .absent : savedState(),
                    hasConfiguration: hasConfiguration,
                    built: kit.exists,
                    parked: kit.isParked,
                    at: Date()
                ))
            }
            kickManager()
            display()
            sendStatus()
        }
    }

    /// The user asks for another try after a stop.
    func tryAgain() {
        queue.async { [self] in
            guard status.canTryAgain else { return }
            record(.tryAgain)
            run(.tryAgain(hasConfiguration: hasConfiguration, built: kit.exists, front: isFront))
            display()
        }
    }

    /// The watch can be reached again, or the session is up: the phone hears where the watch stands.
    func phoneReachable() {
        queue.async { self.sendStatus() }
    }

    /// The front and every background wake: the driver looks for its sensor again, or stays quiet when it must.
    func kick() {
        queue.async { self.kickManager() }
    }

    /// A wake by Bluetooth: `kick()`, then waits for the next delivery, at most `wakeTimeout`; at once when nothing reads.
    func bluetoothWake() async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async { [self] in
                    guard published.isReading else {
                        kickManager()
                        continuation.resume()
                        return
                    }
                    record(.bluetoothWake)
                    wakes[id] = continuation
                    kickManager()
                    queue.asyncAfter(deadline: .now() + Self.wakeTimeout) { self.endWake(id) }
                }
            }
        } onCancel: {
            queue.async { self.endWake(id) }
        }
    }

    // MARK: Commands

    /// Answered before it returns.
    /// - Returns: true when the message was a direct sensor command, also one that cannot be read
    func receive(_ message: [String: Any], reply: (([String: Any]) -> Void)?) -> Bool {
        guard message[DirectSensorCommand.transferKey] != nil else { return false }
        guard let command = DirectSensorCommand.decoded(fromMessage: message) else {
            reply?([:])
            return true
        }
        if !command.isQuery {
            queue.sync { apply(command, isAnswered: reply != nil) }
        }
        reply?(status.message() ?? [:])
        return true
    }

    private func apply(_ command: DirectSensorCommand, isAnswered: Bool) {
        let state = published.state
        guard command.seq >= state.seq else {
            record(.commandStale)
            return
        }
        guard command.seq > state.seq else { return }

        var sameAsStored = false
        if let sent = command.configuration {
            switch loadConfiguration() {
            // not applied, so the phone sends it again: taken for another sensor, it would lose the key
            case .unreadable: return
            case .absent: break
            case let .configuration(stored): sameAsStored = stored.isSameSensor(as: sent)
            }
        }
        record(command.enabled ? .commandOn : .commandOff)
        run(
            .command(
                seq: command.seq,
                enabled: command.enabled,
                switchedOn: command.switchedOn == true,
                sameAsStored: sameAsStored,
                sameAsRefused: isRefusedSensor(command.configuration),
                built: kit.exists,
                front: isFront
            ),
            sent: command.configuration,
            isAnswered: isAnswered
        )
        if published.state.mode == .on, !published.isReading { record(.waitingForFront) }
        display()
    }

    private func isRefusedSensor(_ sent: DirectSensorConfiguration?) -> Bool {
        guard let sent, published.state.rejections > 0 else { return false }
        switch DirectSensorKeychain.load(.refusedSensor) {
        case .absent: return false
        case .unreadable: return true
        case let .data(name): return name == Data(sent.sensorName.utf8)
        }
    }

    // MARK: Decisions

    /// - Parameter sent: the configuration of the command being applied
    private func run(_ event: DirectSensorWatchEvent, sent: DirectSensorConfiguration? = nil, isAnswered: Bool = false) {
        dispatchPrecondition(condition: .onQueue(queue))
        let before = published.state
        var state = before
        let effects = DirectSensorWatchMachine.reduce(&state, event)
        // before the state that says it is there
        if effects.contains(.storeConfiguration), let sent { store(sent) }
        if state != before {
            lock.withLock { published.state = state }
            if let data = try? JSONEncoder().encode(state) {
                defaults.set(data, forKey: DirectSensorWatchState.defaultsKey)
            }
        }
        let hasStopped = state.mode == .stopped && before.mode != .stopped
        if hasStopped { record(.stopped) }
        for effect in effects {
            perform(effect)
        }
        guard effects.contains(.tellPhone) else { return }
        if isAnswered { told = status } else { sendStatus() }
        display()
        if hasStopped || (before.mode == .stopped && state.mode != .stopped) { queueStatus() }
    }

    private func perform(_ effect: DirectSensorWatchEffect) {
        switch effect {
        case .storeConfiguration,
             .tellPhone:
            break
        case .deleteConfiguration:
            configuration = nil
            DirectSensorKeychain.delete(.configuration)
        case .deleteManagerState:
            savedManagerState = nil
            DirectSensorKeychain.delete(.managerState)
        case .clearReadings:
            lock.withLock { published.series = DirectSensorSeries() }
            storeReadings()
        case .build:
            guard case let .configuration(configuration) = loadConfiguration(), kit.build(configuration) else { return }
            record(.built)
            started()
        case .restore:
            guard case let .data(data) = DirectSensorKeychain.load(.managerState),
                  let raw = Self.propertyList(data), kit.restore(raw)
            else { return }
            savedManagerState = data
            record(.restored)
            started()
        case .adopt:
            guard case let .configuration(configuration) = loadConfiguration(), kit.adopt(configuration) else { return }
            record(.adopted)
            started()
        case .park:
            guard kit.exists, !kit.isParked else { return }
            updateReading(false)
            kit.park()
            record(.parked)
            endWakes()
        case .markRefusedSensor:
            guard case let .configuration(configuration) = loadConfiguration() else { return }
            _ = DirectSensorKeychain.save(Data(configuration.sensorName.utf8), .refusedSensor)
        case .clearRefusedSensor:
            DirectSensorKeychain.delete(.refusedSensor)
        }
    }

    private func started() {
        updateReading(true)
        // not within a launch, which waits for this queue
        queue.async { self.saveManagerState() }
        kit.fetch()
    }

    private func updateReading(_ isReading: Bool) {
        lock.withLock { published.isReading = isReading }
    }

    private func kickManager() {
        switch DirectSensorWatchMachine.kick(mode: published.state.mode, built: kit.exists, parked: kit.isParked) {
        case .nothing:
            break
        case .stopScan:
            kit.stopScan()
        case .fetch:
            kit.fetch()
        }
    }

    // MARK: Secrets

    private enum StoredConfiguration {
        case absent
        case unreadable
        case configuration(DirectSensorConfiguration)
    }

    private var hasConfiguration: Bool {
        if case .configuration = loadConfiguration() { return true }
        return false
    }

    private func loadConfiguration() -> StoredConfiguration {
        if let configuration { return .configuration(configuration) }
        switch DirectSensorKeychain.load(.configuration) {
        case .absent: return .absent
        case .unreadable: return .unreadable
        case let .data(data):
            guard let stored = try? JSONDecoder().decode(DirectSensorConfiguration.self, from: data) else { return .absent }
            configuration = stored
            return .configuration(stored)
        }
    }

    private func store(_ new: DirectSensorConfiguration) {
        configuration = new
        guard let data = try? JSONEncoder().encode(new) else { return }
        _ = DirectSensorKeychain.save(data, .configuration)
    }

    private func savedState() -> DirectSensorSavedState {
        switch DirectSensorKeychain.load(.managerState) {
        case .absent: return .absent
        case .unreadable: return .unreadable
        case let .data(data): return Self.propertyList(data).map(DirectSensorSavedState.facts) ?? .absent
        }
    }

    private static func propertyList(_ data: Data) -> [String: Any]? {
        try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    /// Only while reading: the driver's calls are asynchronous, and one after a park would write the deleted state back.
    private func saveManagerState() {
        guard published.isReading, published.state.reads, let raw = kit.rawState,
              let data = try? PropertyListSerialization.data(fromPropertyList: raw, format: .binary, options: 0),
              data != savedManagerState, DirectSensorKeychain.save(data, .managerState)
        else { return }
        savedManagerState = data
    }

    // MARK: From the driver, for `DirectSensorKitDelegate` only

    func kitLogged(_ meaning: DirectSensorKitLog.Meaning) {
        let at = Date()
        queue.async { [self] in
            // a refusal's code can come after the stop
            guard published.isReading || published.state.mode == .stopped else { return }
            switch meaning {
            case let .verdict(auth, bond):
                guard auth == DirectSensorKitLog.refused else { return }
                record(.verdictRefused, detail: bond)
            case .linkUp: record(.linkUp)
            case .lodged: record(.lodged)
            case .systemDeclined: record(.systemDeclined)
            case .keyDropped: record(.keyDropped)
            case .pairingUnfinished: record(.pairingUnfinished)
            case .authenticated: record(.authenticated)
            case .restoredBySystem: record(.restoredBySystem)
            }
            run(.kit(meaning, at: at))
        }
    }

    func kitAlerted(pairingUnfinished: Bool) {
        queue.async { [self] in
            guard published.isReading else { return }
            // the alert comes later than the state it is about, which may be another sensor's by now
            guard pairingUnfinished || kit.hasAuthFailure else { return }
            record(pairingUnfinished ? .pairingUnfinished : .authFailure)
            run(.refusalAlert(pairingUnfinished: pairingUnfinished, at: Date()))
        }
    }

    func kitStateChanged() {
        queue.async { [self] in
            guard published.isReading else { return }
            if !kit.hasSensor {
                record(.sensorEnded)
                run(.sensorForgotten(at: Date()))
            } else if kit.hasAuthFailure {
                record(.authFailure)
                run(.authFailureInState(at: Date()))
            } else {
                saveManagerState()
            }
        }
    }

    /// - Parameter sensorName: secret; the sensor the driver read
    func kitRead(live reading: DirectSensorReading, of sensorName: String?) {
        let now = Date()
        queue.async { [self] in
            guard published.isReading, isCurrent(sensorName) else { return }
            _ = updateSeries { $0.add(live: reading, now: now) }
            run(.live(sensorTime: reading.date, isUsable: reading.isUsable, at: now))
            record(.live)
            if !isFront { tellActivityFeed() }
            display()
            endWakes()
        }
    }

    /// The phone hears from the watch with a reading behind the front, also when no Bluetooth wake came with it.
    private func tellActivityFeed() {
        Task { @MainActor in
            WatchActivityPhoneFeed.shared.trigger(
                .sensorReading,
                isWorkoutRecording: WorkoutManager.shared.phase.isRecording
            )
        }
    }

    /// - Parameter sensorName: secret; the sensor the driver read, nil without readings
    func kitRead(backfill readings: [DirectSensorReading], of sensorName: String?) {
        let now = Date()
        queue.async { [self] in
            guard published.isReading, readings.isEmpty || isCurrent(sensorName) else { return }
            let new = updateSeries { $0.add(backfill: readings, now: now) }
            record(.backfill, detail: new.count)
            display()
            endWakes()
        }
    }

    private func isCurrent(_ sensorName: String?) -> Bool {
        DirectSensorWatchMachine.isCurrent(readingOf: sensorName, reading: kit.sensorName)
    }

    /// Changes the series and its file.
    private func updateSeries<T>(_ change: (inout DirectSensorSeries) -> T) -> T {
        let before = published.series
        var series = before
        let result = change(&series)
        if series != before {
            lock.withLock { published.series = series }
            storeReadings()
        }
        return result
    }

    /// The file is there while the reader is on, also without readings: the widget knows by it whether to show a source.
    private func storeReadings() {
        let before = storedSeries
        storedSeries = published.state.mode == .off ? nil : published.series
        guard storedSeries != before else { return }
        if let storedSeries {
            DirectSensorStore.write(storedSeries)
        } else {
            DirectSensorStore.clear()
        }
        reloadComplication(from: before)
    }

    /// Only when the readings change what is drawn, and then only for the families on a face: reloads are budgeted.
    private func reloadComplication(from before: DirectSensorSeries?) {
        guard let snapshot = ComplicationStore.read() else { return }
        let now = Date()
        guard snapshot.withDirect(before, now: now) != snapshot.withDirect(storedSeries, now: now) else { return }
        ComplicationReload.shared.reloadIfChanged()
    }

    private func endWake(_ id: UUID) {
        wakes.removeValue(forKey: id)?.resume()
    }

    private func endWakes() {
        let ended = wakes
        wakes = [:]
        ended.values.forEach { $0.resume() }
    }

    // MARK: To the screens and the phone

    /// Tells the phone too when it has something to hear.
    private func display() {
        let series = published.series
        let status = status
        if status.isNews(after: told) { sendStatus() }
        let state = DirectSensorDisplayState(status: status, series: series.readings.isEmpty ? nil : series)
        guard state != displayed else { return }
        displayed = state
        onDisplay?(state)
    }

    private func sendStatus() {
        let status = status
        told = status
        let session = WCSession.default
        guard session.activationState == .activated, session.isReachable, let message = status.message() else { return }
        session.sendMessage(message, replyHandler: nil, errorHandler: { _ in })
    }

    /// Reaches the phone also later; the message sent beside it comes first, so an old one is known by its `seq`.
    private func queueStatus() {
        let session = WCSession.default
        guard session.activationState == .activated, let message = status.message() else { return }
        session.transferUserInfo(message)
    }

    private func record(_ event: DirectSensorEvent, detail: Int? = nil) {
        let events = lock.withLock { () -> [DirectSensorEventLine] in
            published.events.append(DirectSensorEventLine(event, detail: detail, at: Date()))
            published.events = Array(published.events.suffix(Self.keptEvents))
            return published.events
        }
        if let data = try? JSONEncoder().encode(events) {
            defaults.set(data, forKey: Self.eventsKey)
        }
    }
}

// MARK: - The driver

#if canImport(G7SensorKit)

    /// The driver's one manager in this process; used on the host's queue only.
    private final class DirectSensorKit {
        private static let managerIdentifier = "G7CGMManager"

        private let delegate: DirectSensorKitDelegate
        private var manager: G7CGMManager?
        private(set) var isParked = false

        init(host: DirectSensorHost) {
            delegate = DirectSensorKitDelegate(host: host)
        }

        var exists: Bool { manager != nil }

        /// secret
        var sensorName: String? { manager?.state.sensorID }

        var hasSensor: Bool { sensorName != nil }

        var hasKey: Bool { manager?.state.sharedKey != nil }

        var hasAuthFailure: Bool { manager?.state.lastAuthenticationFailure != nil }

        /// secret, with the last reading in it
        var rawState: [String: Any]? { manager?.rawState }

        /// For the watch's slot: the adopting initialiser takes no other.
        func build(_ configuration: DirectSensorConfiguration) -> Bool {
            guard manager == nil, let new = G7CGMManager(adopting: Self.shared(configuration), localState: nil)
            else { return false }
            take(new)
            return true
        }

        func restore(_ raw: [String: Any]) -> Bool {
            guard manager == nil, let new = G7CGMManager(rawState: raw) else { return false }
            take(new)
            return true
        }

        func adopt(_ configuration: DirectSensorConfiguration) -> Bool {
            guard let manager else { return false }
            manager.adoptConfiguration(Self.shared(configuration))
            isParked = false
            return true
        }

        /// Without a sensor and a code the driver drops its link and its request and connects to nothing; stopping its
        /// scan alone would not do, the link's end asks for the next one.
        func park() {
            guard let manager else { return }
            isParked = true
            manager.adoptConfiguration(SharedPluginConfiguration(
                managerIdentifier: Self.managerIdentifier,
                asOf: Date(),
                state: [:]
            ))
            manager.sensor.stopScanning()
        }

        func fetch() {
            manager?.fetchNewDataIfNeeded { _ in }
        }

        func stopScan() {
            manager?.sensor.stopScanning()
        }

        private func take(_ new: G7CGMManager) {
            new.cgmManagerDelegate = delegate
            manager = new
            isParked = false
        }

        private static func shared(_ configuration: DirectSensorConfiguration) -> SharedPluginConfiguration {
            var state: [String: Any] = ["sensorID": configuration.sensorName, "pairingCode": configuration.code]
            state["activatedAt"] = configuration.activatedAt
            return SharedPluginConfiguration(managerIdentifier: managerIdentifier, asOf: Date(), state: state)
        }
    }

    private final class DirectSensorKitDelegate: @unchecked Sendable {
        private weak var host: DirectSensorHost?

        init(host: DirectSensorHost) {
            self.host = host
        }

        private static func reading(_ sample: NewGlucoseSample) -> DirectSensorReading {
            let range: DirectSensorReading.Range
            switch sample.condition {
            case .belowRange: range = .belowRange
            case .aboveRange: range = .aboveRange
            case nil: range = .inRange
            }
            return DirectSensorReading(
                date: sample.date,
                mgdl: Int(sample.quantity.doubleValue(for: .milligramsPerDeciliter).rounded()),
                trend: sample.trend.map(DirectSensorReading.level),
                range: range,
                displayOnly: sample.isDisplayOnly
            )
        }
    }

    // In an extension, as the phone's `DeviceDelegate`: on the class itself the main actor of `PersistedAlertStore` would
    // isolate the whole class. The driver calls these from its own queues.
    extension DirectSensorKitDelegate: CGMManagerDelegate {
        nonisolated func startDateToFilterNewData(for _: CGMManager) async -> Date? { nil }

        nonisolated func cgmManager(_: CGMManager, hasNew result: CGMReadingResult) async {
            guard case let .newData(samples) = result else { return }
            if DirectSensorWatchMachine.isLive(firstIsBackfill: samples.first?.isBackfill), let sample = samples.first {
                host?.kitRead(live: Self.reading(sample), of: sample.device?.name)
            } else {
                host?.kitRead(backfill: samples.map(Self.reading), of: samples.first?.device?.name)
            }
        }

        nonisolated func cgmManager(_: CGMManager, hasNew _: [PersistedCgmEvent]) async {}
        nonisolated func cgmManagerWantsDeletion(_: CGMManager) async {}

        nonisolated func cgmManagerDidUpdateState(_: CGMManager) async {
            host?.kitStateChanged()
        }

        nonisolated func credentialStoragePrefix(for _: CGMManager) -> String { "iAPS.directSensor" }
        nonisolated func cgmManager(_: CGMManager, didUpdate _: CGMManagerStatus) {}

        /// The sensor's own alerts are the phone's.
        @MainActor func issueAlert(_ alert: LoopKit.Alert) async {
            switch alert.identifier.alertIdentifier {
            case "connectionRefused": host?.kitAlerted(pairingUnfinished: false)
            case "pairingUnfinished": host?.kitAlerted(pairingUnfinished: true)
            default: break
            }
        }

        @MainActor func retractAlert(identifier _: LoopKit.Alert.Identifier) async {}
        func doesIssuedAlertExist(identifier _: LoopKit.Alert.Identifier) async throws -> Bool { false }
        func lookupAllUnretracted(managerIdentifier _: String) async throws -> [PersistedAlert] { [] }
        func lookupAllUnacknowledgedUnretracted(managerIdentifier _: String) async throws -> [PersistedAlert] { [] }
        func recordRetractedAlert(_: LoopKit.Alert, at _: Date) {}

        nonisolated func deviceManagerControlDidBecomeReady(_: DeviceManager) async {}

        /// The line can hold readings, raw bytes and names: only its meaning goes on.
        nonisolated func deviceManager(
            _: DeviceManager,
            logEventForDeviceIdentifier _: String?,
            type _: DeviceLogEntryType,
            message: String,
            completion: ((Error?) -> Void)?
        ) {
            if let meaning = DirectSensorKitLog.classify(message) {
                host?.kitLogged(meaning)
            }
            completion?(nil)
        }
    }

#else

    /// This build has no driver: nothing is ever built, and the status stays at waiting.
    private final class DirectSensorKit {
        init(host _: DirectSensorHost) {}
        let exists = false
        let isParked = false
        let sensorName: String? = nil
        let hasSensor = false
        let hasKey = false
        let hasAuthFailure = false
        let rawState: [String: Any]? = nil
        func build(_: DirectSensorConfiguration) -> Bool { false }
        func restore(_: [String: Any]) -> Bool { false }
        func adopt(_: DirectSensorConfiguration) -> Bool { false }
        func park() {}
        func fetch() {}
        func stopScan() {}
    }

#endif

// MARK: - Keychain

/// Generic-password items readable after the first unlock, never synced or migrated to another device.
enum DirectSensorKeychain {
    enum Item: String {
        /// the sensor's name and code, from the phone
        case configuration
        /// the driver's own state: code, key, peripheral and last reading
        case managerState
        /// the name of the sensor whose refusals are counted
        case refusedSensor
    }

    enum Loaded: Equatable {
        case absent
        /// any failure but "not found", for example before the first unlock
        case unreadable
        case data(Data)
    }

    private static let service = "iAPS.directSensor"

    private static func query(_ item: Item) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: item.rawValue
        ]
    }

    static func save(_ data: Data, _ item: Item) -> Bool {
        let base = query(item)
        let update = [kSecValueData as String: data] as CFDictionary
        if SecItemUpdate(base as CFDictionary, update) == errSecSuccess { return true }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func load(_ item: Item) -> Loaded {
        var request = query(item)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        switch SecItemCopyMatching(request as CFDictionary, &result) {
        case errSecSuccess: return (result as? Data).map(Loaded.data) ?? .unreadable
        case errSecItemNotFound: return .absent
        default: return .unreadable
        }
    }

    static func delete(_ item: Item) {
        SecItemDelete(query(item) as CFDictionary)
    }
}
