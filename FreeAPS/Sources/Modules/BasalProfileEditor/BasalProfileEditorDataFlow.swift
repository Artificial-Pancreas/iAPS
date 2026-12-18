import Combine
import Foundation

enum BasalProfileEditor {
    enum Config {}

    /// The rates the editor offers, in real U/hr. The pump is sent `rate / concentration`, so these are the pump's own
    /// rates times the concentration: every one of them can be delivered as it is.
    static func rateValues(supportedBasalRates: [Decimal]?, concentration: Double) -> [Decimal] {
        guard let supportedBasalRates, supportedBasalRates.isNotEmpty, concentration > 0 else {
            return stride(from: 5.0, to: 1001.0, by: 5.0).map { ($0.decimal ?? .zero) / 100 }
        }
        let scaled = supportedBasalRates.map { pumpRate -> Decimal in
            var rate = pumpRate * Decimal(concentration)
            var exact = rate
            NSDecimalRound(&rate, &exact, 4, .plain)
            return rate
        }
        return Array(Set(scaled)).sorted()
    }

    /// Where a saved rate is in the list; the nearest one (the lower of two) when it isn't there.
    static func rateIndex(for rate: Decimal, in rateValues: [Decimal]) -> Int {
        rateValues.indices.min { abs(rateValues[$0] - rate) < abs(rateValues[$1] - rate) } ?? 0
    }

    class Item: Identifiable, Hashable, Equatable {
        let id = UUID()
        var rateIndex = 0
        var timeIndex = 0

        init(rateIndex: Int, timeIndex: Int) {
            self.rateIndex = rateIndex
            self.timeIndex = timeIndex
        }

        static func == (lhs: Item, rhs: Item) -> Bool {
            lhs.timeIndex == rhs.timeIndex
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(timeIndex)
        }
    }
}

protocol BasalProfileEditorProvider: Provider {
    var profile: [BasalProfileEntry] { get }
    var supportedBasalRates: [Decimal]? { get }
    func saveProfile(_ profile: [BasalProfileEntry]) -> AnyPublisher<Void, Error>
}
