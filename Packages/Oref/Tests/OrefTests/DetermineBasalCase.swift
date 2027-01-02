import Foundation
@testable import OrefCore
import OrefIAPS
import OrefModels

/// Everything the dosing decision takes; the input of the bundle's `determine_basal`.
struct DetermineBasalCase {
    /// The profile as the app passes it: after the middleware and, when the app ran it, the Auto ISF stage.
    var profile: Profile
    /// The 5-minute readings, newest first, as the app sends them.
    var glucose: [OrefGlucoseRecord] = []
    /// The pump's running temp basal; duration 0 and rate 0 for none.
    var currentTemp: TempBasal
    /// The IOB stage's answer: 48 entries 5 minutes apart from the clock.
    var iob: [IOBEntry] = []
    /// nil when the autosens stage failed.
    var autosens: Autosens?
    var meal: RecentCarbs
    /// The app always sends true.
    var microBolusAllowed = true
    var reservoir: Decimal = 100
    /// newest first, as the app sends it; not read
    var pumpHistory: [PumpHistoryEvent] = []
    var clock: Date

    /// What the generator did, for reading the paths and the expected failures; not part of the input.
    var notes = Notes()

    struct Notes {
        /// The profile before the middleware (what the profile stage gave).
        var baseProfile: Profile?
        /// The app ran the Auto ISF stage.
        var autoISFStageRan = false
        /// The app's own night check skipped the Auto ISF stage.
        var autoISFSkippedAtNight = false
        /// Inputs the app does not send, each named.
        var notFromApp: Set<String> = []
    }

    /// The input of `iaps.invoke('determine_basal', …)` as the app encodes it (`DetermineBasalInput`).
    func javaScriptInput() throws -> String {
        let input = Input(
            glucose: glucose,
            current_temp: currentTemp,
            iob: iob,
            profile: profile,
            autosens: autosens,
            meal: meal,
            microbolus_allowed: microBolusAllowed,
            reservoir: reservoir,
            pump_history: pumpHistory,
            clock: clock
        )
        return try String(decoding: OracleJSON.encoder.encode(input), as: UTF8.self)
    }

    private struct Input: Encodable {
        let glucose: [OrefGlucoseRecord]
        let current_temp: TempBasal
        let iob: [IOBEntry]
        let profile: Profile
        /// left out when nil
        let autosens: Autosens?
        let meal: RecentCarbs
        let microbolus_allowed: Bool
        let reservoir: Decimal
        let pump_history: [PumpHistoryEvent]
        let clock: Date
    }

    // MARK: What the wrapper reads (prepare/determine-basal.js)

    /// The wrapper's local hour and minute of the clock.
    func localClock(_ timeZone: TimeZone) -> LocalClock {
        LocalClock(now: clock, timeZone: timeZone)
    }

    /// `isAISFenabled`: Auto ISF on in `profile.iaps` and not night by `profile.iaps.nightTime`, unless the
    /// override's settings turn it off; or the override's settings turn it on.
    func autoISFEnabled(_ timeZone: TimeZone) -> Bool {
        let variables = profile.dynamicVariables
        let effective = profile.iaps.autoisf && !profile.iaps.nightTime.isNight(at: clock, timeZone: timeZone)
        let overrideOff = variables.aisfOverridden && !variables.autoISFoverrides.autoisf
        return effective && !overrideOff || variables.aisfOverridden && variables.autoISFoverrides.autoisf
    }

    /// The target the wrapper leaves in `min_bg`: an override's (not 0 or 6) without a temp target.
    var wrapperMinBG: Double {
        let variables = profile.dynamicVariables
        let target = variables.overrideTarget.double
        if variables.useOverride, target != 0, target != 6, profile.temptargetSet != true {
            return target
        }
        return profile.minBG
    }

    /// Whether the dynamic ISF layer runs (`useNewFormula` without Auto ISF).
    func runsDynamicISF(_ timeZone: TimeZone) -> Bool {
        profile.useNewFormula && !autoISFEnabled(timeZone)
    }

    /// Why the dynamic ISF layer stops before a ratio, nil when it computes one.
    func dynamicISFStop(_ timeZone: TimeZone) -> String? {
        guard runsDynamicISF(timeZone) else { return "not run" }
        let variables = profile.dynamicVariables
        let exerciseSetting = profile.highTemptargetRaisesSensitivity || profile.exerciseMode || variables.isEnabled
        if exerciseSetting, wrapperMinBG >= 118 { return "exercise" }
        let low = min(profile.autosensMin, profile.autosensMax)
        let high = max(profile.autosensMin, profile.autosensMax)
        if high == low || high < 1 || low > 1 { return "autosens settings" }
        if !(variables.weigthPercentage > 0 && variables.weightedAverage > 0) { return "TDD" }
        return nil
    }

    /// The readings glucose-get-last keeps: those with a glucose or sgv that is not 0.
    var validGlucose: [OrefGlucoseRecord] {
        glucose.filter { ($0.glucose ?? 0) != 0 || ($0.sgv ?? 0) != 0 }
    }

    /// Whether determine-basal stops at its CGM check (BG ≤ 10 or 38, noise ≥ 3, older than 12 minutes).
    var stopsForCGM: Bool {
        guard let newest = validGlucose.first else { return false }
        let value = Double((newest.glucose ?? 0) != 0 ? newest.glucose! : newest.sgv ?? 0)
        let minutes = ((clock.millisecondsAsEncoded - Double(newest.date)) / 60000).roundToScale(1)
        return value <= 10 || value == 38 || (newest.noise ?? 0) >= 3 || minutes > 12
    }

    /// The script error the bundle reports for this input (a part of the message), nil for none.
    func expectedScriptError(_ timeZone: TimeZone) -> String? {
        if validGlucose.isEmpty { return "e.date" }
        if autosens == nil, dynamicISFStop(timeZone) == nil { return "t.ratio=w" }
        return nil
    }

    /// The `error` of an answer without a reason (which the app cannot decode) the bundle gives for this
    /// input, nil for none: fewer than 2 IOB entries.
    func expectedError(_ timeZone: TimeZone) -> String? {
        guard expectedScriptError(timeZone) == nil, !stopsForCGM else { return nil }
        return iob.count <= 1 ? "Error: iob_data missing some property. " : nil
    }

    /// Whether the bundle may compute NaN, and answer with "Error: could not calculate eventualBG. " or with
    /// nulls where the app's model needs numbers: an autosens maximum of 0 makes the autosens ratio (and a
    /// temp target's ratio) 0, and the ISF infinite; the logarithmic formula takes the log of a negative number
    /// with a custom insulin peak over 120 minutes; the sigmoid gives a NaN ratio for glucose at the target
    /// when there is a weighted TDD average but no 10-day one (an infinite TDD factor).
    func mayGiveNaN(_ timeZone: TimeZone) -> Bool {
        let dynamic = dynamicISFStop(timeZone) == nil
        return autosens?.ratio == 0 || profile.autosensMax == 0
            || dynamic && !profile.sigmoid && profile.useCustomPeakTime && profile.insulinPeakTime > 120
            || dynamic && profile.sigmoid && profile.dynamicVariables.average_total_data == 0
    }
}
