import Foundation
@testable import OrefCore
import Testing

/// `Oref0.insulinHistory` against `lib/iob/history.js` of oref0: the doses and the temp basals it returns
/// for the same settings, pump history and clock.
struct InsulinHistoryTests {
    /// 2026-06-10T12:00:00Z
    static let now = 1_781_092_800_000.0
    static let clock = Date(timeIntervalSince1970: now / 1000)

    /// What differs from settings of 1 U/h all day and a target of 100 mg/dL, in UTC.
    struct Setup: Sendable {
        var zone = "UTC"
        /// minutes of the day, U/h
        var schedule: [(Int, Double)] = [(0, 1)]
        var currentBasal = 1.0
        var suspendZerosIOB = false
        var exerciseMode = false
        var temptargetSet = false
        var target = 100.0
        var halfBasalExerciseTarget = 160.0
        var autosensMax = 1.2
        /// the ratio
        var autosens: Double?
        var zeroTempDuration: Double?

        var settings: Oref0.IOBSettings {
            Oref0.IOBSettings(
                dia: 6,
                curve: .rapidActing,
                currentBasal: currentBasal,
                basalSchedule: schedule.map { Oref0.BasalScheduleEntry(minutes: $0.0, rate: $0.1) },
                suspendZerosIOB: suspendZerosIOB,
                exerciseMode: exerciseMode,
                temptargetSet: temptargetSet,
                minBG: target,
                maxBG: target,
                halfBasalExerciseTarget: halfBasalExerciseTarget,
                autosensMax: autosensMax,
                autosensRatio: autosens
            )
        }
    }

    /// A pump history record, at minutes from `now`.
    indirect enum Record: Sendable {
        case bolus(Double, Double?)
        /// U/h
        case temp(Double, Double?)
        case percentTemp(Double, Double?)
        /// minutes
        case duration(Double, Double?)
        case suspend(Double)
        case resume(Double)
        case alarm(Double)
        /// the record, with the id of the record at that place of the history
        case sharingID(Int, Record)

        /// The record; its id is `id`, or that of the record it shares one with.
        func record(id: String) -> Oref0.PumpHistoryRecord {
            func at(_ minutes: Double) -> Date { InsulinHistoryTests.clock.addingTimeInterval(minutes * 60) }
            switch self {
            case let .bolus(minutes, amount):
                return Oref0.PumpHistoryRecord(kind: .bolus, id: id, timestamp: at(minutes), amount: amount)
            case let .temp(minutes, rate):
                return Oref0.PumpHistoryRecord(kind: .tempBasal, id: id, timestamp: at(minutes), rate: rate)
            case let .percentTemp(minutes, rate):
                return Oref0.PumpHistoryRecord(kind: .tempBasal, id: id, timestamp: at(minutes), rate: rate, isPercentTemp: true)
            case let .duration(minutes, duration):
                return Oref0.PumpHistoryRecord(kind: .tempBasalDuration, id: id, timestamp: at(minutes), duration: duration)
            case let .suspend(minutes):
                return Oref0.PumpHistoryRecord(kind: .pumpSuspend, id: id, timestamp: at(minutes))
            case let .resume(minutes):
                return Oref0.PumpHistoryRecord(kind: .pumpResume, id: id, timestamp: at(minutes))
            case let .alarm(minutes):
                return Oref0.PumpHistoryRecord(kind: .other, id: id, timestamp: at(minutes))
            case let .sharingID(place, record):
                return record.record(id: "\(place)")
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

        init(
            _ name: String,
            _ setup: Setup,
            _ records: [Record],
            doses: [Oref0.InsulinDose],
            temps: [(Double, Double?, Double?)]
        ) {
            self.name = name
            self.setup = setup
            self.records = records
            self.doses = doses
            self.temps = temps
        }

        var testDescription: String { name }

        func history() throws -> Oref0.InsulinHistory {
            try Oref0.insulinHistory(
                settings: setup.settings,
                pumpHistory: records.enumerated().map { $1.record(id: "\($0)") },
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

    /// oref0 does not return here: the scheduled basal times its ratio is beyond the largest number.
    @Test func endlessStepsThrow() {
        let input = Case(
            "",
            Setup(
                exerciseMode: true, temptargetSet: true, target: 120, halfBasalExerciseTarget: 100,
                autosensMax: .greatestFiniteMagnitude
            ),
            [.duration(-20, 10), .temp(-20, 2)],
            doses: [],
            temps: []
        )
        #expect(throws: InsulinHistoryError.endlessTempBasalSteps) { try input.history() }
    }

    /// 50,000 U above an empty schedule in one piece: `Oref0.maxTempBasalSteps` steps.
    @Test func stepsUpToTheLimit() throws {
        let input = Case("", Setup(schedule: []), [.duration(-60, 60), .temp(-60, 50001)], doses: [], temps: [])
        let doses = try input.history().doses
        #expect(doses.count == 1_000_000)
        #expect(doses.allSatisfy { $0.insulin == 0.05 && $0.kind == .basal })
        #expect(doses.first?.date == Self.now - 3_600_000)
    }

    /// 50,000.05 U in one piece: a step more than `Oref0.maxTempBasalSteps`.
    @Test func stepsBeyondTheLimitThrow() {
        let input = Case("", Setup(schedule: []), [.duration(-60, 60), .temp(-60, 50001.05)], doses: [], temps: [])
        #expect(throws: InsulinHistoryError.endlessTempBasalSteps) { try input.history() }
    }

    /// A finite rate far beyond the limit, below and above the schedule, with and without one.
    @Test(arguments: [1E300, -1E300, .greatestFiniteMagnitude]) func hugeStepCountThrows(rate: Double) {
        for schedule in [[(0, 1)], []] as [[(Int, Double)]] {
            let input = Case("", Setup(schedule: schedule), [.duration(-60, 60), .temp(-60, rate)], doses: [], temps: [])
            #expect(throws: InsulinHistoryError.endlessTempBasalSteps) { try input.history() }
        }
    }

    /// A piece longer than `Oref0.longestSplitPiece` with a schedule to cut it at: a temp basal, a zero temp,
    /// a suspension.
    @Test func pieceTooLongToSplitThrows() {
        let inputs = [
            Case("", Setup(), [.duration(-1E8, 1E9), .temp(-1E8, 1)], doses: [], temps: []),
            Case("", Setup(zeroTempDuration: 43200.5), [], doses: [], temps: []),
            Case("", Setup(suspendZerosIOB: true), [.suspend(-1E8)], doses: [], temps: [])
        ]
        for input in inputs {
            #expect(throws: InsulinHistoryError.endlessTempBasalSteps) { try input.history() }
        }
    }

    /// Without a schedule nothing is cut: a piece of any length at the scheduled rate counts no insulin.
    @Test func longPieceWithoutScheduleIsNoError() throws {
        let input = Case("", Setup(schedule: []), [.duration(-1E8, 1E9), .temp(-1E8, 1)], doses: [], temps: [])
        #expect(try input.history().doses.isEmpty)
    }

    /// A rate of the schedule below the minimum, in effect or not, with or without a temp basal to count.
    @Test(arguments: [
        [(0, 1), (800, 0.005)], [(0, 0), (800, 1)], [(0, 1), (300, 0), (800, 1)], [(0, 0.0099)]
    ] as [[(Int, Double)]]) func scheduleRateBelowTheMinimumThrows(schedule: [(Int, Double)]) {
        let histories: [[Record]] = [[.bolus(-5, 1), .duration(-20, 10), .temp(-20, 2)], [.bolus(-5, 1)], []]
        for records in histories {
            for zeroTempDuration in [nil, 240.0] {
                let input = Case(
                    "", Setup(schedule: schedule, zeroTempDuration: zeroTempDuration), records, doses: [], temps: []
                )
                #expect(throws: InsulinHistoryError.basalRateBelowMinimum) { try input.history() }
            }
        }
    }

    @Test func scheduleAtTheMinimumIsAccepted() throws {
        let input = Case(
            "", Setup(schedule: [(0, 1), (300, 0.01)]), [.duration(-20, 10), .temp(-20, 2)], doses: [], temps: []
        )
        #expect(try input.history().doses.count == 7)
    }

    /// oref0's own doses and temp basals: `lib/iob/history.js` in the case's time zone.
    static let cases: [Case] = [
        Case(
            "a bolus and a temp basal",
            Setup(),
            [.bolus(-30, 1), .duration(-60, 15), .temp(-60, 2)],
            doses: [
                s(-3_600_000, 0.05),
                s(-3_420_000, 0.05),
                s(-3_240_000, 0.05),
                s(-3_060_000, 0.05),
                s(-2_880_000, 0.05),
                b(-1_800_000, 1)
            ],
            temps: [(-3_600_000, 2, 15), (60000, 0, 0)]
        ),
        Case(
            "a bolus of 0 U and one without amount",
            Setup(),
            [.bolus(-10, 0), .bolus(-20, nil), .bolus(-30, 0.5)],
            doses: [b(-1_800_000, 0.5), b(-600_000, 0)],
            temps: [(60000, 0, 0)]
        ),
        Case(
            "records are read in any order",
            Setup(),
            [.bolus(-10, 1), .bolus(-5, 2), .bolus(-20, 3)],
            doses: [b(-1_200_000, 3), b(-600_000, 1), b(-300_000, 2)],
            temps: [(60000, 0, 0)]
        ),
        Case(
            "a record after now is left out",
            Setup(),
            [.bolus(1, 1), .duration(2, 30), .temp(2, 3), .bolus(0, 2), .bolus(-20, 3)],
            doses: [b(-1_200_000, 3), b(0, 2)],
            temps: [(60000, 0, 0)]
        ),
        Case(
            "a record of no use hides none after it",
            Setup(),
            [.alarm(-50), .bolus(-40, 1), .duration(-45, 5), .temp(-45, 2), .bolus(-60, 3)],
            doses: [b(-3_600_000, 3), s(-2_700_000, 0.05), s(-2_550_000, 0.05), b(-2_400_000, 1)],
            temps: [(-2_700_000, 2, 5), (60000, 0, 0)]
        ),
        Case(
            "a percent temp is no temp",
            Setup(),
            [.duration(-30, 10), .percentTemp(-30, 150), .bolus(-20, 1), .bolus(-40, 2)],
            doses: [b(-2_400_000, 2), b(-1_200_000, 1)],
            temps: [(60000, 0, 0)]
        ),
        Case(
            "two boluses of one instant, each with its id, are two",
            Setup(),
            [.bolus(-20, 1), .bolus(-20, 1)],
            doses: [b(-1_200_000, 1), b(-1_200_000, 1)],
            temps: [(60000, 0, 0)]
        ),
        Case(
            "a repeated bolus counts once, wherever it is repeated",
            Setup(),
            [.bolus(-20, 1), .bolus(-30, 2), .sharingID(0, .bolus(-20, 1))],
            doses: [b(-1_800_000, 2), b(-1_200_000, 1)],
            temps: [(60000, 0, 0)]
        ),
        Case(
            "records of one type and id: the first is read, whatever the others say",
            Setup(),
            [.bolus(-20, 1), .sharingID(0, .bolus(-30, 2))],
            doses: [b(-1_200_000, 1)],
            temps: [(60000, 0, 0)]
        ),
        Case(
            "records of one id and different types are different records",
            Setup(),
            [.bolus(-20, 1), .sharingID(0, .alarm(-30)), .sharingID(0, .duration(-40, 10)), .sharingID(0, .temp(-40, 2))],
            doses: [s(-2_400_000, 0.05), s(-2_200_000, 0.05), s(-2_000_000, 0.05), b(-1_200_000, 1)],
            temps: [(-2_400_000, 2, 10), (60000, 0, 0)]
        ),
        Case(
            "a record after now is not the one read: the next of its id is",
            Setup(),
            [.bolus(5, 1), .sharingID(0, .bolus(-20, 2)), .sharingID(0, .bolus(-30, 4))],
            doses: [b(-1_200_000, 2)],
            temps: [(60000, 0, 0)]
        ),
        Case(
            "a repeated temp counts once",
            Setup(),
            [.duration(-20, 10), .temp(-20, 2), .sharingID(0, .duration(-20, 10)), .sharingID(1, .temp(-20, 2))],
            doses: [s(-1_200_000, 0.05), s(-1_000_000, 0.05), s(-800_000, 0.05)],
            temps: [(-1_200_000, 2, 10), (60000, 0, 0)]
        ),
        Case(
            "two records of one temp, each with its id: the first is left with no time",
            Setup(),
            [.duration(-20, 10), .temp(-20, 2), .duration(-20, 10), .temp(-20, 2)],
            doses: [s(-1_200_000, 0.05), s(-1_000_000, 0.05), s(-800_000, 0.05)],
            temps: [(-1_200_000, 2, 0), (-1_200_000, 2, 10), (60000, 0, 0)]
        ),
        Case(
            "two temps of one instant: the later record counts",
            Setup(),
            [.duration(-20, 10), .temp(-20, 3), .temp(-20, 2)],
            doses: [s(-1_200_000, 0.05), s(-1_000_000, 0.05), s(-800_000, 0.05)],
            temps: [(-1_200_000, 3, 0), (-1_200_000, 2, 10), (60000, 0, 0)]
        ),
        Case(
            "the duration record after the temp",
            Setup(),
            [.temp(-20, 2), .duration(-20, 10)],
            doses: [s(-1_200_000, 0.05), s(-1_000_000, 0.05), s(-800_000, 0.05)],
            temps: [(-1_200_000, 2, 10), (60000, 0, 0)]
        ),
        Case(
            "the duration record anywhere",
            Setup(),
            [.duration(-20, 10), .bolus(-15, 1), .temp(-20, 2), .bolus(-30, 1)],
            doses: [b(-1_800_000, 1), s(-1_200_000, 0.05), s(-1_000_000, 0.05), b(-900_000, 1), s(-800_000, 0.05)],
            temps: [(-1_200_000, 2, 10), (60000, 0, 0)]
        ),
        Case(
            "a duration record after now still counts",
            Setup(),
            [.duration(5, 10), .temp(5, 2), .duration(-20, 5), .temp(-20, 2), .duration(-20, 10)],
            doses: [s(-1_200_000, 0.05), s(-1_050_000, 0.05)],
            temps: [(-1_200_000, 2, 5), (60000, 0, 0)]
        ),
        Case(
            "a temp without duration record",
            Setup(),
            [.temp(-20, 2)],
            doses: [],
            temps: [(-1_200_000, 2, nil), (60000, 0, 0)]
        ),
        Case(
            "a temp without duration record does not take that of the temp read before it",
            Setup(),
            [.duration(-10, 5), .temp(-10, 2), .temp(-40, 3)],
            doses: [s(-600_000, 0.05), s(-450_000, 0.05)],
            temps: [(-2_400_000, 3, nil), (-600_000, 2, 5), (60000, 0, 0)]
        ),
        Case(
            "a temp without duration record ends the temp before it",
            Setup(),
            [.temp(-30, 3), .duration(-40, 30), .temp(-40, 2)],
            doses: [s(-2_400_000, 0.05), s(-2_200_000, 0.05), s(-2_000_000, 0.05)],
            temps: [(-2_400_000, 2, 10), (-1_800_000, 3, nil), (60000, 0, 0)]
        ),
        Case(
            "a negative duration counts no insulin",
            Setup(),
            [.duration(-10, 5), .temp(-10, 2), .duration(-40, -5), .temp(-40, 3)],
            doses: [s(-600_000, 0.05), s(-450_000, 0.05)],
            temps: [(-2_400_000, 3, -5), (-600_000, 2, 5), (60000, 0, 0)]
        ),
        Case(
            "a duration record without minutes",
            Setup(),
            [.duration(-10, 5), .temp(-10, 2), .duration(-40, nil), .temp(-40, 3)],
            doses: [s(-600_000, 0.05), s(-450_000, 0.05)],
            temps: [(-2_400_000, 3, nil), (-600_000, 2, 5), (60000, 0, 0)]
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
            doses: [s(-600_000, 0.05), s(-450_000, 0.05)],
            temps: [(-1_200_000, nil, 10), (-600_000, 2, 5), (60000, 0, 0)]
        ),
        Case(
            "overlapping temps",
            Setup(),
            [.duration(-15, 10), .temp(-15, 0.4), .duration(-20, 30), .temp(-20, 2)],
            doses: [s(-1_200_000, 0.05), s(-1_050_000, 0.05), s(-900_000, -0.05), s(-600_000, -0.05)],
            temps: [(-1_200_000, 2, 5), (-900_000, 0.4, 10), (60000, 0, 0)]
        ),
        Case(
            "a temp with a gap before the next",
            Setup(),
            [.duration(-10, 5), .temp(-10, 2), .duration(-40, 10), .temp(-40, 0)],
            doses: [s(-2_400_000, -0.05), s(-2_200_000, -0.05), s(-2_000_000, -0.05), s(-600_000, 0.05), s(-450_000, 0.05)],
            temps: [(-2_400_000, 0, 10), (-600_000, 2, 5), (60000, 0, 0)]
        ),
        Case(
            "a running temp ends a minute past now",
            Setup(),
            [.duration(-10, 30), .temp(-10, 2.5)],
            doses: [
                s(-600_000, 0.05),
                s(-490_000, 0.05),
                s(-380_000, 0.05),
                s(-270_000, 0.05),
                s(-160_000, 0.05),
                s(-50000, 0.05)
            ],
            temps: [(-600_000, 2.5, 11), (60000, 0, 0)]
        ),
        Case(
            "a zero temp of 30 minutes",
            Setup(zeroTempDuration: 30),
            [.duration(-10, 30), .temp(-10, 2.5)],
            doses: [
                s(-600_000, 0.05),
                s(-490_000, 0.05),
                s(-380_000, 0.05),
                s(-270_000, 0.05),
                s(-160_000, 0.05),
                s(-50000, 0.05),
                s(60000, -0.05),
                s(240_000, -0.05),
                s(420_000, -0.05),
                s(600_000, -0.05),
                s(780_000, -0.05),
                s(960_000, -0.05),
                s(1_140_000, -0.05),
                s(1_320_000, -0.05),
                s(1_500_000, -0.05),
                s(1_680_000, -0.05)
            ],
            temps: [(-600_000, 2.5, 11), (60000, 0, 30)]
        ),
        Case(
            "a zero temp alone, 0.8 U/h",
            Setup(schedule: [(0, 0.8)], zeroTempDuration: 20),
            [],
            doses: [s(60000, -0.05), s(300_000, -0.05), s(540_000, -0.05), s(780_000, -0.05), s(1_020_000, -0.05)],
            temps: [(60000, 0, 20)]
        ),
        Case(
            "amounts round to 0.01 U, counts to whole steps",
            Setup(),
            [
                .duration(-5, 5),
                .temp(-5, 1.3),
                .duration(-10, 5),
                .temp(-10, 0.7),
                .duration(-20, 7.7),
                .temp(-20, 1.33),
                .duration(-40, 20),
                .temp(-40, 0.3),
                .duration(-50, 5),
                .temp(-50, 0),
                .duration(-55, 5),
                .temp(-55, 1.02),
                .duration(-58, 3),
                .temp(-58, 1)
            ],
            doses: [
                s(-3_000_000, -0.05),
                s(-2_850_000, -0.05),
                s(-2_400_000, -0.05),
                s(-2_160_000, -0.05),
                s(-1_920_000, -0.05),
                s(-1_680_000, -0.05),
                s(-1_440_000, -0.05),
                s(-1_200_000, 0.05),
                s(-600_000, -0.05),
                s(-300_000, 0.05)
            ],
            temps: [
                (-3_480_000, 1, 3),
                (-3_300_000, 1.02, 5),
                (-3_000_000, 0, 5),
                (-2_400_000, 0.3, 20),
                (-1_200_000, 1.33, 7.7),
                (-600_000, 0.7, 5),
                (-300_000, 1.3, 5),
                (60000, 0, 0)
            ]
        ),
        Case(
            "seconds and a fraction of a minute",
            Setup(),
            [.duration(-20.5, 12.3), .temp(-20.5, 2.35)],
            doses: [
                s(-1_230_000, 0.05),
                s(-1_107_000, 0.05),
                s(-984_000, 0.05),
                s(-861_000, 0.05),
                s(-738_000, 0.05),
                s(-615_000, 0.05)
            ],
            temps: [(-1_230_000, 2.35, 12.3), (60000, 0, 0)]
        ),
        Case(
            "split at a schedule boundary, each part against its own rate",
            Setup(schedule: [(0, 1), (705, 2)]),
            [.duration(-30, 25), .temp(-30, 3)],
            doses: [
                s(-1_800_000, 0.05),
                s(-1_710_000, 0.05),
                s(-1_620_000, 0.05),
                s(-1_530_000, 0.05),
                s(-1_440_000, 0.05),
                s(-1_350_000, 0.05),
                s(-1_260_000, 0.05),
                s(-1_170_000, 0.05),
                s(-1_080_000, 0.05),
                s(-990_000, 0.05),
                s(-900_000, 0.05),
                s(-700_000, 0.05),
                s(-500_000, 0.05)
            ],
            temps: [(-1_800_000, 3, 25), (60000, 0, 0)]
        ),
        Case(
            "longer than 30 minutes",
            Setup(),
            [.duration(-50, 45), .temp(-50, 1.6)],
            doses: [
                s(-3_000_000, 0.05),
                s(-2_700_000, 0.05),
                s(-2_400_000, 0.05),
                s(-2_100_000, 0.05),
                s(-1_800_000, 0.05),
                s(-1_500_000, 0.05),
                s(-1_200_000, 0.05),
                s(-900_000, 0.05),
                s(-600_000, 0.05)
            ],
            temps: [(-3_000_000, 1.6, 45), (60000, 0, 0)]
        ),
        Case(
            "an empty schedule: current_basal",
            Setup(schedule: [], currentBasal: 0.4),
            [.duration(-20, 15), .temp(-20, 2)],
            doses: [
                s(-1_200_000, 0.05),
                s(-1_087_500, 0.05),
                s(-975_000, 0.05),
                s(-862_500, 0.05),
                s(-750_000, 0.05),
                s(-637_500, 0.05),
                s(-525_000, 0.05),
                s(-412_500, 0.05)
            ],
            temps: [(-1_200_000, 2, 15), (60000, 0, 0)]
        ),
        Case(
            "autosens ratio",
            Setup(autosens: 1.2),
            [.duration(-20, 15), .temp(-20, 2)],
            doses: [s(-1_200_000, 0.05), s(-975_000, 0.05), s(-750_000, 0.05), s(-525_000, 0.05)],
            temps: [(-1_200_000, 2, 15), (60000, 0, 0)]
        ),
        Case(
            "autosens ratio of 0 scales nothing",
            Setup(autosens: 0),
            [.duration(-20, 15), .temp(-20, 2)],
            doses: [s(-1_200_000, 0.05), s(-1_020_000, 0.05), s(-840_000, 0.05), s(-660_000, 0.05), s(-480_000, 0.05)],
            temps: [(-1_200_000, 2, 15), (60000, 0, 0)]
        ),
        Case(
            "exercise mode, target 120",
            Setup(exerciseMode: true, temptargetSet: true, target: 120, autosens: 1.2),
            [.duration(-20, 15), .temp(-20, 2)],
            doses: [
                s(-1_200_000, 0.05),
                s(-1_050_000, 0.05),
                s(-900_000, 0.05),
                s(-750_000, 0.05),
                s(-600_000, 0.05),
                s(-450_000, 0.05)
            ],
            temps: [(-1_200_000, 2, 15), (60000, 0, 0)]
        ),
        Case(
            "exercise mode, target 120, half-basal target 0",
            Setup(exerciseMode: true, temptargetSet: true, target: 120, halfBasalExerciseTarget: 0),
            [.duration(-20, 15), .temp(-20, 2)],
            doses: [
                s(-1_200_000, 0.05),
                s(-1_050_000, 0.05),
                s(-900_000, 0.05),
                s(-750_000, 0.05),
                s(-600_000, 0.05),
                s(-450_000, 0.05)
            ],
            temps: [(-1_200_000, 2, 15), (60000, 0, 0)]
        ),
        Case(
            "exercise mode, target 140, half-basal target 120",
            Setup(exerciseMode: true, temptargetSet: true, target: 140, halfBasalExerciseTarget: 120),
            [.duration(-20, 15), .temp(-20, 2)],
            doses: [
                s(-1_200_000, 0.05),
                s(-1_087_500, 0.05),
                s(-975_000, 0.05),
                s(-862_500, 0.05),
                s(-750_000, 0.05),
                s(-637_500, 0.05),
                s(-525_000, 0.05),
                s(-412_500, 0.05)
            ],
            temps: [(-1_200_000, 2, 15), (60000, 0, 0)]
        ),
        Case(
            "exercise mode, target 105",
            Setup(exerciseMode: true, temptargetSet: true, target: 105, autosens: 1.2),
            [.duration(-20, 15), .temp(-20, 2)],
            doses: [s(-1_200_000, 0.05), s(-1_020_000, 0.05), s(-840_000, 0.05), s(-660_000, 0.05), s(-480_000, 0.05)],
            temps: [(-1_200_000, 2, 15), (60000, 0, 0)]
        ),
        Case(
            "exercise mode, target 104: autosens",
            Setup(exerciseMode: true, temptargetSet: true, target: 104, autosens: 1.2),
            [.duration(-20, 15), .temp(-20, 2)],
            doses: [s(-1_200_000, 0.05), s(-975_000, 0.05), s(-750_000, 0.05), s(-525_000, 0.05)],
            temps: [(-1_200_000, 2, 15), (60000, 0, 0)]
        ),
        Case(
            "exercise mode without temp target: autosens",
            Setup(exerciseMode: true, target: 120, autosens: 1.2),
            [.duration(-20, 15), .temp(-20, 2)],
            doses: [s(-1_200_000, 0.05), s(-975_000, 0.05), s(-750_000, 0.05), s(-525_000, 0.05)],
            temps: [(-1_200_000, 2, 15), (60000, 0, 0)]
        ),
        Case(
            "a temp target without exercise mode: autosens",
            Setup(temptargetSet: true, target: 120, autosens: 0.8),
            [.duration(-20, 15), .temp(-20, 2)],
            doses: [
                s(-1_200_000, 0.05),
                s(-1_050_000, 0.05),
                s(-900_000, 0.05),
                s(-750_000, 0.05),
                s(-600_000, 0.05),
                s(-450_000, 0.05)
            ],
            temps: [(-1_200_000, 2, 15), (60000, 0, 0)]
        ),
        Case(
            "exercise mode, half-basal target 100: autosens_max, autosens not used",
            Setup(exerciseMode: true, temptargetSet: true, target: 120, halfBasalExerciseTarget: 100, autosens: 0.8),
            [.duration(-20, 15), .temp(-20, 2)],
            doses: [s(-1_200_000, 0.05), s(-975_000, 0.05), s(-750_000, 0.05), s(-525_000, 0.05)],
            temps: [(-1_200_000, 2, 15), (60000, 0, 0)]
        ),
        Case(
            "exercise mode, half-basal target 90 (the ratio would be negative): autosens_max",
            Setup(exerciseMode: true, temptargetSet: true, target: 120, halfBasalExerciseTarget: 90),
            [.duration(-20, 15), .temp(-20, 2)],
            doses: [s(-1_200_000, 0.05), s(-975_000, 0.05), s(-750_000, 0.05), s(-525_000, 0.05)],
            temps: [(-1_200_000, 2, 15), (60000, 0, 0)]
        ),
        Case(
            "exercise mode, half-basal target 80 (the ratio would be 20 / 0): autosens_max",
            Setup(exerciseMode: true, temptargetSet: true, target: 120, halfBasalExerciseTarget: 80),
            [.duration(-20, 15), .temp(-20, 2)],
            doses: [s(-1_200_000, 0.05), s(-975_000, 0.05), s(-750_000, 0.05), s(-525_000, 0.05)],
            temps: [(-1_200_000, 2, 15), (60000, 0, 0)]
        ),
        Case(
            "exercise mode, half-basal target 50: the ratio of 1.67 is held at autosens_max",
            Setup(exerciseMode: true, temptargetSet: true, target: 120, halfBasalExerciseTarget: 50),
            [.duration(-20, 15), .temp(-20, 2)],
            doses: [s(-1_200_000, 0.05), s(-975_000, 0.05), s(-750_000, 0.05), s(-525_000, 0.05)],
            temps: [(-1_200_000, 2, 15), (60000, 0, 0)]
        ),
        Case(
            "exercise mode, half-basal target 50, autosens_max 2: the ratio of 1.67",
            Setup(exerciseMode: true, temptargetSet: true, target: 120, halfBasalExerciseTarget: 50, autosensMax: 2),
            [.duration(-20, 15), .temp(-20, 2)],
            doses: [s(-1_200_000, 0.05), s(-750_000, 0.05)],
            temps: [(-1_200_000, 2, 15), (60000, 0, 0)]
        ),
        Case(
            "exercise mode, autosens_max 0.7: the ratio of 0.75 is held at it",
            Setup(exerciseMode: true, temptargetSet: true, target: 120, autosensMax: 0.7),
            [.duration(-20, 15), .temp(-20, 2)],
            doses: [
                s(-1_200_000, 0.05),
                s(-1_071_428.5715332031, 0.05),
                s(-942_857.1428222656, 0.05),
                s(-814_285.7143554688, 0.05),
                s(-685_714.2856445312, 0.05),
                s(-557_142.8571777344, 0.05),
                s(-428_571.4284667969, 0.05)
            ],
            temps: [(-1_200_000, 2, 15), (60000, 0, 0)]
        ),
        Case(
            "exercise mode, autosens_max 0: a ratio of 0 scales nothing, autosens not used",
            Setup(exerciseMode: true, temptargetSet: true, target: 120, autosensMax: 0, autosens: 0.8),
            [.duration(-20, 15), .temp(-20, 2)],
            doses: [s(-1_200_000, 0.05), s(-1_020_000, 0.05), s(-840_000, 0.05), s(-660_000, 0.05), s(-480_000, 0.05)],
            temps: [(-1_200_000, 2, 15), (60000, 0, 0)]
        ),
        Case(
            "exercise mode, half-basal target 100, autosens_max 0: scales nothing",
            Setup(
                exerciseMode: true,
                temptargetSet: true,
                target: 120,
                halfBasalExerciseTarget: 100,
                autosensMax: 0,
                autosens: 0.8
            ),
            [.duration(-20, 15), .temp(-20, 2)],
            doses: [s(-1_200_000, 0.05), s(-1_020_000, 0.05), s(-840_000, 0.05), s(-660_000, 0.05), s(-480_000, 0.05)],
            temps: [(-1_200_000, 2, 15), (60000, 0, 0)]
        ),
        Case(
            "suspended inside a temp, suspend_zeros_iob off",
            Setup(),
            [.resume(-15), .suspend(-22), .duration(-30, 20), .temp(-30, 2)],
            doses: [
                s(-1_800_000, 0.05),
                s(-1_628_571.4284667969, 0.05),
                s(-1_457_142.8571777344, 0.05),
                s(-1_285_714.2856445312, 0.05),
                s(-1_114_285.7143554688, 0.05),
                s(-942_857.1428222656, 0.05),
                s(-771_428.5715332031, 0.05)
            ],
            temps: [(-1_800_000, 2, 20), (60000, 0, 0)]
        ),
        Case(
            "suspended inside a temp, suspend_zeros_iob on",
            Setup(suspendZerosIOB: true),
            [.resume(-15), .suspend(-22), .duration(-30, 20), .temp(-30, 2)],
            doses: [
                s(-1_800_000, 0.05),
                s(-1_640_000, 0.05),
                s(-1_480_000, 0.05),
                s(-1_320_000, -0.05),
                s(-1_110_000, -0.05),
                s(-900_000, 0.05),
                s(-750_000, 0.05)
            ],
            temps: [(-1_800_000, 2, 20), (60000, 0, 0)]
        ),
        Case(
            "suspended before the history, suspend_zeros_iob off",
            Setup(),
            [.duration(-20, 10), .temp(-20, 2), .resume(-460)],
            doses: [s(-1_200_000, 0.05), s(-1_000_000, 0.05), s(-800_000, 0.05)],
            temps: [(-1_200_000, 2, 10), (60000, 0, 0)]
        ),
        Case(
            "suspended before the history, suspend_zeros_iob on",
            Setup(suspendZerosIOB: true),
            [.duration(-20, 10), .temp(-20, 2), .resume(-460)],
            doses: [
                s(-28_800_000, -0.05),
                s(-28_628_571.428466797, -0.05),
                s(-28_457_142.857177734, -0.05),
                s(-28_285_714.28564453, -0.05),
                s(-28_114_285.71435547, -0.05),
                s(-27_942_857.142822266, -0.05),
                s(-27_771_428.571533203, -0.05),
                s(-1_200_000, 0.05),
                s(-1_000_000, 0.05),
                s(-800_000, 0.05)
            ],
            temps: [(-1_200_000, 2, 10), (60000, 0, 0)]
        ),
        Case(
            "resumed more than 8 h ago, suspend_zeros_iob on",
            Setup(suspendZerosIOB: true),
            [.duration(-20, 10), .temp(-20, 2), .resume(-481)],
            doses: [s(-1_200_000, 0.05), s(-1_000_000, 0.05), s(-800_000, 0.05)],
            temps: [(-1_200_000, 2, 10), (60000, 0, 0)]
        ),
        Case(
            "still suspended, suspend_zeros_iob on",
            Setup(suspendZerosIOB: true),
            [.suspend(-8), .duration(-20, 30), .temp(-20, 2)],
            doses: [
                s(-1_200_000, 0.05),
                s(-1_020_000, 0.05),
                s(-840_000, 0.05),
                s(-660_000, 0.05),
                s(-480_000, -0.05),
                s(-320_000, -0.05),
                s(-160_000, -0.05)
            ],
            temps: [(-1_200_000, 2, 21), (60000, 0, 0)]
        ),
        Case(
            "still suspended, suspend_zeros_iob on, zero temp",
            Setup(suspendZerosIOB: true, zeroTempDuration: 10),
            [.suspend(-8), .duration(-20, 30), .temp(-20, 2)],
            doses: [
                s(-1_200_000, 0.05),
                s(-1_020_000, 0.05),
                s(-840_000, 0.05),
                s(-660_000, 0.05),
                s(-480_000, -0.05),
                s(-320_000, -0.05),
                s(-160_000, -0.05),
                s(60000, -0.05),
                s(260_000, -0.05),
                s(460_000, -0.05)
            ],
            temps: [(-1_200_000, 2, 21), (60000, 0, 10)]
        ),
        Case(
            "a suspend after now is left out, suspend_zeros_iob on",
            Setup(suspendZerosIOB: true, zeroTempDuration: 10),
            [.suspend(5), .duration(-20, 30), .temp(-20, 2)],
            doses: [
                s(-1_200_000, 0.05),
                s(-1_020_000, 0.05),
                s(-840_000, 0.05),
                s(-660_000, 0.05),
                s(-480_000, 0.05),
                s(-300_000, 0.05),
                s(-120_000, 0.05),
                s(60000, -0.05),
                s(260_000, -0.05),
                s(460_000, -0.05)
            ],
            temps: [(-1_200_000, 2, 21), (60000, 0, 10)]
        ),
        Case(
            "a resume after now is left out: still suspended, suspend_zeros_iob on",
            Setup(suspendZerosIOB: true, zeroTempDuration: 10),
            [.resume(5), .suspend(-8), .duration(-20, 30), .temp(-20, 2)],
            doses: [
                s(-1_200_000, 0.05),
                s(-1_020_000, 0.05),
                s(-840_000, 0.05),
                s(-660_000, 0.05),
                s(-480_000, -0.05),
                s(-320_000, -0.05),
                s(-160_000, -0.05),
                s(60000, -0.05),
                s(260_000, -0.05),
                s(460_000, -0.05)
            ],
            temps: [(-1_200_000, 2, 21), (60000, 0, 10)]
        ),
        Case(
            "a suspend at now counts, suspend_zeros_iob on",
            Setup(suspendZerosIOB: true, zeroTempDuration: 10),
            [.suspend(0), .duration(-20, 30), .temp(-20, 2)],
            doses: [
                s(-1_200_000, 0.05),
                s(-1_028_571.4284667969, 0.05),
                s(-857_142.8571777344, 0.05),
                s(-685_714.2856445312, 0.05),
                s(-514_285.71435546875, 0.05),
                s(-342_857.1428222656, 0.05),
                s(-171_428.57153320312, 0.05),
                s(60000, -0.05),
                s(260_000, -0.05),
                s(460_000, -0.05)
            ],
            temps: [(-1_200_000, 2, 21), (60000, 0, 10)]
        ),
        Case(
            "a resume after now, none before: not suspended before the history, suspend_zeros_iob on",
            Setup(suspendZerosIOB: true),
            [.resume(5), .duration(-20, 10), .temp(-20, 2)],
            doses: [s(-1_200_000, 0.05), s(-1_000_000, 0.05), s(-800_000, 0.05)],
            temps: [(-1_200_000, 2, 10), (60000, 0, 0)]
        ),
        Case(
            "the schedule in the time zone: a boundary at 17:30 +05:45",
            Setup(zone: "Asia/Kathmandu", schedule: [(0, 1), (1050, 2)]),
            [.duration(-30, 25), .temp(-30, 3)],
            doses: [
                s(-1_800_000, 0.05),
                s(-1_710_000, 0.05),
                s(-1_620_000, 0.05),
                s(-1_530_000, 0.05),
                s(-1_440_000, 0.05),
                s(-1_350_000, 0.05),
                s(-1_260_000, 0.05),
                s(-1_170_000, 0.05),
                s(-1_080_000, 0.05),
                s(-990_000, 0.05),
                s(-900_000, 0.05),
                s(-700_000, 0.05),
                s(-500_000, 0.05)
            ],
            temps: [(-1_800_000, 3, 25), (60000, 0, 0)]
        ),
        Case(
            "the schedule in the time zone: a boundary at 11:30 UTC is none",
            Setup(zone: "Asia/Kathmandu", schedule: [(0, 1), (690, 2)]),
            [.duration(-40, 25), .temp(-40, 3)],
            doses: [
                s(-2_400_000, 0.05),
                s(-2_212_500, 0.05),
                s(-2_025_000, 0.05),
                s(-1_837_500, 0.05),
                s(-1_650_000, 0.05),
                s(-1_462_500, 0.05),
                s(-1_275_000, 0.05),
                s(-1_087_500, 0.05)
            ],
            temps: [(-2_400_000, 3, 25), (60000, 0, 0)]
        )
    ]
}
