import Foundation

public struct CarbsEntry: Codable, Equatable, Hashable, Sendable {
    public let id: String?
    public var createdAt: Date
    public let actualDate: Date?
    public var carbs: Decimal
    public let fat: Decimal?
    public let protein: Decimal?
    public let fiber: Decimal?
    public let note: String?
    public let enteredBy: String?
    public let isFPU: Bool?

    public var micronutrient: [MicronutrientValue]?

    /// A downloaded Nightscout treatment only: its `id` field, the local id iAPS uploaded it with (never stored)
    public var uploadedID: String? = nil

    public init(
        id: String?,
        createdAt: Date,
        actualDate: Date?,
        carbs: Decimal,
        fat: Decimal?,
        protein: Decimal?,
        fiber: Decimal?,
        note: String?,
        enteredBy: String?,
        isFPU: Bool?,
        micronutrient: [MicronutrientValue]? = nil,
        uploadedID: String? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.actualDate = actualDate
        self.carbs = carbs
        self.fat = fat
        self.protein = protein
        self.fiber = fiber
        self.note = note
        self.enteredBy = enteredBy
        self.isFPU = isFPU
        self.micronutrient = micronutrient
        self.uploadedID = uploadedID
    }

    public static func == (lhs: CarbsEntry, rhs: CarbsEntry) -> Bool {
        lhs.createdAt == rhs.createdAt
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(createdAt)
    }
}

extension CarbsEntry {
    private enum CodingKeys: String, CodingKey {
        case id = "_id"
        case createdAt = "created_at"
        case actualDate
        case carbs
        case fat
        case protein
        case fiber
        case note
        case enteredBy
        case isFPU
        case micronutrient
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        id = try container.decodeIfPresent(String.self, forKey: .id)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        actualDate = try container.decodeIfPresent(Date.self, forKey: .actualDate)
        carbs = try container.decode(Decimal.self, forKey: .carbs)
        // lenient: Nightscout's careportal stores fat and protein as the form's strings
        fat = Self.lenientDecimal(container, .fat)
        protein = Self.lenientDecimal(container, .protein)
        fiber = Self.lenientDecimal(container, .fiber)
        note = try container.decodeIfPresent(String.self, forKey: .note)
        enteredBy = try container.decodeIfPresent(String.self, forKey: .enteredBy)
        isFPU = try container.decodeIfPresent(Bool.self, forKey: .isFPU)

        let wrapped = try container.decodeIfPresent(
            [SafeMicronutrientValue].self,
            forKey: .micronutrient
        ) ?? []

        micronutrient = wrapped.compactMap(\.value)

        let nightscout = try decoder.container(keyedBy: NightscoutKeys.self)
        uploadedID = try? nightscout.decodeIfPresent(String.self, forKey: .uploadedID)
    }

    private enum NightscoutKeys: String, CodingKey {
        case uploadedID = "id"
    }

    /// A number, or a string of one; anything else (or nothing) is nil
    private static func lenientDecimal(_ container: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Decimal? {
        if let value = try? container.decodeIfPresent(Decimal.self, forKey: key) {
            return value
        }
        guard let string = try? container.decodeIfPresent(String.self, forKey: key) else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespaces)
        guard let number = Double(trimmed), number.isFinite else { return nil }
        return Decimal(string: trimmed, locale: Locale(identifier: "en_US_POSIX"))
    }
}
