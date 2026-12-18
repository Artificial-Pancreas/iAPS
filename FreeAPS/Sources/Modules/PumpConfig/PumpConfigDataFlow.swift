import LoopKit
import LoopKitUI

enum PumpConfig {
    enum Config {}

    struct PumpInitialSettings {
        let maxBolusUnits: Double
        let maxBasalRateUnitsPerHour: Double
        let basalSchedule: BasalRateSchedule
    }

    /// The schedule a new pump is set up with, in the pump's own units.
    /// nil when the saved profile can't be used as it is: setup must stop then, never fall back to a default.
    /// With the rates a pump of that kind can be given, each one is moved to the nearest of them (the saved profile
    /// stays as it is: Pump config asks for it to be saved once the pump is there). Throws what `checkedForPump` refuses.
    static func initialBasalSchedule(
        from profile: [BasalProfileEntry]?,
        concentration: Double,
        supportedBasalRates: [Double] = [],
        maximumEntryCount: Int? = nil
    ) throws -> BasalRateSchedule? {
        guard let profile else { return nil }
        let rounded = try profile.checkedForPump(
            supportedBasalRates: supportedBasalRates,
            concentration: concentration,
            maximumEntryCount: maximumEntryCount
        )
        return BasalRateSchedule(
            dailyItems: rounded.pumpScheduleItems(supportedBasalRates: supportedBasalRates, concentration: concentration)
        )
    }
}

protocol PumpConfigProvider: Provider {}
