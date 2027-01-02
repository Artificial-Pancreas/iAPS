import Foundation

public enum MicroNutrient: String, CaseIterable, Codable, Identifiable, Sendable {
    public var id: String { rawValue }

    // MARK: - Vitamins

    case vitaminA
    case vitaminB1
    case vitaminB2
    case vitaminB3
    case vitaminB5
    case vitaminB6
    case vitaminB7
    case vitaminB9
    case vitaminB12
    case vitaminC
    case vitaminD
    case vitaminE
    case vitaminK

    // MARK: - Minerals

    case calcium
    case iron
    case magnesium
    case potassium
    case zinc
    case phosphorus
    case copper
    case manganese
    case selenium
    case iodine
    case salt
}

public struct MicronutrientValue: Identifiable, Equatable, Codable, Hashable, Sendable {
    public let id: UUID
    public let substance: MicroNutrient
    public var amount: Decimal
    public var amountPer100: Decimal

    public init(
        id: UUID = UUID(),
        substance: MicroNutrient,
        amount: Decimal,
        amountPer100: Decimal
    ) {
        self.id = id
        self.substance = substance
        self.amount = amount
        self.amountPer100 = amountPer100
    }

    enum CodingKeys: String, CodingKey {
        case id
        case substance
        case amount
        case amountPer100
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()

        let rawSubstance = try container.decode(String.self, forKey: .substance)

        guard let substance = MicroNutrient(
            rawValue: rawSubstance.lowercased()
        ) else {
            throw DecodingError.dataCorruptedError(
                forKey: .substance,
                in: container,
                debugDescription: "Unknown micronutrient: \(rawSubstance)"
            )
        }

        self.substance = substance

        amount = try container.decode(Decimal.self, forKey: .amount)

        amountPer100 = try container.decodeIfPresent(
            Decimal.self,
            forKey: .amountPer100
        ) ?? 0
    }
}

struct SafeMicronutrientValue: Decodable, Sendable {
    let value: MicronutrientValue?

    init(from decoder: Decoder) throws {
        do {
            value = try MicronutrientValue(from: decoder)
        } catch {
            value = nil
        }
    }
}
