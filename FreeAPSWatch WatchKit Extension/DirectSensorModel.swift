import Foundation
#if canImport(LoopKit)
    import LoopKit
#endif

// The watch reads the phone's Dexcom sensor itself, over the sensor's own connection slot for watches. This file is
// compiled into both apps: the messages, the watch's decisions and the phone's. It does not import the sensor's driver.
//
// Phone -> watch: a `DirectSensorCommand`. "On" carries the sensor's name and pairing code, which are secrets: it goes
// only with `sendMessage` and a reply handler. "Off" and the status question carry none; "off" may also be queued.
// Watch -> phone: a `DirectSensorStatus`, as the reply to a command and unasked under its own key. No glucose, no secret.
//
// Every payload is JSON with a version. Unknown fields are ignored, missing optional ones are nil.

enum DirectSensorProtocol {
    static let version = 1
}

// MARK: - Messages

/// The sensor to read. Secret as a whole: it prints as "redacted".
struct DirectSensorConfiguration: Codable, Equatable, Sendable {
    var sensorName: String
    var code: String
    var activatedAt: Date?

    /// The activation date is not compared: the driver works it out again at every discovery.
    func isSameSensor(as other: DirectSensorConfiguration) -> Bool {
        sensorName == other.sensorName && code == other.code
    }
}

extension DirectSensorConfiguration: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "redacted" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [:], displayStyle: .struct) }
}

struct DirectSensorCommand: Equatable, Sendable {
    static let transferKey = "directSensor"

    var version = DirectSensorProtocol.version
    /// grows with every change of what the phone wants; an older command is ignored
    var seq: Int
    var enabled: Bool
    /// a status question: carries no configuration and changes nothing
    var query: Bool?
    /// The user has just switched it on: a reader that stopped starts again, also when the "off" before it never came.
    /// Nil when the phone repeats itself.
    var switchedOn: Bool?
    /// exactly when `enabled`
    var configuration: DirectSensorConfiguration?

    static func on(seq: Int, _ configuration: DirectSensorConfiguration, switchedOn: Bool = false) -> DirectSensorCommand {
        DirectSensorCommand(seq: seq, enabled: true, switchedOn: switchedOn ? true : nil, configuration: configuration)
    }

    static func off(seq: Int) -> DirectSensorCommand {
        DirectSensorCommand(seq: seq, enabled: false)
    }

    static func statusQuery(seq: Int) -> DirectSensorCommand {
        DirectSensorCommand(seq: seq, enabled: false, query: true)
    }

    var isQuery: Bool { query == true }

    func message() -> [String: Any]? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return [Self.transferKey: data]
    }

    /// nil when the message carries no command or one that is not decodable
    static func decoded(fromMessage message: [String: Any]) -> DirectSensorCommand? {
        guard let data = message[transferKey] as? Data else { return nil }
        return try? JSONDecoder().decode(DirectSensorCommand.self, from: data)
    }
}

extension DirectSensorCommand: Codable {
    private enum CodingKeys: String, CodingKey {
        case version
        case seq
        case query
        case enabled
        case switchedOn
        case sensorName
        case code
        case activatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? container.decodeIfPresent(Int.self, forKey: .version)) ?? 1
        seq = try container.decode(Int.self, forKey: .seq)
        query = try? container.decodeIfPresent(Bool.self, forKey: .query)
        guard query != true else {
            enabled = false
            configuration = nil
            return
        }
        // never inferred: a command without it is not decodable
        enabled = try container.decode(Bool.self, forKey: .enabled)
        switchedOn = try? container.decodeIfPresent(Bool.self, forKey: .switchedOn)
        configuration = enabled ? DirectSensorConfiguration(
            sensorName: try container.decode(String.self, forKey: .sensorName),
            code: try container.decode(String.self, forKey: .code),
            activatedAt: try? container.decodeIfPresent(Date.self, forKey: .activatedAt)
        ) : nil
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(seq, forKey: .seq)
        try container.encodeIfPresent(query, forKey: .query)
        try container.encode(enabled, forKey: .enabled)
        guard enabled, !isQuery, let configuration else { return }
        try container.encodeIfPresent(switchedOn, forKey: .switchedOn)
        try container.encode(configuration.sensorName, forKey: .sensorName)
        try container.encode(configuration.code, forKey: .code)
        try container.encodeIfPresent(configuration.activatedAt, forKey: .activatedAt)
    }
}

extension DirectSensorCommand: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String {
        let kind = isQuery ? "query" : enabled ? "on, sensor redacted" : "off"
        return "DirectSensorCommand(v\(version), seq \(seq), \(kind))"
    }

    var debugDescription: String { description }

    var customMirror: Mirror {
        Mirror(
            self,
            children: [
                "version": version,
                "seq": seq,
                "query": query as Any,
                "enabled": enabled,
                "sensorName": "redacted",
                "code": "redacted"
            ],
            displayStyle: .struct
        )
    }
}

struct DirectSensorStatus: Equatable, Sendable {
    enum State: String, Codable, Sendable {
        case off
        /// on, with nothing running yet: the first connection is made with the app on screen only
        case waitingToPair
        case searching
        case connected
        case signalLoss
        /// waits for the phone's next sensor
        case sensorEnded
        case stopped
    }

    enum Stop: String, Sendable {
        /// the sensor turned the watch down, or the driver takes the connection for refused
        case refused
        case pairingUnfinished
        case keyNotAccepted
        /// links that ended without an answer
        case noAnswer
        /// the saved state is not a watch's
        case stateInvalid
    }

    static let transferKey = "directSensor.status"
    /// a live reading at most this old counts as connected: two cycles and a minute
    static let connectedFor: TimeInterval = 11 * 60
    static let sentEvents = 20
    /// The sensor stops accepting connections for a while after four refusals in a row.
    static let refusalsBeforeAdvice = 3

    var version = DirectSensorProtocol.version
    /// the highest command the watch applied: its acknowledgement
    var seq: Int
    var state: State
    var stop: Stop?
    /// the sensor's own code of a refusal
    var refusalCode: Int?
    /// refusals in a row by this sensor, without a reading between them; nil without any
    var refusals: Int?
    var stoppedAt: Date?
    var pairedAt: Date?
    /// the sensor's time of the last live reading
    var lastLiveAt: Date?
    /// the same of the last one that was usable (`DirectSensorReading.isUsable`)
    var lastUsableAt: Date?
    var events: [DirectSensorEventLine]?

    func message() -> [String: Any]? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return [Self.transferKey: data]
    }

    /// nil when the message carries no status (the watch app answers a message it cannot read with an empty dictionary)
    static func decoded(fromMessage message: [String: Any]) -> DirectSensorStatus? {
        guard let data = message[transferKey] as? Data else { return nil }
        return try? JSONDecoder().decode(DirectSensorStatus.self, from: data)
    }

    /// As it stands at `now`: a status is sent on changes only, and "connected" runs out by itself.
    func aged(now: Date) -> DirectSensorStatus {
        guard state == .connected, let lastLiveAt, now.timeIntervalSince(lastLiveAt) > Self.connectedFor else { return self }
        var aged = self
        aged.state = .signalLoss
        return aged
    }

    /// Whether the phone has something to hear after `told`: another state, or a newer live reading, without which it
    /// would take a reading watch for one without a signal.
    func isNews(after told: DirectSensorStatus?) -> Bool {
        state != told?.state || lastLiveAt != told?.lastLiveAt
    }

    /// One line for either screen.
    var text: String {
        switch state {
        case .off: return "Off"
        case .waitingToPair: return "Open iAPS on the watch to connect"
        case .searching: return "Searching: keep iAPS open on the watch"
        case .connected: return "Connected"
        case .signalLoss: return "No signal from the sensor"
        case .sensorEnded: return "Sensor ended, waiting for the next one"
        case .stopped: return "Stopped: " + stopText
        }
    }

    /// Whether the user can start the reader again on the watch.
    var canTryAgain: Bool { state == .stopped && stop != .stateInvalid }

    /// What to know before trying again; shown under `text`.
    var advice: String? {
        guard state == .stopped, stop == .refused, let refusals, refusals >= Self.refusalsBeforeAdvice else { return nil }
        let outlook = refusals == Self.refusalsBeforeAdvice
            ? "One more refusal may make it stop accepting connections for a while."
            : "It may not accept connections for a while."
        return "The sensor refused the watch \(refusals) times in a row. \(outlook) " +
            "Another display, a phone app or a watch, may be holding it."
    }

    private var stopText: String {
        switch stop {
        case .refused: return "the sensor refused the watch" + (refusalCode.map { " (code \($0))" } ?? "")
        case .pairingUnfinished: return "pairing did not finish"
        case .keyNotAccepted: return "the sensor no longer accepts the watch's key"
        case .noAnswer: return "the sensor did not answer"
        case .stateInvalid: return "the saved connection cannot be used"
        case nil: return "unknown reason"
        }
    }
}

extension DirectSensorStatus.Stop: Codable {
    /// "refusedRepeatedly" is read as a refusal.
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let name = try container.decode(String.self)
        guard let stop = name == "refusedRepeatedly" ? .refused : Self(rawValue: name) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "unknown stop")
        }
        self = stop
    }
}

extension DirectSensorStatus: Codable {
    private enum CodingKeys: String, CodingKey {
        case version
        case seq
        case state
        case stop
        case refusalCode
        case refusals
        case stoppedAt
        case pairedAt
        case lastLiveAt
        case lastUsableAt
        case events
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? container.decodeIfPresent(Int.self, forKey: .version)) ?? 1
        seq = try container.decode(Int.self, forKey: .seq)
        state = try container.decode(State.self, forKey: .state)
        stop = try? container.decodeIfPresent(Stop.self, forKey: .stop)
        refusalCode = try? container.decodeIfPresent(Int.self, forKey: .refusalCode)
        refusals = try? container.decodeIfPresent(Int.self, forKey: .refusals)
        stoppedAt = try? container.decodeIfPresent(Date.self, forKey: .stoppedAt)
        pairedAt = try? container.decodeIfPresent(Date.self, forKey: .pairedAt)
        lastLiveAt = try? container.decodeIfPresent(Date.self, forKey: .lastLiveAt)
        lastUsableAt = try? container.decodeIfPresent(Date.self, forKey: .lastUsableAt)
        events = try? container.decodeIfPresent([DirectSensorEventLine].self, forKey: .events)
    }
}

// MARK: - Events

/// The only thing the watch's reader ever logs.
enum DirectSensorEvent: String, Codable, Sendable {
    case commandOn
    case commandOff
    case commandStale
    case tryAgain
    case waitingForFront
    case built
    case restored
    case adopted
    case parked
    case lodged
    case linkUp
    case systemDeclined
    case restoredBySystem
    case authenticated
    case live
    case backfill
    case verdictRefused
    case keyDropped
    case pairingUnfinished
    case authFailure
    case stopped
    case sensorEnded
    case bluetoothWake
}

struct DirectSensorEventLine: Codable, Equatable, Sendable {
    let at: Date
    /// the event's name; ":2" after it is a verdict's code, or a count of readings
    let code: String

    init(_ event: DirectSensorEvent, detail: Int? = nil, at: Date) {
        self.at = at
        code = event.rawValue + (detail.map { ":\($0)" } ?? "")
    }
}

/// What a line of the driver's log means. The line itself is dropped: it can hold readings, raw bytes and names.
enum DirectSensorKitLog {
    enum Meaning: Equatable, Sendable {
        /// the sensor's answer to the connection: 1 is accepted, 2 refused with the reason in `bond`
        case verdict(auth: Int, bond: Int)
        case linkUp
        /// a connection request waits with the system
        case lodged
        /// CoreBluetooth declined the request; not the sensor's refusal
        case systemDeclined
        /// The sensor has no key for the watch, or not this one: the driver pairs again with the code. No refusal.
        case keyDropped
        /// the key dropped just before was of a pairing the system never confirmed
        case pairingUnfinished
        case authenticated
        case restoredBySystem
    }

    static let refused = 2
    /// a refusal's reason: the sensor has no key for this display
    static let noKey = 3

    static func classify(_ line: String) -> Meaning? {
        if let verdict = verdict(line) { return verdict }
        return prefixes.first { line.hasPrefix($0.prefix) }?.meaning
    }

    private static let prefixes: [(prefix: String, meaning: Meaning)] = [
        ("[g7-watch] link up ", .linkUp),
        ("[g7-watch] lodged ", .lodged),
        ("[g7-watch] REFUSED ", .systemDeclined),
        ("RESTORED by the system", .restoredBySystem),
        ("The saved sensor key is no longer accepted", .keyDropped),
        ("The last pairing did not finish", .pairingUnfinished),
        // after a pairing, and after a connection with the saved key
        ("Authenticated with the sensor directly", .authenticated),
        ("Already authenticated and bonded", .authenticated)
    ]

    /// "Challenge: verdict auth=2 bond=2", possibly with the driver's note of a delay after it
    private static func verdict(_ line: String) -> Meaning? {
        let prefix = "Challenge: verdict "
        guard line.hasPrefix(prefix) else { return nil }
        let words = line.dropFirst(prefix.count).split(separator: " ")
        func value(_ name: String) -> Int? {
            words.first { $0.hasPrefix(name) }.flatMap { Int($0.dropFirst(name.count)) }
        }
        guard let auth = value("auth="), let bond = value("bond=") else { return nil }
        return auth == refused && bond == noKey ? .keyDropped : .verdict(auth: auth, bond: bond)
    }
}

// MARK: - The watch's decisions

/// What the watch keeps in its user defaults: no secret, no glucose.
struct DirectSensorWatchState: Codable, Equatable, Sendable {
    enum Mode: String, Codable, Sendable {
        case off
        case on
        case stopped
    }

    static let defaultsKey = "directSensor.watch"

    /// of the last command applied
    var seq = 0
    var mode: Mode = .off
    var stop: DirectSensorStatus.Stop?
    var refusalCode: Int?
    var stoppedAt: Date?
    /// first authentication with this configuration
    var pairedAt: Date?
    /// the driver let go of the sensor: a failed or ended session
    var sensorEndedAt: Date?
    var lastLiveAt: Date?
    var lastLiveReceivedAt: Date?
    var lastUsableAt: Date?
    /// links that ended without an authentication or a reading, since the last one that had it
    var linkUpsWithoutAnswer = 0
    /// when a link of a sensor not paired yet came up; nil once it had an answer or ended
    var openLinkAt: Date?
    /// refusals in a row, without a reading between them, by the sensor named in the Keychain's `refusedSensor`
    var rejections = 0

    /// on, with a sensor to read
    var reads: Bool { mode == .on && sensorEndedAt == nil }
}

extension DirectSensorWatchState {
    /// A field that is missing or not known takes its default, so the state of another build keeps the rest.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys) -> T? {
            try? container.decodeIfPresent(T.self, forKey: key)
        }
        self.init()
        seq = value(.seq) ?? 0
        mode = value(.mode) ?? .off
        stop = value(.stop)
        refusalCode = value(.refusalCode)
        stoppedAt = value(.stoppedAt)
        pairedAt = value(.pairedAt)
        sensorEndedAt = value(.sensorEndedAt)
        lastLiveAt = value(.lastLiveAt)
        lastLiveReceivedAt = value(.lastLiveReceivedAt)
        lastUsableAt = value(.lastUsableAt)
        linkUpsWithoutAnswer = value(.linkUpsWithoutAnswer) ?? 0
        openLinkAt = value(.openLinkAt)
        rejections = value(.rejections) ?? 0
    }
}

/// What the driver's saved state in the Keychain says, without its secrets.
struct DirectSensorSavedState: Equatable, Sendable {
    enum Read: Equatable, Sendable {
        case absent
        /// for example before the first unlock
        case unreadable
        case present
    }

    var read: Read
    /// made for the sensor's watch slot
    var watchSlot = false
    var hasSensorName = false
    /// a pairing finished
    var hasSharedKey = false
    /// the sensor refused, and nothing was read since
    var hasAuthFailure = false

    static let absent = DirectSensorSavedState(read: .absent)
    static let unreadable = DirectSensorSavedState(read: .unreadable)

    /// The driver's keys. No value is kept.
    static func facts(of dictionary: [String: Any]) -> DirectSensorSavedState {
        DirectSensorSavedState(
            read: .present,
            watchSlot: dictionary["configuredByAnotherController"] as? Bool == true && dictionary["displayType"] as? Int == 3,
            hasSensorName: (dictionary["sensorID"] as? String)?.isEmpty == false,
            hasSharedKey: (dictionary["sharedKey"] as? Data)?.isEmpty == false,
            hasAuthFailure: dictionary["lastAuthenticationFailure"] != nil
        )
    }
}

enum DirectSensorWatchEvent: Equatable, Sendable {
    /// - `sameAsStored`: the sensor and code of the stored configuration
    /// - `switchedOn`: the user has just switched it on; false when the phone repeats itself
    /// - `sameAsRefused`: the name of the sensor whose refusals are counted, also when that name cannot be read
    /// - `built`: the driver's manager exists in this process
    case command(
        seq: Int,
        enabled: Bool,
        switchedOn: Bool,
        sameAsStored: Bool,
        sameAsRefused: Bool,
        built: Bool,
        front: Bool
    )
    /// the user asks for another try on the watch
    case tryAgain(hasConfiguration: Bool, built: Bool, front: Bool)
    case launched(saved: DirectSensorSavedState, hasConfiguration: Bool, at: Date)
    case cameToFront(saved: DirectSensorSavedState, hasConfiguration: Bool, built: Bool, parked: Bool, at: Date)
    /// the app went to the background; `hasKey`: the running manager has the sensor's key
    case leftFront(hasKey: Bool)
    case kit(DirectSensorKitLog.Meaning, at: Date)
    /// the running manager's state says the sensor refused
    case authFailureInState(at: Date)
    /// the driver's alert
    case refusalAlert(pairingUnfinished: Bool, at: Date)
    case live(sensorTime: Date, isUsable: Bool = true, at: Date)
    /// the driver's state lost its sensor
    case sensorForgotten(at: Date)
}

enum DirectSensorWatchEffect: Equatable, Sendable {
    case storeConfiguration
    case deleteConfiguration
    case deleteManagerState
    case clearReadings
    /// a manager from the stored configuration
    case build
    /// a manager from its saved state
    case restore
    /// the stored configuration into the manager that exists
    case adopt
    /// the manager lets go of the sensor and stays; nothing without one
    case park
    /// the stored configuration's sensor is the one whose refusals are counted
    case markRefusedSensor
    case clearRefusedSensor
    case tellPhone
}

/// The watch's reader, decided. A sensor that refuses four connections in a row stops accepting any for a while. So after
/// a refusal the reader stands still until the user asks again, on the watch or by switching off and on: neither the
/// phone's resends nor the front, a relaunch or a wake start it. Only a refusal's verdict counts, not a link without an
/// answer, an unfinished pairing or a dropped key; those the front starts again (`resumesInFront`).
enum DirectSensorWatchMachine {
    static let maxLinkUpsWithoutAnswer = 3

    static func reduce(_ state: inout DirectSensorWatchState, _ event: DirectSensorWatchEvent) -> [DirectSensorWatchEffect] {
        switch event {
        case let .command(seq, enabled, switchedOn, sameAsStored, sameAsRefused, built, front):
            // an older one, or the current one sent again
            guard seq > state.seq else { return [] }
            state.seq = seq
            guard enabled else { return switchedOff(&state, built: built) }
            return turnedOn(
                &state,
                byUser: switchedOn,
                sameAsStored: sameAsStored,
                sameAsRefused: sameAsRefused,
                built: built,
                front: front
            )
        case let .tryAgain(hasConfiguration, built, front):
            guard state.mode == .stopped, state.stop != .stateInvalid, hasConfiguration else { return [] }
            return startedAgain(&state, built: built, front: front)
        case let .launched(saved, _, at):
            return launched(&state, saved: saved, at: at)
        case let .cameToFront(saved, hasConfiguration, built, parked, at):
            return cameToFront(
                &state,
                saved: saved,
                hasConfiguration: hasConfiguration,
                built: built,
                parked: parked,
                at: at
            )
        case let .leftFront(hasKey):
            // a pairing cannot finish in the background and would be a try lost; the front starts it again
            guard state.reads, state.pairedAt == nil, !hasKey else { return [] }
            state.openLinkAt = nil
            return [.park, .tellPhone]
        case let .kit(meaning, at):
            return kit(&state, meaning, at: at)
        case let .authFailureInState(at):
            return stopped(&state, .refused, at: at)
        case let .refusalAlert(pairingUnfinished, at):
            return stopped(&state, pairingUnfinished ? .pairingUnfinished : .refused, at: at)
        case let .live(sensorTime, isUsable, at):
            guard state.reads else { return [] }
            state.lastLiveAt = max(state.lastLiveAt ?? sensorTime, sensorTime)
            state.lastLiveReceivedAt = at
            if isUsable { state.lastUsableAt = max(state.lastUsableAt ?? sensorTime, sensorTime) }
            state.pairedAt = state.pairedAt ?? at
            state.linkUpsWithoutAnswer = 0
            state.openLinkAt = nil
            guard state.rejections > 0 else { return [] }
            state.rejections = 0
            return [.clearRefusedSensor]
        case let .sensorForgotten(at):
            guard state.reads else { return [] }
            state.sensorEndedAt = at
            // the configuration stays, so the phone's resends of the ended sensor are known for it
            return [.park, .deleteManagerState, .tellPhone]
        }
    }

    /// The count of refusals and its sensor stay: the sensor counts on too.
    private static func switchedOff(_ state: inout DirectSensorWatchState, built: Bool) -> [DirectSensorWatchEffect] {
        state.mode = .off
        clearStop(&state)
        return (built ? [.park] : []) + [.deleteConfiguration, .deleteManagerState, .clearReadings, .tellPhone]
    }

    private static func turnedOn(
        _ state: inout DirectSensorWatchState,
        byUser: Bool,
        sameAsStored: Bool,
        sameAsRefused: Bool,
        built: Bool,
        front: Bool
    ) -> [DirectSensorWatchEffect] {
        // adopting it again would lose the key; and neither a stop nor the sensor's end is undone by the phone repeating
        // itself
        if sameAsStored, state.mode != .off, state.reads || !byUser { return [.tellPhone] }

        state.mode = .on
        clearStop(&state)
        state.pairedAt = nil
        state.sensorEndedAt = nil
        state.lastLiveAt = nil
        state.lastLiveReceivedAt = nil
        state.lastUsableAt = nil
        state.linkUpsWithoutAnswer = 0
        state.openLinkAt = nil

        var effects: [DirectSensorWatchEffect] = []
        if !sameAsRefused {
            state.rejections = 0
            effects.append(.clearRefusedSensor)
        }
        effects += [.storeConfiguration, .deleteManagerState]
        if !sameAsStored { effects.append(.clearReadings) }
        return effects + start(built: built, front: front) + [.tellPhone]
    }

    private static func start(built: Bool, front: Bool) -> [DirectSensorWatchEffect] {
        switch (front, built) {
        case (true, true): return [.adopt]
        case (true, false): return [.build]
        // the sensor before it is let go of at once; the new one waits for the front
        case (false, true): return [.park]
        case (false, false): return []
        }
    }

    /// After a stop, with the stored configuration and a new pairing. The last readings' times stay: they are of the same
    /// sensor.
    private static func startedAgain(
        _ state: inout DirectSensorWatchState,
        built: Bool,
        front: Bool
    ) -> [DirectSensorWatchEffect] {
        state.mode = .on
        clearStop(&state)
        state.pairedAt = nil
        state.linkUpsWithoutAnswer = 0
        state.openLinkAt = nil
        return [.deleteManagerState] + start(built: built, front: front) + [.tellPhone]
    }

    /// Whether the front undoes the stop: the sensor did not turn the watch down, and what is left to do, a pairing with
    /// the code, needs the app on screen.
    private static func resumesInFront(_ state: DirectSensorWatchState) -> Bool {
        switch state.stop {
        case .noAnswer,
             .pairingUnfinished: return true
        // without a pairing before it, it was the pairing itself that did not work: not again by itself
        case .keyNotAccepted: return state.pairedAt != nil
        case nil,
             .refused,
             .stateInvalid: return false
        }
    }

    /// Restores only a finished pairing: the driver would pair one without a key in the background, where it cannot finish.
    private static func launched(
        _ state: inout DirectSensorWatchState,
        saved: DirectSensorSavedState,
        at: Date
    ) -> [DirectSensorWatchEffect] {
        guard state.reads, saved.read == .present else { return [] }
        if let effects = unusable(&state, saved: saved, at: at) { return effects }
        guard saved.hasSensorName else { return [.deleteManagerState] }
        return saved.hasSharedKey ? [.restore] : []
    }

    private static func cameToFront(
        _ state: inout DirectSensorWatchState,
        saved: DirectSensorSavedState,
        hasConfiguration: Bool,
        built: Bool,
        parked: Bool,
        at: Date
    ) -> [DirectSensorWatchEffect] {
        if state.mode == .stopped, hasConfiguration, resumesInFront(state) {
            return startedAgain(&state, built: built, front: true)
        }
        guard state.reads else { return [] }
        if built { return parked && hasConfiguration ? [.adopt] : [] }
        guard saved.read != .unreadable else { return [] }
        if saved.read == .present {
            if let effects = unusable(&state, saved: saved, at: at) { return effects }
            // an unfinished pairing goes on with the app on screen
            if saved.hasSensorName { return [.restore] }
        }
        return hasConfiguration ? [.deleteManagerState, .build] : []
    }

    /// A saved state that is not a watch's, or one with a refusal whose stop was not saved; nil for any other.
    private static func unusable(
        _ state: inout DirectSensorWatchState,
        saved: DirectSensorSavedState,
        at: Date
    ) -> [DirectSensorWatchEffect]? {
        guard saved.watchSlot else {
            state.mode = .stopped
            state.stop = .stateInvalid
            state.stoppedAt = at
            return [.deleteManagerState, .tellPhone]
        }
        guard saved.hasAuthFailure else { return nil }
        return stopped(&state, .refused, at: at)
    }

    private static func kit(
        _ state: inout DirectSensorWatchState,
        _ meaning: DirectSensorKitLog.Meaning,
        at: Date
    ) -> [DirectSensorWatchEffect] {
        switch meaning {
        case let .verdict(auth, bond):
            guard auth == DirectSensorKitLog.refused else { return [] }
            // it can come after another signal of the same refusal
            if state.mode == .stopped, state.stop == .refused, state.refusalCode == nil {
                return rejected(&state, code: bond)
            }
            return stopped(&state, .refused, code: bond, at: at)
        case .keyDropped:
            return stopped(&state, .keyNotAccepted, at: at)
        case .pairingUnfinished:
            // the reason of the key drop reported just before it
            if state.mode == .stopped, state.stop == .keyNotAccepted {
                state.stop = .pairingUnfinished
                return [.tellPhone]
            }
            return stopped(&state, .pairingUnfinished, at: at)
        case .linkUp:
            guard state.reads, state.pairedAt == nil else { return [] }
            let effects = linkEnded(&state, at: at)
            if state.reads { state.openLinkAt = at }
            return effects
        // the driver asks for the next link only when none is up
        case .lodged:
            guard state.reads, state.pairedAt == nil else { return [] }
            return linkEnded(&state, at: at)
        case .authenticated:
            guard state.reads else { return [] }
            state.linkUpsWithoutAnswer = 0
            state.openLinkAt = nil
            guard state.pairedAt == nil else { return [] }
            state.pairedAt = at
            return [.tellPhone]
        case .restoredBySystem,
             .systemDeclined:
            return []
        }
    }

    /// A link that is over without an answer; every link gets its chance before the count stops the reader.
    private static func linkEnded(_ state: inout DirectSensorWatchState, at: Date) -> [DirectSensorWatchEffect] {
        guard state.openLinkAt != nil else { return [] }
        state.openLinkAt = nil
        state.linkUpsWithoutAnswer += 1
        guard state.linkUpsWithoutAnswer >= maxLinkUpsWithoutAnswer else { return [] }
        return stopped(&state, .noAnswer, at: at)
    }

    /// Only from reading: a second signal of one stop does nothing. The configuration stays, for the next try and so the
    /// phone's resends are known for the same sensor.
    /// - Parameter code: of a refusal's verdict
    private static func stopped(
        _ state: inout DirectSensorWatchState,
        _ stop: DirectSensorStatus.Stop,
        code: Int? = nil,
        at: Date
    ) -> [DirectSensorWatchEffect] {
        guard state.reads else { return [] }
        state.mode = .stopped
        state.stop = stop
        state.refusalCode = nil
        state.stoppedAt = at
        return [.park, .deleteManagerState] + (code.map { rejected(&state, code: $0) } ?? [.tellPhone])
    }

    /// The verdict of a refusal: the only thing that counts. The driver's other signals of one come also when a key or an
    /// answer did not match, which the sensor does not count.
    private static func rejected(_ state: inout DirectSensorWatchState, code: Int) -> [DirectSensorWatchEffect] {
        state.refusalCode = code
        state.rejections += 1
        return [.markRefusedSensor, .tellPhone]
    }

    private static func clearStop(_ state: inout DirectSensorWatchState) {
        state.stop = nil
        state.refusalCode = nil
        state.stoppedAt = nil
    }

    /// - Parameter searching: a manager exists and is not parked
    static func status(
        _ state: DirectSensorWatchState,
        searching: Bool,
        events: [DirectSensorEventLine],
        now: Date
    ) -> DirectSensorStatus {
        DirectSensorStatus(
            seq: state.seq,
            state: phase(state, searching: searching, now: now),
            stop: state.stop,
            refusalCode: state.refusalCode,
            refusals: state.rejections > 0 ? state.rejections : nil,
            stoppedAt: state.stoppedAt,
            pairedAt: state.pairedAt,
            lastLiveAt: state.lastLiveAt,
            lastUsableAt: state.lastUsableAt,
            events: Array(events.suffix(DirectSensorStatus.sentEvents))
        )
    }

    private static func phase(_ state: DirectSensorWatchState, searching: Bool, now: Date) -> DirectSensorStatus.State {
        switch state.mode {
        case .off: return .off
        case .stopped: return .stopped
        case .on: break
        }
        if state.sensorEndedAt != nil { return .sensorEnded }
        guard searching else { return .waitingToPair }
        guard state.pairedAt != nil, let received = state.lastLiveReceivedAt else { return .searching }
        return now.timeIntervalSince(received) <= DirectSensorStatus.connectedFor ? .connected : .signalLoss
    }

    enum Kick: Equatable, Sendable {
        case nothing
        /// a Bluetooth power cycle makes the driver scan again by itself, also while it is parked
        case stopScan
        case fetch
    }

    /// What a wake does with the manager.
    static func kick(mode: DirectSensorWatchState.Mode, built: Bool, parked: Bool) -> Kick {
        guard built else { return .nothing }
        return mode == .on && !parked ? .fetch : .stopScan
    }

    /// A delivery is live only when its first sample says so; an empty one is history.
    static func isLive(firstIsBackfill: Bool?) -> Bool {
        firstIsBackfill == false
    }

    /// A reading can come after the reader went over to another sensor: only one named after the driver's sensor of now
    /// counts.
    static func isCurrent(readingOf sensorName: String?, reading current: String?) -> Bool {
        sensorName != nil && sensorName == current
    }
}

// MARK: - The phone's decisions

enum DirectSensorPhoneRules {
    enum Off: String, Equatable, Sendable {
        case settingOff
        /// no CGM, or one whose sensor cannot be read on the watch
        case notSupported
        /// a new sensor that has not been found yet
        case waitingForSensor
        case needsCode

        var text: String {
            switch self {
            case .settingOff: return "Off"
            case .notSupported: return "The phone's CGM cannot be read on the watch"
            case .waitingForSensor: return "Waiting for the phone to find the sensor"
            case .needsCode: return "Needs the sensor's code: pair the sensor with iAPS on the phone"
            }
        }
    }

    /// Holds no secret: it may be shown and printed.
    enum Desired: Equatable, Sendable {
        case off(Off)
        case on
    }

    struct Decision: Equatable, Sendable {
        let desired: Desired
        /// exactly when `desired` is on
        let configuration: DirectSensorConfiguration?

        static func off(_ reason: Off) -> Decision {
            Decision(desired: .off(reason), configuration: nil)
        }
    }

    /// - Parameter isSupported: the active CGM's sensor can be read on the watch, whatever its model
    static func decision(
        enabled: Bool,
        isSupported: Bool,
        sensorName: String?,
        code: String?,
        activatedAt: Date?
    ) -> Decision {
        guard enabled else { return .off(.settingOff) }
        guard isSupported else { return .off(.notSupported) }
        guard let sensorName, !sensorName.isEmpty else { return .off(.waitingForSensor) }
        guard let code, !code.isEmpty else { return .off(.needsCode) }
        return Decision(
            desired: .on,
            configuration: DirectSensorConfiguration(sensorName: sensorName, code: code, activatedAt: activatedAt)
        )
    }

    /// Grows also across a reinstall of the phone app, which loses the last one.
    static func nextSeq(last: Int, now: Date) -> Int {
        max(last + 1, Int(now.timeIntervalSince1970))
    }

    /// Whether `decision` needs a command of its own after `sent`; nil: nothing sent yet. On or off, and for on the
    /// sensor and its code; the reason of an off and an activation date alone change nothing.
    static func changes(_ decision: Decision, from sent: Decision?) -> Bool {
        guard let configuration = decision.configuration else { return sent?.configuration != nil }
        guard let before = sent?.configuration else { return true }
        return !configuration.isSameSensor(as: before)
    }
}

// MARK: - Trend

#if canImport(LoopKit)
    extension DirectSensorReading {
        /// The driver's trend as `trend` keeps it.
        static func level(_ trend: LoopKit.GlucoseTrend) -> Int {
            switch trend {
            case .upUpUp: return 3
            case .upUp: return 2
            case .up: return 1
            case .flat: return 0
            case .down: return -1
            case .downDown: return -2
            case .downDownDown: return -3
            }
        }
    }
#endif

// MARK: - Glance

extension WatchGlucoseGlance {
    /// The newest direct reading; nil without one.
    init?(direct: DirectSensorSeries?, mmol: Bool) {
        guard let direct, let newest = direct.newest else { return nil }
        let delta = direct.previous(to: newest).map {
            ComplicationSnapshot.directText(mgdl: newest.mgdl - $0.mgdl, mmol: mmol, forceSign: true)
        }
        self.init(
            glucose: ComplicationSnapshot.directText(mgdl: newest.mgdl, mmol: mmol, forceSign: false),
            trend: ComplicationSnapshot.directArrow(newest.trend),
            delta: delta,
            date: newest.date
        )
        source = .watch
    }

    /// The direct reading when it is newer than the phone's by more than the same reading's spread, else the phone's;
    /// the phone's copy of a reading the watch read itself keeps the watch as its source.
    /// - Parameter isReaderOn: the watch reads the sensor itself; without it the reading has no source to show
    static func newest(phone: WatchGlucoseGlance, direct: WatchGlucoseGlance?, isReaderOn: Bool) -> WatchGlucoseGlance {
        guard isReaderOn else { return phone }
        var phone = phone
        if phone.isReading { phone.source = .phone }
        guard let direct, let date = direct.date else { return phone }
        guard let phoneDate = phone.date else { return direct }
        let ahead = date.timeIntervalSince(phoneDate)
        if ahead > DirectSensorReading.sameReading { return direct }
        if phone.isReading, ahead >= -DirectSensorReading.sameReading { phone.source = .watch }
        return phone
    }
}
