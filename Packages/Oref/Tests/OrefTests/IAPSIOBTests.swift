import Foundation
import OrefCore
@testable import OrefIAPS
import OrefModels
import Testing

@Suite struct IAPSIOBTests {
    private struct FakeError: Error, Equatable {}

    /// A core that records its calls and answers with `result`.
    private final class FakeCore {
        struct Call {
            let profile: Profile
            let pumpHistory: [PumpHistoryEvent]
            let autosens: Autosens?
            let clock: Date
            let timeZone: TimeZone
        }

        private(set) var calls: [Call] = []
        var result: Result<[IOBEntry], FakeError> = .success(Inputs.entries)

        var calculate: IAPSAlgorithm.IOBCalculator {
            { profile, pumpHistory, autosens, clock, timeZone in
                self.calls.append(Call(
                    profile: profile, pumpHistory: pumpHistory, autosens: autosens, clock: clock, timeZone: timeZone
                ))
                return try self.result.get()
            }
        }

        /// The profile of the only call.
        var profile: Profile {
            get throws {
                try #require(calls.count == 1)
                return calls[0].profile
            }
        }
    }

    /// Synthetic inputs: a three-entry basal schedule and an override that scales basal to 70 %.
    private struct Inputs {
        /// not on a whole millisecond
        static let clock = Date(timeIntervalSince1970: 1_781_000_000.123_456)
        static let timeZone = TimeZone(identifier: "Pacific/Auckland")!

        static let entries = [
            IOBEntry(
                iob: dec("1.234"), activity: dec("0.0123"), basaliob: dec("0.234"), bolusiob: 1,
                netbasalinsulin: dec("0.35"), bolusinsulin: 2,
                iobWithZeroTemp: IOBEntry.WithZeroTemp(
                    iob: dec("1.1"), activity: dec("0.01"), basaliob: dec("0.1"), bolusiob: 1,
                    netbasalinsulin: dec("0.2"), bolusinsulin: 2, time: clock
                ),
                lastBolusTime: 1_780_999_000_000,
                lastTemp: IOBEntry.LastTemp(
                    rate: dec("0.4"), timestamp: nil, started_at: nil, date: 1_780_999_500_000, duration: dec("12.5")
                ),
                time: clock
            )
        ]

        var useOverride = true
        var percentage = "70"
        var basal = true
        var rates = ["0.85", "1.1", "0.05"]
        var autosens: Autosens? = Autosens(ratio: dec("1.15"), newisf: 43, timestamp: Date(timeIntervalSince1970: 1_780_990_000))

        var profile: Profile {
            var dynamicVariables = ProfileCase.neutralDynamicVariables
            dynamicVariables.useOverride = useOverride
            dynamicVariables.overridePercentage = dec(percentage)
            dynamicVariables.basal = basal

            var profile = Profile(
                curve: .ultraRapid,
                basalProfile: rates.enumerated().map { index, rate in
                    BasalProfileEntry(start: ProfileCaseGenerator.start(index * 360), minutes: index * 360, rate: dec(rate))
                },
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
                dynamicVariables: dynamicVariables
            )
            profile.currentBasal = 0.85
            profile.maxDailyBasal = 1.1
            profile.maxBasal = 3
            profile.dia = 7
            profile.sens = 50
            profile.suspendZerosIOB = true
            return profile
        }

        var pumpHistory: [PumpHistoryEvent] {
            [
                PumpHistoryEvent(
                    id: "duration", type: .tempBasalDuration, timestamp: Self.clock.addingTimeInterval(-900), durationMin: 30
                ),
                PumpHistoryEvent(
                    id: "temp", type: .tempBasal, timestamp: Self.clock.addingTimeInterval(-900), rate: dec("1.6"),
                    temp: .absolute
                ),
                PumpHistoryEvent(id: "bolus", type: .bolus, timestamp: Self.clock.addingTimeInterval(-3600), amount: dec("1.5"))
            ]
        }

        func iob(_ core: FakeCore) throws -> [IOBEntry] {
            try IAPSAlgorithm.iob(
                profile: profile, pumpHistory: pumpHistory, autosens: autosens, clock: Self.clock,
                timeZone: Self.timeZone, calculate: core.calculate
            )
        }
    }

    private static func text(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try String(decoding: encoder.encode(value), as: UTF8.self)
    }

    /// `profile` with its basal schedule replaced by `schedule`.
    private static func text(_ profile: Profile, schedule: [BasalProfileEntry]) throws -> String {
        var profile = profile
        profile.basalProfile = schedule
        return try text(profile)
    }

    // MARK: - Basal scaling

    @Test func withoutAnOverrideTheProfileIsPassedUnchanged() throws {
        let inputs = Inputs(useOverride: false, percentage: "100")
        let core = FakeCore()
        _ = try inputs.iob(core)

        #expect(try Self.text(core.profile) == Self.text(inputs.profile))
    }

    /// Products as `Double` gives them, which the decimal products (0.595, 0.77, 0.035 …) are not always.
    @Test(arguments: [
        ("70", [0.595, 0.77, 0.034999999999999996]),
        ("110", [0.935, 1.2100000000000002, 0.05500000000000001]),
        ("33", [0.2805, 0.36300000000000004, 0.0165]),
        ("100.5", [0.8542499999999998, 1.1055, 0.050249999999999996]),
        // 0.05 × 0.2 is 0.010000000000000002: the last percentage that needs no clamp
        ("20", [0.17, 0.22000000000000003, 0.010000000000000002])
    ]) func overrideScalesEveryRate(percentage: String, expected: [Double]) throws {
        let inputs = Inputs(percentage: percentage)
        let core = FakeCore()
        _ = try inputs.iob(core)

        let scaled = try core.profile.basalProfile
        #expect(scaled.map(\.rate.double) == expected)
        #expect(scaled.map(\.rate) == expected.map { dec("\($0)") })
        #expect(scaled.map(\.minutes) == [0, 360, 720])
        #expect(scaled.map(\.start) == ["00:00:00", "06:00:00", "12:00:00"])
    }

    /// A rate the lookup accepts stays at the minimum when the override would take it under: the lookup
    /// rejects a whole schedule with one rate under 0.01 U/h, and the calculation throws then.
    @Test(arguments: [
        ("19", [0.1615, 0.20900000000000002, 0.01]),
        ("10", [0.085, 0.11000000000000001, 0.01]),
        ("1", [0.01, 0.011000000000000001, 0.01]),
        ("0", [0.01, 0.01, 0.01])
    ]) func overrideDoesNotTakeARateUnderTheMinimum(percentage: String, expected: [Double]) throws {
        let inputs = Inputs(percentage: percentage)
        let core = FakeCore()
        _ = try inputs.iob(core)

        let scaled = try core.profile.basalProfile
        #expect(scaled.map(\.rate.double) == expected)
        #expect(scaled.map(\.rate) == expected.map { dec("\($0)") })
        #expect(scaled.allSatisfy { $0.rate.double >= ProfileLookup.minimumBasalRate })
    }

    @Test func rateAtTheMinimumStaysThereUnderAnOverrideBelow100() throws {
        let core = FakeCore()
        _ = try Inputs(percentage: "50", rates: ["0.01", "0.02"]).iob(core)

        #expect(try core.profile.basalProfile.map(\.rate.double) == [0.01, 0.01])
    }

    /// A schedule the lookup rejects as it is stays rejected: the override does not lift a rate that is
    /// under the minimum before scaling.
    @Test func rateUnderTheMinimumBeforeScalingIsNotLifted() throws {
        let core = FakeCore()
        _ = try Inputs(percentage: "50", rates: ["0", "0.008", "0.5"]).iob(core)

        #expect(try core.profile.basalProfile.map(\.rate.double) == [0, 0.004, 0.25])
    }

    @Test func overrideScaledRule() {
        #expect(IAPSAlgorithm.overrideScaled(0.05, by: 0.19) == 0.01)
        #expect(IAPSAlgorithm.overrideScaled(0.05, by: 0.2) == 0.010000000000000002)
        #expect(IAPSAlgorithm.overrideScaled(0.01, by: 1.5) == 0.015)
        #expect(IAPSAlgorithm.overrideScaled(0.009, by: 2) == 0.018)
        #expect(IAPSAlgorithm.overrideScaled(0, by: 0.5) == 0)
        #expect(IAPSAlgorithm.overrideScaled(.nan, by: 0.5).isNaN)
        #expect(IAPSAlgorithm.overrideScaled(0.05, by: .nan).isNaN)
    }

    @Test func rateIsMultipliedByTheQuotientNotDividedLast() throws {
        // 2.675 × 1.2 is 3.2099999999999995, while 2.675 × 120 / 100 is 3.21
        let core = FakeCore()
        _ = try Inputs(percentage: "120", rates: ["2.675"]).iob(core)

        #expect(try core.profile.basalProfile.map(\.rate.double) == [3.2099999999999995])
    }

    @Test func scaledRatesAreNotRounded() throws {
        let core = FakeCore()
        _ = try Inputs(percentage: "33", rates: ["0.123456789"]).iob(core)

        #expect(try core.profile.basalProfile.map(\.rate.double) == [0.04074074037])
    }

    @Test(arguments: [
        (false, "70", true),
        (true, "100", true),
        (true, "100.0", true),
        (true, "70", false),
        (false, "100", false)
    ]) func withOneConditionOffTheProfileIsPassedUnchanged(useOverride: Bool, percentage: String, basal: Bool) throws {
        let inputs = Inputs(useOverride: useOverride, percentage: percentage, basal: basal)
        let core = FakeCore()
        _ = try inputs.iob(core)

        #expect(try Self.text(core.profile) == Self.text(inputs.profile))
    }

    @Test func emptyScheduleStaysEmpty() throws {
        let inputs = Inputs(rates: [])
        let core = FakeCore()
        _ = try inputs.iob(core)

        #expect(try core.profile.basalProfile.isEmpty)
        #expect(try Self.text(core.profile) == Self.text(inputs.profile))
    }

    @Test func scalingLeavesTheRestOfTheProfileUntouched() throws {
        let inputs = Inputs()
        let core = FakeCore()
        _ = try inputs.iob(core)

        let received = try core.profile
        #expect(received.currentBasal == 0.85)
        #expect(received.maxDailyBasal == 1.1)
        #expect(received.maxBasal == 3)
        #expect(received.dynamicVariables.overridePercentage == 70)
        #expect(received.basalProfile.map(\.rate) != inputs.profile.basalProfile.map(\.rate))
        #expect(try Self.text(received, schedule: []) == Self.text(inputs.profile, schedule: []))
    }

    @Test func callersProfileIsNotMutated() throws {
        let profile = Inputs().profile
        let before = try Self.text(profile)
        let core = FakeCore()
        _ = try IAPSAlgorithm.iob(
            profile: profile, pumpHistory: [], autosens: nil, clock: Inputs.clock, timeZone: Inputs.timeZone,
            calculate: core.calculate
        )

        #expect(try Self.text(profile) == before)
        #expect(profile.basalProfile.map(\.rate) == [dec("0.85"), dec("1.1"), dec("0.05")])
        #expect(try core.profile.basalProfile.map(\.rate.double) == [0.595, 0.77, 0.034999999999999996])
    }

    // MARK: - The other inputs and the result

    @Test func autosensIsPassedThrough() throws {
        let inputs = Inputs()
        let core = FakeCore()
        _ = try inputs.iob(core)

        let received = try #require(core.calls.first?.autosens)
        #expect(received.ratio == dec("1.15"))
        #expect(received.newisf == 43)
        #expect(received.timestamp == Date(timeIntervalSince1970: 1_780_990_000))
    }

    @Test func missingAutosensStaysMissing() throws {
        let core = FakeCore()
        _ = try Inputs(autosens: nil).iob(core)

        #expect(core.calls.count == 1)
        #expect(core.calls.first?.autosens == nil)
    }

    @Test func pumpHistoryIsPassedAsGiven() throws {
        let inputs = Inputs()
        let core = FakeCore()
        _ = try inputs.iob(core)

        #expect(core.calls.first?.pumpHistory == inputs.pumpHistory)
    }

    @Test func clockAndTimeZoneReachTheCoreAsGiven() throws {
        let core = FakeCore()
        _ = try Inputs().iob(core)

        #expect(core.calls.count == 1)
        #expect(core.calls.first?.clock == Inputs.clock)
        #expect(core.calls.first?.clock.timeIntervalSince1970 == 1_781_000_000.123_456)
        #expect(core.calls.first?.timeZone == Inputs.timeZone)
    }

    @Test func resultOfTheCoreIsReturnedWhole() throws {
        let result = try Inputs().iob(FakeCore())
        #expect(result == Inputs.entries)
    }

    @Test func coreErrorPropagates() throws {
        let core = FakeCore()
        core.result = .failure(FakeError())

        #expect(throws: FakeError()) { try Inputs().iob(core) }
        #expect(core.calls.count == 1)
    }
}
