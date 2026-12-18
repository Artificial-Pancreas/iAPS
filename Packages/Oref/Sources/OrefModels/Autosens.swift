import Foundation

public struct Autosens: Codable, Sendable {
    public let ratio: Decimal
    public let newisf: Decimal?
    public var timestamp: Date?

    public init(ratio: Decimal, newisf: Decimal?, timestamp: Date? = nil) {
        self.ratio = ratio
        self.newisf = newisf
        self.timestamp = timestamp
    }
}
