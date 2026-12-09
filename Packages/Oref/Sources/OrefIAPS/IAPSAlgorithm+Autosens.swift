import Foundation
import OrefCore
import OrefModels

/// Why iAPS's sensitivity detection has no answer the app can hold.
public enum IAPSAutosensError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The ratio is not a finite number: no `maxDailyBasal`, or no `sens` with a median deviation of 0.
    case ratioNotANumber

    public var description: String {
        switch self {
        case .ratioNotANumber: "autosens: ratio is not a number"
        }
    }
}

public extension IAPSAlgorithm {
    /// Sensitivity detection over the inputs, for any number of most recent deviations.
    typealias AutosensDetector = (_ inputs: Oref0.AutosensInputs) throws -> (_ deviations: Int) -> Oref0.AutosensResult

    /// Autosens as iAPS runs it (iAPS `prepare/autosens.js`): the more sensitive of an 8 h and a 24 h detection.
    ///
    /// The detection with the lower ratio, whole; the 24 h one on a tie, and when either ratio is not a number.
    /// Both run on the same inputs at the same `clock`. With too little glucose the ratio is 1, without an
    /// adjusted ISF, and `detect` is not called.
    ///
    /// The profile's basal schedule counts as set (no override scales it, no autosens ratio, no exercise
    /// ratio); `basalProfile`, the pump's, gives the scheduled basal at each reading. Carbs count from the time
    /// they were created (`actualDate` is not read, nor `noCarbs`).
    ///
    /// Every `Decimal` of the inputs becomes a `Double` here: `detect` works in `Double` only. Throws
    /// `IAPSAutosensError.ratioNotANumber` for an answer the app's model cannot hold, and what `detect` throws.
    static func autosens(
        profile: Profile,
        glucose: [OrefGlucoseRecord],
        pumpHistory: [PumpHistoryEvent],
        basalProfile: [BasalProfileEntry],
        carbs: [CarbsEntry],
        tempTargets: [TempTarget],
        clock: Date,
        timeZone: TimeZone,
        detect: AutosensDetector = { try Oref0.autosensPass($0).result(deviations:) }
    ) throws -> Autosens {
        guard glucose.count >= autosensMinimumGlucoseRecords else {
            return Autosens(ratio: 1, newisf: nil)
        }

        let inputs = Oref0.AutosensInputs(
            settings: autosensSettings(profile: profile, basalProfile: basalProfile),
            pumpHistory: pumpHistory.map(iobRecord),
            carbs: carbs.map { Oref0.CarbRecord(date: $0.createdAt, carbs: $0.carbs.double) },
            glucose: glucose.map(mealReading),
            tempTargets: tempTargets.map {
                Oref0.TempTargetRecord(
                    start: $0.createdAt,
                    duration: $0.duration.double,
                    top: $0.targetTop?.double,
                    bottom: $0.targetBottom?.double
                )
            },
            clock: clock,
            timeZone: timeZone
        )
        let detection = try detect(inputs)
        let short = detection(autosensShortLookback)
        let long = detection(autosensLongLookback)
        let chosen = short.ratio < long.ratio ? short : long

        guard chosen.ratio.isFinite else { throw IAPSAutosensError.ratioNotANumber }
        return Autosens(
            ratio: (chosen.ratio + 0).decimal,
            newisf: chosen.newisf.isFinite ? (chosen.newisf + 0).decimal : nil
        )
    }
}

extension IAPSAlgorithm {
    /// What the detection reads of the profile, and the pump's basal schedule.
    static func autosensSettings(profile: Profile, basalProfile: [BasalProfileEntry]) -> Oref0.AutosensSettings {
        var insulin = insulinSettings(profile: profile, overrideFactor: nil, autosensRatio: nil)
        insulin.temptargetSet = false
        return Oref0.AutosensSettings(
            insulin: insulin,
            sensitivities: profile.isfProfile.sensitivities.map {
                Oref0.SensitivityScheduleEntry(minutes: $0.offset, sensitivity: $0.sensitivity.double)
            },
            pumpBasalSchedule: basalProfile.map { Oref0.BasalScheduleEntry(minutes: $0.minutes, rate: $0.rate.double) },
            sens: profile.sens,
            maxDailyBasal: profile.maxDailyBasal,
            autosensMin: profile.autosensMin,
            autosensMax: profile.autosensMax,
            carbRatio: profile.carbRatio,
            min5mCarbImpact: profile.min5mCarbImpact,
            rewindResetsAutosens: profile.rewindResetsAutosens,
            countsTempTargets: profile.highTemptargetRaisesSensitivity || profile.exerciseMode
        )
    }
}

/// Fewer glucose records than this give a ratio of 1.
private let autosensMinimumGlucoseRecords = 72

/// Deviations looked at by the two detections: 8 h and 24 h of 5-minute readings.
private let autosensShortLookback = 96
private let autosensLongLookback = 288
