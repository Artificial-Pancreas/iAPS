import Foundation

public struct OrefGlucoseRecord: Codable, Sendable {
    /// The reading's time, ms since 1970: the only time field oref reads.
    public let date: Int
    public let dateString: String?
    public let sgv: Int?
    public let glucose: Int?
    public let type: String? // TODO: GlucoseType?
    public let noise: Int?

    public init(
        date: Int,
        dateString: String?,
        sgv: Int?,
        glucose: Int?,
        type: String?,
        noise: Int?
    ) {
        self.date = date
        self.dateString = dateString
        self.sgv = sgv
        self.glucose = glucose
        self.type = type
        self.noise = noise
    }
}

extension OrefGlucoseRecord {
    enum CodingKeys: String, CodingKey {
        case date
        case dateString
        case sgv
        case glucose
        case type
        case noise
    }
}
