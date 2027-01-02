import Foundation
import OrefCore
import OrefModels

/// Why iAPS's autotune has no result the app can hold.
public enum IAPSAutotuneError: Error, Equatable, Sendable, CustomStringConvertible {
    /// Both the loop's and the pump's carb ratio are below 0.1 g/U.
    case carbRatiosOutOfBounds(profile: Double, pump: Double)
    /// A number of the result is not finite where the app's model needs one.
    case notANumber(field: String)

    public var description: String {
        switch self {
        case let .carbRatiosOutOfBounds(profile, pump): "carb_ratios \(profile) and \(pump) out of bounds"
        case let .notANumber(field): "autotune: \(field) is not a number"
        }
    }
}

public extension IAPSAlgorithm {
    /// Autotune as iAPS runs it (iAPS `prepare/autotune.js`): `previousAutotuneResult` with its hourly basals,
    /// first ISF (and `sens`), carb ratio and, when the insulin curve is tuned, insulin end time and peak
    /// replaced by `Oref0.autotune`'s; everything else of it as it was.
    ///
    /// Before that, as the wrapper does: a loop carb ratio under 0.1 is replaced by the pump's (both under 0.1
    /// throws); the loop profile and the previous result take the pump profile's curve and, unless the pump
    /// profile has a custom peak time, its insulin end time and peak time. The pump history is sorted newest
    /// first (those of one instant in their order); the carbs are read in their order at `actualDate`, else
    /// `createdAt`, those under 1 g left out. The loop profile's temp target and exercise mode count for every
    /// reading; no override and no autosens ratio do.
    ///
    /// `now` is the instant the insulin of each carb ratio period is counted up to; the hours of the day and the
    /// schedules are read in `timeZone`. Every `Decimal` of the inputs becomes a `Double` here and back:
    /// `Oref0.autotune` works in `Double` only. Throws `IAPSAutotuneError`, and what `Oref0.autotune` throws.
    static func autotune(
        profile: Profile,
        pumpProfile: Profile,
        pumpHistory: [PumpHistoryEvent],
        glucose: [OrefGlucoseRecord],
        carbs: [CarbsEntry],
        categorizeUamAsBasal: Bool,
        tuneInsulinCurve: Bool,
        previousAutotuneResult: Profile,
        now: Date,
        timeZone: TimeZone
    ) throws -> Profile {
        let (inputs, previous) = try autotuneInputs(
            profile: profile,
            pumpProfile: pumpProfile,
            pumpHistory: pumpHistory,
            glucose: glucose,
            carbs: carbs,
            categorizeUamAsBasal: categorizeUamAsBasal,
            tuneInsulinCurve: tuneInsulinCurve,
            previousAutotuneResult: previousAutotuneResult,
            now: now,
            timeZone: timeZone
        )
        return try autotuneProfile(Oref0.autotune(inputs), previous: previous)
    }
}

extension IAPSAlgorithm {
    /// What `autotune` passes to `Oref0.autotune`, and the previous result as the wrapper leaves it.
    static func autotuneInputs(
        profile: Profile,
        pumpProfile: Profile,
        pumpHistory: [PumpHistoryEvent],
        glucose: [OrefGlucoseRecord],
        carbs: [CarbsEntry],
        categorizeUamAsBasal: Bool,
        tuneInsulinCurve: Bool,
        previousAutotuneResult: Profile,
        now: Date,
        timeZone: TimeZone
    ) throws -> (inputs: Oref0.AutotuneInputs, previous: Profile) {
        var profile = profile
        if profile.carbRatio < 0.1 {
            guard !(pumpProfile.carbRatio < 0.1) else {
                throw IAPSAutotuneError.carbRatiosOutOfBounds(profile: profile.carbRatio, pump: pumpProfile.carbRatio)
            }
            profile.carbRatio = pumpProfile.carbRatio
        }
        func withPumpCurve(_ profile: Profile) -> Profile {
            var adjusted = profile
            adjusted.curve = pumpProfile.curve
            if !pumpProfile.useCustomPeakTime {
                adjusted.dia = pumpProfile.dia
                adjusted.insulinPeakTime = pumpProfile.insulinPeakTime
            }
            return adjusted
        }
        profile = withPumpCurve(profile)
        let previous = withPumpCurve(previousAutotuneResult)

        let records = pumpHistory.map(iobRecord)
            .javaScriptSorted { $1.timestamp.millisecondsAsEncoded - $0.timestamp.millisecondsAsEncoded < 0 }
        let inputs = Oref0.AutotuneInputs(
            settings: Oref0.AutotuneSettings(
                insulin: insulinSettings(profile: profile, overrideFactor: nil, autosensRatio: nil),
                sensitivities: profile.isfProfile.sensitivities.map {
                    Oref0.SensitivityScheduleEntry(minutes: $0.offset, sensitivity: $0.sensitivity.double)
                },
                carbRatio: profile.carbRatio,
                min5mCarbImpact: profile.min5mCarbImpact
            ),
            pump: Oref0.AutotunePumpProfile(
                basalSchedule: basalSchedule(pumpProfile.basalProfile),
                sensitivity: pumpProfile.isfProfile.sensitivities.first?.sensitivity.double,
                carbRatio: pumpProfile.carbRatio,
                autosensMax: pumpProfile.autosensMax,
                autosensMin: pumpProfile.autosensMin,
                isfAdjustmentFraction: pumpProfile.autotuneISFAdjustmentFraction
            ),
            previous: Oref0.AutotunePrevious(
                basalSchedule: basalSchedule(previous.basalProfile),
                sensitivity: previous.isfProfile.sensitivities.first?.sensitivity.double,
                carbRatio: previous.carbRatio,
                dia: previous.dia,
                insulinPeakTime: previous.insulinPeakTime,
                useCustomPeakTime: previous.useCustomPeakTime,
                curve: previous.curve,
                min5mCarbImpact: previous.min5mCarbImpact
            ),
            pumpHistory: records,
            // oref0: the entries are not sorted (the comparison of two date texts is NaN)
            carbs: carbs.map { Oref0.CarbRecord(date: $0.actualDate ?? $0.createdAt, carbs: $0.carbs.double) }
                .filter { $0.carbs >= 1 },
            glucose: glucose.map(mealReading),
            categorizeUAMAsBasal: categorizeUamAsBasal,
            tuneInsulinCurve: tuneInsulinCurve,
            clock: now,
            timeZone: timeZone
        )
        return (inputs, previous)
    }

    static func basalSchedule(_ entries: [BasalProfileEntry]) -> [Oref0.BasalScheduleEntry] {
        entries.map { Oref0.BasalScheduleEntry(minutes: $0.minutes, rate: $0.rate.double) }
    }

    /// `previous` with what the run tuned, as the app's model reads the bundle's answer: rates as `Decimal`s of
    /// their doubles, -0 as 0, the rest as it reads back from JavaScript (`javaScriptRoundTrip`).
    /// Throws `IAPSAutotuneError.notANumber` for a number the model cannot hold.
    static func autotuneProfile(_ result: Oref0.AutotuneResult, previous: Profile) throws -> Profile {
        func number(_ value: Double, _ field: String) throws -> Double {
            guard value.isFinite else { throw IAPSAutotuneError.notANumber(field: field) }
            return value + 0
        }
        // the rest unchanged, numbers as doubles
        var profile = try javaScriptRoundTrip(previous)
        profile.basalProfile = try result.hourlyRates.enumerated().map { hour, rate in
            let start = (hour < 10 ? "0" : "") + "\(hour):00:00"
            return try BasalProfileEntry(
                start: start,
                minutes: hour * 60,
                rate: Decimal(floatLiteral: number(rate, "basalprofile"))
            )
        }
        let sensitivity = try number(result.sensitivity, "sens")
        var sensitivities = profile.isfProfile.sensitivities
        if let first = sensitivities.first {
            sensitivities[0] = InsulinSensitivityEntry(sensitivity: sensitivity.decimal, offset: first.offset, start: first.start)
        }
        profile.isfProfile = InsulinSensitivities(
            units: profile.isfProfile.units,
            userPreferredUnits: profile.isfProfile.userPreferredUnits,
            sensitivities: sensitivities
        )
        profile.sens = sensitivity
        profile.carbRatio = try number(result.carbRatio, "carb_ratio")
        profile.dia = try number(result.dia, "dia")
        profile.insulinPeakTime = try number(result.insulinPeakTime, "insulinPeakTime")
        if result.tunedInsulinCurve {
            profile.useCustomPeakTime = true
        }
        return profile
    }
}
