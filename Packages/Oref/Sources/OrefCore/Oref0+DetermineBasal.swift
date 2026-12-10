import Foundation

public extension Oref0 {
    /// The dosing decision (oref0 `determine-basal`): the temp basal and the microbolus for now, the predicted
    /// glucose curves, and the reason, from the glucose status, the IOB stage's ticks, the meal stage's carbs
    /// and the profile.
    ///
    /// In order: the CGM check; the sensitivity ratio (a temp target's, else autosens), the basal, the
    /// targets and the threshold; the ISF; the running temp against the pump history; BGI, deviation and
    /// eventual BG; the predictions; carbs required; then the first of: low glucose suspend, the cancel
    /// before the hour, a low temp, the current basal, a high temp with or without a microbolus.
    ///
    /// The answer has a `reason`, except one that has an `error` instead (fewer than 2 IOB ticks, an
    /// eventual BG that is not a number).
    static func determineBasal(_ inputs: DetermineBasalInputs) -> DetermineBasalResult {
        var run = DetermineBasalRun(inputs: inputs)
        var result = run.decide()
        result.log = run.log?.lines
        return result
    }
}

/// The log lines of one run.
final class LogLines {
    var lines: [String] = []
}

/// One run of the dosing decision: the answer so far and every value worked out on the way.
struct DetermineBasalRun {
    let inputs: Oref0.DetermineBasalInputs
    let profile: Oref0.DetermineBasalProfile
    let status: Oref0.GlucoseStatus
    let currentTemp: Oref0.CurrentTemp
    let meal: Oref0.DetermineBasalMeal
    /// The clock's milliseconds.
    let now: Double

    var rT = Oref0.DetermineBasalResult()
    /// nil when the inputs do not ask for the log.
    let log: LogLines?

    // the glucose and the targets
    var basal = 0.0
    var bg = 0.0
    var tick = "0"
    /// The tick read as a number.
    var tickValue = 0.0
    var minDelta = 0.0
    var minAvgDelta = 0.0
    var maxDelta = 0.0
    var minBG = 0.0
    var maxBG = 0.0
    var targetBG = 0.0
    var sensitivityRatio: Double?
    var threshold = 0.0
    var sens = 0.0
    // the eventual BG
    var bgi = 0.0
    var deviation = 0.0
    var naiveEventualBG = 0.0
    var eventualBG = 0.0
    var expectedDelta = 0.0
    var enableSMB = false
    // carbs and predictions
    var ci = 0.0
    var uci = 0.0
    var csf = 0.0
    var remainingCATime = 0.0
    var remainingCIpeak = 0.0
    var cid = 0.0
    var iobPredictions: [Double] = []
    var cobPredictions: [Double] = []
    var minIOBPredBG = 999.0
    var minPredBG = 0.0
    var minGuardBG = 0.0
    var carbsReq = 0.0

    init(inputs: Oref0.DetermineBasalInputs) {
        self.inputs = inputs
        profile = inputs.profile
        status = inputs.glucoseStatus
        currentTemp = inputs.currentTemp
        meal = inputs.meal
        now = inputs.clock.milliseconds
        log = inputs.recordsLog ? LogLines() : nil
    }

    mutating func decide() -> Oref0.DetermineBasalResult {
        basal = roundBasal(profile.currentBasal)
        let profileCurrentBasal = basal
        let minAgo = Self.round((now - status.date) / 60 / 1000, 1)
        bg = status.glucose
        let roundedDelta = Self.round(status.delta, 0)
        if roundedDelta > 0 {
            tick = "+" + roundedDelta.javaScriptText
            tickValue = roundedDelta
        } else if roundedDelta < 0 {
            tick = roundedDelta.javaScriptText
            tickValue = roundedDelta
        }
        minDelta = Self.min(status.delta, status.shortAvgDelta)
        minAvgDelta = Self.min(status.shortAvgDelta, status.longAvgDelta)
        maxDelta = Self.max(Self.max(status.delta, status.shortAvgDelta), status.longAvgDelta)

        if bg <= 10 || bg == 38 || status.noise >= 3 || minAgo > 12 {
            return cgmStop()
        }

        minBG = profile.minBG
        maxBG = profile.maxBG
        targetBG = (profile.minBG + profile.maxBG) / 2
        sensitivityAndTargets(profileCurrentBasal: profileCurrentBasal)

        let profileSens = Self.round(profile.sens, 1)
        sens = profile.sens
        if inputs.autosensRatio != nil {
            sens = Self.round(profile.sens / (sensitivityRatio ?? .nan), 1)
            write(sens != profileSens ? "ISF from \(text(profileSens)) to \(text(sens))" : "ISF unchanged: \(text(sens))")
        }
        write("; CR: " + text(profile.carbRatio))

        guard inputs.iob.count > 1, let first = inputs.iob.first else {
            rT.error = "Error: iob_data missing some property. "
            return rT
        }
        if let stop = historyCheck() {
            return stop
        }
        return eventualGlucose(first)
    }

    // MARK: Numbers and text

    /// To `digits` decimals, halves towards +∞, the sign of a zero kept.
    static func round(_ value: Double, _ digits: Int) -> Double {
        let scale = powersOfTen[digits]
        return (value * scale).roundHalfUpSigned / scale
    }

    static let powersOfTen: [Double] = [1, 10, 100, 1000, 10000]

    /// The smaller: NaN when either is NaN.
    static func min(_ lhs: Double, _ rhs: Double) -> Double {
        Double.propagatingMin(lhs, rhs)
    }

    /// The larger: NaN when either is NaN.
    static func max(_ lhs: Double, _ rhs: Double) -> Double {
        Double.propagatingMax(lhs, rhs)
    }

    func text(_ value: Double) -> String {
        value.javaScriptText
    }

    /// A glucose value as the reason shows it: mmol/L to 1 decimal, else mg/dL whole.
    func convertBG(_ value: Double) -> Double {
        profile.mmolOut ? Self.round(value / 18, 1) : value.roundHalfUpSigned
    }

    func bgText(_ value: Double) -> String {
        convertBG(value).javaScriptText
    }

    /// To 2 decimals, the digits written out.
    static func fixed2(_ value: Double) -> String {
        guard value.isFinite, Swift.abs(value) < 1E21 else { return value.javaScriptText }
        return String(format: "%.2f", value.toFixed2)
    }

    /// Appends to the reason; a reason not yet set reads "undefined".
    mutating func appendReason(_ part: String) {
        rT.reason = (rT.reason ?? "undefined") + part
    }

    func write(_ line: @autoclosure () -> String) {
        log?.lines.append(line())
    }

    // MARK: Before the predictions

    /// The CGM check stops the decision: replaces a high temp with the basal, shortens a long zero temp, or
    /// does nothing.
    mutating func cgmStop() -> Oref0.DetermineBasalResult {
        // oref0: the reason was never set, so it starts with "undefined"
        if currentTemp.rate > basal {
            appendReason(". Replacing high temp basal of \(text(currentTemp.rate)) with neutral temp of \(text(basal))")
            rT.deliverAt = now
            rT.temp = "absolute"
            rT.duration = 30
            rT.rate = basal
        } else if currentTemp.rate == 0, currentTemp.duration > 30 {
            appendReason(". Shortening \(text(currentTemp.duration))m long zero temp to 30m. ")
            rT.deliverAt = now
            rT.temp = "absolute"
            rT.duration = 30
            rT.rate = 0
        } else {
            appendReason(". Temp \(text(currentTemp.rate)) <= current basal \(text(basal))U/hr; doing nothing. ")
        }
        return rT
    }

    /// The sensitivity ratio (a temp target's, else autosens) and the basal it gives; the targets raised or
    /// lowered by autosens without a temp target, and raised for noisy readings; the threshold.
    mutating func sensitivityAndTargets(profileCurrentBasal: Double) {
        let normalTarget = 99.0
        let halfBasalTarget = profile.halfBasalExerciseTarget.isTruthy ? profile.halfBasalExerciseTarget : 160
        let highTempTargetRaises = profile.exerciseMode || profile.highTemptargetRaisesSensitivity
        if highTempTargetRaises && profile.temptargetSet && targetBG > normalTarget
            || profile.lowTemptargetLowersSensitivity && profile.temptargetSet && targetBG < normalTarget
        {
            let c = halfBasalTarget - normalTarget
            var ratio = c * (c + targetBG - normalTarget) <= 0 ? profile.autosensMax : c / (c + targetBG - normalTarget)
            ratio = Self.round(Self.min(ratio, profile.autosensMax), 2)
            sensitivityRatio = ratio
            write("Sensitivity ratio set to \(text(ratio)) based on temp target of \(text(targetBG)); ")
        } else if let autosensRatio = inputs.autosensRatio {
            sensitivityRatio = autosensRatio
            write("Autosens ratio: \(text(autosensRatio)); ")
        }
        if let ratio = sensitivityRatio, ratio.isTruthy {
            basal = roundBasal(profile.currentBasal * ratio)
            write(
                basal != profileCurrentBasal
                    ? "Adjusting basal from \(text(profileCurrentBasal)) to \(text(basal)); "
                    : "Basal unchanged: \(text(basal)); "
            )
        }

        let adjustsTarget = inputs.autosensRatio.map {
            profile.sensitivityRaisesTarget && $0 < 1 || profile.resistanceLowersTarget && $0 > 1
        } ?? false
        if !profile.temptargetSet, adjustsTarget, let ratio = inputs.autosensRatio {
            minBG = Self.round((minBG - 60) / ratio, 0) + 60
            maxBG = Self.round((maxBG - 60) / ratio, 0) + 60
            let newTargetBG = Self.max(80, Self.round((targetBG - 60) / ratio, 0) + 60)
            write(
                targetBG == newTargetBG
                    ? "target_bg unchanged: \(text(newTargetBG)); "
                    : "target_bg from \(text(targetBG)) to \(text(newTargetBG)); "
            )
            targetBG = newTargetBG
        }

        if status.noise >= 2 {
            let multiplier = Self.max(1.1, profile.noisyCGMTargetMultiplier)
            let adjustedMinBG = Self.round(Self.min(200, minBG * multiplier), 0)
            let adjustedTargetBG = Self.round(Self.min(200, targetBG * multiplier), 0)
            let adjustedMaxBG = Self.round(Self.min(200, maxBG * multiplier), 0)
            write("Raising target_bg for noisy / raw CGM data, from \(text(targetBG)) to \(text(adjustedTargetBG)); ")
            minBG = adjustedMinBG
            targetBG = adjustedTargetBG
            maxBG = adjustedMaxBG
        }

        let minimumThreshold = profile.thresholdSetting.isTruthy ? profile.thresholdSetting : 65
        threshold = Self.max(minBG - 0.5 * (minBG - 40), minimumThreshold)
        write("Glucose threshold: " + bgText(threshold))
    }

    /// Cancels the running temp when it differs from the pump history's: another rate, or the history's
    /// temp ended over 5 minutes ago.
    mutating func historyCheck() -> Oref0.DetermineBasalResult? {
        let lastTemp = inputs.lastTemp
        let lastTempAge = lastTemp.map { Self.round((now - $0.date) / 60000, 0) } ?? 0
        write(
            "currenttemp: [object Object] lastTempAge: \(text(lastTempAge)) m tempModulus: "
                + "\(text((lastTempAge + currentTemp.duration).truncatingRemainder(dividingBy: 30))) m"
        )
        rT.temp = "absolute"
        rT.deliverAt = now
        if inputs.microBolusAllowed, let lastTemp, let lastRate = lastTemp.rate,
           Swift.abs(currentTemp.rate - lastRate) > 0.001, lastTempAge > 10, currentTemp.duration.isTruthy
        {
            rT
                .reason =
                "Warning: currenttemp rate \(text(currentTemp.rate)) != lastTemp rate \(text(lastRate)) from pumphistory; canceling temp"
            return setTempBasal(0, 0)
        }
        if let lastTemp, currentTemp.duration > 0 {
            let lastTempEnded = lastTempAge - (lastTemp.duration ?? .nan)
            if lastTempEnded > 5, lastTempAge > 10 {
                rT
                    .reason =
                    "Warning: currenttemp running but lastTemp from pumphistory ended \(text(lastTempEnded))m ago; canceling temp"
                return setTempBasal(0, 0)
            }
        }
        return nil
    }

    /// BGI, the deviation and the eventual BG; then the predictions and the dosing.
    mutating func eventualGlucose(_ first: Oref0.DetermineBasalIOB) -> Oref0.DetermineBasalResult {
        bgi = Self.round(-first.activity * sens * 5, 2)
        deviation = Self.round(6 * (minDelta - bgi), 0)
        if deviation < 0 {
            deviation = Self.round(6 * (minAvgDelta - bgi), 0)
            if deviation < 0 {
                deviation = Self.round(6 * (status.longAvgDelta - bgi), 0)
            }
        }
        naiveEventualBG = first.iob > 0
            ? Self.round(bg - first.iob * sens, 0)
            : Self.round(bg - first.iob * Self.min(sens, profile.sens), 0)
        eventualBG = naiveEventualBG + deviation
        if eventualBG.isNaN {
            rT.error = "Error: could not calculate eventualBG. "
            return rT
        }
        expectedDelta = Self.round(bgi + (targetBG - eventualBG) / 24, 1)

        rT = Oref0.DetermineBasalResult(
            temp: "absolute",
            bg: bg,
            tick: tick,
            eventualBG: eventualBG,
            insulinReq: 0,
            reservoir: inputs.reservoir,
            deliverAt: now,
            sensitivityRatio: sensitivityRatio
        )
        enableSMB = smbEnabled()
        predict()
        return dose(first)
    }

    /// Whether SMBs may be given, before the guard and the delta checks.
    mutating func smbEnabled() -> Bool {
        if !inputs.microBolusAllowed {
            write("SMB disabled (!microBolusAllowed)")
            return false
        }
        if !profile.allowSMBWithHighTemptarget, profile.temptargetSet, targetBG > 99 {
            write("SMB disabled due to high temptarget of " + text(targetBG))
            return false
        }
        // oref0: `A52_risk_enable` is never set, so Bolus Wizard use never turns SMBs off
        let sixHourWarning =
            "Warning: SMB enabled within 6h of using Bolus Wizard: be sure to easy bolus 30s before using Bolus Wizard"
        let carbsWarning = "Warning: SMB enabled with Bolus Wizard carbs: be sure to easy bolus 30s before using Bolus Wizard"
        if profile.enableSMBAlways {
            write(meal.bwFound ? sixHourWarning : "SMB enabled due to enableSMB_always")
            return true
        }
        if profile.enableSMBWithCOB, meal.mealCOB.isTruthy {
            write(meal.bwCarbs.isTruthy ? carbsWarning : "SMB enabled for COB of " + text(meal.mealCOB))
            return true
        }
        if profile.enableSMBAfterCarbs, meal.carbs.isTruthy {
            write(meal.bwCarbs.isTruthy ? carbsWarning : "SMB enabled for 6h after carb entry")
            return true
        }
        if profile.enableSMBWithTemptarget, profile.temptargetSet, targetBG < 100 {
            write(meal.bwFound ? sixHourWarning : "SMB enabled for temptarget of " + bgText(targetBG))
            return true
        }
        if profile.enableSMBHighBG, bg >= profile.enableSMBHighBGTarget {
            write("Checking BG to see if High for SMB enablement.")
            write("Current BG \(text(bg))  | High BG  \(text(profile.enableSMBHighBGTarget))")
            write(
                meal.bwFound
                    ?
                    "Warning: High BG SMB enabled within 6h of using Bolus Wizard: be sure to easy bolus 30s before using Bolus Wizard"
                    : "High BG detected. Enabling SMB."
            )
            return true
        }
        write("SMB disabled (no enableSMB preferences active or no condition satisfied)")
        return false
    }
}
