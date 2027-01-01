import Combine
import LoopKit
import LoopKitUI

enum PumpConfig {
    enum Config {}

    struct PumpInitialSettings {
        let maxBolusUnits: Double
        let maxBasalRateUnitsPerHour: Double
        let basalSchedule: BasalRateSchedule
    }

    /// The schedule a new pump is set up with, in the pump's own units (like the basal editor's sync).
    /// nil when the saved profile can't be used as it is: setup must stop then, never fall back to a default.
    static func initialBasalSchedule(from profile: [BasalProfileEntry]?, concentration: Double) -> BasalRateSchedule? {
        guard let profile, let first = profile.first, first.minutes == 0,
              zip(profile, profile.dropFirst()).allSatisfy({ $0.minutes < $1.minutes }),
              profile.allSatisfy({ $0.minutes < 24 * 60 && $0.rate >= 0 && $0.rate.isFinite }),
              concentration > 0
        else { return nil }

        return BasalRateSchedule(
            dailyItems: profile.map {
                RepeatingScheduleValue(startTime: TimeInterval($0.minutes * 60), value: Double($0.rate) / concentration)
            }
        )
    }
}

struct PumpDisplayState {
    let name: String
    let image: UIImage?
}

protocol PumpConfigProvider: Provider {
    func pumpSettings() -> PumpSettings
    func initialBasalSchedule() -> BasalRateSchedule?
}
