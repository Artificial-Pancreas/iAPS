import Foundation
import OrefCore
import OrefModels

public extension IAPSAlgorithm {
    /// One sensitivity detection over the most recent `deviations` deviations.
    typealias AutosensDetector = (
        _ profile: Profile,
        _ glucose: [OrefGlucoseRecord],
        _ pumpHistory: [PumpHistoryEvent],
        _ basalProfile: [BasalProfileEntry],
        _ carbs: [CarbsEntry],
        _ tempTargets: [TempTarget],
        _ deviations: Int,
        _ clock: Date,
        _ timeZone: TimeZone
    ) throws -> Autosens

    /// Autosens as iAPS runs it (iAPS `prepare/autosens.js`): the more sensitive of an 8 h and a 24 h detection.
    ///
    /// The detection with the lower ratio, whole; the 24 h one on a tie. Both run at the same `clock`.
    /// With too little glucose the ratio is 1, without an adjusted ISF, and `detect` is not called.
    static func autosens(
        profile: Profile,
        glucose: [OrefGlucoseRecord],
        pumpHistory: [PumpHistoryEvent],
        basalProfile: [BasalProfileEntry],
        carbs: [CarbsEntry],
        tempTargets: [TempTarget],
        clock: Date,
        timeZone: TimeZone,
        detect: AutosensDetector = Oref0.autosens
    ) throws -> Autosens {
        guard glucose.count >= autosensMinimumGlucoseRecords else {
            return Autosens(ratio: 1, newisf: nil)
        }

        func run(_ deviations: Int) throws -> Autosens {
            try detect(profile, glucose, pumpHistory, basalProfile, carbs, tempTargets, deviations, clock, timeZone)
        }
        let short = try run(autosensShortLookback)
        let long = try run(autosensLongLookback)

        return short.ratio < long.ratio ? short : long
    }
}

/// Fewer glucose records than this give a ratio of 1.
private let autosensMinimumGlucoseRecords = 72

/// Deviations looked at by the two detections: 8 h and 24 h of 5-minute readings.
private let autosensShortLookback = 96
private let autosensLongLookback = 288
