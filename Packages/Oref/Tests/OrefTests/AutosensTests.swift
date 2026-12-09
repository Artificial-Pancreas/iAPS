import Foundation
@testable import OrefCore
import Testing

/// The pieces of the sensitivity detection; the expected values are those of the oref0 code run in
/// JavaScriptCore.
@Suite struct AutosensTests {
    /// 2026-06-10T12:00:00Z, milliseconds since 1970.
    static let noon = 1_781_092_800_000.0

    static func at(_ minutes: Double) -> Double {
        noon + minutes * 60000
    }

    static func date(_ minutes: Double) -> Date {
        Date(timeIntervalSince1970: at(minutes) / 1000)
    }

    static func settings(
        sens: Double = 50,
        maxDailyBasal: Double = 1.5,
        autosensMin: Double = 0.7,
        autosensMax: Double = 1.2
    ) -> Oref0.AutosensSettings {
        Oref0.AutosensSettings(
            insulin: Oref0.IOBSettings(
                dia: 5, curve: .rapidActing, currentBasal: 1, basalSchedule: [Oref0.BasalScheduleEntry(minutes: 0, rate: 1)],
                minBG: 100, maxBG: 100
            ),
            sensitivities: [Oref0.SensitivityScheduleEntry(minutes: 0, sensitivity: sens)],
            pumpBasalSchedule: [Oref0.BasalScheduleEntry(minutes: 0, rate: 1)],
            sens: sens,
            maxDailyBasal: maxDailyBasal,
            autosensMin: autosensMin,
            autosensMax: autosensMax,
            carbRatio: 10,
            min5mCarbImpact: 8,
            rewindResetsAutosens: true,
            countsTempTargets: true
        )
    }

    /// Equal, or both NaN.
    static func same(_ lhs: Double?, _ rhs: Double?) -> Bool {
        guard let lhs, let rhs else { return lhs == nil && rhs == nil }
        return lhs == rhs || lhs.isNaN && rhs.isNaN
    }

    // MARK: Temp targets

    /// Newest first: the first started and not expired counts, a cancel started gives 0, one without targets
    /// NaN; none before the oldest.
    @Test func tempTargetRunning() {
        var targets = Oref0.AutosensTempTargets([
            Oref0.TempTargetRecord(start: Self.date(-120), duration: 240, top: 160, bottom: 140),
            Oref0.TempTargetRecord(start: Self.date(-60), duration: 30, top: 120, bottom: 120),
            Oref0.TempTargetRecord(start: Self.date(-200), duration: 0, top: 0, bottom: 0),
            Oref0.TempTargetRecord(start: Self.date(-300), duration: 60, top: nil, bottom: 110)
        ])
        let minutes: [Double] = [-301, -299, -250, -200, -130, -120, -61, -60, -45, -30, -29, 0, 119, 120, 200]
        let expected: [Double?] = [nil, .nan, .nan, 0, 0, 150, 150, 120, 120, 150, 150, 150, 150, 0, 0]
        for (minute, value) in zip(minutes, expected) {
            let found = targets.target(at: Self.at(minute))
            #expect(Self.same(found, value), "at \(minute): \(String(describing: found))")
        }
    }

    /// Targets of one start swap at every lookup, whatever time it is for.
    @Test func tempTargetsOfOneStartSwapAtEveryLookup() {
        var targets = Oref0.AutosensTempTargets([
            Oref0.TempTargetRecord(start: Self.date(-60), duration: 120, top: 120, bottom: 120),
            Oref0.TempTargetRecord(start: Self.date(-60), duration: 120, top: 160, bottom: 160),
            Oref0.TempTargetRecord(start: Self.date(-90), duration: 120, top: 140, bottom: 140)
        ])
        let found = [0.0, 0, 0, 0, -70, 0].map { targets.target(at: Self.at($0)) }
        #expect(found == [160, 120, 160, 120, 140, 120])
    }

    /// The expiry is a whole millisecond, cut towards zero.
    @Test func tempTargetExpiresAtAWholeMillisecond() {
        var targets = Oref0.AutosensTempTargets([
            Oref0.TempTargetRecord(start: Self.date(0), duration: 0.00001, top: 150, bottom: 150),
            Oref0.TempTargetRecord(start: Self.date(-10), duration: 37.5, top: 130, bottom: 130)
        ])
        #expect(targets.target(at: Self.at(0)) == 130)
        #expect(targets.target(at: Self.at(27.5) - 1) == 130)
        #expect(targets.target(at: Self.at(27.5)) == nil)
    }

    // MARK: Buckets

    static func reading(_ minutes: Double, _ glucose: Double?, sgv: Double? = nil) -> Oref0.GlucoseReading {
        Oref0.GlucoseReading(date: at(minutes), glucose: glucose, sgv: sgv)
    }

    /// Error codes leave out themselves and the reading after them, a 39 is kept; readings under 2 minutes
    /// from the one before them in the list are averaged into the bucket, one after the other; readings
    /// without a date, after one without, and before the site change are left out; the oldest is dropped.
    @Test func buckets() {
        let glucose = [
            Self.reading(0, 120), Self.reading(-5, 115), Self.reading(-6, 117), Self.reading(-7, 119),
            Self.reading(-10, 38), Self.reading(-15, 112), Self.reading(-20, 39), Self.reading(-25, 0, sgv: 105),
            Self.reading(-30, nil, sgv: 101), Self.reading(-30.5, 103), Self.reading(-40, 100), Self.reading(-35, 99),
            Oref0.GlucoseReading(date: .nan, glucose: 98, sgv: nil), Self.reading(-50, 97), Self.reading(-55, 96),
            Self.reading(-200, 90)
        ]
        let buckets = Oref0.autosensBuckets(glucose, since: Self.at(-100))
        #expect(buckets == [
            Oref0.AutosensBucket(date: Self.at(-55), glucose: 96),
            Oref0.AutosensBucket(date: Self.at(-50), glucose: 97),
            Oref0.AutosensBucket(date: Self.at(-40), glucose: 100),
            Oref0.AutosensBucket(date: Self.at(-30.5), glucose: 102),
            Oref0.AutosensBucket(date: Self.at(-25), glucose: 105),
            Oref0.AutosensBucket(date: Self.at(-20), glucose: 39),
            Oref0.AutosensBucket(date: Self.at(-15), glucose: 114.75),
            Oref0.AutosensBucket(date: Self.at(0), glucose: 120)
        ])
    }

    /// A reading without a value is a bucket without one; averaged with a value it is NaN.
    @Test func bucketWithoutValue() throws {
        let glucose = [
            Self.reading(0, 120), Self.reading(-1, nil), Self.reading(-5, 110), Self.reading(-6, 100), Self.reading(-10, 95)
        ]
        let buckets = Oref0.autosensBuckets(glucose, since: Self.at(-100))
        try #require(buckets.count == 2)
        #expect(buckets[0] == Oref0.AutosensBucket(date: Self.at(-6), glucose: 105))
        #expect(buckets[1].date == Self.at(-1) && buckets[1].glucose?.isNaN == true)
        #expect(Oref0.autosensBuckets([], since: 0).isEmpty)
        #expect(Oref0.autosensBuckets([Self.reading(0, 100)], since: 0).isEmpty)
    }

    // MARK: Meal queue

    /// Newest first (those of one instant in their order), those older than the first bucket left out but
    /// the newest; one record at most leaves per reading, a bolus or carbs under 1 g as well.
    @Test func mealQueue() {
        typealias Treatment = Oref0.MealTreatment
        var queue = Oref0.AutosensMealQueue(
            [
                Treatment(time: Self.at(-30), carbs: 20, source: .entered),
                Treatment(time: Self.at(-100), carbs: nil, source: nil, hasBolus: true),
                Treatment(time: Self.at(-50), carbs: 0.5, source: .entered),
                Treatment(time: Self.at(-300), carbs: 10, source: .entered),
                Treatment(time: Self.at(-400), carbs: 5, source: .entered),
                Treatment(time: Self.at(-30), carbs: 15, source: .entered)
            ],
            firstBucketDate: Self.at(-200)
        )
        #expect(queue.meals.map(\.carbs) == [20, 15, 0.5, nil])
        let popped = [-120.0, -99, -40, -40, 0, 0, 0].map { queue.pop(before: Self.at($0)) }
        #expect(popped == [nil, nil, nil, nil, 15, 20, nil])

        var old = Oref0.AutosensMealQueue(
            [
                Treatment(time: Self.at(-500), carbs: 10, source: .entered),
                Treatment(time: Self.at(-600), carbs: 5, source: .entered)
            ],
            firstBucketDate: Self.at(-200)
        )
        #expect(old.meals.count == 1)
        #expect(old.pop(before: Self.at(-100)) == 10)

        let noBucket = Oref0.AutosensMealQueue(
            [
                Treatment(time: Self.at(-500), carbs: 10, source: .entered),
                Treatment(time: Self.at(-600), carbs: 5, source: .entered)
            ],
            firstBucketDate: nil
        )
        #expect(noBucket.meals.count == 2)
    }

    // MARK: Meal exclusion

    /// Carbs absorbing, then an unannounced meal for the 9 readings after them (or while its deviation is
    /// positive, or with IOB above twice the scheduled basal), else counted.
    @Test func mealExclusion() {
        var exclusion = Oref0.AutosensMealExclusion(carbRatio: 10, min5mCarbImpact: 8)
        var marks = ""
        let steps: [(carbs: Double?, deviation: Double, sens: Double, iob: Double, basal: Double?)] = [
            (nil, -1, 50, 0, 1), (3, 2, 50, 0, 1), (nil, 5, 50, 0, 1), (nil, -1, 50, 0, 1), (nil, 1, 50, 0, 1),
            (nil, -2, 50, 0, 1), (nil, -2, 50, 0, 1), (nil, -2, 50, 0, 1), (nil, -2, 50, 0, 1), (nil, -2, 50, 0, 1),
            (nil, -2, 50, 0, 1), (nil, -2, 50, 0, 1), (nil, -2, 50, 2.5, 1), (nil, -2, 50, 2.5, nil),
            (0.5, 3, 50, 0, 1), (40, 20, -1, 0, 1), (nil, 20, -1, 0, 1)
        ]
        typealias Kind = Oref0.AutosensMealExclusion.Kind
        let expected: [(Kind, Double, Double, Int)] = [
            (.nonMeal, 0, 0, 999), (.carbs, 1.4, 3, 1), (.carbs, 0, 3, 2), (.carbs, 0, 0, 3), (.unannounced, 0, 0, 4),
            (.unannounced, 0, 0, 5), (.unannounced, 0, 0, 6), (.unannounced, 0, 0, 7), (.unannounced, 0, 0, 8),
            (.unannounced, 0, 0, 9), (.nonMeal, 0, 0, 9), (.nonMeal, 0, 0, 9), (.unannounced, 0, 0, 10),
            (.nonMeal, 0, 0, 10), (.nonMeal, 0, 0, 10), (.carbs, 240, 40, 1), (.carbs, 440, 40, 2)
        ]
        for (index, (step, (kind, mealCOB, mealCarbs, counter))) in zip(steps, expected).enumerated() {
            if let carbs = step.carbs, carbs >= 1 {
                exclusion.add(carbs: carbs, marks: &marks)
            }
            let found = exclusion.classify(
                deviation: step.deviation, sens: step.sens, iob: step.iob, currentBasal: step.basal, marks: &marks
            )
            #expect(found == kind, "step \(index)")
            #expect(exclusion.mealCOB == mealCOB && exclusion.mealCarbs == mealCarbs, "step \(index)")
            #expect(exclusion.mealStartCounter == counter, "step \(index)")
        }
        #expect(marks == "3g()u()u()40g(")
    }

    /// After 60 readings of absorption the carbs end once under 0.5 g, whatever the deviation.
    @Test func mealAbsorptionEndsAfter60Readings() {
        var exclusion = Oref0.AutosensMealExclusion(carbRatio: 10, min5mCarbImpact: 8)
        var marks = ""
        exclusion.add(carbs: 1, marks: &marks)
        var kinds = [exclusion.classify(deviation: 1, sens: 1000, iob: 0, currentBasal: 1, marks: &marks)]
        for _ in 0 ..< 65 {
            kinds.append(exclusion.classify(deviation: 1, sens: 1000, iob: 0, currentBasal: 1, marks: &marks))
        }
        #expect(kinds.lastIndex(of: .carbs) == 61)
        #expect(kinds.dropFirst(62).allSatisfy { $0 == .nonMeal })
        #expect(marks == "1g(0g)")
    }

    // MARK: Ratio

    static func ratio(_ deviations: [Double], _ settings: Oref0.AutosensSettings = settings()) -> Oref0.AutosensResult {
        Oref0.autosensRatio(deviations: deviations, settings: settings)
    }

    /// Fewer than 96 deviations are padded with zeros, the median of an even count is the upper middle one,
    /// of an odd count the mean of the two middle ones; the maximum wins over a minimum above it.
    @Test func paddingMedianRatioAndLimits() {
        func expect(
            _ result: Oref0.AutosensResult, _ ratio: Double, _ newisf: Double, _ median: Double, _ limited: Bool,
            zeros: Int, sourceLocation: SourceLocation = #_sourceLocation
        ) {
            #expect(Self.same(result.ratio, ratio) && Self.same(result.newisf, newisf), sourceLocation: sourceLocation)
            #expect(result.median == median && result.isLimited == limited, sourceLocation: sourceLocation)
            #expect(result.zerosAdded == zeros, sourceLocation: sourceLocation)
        }
        expect(Self.ratio([-1.5, -2, 0.5]), 1, 50, 0, false, zeros: 17)
        expect(Self.ratio((0 ..< 100).map { Double($0 % 7 - 4) }), 0.84, 60, -1, false, zeros: 0)
        expect(Self.ratio((0 ..< 97).map { Double($0 % 5) - 1.5 } + [-0.75]), 1.08, 46, 0.5, false, zeros: 0)
        expect(Self.ratio(Array(repeating: 5, count: 11)), 1, 50, 0, false, zeros: 16)
        expect(
            Self.ratio(Array(repeating: -9, count: 11), Self.settings(autosensMin: 1.3, autosensMax: 1.2)),
            1.2,
            42,
            0,
            true,
            zeros: 16
        )
        expect(
            Self.ratio(Array(repeating: -9, count: 11), Self.settings(autosensMin: 0, autosensMax: 0)),
            0,
            .infinity,
            0,
            true,
            zeros: 16
        )
        expect(Self.ratio([-9], Self.settings(maxDailyBasal: 0)), .nan, .nan, 0, true, zeros: 18)
        expect(Self.ratio(Array(repeating: -1, count: 95)), 0.84, 60, -1, false, zeros: 0)
        expect(Self.ratio(Array(repeating: -1, count: 90)), 0.84, 60, -1, false, zeros: 1)
    }

    /// After each reading one deviation is taken off when there are more than the lookback; 0 stands for 96.
    @Test func lookbackTakesOneOffPerReading() {
        let pass = Oref0.AutosensPass(
            pushed: [-1, -2, -3, -4, -5, -6], readingEnds: [1, 3, 6], marks: "", startsAtRewind: false, settings: Self.settings()
        )
        #expect(pass.result(deviations: 2).deviations == 4)
        #expect(pass.result(deviations: 5).deviations == 5)
        #expect(pass.result(deviations: 0).deviations == 6)
    }

    @Test func percentile() {
        #expect(Oref0.percentile([], 0.5) == 0)
        #expect(Oref0.percentile([1, 2, 3], 0.5) == 2.5)
        #expect(Oref0.percentile([1, 2, 3, 4], 0.5) == 3)
        #expect(Oref0.percentile([1, 2, 3, 4], 0) == 1)
        #expect(Oref0.percentile([1, 2, 3, 4], 1) == 4)
    }
}
