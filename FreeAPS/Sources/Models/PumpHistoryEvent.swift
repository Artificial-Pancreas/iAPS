import Foundation
import OrefModels

typealias PumpHistoryEvent = OrefModels.PumpHistoryEvent
typealias EventType = OrefModels.EventType
typealias TempType = OrefModels.TempType

extension PumpHistoryEvent: JSON {}
extension EventType: JSON {}
extension TempType: JSON {}

struct PumpHistoryEventIdentity: Equatable, Hashable {
    let type: EventType
    let timestamp: Date
}

extension PumpHistoryEvent {
    // this is used by the pump history storage to update the existing entries
    var identity: PumpHistoryEventIdentity {
        PumpHistoryEventIdentity(
            type: type,
            timestamp: timestamp.truncatedToSecond
        )
    }
}
