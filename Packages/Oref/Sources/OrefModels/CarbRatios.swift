import Foundation

public struct CarbRatios: Codable, Sendable {
    public let units: CarbUnit
    public let schedule: [CarbRatioEntry]

    public init(units: CarbUnit, schedule: [CarbRatioEntry]) {
        self.units = units
        self.schedule = schedule
    }
}

public struct CarbRatioEntry: Codable, Sendable {
    public let start: String
    public let offset: Int
    public let ratio: Decimal

    public init(start: String, offset: Int, ratio: Decimal) {
        self.start = start
        self.offset = offset
        self.ratio = ratio
    }
}

public enum CarbUnit: String, Codable, Sendable {
    case grams
    case exchanges
}

extension CarbRatioEntry {
    private enum CodingKeys: String, CodingKey {
        case start
        case offset
        case ratio
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let start = try container.decode(String.self, forKey: .start)
        let offset = try container.decode(Int.self, forKey: .offset)
        let ratio = try container.decode(Decimal.self, forKey: .ratio)

        self = CarbRatioEntry(start: start, offset: offset, ratio: ratio)
    }
}
