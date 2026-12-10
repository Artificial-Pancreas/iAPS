import Foundation
@testable import OrefCore
@testable import OrefIAPS
import OrefModels

/// Synthetic dosing inputs built as the app builds them (`OpenAPS.determineBasal`): the profile, pump history and
/// clock of a generated IOB case (`IOBCaseGenerator`) with the preferences the dosing decision reads across their
/// ranges (units, SMB switches and limits, safety multipliers, targets, dynamic ISF, pump models and
/// increments), temp targets and overrides as the app makes them, TDD averages, carb entries with their meal
/// boluses, glucose of every shape (`MealCaseGenerator`'s trace after meals or `AutoISFCaseGenerator`'s shapes,
/// at 5 or 1 minutes, with gaps, few readings, error codes, noise), then the stages run in Swift on those
/// inputs: autosens (or a picked ratio), IOB, meal, the default middleware, and Auto ISF when the app would run
/// it. The pump's running temp basal follows the last temp of the history, or is none, or any other.
///
/// Some cases have what the app does not send, each named in `notes.notFromApp` where it is made.
struct DetermineBasalCaseGenerator {
    let timeZone: TimeZone
    private let iobCases: IOBCaseGenerator

    init(timeZone: TimeZone) {
        self.timeZone = timeZone
        iobCases = IOBCaseGenerator(timeZone: timeZone)
    }

    func make(seed: UInt64) -> DetermineBasalCase {
        var rng = SeededGenerator(seed: seed &+ 0xDB0B_0000_0000)
        let base = iobCases.make(seed: seed)
        var profile = base.profile
        let clock = base.clock
        var notFromApp: Set<String> = []

        Self.preferences(&rng, into: &profile)
        profile.iaps = AutoISFCaseGenerator.settings(&rng, closedLoop: rng.chance(0.85), nightTime: profile.iaps.nightTime)
        profile.iaps.autoisf = rng.chance(0.3)
        Self.target(&rng, into: &profile)
        profile.dynamicVariables = Self.dynamicVariables(&rng, profile: profile)
        if profile.dynamicVariables.aisfOverridden, !profile.dynamicVariables.useOverride {
            notFromApp.insert("override's Auto ISF settings without an override")
        }

        // history: manual boluses (B30 starts), carbs with their boluses
        var pumpHistory = base.pumpHistory
        AutoISFCaseGenerator.addManualBoluses(&rng, chance: profile.iaps.use_B30 ? 0.7 : 0.3, clock: clock, into: &pumpHistory)
        let carbs = rng.chance(0.6) ? MealCaseGenerator.carbHistory(&rng, clock: clock) : []
        MealCaseGenerator.addMealRecords(&rng, meals: carbs, profile: profile, clock: clock, into: &pumpHistory)

        var (glucose, glucoseFast) = Self.glucose(&rng, clock: clock, meals: carbs.map(MealCase.mealTime))
        Self.markGlucose(glucose, clock: clock, into: &notFromApp)
        if rng.chance(0.05), !glucose.isEmpty {
            // a Nightscout source's noise on the readings
            let noise = rng.pick([1, 2, 2, 3, 4])
            glucose = glucose.map {
                OrefGlucoseRecord(
                    date: $0.date,
                    dateString: $0.dateString,
                    sgv: $0.sgv,
                    glucose: $0.glucose,
                    type: $0.type,
                    noise: noise
                )
            }
        }
        if rng.chance(0.01) {
            notFromApp.insert("no readings")
            glucose = []
            glucoseFast = nil
        }

        // the pump's temp basal: one the loop set minutes ago (in the history), or picked after the IOB stage
        let setTemp = rng.chance(0.35) ? Self.setTemp(&rng, profile: profile, clock: clock, into: &pumpHistory) : nil

        // the stages before this one, on the profile the profile stage gave
        let appAutoISF = Self.appRunsAutoISF(profile: profile, clock: clock, timeZone: timeZone)
        var autosens: Autosens? = Self.autosens(
            &rng,
            profile: profile,
            glucose: glucose,
            pumpHistory: pumpHistory,
            carbs: carbs,
            clock: clock,
            timeZone: timeZone
        )
        if !appAutoISF.runs, rng.chance(0.05) {
            // the autosens stage failed
            autosens = nil
        }
        var iob: [IOBEntry]
        do {
            iob = try IAPSAlgorithm.iob(
                profile: profile,
                pumpHistory: pumpHistory,
                autosens: autosens,
                clock: clock,
                timeZone: timeZone
            )
        } catch {
            notFromApp.insert("IOB stage failed")
            iob = []
        }
        if iob.count > 1, rng.chance(0.02) {
            notFromApp.insert("one IOB entry")
            iob = Array(iob.prefix(rng.pick([0, 1])))
        }
        if iob.count > 1, rng.chance(0.02) {
            notFromApp.insert("IOB entries without iobWithZeroTemp")
            iob = iob.map(Self.withoutZeroTemp)
        }
        var meal: RecentCarbs
        do {
            meal = try IAPSAlgorithm.meal(
                profile: profile, pumpHistory: pumpHistory, basalProfile: profile.basalProfile, carbs: carbs,
                glucose: glucose, temporaryCarbs: nil, clock: clock, timeZone: timeZone
            )
        } catch {
            notFromApp.insert("meal stage failed")
            meal = Self.noMeal
        }

        let baseProfile = profile
        profile = Self.middleware(profile)
        var ran = false
        if appAutoISF.runs {
            do {
                profile = try IAPSAlgorithm.autoISF(
                    profile: profile, glucose: glucose, glucoseFast: glucoseFast, iob: iob, autosens: autosens,
                    pumpHistory: pumpHistory, clock: clock
                )
                ran = true
            } catch {
                notFromApp.insert("Auto ISF stage failed")
            }
        }

        var microBolusAllowed = true
        if rng.chance(0.03) {
            notFromApp.insert("microbolus_allowed false")
            microBolusAllowed = false
        }
        return DetermineBasalCase(
            profile: profile,
            glucose: glucose,
            currentTemp: setTemp ?? Self.currentTemp(&rng, lastTemp: iob.first?.lastTemp, profile: baseProfile, clock: clock),
            iob: iob,
            autosens: autosens,
            meal: meal,
            microBolusAllowed: microBolusAllowed,
            reservoir: rng.pick("100 100 100 42.5 5 0.5 0 180"),
            pumpHistory: pumpHistory,
            clock: clock,
            notes: DetermineBasalCase.Notes(
                baseProfile: baseProfile,
                autoISFStageRan: ran,
                autoISFSkippedAtNight: appAutoISF.skippedAtNight,
                notFromApp: notFromApp
            )
        )
    }

    // MARK: Preferences

    /// The preferences the dosing decision reads, as the editors store them.
    static func preferences(_ rng: inout SeededGenerator, into profile: inout Profile) {
        profile.outUnits = rng.chance(0.4) ? .mmolL : .mgdL
        profile.maxIOB = rng.pick([0, 1, 2, 3, 5, 5, 8, 12])
        profile.maxDailySafetyMultiplier = rng.pick([3, 3, 3, 4, 2])
        profile.currentBasalSafetyMultiplier = rng.pick([4, 4, 4, 5, 3])
        // the editor has no bounds: a maximum of 0 makes every autosens ratio 0
        let limits = rng
            .pick([(0.7, 1.2), (0.7, 1.2), (0.5, 2), (0.8, 1.2), (0.9, 1), (1, 1), (0.7, 3), (1.3, 1.2)] as [(Double, Double)])
        profile.autosensMin = limits.0
        profile.autosensMax = rng.chance(0.03) ? 0 : limits.1
        profile.highTemptargetRaisesSensitivity = rng.chance(0.3)
        profile.lowTemptargetLowersSensitivity = rng.chance(0.25)
        profile.sensitivityRaisesTarget = rng.chance(0.3)
        profile.resistanceLowersTarget = rng.chance(0.3)
        profile.exerciseMode = rng.chance(0.15)
        profile.skipNeutralTemps = rng.chance(0.25)
        profile.remainingCarbsFraction = rng.pick([1, 1, 1, 0.5, 0])
        profile.remainingCarbsCap = rng.pick([90, 90, 50, 0, 120])
        profile.enableUAM = rng.chance(0.6)
        profile.enableSMBAlways = rng.chance(0.25)
        profile.enableSMBWithCOB = rng.chance(0.5)
        profile.enableSMBWithTemptarget = rng.chance(0.3)
        profile.enableSMBAfterCarbs = rng.chance(0.3)
        profile.enableSMBHighBG = rng.chance(0.25)
        profile.enableSMBHighBGTarget = rng.pick([110, 140, 160, 200])
        profile.allowSMBWithHighTemptarget = rng.chance(0.3)
        profile.maxSMBBasalMinutes = rng.pick([30, 30, 45, 60, 90, 120])
        profile.maxUAMSMBBasalMinutes = rng.pick([30, 30, 45, 60, 90, 120])
        profile.smbInterval = rng.pick([3, 3, 1, 2, 5, 10, 0, 15])
        profile.bolusIncrement = rng.pick([0.1, 0.1, 0.05, 0.05, 0.025, 0.01])
        profile.maxDeltaBGThreshold = rng.pick([0.2, 0.3, 0.3, 0.25, 0.4, 0.1])
        profile.carbsReqThreshold = rng.pick([1, 1, 5, 10, 0])
        profile.noisyCGMTargetMultiplier = rng.pick([1.3, 1.1, 1.5, 1])
        profile.thresholdSetting = rng.pick([65, 65, 60, 70, 75, 80, 90])
        profile.smbDeliveryRatio = rng.pick([0.5, 0.5, 0.6, 0.7, 1, 0.3])
        profile.model = rng.pick(["722", "554", "523", "Dash", "Eros", "Medtrum", nil] as [String?])
        // dynamic ISF
        profile.useNewFormula = rng.chance(0.4)
        profile.sigmoid = rng.chance(0.5)
        profile.adjustmentFactor = rng.pick([0.5, 0.8, 1, 0.3, 1.5, 2])
        profile.enableDynamicCR = rng.chance(0.3)
        profile.weightPercentage = rng.pick([0.65, 0.65, 0.5, 1, 0.2])
    }

    /// The target: as set (sometimes a range), a low temp target or a high one.
    static func target(_ rng: inout SeededGenerator, into profile: inout Profile) {
        profile.temptargetSet = nil
        profile.minBG = rng.pick([90, 95, 100, 100, 105, 110, 120])
        profile.maxBG = profile.minBG + rng.pick([0, 0, 0, 10, 20])
        switch Int.random(in: 0 ..< 20, using: &rng) {
        case 0 ..< 4:
            profile.temptargetSet = true
            profile.minBG = rng.pick([70, 80, 85, 90, 95, 99])
            profile.maxBG = profile.minBG
        case 4 ..< 8:
            profile.temptargetSet = true
            profile.minBG = rng.pick([100, 110, 117, 118, 120, 140, 160])
            profile.maxBG = profile.minBG
        default:
            break
        }
    }

    // MARK: Dynamic variables

    /// The override and temp target (`AutoISFCaseGenerator.dynamicVariables`), an override's SMB schedule,
    /// a percentage temp target's half basal target, and the TDD averages as `DynamicStateManager` works them out.
    static func dynamicVariables(_ rng: inout SeededGenerator, profile: Profile) -> DynamicVariables {
        var variables = AutoISFCaseGenerator.dynamicVariables(&rng, profile: profile)
        if variables.isEnabled {
            variables.hbt = rng.pick("160 140 120 100 200")
        }
        if variables.useOverride, variables.smbIsOff, rng.chance(0.6) {
            // SMBs off on a schedule of whole hours, both ends included
            variables.smbIsAlwaysOff = true
            variables.start = rng.pick("0 6 12 18 22 23")
            variables.end = rng.pick("0 5 7 12 23")
        }
        let wp = Decimal(profile.weightPercentage)
        variables.weigthPercentage = wp
        switch Int.random(in: 0 ..< 20, using: &rng) {
        case 0 ..< 5:
            // no TDD stored yet
            variables.average_total_data = 0
            variables.past2hoursAverage = 0
        case 5:
            // stored TDD of the last 2 hours, a newest daily value of 0
            variables.average_total_data = 0
            variables.past2hoursAverage = rng.pick("20 35 50")
        case 6:
            variables.average_total_data = rng.pick("20 35 50")
            variables.past2hoursAverage = 0
        default:
            variables.average_total_data = rng.pick("15 25 40 60 90")
            variables.past2hoursAverage = variables.average_total_data * rng.pick("0.5 0.8 1 1.3 2")
        }
        variables.weightedAverage = wp * variables.past2hoursAverage + (1 - wp) * variables.average_total_data
        return variables
    }

    /// The app's Auto ISF gate (`OpenAPS.determineBasal`): Auto ISF on in the settings unless the active
    /// override's record turns it off, or on by that record; not at night by the settings' window.
    static func appRunsAutoISF(profile: Profile, clock: Date, timeZone: TimeZone) -> (runs: Bool, skippedAtNight: Bool) {
        let variables = profile.dynamicVariables
        // the override's record: none when there is no override, or it has no record ("default")
        let record: Bool? = variables.useOverride && variables.aisfOverridden && variables.autoISFoverrides.id != "default"
            ? variables.autoISFoverrides.autoisf
            : nil
        let active = profile.iaps.autoisf && (record ?? true) || (record ?? false)
        guard active else { return (false, false) }
        let night = profile.iaps.nightTime.isNight(at: clock, timeZone: timeZone)
        return (!night, night)
    }

    // MARK: Stages

    /// `prepare/middleware.js` with the app's default middleware (which changes nothing): the basal before
    /// the override, the override's basal percentage applied, the carb ratio before any change, the answer.
    static func middleware(_ profile: Profile) -> Profile {
        var profile = profile
        profile.old_basal = profile.currentBasal
        let variables = profile.dynamicVariables
        let factor = variables.overridePercentage.double / 100
        if factor != 1, variables.useOverride, variables.basal {
            profile.currentBasal = IAPSAlgorithm.overrideScaled(profile.currentBasal, by: factor)
        }
        profile.oldCR = profile.carbRatio
        profile.mw = "Nothing changed"
        return profile
    }

    /// Autosens as the app gets it: worked out on the case's data, or a ratio picked (a cached one, or
    /// from other data).
    static func autosens(
        _ rng: inout SeededGenerator,
        profile: Profile,
        glucose: [OrefGlucoseRecord],
        pumpHistory: [PumpHistoryEvent],
        carbs: [CarbsEntry],
        clock: Date,
        timeZone: TimeZone
    ) -> Autosens {
        if rng.chance(0.5), let computed = try? IAPSAlgorithm.autosens(
            profile: profile, glucose: glucose, pumpHistory: pumpHistory, basalProfile: profile.basalProfile,
            carbs: carbs, tempTargets: [], clock: clock, timeZone: timeZone
        ) {
            return computed
        }
        return Autosens(
            ratio: rng.pick("0.7 0.8 0.9 1 1 1 1.1 1.2 1.3"),
            newisf: rng.chance(0.5) ? rng.pick("40 55") : nil,
            timestamp: rng.chance(0.5) ? clock.addingTimeInterval(-600) : nil
        )
    }

    /// No carbs (the meal stage's answer without carbs).
    static let noMeal = RecentCarbs(
        carbs: 0, nsCarbs: 0, bwCarbs: 0, journalCarbs: 0, mealCOB: 0, currentDeviation: 0, maxDeviation: 0,
        minDeviation: 0, slopeFromMaxDeviation: 0, slopeFromMinDeviation: 0, allDeviations: [], lastCarbTime: 0,
        bwFound: false
    )

    static func withoutZeroTemp(_ entry: IOBEntry) -> IOBEntry {
        IOBEntry(
            iob: entry.iob, activity: entry.activity, basaliob: entry.basaliob, bolusiob: entry.bolusiob,
            netbasalinsulin: entry.netbasalinsulin, bolusinsulin: entry.bolusinsulin, iobWithZeroTemp: nil,
            lastBolusTime: entry.lastBolusTime, lastTemp: entry.lastTemp, time: entry.time
        )
    }

    // MARK: Current temp

    /// A temp basal the loop set 1 to 25 minutes before the clock, newest in the history (temps after it
    /// removed), at a rate near the basal or at a limit; what the pump reports of it.
    static func setTemp(
        _ rng: inout SeededGenerator,
        profile: Profile,
        clock: Date,
        into history: inout [PumpHistoryEvent]
    ) -> TempBasal {
        let seconds = Double(Int.random(in: 60 ... 1500, using: &rng))
        let at = clock.addingTimeInterval(-seconds)
        let minutes: Decimal = rng.pick("30 30 30 60 120")
        let basal = rng.chance(0.5) ? middleware(profile).currentBasal : profile.currentBasal
        let rate = rng.pick([0, 0, basal, basal, basal * 0.5, basal * 0.8, basal * 1.5, basal * 3, profile.maxBasal])
        let rounded = ((rate * 100).rounded() / 100).decimal
        history.removeAll { ($0.type == .tempBasal || $0.type == .tempBasalDuration) && $0.timestamp >= at }
        // newest first; before the first record older than it
        history.insert(contentsOf: [
            PumpHistoryEvent(id: "set-temp", type: .tempBasalDuration, timestamp: at, isMutable: true, durationMin: minutes),
            PumpHistoryEvent(id: "_set-temp", type: .tempBasal, timestamp: at, isMutable: true, rate: rounded, temp: .absolute)
        ], at: history.firstIndex { $0.timestamp < at } ?? history.count)
        return TempBasal(duration: Int((minutes.double * 60 - seconds) / 60), rate: rounded, temp: .absolute, timestamp: clock)
    }

    /// The pump's temp basal (`DeviceDataManager.currentTempBasal`, whole minutes left): none; the last temp
    /// of the history while it runs; or another rate or duration than the history's.
    static func currentTemp(
        _ rng: inout SeededGenerator,
        lastTemp: IOBEntry.LastTemp?,
        profile: Profile,
        clock: Date
    ) -> TempBasal {
        let none = TempBasal(duration: 0, rate: 0, temp: .absolute, timestamp: clock)
        switch Int.random(in: 0 ..< 10, using: &rng) {
        case 0 ..< 3:
            return none
        case 3 ..< 8:
            guard let lastTemp, let rate = lastTemp.rate, let duration = lastTemp.duration else { return none }
            let end = lastTemp.date.double + duration.double * 60000
            let minutes = Int((end - clock.millisecondsAsEncoded) / 60000)
            return minutes > 0 ? TempBasal(duration: minutes, rate: rate, temp: .absolute, timestamp: clock) : none
        default:
            let basal = profile.currentBasal
            let rate = rng.pick([0, 0, basal * 0.5, basal, basal * 1.1, basal * 2, profile.maxBasal, 0.05])
            return TempBasal(
                duration: rng.pick([1, 5, 10, 14, 16, 20, 25, 29, 30, 45, 60, 90, 120, 150]),
                rate: ((rate * 100).rounded() / 100).decimal,
                temp: .absolute,
                timestamp: clock
            )
        }
    }

    // MARK: Glucose

    /// The trace after the meals (`MealCaseGenerator`) or one of the shapes (`AutoISFCaseGenerator`); then
    /// sometimes the newest reading a jump up, an error code or a sensor's LOW.
    static func glucose(_ rng: inout SeededGenerator, clock: Date, meals: [Date]) -> ([OrefGlucoseRecord], [OrefGlucoseRecord]?) {
        var glucose: [OrefGlucoseRecord]
        var fast: [OrefGlucoseRecord]?
        if rng.chance(0.4) {
            glucose = MealCaseGenerator.glucose(&rng, clock: clock, meals: meals)
        } else {
            (glucose, fast) = AutoISFCaseGenerator.glucose(&rng, clock: clock)
        }
        if rng.chance(0.05), let newest = glucose.first, let value = newest.glucose {
            // a jump in the newest reading, as after a calibration
            let jumped = Int((Double(value) * rng.pick([1.25, 1.35, 1.5])).rounded())
            glucose[0] = OrefGlucoseRecord(
                date: newest.date, dateString: newest.dateString, sgv: jumped, glucose: jumped, type: newest.type,
                noise: newest.noise
            )
        }
        if rng.chance(0.04), let newest = glucose.first {
            // an error code or LOW as the newest reading, passed through by the app
            let code = rng.pick([38, 10, 5, 12, 39])
            glucose[0] = OrefGlucoseRecord(
                date: newest.date, dateString: newest.dateString, sgv: code, glucose: code, type: newest.type, noise: newest.noise
            )
        }
        return (glucose, fast)
    }

    /// Names what the app does not send: readings over 12 minutes old (the loop stops before), readings
    /// under 2 minutes apart or out of order.
    static func markGlucose(_ glucose: [OrefGlucoseRecord], clock: Date, into notFromApp: inout Set<String>) {
        if let newest = glucose.first, clock.millisecondsAsEncoded - Double(newest.date) > 12 * 60000 {
            notFromApp.insert("readings over 12 minutes old")
        }
        if zip(glucose, glucose.dropFirst()).contains(where: { $0.date - $1.date < 120_000 }) {
            notFromApp.insert("readings under 2 minutes apart or out of order")
        }
    }
}
