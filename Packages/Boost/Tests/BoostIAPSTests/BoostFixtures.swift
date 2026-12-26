@testable import BoostIAPS
import Foundation
import OrefModels

/// One cycle's iAPS inputs, at noon UTC on 2026-06-15 unless told otherwise.
struct BoostFixture {
    static let utc = TimeZone(identifier: "UTC")!
    static let noon = Date(timeIntervalSince1970: 1_781_524_800) // 2026-06-15 12:00 UTC

    var clock = BoostFixture.noon
    /// Newest first, one per 5 minutes ending one minute before `clock`.
    var glucose: [Int] = [150, 145, 140, 135, 130, 125, 120, 115, 110, 105]
    var iob: Decimal = 1
    var activity: Decimal = 0.01
    var lastBolusMinutesAgo: Double? = 30
    var pumpHistory: [PumpHistoryEvent] = []
    var autosensRatio: Decimal? = 1
    var mealCOB: Double = 0
    /// Carbs entered; nil: the COB, entered 30 minutes before `clock` when above 0 (iAPS never has COB above
    /// the carbs).
    var carbs: Double?
    var maxBolus: Decimal = 10
    var overrideKey: String?
    var dynamicVariables = BoostFixture.neutralVariables
    var minBG: Double = 100
    var maxBG: Double = 100
    var temptargetSet = false
    var steps = BoostStepInput.off
    var lastStepRead: Date?
    var highTemptargetRaisesSensitivity = false
    var sens: Double = 50
    var maxIOB: Double = 6
    var currentBasal: Double = 1
    var autoISFActive = false
    /// iAPS's enable-SMB preferences.
    var smbWithCOB = true
    var smbWithTemptarget = false
    var smbAlways = true
    var smbAfterCarbs = true
    var bolusIncrement: Double = 0.05

    static let neutralVariables = DynamicVariables(
        average_total_data: 0, weightedAverage: 0, weigthPercentage: 1, past2hoursAverage: 0,
        date: Date(timeIntervalSince1970: 1_770_000_000), isEnabled: false, presetActive: false,
        overridePercentage: 100, useOverride: false, duration: 0, unlimited: false, hbt: 160,
        overrideTarget: 0, smbIsOff: false, advancedSettings: false, isfAndCr: true, isf: true, cr: true,
        basal: true, smbIsAlwaysOff: false, start: 0, end: 0, smbMinutes: 30, uamMinutes: 30, maxIOB: 0,
        overrideMaxIOB: false, preset: "", autoISFoverrides: AutoISFsettings(id: "fixed"), aisfOverridden: false
    )

    static func overrideVariables(percentage: Decimal, target: Decimal = 0) -> DynamicVariables {
        DynamicVariables(
            average_total_data: 0, weightedAverage: 0, weigthPercentage: 1, past2hoursAverage: 0,
            date: Date(timeIntervalSince1970: 1_770_000_000), isEnabled: false, presetActive: false,
            overridePercentage: percentage, useOverride: true, duration: 0, unlimited: true, hbt: 160,
            overrideTarget: target, smbIsOff: false, advancedSettings: false, isfAndCr: true, isf: true, cr: true,
            basal: true, smbIsAlwaysOff: false, start: 0, end: 0, smbMinutes: 30, uamMinutes: 30, maxIOB: 0,
            overrideMaxIOB: false, preset: "", autoISFoverrides: AutoISFsettings(id: "fixed"), aisfOverridden: false
        )
    }

    var nowMs: Int { Int(clock.timeIntervalSince1970 * 1000) }

    var profile: Profile {
        Profile(
            maxIOB: maxIOB,
            maxDailySafetyMultiplier: 3,
            currentBasalSafetyMultiplier: 4,
            autosensMax: 1.2,
            autosensMin: 0.7,
            highTemptargetRaisesSensitivity: highTemptargetRaisesSensitivity,
            halfBasalExerciseTarget: 160,
            enableUAM: true,
            enableSMBWithCOB: smbWithCOB,
            enableSMBWithTemptarget: smbWithTemptarget,
            enableSMBAlways: smbAlways,
            enableSMBAfterCarbs: smbAfterCarbs,
            maxSMBBasalMinutes: 30,
            maxUAMSMBBasalMinutes: 30,
            smbInterval: 3,
            bolusIncrement: bolusIncrement,
            curve: .rapidActing,
            carbsReqThreshold: 1,
            carbRatios: CarbRatios(units: .grams, schedule: [CarbRatioEntry(start: "00:00:00", offset: 0, ratio: 10)]),
            isfProfile: InsulinSensitivities(
                units: .mgdL, userPreferredUnits: .mgdL,
                sensitivities: [InsulinSensitivityEntry(sensitivity: 50, offset: 0, start: "00:00:00")]
            ),
            maxDailyBasal: 1,
            maxBasal: 3,
            minBG: minBG,
            maxBG: maxBG,
            temptargetSet: temptargetSet,
            bgTargets: BGTargets(
                units: .mgdL, userPreferredUnits: .mgdL,
                targets: [BGTargetEntry(low: 100, high: 100, start: "00:00:00", offset: 0)]
            ),
            thresholdSetting: 65,
            sens: sens,
            carbRatio: 10,
            currentBasal: currentBasal,
            iaps: OrefSettings(),
            dynamicVariables: dynamicVariables
        )
    }

    var glucoseRecords: [OrefGlucoseRecord] {
        glucose.enumerated().map { index, value in
            OrefGlucoseRecord(
                date: nowMs - 60000 - index * 300_000, dateString: nil, sgv: value, glucose: value, type: "sgv", noise: nil
            )
        }
    }

    var iobEntries: [IOBEntry] {
        let lastBolus = lastBolusMinutesAgo.map { UInt64(Double(nowMs) - $0 * 60000) }
        return (0 ..< 48).map { tick in
            let decay = Decimal(Double(48 - tick) / 48)
            return IOBEntry(
                iob: iob * decay,
                activity: activity * decay,
                basaliob: 0,
                bolusiob: iob * decay,
                netbasalinsulin: 0,
                bolusinsulin: iob,
                iobWithZeroTemp: IOBEntry.WithZeroTemp(
                    iob: iob * decay, activity: activity * decay / 2, basaliob: 0, bolusiob: iob * decay,
                    netbasalinsulin: 0, bolusinsulin: iob, time: clock
                ),
                lastBolusTime: tick == 0 ? lastBolus : nil,
                lastTemp: nil,
                time: clock.addingTimeInterval(Double(tick) * 300)
            )
        }
    }

    var inputs: BoostCycleInputs {
        BoostCycleInputs(
            profile: profile,
            glucose: glucoseRecords,
            pumpHistory: pumpHistory,
            currentTemp: TempBasal(duration: 0, rate: 0, temp: .absolute, timestamp: clock),
            iob: iobEntries,
            autosens: autosensRatio.map { Autosens(ratio: $0, newisf: nil) },
            meal: RecentCarbs(
                carbs: carbs ?? mealCOB, nsCarbs: 0, bwCarbs: 0, journalCarbs: 0, mealCOB: mealCOB,
                maxDeviation: 0, minDeviation: 0, slopeFromMaxDeviation: 0, slopeFromMinDeviation: 0,
                allDeviations: [], lastCarbTime: (carbs ?? mealCOB) > 0 ? Double(nowMs - 30 * 60000) : nil, bwFound: false
            ),
            microBolusAllowed: true,
            pumpSettings: PumpSettings(insulinActionCurve: 6, maxBolus: maxBolus, maxBasal: 3),
            overrideKey: overrideKey,
            autoISFActive: autoISFActive,
            steps: steps,
            lastStepRead: lastStepRead,
            clock: clock,
            timeZone: BoostFixture.utc
        )
    }

    func smb(_ units: Decimal, minutesAgo: Double) -> PumpHistoryEvent {
        PumpHistoryEvent(
            id: "smb-\(minutesAgo)", type: .bolus, timestamp: clock.addingTimeInterval(-minutesAgo * 60),
            amount: units, isSMB: true
        )
    }

    func bolus(_ units: Decimal, minutesAgo: Double) -> PumpHistoryEvent {
        PumpHistoryEvent(
            id: "bolus-\(minutesAgo)", type: .bolus, timestamp: clock.addingTimeInterval(-minutesAgo * 60),
            amount: units, isSMB: false
        )
    }

    func event(_ type: EventType, minutesAgo: Double) -> PumpHistoryEvent {
        PumpHistoryEvent(id: "\(type)-\(minutesAgo)", type: type, timestamp: clock.addingTimeInterval(-minutesAgo * 60))
    }

    /// Local noon-based clock at `hour`:`minute` UTC on the fixture day.
    static func at(hour: Int, minute: Int = 0) -> Date {
        Date(timeIntervalSince1970: 1_781_481_600 + Double(hour * 3600 + minute * 60))
    }
}
