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
            let settings: Oref0.IOBSettings
            let pumpHistory: [Oref0.PumpHistoryRecord]
            let clock: Date
            let timeZone: TimeZone
        }

        private(set) var calls: [Call] = []
        var result: Result<Oref0.IOBResult, FakeError> = .success(Inputs.result)

        var calculate: IAPSAlgorithm.IOBCalculator {
            { settings, pumpHistory, clock, timeZone in
                self.calls.append(Call(settings: settings, pumpHistory: pumpHistory, clock: clock, timeZone: timeZone))
                return try self.result.get()
            }
        }

        /// The settings of the only call.
        var settings: Oref0.IOBSettings {
            get throws {
                try #require(calls.count == 1)
                return calls[0].settings
            }
        }

        /// The rates of the basal schedule of the only call.
        var rates: [Double] {
            get throws { try settings.basalSchedule.map(\.rate) }
        }
    }

    /// Synthetic inputs: a three-entry basal schedule and an override that scales basal to 70 %.
    private struct Inputs {
        /// not on a whole millisecond
        static let clock = Date(timeIntervalSince1970: 1_781_000_000.123_456)
        static let timeZone = TimeZone(identifier: "Pacific/Auckland")!

        static func total(_ iob: Double) -> Oref0.IOBTotal {
            Oref0.IOBTotal(iob: iob, activity: 0.0123, basaliob: 0.234, bolusiob: 1, netbasalinsulin: 0.35, bolusinsulin: 2)
        }

        static let result = Oref0.IOBResult(
            ticks: [
                Oref0.IOBResult.Tick(time: 1_781_000_000_123, total: total(1.234), withZeroTemp: total(1.1)),
                Oref0.IOBResult.Tick(time: 1_781_000_300_123, total: total(1.2), withZeroTemp: total(1))
            ],
            lastBolusTime: 1_780_999_000_000,
            lastTemp: Oref0.IOBResult.LastTemp(date: 1_780_999_500_000, rate: 0.4, duration: 12.5)
        )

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
            profile.minBG = 95
            profile.maxBG = 115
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

    // MARK: - Basal scaling

    @Test func withoutAnOverrideTheScheduleIsPassedAsItIs() throws {
        let core = FakeCore()
        _ = try Inputs(useOverride: false, percentage: "100").iob(core)

        #expect(try core.settings.basalSchedule == [
            Oref0.BasalScheduleEntry(minutes: 0, rate: 0.85),
            Oref0.BasalScheduleEntry(minutes: 360, rate: 1.1),
            Oref0.BasalScheduleEntry(minutes: 720, rate: 0.05)
        ])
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
        let core = FakeCore()
        _ = try Inputs(percentage: percentage).iob(core)

        #expect(try core.rates == expected)
        #expect(try core.settings.basalSchedule.map(\.minutes) == [0, 360, 720])
    }

    /// A rate the lookup accepts stays at the minimum when the override would take it under: the lookup
    /// rejects a whole schedule with one rate under 0.01 U/h, and the calculation throws then.
    @Test(arguments: [
        ("19", [0.1615, 0.20900000000000002, 0.01]),
        ("10", [0.085, 0.11000000000000001, 0.01]),
        ("1", [0.01, 0.011000000000000001, 0.01]),
        ("0", [0.01, 0.01, 0.01])
    ]) func overrideDoesNotTakeARateUnderTheMinimum(percentage: String, expected: [Double]) throws {
        let core = FakeCore()
        _ = try Inputs(percentage: percentage).iob(core)

        #expect(try core.rates == expected)
        #expect(try core.rates.allSatisfy { $0 >= ProfileLookup.minimumBasalRate })
    }

    @Test func rateAtTheMinimumStaysThereUnderAnOverrideBelow100() throws {
        let core = FakeCore()
        _ = try Inputs(percentage: "50", rates: ["0.01", "0.02"]).iob(core)

        #expect(try core.rates == [0.01, 0.01])
    }

    /// A schedule the lookup rejects as it is stays rejected: the override does not lift a rate that is
    /// under the minimum before scaling.
    @Test func rateUnderTheMinimumBeforeScalingIsNotLifted() throws {
        let core = FakeCore()
        _ = try Inputs(percentage: "50", rates: ["0", "0.008", "0.5"]).iob(core)

        #expect(try core.rates == [0, 0.004, 0.25])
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

        #expect(try core.rates == [3.2099999999999995])
    }

    @Test func scaledRatesAreNotRounded() throws {
        let core = FakeCore()
        _ = try Inputs(percentage: "33", rates: ["0.123456789"]).iob(core)

        #expect(try core.rates == [0.04074074037])
    }

    /// A scaled rate is what a `Decimal` holds of the product: 0 for one of 1e128 or more, so the schedule
    /// is rejected. Not scaled, the same rate is passed as it is.
    @Test func scaledRateADecimalCannotHoldIsZero() throws {
        let core = FakeCore()
        _ = try Inputs(percentage: "20000", rates: ["1e127", "1"]).iob(core)
        // 1e127 × 200 is 2e129
        try #require(try core.rates == [0, 200])

        #expect(throws: InsulinHistoryError.basalRateBelowMinimum) {
            try IAPSAlgorithm.iob(
                profile: Inputs(percentage: "20000", rates: ["1e127", "1"]).profile, pumpHistory: [], autosens: nil,
                clock: Inputs.clock, timeZone: Inputs.timeZone
            )
        }

        let unscaled = FakeCore()
        _ = try Inputs(useOverride: false, rates: ["1e127", "1"]).iob(unscaled)
        #expect(try unscaled.rates == [1E127, 1])
    }

    @Test(arguments: [
        (false, "70", true),
        (true, "100", true),
        (true, "100.0", true),
        (true, "70", false),
        (false, "100", false)
    ]) func withOneConditionOffTheScheduleIsNotScaled(useOverride: Bool, percentage: String, basal: Bool) throws {
        let core = FakeCore()
        _ = try Inputs(useOverride: useOverride, percentage: percentage, basal: basal).iob(core)

        #expect(try core.rates == [0.85, 1.1, 0.05])
    }

    @Test func emptyScheduleStaysEmpty() throws {
        let core = FakeCore()
        _ = try Inputs(rates: []).iob(core)

        #expect(try core.settings.basalSchedule.isEmpty)
    }

    @Test func scalingChangesNothingButTheSchedule() throws {
        let scaled = FakeCore()
        _ = try Inputs().iob(scaled)
        let plain = FakeCore()
        _ = try Inputs(useOverride: false).iob(plain)

        var expected = try plain.settings
        #expect(try scaled.settings != expected)
        expected.basalSchedule = try scaled.settings.basalSchedule
        #expect(try scaled.settings == expected)
        #expect(try scaled.settings.currentBasal == 0.85)
    }

    // MARK: - Settings

    @Test func settingsAreWhatTheProfileAndAutosensSay() throws {
        var profile = Inputs(useOverride: false).profile
        profile.useCustomPeakTime = true
        profile.insulinPeakTime = 62.5
        profile.exerciseMode = true
        profile.temptargetSet = true
        profile.halfBasalExerciseTarget = 140
        profile.autosensMax = 1.3

        #expect(IAPSAlgorithm.iobSettings(profile: profile, autosens: Inputs().autosens) == Oref0.IOBSettings(
            dia: 7,
            curve: .ultraRapid,
            useCustomPeakTime: true,
            insulinPeakTime: 62.5,
            currentBasal: 0.85,
            basalSchedule: [
                Oref0.BasalScheduleEntry(minutes: 0, rate: 0.85),
                Oref0.BasalScheduleEntry(minutes: 360, rate: 1.1),
                Oref0.BasalScheduleEntry(minutes: 720, rate: 0.05)
            ],
            suspendZerosIOB: true,
            exerciseMode: true,
            temptargetSet: true,
            minBG: 95,
            maxBG: 115,
            halfBasalExerciseTarget: 140,
            autosensMax: 1.3,
            autosensRatio: 1.15
        ))
    }

    @Test(arguments: [(nil, false), (false, false), (true, true)] as [(Bool?, Bool)])  func tempTargetNotSaidIsNotSet(
        given: Bool?,
        expected: Bool
    ) {
        var profile = Inputs().profile
        profile.temptargetSet = given
        #expect(IAPSAlgorithm.iobSettings(profile: profile, autosens: nil).temptargetSet == expected)
    }

    @Test func missingAutosensStaysMissing() throws {
        let core = FakeCore()
        _ = try Inputs(autosens: nil).iob(core)

        #expect(core.calls.count == 1)
        #expect(try core.settings.autosensRatio == nil)
    }

    /// A ratio of 0 is passed as 0, and one that is not a number as NaN: neither stands for no autosens here.
    @Test func autosensRatioIsPassedAsItIs() {
        let profile = Inputs().profile
        func ratio(_ ratio: Decimal) -> Double? {
            IAPSAlgorithm.iobSettings(profile: profile, autosens: Autosens(ratio: ratio, newisf: nil)).autosensRatio
        }
        #expect(ratio(dec("1.15")) == 1.15)
        #expect(ratio(0) == 0)
        #expect(ratio(.nan)?.isNaN == true)
    }

    /// A rate that is not a number is passed as NaN, scaled or not, and the calculation rejects the schedule.
    @Test(arguments: [false, true]) func scheduleRateThatIsNotANumber(useOverride: Bool) throws {
        var profile = Inputs(useOverride: useOverride).profile
        profile.basalProfile[1] = BasalProfileEntry(start: "06:00:00", minutes: 360, rate: .nan)

        let rates = IAPSAlgorithm.iobSettings(profile: profile, autosens: nil).basalSchedule.map(\.rate)
        #expect(rates[1].isNaN || (useOverride && rates[1] == 0))
        #expect(throws: InsulinHistoryError.basalRateBelowMinimum) {
            try IAPSAlgorithm.iob(
                profile: profile, pumpHistory: [], autosens: nil, clock: Inputs.clock, timeZone: Inputs.timeZone
            )
        }
    }

    // MARK: - Pump history

    @Test func pumpHistoryIsPassedInItsOrder() throws {
        let inputs = Inputs()
        let core = FakeCore()
        _ = try inputs.iob(core)

        let at = inputs.pumpHistory.map(\.timestamp)
        #expect(core.calls.first?.pumpHistory == [
            Oref0.PumpHistoryRecord(kind: .tempBasalDuration, id: "duration", timestamp: at[0], duration: 30),
            Oref0.PumpHistoryRecord(kind: .tempBasal, id: "temp", timestamp: at[1], rate: 1.6),
            Oref0.PumpHistoryRecord(kind: .bolus, id: "bolus", timestamp: at[2], amount: 1.5)
        ])
    }

    /// Of the numbers of a record only the one its type has is read.
    @Test(arguments: [
        (EventType.bolus, Oref0.PumpHistoryRecord.Kind.bolus),
        (.tempBasal, .tempBasal),
        (.tempBasalDuration, .tempBasalDuration),
        (.pumpSuspend, .pumpSuspend),
        (.pumpResume, .pumpResume),
        (.smb, .other),
        (.mealBolus, .other),
        (.isExternal, .other),
        (.nsTempBasal, .other),
        (.rewind, .other),
        (.pumpAlarm, .other),
        (.journalCarbs, .journalCarbs),
        (.bolusWizard, .bolusWizard)
    ]) func recordOfEachType(type: EventType, kind: Oref0.PumpHistoryRecord.Kind) {
        let event = PumpHistoryEvent(
            id: "id", type: type, timestamp: Inputs.clock, amount: dec("2.35"), duration: 7, durationMin: dec("29.9"),
            rate: dec("0.85"), deliveredUnits: 3, temp: .absolute
        )
        #expect(IAPSAlgorithm.iobRecord(event) == Oref0.PumpHistoryRecord(
            kind: kind,
            id: "id",
            timestamp: event.timestamp,
            amount: kind == .bolus ? 2.35 : nil,
            rate: kind == .tempBasal ? 0.85 : nil,
            isPercentTemp: false,
            duration: kind == .tempBasalDuration ? 29.9 : nil
        ))
    }

    /// A number the record lacks stays missing, 0 is 0, and what is not a number is NaN.
    @Test func numbersOfARecord() {
        func record(_ type: EventType, _ number: Decimal?) -> Oref0.PumpHistoryRecord {
            IAPSAlgorithm.iobRecord(PumpHistoryEvent(
                id: "id", type: type, timestamp: Inputs.clock, amount: number, durationMin: number, rate: number
            ))
        }
        #expect(record(.bolus, nil).amount == nil)
        #expect(record(.bolus, 0).amount == 0)
        #expect(record(.bolus, .nan).amount?.isNaN == true)
        #expect(record(.bolus, dec("0.05")).amount == 0.05)
        #expect(record(.tempBasal, nil).rate == nil)
        #expect(record(.tempBasal, 0).rate == 0)
        #expect(record(.tempBasal, .nan).rate?.isNaN == true)
        #expect(record(.tempBasalDuration, nil).duration == nil)
        #expect(record(.tempBasalDuration, 0).duration == 0)
        #expect(record(.tempBasalDuration, .nan).duration?.isNaN == true)
        #expect(record(.tempBasalDuration, dec("-5")).duration == -5)
    }

    @Test(arguments: [
        (TempType.percent, true),
        (.absolute, false),
        (nil, false)
    ] as [(TempType?, Bool)])  func percentTemp(temp: TempType?, expected: Bool) {
        let event = PumpHistoryEvent(id: "id", type: .tempBasal, timestamp: Inputs.clock, rate: 150, temp: temp)
        #expect(IAPSAlgorithm.iobRecord(event).isPercentTemp == expected)
        #expect(IAPSAlgorithm.iobRecord(event).rate == 150)
    }

    // MARK: - The clock and the result

    @Test func clockAndTimeZoneReachTheCoreAsGiven() throws {
        let core = FakeCore()
        _ = try Inputs().iob(core)

        #expect(core.calls.count == 1)
        #expect(core.calls.first?.clock == Inputs.clock)
        #expect(core.calls.first?.clock.timeIntervalSince1970 == 1_781_000_000.123_456)
        #expect(core.calls.first?.timeZone == Inputs.timeZone)
    }

    /// One entry per tick; only the first has the last bolus time and the last temp.
    @Test func entriesOfTheResult() throws {
        let entries = try Inputs().iob(FakeCore())

        let first = Date(timeIntervalSince1970: 1_781_000_000.123)
        let second = Date(timeIntervalSince1970: 1_781_000_300.123)
        let lastTempStart = Date(timeIntervalSince1970: 1_780_999_500)
        #expect(entries == [
            IOBEntry(
                iob: dec("1.234"), activity: dec("0.0123"), basaliob: dec("0.234"), bolusiob: 1,
                netbasalinsulin: dec("0.35"), bolusinsulin: 2,
                iobWithZeroTemp: IOBEntry.WithZeroTemp(
                    iob: dec("1.1"), activity: dec("0.0123"), basaliob: dec("0.234"), bolusiob: 1,
                    netbasalinsulin: dec("0.35"), bolusinsulin: 2, time: entries[0].time ?? .distantPast
                ),
                lastBolusTime: 1_780_999_000_000,
                lastTemp: IOBEntry.LastTemp(
                    rate: dec("0.4"), timestamp: lastTempStart, started_at: lastTempStart, date: 1_780_999_500_000,
                    duration: dec("12.5")
                ),
                time: entries[0].time
            ),
            IOBEntry(
                iob: dec("1.2"), activity: dec("0.0123"), basaliob: dec("0.234"), bolusiob: 1,
                netbasalinsulin: dec("0.35"), bolusinsulin: 2,
                iobWithZeroTemp: IOBEntry.WithZeroTemp(
                    iob: 1, activity: dec("0.0123"), basaliob: dec("0.234"), bolusiob: 1,
                    netbasalinsulin: dec("0.35"), bolusinsulin: 2, time: entries[1].time ?? .distantPast
                ),
                lastBolusTime: nil,
                lastTemp: nil,
                time: entries[1].time
            )
        ])
        // the times are those of the ticks, to the millisecond of their JSON text
        #expect(try entries.map { try #require($0.time).timeIntervalSince1970 }.map { ($0 * 1000).rounded() } == [
            (first.timeIntervalSince1970 * 1000).rounded(), (second.timeIntervalSince1970 * 1000).rounded()
        ])
        #expect(entries[0].lastTemp?.timestamp == lastTempStart)
    }

    /// Without a last temp only its `date` is set, to 0; without a last bolus the time is 0.
    @Test func resultWithoutLastTempAndBolus() throws {
        let core = FakeCore()
        core.result = .success(Oref0.IOBResult(ticks: Inputs.result.ticks, lastBolusTime: 0, lastTemp: nil))
        let entries = try Inputs().iob(core)

        #expect(entries[0].lastBolusTime == 0)
        #expect(entries[0].lastTemp == IOBEntry.LastTemp(rate: nil, timestamp: nil, started_at: nil, date: 0, duration: nil))
        #expect(entries[1].lastBolusTime == nil)
        #expect(entries[1].lastTemp == nil)
    }

    @Test func resultWithoutTicksHasNoEntries() throws {
        let core = FakeCore()
        core.result = .success(Oref0.IOBResult(ticks: [], lastBolusTime: 5, lastTemp: Inputs.result.lastTemp))
        #expect(try Inputs().iob(core).isEmpty)
    }

    /// Each number as its shortest digits; 0 for one a `Decimal` cannot hold.
    @Test func numbersOfTheResult() throws {
        let core = FakeCore()
        let total = Oref0.IOBTotal(
            iob: 0.07, activity: -0.0003, basaliob: .nan, bolusiob: .infinity, netbasalinsulin: 0.1 + 0.2, bolusinsulin: -0.0
        )
        core.result = .success(Oref0.IOBResult(
            ticks: [Oref0.IOBResult.Tick(time: 1_781_000_000_123, total: total, withZeroTemp: total)],
            lastBolusTime: 0,
            lastTemp: Oref0.IOBResult.LastTemp(date: 1_780_999_500_000, rate: 0.30000000000000004, duration: 2.67)
        ))
        let entry = try #require(try Inputs().iob(core).first)

        #expect(entry.iob == dec("0.07"))
        #expect(entry.activity == dec("-0.0003"))
        #expect(entry.basaliob == 0)
        #expect(entry.bolusiob == 0)
        #expect(entry.netbasalinsulin == dec("0.30000000000000004"))
        #expect(entry.bolusinsulin == 0)
        #expect(entry.iobWithZeroTemp?.iob == dec("0.07"))
        #expect(entry.iobWithZeroTemp?.basaliob == 0)
        #expect(entry.lastTemp?.rate == dec("0.30000000000000004"))
        #expect(entry.lastTemp?.duration == dec("2.67"))
        #expect(entry.lastTemp?.date == dec("1780999500000"))
    }

    // MARK: - With the calculation

    /// A temp basal cut a minute past the clock: 160 s, a duration of 2.67 minutes in the entry.
    @Test func lastTempDurationIsRoundedTo2Decimals() throws {
        let clock = Date(timeIntervalSince1970: 1_781_000_000)
        let start = clock.addingTimeInterval(-100)
        let entries = try IAPSAlgorithm.iob(
            profile: Inputs(useOverride: false).profile,
            pumpHistory: [
                PumpHistoryEvent(id: "duration", type: .tempBasalDuration, timestamp: start, durationMin: 30),
                PumpHistoryEvent(id: "temp", type: .tempBasal, timestamp: start, rate: dec("1.6"), temp: .absolute),
                PumpHistoryEvent(id: "bolus", type: .bolus, timestamp: clock.addingTimeInterval(-3600), amount: dec("1.5"))
            ],
            autosens: nil, clock: clock, timeZone: Inputs.timeZone
        )

        #expect(entries.count == 48)
        #expect(entries[0].lastTemp == IOBEntry.LastTemp(
            rate: dec("1.6"), timestamp: start, started_at: start, date: dec("1780999900000"), duration: dec("2.67")
        ))
        #expect(entries[0].lastBolusTime == 1_780_996_400_000)
        #expect(entries[0].time == clock)
        #expect(entries[47].time == clock.addingTimeInterval(235 * 60))
        #expect(entries.dropFirst().allSatisfy { $0.lastTemp == nil && $0.lastBolusTime == nil })
    }

    /// A schedule with a rate under the minimum is what the calculation reports, whatever else is wrong.
    @Test func scheduleBelowTheMinimumIsReportedFirst() throws {
        // a scheduled basal beyond the largest number: an endless temp basal
        var profile = Inputs(useOverride: false, rates: ["1", "1", "1"]).profile
        profile.exerciseMode = true
        profile.temptargetSet = true
        profile.minBG = 120
        profile.maxBG = 120
        profile.halfBasalExerciseTarget = 100
        profile.autosensMax = .greatestFiniteMagnitude
        let pumpHistory = [
            PumpHistoryEvent(
                id: "duration", type: .tempBasalDuration, timestamp: Inputs.clock.addingTimeInterval(-1200), durationMin: 10
            ),
            PumpHistoryEvent(
                id: "temp", type: .tempBasal, timestamp: Inputs.clock.addingTimeInterval(-1200), rate: 2, temp: .absolute
            )
        ]
        func iob(_ profile: Profile) throws -> [IOBEntry] {
            try IAPSAlgorithm.iob(
                profile: profile, pumpHistory: pumpHistory, autosens: nil, clock: Inputs.clock, timeZone: Inputs.timeZone
            )
        }
        #expect(throws: InsulinHistoryError.endlessTempBasalSteps) { try iob(profile) }

        profile.basalProfile[2] = BasalProfileEntry(start: "12:00:00", minutes: 720, rate: dec("0.0099"))
        #expect(throws: InsulinHistoryError.basalRateBelowMinimum) { try iob(profile) }
    }

    @Test func coreErrorPropagates() throws {
        let core = FakeCore()
        core.result = .failure(FakeError())

        #expect(throws: FakeError()) { try Inputs().iob(core) }
        #expect(core.calls.count == 1)
    }
}
