import Foundation

extension DetermineBasalRun {
    /// The carb impact and its duration, the predicted curves (IOB, zero temp, COB, UAM) over the IOB
    /// ticks, the eventual BG they raise, and the lowest predicted and guard values the dosing reads.
    mutating func predict() {
        let carbs = carbAbsorption()
        var curves = PredictionLoop(run: self, carbs: carbs)
        // bounded by the number of IOB ticks
        for tick in inputs.iob {
            guard let zeroTempActivity = tick.zeroTempActivity else {
                write("Problem with iobArray.  Optional feature Advanced Meal Assist disabled")
                break
            }
            curves.step(tick, zeroTempActivity: zeroTempActivity)
        }
        if meal.mealCOB.isTruthy {
            write("predCIs (mg/dL/5m): " + curves.predCIs.map(text).joined(separator: " "))
            write("remainingCIs:       " + curves.remainingCIs.map(text).joined(separator: " "))
        }
        finishCurves(&curves)
        blend(curves)
    }

    /// The carb impact now (`ci`, `uci`), the time left to absorb the carbs, the peak impact of the carbs it
    /// does not show, and the slope of the deviations; `cid` the 5-minute steps the impact lasts.
    mutating func carbAbsorption() -> Double {
        ci = Self.round(minDelta - bgi, 1)
        uci = Self.round(minDelta - bgi, 1)
        csf = sens / profile.carbRatio
        write("profile.sens: \(text(profile.sens)) sens: \(text(sens)) CSF: \(text(csf))")
        let maxCI = Self.round(30 * csf * 5 / 60, 1)
        if ci > maxCI {
            write("Limiting carb impact from \(text(ci)) to \(text(maxCI)) mg/dL/5m ( 30 g/h )")
            ci = maxCI
        }
        var remainingCATimeMin = 3.0
        if let ratio = sensitivityRatio, ratio.isTruthy {
            remainingCATimeMin = remainingCATimeMin / ratio
        }
        remainingCATime = remainingCATimeMin
        if meal.carbs.isTruthy {
            remainingCATimeMin = Self.max(remainingCATimeMin, meal.mealCOB / 20)
            let lastCarbAge = Self.round((now - (meal.lastCarbTime ?? .nan)) / 60000, 0)
            let fractionCOBAbsorbed = (meal.carbs - meal.mealCOB) / meal.carbs
            remainingCATime = Self.round(remainingCATimeMin + 1.5 * lastCarbAge / 60, 1)
            write(
                "Last carbs \(text(lastCarbAge)) minutes ago; remainingCATime: \(text(remainingCATime)) hours; "
                    + "\(text(Self.round(100 * fractionCOBAbsorbed, 0)))% carbs absorbed"
            )
        }
        let totalCI = Self.max(0, ci / 5 * 60 * remainingCATime / 2)
        let totalCA = totalCI / csf
        let remainingCarbsCap = profile.remainingCarbsCap.isTruthy ? Self.min(90, profile.remainingCarbsCap) : 90
        let remainingCarbsFraction = profile.remainingCarbsFraction.isTruthy ? Self.min(1, profile.remainingCarbsFraction) : 1
        let remainingCarbsIgnore = 1 - remainingCarbsFraction
        var remainingCarbs = Self.max(0, meal.mealCOB - totalCA - meal.carbs * remainingCarbsIgnore)
        remainingCarbs = Self.min(remainingCarbsCap, remainingCarbs)
        remainingCIpeak = remainingCarbs * csf * 5 / 60 / (remainingCATime / 2)
        let slopeFromMaxDeviation = Self.round(meal.slopeFromMaxDeviation, 2)
        let slopeFromMinDeviation = Self.round(meal.slopeFromMinDeviation, 2)
        let slopeFromDeviations = Self.min(slopeFromMaxDeviation, -slopeFromMinDeviation / 3)
        cid = ci == 0 ? 0 : Self.min(60 * remainingCATime / 5 / 2, Self.max(0, meal.mealCOB * csf / ci))
        write(
            "Carb Impact: \(text(ci)) mg/dL per 5m; CI Duration: \(text(Self.round(5 * cid / 60 * 2, 1))) hours; "
                + "remaining CI ( \(text(remainingCATime))  peak): \(text(Self.round(remainingCIpeak, 1))) mg/dL per 5m"
        )
        return slopeFromDeviations
    }

    /// The curves clamped to 39–401 and rounded, their flat (zero temp: rising above the target) ends cut;
    /// COB and UAM given when carbs show, raising the eventual BG.
    mutating func finishCurves(_ curves: inout PredictionLoop) {
        var predictions = Oref0.DetermineBasalPredictions(iob: [], zt: [])
        func clamped(_ values: [Double]) -> [Double] {
            values.map { Self.round(Self.min(401, Self.max(39, $0)), 0) }
        }
        func flatEndCut(_ values: [Double]) -> [Double] {
            var values = values
            // bounded by the number of values
            while values.count - 1 > 12, values[values.count - 2] == values[values.count - 1] {
                values.removeLast()
            }
            return values
        }
        iobPredictions = flatEndCut(clamped(curves.iob))
        predictions.iob = iobPredictions
        let lastIOBpredBG = Self.round(iobPredictions[iobPredictions.count - 1], 0)
        var zt = clamped(curves.zt)
        // bounded by the number of values
        while zt.count - 1 > 6, !(zt[zt.count - 2] >= zt[zt.count - 1] || zt[zt.count - 1] <= targetBG) {
            zt.removeLast()
        }
        predictions.zt = zt
        var lastCOBpredBG: Double?
        var lastUAMpredBG: Double?
        if meal.mealCOB > 0, ci > 0 || remainingCIpeak > 0 {
            cobPredictions = flatEndCut(clamped(curves.cob))
            predictions.cob = cobPredictions
            let last = Self.round(cobPredictions[cobPredictions.count - 1], 0)
            lastCOBpredBG = last
            eventualBG = Self.max(eventualBG, last)
        }
        if ci > 0 || remainingCIpeak > 0 {
            if profile.enableUAM {
                let uam = flatEndCut(clamped(curves.uam))
                predictions.uam = uam
                let last = Self.round(uam[uam.count - 1], 0)
                lastUAMpredBG = last
                if uam[uam.count - 1].isTruthy {
                    eventualBG = Self.max(eventualBG, last)
                }
            }
            rT.eventualBG = eventualBG
        }
        rT.predBGs = predictions
        curves.lastIOBpredBG = lastIOBpredBG
        curves.lastCOBpredBG = lastCOBpredBG
        curves.lastUAMpredBG = lastUAMpredBG
        write("UAM Impact: \(text(uci)) mg/dL per 5m; UAM Duration: \(text(curves.uamDuration)) hours")
    }

    /// The lowest predicted BG, the average and the guard, blended by the carbs left; the reason's opening.
    mutating func blend(_ curves: PredictionLoop) {
        minIOBPredBG = Self.max(39, curves.minIOBPredBG)
        let minCOBPredBG = Self.max(39, curves.minCOBPredBG)
        let minUAMPredBG = Self.max(39, curves.minUAMPredBG)
        minPredBG = Self.round(minIOBPredBG, 0)
        let fractionCarbsLeft = meal.mealCOB / meal.carbs
        // oref0: the loop's last values, one tick past the curves and not clamped
        var avgPredBG: Double
        if minUAMPredBG < 999, minCOBPredBG < 999 {
            avgPredBG = Self.round((1 - fractionCarbsLeft) * curves.uamPredBG + fractionCarbsLeft * curves.cobPredBG, 0)
        } else if minCOBPredBG < 999 {
            avgPredBG = Self.round((curves.iobPredBG + curves.cobPredBG) / 2, 0)
        } else if minUAMPredBG < 999 {
            avgPredBG = Self.round((curves.iobPredBG + curves.uamPredBG) / 2, 0)
        } else {
            avgPredBG = Self.round(curves.iobPredBG, 0)
        }
        let minZTGuardBG = curves.minZTGuardBG
        if minZTGuardBG > avgPredBG {
            avgPredBG = minZTGuardBG
        }

        if cid.isTruthy || remainingCIpeak > 0 {
            minGuardBG = profile.enableUAM
                ? fractionCarbsLeft * curves.minCOBGuardBG + (1 - fractionCarbsLeft) * curves.minUAMGuardBG
                : curves.minCOBGuardBG
        } else {
            minGuardBG = profile.enableUAM ? curves.minUAMGuardBG : curves.minIOBGuardBG
        }
        minGuardBG = Self.round(minGuardBG, 0)

        var minZTUAMPredBG = minUAMPredBG
        if minZTGuardBG < threshold {
            minZTUAMPredBG = (minUAMPredBG + minZTGuardBG) / 2
        } else if minZTGuardBG < targetBG {
            let blendPct = (minZTGuardBG - threshold) / (targetBG - threshold)
            let blendedMinZTGuardBG = minUAMPredBG * blendPct + minZTGuardBG * (1 - blendPct)
            minZTUAMPredBG = (minUAMPredBG + blendedMinZTGuardBG) / 2
        } else if minZTGuardBG > minUAMPredBG {
            minZTUAMPredBG = (minUAMPredBG + minZTGuardBG) / 2
        }
        minZTUAMPredBG = Self.round(minZTUAMPredBG, 0)

        if meal.carbs.isTruthy {
            if !profile.enableUAM, minCOBPredBG < 999 {
                minPredBG = Self.round(Self.max(minIOBPredBG, minCOBPredBG), 0)
            } else if minCOBPredBG < 999 {
                let blendedMinPredBG = fractionCarbsLeft * minCOBPredBG + (1 - fractionCarbsLeft) * minZTUAMPredBG
                minPredBG = Self.round(Self.max(Self.max(minIOBPredBG, minCOBPredBG), blendedMinPredBG), 0)
            } else if profile.enableUAM {
                minPredBG = minZTUAMPredBG
            } else {
                minPredBG = minGuardBG
            }
        } else if profile.enableUAM {
            minPredBG = Self.round(Self.max(minIOBPredBG, minZTUAMPredBG), 0)
        }
        minPredBG = Self.min(minPredBG, avgPredBG)

        write("minPredBG: \(text(minPredBG)) minIOBPredBG: \(text(minIOBPredBG)) minZTGuardBG: \(text(minZTGuardBG))")
        if minCOBPredBG < 999 {
            write(" minCOBPredBG: " + text(minCOBPredBG))
        }
        if minUAMPredBG < 999 {
            write(" minUAMPredBG: " + text(minUAMPredBG))
        }
        write(" avgPredBG: \(text(avgPredBG)) COB: \(text(meal.mealCOB)) / \(text(meal.carbs))")
        if curves.maxCOBPredBG > bg {
            minPredBG = Self.min(minPredBG, curves.maxCOBPredBG)
        }

        rT.cob = meal.mealCOB
        rT.iob = inputs.iob[0].iob
        rT.bgi = convertBG(bgi)
        rT.deviation = convertBG(deviation)
        rT.isf = convertBG(sens)
        rT.cr = Self.round(profile.carbRatio, 2)
        rT.targetBG = convertBG(targetBG)
        var reason = "COB: \(text(meal.mealCOB)), Dev: \(text(convertBG(deviation))), BGI: \(text(convertBG(bgi))), "
            + "ISF: \(text(convertBG(sens))), CR: \(text(Self.round(profile.carbRatio, 2))), "
            + "minPredBG: \(bgText(minPredBG)), minGuardBG: \(bgText(minGuardBG)), IOBpredBG: \(bgText(curves.lastIOBpredBG))"
        if let last = curves.lastCOBpredBG, last > 0 {
            reason += ", COBpredBG: " + bgText(last)
        }
        if let last = curves.lastUAMpredBG, last > 0 {
            reason += ", UAMpredBG: " + bgText(last)
        }
        rT.reason = reason + "; "
    }
}

/// The predicted curves built tick by tick, with their lowest, highest and guard values.
struct PredictionLoop {
    let ci: Double
    let uci: Double
    let cid: Double
    let sens: Double
    let remainingCATime: Double
    let remainingCIpeak: Double
    let slopeFromDeviations: Double
    let enableUAM: Bool

    var iob: [Double]
    var cob: [Double]
    var uam: [Double]
    var zt: [Double]
    var predCIs: [Double] = []
    var remainingCIs: [Double] = []
    /// The last tick's values (past the curves' 48), NaN before the first.
    var iobPredBG: Double
    var cobPredBG = Double.nan
    var uamPredBG = Double.nan
    var minIOBPredBG = 999.0
    var minCOBPredBG = 999.0
    var minUAMPredBG = 999.0
    var minCOBGuardBG = 999.0
    var minUAMGuardBG = 999.0
    var minIOBGuardBG = 999.0
    var minZTGuardBG = 999.0
    var maxIOBPredBG: Double
    var maxCOBPredBG: Double
    var uamDuration = 0.0
    var lastIOBpredBG = 0.0
    var lastCOBpredBG: Double?
    var lastUAMpredBG: Double?

    init(run: DetermineBasalRun, carbs slopeFromDeviations: Double) {
        ci = run.ci
        uci = run.uci
        cid = run.cid
        sens = run.sens
        remainingCATime = run.remainingCATime
        remainingCIpeak = run.remainingCIpeak
        self.slopeFromDeviations = slopeFromDeviations
        enableUAM = run.profile.enableUAM
        iob = [run.bg]
        cob = [run.bg]
        uam = [run.bg]
        zt = [run.bg]
        iobPredBG = run.eventualBG
        maxIOBPredBG = run.bg
        maxCOBPredBG = run.bg
    }

    mutating func step(_ tick: Oref0.DetermineBasalIOB, zeroTempActivity: Double) {
        let predBGI = DetermineBasalRun.round(-tick.activity * sens * 5, 2)
        let predZTBGI = DetermineBasalRun.round(-zeroTempActivity * sens * 5, 2)
        let predDev = ci * (1 - DetermineBasalRun.min(1, Double(iob.count) / 12))
        iobPredBG = iob[iob.count - 1] + predBGI + predDev
        let ztPredBG = zt[zt.count - 1] + predZTBGI
        let cobCount = Double(cob.count)
        let predCI = DetermineBasalRun.max(0, DetermineBasalRun.max(0, ci) * (1 - cobCount / DetermineBasalRun.max(2 * cid, 1)))
        let intervals = DetermineBasalRun.min(cobCount, 12 * remainingCATime - cobCount)
        let remainingCI = DetermineBasalRun.max(0, intervals / (remainingCATime / 2 * 12) * remainingCIpeak)
        remainingCIs.append(DetermineBasalRun.round(remainingCI, 0))
        predCIs.append(DetermineBasalRun.round(predCI, 0))
        cobPredBG = cob[cob.count - 1] + predBGI + DetermineBasalRun.min(0, predDev) + predCI + remainingCI
        let uamCount = Double(uam.count)
        let predUCIslope = DetermineBasalRun.max(0, uci + uamCount * slopeFromDeviations)
        let predUCImax = DetermineBasalRun.max(0, uci * (1 - uamCount / 36))
        let predUCI = DetermineBasalRun.min(predUCIslope, predUCImax)
        if predUCI > 0 {
            uamDuration = DetermineBasalRun.round(5 * (uamCount + 1) / 60, 1)
        }
        uamPredBG = uam[uam.count - 1] + predBGI + DetermineBasalRun.min(0, predDev) + predUCI
        if iob.count < 48 { iob.append(iobPredBG) }
        if cob.count < 48 { cob.append(cobPredBG) }
        if uam.count < 48 { uam.append(uamPredBG) }
        if zt.count < 48 { zt.append(ztPredBG) }
        if cobPredBG < minCOBGuardBG { minCOBGuardBG = DetermineBasalRun.round(cobPredBG, 0) }
        if uamPredBG < minUAMGuardBG { minUAMGuardBG = DetermineBasalRun.round(uamPredBG, 0) }
        if iobPredBG < minIOBGuardBG { minIOBGuardBG = DetermineBasalRun.round(iobPredBG, 0) }
        if ztPredBG < minZTGuardBG { minZTGuardBG = DetermineBasalRun.round(ztPredBG, 0) }
        // the lowest predictions only after 90 minutes (60 for UAM)
        if iob.count > 18, iobPredBG < minIOBPredBG { minIOBPredBG = DetermineBasalRun.round(iobPredBG, 0) }
        if iobPredBG > maxIOBPredBG { maxIOBPredBG = iobPredBG }
        let carbsShow = cid.isTruthy || remainingCIpeak > 0
        if carbsShow, cob.count > 18, cobPredBG < minCOBPredBG { minCOBPredBG = DetermineBasalRun.round(cobPredBG, 0) }
        // oref0: compared with the IOB curve's highest
        if carbsShow, cobPredBG > maxIOBPredBG { maxCOBPredBG = cobPredBG }
        if enableUAM, uam.count > 12, uamPredBG < minUAMPredBG { minUAMPredBG = DetermineBasalRun.round(uamPredBG, 0) }
    }
}
