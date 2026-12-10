import Foundation
import OrefCore
import OrefModels

/// Why iAPS's dosing decision has no answer the app can hold.
public enum IAPSDetermineBasalError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The dynamic ISF layer or the Auto ISF hand-over sets the autosens ratio without autosens.
    case missingAutosens
    /// oref0 answers with an error and no reason.
    case noReason(error: String)
    /// A number of the answer is not finite where the app's model needs one.
    case notANumber(field: String)
    /// A number of the answer is not whole where the app's model needs a whole one.
    case notWhole(field: String)

    public var description: String {
        switch self {
        case .missingAutosens: "determine-basal: there is no autosens ratio to set"
        case let .noReason(error): "determine-basal: \(error)"
        case let .notANumber(field): "determine-basal: \(field) is not a number"
        case let .notWhole(field): "determine-basal: \(field) is not a whole number"
        }
    }
}

public extension IAPSAlgorithm {
    /// The dosing decision as iAPS runs it (iAPS `prepare/determine-basal.js`, then oref0 `determine-basal`).
    ///
    /// First iAPS's changes to the profile: an override's ISF and CR percentage, SMB and UAM minutes, target,
    /// SMB schedule (local hours, both ends included) and max IOB; a percentage temp target's half basal
    /// target; the dynamic ISF ratio (logarithmic or sigmoid; not with Auto ISF on) as the autosens ratio,
    /// with dynamic CR; Auto ISF's ratio, CR and SMB switch. Then `Oref0.determineBasal`. `glucose` newest
    /// first; `pumpHistory` is not read.
    ///
    /// The answer is what the app's model reads from the JSON answer: a number that is not finite is missing,
    /// `deliverAt` the clock's millisecond as the app's date decoding reads it back.
    ///
    /// Every `Decimal` of the inputs becomes a `Double` here: `Oref0.determineBasal` works in `Double` only.
    /// Throws `IAPSDetermineBasalError.missingAutosens` and `DetermineBasalError.noGlucose` where the
    /// decision fails, and `IAPSDetermineBasalError`'s other cases for an answer the app's model cannot hold.
    static func determineBasal(
        profile: Profile,
        glucose: [OrefGlucoseRecord],
        pumpHistory _: [PumpHistoryEvent],
        currentTemp: TempBasal,
        iob: [IOBEntry],
        autosens: Autosens?,
        meal: RecentCarbs,
        microBolusAllowed: Bool,
        reservoir: Decimal,
        clock: Date,
        timeZone: TimeZone
    ) throws -> Suggestion {
        let result = try determineBasalResult(
            profile: profile, glucose: glucose, currentTemp: currentTemp, iob: iob, autosens: autosens, meal: meal,
            microBolusAllowed: microBolusAllowed, reservoir: reservoir, clock: clock, timeZone: timeZone, recordsLog: false
        )
        return try suggestion(result)
    }
}

extension IAPSAlgorithm {
    /// oref0's answer, and with `recordsLog` every log line of the run, iAPS's first.
    static func determineBasalResult(
        profile: Profile,
        glucose: [OrefGlucoseRecord],
        currentTemp: TempBasal,
        iob: [IOBEntry],
        autosens: Autosens?,
        meal: RecentCarbs,
        microBolusAllowed: Bool,
        reservoir: Decimal,
        clock: Date,
        timeZone: TimeZone,
        recordsLog: Bool
    ) throws -> Oref0.DetermineBasalResult {
        var wrapper = DetermineBasalWrapper(
            profile: profile,
            settings: determineBasalProfile(profile),
            autosensRatio: autosens?.ratio.double,
            microBolusAllowed: microBolusAllowed,
            clock: LocalClock(now: clock, timeZone: timeZone),
            log: recordsLog ? [] : nil
        )
        wrapper.applyOverride()
        let autoISFEnabled = wrapper.autoISFEnabled(clock: clock, timeZone: timeZone)
        if profile.useNewFormula, !autoISFEnabled {
            try wrapper.applyDynamicISF(glucose: glucose)
        }
        let status = try Oref0.glucoseStatus(glucose.map(cgmReading), log: &wrapper.log)
        if autoISFEnabled {
            try wrapper.applyAutoISF()
        }
        if profile.setBasal == true, let rate = profile.basalRate, rate != 0, !rate.isNaN {
            wrapper.write("Basal Rate set by middleware or B30 to \(rate.javaScriptText) U/h.")
        }

        let first = iob.first
        var result = Oref0.determineBasal(Oref0.DetermineBasalInputs(
            glucoseStatus: status,
            currentTemp: Oref0.CurrentTemp(rate: currentTemp.rate.double, duration: Double(currentTemp.duration)),
            iob: iob.map {
                Oref0.DetermineBasalIOB(
                    iob: $0.iob.double, activity: $0.activity.double, zeroTempActivity: $0.iobWithZeroTemp?.activity.double
                )
            },
            lastBolusTime: first?.lastBolusTime.map { Double($0) },
            lastTemp: first?.lastTemp.map {
                Oref0.DetermineBasalLastTemp(rate: $0.rate?.double, date: $0.date.double, duration: $0.duration?.double)
            },
            profile: wrapper.settings,
            autosensRatio: wrapper.autosensRatio,
            meal: Oref0.DetermineBasalMeal(
                carbs: meal.carbs,
                mealCOB: meal.mealCOB,
                slopeFromMaxDeviation: meal.slopeFromMaxDeviation,
                slopeFromMinDeviation: meal.slopeFromMinDeviation,
                lastCarbTime: meal.lastCarbTime,
                bwFound: meal.bwFound,
                bwCarbs: meal.bwCarbs
            ),
            microBolusAllowed: wrapper.microBolusAllowed,
            reservoir: reservoir.double,
            clock: wrapper.clock,
            recordsLog: recordsLog
        ))
        if let lines = wrapper.log {
            result.log = lines + (result.log ?? [])
        }
        return result
    }

    /// The profile's settings as the decision reads them.
    static func determineBasalProfile(_ profile: Profile) -> Oref0.DetermineBasalProfile {
        Oref0.DetermineBasalProfile(
            currentBasal: profile.currentBasal,
            sens: profile.sens,
            carbRatio: profile.carbRatio,
            minBG: profile.minBG,
            maxBG: profile.maxBG,
            temptargetSet: profile.temptargetSet == true,
            maxIOB: profile.maxIOB,
            maxBasal: profile.maxBasal,
            maxDailyBasal: profile.maxDailyBasal,
            maxDailySafetyMultiplier: profile.maxDailySafetyMultiplier,
            currentBasalSafetyMultiplier: profile.currentBasalSafetyMultiplier,
            autosensMax: profile.autosensMax,
            highTemptargetRaisesSensitivity: profile.highTemptargetRaisesSensitivity,
            lowTemptargetLowersSensitivity: profile.lowTemptargetLowersSensitivity,
            exerciseMode: profile.exerciseMode,
            halfBasalExerciseTarget: profile.halfBasalExerciseTarget,
            sensitivityRaisesTarget: profile.sensitivityRaisesTarget,
            resistanceLowersTarget: profile.resistanceLowersTarget,
            noisyCGMTargetMultiplier: profile.noisyCGMTargetMultiplier,
            thresholdSetting: profile.thresholdSetting,
            skipNeutralTemps: profile.skipNeutralTemps,
            enableUAM: profile.enableUAM,
            enableSMBAlways: profile.enableSMBAlways,
            enableSMBWithCOB: profile.enableSMBWithCOB,
            enableSMBAfterCarbs: profile.enableSMBAfterCarbs,
            enableSMBWithTemptarget: profile.enableSMBWithTemptarget,
            enableSMBHighBG: profile.enableSMBHighBG,
            enableSMBHighBGTarget: profile.enableSMBHighBGTarget,
            allowSMBWithHighTemptarget: profile.allowSMBWithHighTemptarget,
            maxSMBBasalMinutes: profile.maxSMBBasalMinutes,
            maxUAMSMBBasalMinutes: profile.maxUAMSMBBasalMinutes,
            smbInterval: profile.smbInterval,
            bolusIncrement: profile.bolusIncrement,
            smbDeliveryRatio: profile.smbDeliveryRatio,
            maxDeltaBGThreshold: profile.maxDeltaBGThreshold,
            carbsReqThreshold: profile.carbsReqThreshold,
            remainingCarbsCap: profile.remainingCarbsCap,
            remainingCarbsFraction: profile.remainingCarbsFraction,
            mmolOut: profile.outUnits == .mmolL,
            model: profile.model
        )
    }

    static func cgmReading(_ record: OrefGlucoseRecord) -> Oref0.CGMReading {
        Oref0.CGMReading(
            date: Double(record.date),
            glucose: record.glucose.map { Double($0) },
            sgv: record.sgv.map { Double($0) },
            isCalibration: record.type == "cal",
            noise: record.noise.map { Double($0) }
        )
    }

    // MARK: The app's model

    /// The answer as the app's model reads its JSON: what is not finite is null (nil, or an error where the
    /// model needs a number); whole numbers where the model has `Int`.
    static func suggestion(_ result: Oref0.DetermineBasalResult) throws -> Suggestion {
        guard let reason = result.reason else {
            throw IAPSDetermineBasalError.noReason(error: result.error ?? "")
        }
        func decimal(_ value: Double?) -> Decimal? {
            guard let value, value.isFinite else { return nil }
            return value.decimal
        }
        func whole(_ value: Double?, _ field: String) throws -> Int? {
            guard let value, value.isFinite else { return nil }
            guard let whole = Int(exactly: value) else { throw IAPSDetermineBasalError.notWhole(field: field) }
            return whole
        }
        func curve(_ values: [Double]?, _ field: String) throws -> [Int]? {
            try values?.map {
                guard $0.isFinite else { throw IAPSDetermineBasalError.notANumber(field: field) }
                guard let whole = Int(exactly: $0) else { throw IAPSDetermineBasalError.notWhole(field: field) }
                return whole
            }
        }
        let predictions = try result.predBGs.map {
            try Predictions(
                iob: curve($0.iob, "predBGs.IOB"),
                zt: curve($0.zt, "predBGs.ZT"),
                cob: curve($0.cob, "predBGs.COB"),
                uam: curve($0.uam, "predBGs.UAM")
            )
        }
        return try Suggestion(
            reason: reason,
            units: decimal(result.units),
            insulinReq: decimal(result.insulinReq),
            eventualBG: whole(result.eventualBG, "eventualBG"),
            sensitivityRatio: decimal(result.sensitivityRatio),
            rate: decimal(result.rate),
            duration: whole(result.duration, "duration"),
            iob: decimal(result.iob),
            cob: decimal(result.cob),
            predictions: predictions,
            deliverAt: result.deliverAt.map(decodedDate),
            carbsReq: decimal(result.carbsReq),
            temp: result.temp.flatMap(TempType.init(rawValue:)),
            bg: decimal(result.bg),
            reservoir: decimal(result.reservoir),
            targetBG: decimal(result.targetBG),
            error: result.error,
            bgi: decimal(result.bgi),
            deviation: decimal(result.deviation),
            isf: decimal(result.isf),
            cr: decimal(result.cr)
        )
    }

    /// The date the app reads from a time's JSON text (ISO 8601 with milliseconds): the nearest the date
    /// parser gives, which can be a fraction of a millisecond off.
    static func decodedDate(_ milliseconds: Double) -> Date {
        let text = Date(millisecondsAsEncoded: milliseconds).formatted(isoWithMilliseconds)
        return (try? Date(text, strategy: isoWithMilliseconds)) ?? Date(millisecondsAsEncoded: milliseconds)
    }

    static let isoWithMilliseconds = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
}
