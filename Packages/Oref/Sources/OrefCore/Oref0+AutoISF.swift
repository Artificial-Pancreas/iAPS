import Foundation

public extension Oref0 {
    /// The Auto ISF stage (iAPS `autoisf/autoisf.js`, after the override's settings are merged and with Auto
    /// ISF on): an ISF ratio from the glucose level, its acceleration, the rise after a meal and the time
    /// spent at a high level; the SMB delivery ratio; B30; SMBs limited by IOB.
    ///
    /// The glucose status comes first (`autoISFGlucoseStatus`, rounded as the stage reads it). With an
    /// exercise setting and a temp target of 118 mg/dL or more, or an override target of 118 or more, the
    /// stage stops there. Otherwise, in order: B30, the ratio, the SMB delivery ratio, the IOB threshold.
    ///
    /// Throws `AutoISFError.noGlucoseValue` from the glucose status, and `AutoISFError.missingAutosens`
    /// when the ratio is worked out without an autosens ratio.
    static func autoISF(_ inputs: AutoISFInputs) throws -> AutoISFResult {
        let status = try autoISFGlucoseStatus(glucose: inputs.glucose, fastGlucose: inputs.fastGlucose)
        let exerciseTarget = inputs.temptargetSet && inputs.minBG >= 118 || (inputs.overrideTarget.map { $0 >= 118 } ?? false)
        if inputs.exerciseSetting, exerciseTarget {
            return .disabledByExercise(status)
        }
        var stage = AutoISFStage(inputs: inputs, status: status.rounded)
        return try .ran(stage.run(unrounded: status))
    }
}

/// One full run of the stage: what it has decided and written so far.
struct AutoISFStage {
    let inputs: Oref0.AutoISFInputs
    /// As the stage reads it: rounded.
    let status: Oref0.AutoISFGlucoseStatus
    var messages: [String] = []
    var reasons: [String] = []
    var decisions: [Oref0.AutoISFDecision] = []
    var microbolusAllowed = true
    var b30Rate: Double?
    var maxSMBBasalMinutes: Double?
    var maxUAMSMBBasalMinutes: Double?

    init(inputs: Oref0.AutoISFInputs, status: Oref0.AutoISFGlucoseStatus) {
        self.inputs = inputs
        self.status = status
    }

    var settings: Oref0.AutoISFSettings { inputs.settings }

    /// The override's target when one is in use and above 6, else `minBG` (a temp target's too).
    var target: Double {
        // autoisf.js: an override's target is used over a temp target
        if let overrideTarget = inputs.overrideTarget, overrideTarget > 6 { return overrideTarget }
        return inputs.minBG
    }

    mutating func run(unrounded: Oref0.AutoISFGlucoseStatus) throws -> Oref0.AutoISFRun {
        decisions.append(.started)
        if let b30 = settings.b30 {
            applyB30(b30)
        }
        let parts = try ratio()
        let oldISF = convertBG(inputs.sens)
        let ratio = Self.round(parts.ratio, 2)
        if parts.ratio == inputs.autosensRatio {
            messages.append("Auto ISF = Autosens")
        }
        let smbDeliveryRatio = Self.round(smbRatio(bg: status.glucose), 2)
        applyIOBThreshold()
        decisions.append(.ended)
        return Oref0.AutoISFRun(
            ratio: ratio,
            acce: parts.acce,
            bg: parts.bg,
            pp: parts.pp,
            dura: parts.dura,
            final: parts.final,
            oldISF: oldISF,
            smbDeliveryRatio: smbDeliveryRatio,
            microbolusAllowed: microbolusAllowed,
            b30Rate: b30Rate,
            maxSMBBasalMinutes: maxSMBBasalMinutes,
            maxUAMSMBBasalMinutes: maxUAMSMBBasalMinutes,
            glucoseStatus: unrounded,
            messages: messages,
            reasons: reasons,
            decisions: decisions
        )
    }

    // MARK: Numbers and text

    /// To `digits` decimals, halves towards +∞, the sign of a zero kept.
    static func round(_ value: Double, _ digits: Int) -> Double {
        let scale = powersOfTen[digits]
        return (value * scale).roundHalfUpSigned / scale
    }

    static func floor(_ value: Double, _ digits: Int) -> Double {
        let scale = powersOfTen[digits]
        return (value * scale).rounded(.down) / scale
    }

    static let powersOfTen: [Double] = [1, 10, 100, 1000, 10000]

    /// A glucose value as the messages show it: mmol/L to 1 decimal, else mg/dL whole.
    func convertBG(_ value: Double) -> Double {
        inputs.mmolOut ? Self.round(value * 0.0555, 1) : value.roundHalfUpSigned
    }

    func text(_ value: Double) -> String {
        value.javaScriptText
    }

    func bgText(_ value: Double) -> String {
        convertBG(value).javaScriptText
    }

    // MARK: B30

    /// Runs with the loop closed, a temp target or override target under the level (not a temp target at or
    /// above it), and a manual bolus of at least the start amount within the duration.
    mutating func applyB30(_ b30: Oref0.B30Settings) {
        guard b30.closedLoop else { return }
        let lowTempTarget = inputs.temptargetSet && inputs.minBG < b30.targetLevel
        let lowOverrideTarget = inputs.overrideTarget.map { $0 > 6 && $0 < b30.targetLevel } ?? false
        guard lowTempTarget || lowOverrideTarget else { return }
        guard !(inputs.temptargetSet && inputs.minBG >= b30.targetLevel) else { return }

        var amount: Double? = 0
        var minutesAgo = b30.duration + 1
        if let bolus = inputs.manualBolus {
            minutesAgo = Self.round((inputs.clock.millisecondsAsEncoded - bolus.date.millisecondsAsEncoded) / 60000, 1)
            amount = bolus.amount
        }
        guard let amount, amount >= b30.startBolus, minutesAgo <= b30.duration else { return }

        b30Rate = .propagatingMin(Self.round(inputs.currentBasal * b30.factor, 2), inputs.maxBasal)
        if status.delta <= b30.upperDelta, status.glucose < b30.upperLimit {
            microbolusAllowed = false
            messages.append("SMBs disabled (B30)")
        }
        decisions.append(.b30)
        messages.append("B30 active, min remaining: " + text(Self.round(b30.duration - minutesAgo, 1)))
        reasons.append("B30 Active")
    }

    // MARK: Ratio

    struct Parts {
        var ratio: Double
        var acce: Double
        var bg: Double
        var pp: Double
        var dura: Double
        var final: Double?
    }

    mutating func ratio() throws -> Parts {
        guard inputs.autosensRatio != nil else { throw AutoISFError.missingAutosens }
        let target = target
        let bgOff = target + 10 - status.glucose
        var modified = false

        let acce = accelerationRatio(target: target, modified: &modified)

        let bg = 1 + interpolatedBG(100 - bgOff)
        if bg < 1 {
            messages.append("BG-ISF < 1")
            let lift: Double
            if acce > 1 {
                lift = bg * acce
                decisions.append(.lowBGLifted)
                messages.append("BG-ISF adaptation lifted to " + text(Self.round(lift, 2)) + " as BG accelerates already")
            } else {
                lift = .propagatingMin(bg, acce)
                decisions.append(.lowBGMinimal)
                messages.append("liftISF: " + text(Self.round(lift, 2)) + "(minimal)")
            }
            let final = withinLimits(lift)
            addReasons(acce: acce, bg: bg, dura: 1, pp: 1)
            return Parts(ratio: Self.round(final, 2), acce: acce, bg: bg, pp: 1, dura: 1, final: final)
        } else if bg > 1 {
            modified = true
            decisions.append(.highBG)
        }

        var pp = 1.0
        if bgOff > 0 {
            decisions.append(.postMealLow)
            messages.append(
                "Post Prandial ISF adaptation bypassed: average glucose < " + bgText(target) + "+" + bgText(10)
            )
        } else if status.shortAvgDelta < 0 {
            decisions.append(.postMealNoRise)
            messages.append("Post Prandial ISF adaptation bypassed: no rise or too short lived")
        } else {
            pp = 1 + .propagatingMax(0, status.delta * settings.postMealISFweight)
            decisions.append(.postMealApplied)
            messages.append("Post Prandial ISF adaptation: " + text(Self.round(pp, 2)))
            if pp != 1 {
                modified = true
            }
        }

        var dura = 1.0
        let minutes = status.duraISFMinutes
        let average = status.duraISFAverage
        if minutes < 10 {
            decisions.append(.duraShort)
            messages.append("Dura ISF bypassed: BG is only " + text(minutes) + " min at level " + bgText(average))
        } else if average <= target * 1.05 {
            decisions.append(.duraBelowTarget)
            messages.append(
                "Dura ISF bypassed: avg. glucose " + bgText(average) + " below target " + bgText(target * 1.05)
            )
        } else {
            dura += minutes / 60 * (settings.autoISFhourlyChange / target) * (average - target)
            modified = true
            decisions.append(.duraApplied)
            messages.append(
                "Dura ISF adaptation: " + text(Self.round(dura, 2)) + " because ISF " + bgText(inputs.sens)
                    + " did not do it for " + text(Self.round(minutes, 1)) + " min"
            )
        }

        addReasons(acce: acce, bg: bg, dura: dura, pp: pp)

        guard modified else {
            decisions.append(.notModified)
            messages.append("Auto ISF does not modify")
            return Parts(ratio: 1, acce: acce, bg: bg, pp: pp, dura: dura, final: nil)
        }
        var lift = Double.propagatingMax(.propagatingMax(.propagatingMax(dura, bg), acce), pp)
        if acce < 1 {
            decisions.append(.weakened)
            messages.append(
                "Strongest autoISF factor " + text(Self.round(lift, 2)) + " weakened to "
                    + text(Self.round(lift * acce, 2)) + " as bg decelerates already"
            )
            lift *= acce
        }
        let final = withinLimits(lift)
        return Parts(ratio: Self.round(final, 2), acce: acce, bg: bg, pp: pp, dura: dura, final: final)
    }

    /// The acceleration's ratio: 1 when it is off or the fit's correlation is under 0.9.
    mutating func accelerationRatio(target: Double, modified: inout Bool) -> Double {
        guard settings.enableBGacceleration else {
            decisions.append(.accelerationOff)
            messages.append("Auto ISF BG acceleration adaption disabled")
            return 1
        }
        let acceleration = status.bgAcceleration
        let correlation = status.rSquared
        var weight = 1.0
        messages.append("bg_acce: " + text(Self.round(acceleration, 2)))
        if status.a2 != 0, correlation >= 0.9 {
            var minmaxDelta = -status.a1 / 2 / status.a2 * 5
            let minmaxValue = Self.round(status.a0 - minmaxDelta * minmaxDelta / 25 * status.a2, 1)
            minmaxDelta = Self.round(minmaxDelta, 1)
            if minmaxDelta > 0, acceleration < 0 {
                decisions.append(.fitPredictsMax)
                messages.append(
                    "Parabolic fit prediction of max " + bgText(minmaxValue) + " in " + text(abs(minmaxDelta)) + " min"
                )
            } else if minmaxDelta > 0, acceleration > 0 {
                decisions.append(.fitPredictsMin)
                messages.append(
                    "Parabolic fit prediction of min " + bgText(minmaxValue) + " in about " + text(abs(minmaxDelta)) + " min"
                )
                if minmaxDelta <= 30, minmaxValue < target {
                    weight = -settings.bgBrakeISFweight
                    decisions.append(.brake)
                    messages.append("Parabolic fit: BG below target soon, BG brake of " + text(-weight))
                }
            } else if minmaxDelta < 0, acceleration < 0 {
                decisions.append(.fitSawMax)
            } else if acceleration > 0, minmaxDelta < 0 {
                decisions.append(.fitSawMin)
            }
        }
        if correlation < 0.9 {
            decisions.append(.accelerationBypassed)
            messages.append("Acce_ISF bypassed: correlation " + text(Self.round(correlation, 2)) + " is too low")
            return 1
        }
        let fitShare = 10 * (correlation - 0.9)
        var cap = 1.0
        if weight == 1, status.glucose < target {
            if acceleration > 0 {
                if acceleration > 1 {
                    cap = 0.5
                }
                weight = settings.bgBrakeISFweight
            } else if acceleration < 0 {
                weight = settings.bgAccelISFweight
            }
        } else if weight == 1 {
            if acceleration < 0 {
                weight = settings.bgBrakeISFweight
            } else if acceleration > 0 {
                weight = settings.bgAccelISFweight
            }
        }
        var acce = 1 + acceleration * cap * weight * fitShare
        if acce < 0 {
            acce = 0.1
        }
        if acce != 1 {
            modified = true
            decisions.append(.accelerationApplied)
            messages.append("Parabolic fit, acce-ISF: " + text(Self.round(acce, 2)))
        }
        return acce
    }

    /// The glucose level's adaptation at `x` (glucose − target + 90), weighted: linear between the points,
    /// extended from the two end points outside them.
    func interpolatedBG(_ x: Double) -> Double {
        let polyX: [Double] = [50, 60, 80, 90, 100, 110, 150, 180, 200]
        let polyY: [Double] = [-0.5, -0.5, -0.3, -0.2, 0.0, 0.0, 0.5, 0.7, 0.7]
        let last = polyX.count - 1
        var value = 1.0
        if polyX[0] > x {
            value = Self.line(polyX[0], polyY[0], polyX[1], polyY[1], at: x)
        } else if polyX[last] < x {
            value = Self.line(polyX[last - 1], polyY[last - 1], polyX[last], polyY[last], at: x)
        } else {
            var lowValue = 1.0
            var lowX = polyX[0]
            for index in 0 ... last {
                if polyX[index] == x {
                    value = polyY[index]
                    break
                } else if polyX[index] > x {
                    value = Self.line(lowX, lowValue, polyX[index], polyY[index], at: x)
                    break
                }
                lowValue = polyY[index]
                lowX = polyX[index]
            }
        }
        return value * (x > 100 ? settings.higherISFrangeWeight : settings.lowerISFrangeWeight)
    }

    static func line(_ lowX: Double, _ lowValue: Double, _ topX: Double, _ topValue: Double, at x: Double) -> Double {
        lowValue + (topValue - lowValue) / (topX - lowX) * (x - lowX)
    }

    /// At least `autoisfMin`, else at most `autoisfMax`.
    mutating func withinLimits(_ lift: Double) -> Double {
        if lift < settings.autoisfMin {
            decisions.append(.limitedByMin)
            messages.append(
                "Weakest autoISF factor " + text(Self.round(lift, 2)) + " limited by autoISF_min " + text(settings.autoisfMin)
            )
            return settings.autoisfMin
        } else if lift > settings.autoisfMax {
            decisions.append(.limitedByMax)
            messages.append(
                "Strongest autoISF factor " + text(Self.round(lift, 2)) + " limited by autoISF_max " + text(settings.autoisfMax)
            )
            return settings.autoisfMax
        }
        return lift
    }

    mutating func addReasons(acce: Double, bg: Double, dura: Double, pp: Double) {
        reasons.append("acce: " + text(Self.round(acce, 2)))
        var roundedBG = Self.round(bg, 2)
        if roundedBG == 1, bg < 1 {
            roundedBG = Self.floor(bg, 3)
        }
        reasons.append("bg: " + text(roundedBG))
        reasons.append("dura: " + text(Self.round(dura, 2)))
        reasons.append("pp: " + text(Self.round(pp, 3)))
    }

    // MARK: SMB delivery ratio

    /// From the lower of the two ratios at the target to the higher at the target plus the range; the
    /// profile's fixed ratio for a range of 0.
    mutating func smbRatio(bg: Double) -> Double {
        let target = target
        var range = settings.smbDeliveryRatioBGrange
        if range < 10 {
            // autoisf.js: a range under 10 is read as mmol/L
            range /= 0.0555
        }
        let fixed = inputs.fixedSMBDeliveryRatio
        let lower = Double.propagatingMin(settings.smbDeliveryRatioMin, settings.smbDeliveryRatioMax)
        let higher = Double.propagatingMax(settings.smbDeliveryRatioMin, settings.smbDeliveryRatioMax)
        let higherBG = target + range
        var ratio = fixed
        if range > 0 {
            ratio = lower + (higher - lower) * (bg - target) / range
            ratio = .propagatingMax(lower, .propagatingMin(higher, ratio))
        }
        if range == 0 {
            return fixed
        }
        if bg <= target {
            decisions.append(.smbRatioMinimum)
            return lower
        }
        if bg >= higherBG {
            decisions.append(.smbRatioMaximum)
            return higher
        }
        decisions.append(.smbRatioInterpolated)
        return ratio
    }

    // MARK: IOB threshold

    /// SMBs off at or above the threshold's share of max IOB; under it, the SMB and UAM minutes limited to
    /// what keeps IOB under 130 % of that share.
    mutating func applyIOBThreshold() {
        let threshold = settings.iobThresholdPercent
        guard !(threshold >= 100), microbolusAllowed else { return }
        guard let iob = inputs.currentIOB else {
            decisions.append(.iobMissing)
            return
        }
        // autoisf.js: the preference's max IOB, not an override's
        let smbIOB = Self.round(inputs.maxIOB * threshold / 100, 1)
        if iob >= smbIOB {
            decisions.append(.smbsOffByThreshold)
            reasons.append("SMBs disabled (threshold)")
            microbolusAllowed = false
            return
        }
        let minutes = Self.round((1.3 * smbIOB - iob) / (inputs.currentBasal / 60), 0)
        if minutes < inputs.maxSMBBasalMinutes {
            decisions.append(.smbMinutesLimited)
            reasons.append("Max SMB: " + text(inputs.maxSMBBasalMinutes) + " \u{2192} " + text(minutes))
            maxSMBBasalMinutes = minutes
        }
        if minutes < inputs.maxUAMSMBBasalMinutes {
            decisions.append(.uamMinutesLimited)
            reasons.append("Max UAM: " + text(inputs.maxUAMSMBBasalMinutes) + " \u{2192} " + text(minutes))
            maxUAMSMBBasalMinutes = minutes
        }
    }
}
