import Foundation
import OrefIAPS
import OrefModels

/// Everything a meal calculation takes; the input of both sides of the comparison.
struct MealCase {
    var profile: Profile
    /// newest first, as the app sends it
    var pumpHistory: [PumpHistoryEvent] = []
    /// The pump's basal schedule (`basal_profile`), apart from the profile's.
    var basalProfile: [BasalProfileEntry]
    /// newest created first, as the app sends it
    var carbs: [CarbsEntry] = []
    /// newest first, as the app sends it
    var glucose: [OrefGlucoseRecord] = []
    /// The bolus screen's meal, not stored yet.
    var temporaryCarbs: CarbsEntry?
    var clock: Date

    /// The input of `iaps.invoke('meal', …)` as the app encodes it (`MealInput`).
    func javaScriptInput() throws -> String {
        let input = Input(
            pump_history: pumpHistory,
            profile: profile,
            basal_profile: basalProfile,
            clock: clock,
            carbs: carbs,
            glucose: glucose,
            temporaryCarbs: temporaryCarbs
        )
        return try String(decoding: OracleJSON.encoder.encode(input), as: UTF8.self)
    }

    func swiftMeal(timeZone: TimeZone) throws -> RecentCarbs {
        try IAPSAlgorithm.meal(
            profile: profile,
            pumpHistory: pumpHistory,
            basalProfile: basalProfile,
            carbs: carbs,
            glucose: glucose,
            temporaryCarbs: temporaryCarbs,
            clock: clock,
            timeZone: timeZone
        )
    }

    private struct Input: Encodable {
        let pump_history: [PumpHistoryEvent]
        let profile: Profile
        let basal_profile: [BasalProfileEntry]
        let clock: Date
        let carbs: [CarbsEntry]
        let glucose: [OrefGlucoseRecord]
        /// left out when nil
        let temporaryCarbs: CarbsEntry?
    }

    /// A reading as the app sends it (`OpenAPS.glucoseEntries`): `date` in whole milliseconds, cut towards
    /// zero, `dateString` to the second; `sgv` and `glucose` the same value.
    static func reading(at date: Date, glucose: Int, type: String = "sgv", noise: Int? = nil) -> OrefGlucoseRecord {
        OrefGlucoseRecord(
            date: Int(date.timeIntervalSince1970 * 1000),
            dateString: date.ISO8601Format(),
            sgv: glucose,
            glucose: glucose,
            type: type,
            noise: noise
        )
    }

    /// A meal as the app stores it: created at `createdAt`, eaten at `actualDate`.
    static func carbs(
        _ carbs: Decimal,
        at actualDate: Date?,
        createdAt: Date,
        id: String,
        isFPU: Bool = false
    ) -> CarbsEntry {
        CarbsEntry(
            id: id,
            createdAt: createdAt,
            actualDate: actualDate,
            carbs: carbs,
            fat: isFPU ? 0 : nil,
            protein: isFPU ? 0 : nil,
            fiber: nil,
            note: nil,
            enteredBy: "iAPS",
            isFPU: isFPU
        )
    }

    /// The instant oref reads as the meal's time: `actualDate`, else `createdAt`.
    static func mealTime(_ entry: CarbsEntry) -> Date {
        entry.actualDate ?? entry.createdAt
    }
}
