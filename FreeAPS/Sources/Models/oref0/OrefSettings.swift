import Foundation

typealias OrefSettings = OrefModels.OrefSettings

extension OrefSettings {
    init(_ settings: FreeAPSSettings) {
        self.init(
            closedLoop: settings.closedLoop,
            noCarbs: settings.noCarbs,
            autoisf: settings.autoisf,
            autocr: settings.autocr,
            smbDeliveryRatioBGrange: settings.smbDeliveryRatioBGrange,
            smbDeliveryRatioMin: settings.smbDeliveryRatioMin,
            smbDeliveryRatioMax: settings.smbDeliveryRatioMax,
            autoISFhourlyChange: settings.autoISFhourlyChange,
            higherISFrangeWeight: settings.higherISFrangeWeight,
            lowerISFrangeWeight: settings.lowerISFrangeWeight,
            postMealISFweight: settings.postMealISFweight,
            enableBGacceleration: settings.enableBGacceleration,
            bgAccelISFweight: settings.bgAccelISFweight,
            bgBrakeISFweight: settings.bgBrakeISFweight,
            iobThresholdPercent: settings.iobThresholdPercent,
            autoisf_max: settings.autoisf_max,
            autoisf_min: settings.autoisf_min,
            use_B30: settings.use_B30,
            iTime_Start_Bolus: settings.iTime_Start_Bolus,
            b30targetLevel: settings.b30targetLevel,
            b30upperLimit: settings.b30upperLimit,
            b30upperdelta: settings.b30upperdelta,
            b30factor: settings.b30factor,
            b30_duration: settings.b30_duration,
            nightTime: settings.nightTime
        )
    }
}
