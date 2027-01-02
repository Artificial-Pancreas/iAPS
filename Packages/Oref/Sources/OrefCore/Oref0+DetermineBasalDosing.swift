import Foundation

extension DetermineBasalRun {
    /// Carbs required; then the first of: low glucose suspend, the cancel before the hour, a low temp for an
    /// eventual BG under the target, the current basal (falling faster than expected, or in range), and a
    /// high temp with or without a microbolus.
    mutating func dose(_ first: Oref0.DetermineBasalIOB) -> Oref0.DetermineBasalResult {
        carbsRequired()

        let iob = first.iob
        let risingWithNegativeIOB = bg < threshold && iob < -profile.currentBasal * 20 / 60 && minDelta > 0
            && minDelta > expectedDelta
        if risingWithNegativeIOB {
            appendReason("IOB \(text(iob)) < \(text(Self.round(-profile.currentBasal * 20 / 60, 2)))")
            appendReason(" and minDelta \(bgText(minDelta)) > expectedDelta \(bgText(expectedDelta)); ")
        } else if bg < threshold || minGuardBG < threshold {
            appendReason("minGuardBG: \(bgText(minGuardBG))<\(bgText(threshold))")
            let bgUndershoot = targetBG - minGuardBG
            let worstCaseInsulinReq = bgUndershoot / sens
            var durationReq = Self.round(60 * worstCaseInsulinReq / profile.currentBasal, 0)
            durationReq = 30 * Self.round(durationReq / 30, 0)
            durationReq = Self.min(120, Self.max(30, durationReq))
            return setTempBasal(0, durationReq)
        }

        let minute = LocalClock(milliseconds: now, timeZone: inputs.clock.timeZone).minute
        if profile.skipNeutralTemps, minute >= 55 {
            appendReason("; Canceling temp at \(minute)m past the hour. ")
            return setTempBasal(0, 0)
        }

        if eventualBG < minBG {
            return lowTemp()
        }

        if minDelta < expectedDelta, !(inputs.microBolusAllowed && enableSMB) {
            if status.delta < minDelta {
                appendReason(
                    "Eventual BG \(bgText(eventualBG)) > \(bgText(minBG)) but Delta \(bgText(tickValue)) < Exp. Delta \(bgText(expectedDelta))"
                )
            } else {
                appendReason(
                    "Eventual BG \(bgText(eventualBG)) > \(bgText(minBG)) but Min. Delta \(Self.fixed2(minDelta)) < Exp. Delta \(bgText(expectedDelta))"
                )
            }
            return currentBasalAsTemp()
        }
        if Self.min(eventualBG, minPredBG) < maxBG, !(inputs.microBolusAllowed && enableSMB) {
            appendReason("\(bgText(eventualBG))-\(bgText(minPredBG)) in range: no temp required")
            return currentBasalAsTemp()
        }

        if eventualBG >= maxBG {
            appendReason("Eventual BG \(bgText(eventualBG)) >= \(bgText(maxBG)), ")
        }
        if iob > profile.maxIOB {
            appendReason("IOB \(text(Self.round(iob, 2))) > max_iob \(text(profile.maxIOB))")
            return currentBasalAsTemp()
        }
        return highTemp(iob: iob)
    }

    /// Carbs needed to stay above the threshold, given when at least the setting and needed within 45 minutes.
    mutating func carbsRequired() {
        var carbsReqBG = naiveEventualBG
        if carbsReqBG < 40 {
            carbsReqBG = Self.min(minGuardBG, carbsReqBG)
        }
        let bgUndershoot = threshold - carbsReqBG
        var minutesAboveMinBG = 240.0
        var minutesAboveThreshold = 240.0
        let curve = meal.mealCOB > 0 && (ci > 0 || remainingCIpeak > 0) ? cobPredictions : iobPredictions
        // bounded by the curve's length
        if let index = curve.firstIndex(where: { $0 < minBG }) {
            minutesAboveMinBG = 5 * Double(index)
        }
        if let index = curve.firstIndex(where: { $0 < threshold }) {
            minutesAboveThreshold = 5 * Double(index)
        }
        if enableSMB, minGuardBG < threshold {
            write("minGuardBG \(bgText(minGuardBG)) projected below \(bgText(threshold)) - disabling SMB")
            enableSMB = false
        }
        let maxDeltaBGThreshold = Self.min(profile.maxDeltaBGThreshold, 0.3)
        if maxDelta > maxDeltaBGThreshold * bg {
            let part = "maxDelta \(bgText(maxDelta)) > \(text(100 * maxDeltaBGThreshold))% of BG \(bgText(bg))"
            write(part + " - disabling SMB")
            appendReason(part + ": SMB disabled; ")
            enableSMB = false
        }
        write("BG projected to remain above \(bgText(minBG)) for \(text(minutesAboveMinBG)) minutes")
        if minutesAboveThreshold < 240 || minutesAboveMinBG < 60 {
            write("BG projected to remain above \(bgText(threshold)) for \(text(minutesAboveThreshold)) minutes")
        }
        let zeroTempDuration = minutesAboveThreshold
        let zeroTempEffect = profile.currentBasal * sens * zeroTempDuration / 60
        let cobForCarbsReq = Self.max(0, meal.mealCOB - 0.25 * meal.carbs)
        carbsReq = Self.round((bgUndershoot - zeroTempEffect) / csf - cobForCarbsReq, 0)
        write(
            "naive_eventualBG: \(bgText(naiveEventualBG)), bgUndershoot: \(bgText(bgUndershoot)), zeroTempDuration: "
                + "\(text(zeroTempDuration)), zeroTempEffect: \(text(Self.round(zeroTempEffect, 0))), carbsReq: \(text(carbsReq))"
        )
        if carbsReq >= profile.carbsReqThreshold, minutesAboveThreshold <= 45 {
            rT.carbsReq = carbsReq
            appendReason("\(text(carbsReq)) add'l carbs req w/in \(text(minutesAboveThreshold))m; ")
        }
    }

    /// The eventual BG is under the target: the current basal when rising faster than expected, else a temp
    /// that brings it up within 30 minutes (doubled for safety), a zero temp long enough to correct, or the
    /// running temp kept.
    mutating func lowTemp() -> Oref0.DetermineBasalResult {
        appendReason("Eventual BG \(bgText(eventualBG)) < \(bgText(minBG))")
        // oref0: carbsReq must round to exactly 0
        if minDelta > expectedDelta, minDelta > 0, !carbsReq.isTruthy {
            if naiveEventualBG < 40 {
                appendReason(", naive_eventualBG < 40. ")
                return setTempBasal(0, 30)
            }
            if status.delta > minDelta {
                // oref0: the tick's "+" is lost
                appendReason(", but Delta \(bgText(tickValue)) > expectedDelta \(bgText(expectedDelta))")
            } else {
                appendReason(", but Min. Delta \(Self.fixed2(minDelta)) > Exp. Delta \(bgText(expectedDelta))")
            }
            return currentBasalAsTemp()
        }

        var insulinReq = Self.round(2 * Self.min(0, (eventualBG - targetBG) / sens), 2)
        let naiveInsulinReq = Self.round(Self.min(0, (naiveEventualBG - targetBG) / sens), 2)
        let barelyFalling = minDelta < 0 && minDelta > expectedDelta
        if barelyFalling {
            insulinReq = Self.round(insulinReq * (minDelta / expectedDelta), 2)
        }
        let rate = roundBasal(basal + 2 * insulinReq)
        let insulinScheduled = currentTemp.duration * (currentTemp.rate - basal) / 60
        let minInsulinReq = Self.min(insulinReq, naiveInsulinReq)
        if insulinScheduled < minInsulinReq - 0.3 * basal {
            appendReason(", \(text(currentTemp.duration))m@\(Self.fixed2(currentTemp.rate)) is a lot less than needed. ")
            return setTempBasal(rate, 30)
        }
        if currentTemp.duration > 5, rate >= 0.8 * currentTemp.rate {
            appendReason(", temp \(text(currentTemp.rate)) ~< req \(text(rate))U/hr. ")
            return rT
        }
        if rate <= 0 {
            let bgUndershoot = targetBG - naiveEventualBG
            let worstCaseInsulinReq = bgUndershoot / sens
            var durationReq = Self.round(60 * worstCaseInsulinReq / profile.currentBasal, 0)
            if durationReq < 0 {
                durationReq = 0
            } else {
                durationReq = 30 * Self.round(durationReq / 30, 0)
                durationReq = Self.min(120, Self.max(0, durationReq))
            }
            if durationReq > 0 {
                appendReason(", setting \(text(durationReq))m zero temp. ")
                return setTempBasal(rate, durationReq)
            }
        } else {
            appendReason(", setting \(text(rate))U/hr. ")
        }
        return setTempBasal(rate, 30)
    }

    /// Keeps a running temp at the basal with over 15 minutes left, else sets the basal as a 30-minute temp.
    mutating func currentBasalAsTemp() -> Oref0.DetermineBasalResult {
        if currentTemp.duration > 15, roundBasal(basal) == roundBasal(currentTemp.rate) {
            appendReason(", temp \(text(currentTemp.rate)) ~ req \(text(basal))U/hr. ")
            return rT
        }
        appendReason("; setting current basal of \(text(basal)) as temp. ")
        return setTempBasal(basal, 30)
    }

    /// The insulin to bring the lowest predicted BG to the target, within max IOB: a microbolus when SMBs are
    /// on, and a high temp (held at the max safe basal), or the running temp kept.
    mutating func highTemp(iob: Double) -> Oref0.DetermineBasalResult {
        var insulinReq = Self.round((Self.min(minPredBG, eventualBG) - targetBG) / sens, 2)
        if insulinReq > profile.maxIOB - iob {
            appendReason("max_iob \(text(profile.maxIOB)), ")
            insulinReq = profile.maxIOB - iob
        }
        var rate = roundBasal(basal + 2 * insulinReq)
        insulinReq = Self.round(insulinReq, 3)
        rT.insulinReq = insulinReq
        if inputs.microBolusAllowed, enableSMB, bg > threshold {
            if let result = microbolus(insulinReq: insulinReq, iob: iob) {
                return result
            }
        }

        let maxSafeBasal = maxSafeBasal
        if rate > maxSafeBasal {
            appendReason("adj. req. rate: \(text(rate)) to maxSafeBasal: \(text(Self.round(maxSafeBasal, 4))), ")
            rate = roundBasal(maxSafeBasal)
        }
        let insulinScheduled = currentTemp.duration * (currentTemp.rate - basal) / 60
        if insulinScheduled >= 2 * insulinReq {
            appendReason(
                "\(text(currentTemp.duration))m@\(Self.fixed2(currentTemp.rate)) > 2 * insulinReq. Setting temp basal of \(text(rate))U/hr. "
            )
            return setTempBasal(rate, 30)
        }
        if currentTemp.duration == 0 {
            appendReason("no temp, setting \(text(rate))U/hr. ")
            return setTempBasal(rate, 30)
        }
        if currentTemp.duration > 5, roundBasal(rate) <= roundBasal(currentTemp.rate) {
            appendReason("temp \(text(currentTemp.rate)) >~ req \(text(rate))U/hr. ")
            return rT
        }
        appendReason("temp \(text(currentTemp.rate))<\(text(rate))U/hr. ")
        return setTempBasal(rate, 30)
    }

    /// Half the insulin required (the delivery ratio), at most max-bolus minutes of basal, down to the bolus
    /// increment, once the SMB interval has passed; a low or zero temp for the time needed to come back up.
    /// An answer when a temp is needed, nil to go on to the high temp.
    mutating func microbolus(insulinReq: Double, iob: Double) -> Oref0.DetermineBasalResult? {
        let mealInsulinReq = Self.round(meal.mealCOB / profile.carbRatio, 3)
        let currentBasal = profile.currentBasal
        let maxBolus: Double
        if iob > mealInsulinReq, iob > 0 {
            write("IOB \(text(iob)) > COB \(text(meal.mealCOB)); mealInsulinReq = \(text(mealInsulinReq))")
            if profile.maxUAMSMBBasalMinutes.isTruthy {
                write(
                    "profile.maxUAMSMBBasalMinutes: \(text(profile.maxUAMSMBBasalMinutes)) profile.current_basal: \(text(currentBasal))"
                )
                maxBolus = Self.round(currentBasal * profile.maxUAMSMBBasalMinutes / 60, 1)
            } else {
                write("profile.maxUAMSMBBasalMinutes undefined: defaulting to 30m")
                maxBolus = Self.round(30 * currentBasal / 60, 1)
            }
        } else {
            write("profile.maxSMBBasalMinutes: \(text(profile.maxSMBBasalMinutes)) profile.current_basal: \(text(currentBasal))")
            maxBolus = Self.round(currentBasal * profile.maxSMBBasalMinutes / 60, 1)
        }
        var smbDeliveryRatio = 0.5
        if profile.smbDeliveryRatio.isTruthy {
            smbDeliveryRatio = Self.min(Self.max(profile.smbDeliveryRatio, 0.1), 1)
            write("SMB Ratio: " + text(smbDeliveryRatio))
        }
        let bolusIncrement = profile.bolusIncrement.isTruthy ? profile.bolusIncrement : 0.1
        let roundSMBTo = 1 / bolusIncrement
        let microBolus = (Self.min(insulinReq * smbDeliveryRatio, maxBolus) * roundSMBTo).rounded(.down) / roundSMBTo
        let worstCaseInsulinReq = (targetBG - (naiveEventualBG + minIOBPredBG) / 2) / sens
        var durationReq = Self.round(60 * worstCaseInsulinReq / currentBasal, 0)
        if insulinReq > 0, microBolus < bolusIncrement {
            durationReq = 0
        }
        var smbLowTempReq = 0.0
        if durationReq <= 0 {
            durationReq = 0
        } else if durationReq >= 30 {
            durationReq = 30 * Self.round(durationReq / 30, 0)
            durationReq = Self.min(60, Self.max(0, durationReq))
        } else {
            smbLowTempReq = roundBasal(basal * (30 - durationReq) / 30)
            durationReq = 30
        }
        appendReason(" insulinReq " + text(insulinReq))
        if microBolus >= maxBolus {
            appendReason("; maxBolus " + text(maxBolus))
        }
        if durationReq > 0 {
            appendReason("; setting \(text(durationReq))m low temp of \(text(smbLowTempReq))U/h")
        }
        appendReason(". ")

        let lastBolusAge = (now - (inputs.lastBolusTime ?? .nan)) / 1000
        var smbInterval = 3.0
        if profile.smbInterval.isTruthy {
            smbInterval = Self.min(10, Self.max(1, profile.smbInterval))
        }
        smbInterval = smbInterval * 60
        write(
            "naive_eventualBG \(bgText(naiveEventualBG)), \(text(durationReq))m \(text(smbLowTempReq))U/h temp needed; "
                + "last bolus \(text(Self.round(lastBolusAge / 60, 1)))m ago; maxBolus: \(text(maxBolus))"
        )
        if lastBolusAge > smbInterval - 6 {
            if microBolus > 0 {
                rT.units = microBolus
                appendReason("Microbolusing \(text(microBolus))U. ")
            }
        } else {
            let nextBolusSeconds = Self.round((smbInterval - lastBolusAge).truncatingRemainder(dividingBy: 60), 0)
                .truncatingRemainder(dividingBy: 60)
            let nextBolusMins = Self.round((smbInterval - lastBolusAge) / 60 - nextBolusSeconds / 60, 0)
            appendReason("Waiting \(text(nextBolusMins))m \(text(nextBolusSeconds))s to microbolus again. ")
        }
        guard durationReq > 0 else { return nil }
        rT.rate = smbLowTempReq
        rT.duration = durationReq
        return rT
    }
}
