import Foundation
import OrefEngine

extension ProfileError: @retroactive LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .unsupportedDIA(dia):
            return String(
                format: NSLocalizedString(
                    "DIA of %@ h is not supported: it must be more than 1 h. Check Settings › Pump Settings.",
                    comment: "Profile error. %@: the DIA in hours"
                ),
                Self.format(dia, fractionDigits: 2)
            )
        case .emptyBasalSchedule:
            return NSLocalizedString(
                "Basal profile is empty. Add a basal rate in Settings › Basal Profile.",
                comment: "Profile error"
            )
        case .lastBasalRateIsZero:
            return NSLocalizedString(
                "The last rate in the basal profile is 0 U/h, which is not supported. Check Settings › Basal Profile.",
                comment: "Profile error"
            )
        case let .unsupportedCurrentBasal(rate):
            return String(
                format: NSLocalizedString(
                    "Current basal rate of %@ U/h is not supported. Check Settings › Basal Profile.",
                    comment: "Profile error. %@: the basal rate in effect now, in U/h"
                ),
                Self.format(rate, fractionDigits: 3)
            )
        case let .unsupportedMaxDailyBasal(rate):
            return String(
                format: NSLocalizedString(
                    "The highest rate in the basal profile, %@ U/h, is not supported. Check Settings › Basal Profile.",
                    comment: "Profile error. %@: the highest basal rate of the day, in U/h"
                ),
                Self.format(rate, fractionDigits: 3)
            )
        case let .unsupportedMaxBasal(rate):
            return String(
                format: NSLocalizedString(
                    "Max Basal of %1$@ U/h is not supported: it must be at least %2$@ U/h. Check Settings › Pump Settings.",
                    comment: "Profile error. 1: the Max Basal setting, 2: the minimum, both in U/h"
                ),
                Self.format(rate, fractionDigits: 3),
                Self.format(0.1, fractionDigits: 1)
            )
        case .emptyBGTargets:
            return NSLocalizedString(
                "Target glucose schedule is empty. Add a target in Settings › Target Glucose.",
                comment: "Profile error"
            )
        case .emptyISFSchedule:
            return NSLocalizedString(
                "Insulin sensitivity schedule is empty. Add a sensitivity in Settings › Insulin Sensitivities.",
                comment: "Profile error"
            )
        case .isfScheduleDoesNotStartAtMidnight:
            return NSLocalizedString(
                "Insulin sensitivity schedule does not start at midnight. Check Settings › Insulin Sensitivities.",
                comment: "Profile error"
            )
        case let .unsupportedISF(sensitivity):
            return String(
                format: NSLocalizedString(
                    "Insulin sensitivity of %1$@ mg/dL per U is not supported: it must be at least %2$@ mg/dL per U. Check Settings › Insulin Sensitivities.",
                    comment: "Profile error. 1: the insulin sensitivity in effect now, 2: the minimum, both in mg/dL per U"
                ),
                Self.format(sensitivity, fractionDigits: 1),
                Self.format(5, fractionDigits: 0)
            )
        case .emptyCarbRatioSchedule:
            return NSLocalizedString(
                "Carb ratio schedule is empty. Add a carb ratio in Settings › Carb Ratios.",
                comment: "Profile error"
            )
        case .invalidFirstCarbRatioEntry:
            return NSLocalizedString(
                "The first carb ratio needs a start time and a ratio above 0. Check Settings › Carb Ratios.",
                comment: "Profile error"
            )
        case .carbRatiosInExchanges:
            return NSLocalizedString(
                "Carb ratios in exchanges are not supported: carb ratios must be in grams. Check Settings › Carb Ratios.",
                comment: "Profile error"
            )
        case let .inputOutOfRange(field):
            return String(
                format: NSLocalizedString(
                    "A value in %@ is not a number or is out of range.",
                    comment: "Profile error. %@: a technical name of the setting, e.g. basalProfile.rate"
                ),
                field
            )
        }
    }

    private static func format(_ value: Double, fractionDigits: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = fractionDigits
        return formatter.string(from: value as NSNumber) ?? value.description
    }
}
