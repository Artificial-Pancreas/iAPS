import Foundation
@testable import OrefCore
import OrefModels
import Testing

/// `Oref0.insulinHistory` against `lib/iob/history.js` of oref0: the doses and the temp basals it returns
/// for the same profile, pump history, autosens and clock.
struct InsulinHistoryTests {
    /// 2026-06-10T12:00:00Z
    static let now = 1_781_092_800_000.0
    static let clock = Date(timeIntervalSince1970: now / 1000)

    /// What differs from a profile of 1 U/h all day and a target of 100 mg/dL, in UTC.
    struct Setup: Sendable {
        var zone = "UTC"
        /// minutes of the day, U/h
        var schedule: [(Int, Decimal)] = [(0, 1)]
        var currentBasal = 1.0
        var suspendZerosIOB = false
        var exerciseMode = false
        var temptargetSet: Bool?
        var target = 100.0
        var halfBasalExerciseTarget = 160.0
        /// the ratio
        var autosens: Decimal?
        var zeroTempDuration: Double?

        func profile() throws -> Profile {
            var profile = try IOBCase.plainProfile(clock: InsulinHistoryTests.clock, timeZone: .gmt)
            profile.basalProfile = schedule.map { BasalProfileEntry(start: "", minutes: $0.0, rate: $0.1) }
            profile.currentBasal = currentBasal
            profile.suspendZerosIOB = suspendZerosIOB
            profile.exerciseMode = exerciseMode
            profile.temptargetSet = temptargetSet
            profile.minBG = target
            profile.maxBG = target
            profile.halfBasalExerciseTarget = halfBasalExerciseTarget
            return profile
        }
    }

    /// A pump history record, at minutes from `now`.
    enum Record: Sendable {
        case bolus(Double, Decimal?)
        /// U/h
        case temp(Double, Decimal?)
        case percentTemp(Double, Decimal?)
        /// minutes
        case duration(Double, Decimal?)
        case suspend(Double)
        case resume(Double)
        case alarm(Double)

        var event: PumpHistoryEvent {
            func at(_ minutes: Double) -> Date { InsulinHistoryTests.clock.addingTimeInterval(minutes * 60) }
            switch self {
            case let .bolus(minutes, amount):
                return PumpHistoryEvent(id: "", type: .bolus, timestamp: at(minutes), amount: amount)
            case let .temp(minutes, rate):
                return PumpHistoryEvent(id: "", type: .tempBasal, timestamp: at(minutes), rate: rate, temp: .absolute)
            case let .percentTemp(minutes, rate):
                return PumpHistoryEvent(id: "", type: .tempBasal, timestamp: at(minutes), rate: rate, temp: .percent)
            case let .duration(minutes, duration):
                return PumpHistoryEvent(id: "", type: .tempBasalDuration, timestamp: at(minutes), durationMin: duration)
            case let .suspend(minutes):
                return PumpHistoryEvent(id: "", type: .pumpSuspend, timestamp: at(minutes))
            case let .resume(minutes):
                return PumpHistoryEvent(id: "", type: .pumpResume, timestamp: at(minutes))
            case let .alarm(minutes):
                return PumpHistoryEvent(id: "", type: .pumpAlarm, timestamp: at(minutes))
            }
        }
    }

    struct Case: CustomTestStringConvertible, Sendable {
        let name: String
        let setup: Setup
        /// in the pump history's order
        let records: [Record]
        let doses: [Oref0.InsulinDose]
        /// milliseconds from `now`, U/h (nil: the record has none), minutes
        let temps: [(Double, Double?, Double?)]

        init(_ name: String, _ setup: Setup, _ records: [Record], doses: [Oref0.InsulinDose], temps: [(Double, Double?, Double?)]) {
            self.name = name
            self.setup = setup
            self.records = records
            self.doses = doses
            self.temps = temps
        }

        var testDescription: String { name }

        func history() throws -> Oref0.InsulinHistory {
            try Oref0.insulinHistory(
                profile: setup.profile(),
                pumpHistory: records.map(\.event),
                autosens: setup.autosens.map { Autosens(ratio: $0, newisf: nil) },
                clock: InsulinHistoryTests.clock,
                zeroTempDuration: setup.zeroTempDuration,
                timeZone: try #require(TimeZone(identifier: setup.zone))
            )
        }
    }

    /// A bolus, at milliseconds from `now`.
    static func b(_ offset: Double, _ insulin: Double) -> Oref0.InsulinDose {
        Oref0.InsulinDose(date: now + offset, insulin: insulin, kind: .bolus)
    }

    /// A temp basal step, at milliseconds from `now`.
    static func s(_ offset: Double, _ insulin: Double) -> Oref0.InsulinDose {
        Oref0.InsulinDose(date: now + offset, insulin: insulin, kind: .basal)
    }

    @Test(arguments: cases) func matchesOref0(_ input: Case) throws {
        let history = try input.history()
        #expect(history.doses == input.doses)

        try #require(history.tempBasals.count == input.temps.count)
        for (tempBasal, expected) in zip(history.tempBasals, input.temps) {
            #expect(tempBasal.date == Self.now + expected.0)
            #expect(expected.1.map { tempBasal.rate == $0 } ?? tempBasal.rate.isNaN)
            #expect(tempBasal.duration == expected.2)
        }
    }

    /// oref0 does not return here: the exercise-mode ratio is 20 / 0.
    @Test func endlessStepsThrow() {
        let input = Case(
            "",
            Setup(exerciseMode: true, temptargetSet: true, target: 120, halfBasalExerciseTarget: 80),
            [.duration(-20, 10), .temp(-20, 2)],
            doses: [],
            temps: []
        )
        #expect(throws: InsulinHistoryError.endlessTempBasalSteps) { try input.history() }
    }

    /// oref0's own doses and temp basals: `lib/iob/history.js` in the case's time zone.
    static let cases: [Case] = [
        Case(
            "a bolus and a temp basal",
            Setup(),
            [.bolus(-30, 1), .duration(-60, 15), .temp(-60, 2)],
            doses: [s(-3600000, 0.05), s(-3420000, 0.05), s(-3240000, 0.05), s(-3060000, 0.05), s(-2880000, 0.05), b(-1800000, 1)],
            temps: [(-3600000, 2, 15), (60000, 0, 0)]
        ),
        Case(
            "a bolus of 0 U and one without amount",
            Setup(),
            [.bolus(-10, 0), .bolus(-20, nil), .bolus(-30, 0.5)],
            doses: [b(-1800000, 0.5), b(-600000, 0)],
            temps: [(60000, 0, 0)]
        ),
        Case(
            "a record later than the one before it is left out",
            Setup(),
            [.bolus(-10, 1), .bolus(-5, 2), .bolus(-20, 3)],
            doses: [b(-1200000, 3), b(-600000, 1)],
            temps: [(60000, 0, 0)]
        ),
        Case(
            "a record after now is left out",
            Setup(),
            [.bolus(1, 1), .duration(2, 30), .temp(2, 3), .bolus(0, 2), .bolus(-20, 3)],
            doses: [b(-1200000, 3), b(0, 2)],
            temps: [(60000, 0, 0)]
        ),
        Case(
            "a record of no use moves the limit as well",
            Setup(),
            [.alarm(-50), .bolus(-40, 1), .duration(-45, 5), .temp(-45, 2), .bolus(-60, 3)],
            doses: [b(-3600000, 3)],
            temps: [(60000, 0, 0)]
        ),
        Case(
            "a percent temp is no temp, and moves the limit",
            Setup(),
            [.duration(-30, 10), .percentTemp(-30, 150), .bolus(-20, 1), .bolus(-40, 2)],
            doses: [b(-2400000, 2)],
            temps: [(60000, 0, 0)]
        ),
        Case(
            "the same bolus twice counts twice",
            Setup(),
            [.bolus(-20, 1), .bolus(-20, 1)],
            doses: [b(-1200000, 1), b(-1200000, 1)],
            temps: [(60000, 0, 0)]
        ),
        Case(
            "the same temp twice: the first is left with no time",
            Setup(),
            [.duration(-20, 10), .temp(-20, 2), .duration(-20, 10), .temp(-20, 2)],
            doses: [s(-1200000, 0.05), s(-1000000, 0.05), s(-800000, 0.05)],
            temps: [(-1200000, 2, 0), (-1200000, 2, 10), (60000, 0, 0)]
        ),
        Case(
            "two temps of one instant: the later record counts",
            Setup(),
            [.duration(-20, 10), .temp(-20, 3), .temp(-20, 2)],
            doses: [s(-1200000, 0.05), s(-1000000, 0.05), s(-800000, 0.05)],
            temps: [(-1200000, 3, 0), (-1200000, 2, 10), (60000, 0, 0)]
        ),
        Case(
            "the duration record after the temp",
            Setup(),
            [.temp(-20, 2), .duration(-20, 10)],
            doses: [s(-1200000, 0.05), s(-1000000, 0.05), s(-800000, 0.05)],
            temps: [(-1200000, 2, 10), (60000, 0, 0)]
        ),
        Case(
            "the duration record anywhere",
            Setup(),
            [.duration(-20, 10), .bolus(-15, 1), .temp(-20, 2), .bolus(-30, 1)],
            doses: [b(-1800000, 1), s(-1200000, 0.05), s(-1000000, 0.05), s(-800000, 0.05)],
            temps: [(-1200000, 2, 10), (60000, 0, 0)]
        ),
        Case(
            "a duration record after now still counts",
            Setup(),
            [.duration(5, 10), .temp(5, 2), .duration(-20, 5), .temp(-20, 2), .duration(-20, 10)],
            doses: [s(-1200000, 0.05), s(-1050000, 0.05)],
            temps: [(-1200000, 2, 5), (60000, 0, 0)]
        ),
        Case(
            "a temp without duration record",
            Setup(),
            [.temp(-20, 2)],
            doses: [],
            temps: [(-1200000, 2, nil), (60000, 0, 0)]
        ),
        Case(
            "a temp without duration record takes that of the temp read before it",
            Setup(),
            [.duration(-10, 5), .temp(-10, 2), .temp(-40, 3)],
            doses: [s(-2400000, 0.05), s(-2300000, 0.05), s(-2200000, 0.05), s(-600000, 0.05), s(-450000, 0.05)],
            temps: [(-2400000, 3, 5), (-600000, 2, 5), (60000, 0, 0)]
        ),
        Case(
            "a duration record without minutes",
            Setup(),
            [.duration(-10, 5), .temp(-10, 2), .duration(-40, nil), .temp(-40, 3)],
            doses: [s(-600000, 0.05), s(-450000, 0.05)],
            temps: [(-2400000, 3, nil), (-600000, 2, 5), (60000, 0, 0)]
        ),
        Case(
            "a duration record without temp",
            Setup(),
            [.duration(-20, 10)],
            doses: [],
            temps: [(60000, 0, 0)]
        ),
        Case(
            "a temp without rate",
            Setup(),
            [.duration(-10, 5), .temp(-10, 2), .duration(-20, 30), .temp(-20, nil)],
            doses: [s(-600000, 0.05), s(-450000, 0.05)],
            temps: [(-1200000, nil, 10), (-600000, 2, 5), (60000, 0, 0)]
        ),
        Case(
            "overlapping temps",
            Setup(),
            [.duration(-15, 10), .temp(-15, 0.4), .duration(-20, 30), .temp(-20, 2)],
            doses: [s(-1200000, 0.05), s(-1050000, 0.05), s(-900000, -0.05), s(-600000, -0.05)],
            temps: [(-1200000, 2, 5), (-900000, 0.4, 10), (60000, 0, 0)]
        ),
        Case(
            "a temp with a gap before the next",
            Setup(),
            [.duration(-10, 5), .temp(-10, 2), .duration(-40, 10), .temp(-40, 0)],
            doses: [s(-2400000, -0.05), s(-2200000, -0.05), s(-2000000, -0.05), s(-600000, 0.05), s(-450000, 0.05)],
            temps: [(-2400000, 0, 10), (-600000, 2, 5), (60000, 0, 0)]
        ),
        Case(
            "a running temp ends a minute past now",
            Setup(),
            [.duration(-10, 30), .temp(-10, 2.5)],
            doses: [s(-600000, 0.05), s(-490000, 0.05), s(-380000, 0.05), s(-270000, 0.05), s(-160000, 0.05), s(-50000, 0.05)],
            temps: [(-600000, 2.5, 11), (60000, 0, 0)]
        ),
        Case(
            "a zero temp of 30 minutes",
            Setup(zeroTempDuration: 30),
            [.duration(-10, 30), .temp(-10, 2.5)],
            doses: [s(-600000, 0.05), s(-490000, 0.05), s(-380000, 0.05), s(-270000, 0.05), s(-160000, 0.05), s(-50000, 0.05), s(60000, -0.05), s(240000, -0.05), s(420000, -0.05), s(600000, -0.05), s(780000, -0.05), s(960000, -0.05), s(1140000, -0.05), s(1320000, -0.05), s(1500000, -0.05), s(1680000, -0.05)],
            temps: [(-600000, 2.5, 11), (60000, 0, 30)]
        ),
        Case(
            "a zero temp alone, 0.8 U/h",
            Setup(schedule: [(0, 0.8)], zeroTempDuration: 20),
            [],
            doses: [s(60000, -0.05), s(300000, -0.05), s(540000, -0.05), s(780000, -0.05), s(1020000, -0.05)],
            temps: [(60000, 0, 20)]
        ),
        Case(
            "amounts round to 0.01 U, counts to whole steps",
            Setup(),
            [.duration(-5, 5), .temp(-5, 1.3), .duration(-10, 5), .temp(-10, 0.7), .duration(-20, 7.7), .temp(-20, 1.33), .duration(-40, 20), .temp(-40, 0.3), .duration(-50, 5), .temp(-50, 0), .duration(-55, 5), .temp(-55, 1.02), .duration(-58, 3), .temp(-58, 1)],
            doses: [s(-3000000, -0.05), s(-2850000, -0.05), s(-2400000, -0.05), s(-2160000, -0.05), s(-1920000, -0.05), s(-1680000, -0.05), s(-1440000, -0.05), s(-1200000, 0.05), s(-600000, -0.05), s(-300000, 0.05)],
            temps: [(-3480000, 1, 3), (-3300000, 1.02, 5), (-3000000, 0, 5), (-2400000, 0.3, 20), (-1200000, 1.33, 7.7), (-600000, 0.7, 5), (-300000, 1.3, 5), (60000, 0, 0)]
        ),
        Case(
            "seconds and a fraction of a minute",
            Setup(),
            [.duration(-20.5, 12.3), .temp(-20.5, 2.35)],
            doses: [s(-1230000, 0.05), s(-1107000, 0.05), s(-984000, 0.05), s(-861000, 0.05), s(-738000, 0.05), s(-615000, 0.05)],
            temps: [(-1230000, 2.35, 12.3), (60000, 0, 0)]
        ),
        Case(
            "split at a schedule boundary, each part against its own rate",
            Setup(schedule: [(0, 1), (705, 2)]),
            [.duration(-30, 25), .temp(-30, 3)],
            doses: [s(-1800000, 0.05), s(-1710000, 0.05), s(-1620000, 0.05), s(-1530000, 0.05), s(-1440000, 0.05), s(-1350000, 0.05), s(-1260000, 0.05), s(-1170000, 0.05), s(-1080000, 0.05), s(-990000, 0.05), s(-900000, 0.05), s(-700000, 0.05), s(-500000, 0.05)],
            temps: [(-1800000, 3, 25), (60000, 0, 0)]
        ),
        Case(
            "longer than 30 minutes",
            Setup(),
            [.duration(-50, 45), .temp(-50, 1.6)],
            doses: [s(-3000000, 0.05), s(-2700000, 0.05), s(-2400000, 0.05), s(-2100000, 0.05), s(-1800000, 0.05), s(-1500000, 0.05), s(-1200000, 0.05), s(-900000, 0.05), s(-600000, 0.05)],
            temps: [(-3000000, 1.6, 45), (60000, 0, 0)]
        ),
        Case(
            "a rate of the schedule below the minimum: no steps",
            Setup(schedule: [(0, 1), (800, 0.005)]),
            [.bolus(-5, 1), .duration(-20, 10), .temp(-20, 2)],
            doses: [b(-300000, 1)],
            temps: [(-1200000, 2, 10), (60000, 0, 0)]
        ),
        Case(
            "an empty schedule: current_basal",
            Setup(schedule: [], currentBasal: 0.4),
            [.duration(-20, 15), .temp(-20, 2)],
            doses: [s(-1200000, 0.05), s(-1087500, 0.05), s(-975000, 0.05), s(-862500, 0.05), s(-750000, 0.05), s(-637500, 0.05), s(-525000, 0.05), s(-412500, 0.05)],
            temps: [(-1200000, 2, 15), (60000, 0, 0)]
        ),
        Case(
            "autosens ratio",
            Setup(autosens: 1.2),
            [.duration(-20, 15), .temp(-20, 2)],
            doses: [s(-1200000, 0.05), s(-975000, 0.05), s(-750000, 0.05), s(-525000, 0.05)],
            temps: [(-1200000, 2, 15), (60000, 0, 0)]
        ),
        Case(
            "autosens ratio of 0 scales nothing",
            Setup(autosens: 0),
            [.duration(-20, 15), .temp(-20, 2)],
            doses: [s(-1200000, 0.05), s(-1020000, 0.05), s(-840000, 0.05), s(-660000, 0.05), s(-480000, 0.05)],
            temps: [(-1200000, 2, 15), (60000, 0, 0)]
        ),
        Case(
            "exercise mode, target 120",
            Setup(exerciseMode: true, temptargetSet: true, target: 120, autosens: 1.2),
            [.duration(-20, 15), .temp(-20, 2)],
            doses: [s(-1200000, 0.05), s(-1050000, 0.05), s(-900000, 0.05), s(-750000, 0.05), s(-600000, 0.05), s(-450000, 0.05)],
            temps: [(-1200000, 2, 15), (60000, 0, 0)]
        ),
        Case(
            "exercise mode, target 120, half-basal target 0",
            Setup(exerciseMode: true, temptargetSet: true, target: 120, halfBasalExerciseTarget: 0),
            [.duration(-20, 15), .temp(-20, 2)],
            doses: [s(-1200000, 0.05), s(-1050000, 0.05), s(-900000, 0.05), s(-750000, 0.05), s(-600000, 0.05), s(-450000, 0.05)],
            temps: [(-1200000, 2, 15), (60000, 0, 0)]
        ),
        Case(
            "exercise mode, target 140, half-basal target 120",
            Setup(exerciseMode: true, temptargetSet: true, target: 140, halfBasalExerciseTarget: 120),
            [.duration(-20, 15), .temp(-20, 2)],
            doses: [s(-1200000, 0.05), s(-1087500, 0.05), s(-975000, 0.05), s(-862500, 0.05), s(-750000, 0.05), s(-637500, 0.05), s(-525000, 0.05), s(-412500, 0.05)],
            temps: [(-1200000, 2, 15), (60000, 0, 0)]
        ),
        Case(
            "exercise mode, target 105",
            Setup(exerciseMode: true, temptargetSet: true, target: 105, autosens: 1.2),
            [.duration(-20, 15), .temp(-20, 2)],
            doses: [s(-1200000, 0.05), s(-1020000, 0.05), s(-840000, 0.05), s(-660000, 0.05), s(-480000, 0.05)],
            temps: [(-1200000, 2, 15), (60000, 0, 0)]
        ),
        Case(
            "exercise mode, target 104: autosens",
            Setup(exerciseMode: true, temptargetSet: true, target: 104, autosens: 1.2),
            [.duration(-20, 15), .temp(-20, 2)],
            doses: [s(-1200000, 0.05), s(-975000, 0.05), s(-750000, 0.05), s(-525000, 0.05)],
            temps: [(-1200000, 2, 15), (60000, 0, 0)]
        ),
        Case(
            "exercise mode without temp target: autosens",
            Setup(exerciseMode: true, target: 120, autosens: 1.2),
            [.duration(-20, 15), .temp(-20, 2)],
            doses: [s(-1200000, 0.05), s(-975000, 0.05), s(-750000, 0.05), s(-525000, 0.05)],
            temps: [(-1200000, 2, 15), (60000, 0, 0)]
        ),
        Case(
            "a temp target without exercise mode: autosens",
            Setup(temptargetSet: true, target: 120, autosens: 0.8),
            [.duration(-20, 15), .temp(-20, 2)],
            doses: [s(-1200000, 0.05), s(-1050000, 0.05), s(-900000, 0.05), s(-750000, 0.05), s(-600000, 0.05), s(-450000, 0.05)],
            temps: [(-1200000, 2, 15), (60000, 0, 0)]
        ),
        Case(
            "exercise mode, half-basal target 100: a ratio of 0, autosens not used",
            Setup(exerciseMode: true, temptargetSet: true, target: 120, halfBasalExerciseTarget: 100, autosens: 1.2),
            [.duration(-20, 15), .temp(-20, 2)],
            doses: [s(-1200000, 0.05), s(-1020000, 0.05), s(-840000, 0.05), s(-660000, 0.05), s(-480000, 0.05)],
            temps: [(-1200000, 2, 15), (60000, 0, 0)]
        ),
        Case(
            "exercise mode, half-basal target 90: a negative ratio",
            Setup(exerciseMode: true, temptargetSet: true, target: 120, halfBasalExerciseTarget: 90),
            [.duration(-20, 5), .temp(-20, 2)],
            doses: [s(-1200000, 0.05), s(-1140000, 0.05), s(-1080000, 0.05), s(-1020000, 0.05), s(-960000, 0.05)],
            temps: [(-1200000, 2, 5), (60000, 0, 0)]
        ),
        Case(
            "suspended inside a temp, suspend_zeros_iob off",
            Setup(),
            [.resume(-15), .suspend(-22), .duration(-30, 20), .temp(-30, 2)],
            doses: [s(-1800000, 0.05), s(-1628571.4284667969, 0.05), s(-1457142.8571777344, 0.05), s(-1285714.2856445312, 0.05), s(-1114285.7143554688, 0.05), s(-942857.1428222656, 0.05), s(-771428.5715332031, 0.05)],
            temps: [(-1800000, 2, 20), (60000, 0, 0)]
        ),
        Case(
            "suspended inside a temp, suspend_zeros_iob on",
            Setup(suspendZerosIOB: true),
            [.resume(-15), .suspend(-22), .duration(-30, 20), .temp(-30, 2)],
            doses: [s(-1800000, 0.05), s(-1640000, 0.05), s(-1480000, 0.05), s(-1320000, -0.05), s(-1110000, -0.05), s(-900000, 0.05), s(-750000, 0.05)],
            temps: [(-1800000, 2, 20), (60000, 0, 0)]
        ),
        Case(
            "suspended before the history, suspend_zeros_iob off",
            Setup(),
            [.duration(-20, 10), .temp(-20, 2), .resume(-460)],
            doses: [s(-1200000, 0.05), s(-1000000, 0.05), s(-800000, 0.05)],
            temps: [(-1200000, 2, 10), (60000, 0, 0)]
        ),
        Case(
            "suspended before the history, suspend_zeros_iob on",
            Setup(suspendZerosIOB: true),
            [.duration(-20, 10), .temp(-20, 2), .resume(-460)],
            doses: [s(-28800000, -0.05), s(-28628571.428466797, -0.05), s(-28457142.857177734, -0.05), s(-28285714.28564453, -0.05), s(-28114285.71435547, -0.05), s(-27942857.142822266, -0.05), s(-27771428.571533203, -0.05), s(-1200000, 0.05), s(-1000000, 0.05), s(-800000, 0.05)],
            temps: [(-1200000, 2, 10), (60000, 0, 0)]
        ),
        Case(
            "resumed more than 8 h ago, suspend_zeros_iob on",
            Setup(suspendZerosIOB: true),
            [.duration(-20, 10), .temp(-20, 2), .resume(-481)],
            doses: [s(-1200000, 0.05), s(-1000000, 0.05), s(-800000, 0.05)],
            temps: [(-1200000, 2, 10), (60000, 0, 0)]
        ),
        Case(
            "still suspended, suspend_zeros_iob on",
            Setup(suspendZerosIOB: true),
            [.suspend(-8), .duration(-20, 30), .temp(-20, 2)],
            doses: [s(-1200000, 0.05), s(-1020000, 0.05), s(-840000, 0.05), s(-660000, 0.05), s(-480000, -0.05), s(-320000, -0.05), s(-160000, -0.05)],
            temps: [(-1200000, 2, 21), (60000, 0, 0)]
        ),
        Case(
            "still suspended, suspend_zeros_iob on, zero temp",
            Setup(suspendZerosIOB: true, zeroTempDuration: 10),
            [.suspend(-8), .duration(-20, 30), .temp(-20, 2)],
            doses: [s(-1200000, 0.05), s(-1020000, 0.05), s(-840000, 0.05), s(-660000, 0.05), s(-480000, -0.05), s(-320000, -0.05), s(-160000, -0.05)],
            temps: [(-1200000, 2, 21), (60000, 0, 10)]
        ),
        Case(
            "a suspend after now, suspend_zeros_iob on",
            Setup(suspendZerosIOB: true),
            [.suspend(5), .duration(-20, 30), .temp(-20, 2)],
            doses: [s(-1200000, 0.05), s(-1020000, 0.05), s(-840000, 0.05), s(-660000, 0.05), s(-480000, 0.05), s(-300000, 0.05), s(-120000, 0.05)],
            temps: [(-1200000, 2, 21), (60000, 0, 0)]
        ),
        Case(
            "the schedule in the time zone: a boundary at 17:30 +05:45",
            Setup(zone: "Asia/Kathmandu", schedule: [(0, 1), (1050, 2)]),
            [.duration(-30, 25), .temp(-30, 3)],
            doses: [s(-1800000, 0.05), s(-1710000, 0.05), s(-1620000, 0.05), s(-1530000, 0.05), s(-1440000, 0.05), s(-1350000, 0.05), s(-1260000, 0.05), s(-1170000, 0.05), s(-1080000, 0.05), s(-990000, 0.05), s(-900000, 0.05), s(-700000, 0.05), s(-500000, 0.05)],
            temps: [(-1800000, 3, 25), (60000, 0, 0)]
        ),
        Case(
            "the schedule in the time zone: a boundary at 11:30 UTC is none",
            Setup(zone: "Asia/Kathmandu", schedule: [(0, 1), (690, 2)]),
            [.duration(-40, 25), .temp(-40, 3)],
            doses: [s(-2400000, 0.05), s(-2212500, 0.05), s(-2025000, 0.05), s(-1837500, 0.05), s(-1650000, 0.05), s(-1462500, 0.05), s(-1275000, 0.05), s(-1087500, 0.05)],
            temps: [(-2400000, 3, 25), (60000, 0, 0)]
        )
    ]
}
