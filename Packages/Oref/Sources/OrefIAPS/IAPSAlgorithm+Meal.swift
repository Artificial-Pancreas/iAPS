import Foundation
import OrefCore
import OrefModels

/// Why iAPS's meal calculation has no answer.
public enum IAPSMealError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The profile's carb ratio is below 0.1 g/U.
    case carbRatioOutOfBounds(Double)
    /// The pump's basal schedule is empty.
    case emptyBasalProfile
    /// A number of the answer is not finite where the app's model needs one.
    case notANumber(field: String)

    public var description: String {
        switch self {
        case let .carbRatioOutOfBounds(ratio): "carb_ratio \(ratio) out of bounds"
        case .emptyBasalProfile: "bad basalprofile_data: []"
        case let .notANumber(field): "meal: \(field) is not a number"
        }
    }
}

public extension IAPSAlgorithm {
    /// Carbs on board as iAPS works them out (iAPS `prepare/meal.js`).
    ///
    /// Throws for a carb ratio under 0.1, then for an empty `basalProfile` (the pump's schedule: nothing else
    /// of it is read). With `profile.iaps.noCarbs` no carbs are read; otherwise `temporaryCarbs` (the bolus
    /// screen's, when above 0 g) come first, then `carbs` in their order, each at `actualDate` (else
    /// `createdAt`), those under 1 g left out. The insulin is worked out against the profile's basal schedule
    /// as set: no override scales it, and no autosens ratio. With fewer than 4 glucose readings there are no
    /// carbs on board.
    ///
    /// Every `Decimal` of the inputs becomes a `Double` here: `Oref0.meal` works in `Double` only.
    /// Throws `IAPSMealError.notANumber` for an answer the app's model cannot hold, and what `Oref0.meal` throws.
    static func meal(
        profile: Profile,
        pumpHistory: [PumpHistoryEvent],
        basalProfile: [BasalProfileEntry],
        carbs: [CarbsEntry],
        glucose: [OrefGlucoseRecord],
        temporaryCarbs: CarbsEntry?,
        clock: Date,
        timeZone: TimeZone
    ) throws -> RecentCarbs {
        guard !(profile.carbRatio < 0.1) else { throw IAPSMealError.carbRatioOutOfBounds(profile.carbRatio) }
        let carbRecords = mealCarbRecords(profile: profile, carbs: carbs, temporaryCarbs: temporaryCarbs)
        guard !basalProfile.isEmpty else { throw IAPSMealError.emptyBasalProfile }

        var result = try Oref0.meal(
            settings: mealSettings(profile: profile),
            pumpHistory: pumpHistory.map(iobRecord),
            carbs: carbRecords,
            glucose: glucose.map(mealReading),
            clock: clock,
            timeZone: timeZone
        )
        if glucose.count < 4 {
            result.mealCOB = 0
        }
        return try recentCarbs(result)
    }
}

extension IAPSAlgorithm {
    /// What the meal calculation reads of the profile: the insulin settings without the override's scaling and
    /// without autosens.
    static func mealSettings(profile: Profile) -> Oref0.MealSettings {
        Oref0.MealSettings(
            // oref0: an override's basal percentage is not applied here
            insulin: insulinSettings(profile: profile, overrideFactor: nil, autosensRatio: nil),
            carbRatio: profile.carbRatio,
            min5mCarbImpact: profile.min5mCarbImpact,
            maxCOB: profile.maxCOB,
            sensitivities: profile.isfProfile.sensitivities.map {
                Oref0.SensitivityScheduleEntry(minutes: $0.offset, sensitivity: $0.sensitivity.double)
            },
            maxMealAbsorptionTime: profile.maxMealAbsorptionTime,
            applyCurrentDeviation: profile.cobApplyCurrentDeviation ?? true,
            // the schedule as set, like the current ratio: an override scales neither here
            carbRatioSchedule: profile.carbRatios.units == .grams ? profile.carbRatios.schedule.map {
                Oref0.CarbRatioScheduleEntry(minutes: $0.offset, ratio: $0.ratio.double)
            } : []
        )
    }

    /// The carb entries read, in their order: none with `noCarbs`, else the temporary ones (above 0 g) first;
    /// each at `actualDate`, else `createdAt`; those under 1 g left out.
    static func mealCarbRecords(profile: Profile, carbs: [CarbsEntry], temporaryCarbs: CarbsEntry?) -> [Oref0.CarbRecord] {
        guard !profile.iaps.noCarbs else { return [] }
        var entries = carbs
        if let temporaryCarbs, temporaryCarbs.carbs > 0 {
            entries.insert(temporaryCarbs, at: 0)
        }
        // oref0: the entries are not sorted (the comparison of two date texts is NaN)
        return entries
            .map { Oref0.CarbRecord(date: $0.actualDate ?? $0.createdAt, carbs: $0.carbs.double) }
            .filter { $0.carbs >= 1 }
    }

    /// oref0: every reading counts, whatever its type (fingersticks and calibrations as well).
    static func mealReading(_ record: OrefGlucoseRecord) -> Oref0.GlucoseReading {
        Oref0.GlucoseReading(
            date: Double(record.date),
            glucose: record.glucose.map(Double.init),
            sgv: record.sgv.map(Double.init)
        )
    }

    /// The model of a result; a missing or not finite current deviation is nil, -0 is 0.
    static func recentCarbs(_ result: Oref0.MealResult) throws -> RecentCarbs {
        func number(_ value: Double, _ field: String) throws -> Double {
            guard value.isFinite else { throw IAPSMealError.notANumber(field: field) }
            return value + 0
        }
        return try RecentCarbs(
            carbs: number(result.carbs, "carbs"),
            nsCarbs: number(result.nsCarbs, "nsCarbs"),
            bwCarbs: number(result.bwCarbs, "bwCarbs"),
            journalCarbs: number(result.journalCarbs, "journalCarbs"),
            mealCOB: number(result.mealCOB, "mealCOB"),
            currentDeviation: result.currentDeviation.flatMap { $0.isFinite ? $0 + 0 : nil },
            maxDeviation: number(result.maxDeviation, "maxDeviation"),
            minDeviation: number(result.minDeviation, "minDeviation"),
            slopeFromMaxDeviation: number(result.slopeFromMaxDeviation, "slopeFromMaxDeviation"),
            slopeFromMinDeviation: number(result.slopeFromMinDeviation, "slopeFromMinDeviation"),
            allDeviations: result.allDeviations.map { try number($0, "allDeviations") },
            lastCarbTime: number(result.lastCarbTime, "lastCarbTime"),
            bwFound: result.bwFound
        )
    }
}
