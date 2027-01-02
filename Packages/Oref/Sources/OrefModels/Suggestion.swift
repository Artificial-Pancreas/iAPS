import Foundation

public struct Suggestion: Codable, Equatable, Sendable {
    public var reason: String
    public var units: Decimal?
    public let insulinReq: Decimal?
    public let eventualBG: Int?
    public let sensitivityRatio: Decimal?
    public var rate: Decimal?
    public var duration: Int?
    public let iob: Decimal?
    public let cob: Decimal?
    public var predictions: Predictions?
    public var deliverAt: Date?
    public let carbsReq: Decimal?
    public var temp: TempType?
    public let bg: Decimal?
    public let reservoir: Decimal?
    public var timestamp: Date?
    public var recieved: Bool?
    public var targetBG: Decimal?
    public var error: String?
    public var bgi: Decimal?
    public var deviation: Decimal?
    public var isf: Decimal?
    public var cr: Decimal?
    // added by iAPS after oref0 returns
    public var iaps: SuggestionExtraFields?

    public init(
        reason: String,
        units: Decimal? = nil,
        insulinReq: Decimal?,
        eventualBG: Int?,
        sensitivityRatio: Decimal?,
        rate: Decimal? = nil,
        duration: Int? = nil,
        iob: Decimal?,
        cob: Decimal?,
        predictions: Predictions? = nil,
        deliverAt: Date? = nil,
        carbsReq: Decimal?,
        temp: TempType? = nil,
        bg: Decimal?,
        reservoir: Decimal?,
        timestamp: Date? = nil,
        recieved: Bool? = nil,
        targetBG: Decimal? = nil,
        error: String? = nil,
        bgi: Decimal? = nil,
        deviation: Decimal? = nil,
        isf: Decimal? = nil,
        cr: Decimal? = nil,
        iaps: SuggestionExtraFields? = nil
    ) {
        self.reason = reason
        self.units = units
        self.insulinReq = insulinReq
        self.eventualBG = eventualBG
        self.sensitivityRatio = sensitivityRatio
        self.rate = rate
        self.duration = duration
        self.iob = iob
        self.cob = cob
        self.predictions = predictions
        self.deliverAt = deliverAt
        self.carbsReq = carbsReq
        self.temp = temp
        self.bg = bg
        self.reservoir = reservoir
        self.timestamp = timestamp
        self.recieved = recieved
        self.targetBG = targetBG
        self.error = error
        self.bgi = bgi
        self.deviation = deviation
        self.isf = isf
        self.cr = cr
        self.iaps = iaps
    }
}

public struct SuggestionExtraFields: Codable, Equatable, Sendable {
    public let aisfReasons: String?
    public let maxSafeBasal: Decimal?
    public let units: GlucoseUnits?
    public let overrideActive: Bool
    public let totalDailyDose: Decimal?
    public let isf: Decimal?
    public let cr: Decimal?
    public let minPredBG: Decimal?

    public init(
        aisfReasons: String?,
        maxSafeBasal: Decimal?,
        units: GlucoseUnits?,
        overrideActive: Bool,
        totalDailyDose: Decimal?,
        isf: Decimal?,
        cr: Decimal?,
        minPredBG: Decimal?
    ) {
        self.aisfReasons = aisfReasons
        self.maxSafeBasal = maxSafeBasal
        self.units = units
        self.overrideActive = overrideActive
        self.totalDailyDose = totalDailyDose
        self.isf = isf
        self.cr = cr
        self.minPredBG = minPredBG
    }
}

public struct Predictions: Codable, Equatable, Sendable {
    public let iob: [Int]?
    public let zt: [Int]?
    public let cob: [Int]?
    public let uam: [Int]?

    public init(iob: [Int]?, zt: [Int]?, cob: [Int]?, uam: [Int]?) {
        self.iob = iob
        self.zt = zt
        self.cob = cob
        self.uam = uam
    }
}

extension Suggestion {
    private enum CodingKeys: String, CodingKey {
        case reason
        case units
        case insulinReq
        case eventualBG
        case sensitivityRatio
        case rate
        case duration
        case iob = "IOB"
        case cob = "COB"
        case predictions = "predBGs"
        case deliverAt
        case carbsReq
        case temp
        case bg
        case reservoir
        case timestamp
        case recieved
        case targetBG = "target_bg"
        case error
        case bgi = "BGI"
        case deviation
        case isf = "ISF"
        case cr = "CR"
        case iaps
    }
}

extension Predictions {
    private enum CodingKeys: String, CodingKey {
        case iob = "IOB"
        case zt = "ZT"
        case cob = "COB"
        case uam = "UAM"
    }
}
