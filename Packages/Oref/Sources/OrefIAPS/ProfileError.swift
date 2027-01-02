import Foundation
import OrefCore

/// Why a profile could not be built.
public enum ProfileError: Error, Equatable, Sendable, CustomStringConvertible {
    /// DIA must be greater than 1 h.
    case unsupportedDIA(Double)
    case emptyBasalSchedule
    /// A rate of the schedule is below `ProfileLookup.minimumBasalRate`, wherever it is.
    case basalRateBelowMinimum
    /// The basal rate in effect now rounds to 0.
    case unsupportedCurrentBasal(Double)
    case unsupportedMaxDailyBasal(Double)
    /// Max basal must be at least 0.1 U/h.
    case unsupportedMaxBasal(Double)
    case emptyBGTargets
    case emptyISFSchedule
    case isfScheduleDoesNotStartAtMidnight
    /// ISF in effect is below 5 mg/dL per U.
    case unsupportedISF(Double)
    case emptyCarbRatioSchedule
    /// The first entry has an empty `start` or a zero `ratio`.
    case invalidFirstCarbRatioEntry
    /// Only grams are supported; the app converts a file in exchanges when it starts.
    case carbRatiosInExchanges
    /// Not finite, or magnitude not below `IAPSAlgorithm.inputMagnitudeLimit`.
    case inputOutOfRange(field: String)

    public var description: String {
        switch self {
        case let .unsupportedDIA(dia): "DIA of \(dia) is not supported (must be greater than 1)"
        case .emptyBasalSchedule: "basal schedule is empty"
        case .basalRateBelowMinimum:
            "bad basal schedule: a rate is below the minimum of \(ProfileLookup.minimumBasalRate) U/h"
        case let .unsupportedCurrentBasal(rate): "current_basal of \(rate) is not supported"
        case let .unsupportedMaxDailyBasal(rate): "max_daily_basal of \(rate) is not supported"
        case let .unsupportedMaxBasal(rate): "max_basal of \(rate) is not supported (must be at least 0.1)"
        case .emptyBGTargets: "BG target schedule is empty"
        case .emptyISFSchedule: "ISF schedule is empty"
        case .isfScheduleDoesNotStartAtMidnight: "ISF schedule does not start at offset 0"
        case let .unsupportedISF(sens): "ISF of \(sens) is not supported (must be at least 5)"
        case .emptyCarbRatioSchedule: "carb ratio schedule is empty"
        case .invalidFirstCarbRatioEntry: "carb ratio schedule's first entry needs a start and a non-zero ratio"
        case .carbRatiosInExchanges: "carb ratios in exchanges are not supported (grams only)"
        case let .inputOutOfRange(field): "input \(field) is not a number or is out of range"
        }
    }
}

extension ProfileError {
    init(_ error: ProfileLookupError) {
        self = switch error {
        case .emptyBasalSchedule: .emptyBasalSchedule
        case .basalRateBelowMinimum: .basalRateBelowMinimum
        case .emptyBGTargets: .emptyBGTargets
        case .emptyISFSchedule: .emptyISFSchedule
        case .isfScheduleDoesNotStartAtMidnight: .isfScheduleDoesNotStartAtMidnight
        case .emptyCarbRatioSchedule: .emptyCarbRatioSchedule
        case .carbRatiosInExchanges: .carbRatiosInExchanges
        }
    }
}
