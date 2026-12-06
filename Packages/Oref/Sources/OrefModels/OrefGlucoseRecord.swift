import Foundation

public struct OrefGlucoseRecord: Codable, Sendable {
    public let date: Int?
    public let displayTime: String?
    public let dateString: String?
    public let sgv: Int?
    public let glucose: Int?
    public let type: String? // TODO: GlucoseType?
    public let noise: Int?

    public init(
        date: Int?,
        displayTime: String?,
        dateString: String?,
        sgv: Int?,
        glucose: Int?,
        type: String?,
        noise: Int?
    ) {
        self.date = date
        self.displayTime = displayTime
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
        case displayTime = "display_time"
        case dateString
        case sgv
        case glucose
        case type
        case noise
    }
}
