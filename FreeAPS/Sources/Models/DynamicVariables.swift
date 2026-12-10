import Foundation
import OrefModels

typealias DynamicVariables = OrefModels.DynamicVariables

extension DynamicVariables: JSON {}

// TDD
struct Basal {
    var amount: Decimal
    var noneComputed: Date?
    var nonComputedAmount: Decimal
    var time: Date?
    var duration: Double?
}

struct SkippedBasals {
    var amount: Decimal
    var time: Date?
    var duration: Double?
}

struct Reduce {
    var amount: Decimal?
}
