import Foundation

struct BasalProfileEntry: JSON, Equatable {
    let start: String
    let minutes: Int
    let rate: Decimal
}

protocol BasalProfileObserver {
    func basalProfileDidChange(_ basalProfile: [BasalProfileEntry])
}

extension BasalProfileEntry {
    private enum CodingKeys: String, CodingKey {
        case start
        case minutes
        case rate
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let start = try container.decode(String.self, forKey: .start)
        let minutes = try container.decode(Int.self, forKey: .minutes)
        let rate = try Decimal(floatLiteral: container.decode(Double.self, forKey: .rate))

        self = BasalProfileEntry(start: start, minutes: minutes, rate: rate)
    }
}

extension Array where Element == BasalProfileEntry {
    /// The profile with every rate moved to the nearest one the pump can deliver at this insulin concentration.
    /// The pump is sent `rate / concentration`, so that is the value that has to be one of its supported rates.
    func roundedForPump(supportedBasalRates: [Double], concentration: Double) -> [BasalProfileEntry] {
        guard supportedBasalRates.isNotEmpty, concentration > 0 else { return self }
        return map { entry in
            let wanted = Double(entry.rate) / concentration
            let pumpRate = supportedBasalRates.min { abs($0 - wanted) < abs($1 - wanted) } ?? wanted
            var rate = Decimal(pumpRate) * Decimal(concentration)
            var exact = rate
            NSDecimalRound(&rate, &exact, 4, .plain)
            return BasalProfileEntry(start: entry.start, minutes: entry.minutes, rate: rate)
        }
    }
}
