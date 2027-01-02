import Foundation
import OrefModels

/// SplitMix64: a small seeded generator, so the sweep is the same on every run.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed &+ 0x9E37_79B9_7F4A_7C15
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49FB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func chance(_ probability: Double) -> Bool {
        Double.random(in: 0 ..< 1, using: &self) < probability
    }

    mutating func pick<T>(_ values: [T]) -> T {
        values[Int.random(in: 0 ..< values.count, using: &self)]
    }

    /// One of the space-separated decimal numbers.
    mutating func pick(_ values: String) -> Decimal {
        pick(DecimalLists.shared.list(values))
    }
}

/// Parsed number lists, kept so that a sweep does not parse the same text thousands of times.
private final class DecimalLists: @unchecked Sendable {
    static let shared = DecimalLists()
    private let lock = NSLock()
    private var lists: [String: [Decimal]] = [:]

    func list(_ text: String) -> [Decimal] {
        lock.lock()
        defer { lock.unlock() }
        if let list = lists[text] { return list }
        let list = text.split(separator: " ").map { dec(String($0)) }
        lists[text] = list
        return list
    }
}

private let posix = Locale(identifier: "en_US_POSIX")

func dec(_ text: String) -> Decimal {
    Decimal(string: text, locale: posix)!
}

/// Synthetic inputs: ordinary ones, edge values and inputs that must fail. Only inputs both implementations
/// treat alike: numbers within `IAPSAlgorithm.inputMagnitudeLimit`, carb ratios in grams.
struct ProfileCaseGenerator {
    let timeZone: TimeZone
    private let calendar: Calendar
    /// 4 ordinary days, then the days around the zone's DST changes (if it has any)
    private let days: [Date]

    init(timeZone: TimeZone) {
        self.timeZone = timeZone
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        self.calendar = calendar
        days = Self.interestingDays(in: timeZone)
    }

    func make(seed: UInt64) -> ProfileCase {
        var rng = SeededGenerator(seed: seed)
        var input = ProfileCase()

        input.basalProfile = Self.basalProfile(&rng)
        input.bgTargets = Self.bgTargets(&rng)
        input.isf = Self.isf(&rng)
        input.carbRatios = Self.carbRatios(&rng)
        input.pumpSettings = PumpSettings(
            insulinActionCurve: rng.chance(0.06) ? rng.pick("0 0.5 1 1.0000001 -3") : rng.pick("1.5 3 5 6 6.5 7.25 10"),
            maxBolus: rng.pick("0 5 10 12.5"),
            maxBasal: rng.chance(0.06) ? rng.pick("0 0.05 0.0999999 -1") : rng.pick("0.1 0.5 2 3.5 10 35")
        )
        input.model = rng.pick(["", "\"\"", "\"723\"", "Dash", "\"Omni\"pod\"", "554"])
        input.preferences = Self.preferences(&rng)
        input.settings = Self.settings(&rng)
        input.dynamicVariables = Self.dynamicVariables(&rng)
        if rng.chance(0.4) {
            input.autotune = Self.autotune(&rng, base: input)
        }
        input.onlyAutotuneBasals = rng.chance(0.4)

        // the clock: every schedule boundary of this case is a candidate, on ordinary and DST-change days
        var boundaries = [0, 1, 1439, 720]
        boundaries += input.basalProfile.map(\.minutes)
        boundaries += input.bgTargets.targets.map(\.offset)
        boundaries += input.isf.sensitivities.map(\.offset)
        boundaries += input.carbRatios.schedule.map(\.offset)
        boundaries += (input.autotune?.basalProfile ?? []).map(\.minutes)
        boundaries += (input.autotune?.isfProfile.sensitivities ?? []).map(\.offset)
        input.clock = clock(&rng, boundaries: boundaries)
        if rng.chance(0.5) {
            input.clock = Self.awkward(&rng, input.clock)
        }

        input.tempTargets = Self.tempTargets(&rng, clock: input.clock)
        return input
    }

    // MARK: Clock

    static func interestingDays(in timeZone: TimeZone) -> [Date] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var days = [
            calendar.date(from: DateComponents(year: 2026, month: 1, day: 15, hour: 12))!,
            calendar.date(from: DateComponents(year: 2026, month: 7, day: 31, hour: 12))!,
            calendar.date(from: DateComponents(year: 2028, month: 2, day: 29, hour: 12))!,
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 12))!
        ]
        // the days the clocks change, and their neighbours
        var cursor = calendar.date(from: DateComponents(year: 2026, month: 1, day: 1))!
        for _ in 0 ..< 2 {
            guard let transition = timeZone.nextDaylightSavingTimeTransition(after: cursor) else { break }
            for hours in [-30.0, -1, 1, 30] {
                days.append(transition.addingTimeInterval(hours * 3600))
            }
            cursor = transition
        }
        return days.map { calendar.startOfDay(for: $0) }
    }

    func clock(_ rng: inout SeededGenerator, boundaries: [Int]) -> Date {
        // DST days get half of the cases
        let startOfDay = rng.chance(0.5) && days.count > 4 ? rng.pick(Array(days.dropFirst(4))) : rng.pick(days)
        let minute = rng.chance(0.6) ? rng.pick(boundaries) : Int.random(in: 0 ..< 1440, using: &rng)
        let seconds = Double(minute * 60) + rng.pick([0, 0, 0, -1, -0.5, 0.5, 1, 30, 59, 59.5])
        if rng.chance(0.5) {
            // that much time after local midnight
            return startOfDay.addingTimeInterval(max(0, seconds))
        }
        // that wall-clock time (differs from the above on a DST-change day)
        let noon = startOfDay.addingTimeInterval(12 * 3600)
        let wallClock = calendar.date(
            bySettingHour: minute / 60, minute: minute % 60, second: 0, of: noon,
            matchingPolicy: .nextTime, repeatedTimePolicy: rng.chance(0.5) ? .first : .last, direction: .backward
        ) ?? calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: noon) ?? noon
        return wallClock.addingTimeInterval(seconds - Double(minute * 60))
    }

    // MARK: Awkward instants

    private static let millisecondText = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    /// The date the app reads back after storing `date` as JSON.
    static func roundTripped(_ date: Date) -> Date {
        try! Date(date.formatted(millisecondText), strategy: millisecondText)
    }

    /// Up to a second later: a fraction no millisecond text holds, a date read back from millisecond text, or
    /// a few steps of the double around a whole millisecond.
    static func awkward(_ rng: inout SeededGenerator, _ date: Date) -> Date {
        switch Int.random(in: 0 ..< 5, using: &rng) {
        case 0: return date.addingTimeInterval(rng.pick([0.0033, 0.004, 0.0009999, 0.1234567, 1.0 / 3, 0.9996, 0.9999999]))
        case 1: return date.addingTimeInterval(Double.random(in: 0 ..< 1, using: &rng))
        case 2: return roundTripped(date.addingTimeInterval(Double.random(in: 0 ..< 1, using: &rng)))
        case 3: return roundTripped(date.addingTimeInterval(Double(Int.random(in: 0 ..< 1000, using: &rng)) / 1000))
        default:
            var seconds = date.timeIntervalSinceReferenceDate.rounded(.down)
                + Double(Int.random(in: 0 ..< 1000, using: &rng)) / 1000
            for _ in 0 ..< Int.random(in: 0 ..< 3, using: &rng) {
                seconds = seconds.nextUp
            }
            for _ in 0 ..< Int.random(in: 0 ..< 3, using: &rng) {
                seconds = seconds.nextDown
            }
            return Date(timeIntervalSinceReferenceDate: seconds)
        }
    }

    /// Within ±2 ms: anywhere, or next to a whole number of milliseconds.
    static func millisecondJitter(_ rng: inout SeededGenerator) -> TimeInterval {
        rng.chance(0.5)
            ? Double.random(in: -0.002 ... 0.002, using: &rng)
            : rng.pick([-0.002, -0.001, 0, 0.001, 0.002]) + rng.pick([0, 0, -0.0000003, 0.0000003, -0.0003, 0.0003])
    }

    // MARK: Schedules

    /// 1…6 offsets in minutes; usually sorted, distinct and starting at 0, sometimes not.
    static func offsets(_ rng: inout SeededGenerator, firstIsZero: Double = 0.9, sorted: Double = 0.8) -> [Int] {
        let count = rng.pick([1, 1, 2, 2, 3, 3, 4, 5])
        var set = Set<Int>()
        if rng.chance(firstIsZero) { set.insert(0) }
        while set.count < count {
            set.insert(rng.chance(0.8) ? 30 * Int.random(in: 1 ..< 48, using: &rng) : Int.random(in: 1 ..< 1440, using: &rng))
        }
        var ordered = set.sorted()
        if rng.chance(0.08) {
            // the same offset twice
            ordered.insert(rng.pick(ordered), at: Int.random(in: 0 ... ordered.count, using: &rng))
        }
        return rng.chance(sorted) ? ordered : ordered.shuffled(using: &rng)
    }

    static func start(_ minutes: Int) -> String {
        String(format: "%02d:%02d:00", minutes / 60, minutes % 60)
    }

    static func basalProfile(_ rng: inout SeededGenerator) -> [BasalProfileEntry] {
        if rng.chance(0.01) { return [] }
        return offsets(&rng).map { minutes in
            let rate: Decimal
            switch Int.random(in: 0 ..< 100, using: &rng) {
            case 0 ..< 3: rate = 0
            // next to the rounding edges, never on one (see `roundsDifferently`)
            case 3 ..< 5: rate = rng.pick(
                    "0.0004 0.00051 0.00049999 0.000001 0.0000011 0.0000001 0.00149 -0.5 -0.00049 -0.00051 " +
                        "0.0099 0.00951 0.01 0.0100001 0.01049"
                )
            case 5 ..< 20: rate = rng.pick(
                    "1.00051 0.50049 2.00351 0.51149 1.005 2.675 0.33351 1.23449 0.1236 8.345 0.00151 0.00249 " +
                        "1.0049999999999999 1.000501 0.500499 35"
                )
            case 20 ..< 30:
                // what the model makes of a rate it decoded earlier: the double's digits, not the short text
                rate = Decimal(floatLiteral: Double(Int.random(in: 1 ... 400, using: &rng)) / 100)
            default: rate = Decimal(Int.random(in: 1 ... 60, using: &rng)) * dec("0.05")
            }
            return BasalProfileEntry(start: start(minutes), minutes: minutes, rate: rate)
        }
    }

    /// Basal rates Swift and JavaScript round differently by design (see `ProfileRoundingEdgeTests`), kept out of
    /// the sweep: a rate on (or within 1e-6 of) a half of the 3rd decimal.
    static func roundsDifferently(_ rate: Decimal) -> Bool {
        var scaled = abs(rate) * 1000
        var whole = Decimal()
        NSDecimalRound(&whole, &scaled, 0, .down)
        return abs(scaled - whole - dec("0.5")) < dec("0.000001")
    }

    static func bgTargets(_ rng: inout SeededGenerator) -> BGTargets {
        let units: GlucoseUnits = rng.chance(0.5) ? .mgdL : .mmolL
        let entries: [BGTargetEntry] = rng.chance(0.01) ? [] : offsets(&rng, firstIsZero: 0.85, sorted: 0.75).map { offset in
            let values = units == .mgdL
                ? "100 90 110 120 80 79 79.5 79.49 80.5 199.5 200 200.5 250 70 19.9 20 5.5 10 0 94.5 101.3 -5"
                : "5.5 5 6 6.1 5.3 4.4 4.41 4.47 11.1 11.14 12.5 1 1.1 1.2 0 7.25 21 100 -1"
            return BGTargetEntry(low: rng.pick(values), high: rng.pick(values), start: start(offset), offset: offset)
        }
        return BGTargets(units: units, userPreferredUnits: rng.chance(0.5) ? .mgdL : .mmolL, targets: entries)
    }

    static func isf(_ rng: inout SeededGenerator, failures: Double = 1) -> InsulinSensitivities {
        let units: GlucoseUnits = rng.chance(0.5) ? .mgdL : .mmolL
        let entries: [InsulinSensitivityEntry] = rng.chance(0.01 * failures) ? [] :
            offsets(&rng, firstIsZero: 1 - 0.05 * failures).map { offset in
                let sensitivity: Decimal = if rng.chance(0.03 * failures) {
                    units == .mgdL ? rng.pick("4.99 4.9999999 0 -10 1") : rng.pick("0.27 0.2777 0 0.1 -2")
                } else {
                    units == .mgdL
                        ? rng.pick("5 5.01 18 36 45.5 50 72.3 99.9 100 150 250.25 400")
                        : rng.pick("0.28 0.3 1 2.5 2.8 5.3 3.3 4.1 6.1 7.7 10 1.1 0.7")
                }
                return InsulinSensitivityEntry(sensitivity: sensitivity, offset: offset, start: start(offset))
            }
        return InsulinSensitivities(
            units: units,
            userPreferredUnits: rng.chance(0.5) ? .mgdL : .mmolL,
            sensitivities: entries
        )
    }

    static func carbRatios(_ rng: inout SeededGenerator) -> CarbRatios {
        let entries: [CarbRatioEntry] = rng.chance(0.01) ? [] : offsets(&rng, firstIsZero: 0.85, sorted: 0.75).map { offset in
            let ratio = rng.chance(0.04)
                ? rng.pick("0 0 -4 0.0001")
                : rng.pick("10 12 8.5 3 2.9 150 151 7 1.5 0.7 13 9.75 4.8 0.5 2 1 24")
            return CarbRatioEntry(start: rng.chance(0.02) ? "" : start(offset), offset: offset, ratio: ratio)
        }
        return CarbRatios(units: .grams, schedule: entries)
    }

    // MARK: Temp targets

    static func tempTargets(_ rng: inout SeededGenerator, clock: Date) -> [TempTarget] {
        let count = rng.pick([0, 0, 0, 1, 1, 1, 2, 2, 3, 4])
        var result: [TempTarget] = []
        for index in 0 ..< count {
            let duration: Decimal = rng.pick("0 0 5 10 30 60 60 120 0.5 59.99 0.0001 0.00001 1440")
            let age: TimeInterval // seconds before the clock (negative: in the future)
            switch Int.random(in: 0 ..< 13, using: &rng) {
            case 10: age = millisecondJitter(&rng) // starts within 2 ms of the clock
            case 11,
                 12: age = JSDouble(duration) * 60 + millisecondJitter(&rng) // expires within 2 ms of the clock
            case 0: age = 0
            case 1: age = (JSDouble(duration) * 60).rounded() // expires exactly now
            case 2: age = (JSDouble(duration) * 60).rounded() - rng.pick([1, 0.5]) // expires in a moment
            case 3: age = (JSDouble(duration) * 60).rounded() + 1 // just expired
            case 4: age = -rng.pick([0.5, 1, 600, 3600]) // not started yet
            case 5: age = result.last.map { clock.timeIntervalSince($0.createdAt) } ?? 60 // same instant as another
            default: age = rng.pick([1, 60, 600, 1800, 3599.5, 3600, 7200, 86400])
            }
            let values = "100 120 80 79 150 199.6 200.5 250 5.5 19.9 20 6.7 110.5 0"
            var createdAt = clock.addingTimeInterval(-age)
            if rng.chance(0.5) {
                createdAt = roundTripped(createdAt)
            }
            result.append(TempTarget(
                id: "temp-\(index)",
                name: rng.chance(0.5) ? "name" : nil,
                createdAt: createdAt,
                targetTop: rng.chance(0.08) ? nil : rng.pick(values),
                targetBottom: rng.chance(0.08) ? nil : rng.pick(values),
                duration: duration,
                enteredBy: rng.chance(0.5) ? "iAPS" : nil,
                reason: rng.chance(0.5) ? "reason" : nil
            ))
        }
        return result.shuffled(using: &rng)
    }

    private static func JSDouble(_ value: Decimal) -> Double {
        Double(value.description)!
    }

    // MARK: Preferences, settings, overrides

    static func preferences(_ rng: inout SeededGenerator) -> Preferences {
        var p = Preferences()
        guard rng.chance(0.85) else { return p }
        p.maxIOB = rng.pick("0 3.5 9 12.25 -1")
        p.maxDailySafetyMultiplier = rng.pick("3 2.5 4")
        p.currentBasalSafetyMultiplier = rng.pick("4 5 3.3")
        p.autosensMax = rng.pick("1.2 1.3 1.05 2")
        p.autosensMin = rng.pick("0.7 0.8 0.5")
        p.smbDeliveryRatio = rng.pick("0.5 0.65 0.33333333333333333333333 1")
        p.rewindResetsAutosens = rng.chance(0.5)
        p.highTemptargetRaisesSensitivity = rng.chance(0.5)
        p.lowTemptargetLowersSensitivity = rng.chance(0.5)
        p.sensitivityRaisesTarget = rng.chance(0.5)
        p.resistanceLowersTarget = rng.chance(0.5)
        p.advTargetAdjustments = rng.chance(0.5)
        p.exerciseMode = rng.chance(0.5)
        p.halfBasalExerciseTarget = rng.pick("160 140 120.5 0.1 123456.789123456789123456789 0.30000000000000004")
        p.maxCOB = rng.pick("120 90 200.5")
        p.wideBGTargetRange = rng.chance(0.5)
        p.skipNeutralTemps = rng.chance(0.5)
        p.unsuspendIfNoTemp = rng.chance(0.5)
        p.min5mCarbimpact = rng.pick("8 3 12.5")
        p.autotuneISFAdjustmentFraction = rng.pick("1 0.5 0.75")
        p.remainingCarbsFraction = rng.pick("1 0.7")
        p.remainingCarbsCap = rng.pick("90 60")
        p.enableUAM = rng.chance(0.5)
        p.a52RiskEnable = rng.chance(0.5)
        p.enableSMBWithCOB = rng.chance(0.5)
        p.enableSMBWithTemptarget = rng.chance(0.5)
        p.enableSMBAlways = rng.chance(0.5)
        p.enableSMBAfterCarbs = rng.chance(0.5)
        p.allowSMBWithHighTemptarget = rng.chance(0.5)
        p.maxSMBBasalMinutes = rng.pick("30 60 90.5")
        p.maxUAMSMBBasalMinutes = rng.pick("30 75 120")
        p.smbInterval = rng.pick("3 1 5 2.5 0.1 0.333333333333333333333333333")
        p.bolusIncrement = rng.pick("0.1 0.05 0.025")
        p.curve = rng.pick(InsulinCurve.allCases)
        p.useCustomPeakTime = rng.chance(0.5)
        p.insulinPeakTime = rng.pick("75 55 34 35 35.5 49 50 62.5 100 101 119.9 120 121 200 0 -10")
        p.carbsReqThreshold = rng.pick("1 2 0.5")
        p.noisyCGMTargetMultiplier = rng.pick("1.3 1.1 1")
        p.suspendZerosIOB = rng.chance(0.5)
        p.timestamp = rng.chance(0.5) ? Date(timeIntervalSince1970: 1_760_000_000) : nil
        p.maxDeltaBGthreshold = rng.pick("0.3 0.2 0.4")
        p.adjustmentFactor = rng.pick("0.5 1 0.8 1.1")
        p.sigmoid = rng.chance(0.5)
        p.enableDynamicCR = rng.chance(0.5)
        p.useNewFormula = rng.chance(0.5)
        p.useWeightedAverage = rng.chance(0.5)
        p.weightPercentage = rng.pick("0.65 0.35 1")
        p.enableSMB_high_bg = rng.chance(0.5)
        p.enableSMB_high_bg_target = rng.pick("110 140 99.5")
        p.threshold_setting = rng.pick("65 60 70 80.5")
        p.updateInterval = rng.pick("20 10")
        // drawn from a copy: every other value stays the one of its seed
        var added = rng
        p.maxMealAbsorptionTime = added.pick("6 6 6 3 12 4.5 8 0 2.99 20")
        p.cobApplyCurrentDeviation = added.chance(0.5)
        return p
    }

    static let awkward = "0 1 0.1 0.3 0.30000000000000004 0.33333333333333333333333333333333333333 41.666666666666666666667 " +
        "100 1.15 0.07000000000000001024 123456789012345678 0.000001 0.0000001 1e21 1e-7 -2.5 12345.678901234567890123"

    static func settings(_ rng: inout SeededGenerator) -> OrefSettings {
        var s = OrefSettings()
        guard rng.chance(0.8) else { return s }
        s.closedLoop = rng.chance(0.5)
        s.noCarbs = rng.chance(0.5)
        s.autoisf = rng.chance(0.5)
        s.autocr = rng.chance(0.5)
        s.smbDeliveryRatioBGrange = rng.pick(awkward)
        s.smbDeliveryRatioMin = rng.pick(awkward)
        s.smbDeliveryRatioMax = rng.pick(awkward)
        s.autoISFhourlyChange = rng.pick(awkward)
        s.higherISFrangeWeight = rng.pick(awkward)
        s.lowerISFrangeWeight = rng.pick(awkward)
        s.postMealISFweight = rng.pick(awkward)
        s.enableBGacceleration = rng.chance(0.5)
        s.bgAccelISFweight = rng.pick(awkward)
        s.bgBrakeISFweight = rng.pick(awkward)
        s.iobThresholdPercent = rng.pick(awkward)
        s.autoisf_max = rng.pick(awkward)
        s.autoisf_min = rng.pick(awkward)
        s.use_B30 = rng.chance(0.5)
        s.iTime_Start_Bolus = rng.pick(awkward)
        s.b30targetLevel = rng.pick(awkward)
        s.b30upperLimit = rng.pick(awkward)
        s.b30upperdelta = rng.pick(awkward)
        s.b30factor = rng.pick(awkward)
        s.b30_duration = rng.pick(awkward)
        s.nightTime = nightTime(&rng)
        return s
    }

    static func nightTime(_ rng: inout SeededGenerator) -> NightTimeConfiguration {
        NightTimeConfiguration(
            startHour: Int.random(in: 0 ..< 24, using: &rng),
            startMinute: Int.random(in: 0 ..< 60, using: &rng),
            endHour: Int.random(in: 0 ..< 24, using: &rng),
            endMinute: Int.random(in: 0 ..< 60, using: &rng),
            enabled: rng.chance(0.5)
        )
    }

    static func autoISF(_ rng: inout SeededGenerator) -> AutoISFsettings {
        AutoISFsettings(
            autoisf: rng.chance(0.5), autocr: rng.chance(0.5),
            smbDeliveryRatioBGrange: rng.pick(awkward), smbDeliveryRatioMin: rng.pick(awkward),
            smbDeliveryRatioMax: rng.pick(awkward), autoISFhourlyChange: rng.pick(awkward),
            higherISFrangeWeight: rng.pick(awkward), lowerISFrangeWeight: rng.pick(awkward),
            postMealISFweight: rng.pick(awkward), enableBGacceleration: rng.chance(0.5),
            bgAccelISFweight: rng.pick(awkward), bgBrakeISFweight: rng.pick(awkward),
            iobThresholdPercent: rng.pick(awkward), autoisf_max: rng.pick(awkward), autoisf_min: rng.pick(awkward),
            use_B30: rng.chance(0.5), iTime_Start_Bolus: rng.pick(awkward), iTime_target: rng.pick(awkward),
            b30targetLevel: rng.pick(awkward), b30upperLimit: rng.pick(awkward), b30upperdelta: rng.pick(awkward),
            b30factor: rng.pick(awkward), b30_duration: rng.pick(awkward), ketoProtect: rng.chance(0.5),
            variableKetoProtect: rng.chance(0.5), ketoProtectBasalPercent: rng.pick(awkward),
            ketoProtectAbsolut: rng.chance(0.5), ketoProtectBasalAbsolut: rng.pick(awkward),
            id: "auto-isf-\(Int.random(in: 0 ..< 1000, using: &rng))", nightTime: nightTime(&rng)
        )
    }

    static func dynamicVariables(_ rng: inout SeededGenerator) -> DynamicVariables {
        DynamicVariables(
            average_total_data: rng.pick(awkward), weightedAverage: rng.pick(awkward),
            weigthPercentage: rng.pick(awkward), past2hoursAverage: rng.pick(awkward),
            date: Date(timeIntervalSince1970: 1_770_000_000 + rng.pick([0, 0.5, 12345.25, -86400])),
            isEnabled: rng.chance(0.5), presetActive: rng.chance(0.5),
            overridePercentage: rng.pick("100 80 120 150.5 10"), useOverride: rng.chance(0.5),
            duration: rng.pick(awkward), unlimited: rng.chance(0.5), hbt: rng.pick("160 140 110.5"),
            overrideTarget: rng.pick("0 100 6.5 140"), smbIsOff: rng.chance(0.5),
            advancedSettings: rng.chance(0.5), isfAndCr: rng.chance(0.5), isf: rng.chance(0.5),
            cr: rng.chance(0.5), basal: rng.chance(0.5), smbIsAlwaysOff: rng.chance(0.5),
            start: rng.pick("0 7 22.5"), end: rng.pick("0 8 23"), smbMinutes: rng.pick(awkward),
            uamMinutes: rng.pick(awkward), maxIOB: rng.pick(awkward), overrideMaxIOB: rng.chance(0.5),
            preset: rng.pick(["", "Exercise", "\"quoted\" / slash"]), autoISFoverrides: autoISF(&rng),
            aisfOverridden: rng.chance(0.5)
        )
    }

    // MARK: Autotune

    /// An autotune result. Only its basal profile, ISF profile and carb ratio are read.
    static func autotune(_ rng: inout SeededGenerator, base: ProfileCase) -> Profile {
        Profile(
            curve: .rapidActing,
            basalProfile: basalProfile(&rng),
            carbRatios: base.carbRatios,
            isfProfile: isf(&rng, failures: 0.5),
            bgTargets: base.bgTargets,
            carbRatio: rng.pick([0, 0, 9.5, 11, 4.2, 0.1 + 0.2, 100.0 / 3]),
            iaps: OrefSettings(),
            dynamicVariables: ProfileCase.neutralDynamicVariables,
            createdAt: rng.chance(0.5) ? Date(timeIntervalSince1970: 1_769_000_000) : nil
        )
    }
}
