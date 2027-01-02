import Foundation
import OrefIAPS
import OrefModels

/// Everything an autosens calculation takes; the input of both sides of the comparison.
struct AutosensCase {
    var profile: Profile
    /// newest first, as the app sends it
    var glucose: [OrefGlucoseRecord] = []
    /// newest first, as the app sends it
    var pumpHistory: [PumpHistoryEvent] = []
    /// The pump's basal schedule (`basal_profile`), apart from the profile's.
    var basalProfile: [BasalProfileEntry]
    /// newest created first, as the app sends it
    var carbs: [CarbsEntry] = []
    /// newest created first, as the app sends it
    var tempTargets: [TempTarget] = []
    var clock: Date

    /// The input of `iaps.invoke('autosens', …)` as the app encodes it (`AutosensInput`).
    func javaScriptInput() throws -> String {
        let input = Input(
            glucose: glucose,
            pump_history: pumpHistory,
            basal_profile: basalProfile,
            profile: profile,
            carbs: carbs,
            temp_targets: tempTargets,
            clock: clock
        )
        return try String(decoding: OracleJSON.encoder.encode(input), as: UTF8.self)
    }

    func swiftAutosens(timeZone: TimeZone) throws -> Autosens {
        try IAPSAlgorithm.autosens(
            profile: profile,
            glucose: glucose,
            pumpHistory: pumpHistory,
            basalProfile: basalProfile,
            carbs: carbs,
            tempTargets: tempTargets,
            clock: clock,
            timeZone: timeZone
        )
    }

    private struct Input: Encodable {
        let glucose: [OrefGlucoseRecord]
        let pump_history: [PumpHistoryEvent]
        let basal_profile: [BasalProfileEntry]
        let profile: Profile
        let carbs: [CarbsEntry]
        let temp_targets: [TempTarget]
        let clock: Date
    }

    /// A temp target as the app stores it; `top` and `bottom` nil for one without targets (from Nightscout).
    static func tempTarget(
        _ target: Decimal?,
        at createdAt: Date,
        minutes: Decimal,
        id: String,
        top: Decimal? = nil,
        bottom: Decimal? = nil
    ) -> TempTarget {
        TempTarget(
            id: id,
            name: nil,
            createdAt: createdAt,
            targetTop: top ?? target,
            targetBottom: bottom ?? target,
            duration: minutes,
            enteredBy: "iAPS",
            reason: nil
        )
    }

    /// The marker the app stores to end the running temp target (`TempTarget.cancel(at:)`).
    static func cancelMarker(at date: Date, id: String) -> TempTarget {
        TempTarget(
            id: id,
            name: "Cancel",
            createdAt: date,
            targetTop: 0,
            targetBottom: 0,
            duration: 0,
            enteredBy: "iAPS",
            reason: "Cancel"
        )
    }
}
