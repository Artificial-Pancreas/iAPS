import Foundation
@testable import OrefCore
@testable import OrefIAPS
import OrefModels
import Testing

@Suite struct IAPSAutosensTests {
    private struct FakeError: Error, Equatable {}

    /// A detector that records its calls and answers from `results`, keyed by `deviations`.
    private final class FakeDetector {
        private(set) var inputs: [Oref0.AutosensInputs] = []
        private(set) var lookbacks: [Int] = []
        var results: [Int: Oref0.AutosensResult]
        var error: FakeError?

        init(short: Oref0.AutosensResult, long: Oref0.AutosensResult) {
            results = [96: short, 288: long]
        }

        var detect: IAPSAlgorithm.AutosensDetector {
            { inputs in
                self.inputs.append(inputs)
                if let error = self.error { throw error }
                return { deviations in
                    self.lookbacks.append(deviations)
                    return self.results[deviations]!
                }
            }
        }
    }

    private static func result(_ ratio: Double, newisf: Double) -> Oref0.AutosensResult {
        Oref0.AutosensResult(ratio: ratio, newisf: newisf, deviations: 0, zerosAdded: 0, median: 0, isLimited: false)
    }

    /// Synthetic inputs, every list non-empty: glucose every 5 minutes back from the clock.
    private struct Inputs {
        static let clock = Date(timeIntervalSince1970: 1_781_000_000)
        static let timeZone = TimeZone(identifier: "America/New_York")!

        var glucoseCount = 72

        var basalProfile: [BasalProfileEntry] {
            [BasalProfileEntry(start: "00:00:00", minutes: 0, rate: dec("0.9"))]
        }

        static var baseProfile: Profile {
            Profile(
                curve: .rapidActing,
                basalProfile: [BasalProfileEntry(start: "00:00:00", minutes: 0, rate: dec("1.1"))],
                carbRatios: CarbRatios(units: .grams, schedule: [CarbRatioEntry(start: "00:00:00", offset: 0, ratio: 10)]),
                isfProfile: InsulinSensitivities(
                    units: .mgdL, userPreferredUnits: .mgdL,
                    sensitivities: [InsulinSensitivityEntry(sensitivity: 50, offset: 0, start: "00:00:00")]
                ),
                bgTargets: BGTargets(
                    units: .mgdL, userPreferredUnits: .mgdL,
                    targets: [BGTargetEntry(low: 100, high: 100, start: "00:00:00", offset: 0)]
                ),
                carbRatio: 10,
                iaps: OrefSettings(),
                dynamicVariables: ProfileCase.neutralDynamicVariables
            )
        }

        var glucose: [OrefGlucoseRecord] {
            (0 ..< glucoseCount).map { index in
                let date = Self.clock.addingTimeInterval(-300 * Double(index))
                return OrefGlucoseRecord(
                    date: Int(date.timeIntervalSince1970 * 1000),
                    dateString: date.ISO8601Format(),
                    sgv: 100 + index % 7,
                    glucose: 100 + index % 7,
                    type: "sgv",
                    noise: nil
                )
            }
        }

        var pumpHistory: [PumpHistoryEvent] {
            [PumpHistoryEvent(id: "bolus", type: .bolus, timestamp: Self.clock.addingTimeInterval(-3600), amount: dec("1.5"))]
        }

        var carbs: [CarbsEntry] {
            [CarbsEntry(
                id: "carbs", createdAt: Self.clock.addingTimeInterval(-7200), actualDate: nil, carbs: 20, fat: nil,
                protein: nil, fiber: nil, note: nil, enteredBy: nil, isFPU: nil
            )]
        }

        var tempTargets: [TempTarget] {
            [TempTarget(
                id: "target", name: nil, createdAt: Self.clock.addingTimeInterval(-1800), targetTop: 140,
                targetBottom: 140, duration: 60, enteredBy: nil, reason: nil
            )]
        }

        var profile = Self.baseProfile

        func autosens(_ detector: FakeDetector) throws -> Autosens {
            try IAPSAlgorithm.autosens(
                profile: profile, glucose: glucose, pumpHistory: pumpHistory, basalProfile: basalProfile,
                carbs: carbs, tempTargets: tempTargets, clock: Self.clock, timeZone: Self.timeZone,
                detect: detector.detect
            )
        }
    }

    private func detector(short: Double, long: Double) -> FakeDetector {
        FakeDetector(short: Self.result(short, newisf: 96), long: Self.result(long, newisf: 288))
    }

    @Test(arguments: [0, 1, 71]) func tooFewGlucoseRecordsGiveRatioOneWithoutDetection(count: Int) throws {
        let detector = detector(short: 0.8, long: 0.9)
        let result = try Inputs(glucoseCount: count).autosens(detector)

        #expect(result.ratio == 1)
        #expect(result.newisf == nil)
        #expect(result.timestamp == nil)
        #expect(detector.inputs.isEmpty)
    }

    @Test func tooFewGlucoseRecordsDoNotReachTheDefaultDetector() throws {
        let inputs = Inputs(glucoseCount: 71)
        let result = try IAPSAlgorithm.autosens(
            profile: inputs.profile, glucose: inputs.glucose, pumpHistory: [], basalProfile: [], carbs: [],
            tempTargets: [], clock: Inputs.clock, timeZone: Inputs.timeZone
        )
        #expect(result.ratio == 1)
        #expect(result.newisf == nil)
    }

    @Test func seventyTwoGlucoseRecordsAreEnough() throws {
        let detector = detector(short: 0.8, long: 0.9)
        let result = try Inputs(glucoseCount: 72).autosens(detector)

        #expect(detector.inputs.count == 1)
        #expect(result.ratio == dec("0.8"))
    }

    /// One detection of the inputs, read for 96 and then 288 deviations.
    @Test func detectsOnceForBoth96And288Deviations() throws {
        let detector = detector(short: 1, long: 1)
        _ = try Inputs(glucoseCount: 100).autosens(detector)

        #expect(detector.inputs.count == 1)
        #expect(detector.lookbacks == [96, 288])
    }

    /// The inputs as the detection reads them: numbers as `Double`, carbs at their creation, the profile's
    /// schedule as set without a temp target, the pump's schedule apart.
    @Test func inputsOfTheDetection() throws {
        var inputs = Inputs(glucoseCount: 72)
        inputs.profile.sens = 45
        inputs.profile.maxDailyBasal = 1.4
        inputs.profile.autosensMin = 0.7
        inputs.profile.autosensMax = 1.2
        inputs.profile.min5mCarbImpact = 8
        inputs.profile.carbRatio = 12
        inputs.profile.rewindResetsAutosens = true
        inputs.profile.temptargetSet = true
        inputs.profile.exerciseMode = true
        inputs.profile.dynamicVariables.useOverride = true
        inputs.profile.dynamicVariables.overridePercentage = 50
        inputs.profile.dynamicVariables.basal = true
        let detector = detector(short: 1, long: 1)
        _ = try inputs.autosens(detector)

        let read = try #require(detector.inputs.first)
        let settings = read.settings
        #expect(settings.insulin.basalSchedule == [Oref0.BasalScheduleEntry(minutes: 0, rate: 1.1)])
        #expect(settings.insulin.temptargetSet == false)
        #expect(settings.insulin.autosensRatio == nil)
        #expect(settings.pumpBasalSchedule == [Oref0.BasalScheduleEntry(minutes: 0, rate: 0.9)])
        #expect(settings.sensitivities == [Oref0.SensitivityScheduleEntry(minutes: 0, sensitivity: 50)])
        #expect(settings.sens == 45 && settings.maxDailyBasal == 1.4)
        #expect(settings.autosensMin == 0.7 && settings.autosensMax == 1.2)
        #expect(settings.carbRatio == 12 && settings.min5mCarbImpact == 8)
        #expect(settings.rewindResetsAutosens && settings.countsTempTargets)

        #expect(read.pumpHistory == inputs.pumpHistory.map(IAPSAlgorithm.iobRecord))
        #expect(read.carbs == [Oref0.CarbRecord(date: Inputs.clock.addingTimeInterval(-7200), carbs: 20)])
        #expect(read.glucose == inputs.glucose.map(IAPSAlgorithm.mealReading))
        #expect(read.tempTargets == [
            Oref0.TempTargetRecord(start: Inputs.clock.addingTimeInterval(-1800), duration: 60, top: 140, bottom: 140)
        ])
        #expect(read.clock == Inputs.clock)
        #expect(read.timeZone == Inputs.timeZone)
    }

    @Test(arguments: [
        (false, false, false),
        (true, false, true),
        (false, true, true),
        (true, true, true)
    ])  func tempTargetsCountWithHighTempTargetOrExerciseMode(highTarget: Bool, exercise: Bool, counts: Bool) throws {
        var inputs = Inputs()
        inputs.profile.highTemptargetRaisesSensitivity = highTarget
        inputs.profile.exerciseMode = exercise
        let detector = detector(short: 1, long: 1)
        _ = try inputs.autosens(detector)
        #expect(detector.inputs.first?.settings.countsTempTargets == counts)
    }

    @Test func aRewindIsReadAsSuch() {
        let event = PumpHistoryEvent(id: "rewind", type: .rewind, timestamp: Inputs.clock)
        #expect(IAPSAlgorithm.iobRecord(event) == Oref0.PumpHistoryRecord(kind: .rewind, id: "rewind", timestamp: Inputs.clock))
    }

    @Test func lowerShortRatioWins() throws {
        let result = try Inputs().autosens(detector(short: 0.85, long: 1.1))
        #expect(result.ratio == dec("0.85"))
        #expect(result.newisf == 96)
    }

    @Test func lowerLongRatioWins() throws {
        let result = try Inputs().autosens(detector(short: 1.1, long: 0.85))
        #expect(result.ratio == dec("0.85"))
        #expect(result.newisf == 288)
    }

    @Test func tieGoesToTheLongRun() throws {
        let result = try Inputs().autosens(detector(short: 0.9, long: 0.9))
        #expect(result.ratio == dec("0.9"))
        #expect(result.newisf == 288)
    }

    /// A ratio that is not a number loses to the 24 h detection, whichever it is.
    @Test func aShortRatioNotANumberLosesToTheLongRun() throws {
        let result = try Inputs().autosens(detector(short: .nan, long: 1.1))
        #expect(result.ratio == dec("1.1"))
        #expect(result.newisf == 288)
    }

    /// The app's model cannot hold a ratio that is not a number.
    @Test(arguments: [(0.8, Double.nan), (.infinity, .infinity)]) func aRatioThatIsNotANumberThrows(short: Double, long: Double) {
        #expect(throws: IAPSAutosensError.ratioNotANumber) { try Inputs().autosens(detector(short: short, long: long)) }
    }

    /// An adjusted ISF that is not finite is none; -0 is 0.
    @Test func adjustedISFThatIsNotFiniteIsNone() throws {
        let detector = FakeDetector(short: Self.result(0, newisf: .infinity), long: Self.result(1, newisf: 50))
        let result = try Inputs().autosens(detector)
        #expect(result.ratio == 0 && result.newisf == nil)

        detector.results[96] = Self.result(-0.0, newisf: -.infinity)
        #expect(try Inputs().autosens(detector).newisf == nil)
        detector.results[96] = Self.result(0.5, newisf: -0.0)
        let negativeZero = try Inputs().autosens(detector)
        #expect(negativeZero.newisf == 0 && negativeZero.newisf?.isSignMinus == false)
    }

    @Test func anErrorOfTheDetectionPropagates() throws {
        let detector = detector(short: 0.8, long: 0.9)
        detector.error = FakeError()

        #expect(throws: FakeError()) { try Inputs().autosens(detector) }
        #expect(detector.lookbacks.isEmpty)
    }
}
