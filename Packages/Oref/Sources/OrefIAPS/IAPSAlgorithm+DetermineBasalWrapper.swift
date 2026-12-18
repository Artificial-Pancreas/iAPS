import Foundation
import OrefCore
import OrefModels

/// iAPS's changes to the profile before the dosing decision (`prepare/determine-basal.js`).
struct DetermineBasalWrapper {
    let profile: Profile
    /// The settings the decision reads, changed here.
    var settings: Oref0.DetermineBasalProfile
    /// nil without autosens.
    var autosensRatio: Double?
    var microBolusAllowed: Bool
    let clock: LocalClock
    var log: [String]?

    var variables: DynamicVariables { profile.dynamicVariables }

    mutating func write(_ line: String) {
        log?.append(line)
    }

    func text(_ value: Double) -> String {
        value.javaScriptText
    }

    static func round(_ value: Double, _ digits: Int) -> Double {
        let scale = digits == 2 ? 100.0 : 10
        return (value * scale).roundHalfUpSigned / scale
    }

    /// An override in use: its ISF and CR percentage, SMB and UAM minutes, target (without a temp target),
    /// SMB schedule and max IOB. A percentage temp target's half basal target.
    mutating func applyOverride() {
        if variables.useOverride {
            let percentage = variables.overridePercentage.double
            let factor = percentage / 100
            if factor != 1 {
                write("Override active (\(text(factor))), basal: (\(text(settings.currentBasal)))")
                if variables.isfAndCr {
                    settings.sens = settings.sens / factor
                    settings.carbRatio = Self.round(settings.carbRatio / factor, 1)
                    write("Override Active, \(text(percentage))%")
                } else {
                    if variables.cr {
                        settings.carbRatio = Self.round(settings.carbRatio / factor, 1)
                        write("Override Active, CR: \(optionalText(profile.oldCR)) → \(text(settings.carbRatio))")
                    }
                    if variables.isf {
                        settings.sens = settings.sens / factor
                        // oref0: `old_isf` is set only by the Auto ISF stage, else "undefined"
                        let isf = settings.mmolOut ? (settings.sens * 0.0555 * 10).roundHalfUpSigned / 10 : settings.sens
                        write("Override Active, ISF: \(optionalText(profile.oldISF)) → \(text(isf))")
                    }
                }
            }
            let smbMinutes = variables.smbMinutes.double
            if variables.advancedSettings, smbMinutes != settings.maxSMBBasalMinutes {
                write("SMB Max Minutes - setting overriden from \(text(settings.maxSMBBasalMinutes)) to \(text(smbMinutes))")
                settings.maxSMBBasalMinutes = smbMinutes
            }
            let uamMinutes = variables.uamMinutes.double
            if variables.advancedSettings, uamMinutes != settings.maxUAMSMBBasalMinutes {
                write("UAM Max Minutes - setting overriden from \(text(settings.maxUAMSMBBasalMinutes)) to \(text(uamMinutes))")
                settings.maxUAMSMBBasalMinutes = uamMinutes
            }
            let target = variables.overrideTarget.double
            if target != 0, target != 6, !settings.temptargetSet {
                settings.minBG = target
                settings.maxBG = target
                write("Override Active, new glucose target: " + text(target))
            }
            if smbsOffBySchedule() {
                microBolusAllowed = false
                write("SMBs disabled by Override")
            }
            if variables.advancedSettings, variables.overrideMaxIOB {
                settings.maxIOB = variables.maxIOB.double
                write("Override Active, new maxIOB: " + text(settings.maxIOB))
            }
        }
        if variables.isEnabled {
            settings.halfBasalExerciseTarget = variables.hbt.double
            write("Temp Target active, half_basal_exercise_target: " + text(variables.hbt.double))
        }
    }

    func optionalText(_ value: Double?) -> String {
        value.map(text) ?? "undefined"
    }

    /// SMBs off by the override: always, or on a schedule of local hours with both ends included.
    func smbsOffBySchedule() -> Bool {
        guard variables.smbIsOff else { return false }
        // `smbIsAlwaysOff` marks a schedule
        guard variables.smbIsAlwaysOff else { return true }
        let start = variables.start.double
        let end = variables.end.double
        // oref0: the end hour is included
        let hour = Double(clock.hour)
        if start <= end {
            return hour >= start && hour <= end
        }
        return hour >= start || hour <= end
    }

    /// Auto ISF on in the settings and not night by them, unless the override's settings turn it off; or the
    /// override's settings turn it on, at night too.
    func autoISFEnabled(clock: Date, timeZone: TimeZone) -> Bool {
        let effective = profile.iaps.autoisf && !profile.iaps.nightTime.isNight(at: clock, timeZone: timeZone)
        let overridden = variables.aisfOverridden
        let overrideOn = variables.autoISFoverrides.autoisf
        // oref0: the override's settings count without an override in use
        return effective && !(overridden && !overrideOn) || overridden && overrideOn
    }

    /// The dynamic ISF ratio as the autosens ratio: logarithmic in the glucose (the newest record's, as
    /// sent) and the weighted TDD, or a sigmoid of the glucose's distance from the target scaled by the TDD
    /// factor; within the autosens limits; dynamic CR. Off with an exercise setting and a target of 118 or
    /// more, with autosens limits that leave no room, and without a weighted TDD.
    mutating func applyDynamicISF(glucose: [OrefGlucoseRecord]) throws {
        write("Starting dynamic ISF layer.")
        let exerciseSetting = profile.highTemptargetRaisesSensitivity || profile.exerciseMode || variables.isEnabled
        if exerciseSetting, settings.minBG >= 118 {
            write("Dynamic ISF disabled due to a high temp target/exercise.")
            return
        }
        let target = settings.minBG
        let autosensMin = Double.propagatingMin(profile.autosensMin, profile.autosensMax)
        let autosensMax = Double.propagatingMax(profile.autosensMin, profile.autosensMax)
        if autosensMax == autosensMin || autosensMax < 1 || autosensMin > 1 {
            write("Dynamic ISF disabled due to current autosens settings")
            return
        }
        let insulinPA: Double = profile.curve == .ultraRapid ? 50 : 65
        let insulinFactor: Double
        if profile.useCustomPeakTime {
            insulinFactor = 120 - profile.insulinPeakTime
            write("Custom insulinpeakTime set to: \(text(profile.insulinPeakTime)), insulinFactor: \(text(insulinFactor))")
        } else {
            insulinFactor = 120 - insulinPA
            write("insulinFactor set to : " + text(insulinFactor))
        }
        let weightedAverage = variables.weightedAverage.double
        guard variables.weigthPercentage.double > 0, weightedAverage > 0 else {
            write("Dynamic ISF disabled. Not enough TDD data.")
            return
        }
        let tdd = weightedAverage
        write("Using a weighted TDD average: " + text(weightedAverage))
        let tddFactor = weightedAverage / variables.average_total_data.double
        let adjustmentFactor = profile.adjustmentFactor
        // oref0: the newest record as sent, an error code too
        let bg = glucose.isEmpty ? 100 : glucose[0].glucose.map { Double($0) } ?? .nan

        var newRatio: Double
        if !profile.sigmoid {
            let power = bg / insulinFactor + 1
            newRatio = Self.round(settings.sens * adjustmentFactor * tdd * Foundation.log(power) / 1800, 2)
            write("Dynamic ISF enabled. Dynamic Ratio (Logarithmic formula): " + text(newRatio))
        } else {
            let interval = autosensMax - autosensMin
            write("autosens_interval: " + text(interval))
            let bgDev = (bg - target) * 0.0555
            var maxMinusOne = autosensMax - 1
            if autosensMax == 1 {
                maxMinusOne = autosensMax + 0.01 - 1
            }
            let fixOffset = Foundation.log10(1 / maxMinusOne - autosensMin / maxMinusOne) / Foundation.log10(M_E)
            let exponent = bgDev * adjustmentFactor * tddFactor + fixOffset
            newRatio = Self.round(interval / (1 + Foundation.exp(-exponent)) + autosensMin, 2)
        }
        if newRatio > autosensMax {
            write(", Dynamic ISF limited by autosens_max setting to: \(text(autosensMax)), from: \(text(newRatio))")
            newRatio = autosensMax
        } else if newRatio < autosensMin {
            write(", Dynamic ISF limited by autosens_min setting to: \(text(autosensMin)), from: \(text(newRatio))")
            newRatio = autosensMin
        }
        if profile.enableDynamicCR {
            settings.carbRatio = Self.round(settings.carbRatio / newRatio, 1)
            write(". Dynamic CR enabled, Dynamic CR: \(text(settings.carbRatio)) g/U.")
        }
        let isf = Self.round(settings.sens / newRatio, 1)
        guard autosensRatio != nil else { throw IAPSDetermineBasalError.missingAutosens }
        autosensRatio = newRatio
        if profile.sigmoid {
            write(
                "Dynamic ISF enabled. Dynamic Ratio (Sigmoid function): \(text(newRatio)). New ISF = \(text(isf)) mg/dl / "
                    + "\(text(Self.round(0.0555 * isf, 1))) mmol/l."
            )
        }
    }

    /// The Auto ISF stage's ratio as the autosens ratio, its CR with Auto CR, its SMB switch; nothing for a
    /// ratio of 0 or none.
    mutating func applyAutoISF() throws {
        // oref0: a ratio of 0 skips the hand-over, the SMB switch too
        guard let aisf = profile.aisf, aisf != 0, !aisf.isNaN else { return }
        guard autosensRatio != nil else { throw IAPSDetermineBasalError.missingAutosens }
        autosensRatio = aisf
        write("Auto ISF ratio: " + text(aisf))
        if profile.iaps.autocr {
            settings.carbRatio = Self.round(settings.carbRatio / aisf, 1)
            write("Auto CR ratio: " + text(settings.carbRatio))
        }
        if microBolusAllowed, profile.microbolusAllowed != true {
            microBolusAllowed = false
            write("SMBs disabled by Auto ISF layer")
        }
    }
}
