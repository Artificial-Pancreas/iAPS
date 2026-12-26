import Foundation
@testable import OrefCore
@testable import OrefIAPS
import OrefModels
import Testing

/// The parts of the meal calculation, each against values worked out by oref0.
@Suite struct MealTests {
    // MARK: Numbers

    /// The number 2 decimals written out read back as: rounded on the double's exact value, halves away from
    /// zero, a negative rounding to 0 kept negative.
    @Test(arguments: [
        (1.005, 1), (-0.125, -0.13), (0.125, 0.13), (0.375, 0.38), (-0.375, -0.38), (2.675, 2.67),
        (0.125 - 0.01, 0.12), (0.375 - 0.01, 0.36), (1.0 / 3, 0.33), (-1.0 / 3, -0.33), (-2.0 / 3, -0.67),
        (12.345, 12.35), (-12.345, -12.35), (1E-20, 0), (123_456_789.125, 123_456_789.13), (99.995, 100),
        (-99.995, -100), (0.005, 0.01), (-0.005, -0.01), (0.045, 0.04), (1_234_567_890_123.125, 1_234_567_890_123.13),
        (5E15 + 0.5, 5E15), (8.885, 8.88), (0.30000000000000004, 0.3), (17_592_186_044_416.125, 17_592_186_044_416.13),
        (17_592_186_044_416.12, 17_592_186_044_416.12), (2E21, 2E21)
    ] as [(Double, Double)]) func toFixed2(value: Double, expected: Double) {
        #expect(value.toFixed2 == expected)
        #expect(value.toFixed2.sign == expected.sign)
    }

    @Test func toFixed2OfZerosAndOfWhatIsNotANumber() {
        #expect((-0.001).toFixed2 == 0 && (-0.001).toFixed2.sign == .minus)
        #expect((-1E-20).toFixed2.sign == .minus)
        #expect((-0.0).toFixed2.sign == .plus)
        #expect(Double.nan.toFixed2.isNaN)
        #expect(Double.infinity.toFixed2 == .infinity)
        #expect((-Double.infinity).toFixed2 == -.infinity)
    }

    @Test func roundHalfUpSigned() {
        #expect((-0.5).roundHalfUpSigned.sign == .minus && (-0.5).roundHalfUpSigned == 0)
        #expect((-0.4).roundHalfUpSigned.sign == .minus)
        #expect((-0.0).roundHalfUpSigned.sign == .minus)
        #expect(0.4.roundHalfUpSigned.sign == .plus)
        #expect((-1.5).roundHalfUpSigned == -1)
        #expect((-2.5).roundHalfUpSigned == -2)
        #expect(2.5.roundHalfUpSigned == 3)
        #expect(0.49999999999999994.roundHalfUpSigned == 0)
    }

    @Test func propagatingMaxAndMin() {
        #expect(Double.propagatingMax(-0.0, 0).sign == .plus)
        #expect(Double.propagatingMax(0, -0.0).sign == .plus)
        #expect(Double.propagatingMin(0, -0.0).sign == .minus)
        #expect(Double.propagatingMin(-0.0, 0).sign == .minus)
        #expect(Double.propagatingMax(1, .nan).isNaN)
        #expect(Double.propagatingMin(.nan, 1).isNaN)
        #expect(Double.propagatingMax(1, 2) == 2)
        #expect(Double.propagatingMin(1, 2) == 1)
    }

    // MARK: ISF

    static let noon = Date(timeIntervalSince1970: 1_781_092_800) // 2026-06-10T12:00:00Z

    /// Sorted by offset, entries of one offset in the schedule's order; the first whose span holds the time.
    @Test(arguments: [
        (0, 50), (479, 50), (480, 45), (750, 45), (1199, 45), (1200, 60), (1439, 60)
    ] as [(Int, Double)]) func sensitivityAtMinutesOfDay(minutes: Int, expected: Double) throws {
        let schedule = ProfileLookup.Sensitivities([
            Oref0.SensitivityScheduleEntry(minutes: 480, sensitivity: 40),
            Oref0.SensitivityScheduleEntry(minutes: 0, sensitivity: 50),
            Oref0.SensitivityScheduleEntry(minutes: 1200, sensitivity: 60),
            Oref0.SensitivityScheduleEntry(minutes: 480, sensitivity: 45)
        ])
        #expect(try schedule.sensitivity(atMinutesOfDay: minutes) == expected)
    }

    /// A schedule not starting at midnight gives -1; an empty one throws.
    @Test func sensitivityOfAScheduleWithoutMidnight() throws {
        let late = ProfileLookup.Sensitivities([
            Oref0.SensitivityScheduleEntry(minutes: 30, sensitivity: 50),
            Oref0.SensitivityScheduleEntry(minutes: 600, sensitivity: 40)
        ])
        #expect(try late.sensitivity(atMinutesOfDay: 720) == -1)
        #expect(throws: ProfileLookupError.emptyISFSchedule) { try ProfileLookup.Sensitivities([]).sensitivity(atMinutesOfDay: 0)
        }
    }

    // MARK: Carb ratio

    /// Sorted by offset, entries of one offset in the schedule's order; the first whose span holds the time.
    @Test(arguments: [
        (0, 10), (659, 10), (660, 12.5), (1199, 12.5), (1200, 8), (1439, 8)
    ] as [(Int, Double)]) func carbRatioAtMinutesOfDay(minutes: Int, expected: Double) {
        let schedule = ProfileLookup.CarbRatioSchedule([
            Oref0.CarbRatioScheduleEntry(minutes: 660, ratio: 9),
            Oref0.CarbRatioScheduleEntry(minutes: 0, ratio: 10),
            Oref0.CarbRatioScheduleEntry(minutes: 1200, ratio: 8),
            Oref0.CarbRatioScheduleEntry(minutes: 660, ratio: 12.5)
        ])
        #expect(schedule.ratio(atMinutesOfDay: minutes) == expected)
    }

    /// No ratio of a schedule that is empty or does not start at midnight, nor of an entry under 0.1; the
    /// other entries have theirs.
    @Test func carbRatioWithoutAUsableEntry() {
        func ratio(_ entries: [(Int, Double)]) -> Double? {
            ProfileLookup.CarbRatioSchedule(entries.map { Oref0.CarbRatioScheduleEntry(minutes: $0.0, ratio: $0.1) })
                .ratio(atMinutesOfDay: 720)
        }
        #expect(ratio([]) == nil)
        #expect(ratio([(30, 10)]) == nil)
        for unusable in [0, -5, 0.05, .nan] {
            #expect(ratio([(0, unusable)]) == nil)
            #expect(ratio([(0, unusable), (660, 12.5)]) == 12.5)
            #expect(ratio([(0, 10), (660, unusable)]) == nil)
        }
        #expect(ratio([(0, 0.1)]) == 0.1)
    }

    // MARK: Meals

    static func at(_ minutesAgo: Double, plus milliseconds: Double = 0) -> Date {
        noon.addingTimeInterval(-minutesAgo * 60 + milliseconds / 1000)
    }

    /// Carb entries in their order, then boluses and journal carbs, then bolus wizards next to a bolus; each
    /// left out when under 2 s from one before it with carbs (with an amount, for a bolus).
    @Test func mealTreatments() {
        let carbs = [
            Oref0.CarbRecord(date: Self.at(30), carbs: 40),
            Oref0.CarbRecord(date: Self.at(30, plus: 1999), carbs: 15),
            Oref0.CarbRecord(date: Self.at(30, plus: -2000), carbs: 9),
            Oref0.CarbRecord(date: Self.at(90), carbs: 20)
        ]
        func record(_ kind: Oref0.PumpHistoryRecord.Kind, _ date: Date, amount: Double? = nil, carbs: Double? = nil)
            -> Oref0.PumpHistoryRecord
        {
            Oref0.PumpHistoryRecord(kind: kind, id: "\(kind) \(date)", timestamp: date, amount: amount, carbInput: carbs)
        }
        let history = [
            record(.bolus, Self.at(30), amount: 4),
            record(.bolus, Self.at(30, plus: 1000), amount: 1),
            record(.bolus, Self.at(200)),
            record(.bolusWizard, Self.at(200), carbs: 25),
            record(.bolusWizard, Self.at(30, plus: 500), carbs: 30),
            record(.bolus, Self.at(150), amount: 2),
            record(.bolusWizard, Self.at(150, plus: -1000), carbs: 35),
            record(.journalCarbs, Self.at(91), carbs: 12),
            record(.journalCarbs, Self.at(90, plus: -1500), carbs: 7),
            record(.journalCarbs, Self.at(100), carbs: 0),
            record(.tempBasal, Self.at(40))
        ]
        let now = Self.noon.timeIntervalSince1970 * 1000
        let treatments = Oref0.mealTreatments(carbs: carbs, pumpHistory: history)
        #expect(treatments == [
            Oref0.MealTreatment(time: now - 1_800_000, carbs: 40, source: .entered),
            Oref0.MealTreatment(time: now - 1_802_000, carbs: 9, source: .entered),
            Oref0.MealTreatment(time: now - 5_400_000, carbs: 20, source: .entered),
            Oref0.MealTreatment(time: now - 1_800_000, carbs: nil, source: nil, hasBolus: true),
            Oref0.MealTreatment(time: now - 12_000_000, carbs: nil, source: nil, hasBolus: false),
            Oref0.MealTreatment(time: now - 9_000_000, carbs: nil, source: nil, hasBolus: true),
            Oref0.MealTreatment(time: now - 5_460_000, carbs: 12, source: .journal),
            Oref0.MealTreatment(time: now - 9_001_000, carbs: 35, source: .bolusWizard)
        ])
    }

    // MARK: Absorption

    /// Whole milliseconds of 3 to 12 hours; 6 hours without a number.
    @Test(arguments: [
        (nil, 21_600_000), (.nan, 21_600_000), (6, 21_600_000), (3, 10_800_000), (12, 43_200_000), (4.5, 16_200_000),
        (3.3, 11_880_000), (2.99, 10_800_000), (0, 10_800_000), (-.infinity, 10_800_000), (12.01, 43_200_000),
        (100, 43_200_000), (.infinity, 43_200_000)
    ] as [(Double?, Double)]) func maxMealAbsorptionMilliseconds(hours: Double?, expected: Double) {
        var settings = Self.settings
        settings.maxMealAbsorptionTime = hours
        #expect(settings.maxMealAbsorptionMilliseconds == expected)
    }

    static let settings = Oref0.MealSettings(
        insulin: Oref0.IOBSettings(
            dia: 6, curve: .rapidActing, currentBasal: 1, basalSchedule: [Oref0.BasalScheduleEntry(minutes: 0, rate: 1)],
            minBG: 100, maxBG: 100, halfBasalExerciseTarget: 160, autosensMax: 1.2
        ),
        carbRatio: 10,
        min5mCarbImpact: 8,
        maxCOB: 120,
        sensitivities: [
            Oref0.SensitivityScheduleEntry(minutes: 0, sensitivity: 50),
            Oref0.SensitivityScheduleEntry(minutes: 660, sensitivity: 40)
        ]
    )

    /// An error code as the newest reading, a reading 1.5 minutes after it, one a minute from the one before,
    /// an 18-minute gap, a 0 with its `sgv`, a 4 U bolus and a temp basal of 3 U/h.
    static func absorption() throws -> Oref0.CarbAbsorption {
        let now = noon.timeIntervalSince1970 * 1000
        func reading(_ minutesAgo: Double, _ glucose: Double, sgv: Double? = nil) -> Oref0.GlucoseReading {
            Oref0.GlucoseReading(date: now - minutesAgo * 60000, glucose: glucose, sgv: sgv ?? glucose)
        }
        let readings = [
            reading(0, 38), reading(1.5, 150), reading(6, 149), reading(7, 147), reading(12, 146), reading(30, 140),
            reading(35, 0, sgv: 139), reading(40, 137), reading(45, 135), reading(50, 134), reading(55, 132),
            reading(60, 129), reading(66, 126), reading(71, 125)
        ]
        let history = try Oref0.insulinHistory(
            settings: settings.insulin,
            pumpHistory: [
                Oref0.PumpHistoryRecord(kind: .bolus, id: "bolus", timestamp: at(50), amount: 4),
                Oref0.PumpHistoryRecord(kind: .tempBasalDuration, id: "temp", timestamp: at(100), duration: 90),
                Oref0.PumpHistoryRecord(kind: .tempBasal, id: "temp", timestamp: at(100), rate: 3)
            ],
            clock: noon,
            timeZone: .gmt
        )
        return Oref0.CarbAbsorption(settings: settings, readings: readings, history: history, timeZone: .gmt)
    }

    /// Minutes before noon and value of each bucket.
    static func minutesAndValues(_ buckets: [Oref0.CarbAbsorption.Bucket], _ absorption: Oref0.CarbAbsorption) -> [[Double?]] {
        buckets.map { [($0.date - noon.timeIntervalSince1970 * 1000) / 60000, absorption.glucose(of: $0)] }
    }

    /// The buckets of a meal 40 minutes ago, then of the last 45 minutes: the error code averaged with the next
    /// reading once per pass, the gap filled, the 0 replaced by its `sgv`, the readings left changed.
    @Test func bucketsOfTwoPasses() throws {
        var absorption = try Self.absorption()
        let now = Self.noon.timeIntervalSince1970 * 1000

        let first = try absorption.buckets(mealTime: now - 40 * 60000, ciTime: .nan)
        #expect(Self.minutesAndValues(first, absorption) == [
            [0, 94], [-6, 148], [-12, 146], [-17, 144], [-22, 143], [-27, 141], [-35, 139], [-40, 137], [-45, 135]
        ])
        #expect(absorption.values == [94, 150, 148, 147, 146, 140, 139, 137, 135, 134, 132, 129, 126, 125])

        let second = try absorption.buckets(mealTime: now - 6 * 3_600_000, ciTime: now)
        #expect(Self.minutesAndValues(second, absorption) == [
            [0, 122], [-6, 147.5], [-12, 146], [-17, 144], [-22, 143], [-27, 141], [-35, 139], [-40, 137], [-45, 135]
        ])
        #expect(absorption.values == [122, 150, 147.5, 147, 146, 140, 139, 137, 135, 134, 132, 129, 126, 125])
    }

    /// The carbs absorbed since a meal 40 minutes ago, then the deviations of the last 45 minutes.
    @Test func absorptionOfTwoPasses() throws {
        var absorption = try Self.absorption()
        let now = Self.noon.timeIntervalSince1970 * 1000

        let meal = try absorption.pass(mealTime: now - 40 * 60000, ciTime: .nan)
        #expect(meal == Oref0.CarbAbsorption.Pass(
            carbsAbsorbed: 12.285, currentDeviation: -9.49, maxDeviation: 0, minDeviation: 999, slopeFromMaxDeviation: 0,
            slopeFromMinDeviation: 999, allDeviations: []
        ))
        let current = try absorption.pass(mealTime: now - 6 * 3_600_000, ciTime: now)
        #expect(current == Oref0.CarbAbsorption.Pass(
            carbsAbsorbed: 12.16, currentDeviation: -0.15, maxDeviation: 8.3, minDeviation: 6.76,
            slopeFromMaxDeviation: -7.041666666666668, slopeFromMinDeviation: 0, allDeviations: [8, 8, 8, 7, 7]
        ))
    }

    /// No reading: the first pass throws.
    @Test func noReadingThrows() throws {
        var absorption = Oref0.CarbAbsorption(
            settings: Self.settings, readings: [], history: Oref0.InsulinHistory(doses: [], tempBasals: []), timeZone: .gmt
        )
        #expect(throws: MealError.noGlucose) { try absorption.pass(mealTime: 0, ciTime: .nan) }
    }

    // MARK: iAPS

    /// The temporary carbs first (when above 0 g), then the stored ones in their order, each at `actualDate`
    /// (else `createdAt`), those under 1 g left out; none with `noCarbs`.
    @Test func carbRecords() throws {
        var profile = try IOBCase.plainProfile(clock: Self.noon, timeZone: .gmt)
        let stored = [
            MealCase.carbs(20, at: Self.at(10), createdAt: Self.at(5), id: "a"),
            MealCase.carbs(dec("0.9"), at: Self.at(20), createdAt: Self.at(20), id: "b"),
            MealCase.carbs(1, at: nil, createdAt: Self.at(30), id: "c"),
            MealCase.carbs(dec("12.5"), at: Self.at(40), createdAt: Self.at(2), id: "d")
        ]
        let temporary = MealCase.carbs(15, at: Self.at(-15), createdAt: Self.noon, id: "temporary")
        #expect(IAPSAlgorithm.mealCarbRecords(profile: profile, carbs: stored, temporaryCarbs: temporary) == [
            Oref0.CarbRecord(date: Self.at(-15), carbs: 15),
            Oref0.CarbRecord(date: Self.at(10), carbs: 20),
            Oref0.CarbRecord(date: Self.at(30), carbs: 1),
            Oref0.CarbRecord(date: Self.at(40), carbs: 12.5)
        ])
        let none = MealCase.carbs(0, at: Self.at(-15), createdAt: Self.noon, id: "temporary")
        #expect(IAPSAlgorithm.mealCarbRecords(profile: profile, carbs: stored, temporaryCarbs: none).count == 3)
        profile.iaps.noCarbs = true
        #expect(IAPSAlgorithm.mealCarbRecords(profile: profile, carbs: stored, temporaryCarbs: temporary).isEmpty)
    }

    /// A carb ratio under 0.1 throws first, then an empty pump schedule.
    @Test func carbRatioThenPumpScheduleThrow() throws {
        let profile = try IOBCase.plainProfile(clock: Self.noon, timeZone: .gmt)
        let glucose = (0 ..< 12).map { MealCase.reading(at: Self.at(Double($0) * 5), glucose: 120) }
        var input = MealCase(profile: profile, basalProfile: [], glucose: glucose, clock: Self.noon)
        #expect(throws: IAPSMealError.emptyBasalProfile) { try input.swiftMeal(timeZone: .gmt) }
        input.profile.carbRatio = 0.05
        #expect(throws: IAPSMealError.carbRatioOutOfBounds(0.05)) { try input.swiftMeal(timeZone: .gmt) }
    }
}
