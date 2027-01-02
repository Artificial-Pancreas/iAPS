import Foundation
import OrefModels

typealias IOBEntry = OrefModels.IOBEntry

extension IOBEntry.WithZeroTemp: JSON {}
extension IOBEntry.LastTemp: JSON {}

struct IOBEntryShort: Equatable, Comparable {
    let time: Date
    let iob: Decimal
    let activity: Decimal

    static func < (lhs: IOBEntryShort, rhs: IOBEntryShort) -> Bool {
        rhs.time < lhs.time
    }
}
