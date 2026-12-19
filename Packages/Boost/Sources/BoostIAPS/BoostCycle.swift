import BoostCore
import Foundation
import OrefCore

/// Boost's answer for one cycle. Glucose in mg/dL.
public struct BoostDecision: Equatable, Sendable {
    /// SMB, U, after the override seam, the SMB interval and the max bolus.
    public var units: Double?
    /// Temp basal, U/h, and its minutes; nil leaves the running temp.
    public var rate: Double?
    public var duration: Int?
    /// V1's SMB tier.
    public var tier: String
    /// V1's SMB before the V6 seam.
    public var v1Units: Double?
    public var v6State: MealHypothesis
    public var v6Score: Double
    public var v6FinalDose: Double
    /// V6's dose replaced V1's SMB this cycle.
    public var v6Drove: Bool
    public var primerUnits: Double

    public var boostActive: Bool
    public var gateClosedBy: String?
    public var nightModeActive: Bool
    public var microBolusAllowed: Bool
    /// None of iAPS's enable-SMB preferences is on, so no SMB from either engine.
    public var smbPreferencesOff: Bool
    /// Minutes since the manual glucose entry that withholds SMBs for 15 minutes; nil when none does.
    public var calibrationBlockMinutes: Int?
    /// Auto ISF ran this cycle, so this decision was not what Boost would face.
    public var autoISFActive: Bool
    public var stateReset: Bool

    public var effectiveISF: Double
    public var autosensRatio: Double
    /// CGM glucose and its 5-minute delta, mg/dL
    public var glucose: Double
    public var delta: Double
    public var eventualBG: Double?
    public var insulinReq: Double?
    public var mlHypoRisk: Double?
    public var mlMealLikely: Double?
    public var recentSmbVolume60Min: Double
    public var cumulativeCapReached: Bool
    /// What the step-driven rules applied: steps, sleep, lie-in, activity, recovery, the load shadow.
    public var environmentTags: [String]
    /// Adapter limits that changed the dose: "recovery target", "smb interval", "max bolus", "max IOB", "max safe basal".
    public var limits: [String]
    public var reason: String

    /// V1's whole answer: predictions, glucose, IOB, COB, carbs required.
    public var v1: V1Result
    /// The target iAPS sets this cycle (profile, override, temp target), mg/dL. V1 doses to its own
    /// adjustment of it (`v1.targetBG`).
    public var targetBG: Double
    /// The carb ratio after the override and dynamic CR.
    public var carbRatio: Double
    /// The ratio the profile ISF is divided by for `effectiveISF`; nil without autosens.
    public var sensitivityRatio: Double?
    public var sensitivitySource: BoostSensitivitySource?
    /// The profile ISF after the override, before the ratio and the activity profile %, mg/dL.
    public var profileISF: Double
    /// The activity profile %: divides the ISF and multiplies the basal; 100 without one, and under an override
    /// percentage, whose percentage then does so when Boost applies it (`BoostSettings.applyOverridePercent`).
    public var profilePercent: Double
    /// The activity state behind it ("inactive", "active"); nil at 100.
    public var profileCause: String?
    /// The current basal after the override, then after Boost's profile percentage, U/h.
    public var profileBasal: Double
    public var dosingBasal: Double
    public var maxSafeBasal: Double
    /// The models' vectors and scores as scored this cycle, for the model log.
    public var model = BoostModelReadout.none
    /// What the confirm tranche did; nil when it did nothing.
    public var tranche: BoostTrancheOutcome?
    /// The floors that raised the meal engine's dose: "brake floor +0.3 U".
    public var floorsApplied: [String] = []
    /// The pre-meal target in use, mg/dL; nil without one.
    public var preMealTarget: Double?
    /// The pre-meal target's state when a learned meal time is near: "72 (meal ~12:40 in 55 min)", "suppressed: …".
    public var preMealNote: String?
    /// The 14-day low gate when a setting reads it: "open (…)", "closed: …"; nil when none does.
    public var lowExposureGate: String?
    /// V1 set its zero temp for a low (`BoostV1Engine.lowSuspendTag`), so the meal engine's dose was not used.
    public var v1LowSuspend = false
    /// The activity classifier read exercise (`BoostEnvironmentResult.v6ExerciseActive`).
    public var exerciseActive = false
    /// A low in the last 45 minutes (`BoostV1Engine.postRescueLowThresholdMgdl`).
    public var postRescueWindow = false
    /// Inside night mode's period (the window, a sleep-driven night or a lie-in), before its glucose, COB and low
    /// temp target conditions; nil with night mode off.
    public var nightModePeriod: Bool?
    /// Boost's own recovery temp target ran this cycle (`BoostRecoveryTarget`).
    public var recoveryTarget = false
    /// The recovery temp target Boost asks the app to set; the app sets it on the loop's own cycle, when Boost doses.
    public var recoveryTargetRequest: BoostRecoveryTarget.Request?
    /// The start of Boost's own recovery temp target to cancel, as for `recoveryTargetRequest`.
    public var recoveryTargetCancel: Date?

    /// One log line.
    public static let smbPreferencesOffTag = "SMB not allowed (SMB preferences off)"

    public var summary: String {
        var parts = [
            "SMB \(Self.text(units)) U",
            "temp \(Self.text(rate)) U/h × \(duration.map(String.init) ?? "-") min",
            "tier \(tier)",
            "V6 \(v6State.rawValue)" + (v6Drove ? " drove" : ""),
            "V1 \(Self.text(v1Units)) U",
            "V6 dose \(Self.text(v6FinalDose)) U",
            "ISF \(Self.text(effectiveISF))",
            "gate \(boostActive ? "open" : "closed: \(gateClosedBy ?? "-")")"
        ]
        if nightModeActive { parts.append("night mode") }
        if !microBolusAllowed {
            if smbPreferencesOff {
                parts.append(Self.smbPreferencesOffTag)
            } else if let minutes = calibrationBlockMinutes {
                parts.append(Self.calibrationBlockTag(minutes))
            } else {
                parts.append("SMB not allowed")
            }
        }
        if cumulativeCapReached { parts.append("60-min cap reached") }
        if !environmentTags.isEmpty { parts.append(environmentTags.joined(separator: ", ")) }
        if stateReset { parts.append("V6 reset") }
        if let text = tranche?.shortText { parts.append("tranche \(text)") }
        if !floorsApplied.isEmpty { parts.append(floorsApplied.joined(separator: ", ")) }
        if let preMealNote { parts.append("pre-meal \(preMealNote)") }
        if let lowExposureGate { parts.append("low gate \(lowExposureGate)") }
        if !limits.isEmpty { parts.append("limited by \(limits.joined(separator: ", "))") }
        if autoISFActive { parts.append("AUTO ISF ACTIVE") }
        return parts.joined(separator: " | ")
    }

    /// The calibration block's line.
    public static func calibrationBlockTag(_ minutes: Int) -> String {
        "SMB not allowed (manual glucose \(minutes) min ago, no SMB for 15 min)"
    }

    static func text(_ value: Double?) -> String {
        guard let value else { return "-" }
        return String(format: "%.2f", value)
    }
}

public enum BoostCycle {
    /// Primer temp basal length, minutes.
    static let primerTempMinutes = 30
    /// The SMB interval's tolerance: an SMB may go this early.
    static let smbIntervalToleranceMs = 6000.0

    /// One Boost cycle: V1, the ML models, V6, the V6 seam, the SMB interval and the max bolus. Pure over
    /// its arguments. Throws, with no decision, on inputs it cannot dose from.
    public static func run(
        _ inputs: BoostCycleInputs,
        settings: BoostSettings,
        state: BoostCycleState
    ) throws -> (decision: BoostDecision, state: BoostCycleState) {
        var a = try BoostInputAssembly.assemble(inputs, settings: settings, environment: state.environment)
        let inPostRescueWindow = a.recentLowBG45Min < BoostV1Engine.postRescueLowThresholdMgdl

        // The pre-meal target, before either engine reads the targets
        let variables = inputs.profile.dynamicVariables
        let overrideTarget = variables.overrideTarget.boostDouble
        let preMeal = BoostPreMeal.evaluate(
            settings: settings,
            history: state.mealTimes,
            BoostPreMeal.Context(
                nowMinuteOfDay: a.minuteOfDay,
                localOffsetMs: Double(inputs.timeZone.secondsFromGMT(for: inputs.clock)) * 1000,
                inNightWindow: a.inNightWindow,
                sleepState: a.environment.sleepState,
                exercising: a.environment.v6ExerciseActive,
                inRecovery: a.environment.inPostExerciseWindow,
                tempTargetActive: a.temptargetSet,
                overrideTargetActive: variables.useOverride && overrideTarget != 0 && overrideTarget != 6,
                postRescueWindow: inPostRescueWindow,
                currentTargetMgdl: a.targetBG
            )
        )
        if let target = preMeal.target {
            a.minBG = min(a.minBG, target)
            a.maxBG = min(a.maxBG, target)
            a.targetBG = target
        }
        let gate = BoostLowExposureGate.effect(inputs.lowExposureGate, settings: settings, now: inputs.clock)

        let hypoModel = BoostModelCache.shared.model(.hypoRisk)
        let scoring = BoostMLScoring(
            hypoModel: hypoModel,
            mealModel: BoostModelCache.shared.model(.mealLikelihood),
            hour: a.hour,
            ring: state.mlRing
        )

        let v1Input = V1Inputs(
            glucoseStatus: a.glucoseStatus,
            currentTemp: a.currentTemp,
            iobArray: a.iobTicks,
            profile: v1Profile(a, settings: settings),
            autosensRatio: a.autosensRatio,
            meal: a.meal,
            microBolusAllowed: a.microBolusAllowed,
            currentTime: a.nowMs,
            flatBGsDetected: false,
            ml: scoring.models,
            recentSmbVolume60Min: a.recentSmbVolume60Min,
            cumulativeSmbCap60Min: settings.cumulativeSmbCap60Min,
            recentLowBG45Min: a.recentLowBG45Min,
            timeSinceLastSmbMin: a.timeSinceLastSmbMin,
            calendar: a.calendar
        )
        let rT: V1Result
        do {
            rT = try BoostV1Engine.determineBasal(v1Input)
        } catch {
            throw BoostCycleError.engine(String(describing: error))
        }
        try requireFiniteOutput(rT)

        var newState = state
        newState.environment = a.environment.state
        let overrideRunning = variables.useOverride
        let recoveryRequest = BoostRecoveryTarget.request(
            settings: settings, nowMs: a.nowMs, previous: state.environment, next: newState.environment.recovery,
            tempTargetRunning: a.temptargetSet || inputs.activeTempTarget != nil, overrideRunning: overrideRunning
        )
        if let recoveryRequest {
            newState.environment.recoveryTtStartMs = recoveryRequest.start.timeIntervalSince1970 * 1000
        }
        let recoveryCancel = BoostRecoveryTarget.cancellation(
            inputs.activeTempTarget, state: state.environment, overrideRunning: overrideRunning
        )
        if settings.useSteps { newState.environment.lastMlMealLikely = rT.mlMealLikely }
        if let ring = scoring.ring { newState.mlRing = ring }
        if let vector = scoring.hypoVector { newState.lastHypoVector = vector }

        // V6
        let overrideKey = inputs.overrideKey ?? ""
        let profileSwitched = state.lastOverrideKey.map { $0 != overrideKey } ?? false
        newState.lastOverrideKey = overrideKey
        let projectionVector = newState.lastHypoVector
        let v5 = BoostV5Engine.decide(
            v5Inputs(a, rT: rT, settings: settings, gate: gate, profileSwitched: profileSwitched) { projected in
                BoostMLScoring.riskAtProjectedIob(projected, vector: projectionVector, model: hypoModel)
                    ?? rT.mlHypoRisk ?? 0
            },
            persisted: state.v6
        )
        newState.v6 = v5.newPersistedState

        // The seam
        var units = rT.units
        var rate = rT.rate
        var duration = rT.duration
        var reason = BoostReasonText(BoostReasonText.readableEngineReason(rT.reason))
        if !a.environment.tags.isEmpty { reason += "Activity: \(a.environment.tags.joined(separator: ", ")); " }
        if let percent = a.appliedOverridePercent { reason += "Override \(fmt(percent))% applied in Boost; " }
        if a.smbPreferencesOff { reason += "\(BoostDecision.smbPreferencesOffTag); " }
        if let minutes = a.calibrationBlockMinutes { reason += "\(BoostDecision.calibrationBlockTag(minutes)); " }
        var v6Drove = false
        let capReached = settings.cumulativeSmbCap60Min > 0 && a.recentSmbVolume60Min >= settings.cumulativeSmbCap60Min
        let v1LowSuspend = rT.reason.contains(BoostV1Engine.lowSuspendTag)
        var tranche: BoostTrancheOutcome?
        var trancheRan = false
        var floorsApplied: [String] = []
        // V1 stopped before deciding (CGM calibrating or noisy, glucose too old): no eventual BG
        let v1Stopped = rT.eventualBG == nil
        let asleep = a.environment.v6Asleep
        if a.microBolusAllowed, !capReached, !v1LowSuspend, !v1Stopped, !asleep, a.boostActive {
            let v1WouldDose = units ?? 0
            let inMealState = v5.mealHypothesis == .confirmed || v5.mealHypothesis == .committed
                || v5.velocityBudgetExempt || (v5.primerBolusU > 0 && !v5.primerUseTempBasal)
            let caps = SafetyGates.applyV6OverrideCaps(
                inMealState: inMealState,
                inPostRescueWindow: inPostRescueWindow,
                v5FinalDose: v5.finalDose,
                orefWouldDose: v1WouldDose
            )
            // To the pump's increment here, so the reason quotes the SMB the pump is given (the final floor below
            // then changes nothing; a limit that does notes its own change)
            let cappedDose = floorToIncrement(caps.dose, a.bolusIncrement)
            units = cappedDose
            v6Drove = true
            if settings.v6ConfirmTranche {
                trancheRan = true
                let outcome = BoostTrancheSeam.apply(
                    &newState.tranche,
                    mealState: v5.mealHypothesis,
                    hardGateFired: v5.phase3.reductions.hardGateFired != nil,
                    postRescueWindow: inPostRescueWindow,
                    nowMs: a.nowMs,
                    bg: a.glucoseStatus.glucose,
                    before: cappedDose,
                    fraction: settings.v6TrancheFraction,
                    threshold: settings.v6TrancheThreshold,
                    maxIobU: a.boostMaxIOB,
                    iobU: a.iobTicks.first?.iob ?? 0,
                    confirmedCapU: settings.v6ConfirmedCapU,
                    increment: a.bolusIncrement
                )
                units = outcome.after
                reason += outcome.reasonText
                tranche = outcome
            }
            let capNote: String
            switch caps.cap {
            case .none: capNote = ""
            case .postRescue:
                capNote =
                    ", post-rescue capped from \(fmt(v5.finalDose))U to V1's \(fmt(v1WouldDose))U (45-min low \(fmt(a.recentLowBG45Min)))"
            case .nonMeal: capNote = ", non-meal-capped from \(fmt(v5.finalDose))U"
            }
            reason +=
                "V6-ACTIVE drove SMB \(fmt(units ?? 0))U (base would=\(fmt(v1WouldDose))U, state=\(v5.mealHypothesis.rawValue)\(capNote)); "
            let floors = floorNotes(v5, gate: gate)
            reason += floors.reason
            floorsApplied = floors.applied

            if v5.primerBolusU > 0 {
                if v5.primerUseTempBasal {
                    let currentBasal = a.settings.currentBasal
                    let primerRate = currentBasal + v5.primerBolusU * (60.0 / Double(primerTempMinutes))
                    let baseRate = try PrimerTempBasal.effectiveBaseTempRate(
                        rate.map { try decimal($0, "rate") },
                        runningRate: decimal(a.currentTemp.rate, "currentTemp"),
                        runningDurationMin: a.currentTemp.duration
                    )
                    let running = rate == nil ? ",running" : ""
                    switch try PrimerTempBasal.action(
                        effectiveBaseRate: baseRate,
                        currentBasal: decimal(currentBasal, "currentBasal"),
                        primerRate: decimal(primerRate, "primer rate")
                    ) {
                    case .skipProtective:
                        reason +=
                            "primer=tbr-skipped(base-temp \(fmt(baseRate?.boostDouble ?? 0))<basal \(fmt(currentBasal))\(running)); "
                    case .subsumed:
                        reason +=
                            "primer=tbr-subsumed(base \(fmt(baseRate?.boostDouble ?? 0))≥primer \(fmt(primerRate))U/h\(running)); "
                    case .apply:
                        rate = primerRate
                        duration = max(duration ?? 0, primerTempMinutes)
                        reason += "primer=tbr,\(fmt(v5.primerBolusU))U→\(fmt(primerRate))U/h×\(duration ?? 0)m; "
                    }
                } else {
                    reason += "primer=bolus,\(fmt(v5.primerBolusU))U; "
                }
            }
            if !v5.primerScaleDebug.isEmpty {
                reason += "primerScale=\(v5.primerScaleDebug)\(v5.primerBolusU <= 0 ? ",ROUNDED_TO_ZERO" : ""); "
            }
        } else if v1Stopped {
            units = nil
            reason += "V6 skipped (V1 stopped); "
        } else if capReached {
            units = 0
            reason +=
                "V6 suppressed (cumulative SMB cap \(fmt(a.recentSmbVolume60Min))U/\(fmt(settings.cumulativeSmbCap60Min))U reached); "
        } else if v1LowSuspend {
            // Named before sleep and the gate: a low suspend zeroes the temp, which neither does. V6 still ran (its meal
            // state moves on); its dose is not used.
            reason +=
                "V6 override skipped (V1 low suspend, state=\(v5.mealHypothesis.rawValue)) — base SMB \(fmt(units ?? 0))U; "
        } else if asleep {
            reason += "V6 suppressed (SLEEPING) — base SMB \(fmt(units ?? 0))U; "
        } else if !a.boostActive {
            let cause = a.gateClosedBy.map { ": \($0)" } ?? ""
            reason += "V6 override skipped (Boost inactive\(cause)) — base SMB \(fmt(units ?? 0))U; "
        } else if !a.microBolusAllowed, !a.smbPreferencesOff {
            // SMBs off by an override (or night mode): V6 ran with its SMB pre-check off, so its meal state moves on and
            // its dose and primer are 0. The preferences-off tag above already covers that cause.
            reason += "V6 override skipped (SMBs off, state=\(v5.mealHypothesis.rawValue)) — base SMB \(fmt(units ?? 0))U; "
        }
        // A hold lives only through cycles on which the meal engine drove the SMB with the tranche on
        if !trancheRan, let dropped = BoostTrancheSeam.dropIfSkipped(&newState.tranche) {
            reason += dropped.reasonText
            tranche = dropped
        }
        // Boost's own recovery target: every SMB to the Standard dose cap times the recovery scale, and the part of a
        // temp basal above the current basal V1 was given to the scale (AAPS recoveryTtSmbCap, recoveryTtRateCap)
        var limits: [String] = []
        if a.recoveryTt {
            let held = recoveryTargetCaps(
                units: units, rate: rate, currentBasal: a.settings.currentBasal, boostBolus: settings.boostBolus,
                scale: a.environment.state.recovery.activeRecoveryScale, increment: a.bolusIncrement
            )
            units = held.units
            rate = held.rate
            if held.limited { limits.append("recovery target") }
            reason += held.reason
        }
        if let recoveryRequest {
            reason +=
                "Boost recovery target \(fmt(recoveryRequest.targetMgdl.boostDouble)) for \(recoveryRequest.durationMin) min; "
        }
        if recoveryCancel != nil { reason += "Boost recovery target cancelled: an override is in use; " }
        if let text = preMeal.reason { reason += text }
        // Only while it holds a feature off; the decision and its record keep the status every cycle
        if let status = gate.status, !gate.open { reason += "lowGate=\(status); " }
        // The meal-time learner: a session that starts outside the night window with the detector awake
        newState.mealTimes = preMeal.history
        if v5.mealSessionStarted,
           MealTimeLearner.sessionRecordable(inNightWindow: a.inNightWindow, sleepState: a.environment.sleepState)
        {
            newState.mealTimes = MealTimeLearner.record(preMeal.history, tsMs: a.nowMs)
        }

        // The SMB interval, against the newest bolus of any kind
        if let smb = units, smb > 0, a.lastBolusTimeMs > 0 {
            let intervalMs = a.settings.smbInterval * 60000
            if a.lastBolusTimeMs + intervalMs - smbIntervalToleranceMs > a.nowMs {
                units = 0
                limits.append("smb interval")
                reason += "SMB interval: \(fmt(smb))U withheld; "
            }
        }
        // The pump's max bolus
        let maxBolus = inputs.pumpSettings.maxBolus.boostDouble
        if let smb = units, smb > maxBolus {
            units = floorToIncrement(maxBolus, a.bolusIncrement)
            limits.append("max bolus")
            reason += "max bolus: \(fmt(smb))U to \(fmt(units ?? 0))U; "
        }
        // Max IOB, as oref0 holds an SMB within it
        let iob = a.iobTicks.first?.iob ?? 0
        let iobRoom = max(0, a.maxIOB - iob)
        if let smb = units, smb > iobRoom {
            units = floorToIncrement(iobRoom, a.bolusIncrement)
            limits.append("max IOB")
            reason += "max IOB \(fmt(a.maxIOB)): \(fmt(smb))U to \(fmt(units ?? 0))U; "
        }
        if let smb = units {
            units = floorToIncrement(smb, a.bolusIncrement)
        }
        // For the record only: what the limits left of the tranche's part now or its release
        tranche?.finalUnits = units
        // The temp basal within oref0's max safe basal (V1 holds its own rates to it; the primer is added here)
        let maxSafeBasal = maxSafeBasal(a.settings)
        if let requested = rate, requested > maxSafeBasal {
            rate = maxSafeBasal
            limits.append("max safe basal")
            reason += "temp \(fmt(requested))U/h to maxSafeBasal: \(fmt(maxSafeBasal)); "
        }

        try requireFinite(("units", units), ("rate", rate))

        let decision = BoostDecision(
            units: units,
            rate: rate,
            duration: duration,
            tier: rT.boostTier,
            v1Units: rT.units,
            v6State: v5.mealHypothesis,
            v6Score: v5.score,
            v6FinalDose: v5.finalDose,
            v6Drove: v6Drove,
            primerUnits: v5.primerBolusU,
            boostActive: a.boostActive,
            gateClosedBy: a.gateClosedBy,
            nightModeActive: a.nightMode.active,
            microBolusAllowed: a.microBolusAllowed,
            smbPreferencesOff: a.smbPreferencesOff,
            calibrationBlockMinutes: a.calibrationBlockMinutes,
            autoISFActive: inputs.autoISFActive,
            stateReset: v5.stateReset,
            effectiveISF: a.effectiveSens,
            autosensRatio: a.autosensRatio,
            glucose: a.glucoseStatus.glucose,
            delta: a.glucoseStatus.delta,
            eventualBG: rT.eventualBG,
            insulinReq: rT.insulinReq,
            mlHypoRisk: rT.mlHypoRisk,
            mlMealLikely: rT.mlMealLikely,
            recentSmbVolume60Min: a.recentSmbVolume60Min,
            cumulativeCapReached: capReached,
            environmentTags: a.environment.tags,
            limits: limits,
            reason: reason.text,
            v1: rT,
            targetBG: (a.settings.minBG + a.settings.maxBG) / 2,
            carbRatio: a.settings.carbRatio,
            sensitivityRatio: a.sensitivityRatio,
            sensitivitySource: a.sensitivitySource,
            profileISF: a.profileISF,
            profilePercent: a.environment.profilePercent,
            profileCause: a.environment.profileCause,
            profileBasal: a.profileBasal,
            dosingBasal: a.settings.currentBasal,
            maxSafeBasal: maxSafeBasal,
            model: scoring.readout(rT: rT, v5: v5),
            tranche: tranche.flatMap { $0.action == .none ? nil : $0 },
            floorsApplied: floorsApplied,
            preMealTarget: preMeal.target,
            preMealNote: preMeal.recordText,
            lowExposureGate: gate.status,
            v1LowSuspend: v1LowSuspend,
            exerciseActive: a.environment.v6ExerciseActive,
            postRescueWindow: inPostRescueWindow,
            nightModePeriod: nightModePeriod(a.nightMode),
            recoveryTarget: a.recoveryTt,
            recoveryTargetRequest: recoveryRequest,
            recoveryTargetCancel: recoveryCancel
        )
        return (decision, newState)
    }

    /// Under Boost's own recovery target: the SMB to the Standard dose cap times the recovery scale, floored to the
    /// increment, and the part of a temp basal above the current basal times the scale. `limited` names the cap when it
    /// cut the SMB, or the temp on a cycle without an SMB (AAPS limit("recovery_tt")).
    static func recoveryTargetCaps(
        units: Double?, rate: Double?, currentBasal: Double, boostBolus: Double, scale: Double, increment: Double
    ) -> (units: Double?, rate: Double?, limited: Bool, reason: String) {
        var units = units
        var rate = rate
        var limited = false
        var reason = "Boost recovery target ×\(fmt(scale)); "
        let capU = RecoveryTarget.smbCapU(boostBolusU: boostBolus, recoveryScale: scale, bolusIncrement: increment)
        if let smb = units, smb > capU {
            units = capU
            limited = true
            reason += "recovery target: SMB \(fmt(smb))U to \(fmt(capU))U; "
        }
        if let requested = rate {
            let scaled = RecoveryTarget.rate(requested, currentBasal: currentBasal, recoveryScale: scale)
            if abs(scaled - requested) > 1E-9 {
                rate = scaled
                if (units ?? 0) <= 0 { limited = true }
                reason += "recovery target: temp \(fmt(requested))U/h to \(fmt(scaled))U/h; "
            }
        }
        return (units, rate, limited, reason)
    }

    /// From `NightMode.evaluate`'s deciding gate: past the period gate unless disabled or outside it.
    static func nightModePeriod(_ result: NightModeResult) -> Bool? {
        switch result.reason {
        case "disabled": return nil
        case "outside-window": return false
        default: return true
        }
    }

    /// No decision from a value V1 doses from that is not finite: a NaN passes every comparison V1 and the limits
    /// make, so it would dose as if no limit applied.
    static func requireFiniteOutput(_ rT: V1Result) throws {
        try requireFinite(
            ("V1 rate", rT.rate), ("V1 units", rT.units), ("V1 insulinReq", rT.insulinReq),
            ("V1 eventualBG", rT.eventualBG), ("V1 minPredBG", rT.minPredBG), ("V1 minGuardBG", rT.minGuardBG)
        )
    }

    /// Throws `nonFinite` naming each value present and not finite, with the value.
    static func requireFinite(_ values: (String, Double?)...) throws {
        let invalid = values.compactMap { name, value in
            value.flatMap { $0.isFinite ? nil : "\(name) \($0)" }
        }
        guard invalid.isEmpty else { throw BoostCycleError.nonFinite(invalid.joined(separator: ", ")) }
    }

    /// `Decimal(Double)` traps on an infinity: a non-finite value throws instead.
    static func decimal(_ value: Double, _ name: String) throws -> Decimal {
        guard value.isFinite else { throw BoostCycleError.nonFinite("\(name) \(value)") }
        return Decimal(value)
    }

    /// Down to a whole number of increments, never below 0.
    static func floorToIncrement(_ value: Double, _ increment: Double) -> Double {
        max(0, (value / increment + 1E-9).rounded(.down) * increment)
    }

    /// oref0's highest temp basal: the least of max basal and the daily maximum's and the current basal's
    /// multiples (3 and 4 when not set).
    static func maxSafeBasal(_ s: Oref0.DetermineBasalProfile) -> Double {
        let daily = s.maxDailySafetyMultiplier.isNaN ? 3 : s.maxDailySafetyMultiplier
        let current = s.currentBasalSafetyMultiplier.isNaN ? 4 : s.currentBasalSafetyMultiplier
        return min(min(s.maxBasal, daily * s.maxDailyBasal), current * s.currentBasal)
    }

    static func v1Profile(_ a: BoostAssembly, settings: BoostSettings) -> V1Profile {
        let s = a.settings
        let bg = a.glucoseStatus.glucose
        let bgCap = 210.0
        return V1Profile(
            maxIob: a.maxIOB,
            maxDailyBasal: s.maxDailyBasal,
            maxBasal: s.maxBasal,
            minBg: a.minBG,
            maxBg: a.maxBG,
            carbRatio: s.carbRatio,
            sens: s.sens,
            maxDailySafetyMultiplier: s.maxDailySafetyMultiplier,
            currentBasalSafetyMultiplier: s.currentBasalSafetyMultiplier,
            sensitivityRaisesTarget: true,
            resistanceLowersTarget: true,
            advTargetAdjustments: true,
            halfBasalExerciseTarget: Int((s.halfBasalExerciseTarget > 0 ? s.halfBasalExerciseTarget : 160).rounded()),
            skipNeutralTemps: s.skipNeutralTemps,
            remainingCarbsCap: Int(s.remainingCarbsCap.rounded()),
            enableUAM: s.enableUAM,
            smbInterval: Int(s.smbInterval.rounded()),
            enableSMBWithCOB: s.enableSMBWithCOB,
            enableSMBWithTemptarget: s.enableSMBWithTemptarget,
            // Boost's own recovery target allows SMBs while the gate is open (AAPS smbAllowedWithHighTt)
            allowSMBWithHighTemptarget: s.allowSMBWithHighTemptarget || (a.boostActive && a.recoveryTt),
            enableSMBAlways: s.enableSMBAlways,
            enableSMBAfterCarbs: s.enableSMBAfterCarbs,
            maxSMBBasalMinutes: Int(s.maxSMBBasalMinutes.rounded()),
            maxUAMSMBBasalMinutes: Int(s.maxUAMSMBBasalMinutes.rounded()),
            bolusIncrement: a.bolusIncrement,
            carbsReqThreshold: Int(s.carbsReqThreshold.rounded()),
            currentBasal: s.currentBasal,
            temptargetSet: a.temptargetSet,
            autosensMax: s.autosensMax,
            lgsThreshold: a.lgsThreshold,
            variableSens: a.effectiveSens,
            insulinDivisor: a.insulinDivisor,
            tdd: 0,
            dynISFBgCap: bgCap,
            dynISFBgCapped: bg > bgCap ? bgCap + (bg - bgCap) / 3 : bg,
            sensNormalTarget: a.effectiveSens,
            normalTarget: settings.normalTargetMgdl,
            dynISFvelocity: 0,
            insulinPeak: a.insulinPeak,
            boostActive: a.boostActive,
            profileSwitch: Int(a.profileSwitch.rounded()),
            boostBolus: settings.boostBolus * a.environment.recoveryScale,
            boostMaxIOB: a.boostMaxIOB,
            boostInsulinReq: settings.boostInsulinReqPct,
            boostScale: settings.boostScale * a.environment.recoveryScale,
            boostPercentScale: settings.boostPercentScale,
            enableBoostPercentScale: settings.enableBoostPercentScale,
            enableCircadianISF: false,
            recentLowBG: a.recentLowBG60Min,
            dynIsfMode: true
        )
    }

    static func v5Inputs(
        _ a: BoostAssembly,
        rT: V1Result,
        settings: BoostSettings,
        gate: BoostLowExposureGate.Effect = .closed,
        profileSwitched: Bool,
        riskAtProjectedIob: @escaping (Double) -> Double
    ) -> V5Inputs {
        let gs = a.glucoseStatus
        let predictions = [rT.predIOB, rT.predUAM, rT.predZT, rT.predCOB].compactMap { $0 }
        let shortHorizonMin = predictions.compactMap { $0.prefix(6).min() }.min().map(Double.init)
        return V5Inputs(
            delta: gs.delta,
            shortAvgDelta: gs.shortAvgDelta,
            deltaAccl: 100 * (gs.delta - gs.shortAvgDelta) / max(abs(gs.shortAvgDelta), 2),
            bg: gs.glucose,
            eventualBg: rT.eventualBG ?? gs.glucose,
            targetBg: a.targetBG,
            maxDelta: max(abs(gs.delta), gs.shortAvgDelta, gs.longAvgDelta),
            minGuardBg: shortHorizonMin ?? rT.minGuardBG ?? gs.glucose,
            minGuardThreshold: Double(a.lgsThreshold),
            deltaHistory: [gs.longAvgDelta, gs.shortAvgDelta, gs.delta],
            iob: a.iobTicks.first?.iob ?? 0,
            maxIob: min(a.boostMaxIOB, a.maxIOB),
            baseInsulinReq: max(0, rT.insulinReq ?? 0),
            roundSmbTo: a.bolusIncrement,
            enableSmbPreChecks: a.microBolusAllowed,
            mlHypoRisk: rT.mlHypoRisk,
            mlMealLikely: rT.mlMealLikely,
            riskAtProjectedIob: riskAtProjectedIob,
            recentLowBg: a.recentLowBG60Min,
            cumulativeRise30min: max(0, gs.shortAvgDelta * 6),
            hour: a.hour,
            exerciseActive: a.environment.v6ExerciseActive,
            inPostExerciseWindow: a.environment.inPostExerciseWindow,
            asleep: a.environment.v6Asleep,
            fastCarbConfirmEnabled: settings.v6FastCarbConfirm,
            aggressiveEarlyConfirmEnabled: gate.aggressiveEarlyConfirm,
            sensorQualityOk: true,
            postRescueWindow: a.recentLowBG45Min < BoostV1Engine.postRescueLowThresholdMgdl,
            v1WouldDoseU: rT.units,
            composedFloorActive: gate.composedFloor,
            velocityBudgetActive: gate.velocityBudgetFloor,
            primerCapU: settings.v6PrimerCapU,
            primerUseTempBasal: settings.primerAsTempBasal,
            nowMs: a.nowMs,
            profileSwitched: profileSwitched,
            pumpDisconnected: a.pumpSuspended,
            loopSuspended: false,
            timeJumpMinutes: 0,
            aggressionUserKnob: settings.v6Aggression,
            hypoCautionUserKnob: settings.v6HypoCaution,
            sensitivityUserKnob: settings.v6Sensitivity,
            confirmedCapU: settings.v6ConfirmedCapU,
            committedCapU: settings.v6CommittedCapU,
            mealAnnounced: a.mealAnnounced
        )
    }

    /// The floors' uplift, only where the engine ran them live: the setting on and the low gate open. AAPS keys
    /// these lines on the setting alone, so with the gate closed it reports a shadow uplift as applied.
    static func floorNotes(_ v5: V5Decision, gate: BoostLowExposureGate.Effect) -> (reason: String, applied: [String]) {
        var reason = ""
        var applied: [String] = []
        if gate.composedFloor, let uplift = v5.floorWouldAdd, uplift > 0 {
            reason += "brake-floor applied: \(fmt(v5.finalDose - uplift))→\(fmt(v5.finalDose)) U; "
            applied.append("brake floor +\(fmt(uplift)) U")
        }
        if gate.velocityBudgetFloor, let uplift = v5.velocityBudgetWouldAdd, uplift > 0 {
            reason += "velocity-budget floor applied: \(fmt(v5.finalDose - uplift))→\(fmt(v5.finalDose)) U (base insulinReq≈0); "
            applied.append("velocity floor +\(fmt(uplift)) U")
        }
        return (reason, applied)
    }

    static func fmt(_ value: Double) -> String {
        String(format: "%.3f", value).replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
    }
}

/// The loop reason as the cycle builds it: V1's text (its readable form), then the adapter's parts, each ending in "; ". A part starts
/// cleanly whatever the text before it ends with (V1's may end mid-sentence: "…: no temp required").
struct BoostReasonText {
    private(set) var text: String

    init(_ text: String) {
        self.text = text
    }

    static func += (reason: inout BoostReasonText, part: String) {
        guard !part.isEmpty else { return }
        reason.text += separator(after: reason.text) + part
    }

    /// Nothing after a space ("; ", ". ") or at the start, a space after "." or ";", else "; ".
    static func separator(after text: String) -> String {
        guard let last = text.last, !last.isWhitespace else { return "" }
        return last == "." || last == ";" ? " " : "; "
    }

    /// V1's reason as the user reads it. Text only: the low-suspend check reads V1's own text, never this.
    /// 1. The low-suspend tag ends the sentence it is glued to: "…< 70lowSuspend=1; " → "…< 70. ".
    /// 2. A tier's "; SMB equals x" and the percent tier's ". SMB is x" go: the figure is an intermediate
    ///    (or another quantity: the UAM and acceleration tiers quote the boost amount) that later steps change,
    ///    and may be negative where no SMB follows. The SMB V1 asks for is its "Microbolusing xU.".
    /// 3. A negative rate V1 asks for reads 0, the rate it sets for it: "setting -0.4U/hr" → "setting 0U/hr".
    /// 4. Glued statements are separated: "again.Additional" → "again. Additional", "noise is highIf" →
    ///    "noise is high. If".
    /// 5. Separators: a run of ";", "." and spaces holding a ";" becomes "; ", one holding only dots ". ";
    ///    a ";" is followed by a space; repeated spaces become one.
    /// 6. A part (between "; ") that repeats the one before it goes.
    static func readableEngineReason(_ engineText: String) -> String {
        var text = engineText.replacingOccurrences(of: BoostV1Engine.lowSuspendTag, with: ". ")
        for (pattern, template) in readableRules {
            text = text.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        var parts: [String] = []
        for part in text.components(separatedBy: "; ") {
            if let last = parts.last, !part.isEmpty, part == last { continue }
            parts.append(part)
        }
        return parts.joined(separator: "; ")
    }

    private static let readableRules: [(String, String)] = [
        (#"; SMB equals [^;]*(?=;)"#, ""),
        (#"\. SMB is [^;]*(?=;)"#, ""),
        (#"(?<=setting |temp basal of |req )-[0-9.]+(?=U/hr)"#, "0"),
        (#"(?<=noise is high)(?=[A-Z])"#, ". "),
        (#"\.(?=[A-Z])"#, ". "),
        (#"[ .]*;[ .;]*"#, "; "),
        (#"\.(?: *\.)+ *"#, ". "),
        (#" {2,}"#, " ")
    ]
}
