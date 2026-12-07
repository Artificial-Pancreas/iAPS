import Foundation
import OrefCore
@testable import OrefIAPS
import OrefModels
import Testing

@Suite struct IAPSAutosensTests {
    private struct FakeError: Error, Equatable {}

    /// A detector that records its calls and answers from `results`, keyed by `deviations`.
    private final class FakeDetector {
        struct Call {
            let inputs: String
            let deviations: Int
            let clock: Date
            let timeZone: TimeZone
        }

        private(set) var calls: [Call] = []
        var results: [Int: Result<Autosens, FakeError>]

        init(short: Autosens, long: Autosens) {
            results = [96: .success(short), 288: .success(long)]
        }

        var detect: IAPSAlgorithm.AutosensDetector {
            { profile, glucose, pumpHistory, basalProfile, carbs, tempTargets, deviations, clock, timeZone in
                try self.calls.append(Call(
                    inputs: Inputs.text(profile, glucose, pumpHistory, basalProfile, carbs, tempTargets),
                    deviations: deviations,
                    clock: clock,
                    timeZone: timeZone
                ))
                return try self.results[deviations]!.get()
            }
        }
    }

    /// Synthetic inputs, every list non-empty: glucose every 5 minutes back from the clock.
    private struct Inputs {
        static let clock = Date(timeIntervalSince1970: 1_781_000_000)
        static let timeZone = TimeZone(identifier: "America/New_York")!

        var glucoseCount = 72

        var basalProfile: [BasalProfileEntry] {
            [BasalProfileEntry(start: "00:00:00", minutes: 0, rate: dec("0.9"))]
        }

        var profile: Profile {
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
                    displayTime: nil,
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

        var text: String {
            get throws { try Self.text(profile, glucose, pumpHistory, basalProfile, carbs, tempTargets) }
        }

        static func text(
            _ profile: Profile, _ glucose: [OrefGlucoseRecord], _ pumpHistory: [PumpHistoryEvent],
            _ basalProfile: [BasalProfileEntry], _ carbs: [CarbsEntry], _ tempTargets: [TempTarget]
        ) throws -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let parts = try [
                encoder.encode(profile), encoder.encode(glucose), encoder.encode(pumpHistory),
                encoder.encode(basalProfile), encoder.encode(carbs), encoder.encode(tempTargets)
            ]
            return parts.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n")
        }

        func autosens(_ detector: FakeDetector) throws -> Autosens {
            try IAPSAlgorithm.autosens(
                profile: profile, glucose: glucose, pumpHistory: pumpHistory, basalProfile: basalProfile,
                carbs: carbs, tempTargets: tempTargets, clock: Self.clock, timeZone: Self.timeZone,
                detect: detector.detect
            )
        }
    }

    private func detector(short: String, long: String) -> FakeDetector {
        FakeDetector(
            short: Autosens(ratio: dec(short), newisf: 96),
            long: Autosens(ratio: dec(long), newisf: 288)
        )
    }

    @Test(arguments: [0, 1, 71]) func tooFewGlucoseRecordsGiveRatioOneWithoutDetection(count: Int) throws {
        let detector = detector(short: "0.8", long: "0.9")
        let result = try Inputs(glucoseCount: count).autosens(detector)

        #expect(result.ratio == 1)
        #expect(result.newisf == nil)
        #expect(result.timestamp == nil)
        #expect(detector.calls.isEmpty)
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
        let detector = detector(short: "0.8", long: "0.9")
        let result = try Inputs(glucoseCount: 72).autosens(detector)

        #expect(detector.calls.count == 2)
        #expect(result.ratio == dec("0.8"))
    }

    @Test func detectsOver96Then288DeviationsWithTheSameInputsAndClock() throws {
        let inputs = Inputs(glucoseCount: 100)
        let detector = detector(short: "1", long: "1")
        _ = try inputs.autosens(detector)

        #expect(detector.calls.map(\.deviations) == [96, 288])
        let expected = try inputs.text
        for call in detector.calls {
            #expect(call.inputs == expected)
            #expect(call.clock == Inputs.clock)
            #expect(call.timeZone == Inputs.timeZone)
        }
    }

    @Test func lowerShortRatioWins() throws {
        let result = try Inputs().autosens(detector(short: "0.85", long: "1.1"))
        #expect(result.ratio == dec("0.85"))
        #expect(result.newisf == 96)
    }

    @Test func lowerLongRatioWins() throws {
        let result = try Inputs().autosens(detector(short: "1.1", long: "0.85"))
        #expect(result.ratio == dec("0.85"))
        #expect(result.newisf == 288)
    }

    @Test func tieGoesToTheLongRun() throws {
        let result = try Inputs().autosens(detector(short: "0.9", long: "0.9"))
        #expect(result.ratio == dec("0.9"))
        #expect(result.newisf == 288)
    }

    @Test func resultIsReturnedWhole() throws {
        let timestamp = Date(timeIntervalSince1970: 1_780_000_000)
        let detector = FakeDetector(
            short: Autosens(ratio: dec("0.7"), newisf: nil, timestamp: timestamp),
            long: Autosens(ratio: dec("1.2"), newisf: 40)
        )
        let result = try Inputs().autosens(detector)

        #expect(result.ratio == dec("0.7"))
        #expect(result.newisf == nil)
        #expect(result.timestamp == timestamp)
    }

    @Test func errorOfTheShortRunPropagatesBeforeTheLongRun() throws {
        let detector = detector(short: "0.8", long: "0.9")
        detector.results[96] = .failure(FakeError())

        #expect(throws: FakeError()) { try Inputs().autosens(detector) }
        #expect(detector.calls.map(\.deviations) == [96])
    }

    @Test func errorOfTheLongRunPropagates() throws {
        let detector = detector(short: "0.8", long: "0.9")
        detector.results[288] = .failure(FakeError())

        #expect(throws: FakeError()) { try Inputs().autosens(detector) }
        #expect(detector.calls.map(\.deviations) == [96, 288])
    }

    @Test func defaultDetectorIsNotImplemented() throws {
        let inputs = Inputs()
        #expect(throws: OrefCoreError.notImplemented(function: "autosens")) {
            try IAPSAlgorithm.autosens(
                profile: inputs.profile, glucose: inputs.glucose, pumpHistory: inputs.pumpHistory,
                basalProfile: inputs.basalProfile, carbs: inputs.carbs, tempTargets: inputs.tempTargets,
                clock: Inputs.clock, timeZone: Inputs.timeZone
            )
        }
    }

    @Test func notImplementedErrorIsReadable() {
        let error: any Error = OrefCoreError.notImplemented(function: "autosens")
        #expect("\(error)" == "autosens is not implemented in OrefCore")
        #expect(error.localizedDescription == "autosens is not implemented in OrefCore")
    }
}
