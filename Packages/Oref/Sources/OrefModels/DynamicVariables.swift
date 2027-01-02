import Foundation

public struct DynamicVariables: Codable, Sendable {
    public var average_total_data: Decimal
    public var weightedAverage: Decimal
    public var weigthPercentage: Decimal
    public var past2hoursAverage: Decimal
    public var date: Date
    public var isEnabled: Bool
    public var presetActive: Bool
    public var overridePercentage: Decimal
    public var useOverride: Bool
    public var duration: Decimal
    public var unlimited: Bool
    public var hbt: Decimal
    public var overrideTarget: Decimal
    public var smbIsOff: Bool
    public var advancedSettings: Bool
    public var isfAndCr: Bool
    public var isf: Bool
    public var cr: Bool
    public var basal: Bool
    public var smbIsAlwaysOff: Bool
    public var start: Decimal
    public var end: Decimal
    public var smbMinutes: Decimal
    public var uamMinutes: Decimal
    public var maxIOB: Decimal
    public var overrideMaxIOB: Bool
    public var preset: String
    public var autoISFoverrides: AutoISFsettings
    public var aisfOverridden: Bool

    public init(
        average_total_data: Decimal,
        weightedAverage: Decimal,
        weigthPercentage: Decimal,
        past2hoursAverage: Decimal,
        date: Date,
        isEnabled: Bool,
        presetActive: Bool,
        overridePercentage: Decimal,
        useOverride: Bool,
        duration: Decimal,
        unlimited: Bool,
        hbt: Decimal,
        overrideTarget: Decimal,
        smbIsOff: Bool,
        advancedSettings: Bool,
        isfAndCr: Bool,
        isf: Bool,
        cr: Bool,
        basal: Bool,
        smbIsAlwaysOff: Bool,
        start: Decimal,
        end: Decimal,
        smbMinutes: Decimal,
        uamMinutes: Decimal,
        maxIOB: Decimal,
        overrideMaxIOB: Bool,
        preset: String,
        autoISFoverrides: AutoISFsettings,
        aisfOverridden: Bool
    ) {
        self.average_total_data = average_total_data
        self.weightedAverage = weightedAverage
        self.weigthPercentage = weigthPercentage
        self.past2hoursAverage = past2hoursAverage
        self.date = date
        self.isEnabled = isEnabled
        self.presetActive = presetActive
        self.overridePercentage = overridePercentage
        self.useOverride = useOverride
        self.duration = duration
        self.unlimited = unlimited
        self.hbt = hbt
        self.overrideTarget = overrideTarget
        self.smbIsOff = smbIsOff
        self.advancedSettings = advancedSettings
        self.isfAndCr = isfAndCr
        self.isf = isf
        self.cr = cr
        self.basal = basal
        self.smbIsAlwaysOff = smbIsAlwaysOff
        self.start = start
        self.end = end
        self.smbMinutes = smbMinutes
        self.uamMinutes = uamMinutes
        self.maxIOB = maxIOB
        self.overrideMaxIOB = overrideMaxIOB
        self.preset = preset
        self.autoISFoverrides = autoISFoverrides
        self.aisfOverridden = aisfOverridden
    }
}

extension DynamicVariables {
    private enum CodingKeys: String, CodingKey {
        case average_total_data
        case weightedAverage
        case weigthPercentage
        case past2hoursAverage
        case date
        case isEnabled
        case presetActive
        case overridePercentage
        case useOverride
        case duration
        case unlimited
        case hbt
        case overrideTarget
        case smbIsOff
        case advancedSettings
        case isfAndCr
        case isf
        case cr
        case basal
        case smbIsAlwaysOff
        case start
        case end
        case smbMinutes
        case uamMinutes
        case maxIOB
        case overrideMaxIOB
        case preset
        case autoISFoverrides
        case aisfOverridden
    }
}
