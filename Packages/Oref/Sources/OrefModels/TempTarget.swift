import Foundation

public struct TempTarget: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id = UUID().uuidString
    public let name: String?
    public var createdAt: Date
    public let targetTop: Decimal?
    public let targetBottom: Decimal?
    public let duration: Decimal
    public let enteredBy: String?
    public let reason: String?

    public init(
        id: String = UUID().uuidString,
        name: String?,
        createdAt: Date,
        targetTop: Decimal?,
        targetBottom: Decimal?,
        duration: Decimal,
        enteredBy: String?,
        reason: String?
    ) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.targetTop = targetTop
        self.targetBottom = targetBottom
        self.duration = duration
        self.enteredBy = enteredBy
        self.reason = reason
    }

    /// Entries are matched by `createdAt` only, as storage does.
    public static func == (lhs: TempTarget, rhs: TempTarget) -> Bool {
        lhs.createdAt == rhs.createdAt
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(createdAt)
    }
}

extension TempTarget {
    private enum CodingKeys: String, CodingKey {
        case id = "_id"
        case name
        case createdAt = "created_at"
        case targetTop
        case targetBottom
        case duration
        case enteredBy
        case reason
    }
}
