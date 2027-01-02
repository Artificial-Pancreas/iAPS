import Foundation

/// The app settings oref reads through `profile.iaps`; keys, types and defaults are the app's.
public struct OrefSettings: Codable, Equatable, Sendable {
    public var closedLoop: Bool = false
    public var noCarbs: Bool = false
    // Auto ISF
    public var autoisf: Bool = false
    public var autocr: Bool = false
    public var smbDeliveryRatioBGrange: Decimal = 0
    public var smbDeliveryRatioMin: Decimal = 0.5
    public var smbDeliveryRatioMax: Decimal = 0.5
    public var autoISFhourlyChange: Decimal = 1
    public var higherISFrangeWeight: Decimal = 0
    public var lowerISFrangeWeight: Decimal = 0
    public var postMealISFweight: Decimal = 0
    public var enableBGacceleration: Bool = true
    public var bgAccelISFweight: Decimal = 0
    public var bgBrakeISFweight: Decimal = 0.10
    public var iobThresholdPercent: Decimal = 100
    public var autoisf_max: Decimal = 1.2
    public var autoisf_min: Decimal = 0.8
    // B30
    public var use_B30: Bool = false
    public var iTime_Start_Bolus: Decimal = 1.5
    public var b30targetLevel: Decimal = 100
    public var b30upperLimit: Decimal = 130
    public var b30upperdelta: Decimal = 8
    public var b30factor: Decimal = 5
    public var b30_duration: Decimal = 30
    public var nightTime: NightTimeConfiguration = .default

    public init(
        closedLoop: Bool = false,
        noCarbs: Bool = false,
        autoisf: Bool = false,
        autocr: Bool = false,
        smbDeliveryRatioBGrange: Decimal = 0,
        smbDeliveryRatioMin: Decimal = 0.5,
        smbDeliveryRatioMax: Decimal = 0.5,
        autoISFhourlyChange: Decimal = 1,
        higherISFrangeWeight: Decimal = 0,
        lowerISFrangeWeight: Decimal = 0,
        postMealISFweight: Decimal = 0,
        enableBGacceleration: Bool = true,
        bgAccelISFweight: Decimal = 0,
        bgBrakeISFweight: Decimal = 0.10,
        iobThresholdPercent: Decimal = 100,
        autoisf_max: Decimal = 1.2,
        autoisf_min: Decimal = 0.8,
        use_B30: Bool = false,
        iTime_Start_Bolus: Decimal = 1.5,
        b30targetLevel: Decimal = 100,
        b30upperLimit: Decimal = 130,
        b30upperdelta: Decimal = 8,
        b30factor: Decimal = 5,
        b30_duration: Decimal = 30,
        nightTime: NightTimeConfiguration = .default
    ) {
        self.closedLoop = closedLoop
        self.noCarbs = noCarbs
        self.autoisf = autoisf
        self.autocr = autocr
        self.smbDeliveryRatioBGrange = smbDeliveryRatioBGrange
        self.smbDeliveryRatioMin = smbDeliveryRatioMin
        self.smbDeliveryRatioMax = smbDeliveryRatioMax
        self.autoISFhourlyChange = autoISFhourlyChange
        self.higherISFrangeWeight = higherISFrangeWeight
        self.lowerISFrangeWeight = lowerISFrangeWeight
        self.postMealISFweight = postMealISFweight
        self.enableBGacceleration = enableBGacceleration
        self.bgAccelISFweight = bgAccelISFweight
        self.bgBrakeISFweight = bgBrakeISFweight
        self.iobThresholdPercent = iobThresholdPercent
        self.autoisf_max = autoisf_max
        self.autoisf_min = autoisf_min
        self.use_B30 = use_B30
        self.iTime_Start_Bolus = iTime_Start_Bolus
        self.b30targetLevel = b30targetLevel
        self.b30upperLimit = b30upperLimit
        self.b30upperdelta = b30upperdelta
        self.b30factor = b30factor
        self.b30_duration = b30_duration
        self.nightTime = nightTime
    }
}

public extension OrefSettings {
    /// Lenient: a missing or mistyped key keeps its default, unknown keys are ignored.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init()

        func read<T: Decodable>(_ key: CodingKeys, into value: inout T) {
            if let decoded = try? container.decode(T.self, forKey: key) {
                value = decoded
            }
        }

        read(.closedLoop, into: &closedLoop)
        read(.noCarbs, into: &noCarbs)
        read(.autoisf, into: &autoisf)
        read(.autocr, into: &autocr)
        read(.smbDeliveryRatioBGrange, into: &smbDeliveryRatioBGrange)
        read(.smbDeliveryRatioMin, into: &smbDeliveryRatioMin)
        read(.smbDeliveryRatioMax, into: &smbDeliveryRatioMax)
        read(.autoISFhourlyChange, into: &autoISFhourlyChange)
        read(.higherISFrangeWeight, into: &higherISFrangeWeight)
        read(.lowerISFrangeWeight, into: &lowerISFrangeWeight)
        read(.postMealISFweight, into: &postMealISFweight)
        read(.enableBGacceleration, into: &enableBGacceleration)
        read(.bgAccelISFweight, into: &bgAccelISFweight)
        read(.bgBrakeISFweight, into: &bgBrakeISFweight)
        read(.iobThresholdPercent, into: &iobThresholdPercent)
        read(.autoisf_max, into: &autoisf_max)
        read(.autoisf_min, into: &autoisf_min)
        read(.use_B30, into: &use_B30)
        read(.iTime_Start_Bolus, into: &iTime_Start_Bolus)
        read(.b30targetLevel, into: &b30targetLevel)
        read(.b30upperLimit, into: &b30upperLimit)
        read(.b30upperdelta, into: &b30upperdelta)
        read(.b30factor, into: &b30factor)
        read(.b30_duration, into: &b30_duration)
        read(.nightTime, into: &nightTime)
    }
}
