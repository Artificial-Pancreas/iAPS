import Foundation
import OrefCore
import OrefModels

/// Why iAPS's Auto ISF stage has no answer the app can hold.
public enum IAPSAutoISFError: Error, Equatable, Sendable, CustomStringConvertible {
    /// A number of the answer is not finite where the app's model needs one.
    case notANumber(field: String)

    public var description: String {
        switch self {
        case let .notANumber(field): "autoisf: \(field) is not a number"
        }
    }
}

public extension IAPSAlgorithm {
    /// The profile with iAPS's Auto ISF stage applied (iAPS `autoisf/autoisf.js`).
    ///
    /// With an override in use whose Auto ISF settings are in use, those settings replace the profile's in
    /// `iaps` (the night window too). With Auto ISF then off, the profile comes back with
    /// `autoISFReasons` "Auto ISF Disabled". With an exercise setting and a high temp target or override
    /// target: "Auto ISF Disabled by Exercise", Auto ISF off, SMBs allowed. Otherwise the stage's answer is
    /// written: `aisf`, `oldISF`, `microbolusAllowed`, `smbDeliveryRatio`, `autoISFString`, `autoISFReasons`;
    /// B30's `setBasal` and `basalRate`; the SMB and UAM minutes where the IOB threshold limits them (the
    /// override's too, with its advanced settings). The IOB threshold is the override's whenever its Auto ISF
    /// settings are marked in use. `glucose`, `glucoseFast` and `pumpHistory` newest first.
    ///
    /// Every `Decimal` of the inputs becomes a `Double` here: `Oref0.autoISF` works in `Double` only.
    /// Throws `IAPSAutoISFError.notANumber` for an answer the app's model cannot hold, and what
    /// `Oref0.autoISF` throws (no autosens, readings without a value).
    static func autoISF(
        profile: Profile,
        glucose: [OrefGlucoseRecord],
        glucoseFast: [OrefGlucoseRecord]?,
        iob: [IOBEntry],
        autosens: Autosens?,
        pumpHistory: [PumpHistoryEvent],
        clock: Date
    ) throws -> Profile {
        var profile = profile
        let variables = profile.dynamicVariables
        if variables.useOverride, variables.aisfOverridden {
            profile.iaps = mergedAutoISFSettings(profile.iaps, variables.autoISFoverrides)
        }
        guard profile.iaps.autoisf else {
            profile.autoISFReasons = "Auto ISF Disabled"
            profile.iaps.autoisf = false
            return profile
        }

        let inputs = autoISFInputs(
            profile: profile, glucose: glucose, glucoseFast: glucoseFast, iob: iob, autosens: autosens,
            pumpHistory: pumpHistory, clock: clock
        )
        switch try Oref0.autoISF(inputs) {
        case .disabledByExercise:
            profile.microbolusAllowed = true
            profile.autoISFReasons = "Auto ISF Disabled by Exercise"
            profile.iaps.autoisf = false
        case let .ran(run):
            try applyAutoISF(run, to: &profile)
        }
        return profile
    }
}

extension IAPSAlgorithm {
    /// The profile's settings with the override's Auto ISF settings in place: every one `OrefSettings` holds.
    static func mergedAutoISFSettings(_ settings: OrefSettings, _ overrides: AutoISFsettings) -> OrefSettings {
        var merged = settings
        merged.autoisf = overrides.autoisf
        merged.autocr = overrides.autocr
        merged.smbDeliveryRatioBGrange = overrides.smbDeliveryRatioBGrange
        merged.smbDeliveryRatioMin = overrides.smbDeliveryRatioMin
        merged.smbDeliveryRatioMax = overrides.smbDeliveryRatioMax
        merged.autoISFhourlyChange = overrides.autoISFhourlyChange
        merged.higherISFrangeWeight = overrides.higherISFrangeWeight
        merged.lowerISFrangeWeight = overrides.lowerISFrangeWeight
        merged.postMealISFweight = overrides.postMealISFweight
        merged.enableBGacceleration = overrides.enableBGacceleration
        merged.bgAccelISFweight = overrides.bgAccelISFweight
        merged.bgBrakeISFweight = overrides.bgBrakeISFweight
        merged.iobThresholdPercent = overrides.iobThresholdPercent
        merged.autoisf_max = overrides.autoisf_max
        merged.autoisf_min = overrides.autoisf_min
        merged.use_B30 = overrides.use_B30
        merged.iTime_Start_Bolus = overrides.iTime_Start_Bolus
        merged.b30targetLevel = overrides.b30targetLevel
        merged.b30upperLimit = overrides.b30upperLimit
        merged.b30upperdelta = overrides.b30upperdelta
        merged.b30factor = overrides.b30factor
        merged.b30_duration = overrides.b30_duration
        // autoisf.js: the override's night window replaces the profile's
        merged.nightTime = overrides.nightTime
        return merged
    }

    /// What the stage reads, the override's settings already merged into `profile.iaps`.
    static func autoISFInputs(
        profile: Profile,
        glucose: [OrefGlucoseRecord],
        glucoseFast: [OrefGlucoseRecord]?,
        iob: [IOBEntry],
        autosens: Autosens?,
        pumpHistory: [PumpHistoryEvent],
        clock: Date
    ) -> Oref0.AutoISFInputs {
        let settings = profile.iaps
        let variables = profile.dynamicVariables
        // autoisf.js: the override's threshold whenever its settings are marked in use, with an override or not
        let threshold = variables.aisfOverridden ? variables.autoISFoverrides.iobThresholdPercent : settings.iobThresholdPercent
        let b30 = settings.use_B30 ? Oref0.B30Settings(
            closedLoop: settings.closedLoop,
            targetLevel: settings.b30targetLevel.double,
            duration: settings.b30_duration.double,
            startBolus: settings.iTime_Start_Bolus.double,
            factor: settings.b30factor.double,
            upperDelta: settings.b30upperdelta.double,
            upperLimit: settings.b30upperLimit.double
        ) : nil
        return Oref0.AutoISFInputs(
            settings: Oref0.AutoISFSettings(
                enableBGacceleration: settings.enableBGacceleration,
                bgAccelISFweight: settings.bgAccelISFweight.double,
                bgBrakeISFweight: settings.bgBrakeISFweight.double,
                higherISFrangeWeight: settings.higherISFrangeWeight.double,
                lowerISFrangeWeight: settings.lowerISFrangeWeight.double,
                postMealISFweight: settings.postMealISFweight.double,
                autoISFhourlyChange: settings.autoISFhourlyChange.double,
                autoisfMin: settings.autoisf_min.double,
                autoisfMax: settings.autoisf_max.double,
                smbDeliveryRatioBGrange: settings.smbDeliveryRatioBGrange.double,
                smbDeliveryRatioMin: settings.smbDeliveryRatioMin.double,
                smbDeliveryRatioMax: settings.smbDeliveryRatioMax.double,
                iobThresholdPercent: threshold.double,
                b30: b30
            ),
            sens: profile.sens,
            minBG: profile.minBG,
            temptargetSet: profile.temptargetSet == true,
            overrideTarget: variables.useOverride ? variables.overrideTarget.double : nil,
            exerciseSetting: profile.highTemptargetRaisesSensitivity || profile.exerciseMode || variables.isEnabled,
            currentBasal: profile.currentBasal,
            maxBasal: profile.maxBasal,
            maxIOB: profile.maxIOB,
            fixedSMBDeliveryRatio: profile.smbDeliveryRatio,
            maxSMBBasalMinutes: variables.advancedSettings ? variables.smbMinutes.double : profile.maxSMBBasalMinutes,
            maxUAMSMBBasalMinutes: variables.advancedSettings ? variables.uamMinutes.double : profile.maxUAMSMBBasalMinutes,
            mmolOut: profile.outUnits == .mmolL,
            glucose: glucose.map(autoISFReading),
            fastGlucose: glucoseFast?.map(autoISFReading),
            currentIOB: iob.first?.iob.double,
            autosensRatio: autosens?.ratio.double,
            manualBolus: b30 == nil ? nil : b30Bolus(pumpHistory, clock: clock),
            clock: clock
        )
    }

    /// A reading with its type: `cal` marks a calibration.
    static func autoISFReading(_ record: OrefGlucoseRecord) -> Oref0.GlucoseReading {
        Oref0.GlucoseReading(
            date: Double(record.date),
            glucose: record.glucose.map(Double.init),
            sgv: record.sgv.map(Double.init),
            isCalibration: record.type == "cal"
        )
    }

    /// The first bolus of the history that is not an SMB, at or before the clock, in the history's order.
    static func b30Bolus(_ pumpHistory: [PumpHistoryEvent], clock: Date) -> Oref0.ManualBolus? {
        let now = clock.millisecondsAsEncoded
        // autoisf.js: external boluses count
        let bolus = pumpHistory.first {
            $0.type == .bolus && $0.isSMB != true && $0.timestamp.millisecondsAsEncoded <= now
        }
        return bolus.map { Oref0.ManualBolus(date: $0.timestamp, amount: $0.amount?.double) }
    }

    /// Writes a full run's answer into the profile as the app decodes it: a number that is not finite is
    /// missing where the model allows, an error where it does not; -0 is 0.
    static func applyAutoISF(_ run: Oref0.AutoISFRun, to profile: inout Profile) throws {
        func finite(_ value: Double, _ field: String) throws -> Double {
            guard value.isFinite else { throw IAPSAutoISFError.notANumber(field: field) }
            return value + 0
        }
        func optional(_ value: Double) -> Double? {
            value.isFinite ? value + 0 : nil
        }
        profile.microbolusAllowed = run.microbolusAllowed
        if let rate = run.b30Rate {
            profile.setBasal = true
            profile.basalRate = optional(rate)
        }
        profile.oldISF = optional(run.oldISF)
        profile.aisf = optional(run.ratio)
        profile.smbDeliveryRatio = try finite(run.smbDeliveryRatio, "smb_delivery_ratio")
        let advanced = profile.dynamicVariables.advancedSettings
        if let minutes = run.maxSMBBasalMinutes {
            profile.maxSMBBasalMinutes = try finite(minutes, "maxSMBBasalMinutes")
            if advanced {
                profile.dynamicVariables.smbMinutes = profile.maxSMBBasalMinutes.decimal
            }
        }
        if let minutes = run.maxUAMSMBBasalMinutes {
            profile.maxUAMSMBBasalMinutes = try finite(minutes, "maxUAMSMBBasalMinutes")
            if advanced {
                profile.dynamicVariables.uamMinutes = profile.maxUAMSMBBasalMinutes.decimal
            }
        }
        profile.autoISFString = run.messages.joined(separator: ". ") + "."
        profile.autoISFReasons = run.reasons.joined(separator: ", ")
    }
}
