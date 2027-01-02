import Foundation

public struct RecentCarbs: Codable, Sendable {
    public var carbs: Double
    public var nsCarbs: Double
    public var bwCarbs: Double
    public var journalCarbs: Double
    public var mealCOB: Double
    public var currentDeviation: Double?
    public var maxDeviation: Double
    public var minDeviation: Double
    public var slopeFromMaxDeviation: Double
    public var slopeFromMinDeviation: Double
    public var allDeviations: [Double]
    public var lastCarbTime: Double?
    public var bwFound: Bool

    public init(
        carbs: Double,
        nsCarbs: Double,
        bwCarbs: Double,
        journalCarbs: Double,
        mealCOB: Double,
        currentDeviation: Double? = nil,
        maxDeviation: Double,
        minDeviation: Double,
        slopeFromMaxDeviation: Double,
        slopeFromMinDeviation: Double,
        allDeviations: [Double],
        lastCarbTime: Double? = nil,
        bwFound: Bool
    ) {
        self.carbs = carbs
        self.nsCarbs = nsCarbs
        self.bwCarbs = bwCarbs
        self.journalCarbs = journalCarbs
        self.mealCOB = mealCOB
        self.currentDeviation = currentDeviation
        self.maxDeviation = maxDeviation
        self.minDeviation = minDeviation
        self.slopeFromMaxDeviation = slopeFromMaxDeviation
        self.slopeFromMinDeviation = slopeFromMinDeviation
        self.allDeviations = allDeviations
        self.lastCarbTime = lastCarbTime
        self.bwFound = bwFound
    }
}

extension RecentCarbs {
    private enum CodingKeys: String, CodingKey {
        case carbs
        case nsCarbs
        case bwCarbs
        case journalCarbs
        case mealCOB
        case currentDeviation
        case maxDeviation
        case minDeviation
        case slopeFromMaxDeviation
        case slopeFromMinDeviation
        case allDeviations
        case lastCarbTime
        case bwFound
    }
}
