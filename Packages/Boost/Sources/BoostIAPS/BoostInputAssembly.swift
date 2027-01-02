import BoostCore
import Foundation
import OrefCore
import OrefIAPS
import OrefModels

public enum BoostCycleError: Error, Equatable {
    case emptyIOB
    case nonFinite(String)
    case preparation(String)
    case engine(String)
}

/// Boost's target limits (mg/dL): profile targets, then a temp target's.
enum BoostTargetLimits {
    static let minBG = 72.0 ... 180.0
    static let maxBG = 72.0 ... 200.0
    static let targetBG = 72.0 ... 200.0
    static let tempMinBG = 72.0 ... 180.0
    static let tempMaxBG = 72.0 ... 270.0
    static let tempTargetBG = 72.0 ... 200.0

    static func clamp(_ value: Double, _ range: ClosedRange<Double>) -> Double {
        min(max(value, range.lowerBound), range.upperBound)
    }
}

/// Boost's per-cycle facts, read from iAPS's inputs. Glucose in mg/dL, times in epoch ms.
struct BoostAssembly {
    var nowMs: Double
    var minuteOfDay: Int
    var hour: Int
    var calendar: Calendar

    var glucoseStatus: V1GlucoseStatus
    var iobTicks: [V1IobTick]
    var currentTemp: V1CurrentTemp
    var meal: V1MealData

    /// The profile after iAPS's override and dynamic ISF stages.
    var settings: Oref0.DetermineBasalProfile
    /// The ISF iAPS doses with this cycle: the profile ISF after the override, divided by the temp
    /// target's ratio or the dynamic ISF ratio or autosens, as oref0 divides it.
    var effectiveSens: Double
    /// The ratio the profile ISF is divided by for `effectiveSens`; nil without autosens.
    var sensitivityRatio: Double?
    var sensitivitySource: BoostSensitivitySource?
    /// The profile ISF after the override, before the ratio and `profileSwitch`.
    var profileISF: Double
    /// The current basal after the override, before `profileSwitch` (`settings.currentBasal` is after).
    var profileBasal: Double
    /// AAPS's profileSwitch: the percentage Boost applies on top of the profile it is given, `appliedOverridePercent`
    /// or else the activity profile %; 100: none.
    var profileSwitch: Double
    /// The override's percentage when Boost applies it ("Apply override percentage"); nil when it does not.
    var appliedOverridePercent: Double?
    /// Autosens alone: scales basal and targets inside V1.
    var autosensRatio: Double

    var minBG: Double
    var maxBG: Double
    var targetBG: Double
    var temptargetSet: Bool
    /// Boost's own recovery temp target is the one running (`BoostRecoveryTarget.active`).
    var recoveryTt: Bool
    /// The scheduled profile target, without override or temp target (night mode's reference).
    var profileTargetBG: Double

    var maxIOB: Double
    var boostMaxIOB: Double
    var bolusIncrement: Double
    var lgsThreshold: Int
    var insulinPeak: Int
    var insulinDivisor: Int

    var recentSmbVolume60Min: Double
    var timeSinceLastSmbMin: Double
    /// Newest bolus of any kind, epoch ms; 0 without one.
    var lastBolusTimeMs: Double
    var recentLowBG60Min: Double
    var recentLowBG45Min: Double
    var mealAnnounced: Bool
    var pumpSuspended: Bool

    var inNightWindow: Bool
    var nightMode: NightModeResult
    var boostActive: Bool
    var gateClosedBy: String?
    /// After the override's SMB schedule, the SMB preferences, night mode and the calibration block.
    var microBolusAllowed: Bool
    /// Minutes since the manual glucose entry that holds the calibration block; nil when none does.
    var calibrationBlockMinutes: Int?
    /// None of iAPS's enable-SMB preferences is on.
    var smbPreferencesOff: Bool
    /// The step-driven rules; their profile % and target are already in `settings`, `effectiveSens` and the targets.
    var environment: BoostEnvironmentResult
}

/// Where the ratio the profile ISF is divided by came from, as oref0 picks it.
public enum BoostSensitivitySource: String, Codable, Equatable, Sendable {
    /// A temp target's ratio (high temp target raises sensitivity, low lowers it).
    case tempTarget = "tt"
    case dynamicISF = "dy"
    case autosens = "as"
    /// Dynamic ISF is on and gave autosens's value: it may have stood aside this cycle.
    case unclear = "un"

    /// The ratio's name in the history.
    public var ratioTitle: String {
        switch self {
        case .tempTarget: return "temp target ratio"
        case .dynamicISF: return "dynamic ISF ratio"
        case .autosens: return "autosens ratio"
        case .unclear: return "ratio"
        }
    }
}

/// iAPS's enable-SMB preferences as Boost reads them. Any of the four Boost's tier engine knows stands for AAPS's SMB
/// master switch; "Enable SMB with high BG" is not one of them, as AAPS's engine has no such condition.
public enum BoostSmbPreferences: Equatable, Sendable {
    /// At least one of the four is on: Boost may give SMBs.
    case used
    case allOff
    /// Only "Enable SMB with high BG", which Boost does not use.
    case onlyHighBG

    public init(_ p: Preferences) {
        if Self.anyUsed(
            always: p.enableSMBAlways, withCOB: p.enableSMBWithCOB,
            afterCarbs: p.enableSMBAfterCarbs, withTemptarget: p.enableSMBWithTemptarget
        ) {
            self = .used
        } else {
            self = p.enableSMB_high_bg ? .onlyHighBG : .allOff
        }
    }

    public static func anyUsed(always: Bool, withCOB: Bool, afterCarbs: Bool, withTemptarget: Bool) -> Bool {
        always || withCOB || afterCarbs || withTemptarget
    }

    /// Why Boost cannot give an SMB; nil when it can.
    public var notice: String? {
        switch self {
        case .used:
            return nil
        case .allOff:
            return "All of iAPS's enable-SMB settings are off, so Boost gives temp basals only, no SMBs. It needs one of: Enable SMB Always, With COB, After Carbs or With Temptarget."
        case .onlyHighBG:
            return "Only Enable SMB With High BG is on. Boost does not use that setting, so it gives temp basals only, no SMBs, until one of Enable SMB Always, With COB, After Carbs or With Temptarget is on."
        }
    }
}

enum BoostInputAssembly {
    static let mealAnnouncedWindowMs = MealHypothesisConstants.mealAnnouncedBolusWindowMs

    static func assemble(
        _ inputs: BoostCycleInputs,
        settings boost: BoostSettings,
        environment: BoostEnvironmentState = BoostEnvironmentState()
    ) throws -> BoostAssembly {
        guard let first = inputs.iob.first else { throw BoostCycleError.emptyIOB }
        let profile = middlewareBuiltIns(inputs.profile)

        let preparation: IAPSAlgorithm.DetermineBasalPreparation
        do {
            preparation = try IAPSAlgorithm.determineBasalPreparation(
                profile: profile,
                glucose: inputs.glucose,
                autosens: inputs.autosens,
                microBolusAllowed: inputs.microBolusAllowed,
                clock: inputs.clock,
                timeZone: inputs.timeZone
            )
        } catch {
            throw BoostCycleError.preparation(String(describing: error))
        }
        var settings = preparation.settings
        let status = preparation.glucoseStatus

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = inputs.timeZone
        let nowMs = (inputs.clock.timeIntervalSince1970 * 1000).rounded(.down)
        let parts = calendar.dateComponents([.hour, .minute], from: inputs.clock)
        let hour = parts.hour ?? 0
        let minuteOfDay = hour * 60 + (parts.minute ?? 0)

        let glucoseStatus = V1GlucoseStatus(
            glucose: status.glucose,
            noise: status.noise.isNaN ? 0 : status.noise,
            delta: status.delta,
            shortAvgDelta: status.shortAvgDelta,
            longAvgDelta: status.longAvgDelta,
            date: status.date
        )
        try requireFinite(
            ("glucose", status.glucose), ("delta", status.delta), ("shortAvgDelta", status.shortAvgDelta),
            ("longAvgDelta", status.longAvgDelta)
        )

        let lastBolusTimeMs = first.lastBolusTime.map { Double($0) } ?? 0
        let iobTicks = inputs.iob.enumerated().map { index, entry in
            V1IobTick(
                iob: entry.iob.boostDouble,
                activity: entry.activity.boostDouble,
                basaliob: entry.basaliob.boostDouble,
                netbasalinsulin: entry.netbasalinsulin.boostDouble,
                lastBolusTime: index == 0 ? lastBolusTimeMs : 0,
                zeroTempActivity: entry.iobWithZeroTemp?.activity.boostDouble ?? entry.activity.boostDouble
            )
        }
        for tick in iobTicks {
            try requireFinite(("iob", tick.iob), ("activity", tick.activity), ("zeroTempActivity", tick.zeroTempActivity))
        }

        let currentTemp = V1CurrentTemp(duration: inputs.currentTemp.duration, rate: inputs.currentTemp.rate.boostDouble)
        let meal = V1MealData(
            carbs: inputs.meal.carbs,
            mealCOB: inputs.meal.mealCOB,
            lastCarbTime: inputs.meal.lastCarbTime ?? 0,
            slopeFromMaxDeviation: inputs.meal.slopeFromMaxDeviation,
            slopeFromMinDeviation: inputs.meal.slopeFromMinDeviation
        )
        try requireFinite(
            ("carbs", meal.carbs), ("mealCOB", meal.mealCOB), ("currentTemp", currentTemp.rate),
            ("currentBasal", settings.currentBasal), ("sens", settings.sens)
        )

        let sensitivityRatio = Self.sensitivityRatio(settings: settings, autosensRatio: preparation.autosensRatio)
        let sensitivitySource: BoostSensitivitySource? = sensitivityRatio == nil ? nil : Self.sensitivitySource(
            settings: settings, dynamicISF: profile.useNewFormula,
            autosensRatio: inputs.autosens?.ratio.boostDouble, preparedRatio: preparation.autosensRatio
        )
        let profileISF = settings.sens
        let profileBasal = settings.currentBasal
        var effectiveSens = effectiveSensitivity(settings: settings, autosensRatio: preparation.autosensRatio)
        try requireFinite(("effectiveSens", effectiveSens))
        guard effectiveSens > 0 else { throw BoostCycleError.nonFinite("effectiveSens") }
        let autosensRatio = inputs.autosens?.ratio.boostDouble ?? 1
        try requireFinite(("autosensRatio", autosensRatio))

        // Targets within Boost's limits
        let temptargetSet = settings.temptargetSet
        var minBG = BoostTargetLimits.clamp(
            (settings.minBG * 10).rounded() / 10, temptargetSet ? BoostTargetLimits.tempMinBG : BoostTargetLimits.minBG
        )
        var maxBG = BoostTargetLimits.clamp(
            (settings.maxBG * 10).rounded() / 10, temptargetSet ? BoostTargetLimits.tempMaxBG : BoostTargetLimits.maxBG
        )
        var targetBG = BoostTargetLimits.clamp(
            (settings.minBG + settings.maxBG) / 2, temptargetSet ? BoostTargetLimits.tempTargetBG : BoostTargetLimits.targetBG
        )
        let profileTargetBG = (try? ProfileLookup.targetRange(
            in: profile.bgTargets,
            tempTargets: [],
            at: LocalClock(now: inputs.clock, timeZone: inputs.timeZone)
        )).map { ($0.minBG + $0.maxBG) / 2 } ?? targetBG

        let maxIOB = settings.maxIOB
        let boostMaxIOB = min(boost.boostMaxIOB, maxIOB)
        let bolusIncrement = settings.bolusIncrement > 0 ? settings.bolusIncrement : 0.1
        let lgsThreshold = Int((settings.thresholdSetting > 0 ? settings.thresholdSetting : 65).rounded())
        let insulinPeak = insulinPeakMinutes(profile)
        let insulinDivisor = insulinPeak < 60 ? (90 - insulinPeak) + 30 : (90 - insulinPeak) + 40

        let smb = smbHistory(inputs.pumpHistory, nowMs: nowMs)
        let lows = recentLows(inputs.glucose, nowMs: nowMs)

        // The gate, sleep, the lie-in and activity
        let variables = inputs.profile.dynamicVariables
        let overrideTarget = variables.overrideTarget.boostDouble
        let recoveryTt = BoostRecoveryTarget.active(
            inputs.activeTempTarget, tempTargetSet: temptargetSet, settings: boost, nowMs: nowMs, state: environment
        )
        let highTarget = BoostGate.highTargetClosesBoost(
            allowWithHighTt: boost.allowBoostWithHighTempTarget,
            tempTargetMgdl: temptargetSet ? targetBG : nil,
            overrideTargetMgdl: variables.useOverride && overrideTarget != 0 && overrideTarget != 6 ? overrideTarget : nil,
            normalTargetMgdl: boost.normalTargetMgdl,
            boostRecoveryTt: recoveryTt
        )
        let overridePercent = variables.useOverride ? variables.overridePercentage.boostDouble : 100
        let env = BoostEnvironment.evaluate(
            BoostEnvironment.Inputs(
                settings: boost,
                steps: inputs.steps,
                lastStepRead: inputs.lastStepRead,
                nowMs: nowMs,
                minuteOfDay: minuteOfDay,
                clock: inputs.clock,
                timeZone: inputs.timeZone,
                highTarget: highTarget
                    ? (temptargetSet ? BoostEnvironment.highTempTargetCause : BoostEnvironment.highOverrideTargetCause)
                    : nil,
                boostRecoveryTt: recoveryTt,
                overridePercent: overridePercent
            ),
            state: environment
        )
        // AAPS's profileSwitch divides the dosing ISF and multiplies the current basal (the CR stays)
        let appliedOverridePercent = Self.appliedOverridePercent(overridePercent, apply: boost.applyOverridePercent)
        let profileSwitch = appliedOverridePercent ?? env.profilePercent
        if profileSwitch != 100 {
            let scale = profileSwitch / 100
            effectiveSens = roundHalfUp(effectiveSens / scale, 1)
            settings.currentBasal *= scale
        }
        // The activity target without a temp target, only where it raises the target
        if let target = env.activityTarget, !temptargetSet, target > targetBG {
            minBG = target
            maxBG = target
            targetBG = target
        }

        // AAPS's SMB master switch (ApsUseSmb) gates both engines; iAPS has none, so any enable-SMB preference
        // stands for it. With one on, V6 may still dose a confirmed meal on a cycle V1's own condition does not hold.
        let smbPreferencesOff = !BoostSmbPreferences.anyUsed(
            always: settings.enableSMBAlways, withCOB: settings.enableSMBWithCOB,
            afterCarbs: settings.enableSMBAfterCarbs, withTemptarget: settings.enableSMBWithTemptarget
        )

        let nightMode = NightMode.evaluate(NightModeInputs(
            nowMinuteOfDay: minuteOfDay,
            bg: status.glucose,
            profileTargetMgdl: profileTargetBG,
            cob: inputs.meal.mealCOB,
            activeTempTargetMgdl: temptargetSet ? targetBG : nil,
            sleepActive: env.detectorAsleep,
            sleepInActive: env.sleepInActive,
            config: NightModeConfig(
                enabled: boost.nightModeEnabled,
                startMinute: boost.nightStartMinute,
                endMinute: boost.nightEndMinute,
                bgOffsetMgdl: boost.nightModeBgOffsetMgdl,
                disableWithCob: boost.nightModeDisableWithCob,
                disableWithLowTt: boost.nightModeDisableWithLowTempTarget,
                autoBySleep: env.autoBySleep
            )
        ))

        let calibrationBlockMinutes = Self.calibrationBlockMinutes(
            lastManual: Self.lastManualGlucose(inputs), clock: inputs.clock
        )

        return BoostAssembly(
            nowMs: nowMs,
            minuteOfDay: minuteOfDay,
            hour: hour,
            calendar: calendar,
            glucoseStatus: glucoseStatus,
            iobTicks: iobTicks,
            currentTemp: currentTemp,
            meal: meal,
            settings: settings,
            effectiveSens: effectiveSens,
            sensitivityRatio: sensitivityRatio,
            sensitivitySource: sensitivitySource,
            profileISF: profileISF,
            profileBasal: profileBasal,
            profileSwitch: profileSwitch,
            appliedOverridePercent: appliedOverridePercent,
            autosensRatio: autosensRatio,
            minBG: minBG,
            maxBG: maxBG,
            targetBG: targetBG,
            temptargetSet: temptargetSet,
            recoveryTt: recoveryTt,
            profileTargetBG: profileTargetBG,
            maxIOB: maxIOB,
            boostMaxIOB: boostMaxIOB,
            bolusIncrement: bolusIncrement,
            lgsThreshold: lgsThreshold,
            insulinPeak: insulinPeak,
            insulinDivisor: insulinDivisor,
            recentSmbVolume60Min: smb.volume60Min,
            timeSinceLastSmbMin: smb.minutesSinceLast,
            lastBolusTimeMs: lastBolusTimeMs,
            recentLowBG60Min: lows.sixty,
            recentLowBG45Min: lows.fortyFive,
            mealAnnounced: mealAnnounced(inputs.pumpHistory, mealCOB: inputs.meal.mealCOB, nowMs: nowMs),
            pumpSuspended: pumpSuspended(inputs.pumpHistory, nowMs: nowMs),
            inNightWindow: env.inNightWindow,
            nightMode: nightMode,
            boostActive: env.boostActive,
            gateClosedBy: env.gateClosedBy,
            microBolusAllowed: preparation.microBolusAllowed && !smbPreferencesOff && !nightMode.suppressSmb
                && calibrationBlockMinutes == nil,
            calibrationBlockMinutes: calibrationBlockMinutes,
            smbPreferencesOff: smbPreferencesOff,
            environment: env
        )
    }

    /// An override's percentage other than 100 as AAPS's profileSwitch, with `apply`; it takes the place of the
    /// activity profile % (held at 100 under an override percentage). The profile is already scaled by iAPS's
    /// override, so the percentage bites twice on ISF and basal, whichever parts the override scales, and it scales
    /// Standard dose scale and the percent scale, as an AAPS profile switch does. `overridePercent` is 100 without an override.
    static func appliedOverridePercent(_ overridePercent: Double, apply: Bool) -> Double? {
        apply && overridePercent != 100 && overridePercent > 0 ? overridePercent : nil
    }

    /// AAPS's calibration block: no SMB for this long after a finger-stick reading.
    static let calibrationBlockSeconds: TimeInterval = 15 * 60

    /// The newer of the app's newest manual entry and one still in the cycle's glucose, at or before the clock.
    static func lastManualGlucose(_ inputs: BoostCycleInputs) -> Date? {
        let clockMs = inputs.clock.timeIntervalSince1970 * 1000
        let inGlucose = inputs.glucose
            .filter { BoostCycleInputs.isManualGlucoseType($0.type) && Double($0.date) <= clockMs }
            .map { Date(timeIntervalSince1970: Double($0.date) / 1000) }
            .max()
        return [inputs.lastManualGlucose, inGlucose].compactMap { $0 }.filter { $0 <= inputs.clock }.max()
    }

    /// Whole minutes since a manual reading under 15 minutes old, which withholds SMBs (AAPS's microBolusAllowed);
    /// nil when there is none.
    static func calibrationBlockMinutes(lastManual: Date?, clock: Date) -> Int? {
        guard let lastManual else { return nil }
        let age = clock.timeIntervalSince(lastManual)
        guard age >= 0, age < calibrationBlockSeconds else { return nil }
        return Int((age / 60).rounded(.down))
    }

    /// oref0's dosing ISF: a temp target's ratio when the temp target settings apply, else the given ratio;
    /// the profile ISF unchanged without one.
    static func effectiveSensitivity(settings: Oref0.DetermineBasalProfile, autosensRatio: Double?) -> Double {
        guard let ratio = sensitivityRatio(settings: settings, autosensRatio: autosensRatio) else { return settings.sens }
        return roundHalfUp(settings.sens / ratio, 1)
    }

    /// The ratio `effectiveSensitivity` divides the profile ISF by; nil without one.
    static func sensitivityRatio(settings: Oref0.DetermineBasalProfile, autosensRatio: Double?) -> Double? {
        guard let autosensRatio else { return nil }
        let normalTarget = 99.0
        let targetBG = (settings.minBG + settings.maxBG) / 2
        let halfBasalTarget = settings.halfBasalExerciseTarget > 0 ? settings.halfBasalExerciseTarget : 160
        var ratio = autosensRatio
        if tempTargetSetsRatio(settings) {
            let c = halfBasalTarget - normalTarget
            let raw = c * (c + targetBG - normalTarget) <= 0 ? settings.autosensMax : c / (c + targetBG - normalTarget)
            ratio = roundHalfUp(min(raw, settings.autosensMax), 2)
        }
        return ratio
    }

    /// A temp target replaces the ratio: a high one with the exercise settings, a low one with its setting.
    static func tempTargetSetsRatio(_ settings: Oref0.DetermineBasalProfile) -> Bool {
        let normalTarget = 99.0
        let targetBG = (settings.minBG + settings.maxBG) / 2
        let raises = (settings.exerciseMode || settings.highTemptargetRaisesSensitivity) && settings.temptargetSet
            && targetBG > normalTarget
        let lowers = settings.lowTemptargetLowersSensitivity && settings.temptargetSet && targetBG < normalTarget
        return raises || lowers
    }

    /// Where `sensitivityRatio`'s ratio came from. Dynamic ISF replaces autosens's ratio when it applies; one
    /// equal to autosens's cannot be told from dynamic ISF standing aside.
    static func sensitivitySource(
        settings: Oref0.DetermineBasalProfile,
        dynamicISF: Bool,
        autosensRatio: Double?,
        preparedRatio: Double?
    ) -> BoostSensitivitySource {
        if tempTargetSetsRatio(settings) { return .tempTarget }
        guard dynamicISF else { return .autosens }
        guard let preparedRatio, let autosensRatio else { return .unclear }
        // ratios have 2 decimals; the two sides convert the Decimal differently
        return abs(preparedRatio - autosensRatio) > 0.0005 ? .dynamicISF : .unclear
    }

    /// The steps iAPS's middleware stage takes besides the user's function: the override's basal percentage
    /// on the current basal, and dynamic ISF off for an exercise temp target of 118 mg/dL or more.
    static func middlewareBuiltIns(_ profile: Profile) -> Profile {
        var profile = profile
        let variables = profile.dynamicVariables
        let factor = variables.overridePercentage.boostDouble / 100
        if factor != 1, variables.useOverride, variables.basal {
            let scaled = profile.currentBasal * factor
            let minimum = ProfileLookup.minimumBasalRate
            profile.currentBasal = profile.currentBasal >= minimum && scaled < minimum ? minimum : scaled
        }
        let exercise = profile.highTemptargetRaisesSensitivity || profile.exerciseMode || variables.isEnabled
        if profile.useNewFormula, profile.temptargetSet == true, exercise, profile.minBG >= 118 {
            profile.useNewFormula = false
        }
        return profile
    }

    /// To `digits` decimals, halves towards +∞, as oref0 rounds.
    static func roundHalfUp(_ value: Double, _ digits: Int) -> Double {
        let scale = pow(10.0, Double(digits))
        let scaled = value * scale
        let floor = scaled.rounded(.down)
        return (scaled - floor >= 0.5 ? floor + 1 : floor) / scale
    }

    /// The insulin's peak in whole minutes within 30…75: the custom peak, else 55 for ultra-rapid and 75.
    static func insulinPeakMinutes(_ profile: Profile) -> Int {
        let peak: Double = profile.useCustomPeakTime ? profile.insulinPeakTime : (profile.curve == .ultraRapid ? 55 : 75)
        guard peak.isFinite else { return 75 }
        return min(max(Int(peak.rounded()), 30), 75)
    }

    static func isSMB(_ event: PumpHistoryEvent) -> Bool {
        event.type == .smb || (event.type == .bolus && event.isSMB == true)
    }

    /// SMB units in the last 60 minutes and the minutes since the newest SMB (720 at most and without one),
    /// over the last 12 hours.
    static func smbHistory(_ history: [PumpHistoryEvent], nowMs: Double) -> (volume60Min: Double, minutesSinceLast: Double) {
        let smbs = history
            .map { (ms: $0.timestamp.timeIntervalSince1970 * 1000, event: $0) }
            .filter { isSMB($0.event) && $0.ms <= nowMs && $0.ms >= nowMs - 12 * 3_600_000 }
        let volume = smbs.filter { $0.ms >= nowMs - 3_600_000 }.reduce(0.0) { $0 + ($1.event.amount?.boostDouble ?? 0) }
        let newest = smbs.map(\.ms).max()
        let since = newest.map { min(720.0, (nowMs - $0) / 60000) } ?? 720
        return (volume, since)
    }

    /// The lowest CGM glucose in the last 60 and 45 minutes, 999 without a reading.
    static func recentLows(_ glucose: [OrefGlucoseRecord], nowMs: Double) -> (sixty: Double, fortyFive: Double) {
        let readings = glucose.compactMap { record -> (ms: Double, value: Double)? in
            guard record.type != "cal", let value = record.glucose ?? record.sgv, value > 38 else { return nil }
            let ms = Double(record.date)
            guard (nowMs - 3_600_000 ... nowMs).contains(ms) else { return nil }
            return (ms, Double(value))
        }
        let sixty = readings.map(\.value).min() ?? 999
        let fortyFive = readings.filter { $0.ms >= nowMs - 45 * 60000 }.map(\.value).min() ?? 999
        return (sixty, fortyFive)
    }

    /// Carbs on board, or a bolus other than an SMB within the announcement window.
    static func mealAnnounced(_ history: [PumpHistoryEvent], mealCOB: Double, nowMs: Double) -> Bool {
        if mealCOB > 0 { return true }
        return history.contains { event in
            let ms = event.timestamp.timeIntervalSince1970 * 1000
            return event.type == .bolus && event.isSMB != true && (event.amount?.boostDouble ?? 0) > 0
                && ms <= nowMs && ms >= nowMs - mealAnnouncedWindowMs
        }
    }

    /// The newest pump suspend or resume is a suspend.
    static func pumpSuspended(_ history: [PumpHistoryEvent], nowMs: Double) -> Bool {
        let newest = history
            .filter { ($0.type == .pumpSuspend || $0.type == .pumpResume) && $0.timestamp.timeIntervalSince1970 * 1000 <= nowMs }
            .max { $0.timestamp < $1.timestamp }
        return newest?.type == .pumpSuspend
    }

    static func requireFinite(_ values: (String, Double)...) throws {
        for (name, value) in values where !value.isFinite {
            throw BoostCycleError.nonFinite(name)
        }
    }
}

extension Decimal {
    var boostDouble: Double { NSDecimalNumber(decimal: self).doubleValue }
}
