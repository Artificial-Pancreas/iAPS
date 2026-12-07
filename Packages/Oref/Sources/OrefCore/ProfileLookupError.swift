import Foundation

/// Why a schedule lookup failed.
public enum ProfileLookupError: Error, Equatable, Sendable {
    case emptyBasalSchedule
    case lastBasalRateIsZero
    case emptyBGTargets
    case emptyISFSchedule
    case isfScheduleDoesNotStartAtMidnight
    case emptyCarbRatioSchedule
    /// Only grams are supported.
    case carbRatiosInExchanges
}
