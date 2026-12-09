import Foundation
@testable import OrefCore
@testable import OrefIAPS
import OrefModels
import Testing

/// The pieces of `Oref0.autotune`, with expected values taken from the shipped JavaScript.
struct AutotuneTests {
    static let noon = ProfileCase.instant("2026-06-10T00:05:00Z")

    /// 1 U/h all day, ISF 50, carb ratio 10, dia 6 h rapid-acting; readings every 5 minutes back from noon.
    static func inputs(
        readings: Int,
        glucose: Double = 110,
        carbs: [Oref0.CarbRecord] = [],
        previousBasal: [Oref0.BasalScheduleEntry] = [.init(minutes: 0, rate: 1)],
        previousSensitivity: Double = 50,
        tuneInsulinCurve: Bool = false,
        dia: Double = 6
    ) -> Oref0.AutotuneInputs {
        let schedule = [Oref0.BasalScheduleEntry(minutes: 0, rate: 1)]
        let now = noon.timeIntervalSince1970 * 1000
        return Oref0.AutotuneInputs(
            settings: Oref0.AutotuneSettings(
                insulin: Oref0.IOBSettings(
                    dia: dia, curve: .rapidActing, insulinPeakTime: 75, currentBasal: 1, basalSchedule: schedule,
                    suspendZerosIOB: true, minBG: 100, maxBG: 100, halfBasalExerciseTarget: 160, autosensMax: 1.2
                ),
                sensitivities: [.init(minutes: 0, sensitivity: 50)],
                carbRatio: 10,
                min5mCarbImpact: 8
            ),
            pump: Oref0.AutotunePumpProfile(
                basalSchedule: schedule, sensitivity: 50, carbRatio: 10, autosensMax: 1.2, autosensMin: 0.7,
                isfAdjustmentFraction: 1
            ),
            previous: Oref0.AutotunePrevious(
                basalSchedule: previousBasal, sensitivity: previousSensitivity, carbRatio: 10, dia: dia,
                insulinPeakTime: 75, useCustomPeakTime: false, curve: .rapidActing, min5mCarbImpact: 8
            ),
            pumpHistory: [],
            carbs: carbs,
            glucose: (0 ..< readings).map {
                Oref0.GlucoseReading(date: now - Double($0) * 300_000, glucose: glucose, sgv: glucose)
            },
            categorizeUAMAsBasal: false,
            tuneInsulinCurve: tuneInsulinCurve,
            clock: noon,
            timeZone: .gmt
        )
    }

    // MARK: Sort

    static func texts(_ values: [Double]) -> [String] {
        values.map(\.description)
    }

    /// Arrays with NaN and infinities sorted by `(a, b) => a - b`, as JavaScriptCore orders them.
    @Test func sortsAsJavaScriptCoreDoes() {
        let cases: [([Double], [Double])] = [
            ([0, -1.5, -0.25, 2, 0.25, -0.25], [-1.5, -0.25, -0.25, 0, 0.25, 2]),
            (
                [1.25, 1.5, .nan, 2, -.infinity, .infinity, 2, .nan, -1, .nan, .nan, 0.25],
                [1.25, 1.5, .nan, -.infinity, -1, 0.25, 2, 2, .infinity, .nan, .nan, .nan]
            ),
            (
                [
                    1.5, 1, 0.75, .nan, 0, -0.5, -.infinity, 1.5, .nan, 1, .nan, .nan, 0.5, 0.75, 1.25, 1, 1.25, 0.75, .nan,
                    -1.25, .infinity, 0.25, -1, -1.5, 1, -1.5, 1.25, -0.25, -.infinity, -0.75, -0.25, -1, -1.5, 1.25, 0, -1.25,
                    0.5, 0, -1, -0.25
                ],
                [
                    -.infinity, -.infinity, -1.5, -1.5, -1.5, -1.25, -1, -1, -0.5, -0.25, -0.25, 0, 0, 0.25, 0.5, 0.75, 0.75,
                    1, 1.5, .nan, 1, 1.25, 1.5, .nan, .nan, .nan, -1.25, -1, -0.75, -0.25, 0, 0.5, 0.75, 1, 1, 1.25, .nan, 1.25,
                    1.25, .infinity
                ]
            ),
            (
                [
                    -.infinity, .nan, 0, -0.25, -0.75, -1.5, -0.75, .nan, 0.75, -.infinity, .nan, 1.25, 0, 0, 1.75, -.infinity,
                    -0.5, -1, 0.25, 0.5, -.infinity, .infinity, 0, .nan, -1.5, 1, 0.75, -0.75, -1.25, -0.5, -1.75, -1.5, 1.25,
                    -1.5, 0, .nan, 1.5, 0.5, -0.75, .infinity, 1.25, -1.5, -.infinity, -0.75, 0.75, -1.25, .nan, -1, .nan, 2,
                    -1.5, 0, 0, 1.5, 0.5, 1.75, -1.75, -.infinity, -0.5, -1, 1, -0.5, 1.75, 1, -0.5, 1.5, -1, 0, 1.5, -0.75,
                    -1.25, 0.75, 1.5, 1.25, .infinity
                ],
                [
                    -.infinity, .nan, -.infinity, -.infinity, -.infinity, -.infinity, -.infinity, -1.75, -1.75, -1.5, -1.5,
                    -1.5, -1.25, -1.25, -1.25, -1, -1, -0.75, -0.75, -0.75, -0.5, -0.25, 0, .nan, -1.5, -1.5, -1.5, -1, -1,
                    -0.75, -0.75, -0.75, -0.5, -0.5, -0.5, 0, 0, 0, 0, 0.25, 0.75, .nan, 0, 0, 0, 0.5, 0.5, 0.5, 0.75, 0.75,
                    0.75, 1, 1, 1, 1.25, 1.25, 1.25, 1.25, 1.5, 1.5, 1.5, 1.5, 1.75, 1.75, 1.75, 2, .infinity, .nan, .nan,
                    .infinity, .nan, .nan, -0.5, 1.5, .infinity
                ]
            )
        ]
        for (input, expected) in cases {
            #expect(Self.texts(input.javaScriptSorted { $0 - $1 < 0 }) == Self.texts(expected), "\(input.count) elements")
        }
    }

    /// Without NaN the order is the stable ascending one, whatever the length.
    @Test func sortsNumbersStably() {
        var rng = SeededGenerator(seed: 41)
        for count in [0, 1, 7, 8, 9, 63, 64, 65, 130, 300, 1000] {
            let pairs = (0 ..< count).map { (key: Double(Int.random(in: -6 ... 6, using: &rng)) / 4, index: $0) }
            let expected = pairs.enumerated()
                .sorted { $0.element.key != $1.element.key ? $0.element.key < $1.element.key : $0.offset < $1.offset }
                .map(\.element.index)
            #expect(pairs.javaScriptSorted { $0.key - $1.key < 0 }.map(\.index) == expected, "\(count) elements")
        }
    }

    // MARK: Numbers

    /// `parseInt` of a number reads its text: `parseInt(1e21)` is 1.
    @Test func parsesIntegersAsJavaScriptDoes() {
        let values: [Double] = [12.9, 1E21, 1.5E-7, -3.5, 0, .nan, .infinity]
        #expect(Self.texts(values.map(\.javaScriptParseInt)) == Self.texts([12, 1, 1, -3, 0, .nan, .nan]))
    }

    /// A value passed through the bundle comes back with its double's shortest digits.
    @Test func numbersPassThroughJavaScriptAsDoubles() {
        let json = #"{"a":[0.07000000000000001024, 1e21, -0, 12345.678901234567890123, 0.0000001, 123456789012345678, "1.50"]}"#
        #expect(
            IAPSAlgorithm.javaScriptNumbers(json)
                == #"{"a":[0.07, 1e+21, 0, 12345.678901234567, 1e-7, 123456789012345680, "1.50"]}"#
        )
    }

    // MARK: Hourly schedules

    /// Each hour takes the last entry in the schedule's order starting at or before it, not the latest start.
    @Test func hoursTakeTheLastEntryInScheduleOrder() throws {
        let previous: [Oref0.BasalScheduleEntry] = [
            .init(minutes: 0, rate: 1),
            .init(minutes: 720, rate: 0.5),
            .init(minutes: 360, rate: 2)
        ]
        let hourly = try Oref0.hourly(previous, [.init(minutes: 0, rate: 1.23456)])
        #expect(hourly.previous == Array(repeating: 1, count: 6) + Array(repeating: 2, count: 18))
        #expect(hourly.pump == Array(repeating: 1.235, count: 24))
        #expect(try Oref0.hourly(previous, []).pump == nil)
    }

    /// The previous schedule fails for a rate under the minimum only once an hour reaches it, the pump's for any;
    /// both for no entry at midnight.
    @Test func hourlySchedulesFailAsTheJavaScriptDoes() {
        let late = [Oref0.BasalScheduleEntry(minutes: 0, rate: 1), .init(minutes: 1380, rate: 0.005)]
        #expect(throws: AutotuneError.previousBasalRateBelowMinimum) { try Oref0.hourly(late, []) }
        #expect(throws: AutotuneError.pumpBasalRateBelowMinimum) { try Oref0.hourly([.init(minutes: 0, rate: 1)], late) }
        #expect(throws: AutotuneError.previousBasalNotFromMidnight) { try Oref0.hourly([.init(minutes: 60, rate: 1)], []) }
        #expect(throws: AutotuneError.pumpBasalNotFromMidnight) {
            try Oref0.hourly([.init(minutes: 0, rate: 1)], [.init(minutes: 60, rate: 1)])
        }
    }

    // MARK: Runs

    /// No data: the hours the pump's limit took down count as changed, the others move towards them.
    @Test func hoursWithoutDataMoveTowardsChangedHours() throws {
        let previous: [Oref0.BasalScheduleEntry] = [
            .init(minutes: 0, rate: 1),
            .init(minutes: 720, rate: 0.5),
            .init(minutes: 360, rate: 2)
        ]
        let result = try Oref0.autotune(Self.inputs(readings: 3, previousBasal: previous))
        #expect(result.hourlyRates == [1.02] + Array(repeating: 1.022, count: 5) + Array(repeating: 1.2, count: 18))
        #expect(result.untuned == Array(repeating: true, count: 6) + Array(repeating: false, count: 18))
    }

    /// Carbs older than every reading: the newest record is kept and counted at the first reading categorised.
    @Test func carbsOlderThanTheReadingsCountAtTheFirstReading() throws {
        let carbs = [Oref0.CarbRecord(date: Self.noon.addingTimeInterval(-300 * 60), carbs: 50)]
        let run = try Oref0.autotuneRun(Self.inputs(readings: 36, glucose: 120, carbs: carbs))
        let first = try #require(run.trace.prep.categorisation.readings.first)
        #expect(first.carbs == 50 && first.mealCarbs == 50 && first.category == .csf)
        #expect(AutotuneComparison.toFixed(first.mealCOB, 1) == "48.4")
    }

    /// Too few ISF readings: ISF still moves towards the pump's, within its limits (90 with a pump ISF of 50
    /// gives 71.429).
    @Test func isfMovesTowardsThePumpsWithoutReadings() throws {
        let result = try Oref0.autotune(Self.inputs(readings: 3, previousSensitivity: 90))
        #expect(result.sensitivity == 71.429)
    }

    /// An insulin end time so large that adding 1 changes nothing: the candidates have no end.
    @Test func endlessInsulinEndTimesThrow() {
        #expect(throws: AutotuneError.endlessInsulinCurveCandidates) {
            try Oref0.autotune(Self.inputs(readings: 3, tuneInsulinCurve: true, dia: 1E17))
        }
    }

    /// No reading with a date and a value: no result.
    @Test func noReadingsThrow() {
        #expect(throws: AutotuneError.noReadings) { try Oref0.autotune(Self.inputs(readings: 0)) }
    }
}
