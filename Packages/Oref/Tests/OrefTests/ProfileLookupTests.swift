import Foundation
@testable import OrefCore
import OrefModels
import Testing

private let newYork = TimeZone(identifier: "America/New_York")!

/// A clock in New York. 2026-06-10 is an ordinary (EDT, −04:00) day.
private func at(_ time: String, day: String = "2026-06-10", offset: String = "-04:00") -> LocalClock {
    LocalClock(now: ProfileCase.instant("\(day)T\(time)\(offset)"), timeZone: newYork)
}

private func basal(_ entries: (minutes: Int, rate: String)...) -> [BasalProfileEntry] {
    entries.map { BasalProfileEntry(start: ProfileCaseGenerator.start($0.minutes), minutes: $0.minutes, rate: dec($0.rate)) }
}

private func isf(_ entries: (offset: Int, sensitivity: String)...) -> InsulinSensitivities {
    InsulinSensitivities(units: .mgdL, userPreferredUnits: .mgdL, sensitivities: entries.map {
        InsulinSensitivityEntry(sensitivity: dec($0.sensitivity), offset: $0.offset, start: ProfileCaseGenerator.start($0.offset))
    })
}

private func targets(_ entries: (offset: Int, low: String, high: String)...) -> BGTargets {
    BGTargets(units: .mgdL, userPreferredUnits: .mgdL, targets: entries.map {
        BGTargetEntry(low: dec($0.low), high: dec($0.high), start: ProfileCaseGenerator.start($0.offset), offset: $0.offset)
    })
}

private func carbs(_ units: CarbUnit = .grams, _ entries: (offset: Int, ratio: String)...) -> CarbRatios {
    CarbRatios(units: units, schedule: entries.map {
        CarbRatioEntry(start: ProfileCaseGenerator.start($0.offset), offset: $0.offset, ratio: dec($0.ratio))
    })
}

private func tempTarget(
    _ bottom: String?, _ top: String?, minutes duration: String, started: String, day: String = "2026-06-10"
) -> TempTarget {
    TempTarget(
        id: started, name: nil, createdAt: ProfileCase.instant("\(day)T\(started)-04:00"),
        targetTop: top.map(dec), targetBottom: bottom.map(dec), duration: dec(duration), enteredBy: nil, reason: nil
    )
}

@Suite struct LocalClockTests {
    @Test func wallClockMinutesAndTimeSinceMidnightAgreeOnAnOrdinaryDay() {
        let clock = at("08:30:15")
        #expect(clock.minutesOfDay == 510)
        #expect(clock.secondsSinceStartOfDay == 510 * 60 + 15)
    }

    /// Spring forward, 2026-03-08: 02:00 EST → 03:00 EDT. At 03:30 only 2 h 30 min have passed since midnight.
    @Test func theyDifferAfterSpringForward() {
        let clock = at("03:30:00", day: "2026-03-08")
        #expect(clock.minutesOfDay == 210)
        #expect(clock.secondsSinceStartOfDay == 150 * 60)
    }

    /// Fall back, 2026-11-01: 02:00 EDT → 01:00 EST. 03:30 is 4 h 30 min after midnight, and 23:30 is
    /// 24 h 30 min: past every schedule offset.
    @Test func theyDifferAfterFallBack() {
        let clock = at("03:30:00", day: "2026-11-01", offset: "-05:00")
        #expect(clock.minutesOfDay == 210)
        #expect(clock.secondsSinceStartOfDay == 270 * 60)
        #expect(at("23:30:00", day: "2026-11-01", offset: "-05:00").secondsSinceStartOfDay == 1470 * 60)
    }

    @Test func theSameInstantReadsDifferentlyInAnotherZone() {
        let instant = ProfileCase.instant("2026-06-10T08:30:00-04:00")
        #expect(LocalClock(now: instant, timeZone: TimeZone(identifier: "Asia/Kolkata")!).minutesOfDay == 18 * 60)
        #expect(LocalClock(now: instant, timeZone: TimeZone(identifier: "UTC")!).minutesOfDay == 12 * 60 + 30)
    }
}

@Suite struct BasalLookupTests {
    let schedule = basal((0, "0.8"), (360, "1.2"), (1320, "0.9"))

    @Test func anEntryAppliesFromItsStartUntilTheNextStart() throws {
        #expect(try ProfileLookup.basalRate(in: schedule, at: at("00:00:00")) == 0.8)
        #expect(try ProfileLookup.basalRate(in: schedule, at: at("05:59:59")) == 0.8)
        #expect(try ProfileLookup.basalRate(in: schedule, at: at("06:00:00")) == 1.2)
        #expect(try ProfileLookup.basalRate(in: schedule, at: at("21:59:00")) == 1.2)
        #expect(try ProfileLookup.basalRate(in: schedule, at: at("22:00:00")) == 0.9)
        #expect(try ProfileLookup.basalRate(in: schedule, at: at("23:59:59")) == 0.9)
    }

    @Test func theLastEntryAppliesBeforeTheFirstStart() throws {
        let lateStart = basal((120, "0.8"), (360, "1.2"))
        #expect(try ProfileLookup.basalRate(in: lateStart, at: at("01:00:00")) == 1.2)
    }

    /// The schedule is not sorted: pairs of neighbours are tried in the order given.
    @Test func anUnsortedScheduleIsReadInTheOrderGiven() throws {
        let unsorted = basal((0, "1"), (720, "2"), (360, "3"))
        #expect(try ProfileLookup.basalRate(in: unsorted, at: at("08:00:00")) == 1) // 0 ≤ 08:00 < 12:00
        #expect(try ProfileLookup.basalRate(in: unsorted, at: at("13:00:00")) == 3) // no pair matches → last
    }

    @Test func theRateIsRoundedToThreeDecimals() throws {
        #expect(try ProfileLookup.basalRate(in: basal((0, "0.12349")), at: at("08:00:00")) == 0.123)
        #expect(try ProfileLookup.basalRate(in: basal((0, "0.1236")), at: at("08:00:00")) == 0.124)
        #expect(try ProfileLookup.basalRate(in: basal((0, "0.0104")), at: at("08:00:00")) == 0.01)
    }

    /// Wherever the entry is, in effect or not; the rate is compared before rounding (0.0099 would round to 0.01).
    @Test(arguments: [
        "0",
        "0.004",
        "0.0099",
        "0.00999999999",
        "0.0000001",
        "-0.5",
        "NaN"
    ])  func aRateUnderTheMinimumAnywhereIsABadSchedule(rate: String) {
        let low = rate == "NaN" ? Decimal.nan : dec(rate)
        func entry(_ minutes: Int, _ rate: Decimal) -> BasalProfileEntry {
            BasalProfileEntry(start: ProfileCaseGenerator.start(minutes), minutes: minutes, rate: rate)
        }
        for schedule in [
            [entry(0, low)],
            [entry(0, low), entry(360, 1), entry(720, 2)],
            [entry(0, 1), entry(360, low), entry(720, 2)],
            [entry(0, 1), entry(360, 2), entry(720, low)]
        ] {
            for time in ["01:00:00", "07:00:00", "13:00:00"] {
                #expect(throws: ProfileLookupError.basalRateBelowMinimum) {
                    try ProfileLookup.basalRate(in: schedule, at: at(time))
                }
            }
        }
    }

    @Test func aRateAtTheMinimumIsAccepted() throws {
        #expect(ProfileLookup.minimumBasalRate == 0.01)
        #expect(try ProfileLookup.basalRate(in: basal((0, "0.01")), at: at("01:00:00")) == 0.01)
        #expect(try ProfileLookup.basalRate(in: basal((0, "0.0100000001")), at: at("01:00:00")) == 0.01)
        // the digits of the double 0.01, as a rate decoded from JSON carries them
        let decoded = [BasalProfileEntry(start: "00:00:00", minutes: 0, rate: Decimal(floatLiteral: 0.01))]
        #expect(try ProfileLookup.basalRate(in: decoded, at: at("01:00:00")) == 0.01)
        let schedule = basal((0, "0.01"), (360, "1"), (720, "0.01"))
        #expect(try ProfileLookup.basalRate(in: schedule, at: at("01:00:00")) == 0.01)
        #expect(try ProfileLookup.basalRate(in: schedule, at: at("07:00:00")) == 1)
        #expect(try ProfileLookup.basalRate(in: schedule, at: at("13:00:00")) == 0.01)
    }

    @Test func anEmptyScheduleThrows() {
        #expect(throws: ProfileLookupError.emptyBasalSchedule) { try ProfileLookup.basalRate(in: [], at: at("01:00:00")) }
        #expect(throws: ProfileLookupError.emptyBasalSchedule) { try ProfileLookup.maxDailyBasal(in: []) }
    }

    /// On the spring-forward day the 03:00 entry is in effect at 03:00 EDT.
    @Test func basalFollowsTheWallClockOnADSTDay() throws {
        let schedule = basal((0, "0.8"), (180, "1.2"))
        #expect(try ProfileLookup.basalRate(in: schedule, at: at("03:00:00", day: "2026-03-08")) == 1.2)
    }

    /// Without the minimum-rate check.
    @Test func maxDailyBasalIsTheHighestRate() throws {
        #expect(try ProfileLookup.maxDailyBasal(in: schedule) == 1.2)
        #expect(try ProfileLookup.maxDailyBasal(in: basal((0, "-1"), (60, "-0.5"))) == -0.5)
    }
}

@Suite struct ISFLookupTests {
    let schedule = isf((0, "50"), (480, "40"), (1200, "60"))

    @Test func anEntryAppliesFromItsStartUntilTheNextStart() throws {
        #expect(
            try ProfileLookup
                .sensitivity(in: schedule, at: at("07:59:59")) == .init(sensitivity: 50, index: 0, endOffset: 480)
        )
        #expect(
            try ProfileLookup
                .sensitivity(in: schedule, at: at("08:00:00")) == .init(sensitivity: 40, index: 1, endOffset: 1200)
        )
        #expect(
            try ProfileLookup
                .sensitivity(in: schedule, at: at("20:00:00")) == .init(sensitivity: 60, index: 2, endOffset: 1440)
        )
    }

    /// Unlike the other schedules, ISF is sorted by offset before it is read.
    @Test func theScheduleIsSortedFirst() throws {
        let unsorted = isf((1200, "60"), (0, "50"), (480, "40"))
        #expect(
            try ProfileLookup
                .sensitivity(in: unsorted, at: at("09:00:00")) == .init(sensitivity: 40, index: 2, endOffset: 1200)
        )
        #expect(
            try ProfileLookup
                .sensitivity(in: unsorted, at: at("21:00:00")) == .init(sensitivity: 60, index: 0, endOffset: 1440)
        )
    }

    @Test func theEarliestEntryMustStartAtMidnight() {
        #expect(throws: ProfileLookupError.isfScheduleDoesNotStartAtMidnight) {
            try ProfileLookup.sensitivity(in: isf((30, "50"), (480, "40")), at: at("09:00:00"))
        }
        #expect(throws: ProfileLookupError.emptyISFSchedule) { try ProfileLookup.sensitivity(in: isf(), at: at("09:00:00")) }
    }

    /// No unit conversion, no range check.
    @Test func theValueIsReturnedAsItIs() throws {
        #expect(try ProfileLookup.sensitivity(in: isf((0, "2.5")), at: at("09:00:00")).sensitivity == 2.5)
    }

    @Test func isfFollowsTheWallClockOnADSTDay() throws {
        let schedule = isf((0, "50"), (180, "40"))
        #expect(try ProfileLookup.sensitivity(in: schedule, at: at("03:00:00", day: "2026-03-08")).sensitivity == 40)
    }
}

@Suite struct TargetLookupTests {
    let schedule = targets((0, "100", "120"), (480, "90", "110"))

    private func range(
        _ targets: BGTargets, _ tempTargets: [TempTarget] = [], at clock: LocalClock = at("12:00:00")
    ) throws -> ProfileLookup.TargetRange {
        try ProfileLookup.targetRange(in: targets, tempTargets: tempTargets, at: clock)
    }

    /// The schedule's `high` is not used: the range is `low…low`.
    @Test func withoutATempTargetHighEqualsLow() throws {
        #expect(
            try range(schedule, at: at("07:59:59")) ==
                .init(index: 0, low: 100, high: 100, minBG: 100, maxBG: 100, temptargetSet: false)
        )
        #expect(
            try range(schedule, at: at("08:00:00")) ==
                .init(index: 1, low: 90, high: 90, minBG: 90, maxBG: 90, temptargetSet: false)
        )
    }

    @Test func anUnsortedScheduleIsReadInTheOrderGiven() throws {
        let unsorted = targets((480, "90", "90"), (0, "100", "100"))
        // no pair (480 ≤ t < 0) can match → always the last entry
        #expect(try range(unsorted, at: at("09:00:00")).index == 1)
        #expect(try range(unsorted, at: at("01:00:00")).index == 1)
    }

    /// After the spring-forward at 02:00 the 03:00 entry comes into effect at 04:00 on the wall clock.
    @Test func targetsRunAnHourLateAfterSpringForward() throws {
        let schedule = targets((0, "100", "100"), (180, "90", "90"))
        #expect(try range(schedule, at: at("03:30:00", day: "2026-03-08")).low == 100)
        #expect(try range(schedule, at: at("04:00:00", day: "2026-03-08")).low == 90)
    }

    @Test func targetsRunAnHourEarlyAfterFallBack() throws {
        let schedule = targets((0, "100", "100"), (180, "90", "90"))
        // 02:00 EST is 3 h after midnight on 2026-11-01
        #expect(try range(schedule, at: at("02:00:00", day: "2026-11-01", offset: "-05:00")).low == 90)
        #expect(try range(schedule, at: at("01:59:59", day: "2026-11-01", offset: "-05:00")).low == 100)
    }

    @Test func valuesBelow20AreTakenForMmolAndTheRangeIsClamped() throws {
        #expect(
            try range(targets((0, "5.5", "5.5"))) ==
                .init(index: 0, low: 99, high: 99, minBG: 99, maxBG: 99, temptargetSet: false)
        )
        #expect(try range(targets((0, "19.9", "0"))).low == 19.9 * 18)
        #expect(
            try range(targets((0, "20", "0"))) ==
                .init(index: 0, low: 20, high: 20, minBG: 80, maxBG: 80, temptargetSet: false)
        )
        #expect(try range(targets((0, "70", "0"))).minBG == 80)
        #expect(
            try range(targets((0, "250", "0"))) ==
                .init(index: 0, low: 250, high: 250, minBG: 200, maxBG: 200, temptargetSet: false)
        )
        #expect(throws: ProfileLookupError.emptyBGTargets) { try range(targets()) }
    }

    // MARK: Temp targets (clock: 12:00)

    @Test func anActiveTempTargetReplacesTheRange() throws {
        let active = tempTarget("120", "140", minutes: "60", started: "11:30:00")
        #expect(
            try range(schedule, [active]) ==
                .init(index: 1, low: 120, high: 140, minBG: 120, maxBG: 140, temptargetSet: true)
        )
    }

    @Test func aTempTargetRunsFromItsStartUntilJustBeforeItsEnd() throws {
        let target = tempTarget("120", "140", minutes: "60", started: "11:00:00")
        #expect(try range(schedule, [target], at: at("10:59:59")).temptargetSet == false)
        #expect(try range(schedule, [target], at: at("11:00:00")).temptargetSet == true)
        #expect(try range(schedule, [target], at: at("11:59:59")).temptargetSet == true)
        #expect(try range(schedule, [target], at: at("12:00:00")).temptargetSet == false)
    }

    /// Newest first; the first entry that matches a rule decides, older ones are not looked at.
    @Test func theNewestMatchingEntryDecides() throws {
        let older = tempTarget("120", "140", minutes: "120", started: "10:30:00")
        let newer = tempTarget("150", "160", minutes: "60", started: "11:30:00")
        #expect(try range(schedule, [older, newer]).low == 150)
        #expect(try range(schedule, [newer, older]).low == 150)
        // an expired newer one is skipped
        let expired = tempTarget("150", "160", minutes: "10", started: "11:30:00")
        #expect(try range(schedule, [older, expired]).low == 120)
        // one that has not started yet is skipped
        let future = tempTarget("150", "160", minutes: "60", started: "12:30:00")
        #expect(try range(schedule, [future, older]).low == 120)
    }

    /// A started entry with duration 0 is a cancellation: everything older is ignored.
    @Test func aCancellationEndsTheSearch() throws {
        let older = tempTarget("120", "140", minutes: "120", started: "10:30:00")
        let cancel = tempTarget("0", "0", minutes: "0", started: "11:30:00")
        #expect(
            try range(schedule, [older, cancel]) ==
                .init(index: 1, low: 90, high: 90, minBG: 90, maxBG: 90, temptargetSet: false)
        )
        // a cancellation in the future does not cancel yet — but it has no targets, which also ends the search
        let futureCancel = tempTarget("0", "0", minutes: "0", started: "12:30:00")
        #expect(try range(schedule, [older, futureCancel]).temptargetSet == false)
        // with targets, a future cancellation is skipped
        let futureCancelWithTargets = tempTarget("100", "100", minutes: "0", started: "12:30:00")
        #expect(try range(schedule, [older, futureCancelWithTargets]).low == 120)
    }

    /// A missing or zero top or bottom ends the search wherever the entry is in time: an older temp target
    /// that is still running is not applied.
    @Test func anEntryWithoutTopOrBottomEndsTheSearch() throws {
        let running = tempTarget("120", "140", minutes: "120", started: "10:30:00")
        for broken in [
            tempTarget(nil, "140", minutes: "10", started: "11:00:00"), // expired
            tempTarget("120", nil, minutes: "60", started: "11:30:00"), // running
            tempTarget("120", "0", minutes: "60", started: "12:30:00") // not started
        ] {
            #expect(try range(schedule, [running, broken]).temptargetSet == false)
        }
        // an older broken entry is never reached
        let olderBroken = tempTarget(nil, nil, minutes: "60", started: "09:00:00")
        #expect(try range(schedule, [olderBroken, running]).temptargetSet == true)
    }

    @Test func tempTargetValuesBelow20AreConvertedAndClamped() throws {
        let mmol = tempTarget("6", "7", minutes: "60", started: "11:30:00")
        #expect(
            try range(schedule, [mmol]) ==
                .init(index: 1, low: 108, high: 126, minBG: 108, maxBG: 126, temptargetSet: true)
        )
        let wide = tempTarget("60", "250", minutes: "60", started: "11:30:00")
        #expect(
            try range(schedule, [wide]) ==
                .init(index: 1, low: 60, high: 250, minBG: 80, maxBG: 200, temptargetSet: true)
        )
    }
}

@Suite struct CarbRatioLookupTests {
    @Test func anEntryAppliesFromItsStartUntilTheNextStart() throws {
        let schedule = carbs(.grams, (0, "10"), (720, "8.5"))
        #expect(try ProfileLookup.carbRatio(in: schedule, at: at("11:59:59")) == .init(ratio: 10, index: 0))
        #expect(try ProfileLookup.carbRatio(in: schedule, at: at("12:00:00")) == .init(ratio: 8.5, index: 1))
    }

    @Test func exchangesAreNotSupported() throws {
        for schedule in [carbs(.exchanges, (0, "1.5")), carbs(.exchanges, (0, "1.5"), (720, "0")), carbs(.exchanges)] {
            #expect(throws: ProfileLookupError.carbRatiosInExchanges) {
                try ProfileLookup.carbRatio(in: schedule, at: at("12:00:00")) }
        }
    }

    /// oref0 means to reject ratios outside 3…150 but compares the wrong thing, so nothing is rejected.
    @Test func thereIsNoBoundsCheck() throws {
        #expect(try ProfileLookup.carbRatio(in: carbs(.grams, (0, "1"), (720, "500")), at: at("06:00:00")).ratio == 1)
        #expect(try ProfileLookup.carbRatio(in: carbs(.grams, (0, "1"), (720, "500")), at: at("18:00:00")).ratio == 500)
        #expect(try ProfileLookup.carbRatio(in: carbs(.grams, (0, "10"), (720, "0")), at: at("18:00:00")).ratio == 0)
    }

    @Test func anUnsortedScheduleIsReadInTheOrderGiven() throws {
        let unsorted = carbs(.grams, (720, "8"), (0, "10"))
        #expect(try ProfileLookup.carbRatio(in: unsorted, at: at("18:00:00")) == .init(ratio: 10, index: 1))
    }

    /// Like BG targets, carb ratios are matched against the time since local midnight.
    @Test func carbRatiosRunAnHourLateAfterSpringForward() throws {
        let schedule = carbs(.grams, (0, "10"), (180, "8"))
        #expect(try ProfileLookup.carbRatio(in: schedule, at: at("03:30:00", day: "2026-03-08")).ratio == 10)
        #expect(try ProfileLookup.carbRatio(in: schedule, at: at("04:00:00", day: "2026-03-08")).ratio == 8)
    }

    @Test func anEmptyScheduleThrows() {
        #expect(throws: ProfileLookupError.emptyCarbRatioSchedule) {
            try ProfileLookup.carbRatio(in: carbs(.grams), at: at("12:00:00"))
        }
    }
}
