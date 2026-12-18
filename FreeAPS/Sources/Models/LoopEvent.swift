import BoostIAPS
import Foundation
import LoopKit
import SwiftUI

/// A recorded loop-cycle failure or device problem, or a Boost event read from the decision history (never stored).
struct LoopEvent: JSON, Identifiable, Equatable, Hashable {
    let id: String
    let timestamp: Date
    let type: LoopEventType
    let message: String?
    /// Set exactly for `.boost`; not encoded, so a Boost event has nothing to store.
    private(set) var boost: BoostEvent?

    enum CodingKeys: String, CodingKey {
        case id
        case timestamp
        case type
        case message
    }

    init(
        id: String = UUID().uuidString,
        timestamp: Date = Date(),
        type: LoopEventType,
        message: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.type = type
        self.message = message
    }
}

enum LoopEventType: String, Codable, Sendable, CaseIterable {
    case pumpBusy
    case pumpSuspended
    case pumpNotConfigured
    case pumpCommunication
    case glucoseData
    /// oref0 failed to produce a recommendation
    case algorithm
    /// a manual temp basal was running
    case manualTempBasal
    /// the recommendation was not enacted because the bolus view was open
    case bolusView
    /// a loop failure that doesn't fit any of the categories above
    case loopFailed

    case pumpError
    /// the pump manager reported an error in its configuration
    case pumpConfiguration
    /// the pump reported a device error state (occlusion, empty reservoir, ...)
    case pumpDeviceState
    case cgmError
    case deliveryUncertain
    case deliveryResolved

    case appStart
    case appCrashed

    case skippedLoops
    case other

    /// a major Boost moment, derived from the Boost decision history for display only; never stored
    case boost

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = LoopEventType(rawValue: raw) ?? .other
    }
}

extension LoopEventType {
    /// when we have a cluster of events on the chart, this is used to pick the most severe one
    var severity: Int {
        switch self {
        case .deliveryUncertain: return 100
        case .appCrashed: return 95
        case .pumpDeviceState: return 90
        case .pumpCommunication,
             .pumpError: return 80
        case .pumpConfiguration,
             .pumpNotConfigured: return 70
        case .algorithm,
             .loopFailed: return 60
        case .cgmError,
             .glucoseData: return 40
        case .pumpBusy,
             .pumpSuspended: return 30
        case .bolusView,
             .manualTempBasal: return 20
        case .appStart,
             .deliveryResolved,
             .other: return 10
        case .skippedLoops: return 5
        case .boost: return 1
        }
    }

    var title: String {
        switch self {
        case .pumpBusy: return NSLocalizedString("Pump busy", comment: "Loop event")
        case .pumpSuspended: return NSLocalizedString("Pump suspended", comment: "Loop event")
        case .pumpNotConfigured: return NSLocalizedString("Pump not configured", comment: "Loop event")
        case .pumpCommunication: return NSLocalizedString("Pump communication failed", comment: "Loop event")
        case .glucoseData: return NSLocalizedString("Glucose data problem", comment: "Loop event")
        case .algorithm: return NSLocalizedString("Recommendation failed", comment: "Loop event")
        case .manualTempBasal: return NSLocalizedString("Manual temp basal", comment: "Loop event")
        case .bolusView: return NSLocalizedString("Not enacted (bolus view)", comment: "Loop event")
        case .loopFailed: return NSLocalizedString("Loop failed", comment: "Loop event")
        case .pumpError: return NSLocalizedString("Pump error", comment: "Loop event")
        case .pumpConfiguration: return NSLocalizedString("Pump configuration error", comment: "Loop event")
        case .pumpDeviceState: return NSLocalizedString("Pump device error", comment: "Loop event")
        case .cgmError: return NSLocalizedString("CGM error", comment: "Loop event")
        case .deliveryUncertain: return NSLocalizedString("Delivery uncertain", comment: "Loop event")
        case .deliveryResolved: return NSLocalizedString("Delivery confirmed", comment: "Loop event")
        case .appStart: return NSLocalizedString("App started", comment: "Loop event")
        case .appCrashed: return NSLocalizedString("App crashed", comment: "Loop event")
        case .skippedLoops: return NSLocalizedString("Skipped loops", comment: "Loop event")
        case .other: return NSLocalizedString("Event", comment: "Loop event")
        case .boost: return "Boost"
        }
    }

    var symbol: String {
        switch self {
        case .pumpBusy: return "hourglass"
        case .pumpSuspended: return "pause.circle.fill"
        case .pumpNotConfigured: return "questionmark.circle.fill"
        case .pumpCommunication: return "antenna.radiowaves.left.and.right.slash"
        case .glucoseData: return "drop.triangle.fill"
        case .algorithm: return "function"
        case .manualTempBasal: return "hand.raised.fill"
        case .bolusView: return "syringe.fill"
        case .loopFailed: return "exclamationmark.arrow.triangle.2.circlepath"
        case .pumpError: return "exclamationmark.triangle.fill"
        case .pumpConfiguration: return "gearshape.fill"
        case .pumpDeviceState: return "cross.case.fill"
        case .cgmError: return "waveform.slash"
        case .deliveryUncertain: return "questionmark.diamond.fill"
        case .deliveryResolved: return "checkmark.diamond.fill"
        case .appStart: return "power"
        case .appCrashed: return "bolt.trianglebadge.exclamationmark.fill"
        case .skippedLoops: return "circle.dotted"
        case .other: return "circle.fill"
        case .boost: return "bolt.fill"
        }
    }

    enum Status {
        case critical
        case warning
        case informational
        case good
    }

    var status: Status {
        switch self {
        case .appCrashed,
             .deliveryUncertain,
             .pumpCommunication,
             .pumpDeviceState,
             .pumpError:
            return .critical
        case .algorithm,
             .cgmError,
             .glucoseData,
             .loopFailed,
             .pumpConfiguration,
             .pumpNotConfigured,
             .skippedLoops:
            return .warning
        case .appStart,
             .bolusView,
             .boost,
             .manualTempBasal,
             .other,
             .pumpBusy,
             .pumpSuspended:
            return .informational
        case .deliveryResolved:
            return .good
        }
    }

    var color: Color { status.color }
    var canBeDismissed: Bool { self == .appStart }
}

extension LoopEventType.Status {
    var color: Color {
        switch self {
        case .critical:
            return Self.dynamic(light: (0.702, 0.149, 0.118), dark: (1.000, 0.420, 0.420))
        case .warning:
            return Self.dynamic(light: (0.740, 0.460, 0.000), dark: (1.000, 0.690, 0.125))
        case .informational:
            return Self.dynamic(light: (0.475, 0.475, 0.498), dark: (0.620, 0.620, 0.643))
        case .good:
            return Self.dynamic(light: (0.180, 0.490, 0.196), dark: (0.298, 0.851, 0.392))
        }
    }

    private static func dynamic(
        light: (CGFloat, CGFloat, CGFloat),
        dark: (CGFloat, CGFloat, CGFloat)
    ) -> Color {
        Color(UIColor { traits in
            let (red, green, blue) = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: red, green: green, blue: blue, alpha: 1)
        })
    }
}

extension LoopEvent {
    /// A Boost event, for the list and the chart's lane only: never passed to `LoopEventsStorage`.
    init(boost event: BoostEvent) {
        self.init(id: event.id, timestamp: event.date, type: .boost, message: event.detail)
        boost = event
    }

    /// A Boost event's own title ("Meal confirmed · 1.2 U"), else the type's.
    var title: String { boost?.title ?? type.title }

    var symbol: String { boost?.kind.symbol ?? type.symbol }

    /// A Boost event in the strip's colour for its kind, as the band and the strip draw it.
    var color: Color {
        guard let category = boost?.kind.category else { return type.color }
        return Color(UIColor { traits in
            UIColor(BoostStripPalette(traits.userInterfaceStyle == .dark ? .dark : .light).color(category))
        })
    }

    /// Of events drawn as one symbol, the highest shows: the type's severity, then a Boost event's priority.
    var clusterRank: (Int, Int) { (type.severity, boost?.kind.priority ?? 0) }
}

extension LoopEvent {
    /// a loop cycle failure vs a rejected enactment, so that the chart/list can tell apart
    /// "pump was busy" from "couldn't talk to the pump" etc.
    ///
    /// Returns `nil` when the failure is a pump command that `BaseDeviceDataManager` has already recorded, and when
    /// there is no pump: a loop that can't run for want of a pump is not an event.
    static func failure(_ error: Error, timestamp: Date = Date()) -> LoopEvent? {
        guard !isRecordedAsCommandFailure(error), let type = LoopEventType(failure: error) else { return nil }
        return LoopEvent(
            timestamp: timestamp,
            type: type,
            message: error.localizedDescription
        )
    }

    private static func isRecordedAsCommandFailure(_ error: Error) -> Bool {
        if let apsError = error as? APSError, case .pumpError = apsError {
            return true
        }
        return error is PumpManagerError
    }
}

extension LoopEventType {
    /// what `APSManager` puts in `APSError.invalidPumpState` when there is no pump
    static let pumpNotSetMessage = "Pump not set"

    /// `nil` when there is no pump (nothing to record). `.pumpNotConfigured` is no longer produced: the case stays
    /// for the events already stored, which `BaseLoopEventsStorage` drops.
    init?(failure error: Error) {
        if let apsError = error as? APSError {
            switch apsError {
            case let .pumpError(underlying):
                self = LoopEventType(pumpManagerError: underlying) ?? .pumpCommunication
            case let .invalidPumpState(message):
                if message == Self.pumpNotSetMessage {
                    return nil
                }
                self = message.lowercased().contains("suspend") ? .pumpSuspended : .pumpError
            case .pumpNotConfigured:
                return nil
            case .bolusInProgress:
                self = .pumpBusy
            case .glucoseError:
                self = .glucoseData
            case .apsError:
                self = .algorithm
            case .deviceSyncError:
                self = .pumpCommunication
            case .manualBasalTemp:
                self = .manualTempBasal
            case .activeBolusViewBasal,
                 .activeBolusViewBasalandBolus,
                 .activeBolusViewBolus:
                self = .bolusView
            }
        } else if let type = LoopEventType(pumpManagerError: error) {
            self = type
        } else {
            self = .loopFailed
        }
    }

    /// `nil` when the error is not a `PumpManagerError`
    init?(pumpManagerError error: Error) {
        guard let pumpError = error as? PumpManagerError else { return nil }
        switch pumpError {
        case .configuration:
            self = .pumpConfiguration
        case .communication,
             .connection:
            self = .pumpCommunication
        case .deviceState:
            self = .pumpDeviceState
        case .uncertainDelivery:
            self = .deliveryUncertain
        }
    }
}

/// A run of loop events of one type recorded cycle after cycle (a suspended pump adds one every loop),
/// shown as one bar instead of a row of symbols.
struct LoopEventSpan: Equatable {
    let type: LoopEventType
    /// oldest -> newest, at least two
    let events: [LoopEvent]
    let start: Date
    let end: Date
}

extension LoopEvent {
    /// the types whose repeats are collapsed into a span
    static let collapsibleTypes: Set<LoopEventType> = [.pumpSuspended]

    /// The longest pause between two events of a run. Longer than one loop cycle on purpose:
    /// a cycle that had nothing to enact records nothing, so a run has holes.
    static let spanMaxInterval: TimeInterval = 16 * 60

    /// Splits the events into runs and the rest: two or more events of one collapsible type in a row,
    /// each within `maxInterval` of the one before, make a span; an event of another type ends the run.
    /// `singles` come back oldest -> newest.
    static func collapsingRuns(
        in events: [LoopEvent],
        types: Set<LoopEventType> = collapsibleTypes,
        maxInterval: TimeInterval = spanMaxInterval
    ) -> (spans: [LoopEventSpan], singles: [LoopEvent]) {
        var spans: [LoopEventSpan] = []
        var singles: [LoopEvent] = []
        var run: [LoopEvent] = []

        func closeRun() {
            if let first = run.first, let last = run.last, run.count >= 2 {
                spans.append(LoopEventSpan(type: first.type, events: run, start: first.timestamp, end: last.timestamp))
            } else {
                singles.append(contentsOf: run)
            }
            run = []
        }

        for event in events.sorted(by: { $0.timestamp < $1.timestamp }) {
            if let last = run.last,
               event.type != last.type || event.timestamp.timeIntervalSince(last.timestamp) > maxInterval
            {
                closeRun()
            }
            if types.contains(event.type) {
                run.append(event)
            } else {
                closeRun()
                singles.append(event)
            }
        }
        closeRun()

        return (spans, singles)
    }
}
