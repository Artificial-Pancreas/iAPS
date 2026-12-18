import Foundation
import OrefIAPS
import OrefModels

/// Everything an IOB calculation takes; the input of both sides of the comparison.
struct IOBCase {
    var profile: Profile
    /// newest first, as the app sends it
    var pumpHistory: [PumpHistoryEvent] = []
    var autosens: Autosens?
    var clock: Date

    /// The input of `iaps.invoke('iob', …)` as the app encodes it (`IobInput`).
    func javaScriptInput() throws -> String {
        let input = Input(pump_history: pumpHistory, profile: profile, clock: clock, autosens: autosens)
        return try String(decoding: OracleJSON.encoder.encode(input), as: UTF8.self)
    }

    private struct Input: Encodable {
        let pump_history: [PumpHistoryEvent]
        let profile: Profile
        let clock: Date
        /// left out when nil
        let autosens: Autosens?
    }

    func swiftIOB(timeZone: TimeZone) throws -> [IOBEntry] {
        try IAPSAlgorithm.iob(
            profile: profile,
            pumpHistory: pumpHistory,
            autosens: autosens,
            clock: clock,
            timeZone: timeZone
        )
    }

    /// The profile of the default `ProfileCase` (1 U/h all day, rapid-acting, DIA 6 h) at `clock`.
    static func plainProfile(clock: Date, timeZone: TimeZone) throws -> Profile {
        var input = ProfileCase()
        input.clock = clock
        return try input.swiftProfile(timeZone: timeZone)
    }
}
