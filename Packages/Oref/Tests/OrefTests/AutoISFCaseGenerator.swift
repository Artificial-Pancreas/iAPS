import Foundation
import OrefCore
import OrefIAPS
import OrefModels

/// Synthetic Auto ISF inputs: the profile, pump history and clock of a generated IOB case (`IOBCaseGenerator`)
/// with the Auto ISF settings across their ranges (the switches off as well), temp targets low and high,
/// overrides as the app builds them (`DynamicStateManager`: with or without their own Auto ISF settings, those
/// from a stored record with fields missing), the exercise settings, manual boluses that start B30, the IOB of
/// the history (sometimes set next to the SMB limit), and glucose of a shape that drives each part of the ratio:
/// flat, rising or falling, accelerating or decelerating, after a meal, with noise, at 5 or 1 minutes (the
/// 1-minute readings of the last hour as `glucose_fast`), with gaps, or only a few readings.
///
/// Some cases have what the app does not send, each named where it is made: an override's Auto ISF settings
/// marked as in use without an override, no IOB entries, no readings, readings out of order.
struct AutoISFCaseGenerator {
    let timeZone: TimeZone
    private let iobCases: IOBCaseGenerator

    init(timeZone: TimeZone) {
        self.timeZone = timeZone
        iobCases = IOBCaseGenerator(timeZone: timeZone)
    }

    func make(seed: UInt64) -> AutoISFCase {
        var rng = SeededGenerator(seed: seed &+ 0xA15F_0000_0000)
        let base = iobCases.make(seed: seed)
        var profile = base.profile
        let clock = base.clock

        profile.outUnits = rng.chance(0.4) ? .mmolL : .mgdL
        profile.maxIOB = rng.pick([0, 1.5, 3, 3, 5, 8, 12])
        profile.maxSMBBasalMinutes = rng.pick([30, 30, 45, 60, 90, 120])
        profile.maxUAMSMBBasalMinutes = rng.pick([30, 30, 45, 60, 90, 120])
        profile.smbDeliveryRatio = rng.pick([0.5, 0.5, 0.6, 0.7, 1])
        profile.iaps = Self.settings(&rng, closedLoop: rng.chance(0.8), nightTime: profile.iaps.nightTime)

        // the target: as set, a low temp target (eating soon, B30) or a high one (exercise)
        profile.highTemptargetRaisesSensitivity = rng.chance(0.3)
        profile.exerciseMode = rng.chance(0.2)
        profile.temptargetSet = nil
        profile.minBG = rng.pick([90, 95, 100, 100, 105, 110, 120])
        switch Int.random(in: 0 ..< 20, using: &rng) {
        case 0 ..< 4:
            profile.temptargetSet = true
            profile.minBG = rng.pick([70, 80, 85, 90, 95, 99])
        case 4 ..< 8:
            profile.temptargetSet = true
            profile.minBG = rng.pick([110, 117, 118, 120, 140, 160])
        default:
            break
        }
        profile.maxBG = profile.minBG
        profile.dynamicVariables = Self.dynamicVariables(&rng, profile: profile)
        let variables = profile.dynamicVariables
        let lowTarget = profile.temptargetSet == true && profile.minBG < 100
            || variables.useOverride && variables.overrideTarget > 6 && variables.overrideTarget < 100
        if lowTarget, rng.chance(0.7) {
            profile.iaps.use_B30 = true
        }

        var autosens: Autosens?
        if !rng.chance(0.06) {
            autosens = Autosens(
                ratio: rng.pick("0.7 0.8 0.9 1 1 1 1.1 1.2 1.3"),
                newisf: rng.chance(0.5) ? rng.pick("40 55") : nil,
                timestamp: rng.chance(0.5) ? clock.addingTimeInterval(-600) : nil
            )
        }

        var pumpHistory = base.pumpHistory
        Self.addManualBoluses(&rng, chance: profile.iaps.use_B30 ? 0.85 : 0.5, clock: clock, into: &pumpHistory)

        var (glucose, glucoseFast) = Self.glucose(&rng, clock: clock)
        if rng.chance(0.01) {
            // not from the app: no readings
            glucose = []
            glucoseFast = nil
        }
        let iob = Self.iob(&rng, profile: profile, pumpHistory: pumpHistory, autosens: autosens, clock: clock, timeZone: timeZone)

        return AutoISFCase(
            profile: profile,
            glucose: glucose,
            glucoseFast: glucoseFast,
            iob: iob,
            autosens: autosens,
            pumpHistory: pumpHistory,
            clock: clock
        )
    }

    // MARK: Settings

    /// Auto ISF settings as the editor stores them: no bounds, typical values and the edges.
    static func settings(_ rng: inout SeededGenerator, closedLoop: Bool, nightTime: NightTimeConfiguration) -> OrefSettings {
        let values = autoISF(&rng, id: "settings")
        return OrefSettings(
            closedLoop: closedLoop,
            noCarbs: rng.chance(0.05),
            // the app runs the stage only with Auto ISF on; off as a middleware sets it
            autoisf: !rng.chance(0.08),
            autocr: values.autocr,
            smbDeliveryRatioBGrange: values.smbDeliveryRatioBGrange,
            smbDeliveryRatioMin: values.smbDeliveryRatioMin,
            smbDeliveryRatioMax: values.smbDeliveryRatioMax,
            autoISFhourlyChange: values.autoISFhourlyChange,
            higherISFrangeWeight: values.higherISFrangeWeight,
            lowerISFrangeWeight: values.lowerISFrangeWeight,
            postMealISFweight: values.postMealISFweight,
            enableBGacceleration: values.enableBGacceleration,
            bgAccelISFweight: values.bgAccelISFweight,
            bgBrakeISFweight: values.bgBrakeISFweight,
            iobThresholdPercent: values.iobThresholdPercent,
            autoisf_max: values.autoisf_max,
            autoisf_min: values.autoisf_min,
            use_B30: values.use_B30,
            iTime_Start_Bolus: values.iTime_Start_Bolus,
            b30targetLevel: values.b30targetLevel,
            b30upperLimit: values.b30upperLimit,
            b30upperdelta: values.b30upperdelta,
            b30factor: values.b30factor,
            b30_duration: values.b30_duration,
            nightTime: rng.chance(0.5) ? ProfileCaseGenerator.nightTime(&rng) : nightTime
        )
    }

    static func autoISF(_ rng: inout SeededGenerator, id: String) -> AutoISFsettings {
        AutoISFsettings(
            autoisf: true,
            autocr: rng.chance(0.3),
            // stored in mg/dL: 5 and 9 are ranges entered as 0.3 and 0.5 mmol/L
            smbDeliveryRatioBGrange: rng.pick("0 0 0 20 40 60 90 120 5 9"),
            smbDeliveryRatioMin: rng.pick("0.5 0.5 0.4 0.6 0.3"),
            smbDeliveryRatioMax: rng.pick("0.5 0.6 0.8 1 0.4"),
            autoISFhourlyChange: rng.pick("1 1 0 0.5 1.5 2 0.6"),
            higherISFrangeWeight: rng.pick("0 0.1 0.2 0.3 0.5"),
            lowerISFrangeWeight: rng.pick("0 0.1 0.2 0.5 0.8"),
            postMealISFweight: rng.pick("0 0.01 0.02 0.05 0.1"),
            enableBGacceleration: !rng.chance(0.2),
            bgAccelISFweight: rng.pick("0 0.05 0.1 0.15 0.2 0.5"),
            bgBrakeISFweight: rng.pick("0 0.1 0.1 0.15 0.2 0.35 0.7 1"),
            iobThresholdPercent: rng.pick("100 100 100 50 70 80 30 0 120"),
            autoisf_max: rng.pick("1.2 1.5 2 3 1 1.3"),
            // the editor has no bounds: a minimum above the maximum is possible
            autoisf_min: rng.pick("0.8 0.7 0.5 1 0.9 1.3"),
            use_B30: rng.chance(0.4),
            iTime_Start_Bolus: rng.pick("1 1.5 1.5 2 3"),
            iTime_target: rng.pick("90 80"),
            b30targetLevel: rng.pick("80 90 100 100 110"),
            b30upperLimit: rng.pick("130 140 150"),
            b30upperdelta: rng.pick("5 8 10"),
            b30factor: rng.pick("3 5 8"),
            b30_duration: rng.pick("20 30 30 45"),
            ketoProtect: rng.chance(0.3),
            variableKetoProtect: rng.chance(0.3),
            ketoProtectBasalPercent: rng.pick("20 30"),
            ketoProtectAbsolut: rng.chance(0.3),
            ketoProtectBasalAbsolut: rng.pick("0 0.2"),
            id: id,
            nightTime: ProfileCaseGenerator.nightTime(&rng)
        )
    }

    /// An override's Auto ISF settings read from a stored record without the newer fields: the missing numbers
    /// are 0, B30's the app's own defaults.
    static func recordWithoutFields(_ rng: inout SeededGenerator) -> AutoISFsettings {
        AutoISFsettings(
            autoisf: rng.chance(0.8), autocr: false, smbDeliveryRatioBGrange: 0, smbDeliveryRatioMin: 0,
            smbDeliveryRatioMax: 0, autoISFhourlyChange: 0, higherISFrangeWeight: 0, lowerISFrangeWeight: 0,
            postMealISFweight: 0, enableBGacceleration: rng.chance(0.5), bgAccelISFweight: 0, bgBrakeISFweight: 0,
            iobThresholdPercent: 0, autoisf_max: 0, autoisf_min: 0, use_B30: rng.chance(0.3), iTime_Start_Bolus: 1.5,
            b30targetLevel: 80, b30upperLimit: 140, b30upperdelta: 8, b30factor: 5, b30_duration: 30,
            ketoProtect: false, variableKetoProtect: false, ketoProtectBasalPercent: 0, ketoProtectAbsolut: false,
            ketoProtectBasalAbsolut: 0.2, id: "record", nightTime: .default
        )
    }

    // MARK: Overrides

    /// Without an override, or with one as `DynamicStateManager` describes it.
    static func dynamicVariables(_ rng: inout SeededGenerator, profile: Profile) -> DynamicVariables {
        var variables = ProfileCase.neutralDynamicVariables
        variables.smbMinutes = Decimal(profile.maxSMBBasalMinutes)
        variables.uamMinutes = Decimal(profile.maxUAMSMBBasalMinutes)
        variables.maxIOB = Decimal(profile.maxIOB)
        // the app's settings without an override's: its defaults
        variables.autoISFoverrides = AutoISFsettings(id: "default")
        // a percentage temp target with its half basal target
        variables.isEnabled = profile.temptargetSet == true && profile.minBG > 100 && rng.chance(0.4)
        variables.presetActive = variables.isEnabled

        guard rng.chance(0.4) else {
            if rng.chance(0.03) {
                // not from the app: an override's Auto ISF settings in use without an override
                variables.aisfOverridden = true
                variables.autoISFoverrides = autoISF(&rng, id: "orphan")
            }
            return variables
        }
        variables.useOverride = true
        variables.overridePercentage = rng.pick("100 80 120 150 50")
        variables.unlimited = rng.chance(0.5)
        variables.duration = variables.unlimited ? 0 : rng.pick("30 60 120")
        // 0: none; 6: the lowest the editor offers
        variables.overrideTarget = rng.pick("0 0 0 6 80 90 100 120 140")
        variables.smbIsOff = rng.chance(0.1)
        variables.advancedSettings = rng.chance(0.3)
        if variables.advancedSettings {
            variables.smbMinutes = rng.pick("15 30 45 60 90")
            variables.uamMinutes = rng.pick("15 30 45 60 90")
            variables.overrideMaxIOB = rng.chance(0.3)
            if variables.overrideMaxIOB {
                variables.maxIOB = rng.pick("2 4 6")
            }
        }
        variables.isfAndCr = rng.chance(0.5)
        variables.isf = rng.chance(0.8)
        variables.cr = rng.chance(0.8)
        variables.basal = rng.chance(0.8)
        if rng.chance(0.5) {
            variables.aisfOverridden = true
            switch Int.random(in: 0 ..< 10, using: &rng) {
            case 0:
                // the override's record is missing: the app's defaults (Auto ISF off)
                variables.autoISFoverrides = AutoISFsettings(id: "default")
            case 1:
                variables.autoISFoverrides = recordWithoutFields(&rng)
            default:
                variables.autoISFoverrides = autoISF(&rng, id: "override")
                variables.autoISFoverrides.autoisf = !rng.chance(0.1)
            }
        }
        return variables
    }

    // MARK: Pump history

    /// Sometimes a manual bolus (a B30 start) in the last 45 minutes, sometimes with SMBs after it; newest first.
    static func addManualBoluses(
        _ rng: inout SeededGenerator,
        chance: Double,
        clock: Date,
        into history: inout [PumpHistoryEvent]
    ) {
        guard rng.chance(chance) else { return }
        func insert(_ event: PumpHistoryEvent) {
            let index = history.firstIndex { $0.timestamp < event.timestamp } ?? history.count
            history.insert(event, at: index)
        }
        let minutes = rng.pick([1.0, 2, 5, 10, 19.5, 20, 29, 30, 30.04, 31, 45])
        insert(PumpHistoryEvent(
            id: "b30-bolus", type: .bolus, timestamp: clock.addingTimeInterval(-minutes * 60), isMutable: false,
            amount: rng.pick("0.5 1 1.5 2 3 5"), duration: 1, isSMB: false, isExternal: rng.chance(0.15)
        ))
        if rng.chance(0.3) {
            for index in 0 ..< rng.pick([1, 2, 3]) {
                let age = minutes - Double(index + 1) * 3
                guard age > 0 else { break }
                insert(PumpHistoryEvent(
                    id: "b30-smb-\(index)", type: .bolus, timestamp: clock.addingTimeInterval(-age * 60), isMutable: false,
                    amount: rng.pick("0.1 0.3 2"), duration: 1, isSMB: true, isExternal: false
                ))
            }
        }
    }

    // MARK: IOB

    /// The IOB of the history; sometimes the current IOB set next to the SMB limit of the case.
    static func iob(
        _ rng: inout SeededGenerator,
        profile: Profile,
        pumpHistory: [PumpHistoryEvent],
        autosens: Autosens?,
        clock: Date,
        timeZone: TimeZone
    ) -> [IOBEntry] {
        if rng.chance(0.03) {
            // not from the app: no entries
            return []
        }
        var entries = (try? IAPSAlgorithm.iob(
            profile: profile, pumpHistory: pumpHistory, autosens: autosens, clock: clock, timeZone: timeZone
        )) ?? []
        if entries.isEmpty {
            entries = [entry(iob: 0, at: clock)]
        }
        if rng.chance(0.6) {
            let variables = profile.dynamicVariables
            let threshold = variables.aisfOverridden ? variables.autoISFoverrides.iobThresholdPercent : profile.iaps
                .iobThresholdPercent
            let limit = (profile.maxIOB * threshold.double / 100 * 10).roundHalfUp / 10
            let fraction = rng.pick([-0.5, 0, 0.5, 0.8, 0.9, 0.95, 0.99, 1, 1.1, 1.5])
            let value = (max(limit, 0.5) * fraction * 100).rounded() / 100
            let first = entries[0]
            entries[0] = IOBEntry(
                iob: value.decimal, activity: first.activity, basaliob: first.basaliob, bolusiob: first.bolusiob,
                netbasalinsulin: first.netbasalinsulin, bolusinsulin: first.bolusinsulin,
                iobWithZeroTemp: first.iobWithZeroTemp, lastBolusTime: first.lastBolusTime, lastTemp: first.lastTemp,
                time: first.time
            )
        }
        return entries
    }

    static func entry(iob: Decimal, at date: Date) -> IOBEntry {
        IOBEntry(
            iob: iob, activity: 0, basaliob: 0, bolusiob: iob, netbasalinsulin: 0, bolusinsulin: 0,
            iobWithZeroTemp: nil, lastBolusTime: nil, lastTemp: nil, time: date
        )
    }

    // MARK: Glucose

    /// The 5-minute readings (thinned to 4.5 minutes, as `glucose`) and, for a 1-minute CGM with the setting on,
    /// the 1-minute readings of the last hour without fingersticks and error codes (as `glucose_fast`).
    static func glucose(_ rng: inout SeededGenerator, clock: Date) -> ([OrefGlucoseRecord], [OrefGlucoseRecord]?) {
        let oneMinute = rng.chance(0.35)
        // seconds before the clock of the newest reading (negative: ahead of it)
        let newest: Double = switch Int.random(in: 0 ..< 20, using: &rng) {
        case 0: 0
        case 1: -Double(Int.random(in: 1 ... 120, using: &rng))
        case 2: Double(Int.random(in: 300 ... 700, using: &rng))
        default: Double(Int.random(in: 0 ..< 300, using: &rng))
        }
        // minutes of history: a day, or only the last minutes (a new sensor)
        let span: Double = rng.chance(0.12) ? rng.pick([0, 1, 4, 6, 9, 12, 16, 22, 35]) : 24 * 60
        let trace = Trace(&rng)

        // ages in minutes, newest first
        var ages: [Double] = []
        var age = 0.0
        var gap = rng.chance(0.15)
            ? (start: Double(Int.random(in: 4 ... 45, using: &rng)), length: Double(Int.random(in: 9 ... 25, using: &rng)))
            : nil
        while age <= span {
            ages.append(age)
            var step = oneMinute ? 1 + Double(Int.random(in: -3 ... 3, using: &rng)) / 60 : 5 + Double(
                Int.random(in: -15 ... 15, using: &rng)
            ) / 60
            if let open = gap, age >= open.start {
                step += open.length
                gap = nil
            }
            age += step
        }

        var readings = ages.map { age in
            (age: age, glucose: trace.value(at: age, &rng), type: "sgv")
        }
        if rng.chance(0.03), readings.count > 2 {
            // a fingerstick, close to the trace
            let index = Int.random(in: 1 ..< readings.count, using: &rng)
            readings[index].type = "Manual"
            readings[index].glucose += Int.random(in: -10 ... 10, using: &rng)
        }
        if rng.chance(0.03), readings.count > 2 {
            // an error code the app passes through
            readings[Int.random(in: 1 ..< readings.count, using: &rng)].glucose = rng.pick([38, 5, 12, 39])
        }
        if rng.chance(0.01), !readings.isEmpty {
            readings[0].glucose = rng.pick([38, 12])
        }

        func record(_ reading: (age: Double, glucose: Int, type: String)) -> OrefGlucoseRecord {
            MealCase.reading(
                at: clock.addingTimeInterval(-newest - reading.age * 60),
                glucose: reading.glucose,
                type: reading.type
            )
        }

        // as the app thins them: the newest, then each at least 4.5 minutes older than the last kept
        var kept: [(age: Double, glucose: Int, type: String)] = []
        for reading in readings where kept.last.map({ reading.age - $0.age >= 4.5 }) ?? true {
            kept.append(reading)
        }
        var glucose = kept.map(record)
        if rng.chance(0.02), glucose.count > 3 {
            // not from the app: two readings out of order
            let index = Int.random(in: 1 ..< glucose.count - 1, using: &rng)
            glucose.swapAt(index, index + 1)
        }

        guard oneMinute, rng.chance(0.7) else { return (glucose, nil) }
        let fast = readings
            .prefix { $0.age <= 60 }
            .filter { $0.type == "sgv" && $0.glucose > 39 }
            .map(record)
        return (glucose, fast)
    }

    /// A glucose trace by minutes before the newest reading: a level, a slow wave, a line and a parabola over
    /// the last minutes (held beyond them), a rise after a meal, and noise.
    struct Trace {
        let level: Double
        let wave: Double
        let period: Double
        let phase: Double
        /// mg/dL per minute towards the newest reading (positive: rising)
        let slope: Double
        /// mg/dL per minute² (positive: the rise accelerating, or the fall slowing)
        let curvature: Double
        /// minutes the line and parabola reach back
        let horizon: Double
        let meal: (age: Double, rise: Double)?
        let noise: Double

        init(_ rng: inout SeededGenerator) {
            level = Double(Int.random(in: 60 ... 260, using: &rng))
            wave = rng.chance(0.5) ? Double.random(in: 0 ... 40, using: &rng) : 0
            period = Double.random(in: 3 ... 9, using: &rng) * 60
            phase = Double.random(in: 0 ..< 2 * .pi, using: &rng)
            let flat = rng.chance(0.25)
            slope = flat ? 0 : rng.pick([-3, -2, -1.5, -1, -0.5, -0.2, 0, 0.2, 0.5, 1, 1.5, 2, 3])
            curvature = flat ? 0 : rng.pick([-0.06, -0.04, -0.02, -0.01, 0, 0, 0.01, 0.02, 0.04, 0.06])
            horizon = rng.pick([30.0, 45, 60, 90])
            meal = rng.chance(0.25)
                ? (Double(Int.random(in: 20 ... 150, using: &rng)), Double(Int.random(in: 30 ... 120, using: &rng)))
                : nil
            noise = rng.pick([0, 0, 0, 0.5, 1, 2, 4])
        }

        func value(at age: Double, _ rng: inout SeededGenerator) -> Int {
            let recent = min(age, horizon)
            var value = level + wave * sin(2 * .pi * age / period + phase) - slope * recent + curvature * recent * recent
            if let meal, meal.age > age {
                let x = (meal.age - age) / 45
                value += meal.rise * x * exp(1 - x)
            }
            if noise > 0 {
                value += Double.random(in: -noise ... noise, using: &rng)
            }
            return Int(min(400, max(40, value)).rounded())
        }
    }
}
