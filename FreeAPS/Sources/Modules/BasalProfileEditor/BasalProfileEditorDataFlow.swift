import Foundation

enum BasalProfileEditor {
    enum Config {}

    /// The rates the editor offers, in real U/hr. The pump is sent `rate / concentration`, so these are the pump's own
    /// rates times the concentration: every one of them can be delivered as it is. Without those a schedule may not have.
    static func rateValues(supportedBasalRates: [Double]?, concentration: Double) -> [Decimal] {
        guard let supportedBasalRates, supportedBasalRates.isNotEmpty, concentration > 0 else {
            return Rates.offered(from: stride(from: 5.0, to: 1001.0, by: 5.0).map { Decimal($0) / 100 })
        }
        let scaled = supportedBasalRates.map { (Decimal($0) * Decimal(concentration)).roundedBasalRate }
        return Rates.offered(from: Array(Set(scaled))).sorted()
    }

    /// Where a saved rate is in the list; the nearest one (the lower of two) when it isn't there.
    static func rateIndex(for rate: Decimal, in rateValues: [Decimal]) -> Int {
        rateValues.indices.min { abs(rateValues[$0] - rate) < abs(rateValues[$1] - rate) } ?? 0
    }

    class Item: Identifiable, Hashable, Equatable {
        let id = UUID()
        var rateIndex = 0
        var timeIndex = 0
        /// The stored rate is not one a schedule may have: `rateIndex` is the lowest offered rate instead.
        var rateReplaced: Bool

        init(rateIndex: Int, timeIndex: Int, rateReplaced: Bool = false) {
            self.rateIndex = rateIndex
            self.timeIndex = timeIndex
            self.rateReplaced = rateReplaced
        }

        static func == (lhs: Item, rhs: Item) -> Bool {
            lhs.timeIndex == rhs.timeIndex
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(timeIndex)
        }
    }
}

protocol BasalProfileEditorProvider: Provider {}
