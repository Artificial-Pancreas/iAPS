import Foundation

/// Why a schedule lookup failed.
public enum ProfileLookupError: Error, Equatable, Sendable {
    case emptyBasalSchedule
    /// A rate of the schedule is below `ProfileLookup.minimumBasalRate`, or not a number.
    case basalRateBelowMinimum
    case emptyBGTargets
    case emptyISFSchedule
    case isfScheduleDoesNotStartAtMidnight
    case emptyCarbRatioSchedule
    /// Only grams are supported.
    case carbRatiosInExchanges
}
