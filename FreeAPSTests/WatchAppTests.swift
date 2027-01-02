@testable import FreeAPS
import XCTest

final class WatchDosingTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 820_000_000)

    private func minutes(_ value: Double) -> Date {
        now.addingTimeInterval(value * 60)
    }

    private func tempBasal(_ rate: Decimal, at date: Date, minutes duration: Decimal) -> [PumpHistoryEvent] {
        [
            PumpHistoryEvent(id: "d\(date)", type: .tempBasalDuration, timestamp: date, durationMin: duration),
            PumpHistoryEvent(id: "r\(date)", type: .tempBasal, timestamp: date, rate: rate, temp: .absolute)
        ]
    }

    private func bolus(_ amount: Decimal, at date: Date, smb: Bool) -> PumpHistoryEvent {
        PumpHistoryEvent(id: "b\(date)", type: .bolus, timestamp: date, amount: amount, isSMB: smb)
    }

    private let profile = [BasalProfileEntry(start: "00:00:00", minutes: 0, rate: 0.7)]

    // MARK: Glance

    func testTempBasalThenTheScheduledRateOnceItEnds() {
        let dosing = WatchDosing(tempBasalRate: 1.25, tempBasalEnd: minutes(10), scheduledBasalRate: 0.7, isSuspended: false)
        XCTAssertEqual(WatchDosingGlance(dosing, now: now).basal, .temp("1.25"))
        XCTAssertEqual(WatchDosingGlance(dosing, now: minutes(10)).basal, .scheduled("0.7"))
        // a zero temp is a temp basal
        let zero = WatchDosing(tempBasalRate: 0, tempBasalEnd: minutes(30), scheduledBasalRate: 0.7)
        XCTAssertEqual(WatchDosingGlance(zero, now: now).basal, .temp("0"))
        // suspended wins
        let suspended = WatchDosing(tempBasalRate: 1, tempBasalEnd: minutes(30), scheduledBasalRate: 0.7, isSuspended: true)
        XCTAssertEqual(WatchDosingGlance(suspended, now: now).basal, .suspended)
    }

    func testBolusWithItsAgeOnlyWithinTheLookBack() {
        let dosing = WatchDosing(bolusAmount: 0.35, bolusDate: minutes(-12))
        XCTAssertEqual(WatchDosingGlance(dosing, now: now).bolus, WatchDosingGlance.Bolus(amount: "0.35", age: "12m"))
        XCTAssertEqual(WatchDosingGlance(dosing, now: minutes(-12)).bolus?.age, "now")
        XCTAssertEqual(WatchDosingGlance(dosing, now: minutes(53)).bolus?.age, "1h 05m")
        XCTAssertEqual(WatchDosingGlance(dosing, now: minutes(168)).bolus?.age, "3h 00m")
        XCTAssertNil(WatchDosingGlance(dosing, now: minutes(169)).bolus)
        // a clock out of step by more than a minute
        XCTAssertNil(WatchDosingGlance(dosing, now: minutes(-14)).bolus)
        XCTAssertNil(WatchDosingGlance(WatchDosing(bolusAmount: 0, bolusDate: now), now: now).bolus)
    }

    func testUnknownHides() {
        XCTAssertTrue(WatchDosingGlance(nil, now: now).isEmpty)
        XCTAssertTrue(WatchDosingGlance(WatchDosing(), now: now).isEmpty)
        XCTAssertFalse(WatchDosingGlance(WatchDosing(scheduledBasalRate: 1), now: now).isEmpty)
    }

    func testNumbersHaveAtMostTwoDecimalsAndAPoint() {
        XCTAssertEqual(WatchDosingGlance.rateText(0.85), "0.85")
        XCTAssertEqual(WatchDosingGlance.rateText(1.2), "1.2")
        XCTAssertEqual(WatchDosingGlance.rateText(2), "2")
        XCTAssertEqual(WatchDosingGlance.amountText(0.05), "0.05")
        XCTAssertEqual(WatchDosingGlance.amountText(10.5), "10.5")
    }

    // MARK: Transfer

    func testWatchStateWithoutDosingFromAnOlderPhoneDecodes() throws {
        let state = try JSONDecoder()
            .decode(WatchState.self, from: Data(#"{"glucose":"120","tempTargets":[],"overrides":[]}"#.utf8))
        XCTAssertNil(state.dosing)
    }

    func testDosingRoundTripsAndToleratesBadFields() throws {
        var state = WatchState()
        state.dosing = WatchDosing(
            tempBasalRate: 0.85,
            tempBasalEnd: minutes(20),
            scheduledBasalRate: 0.7,
            isSuspended: false,
            bolusAmount: 0.3,
            bolusDate: minutes(-5)
        )
        let decoded = try JSONDecoder().decode(WatchState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(decoded.dosing, state.dosing)

        let odd = try JSONDecoder().decode(
            WatchDosing.self,
            from: Data(#"{"tempBasalRate":"fast","scheduledBasalRate":0.7,"isSuspended":3,"newerField":1}"#.utf8)
        )
        XCTAssertEqual(odd, WatchDosing(scheduledBasalRate: 0.7))
    }

    func testOlderWatchIgnoresTheDosingField() throws {
        var state = WatchState()
        state.glucose = "120"
        state.dosing = WatchDosing(scheduledBasalRate: 0.7)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
        XCTAssertNotNil(object["dosing"])
        // what an older watch decodes: the same keys apart from the new one
        var older = object
        older.removeValue(forKey: "dosing")
        let decoded = try JSONDecoder().decode(WatchState.self, from: JSONSerialization.data(withJSONObject: older))
        XCTAssertEqual(decoded.glucose, "120")
    }

    // MARK: Phone

    func testPumpManagerStateWinsOnceReported() {
        let history = tempBasal(2, at: minutes(-5), minutes: 30)
        let status = TempBasalDisplay(rate: 0.4, startDate: minutes(-1), endDate: minutes(29))
        let dosing = WatchDosing.current(
            statusTempBasal: status,
            statusSuspended: false,
            pumpHistory: history,
            basalProfile: profile,
            now: now
        )
        XCTAssertEqual(dosing.tempBasalRate, 0.4)
        XCTAssertEqual(dosing.tempBasalEnd, minutes(29))
        XCTAssertEqual(dosing.scheduledBasalRate, 0.7)
        XCTAssertEqual(dosing.isSuspended, false)
        // the pump reports none: none, whatever the history says
        let none = WatchDosing.current(
            statusTempBasal: nil,
            statusSuspended: false,
            pumpHistory: history,
            basalProfile: profile,
            now: now
        )
        XCTAssertNil(none.tempBasalRate)
    }

    func testHistoryBeforeTheFirstStatus() {
        let history = tempBasal(1, at: minutes(-60), minutes: 30) + tempBasal(2, at: minutes(-5), minutes: 30)
        let dosing = WatchDosing.current(
            statusTempBasal: nil,
            statusSuspended: nil,
            pumpHistory: history.reversed(),
            basalProfile: profile,
            now: now
        )
        XCTAssertEqual(dosing.tempBasalRate, 2)
        XCTAssertEqual(dosing.tempBasalEnd, minutes(25))
        XCTAssertEqual(dosing.isSuspended, false)
        // run out
        let ended = WatchDosing.current(
            statusTempBasal: nil,
            statusSuspended: nil,
            pumpHistory: history,
            basalProfile: profile,
            now: minutes(25)
        )
        XCTAssertNil(ended.tempBasalRate)
        // a suspension after the last temp basal
        let suspended = WatchDosing.current(
            statusTempBasal: nil,
            statusSuspended: nil,
            pumpHistory: history + [PumpHistoryEvent(id: "s", type: .pumpSuspend, timestamp: minutes(-2))],
            basalProfile: profile,
            now: now
        )
        XCTAssertEqual(suspended.isSuspended, true)
    }

    func testNewestAutomaticBolusWithinThreeHours() {
        let history = [
            bolus(0.2, at: minutes(-40), smb: true),
            bolus(4, at: minutes(-10), smb: false),
            bolus(0.3, at: minutes(-20), smb: true),
            bolus(0.5, at: minutes(-200), smb: true)
        ]
        let dosing = WatchDosing.current(
            statusTempBasal: nil,
            statusSuspended: false,
            pumpHistory: history,
            basalProfile: profile,
            now: now
        )
        XCTAssertEqual(dosing.bolusAmount, 0.3)
        XCTAssertEqual(dosing.bolusDate, minutes(-20))
        let old = WatchDosing.current(
            statusTempBasal: nil,
            statusSuspended: false,
            pumpHistory: [bolus(0.5, at: minutes(-200), smb: true)],
            basalProfile: profile,
            now: now
        )
        XCTAssertNil(old.bolusAmount)
        XCTAssertNil(old.bolusDate)
    }
}

final class WorkoutHealthSaveTests: XCTestCase {
    func testEndOffersSavingOnlyWithTheSettingOff() {
        XCTAssertEqual(WorkoutHealthSave.endChoices(.run, setting: false), [.end, .endAndSave])
        XCTAssertEqual(WorkoutHealthSave.endChoices(.run, setting: true), [.end])
        XCTAssertTrue(WorkoutHealthSave.offersSave(.walk, setting: false))
        XCTAssertFalse(WorkoutHealthSave.offersSave(.walk, setting: true))
    }

    func testWhatGoesToHealth() {
        XCTAssertTrue(WorkoutHealthSave.saves(.run, setting: true, savesThisOne: false))
        XCTAssertFalse(WorkoutHealthSave.saves(.run, setting: false, savesThisOne: false))
        XCTAssertTrue(WorkoutHealthSave.saves(.run, setting: false, savesThisOne: true))
        // a session without an activity follows the setting
        XCTAssertTrue(WorkoutHealthSave.saves(nil, setting: true, savesThisOne: false))
        XCTAssertFalse(WorkoutHealthSave.saves(nil, setting: false, savesThisOne: false))
    }

    func testControlsNote() {
        XCTAssertEqual(WorkoutHealthSave.note(.run, setting: true), "Saved to Health when it ends")
        XCTAssertEqual(WorkoutHealthSave.note(.run, setting: false), "Saved to Health only if you choose at the end")
    }
}

final class WorkoutSampleDecodingTests: XCTestCase {
    func testSampleActivityAnOlderPhoneDoesNotKnowReadsOther() throws {
        let sample = WorkoutSample(timestamp: Date(timeIntervalSinceReferenceDate: 1000), activity: .strength, phase: .running)
        XCTAssertEqual(try WorkoutSample.decoded(from: XCTUnwrap(sample.encoded()))?.activity, .strength)
        let unknown = Data(#"{"timestamp":1000,"activity":"newKind","phase":"running"}"#.utf8)
        XCTAssertEqual(WorkoutSample.decoded(from: unknown)?.activity, .other)
    }
}

final class WatchChartHistoryTests: XCTestCase {
    func testWorkoutChartKeepsTheReadingsOfItsWindow() {
        let now = Date(timeIntervalSinceReferenceDate: 820_000_000)
        // newest first, every 30 minutes over 3 hours
        let dates = stride(from: 0, through: 180, by: 30).map { now.addingTimeInterval(-Double($0) * 60) }
        let values: [Int16] = [100, 110, 120, 130, 140, 150, 160]
        let snapshot = ComplicationSnapshot(
            bg: "100",
            direction: "→",
            change: "+2",
            iob: "1.2",
            cob: "10",
            eventual: "110",
            glucose: 100,
            glucoseDate: now,
            loopDate: now,
            mmol: false,
            readings: ComplicationSnapshot.Series(dates: dates, values: values),
            predictions: ComplicationSnapshot.Predictions(
                iob: ComplicationSnapshot.Series(dates: [now.addingTimeInterval(300)], values: [105]),
                zt: nil,
                cob: nil,
                uam: nil
            ),
            lowThreshold: 70,
            highThreshold: 180,
            sentAt: now,
            nextPlannedPush: now.addingTimeInterval(600)
        )
        let hour = snapshot.keepingReadings(from: now.addingTimeInterval(-60 * 60))
        XCTAssertEqual(hour.readings?.dates, Array(dates.prefix(3)))
        XCTAssertEqual(hour.readings?.values, [100, 110, 120])
        // everything else as it was
        XCTAssertEqual(hour.predictions, snapshot.predictions)
        XCTAssertEqual(hour.bg, snapshot.bg)
        XCTAssertEqual(hour.sentAt, snapshot.sentAt)
        XCTAssertEqual(hour.nextPlannedPush, snapshot.nextPlannedPush)
        XCTAssertEqual(hour.glucoseDate, snapshot.glucoseDate)
        // the main page's window holds them all
        XCTAssertEqual(snapshot.keepingReadings(from: now.addingTimeInterval(-3 * 60 * 60)), snapshot)
        XCTAssertNil(snapshot.keepingReadings(from: now.addingTimeInterval(60)).readings)
    }
}

final class WatchChartTreatmentsTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 820_000_000)

    private func minutes(_ value: Double) -> Date {
        now.addingTimeInterval(value * 60)
    }

    private func tempBasal(_ rate: Decimal, at date: Date, minutes duration: Decimal) -> [PumpHistoryEvent] {
        [
            PumpHistoryEvent(id: "d\(date)", type: .tempBasalDuration, timestamp: date, durationMin: duration),
            PumpHistoryEvent(id: "r\(date)", type: .tempBasal, timestamp: date, rate: rate, temp: .absolute)
        ]
    }

    private func bolus(_ amount: Decimal, at date: Date, smb: Bool) -> PumpHistoryEvent {
        PumpHistoryEvent(id: "b\(date)", type: .bolus, timestamp: date, amount: amount, isSMB: smb)
    }

    func testBolusesOfTheLastThreeHours() {
        let history = [
            bolus(0.3, at: minutes(-5), smb: true),
            bolus(4, at: minutes(-90), smb: false),
            bolus(1, at: minutes(-181), smb: false),
            bolus(0, at: minutes(-10), smb: true)
        ]
        let treatments = GlucoseChartTreatments.recent(pumpHistory: history, now: now)
        XCTAssertEqual(treatments.start, minutes(-180))
        XCTAssertEqual(treatments.boluses, [
            .init(date: minutes(-90), amount: 4, isAutomatic: false),
            .init(date: minutes(-5), amount: 0.3, isAutomatic: true)
        ])
    }

    /// a temp basal ends at its duration, the next one or now; a cancel (zero duration) draws nothing
    func testTempBasalsEndAtTheirDurationTheNextOrNow() {
        let history = tempBasal(0.5, at: minutes(-200), minutes: 30)
            + tempBasal(1.2, at: minutes(-170), minutes: 30)
            + tempBasal(0, at: minutes(-60), minutes: 30)
            + tempBasal(2, at: minutes(-40), minutes: 30)
            + tempBasal(0, at: minutes(-30), minutes: 0)
            + tempBasal(0.8, at: minutes(-10), minutes: 30)
        let treatments = GlucoseChartTreatments.recent(pumpHistory: history, now: now)
        XCTAssertEqual(treatments.tempBasals, [
            // began before the window: starts at the window's start
            .init(start: minutes(-180), end: minutes(-170), rate: 0.5),
            .init(start: minutes(-170), end: minutes(-140), rate: 1.2),
            .init(start: minutes(-60), end: minutes(-40), rate: 0),
            .init(start: minutes(-40), end: minutes(-30), rate: 2),
            .init(start: minutes(-10), end: now, rate: 0.8)
        ])
    }

    func testRoundTripsAndToleratesBadFields() throws {
        let treatments = GlucoseChartTreatments(
            start: minutes(-180),
            boluses: [.init(date: minutes(-12), amount: 0.25, isAutomatic: true)],
            tempBasals: [.init(start: minutes(-30), end: minutes(-5), rate: 1.35)]
        )
        let data = try JSONEncoder().encode(treatments)
        XCTAssertEqual(try JSONDecoder().decode(GlucoseChartTreatments.self, from: data), treatments)

        let start = minutes(-180).timeIntervalSinceReferenceDate
        let bad = #"{"s":\#(start),"bm":[10,20],"bu":[100],"ba":[false,true],"tm":"x","td":[5],"tr":[50]}"#
        let decoded = try JSONDecoder().decode(GlucoseChartTreatments.self, from: Data(bad.utf8))
        XCTAssertEqual(decoded.boluses, [.init(date: minutes(-170), amount: 1, isAutomatic: false)])
        XCTAssertTrue(decoded.tempBasals.isEmpty)
    }

    /// the watch gets the treatments, Garmin's copy of the state is built without them
    func testWatchStateCarriesTreatmentsAndOlderStatesDecode() throws {
        var state = WatchState()
        state.chartTreatments = GlucoseChartTreatments(
            start: minutes(-180),
            boluses: [.init(date: minutes(-12), amount: 2, isAutomatic: false)],
            tempBasals: []
        )
        let decoded = try JSONDecoder().decode(WatchState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(decoded.chartTreatments, state.chartTreatments)

        let older = try JSONDecoder().decode(WatchState.self, from: Data(#"{"tempTargets":[],"overrides":[]}"#.utf8))
        XCTAssertNil(older.chartTreatments)
    }

    /// three hours of five-minute SMBs and temp basals stay small
    func testThreeHoursStayAroundAKilobyte() throws {
        let history = stride(from: -175.0, through: 0, by: 5).flatMap {
            [bolus(0.15, at: minutes($0), smb: true)] + tempBasal(1.45, at: minutes($0), minutes: 30)
        }
        let data = try JSONEncoder().encode(GlucoseChartTreatments.recent(pumpHistory: history, now: now))
        XCTAssertLessThan(data.count, 1500)
    }
}

final class WatchCustomTempTargetTests: XCTestCase {
    private typealias Entry = WatchCustomTempTarget

    /// the crown's ranges: oref0's 80–200 mg/dL, in mmol/L the 0.1 steps that convert inside it
    func testRanges() {
        XCTAssertEqual(Entry.targetRange(mmol: false), 80 ... 200)
        XCTAssertEqual(Entry.targetRange(mmol: true).lowerBound, 4.5, accuracy: 1E-9)
        XCTAssertEqual(Entry.targetRange(mmol: true).upperBound, 11.1, accuracy: 1E-9)
        XCTAssertEqual(Entry.mmolPerMgdl, NSDecimalNumber(decimal: GlucoseUnits.exchangeRate).doubleValue, accuracy: 1E-12)
        XCTAssertEqual(Entry.durationRange(), 5 ... 1440)
        XCTAssertEqual(Entry.targetStep(mmol: true), 0.1)
        XCTAssertEqual(Entry.targetStep(mmol: false), 1)
    }

    func testValidationAsThePhoneConverts() {
        XCTAssertEqual(Entry(target: 4.5, mmol: true, minutes: 60).mgdl, 81)
        XCTAssertTrue(Entry(target: 4.5, mmol: true, minutes: 60).isValid)
        XCTAssertFalse(Entry(target: 4.4, mmol: true, minutes: 60).isValid)
        XCTAssertEqual(Entry(target: 11.1, mmol: true, minutes: 60).mgdl, 200)
        XCTAssertFalse(Entry(target: 11.2, mmol: true, minutes: 60).isValid)
        XCTAssertTrue(Entry(target: 80, mmol: false, minutes: 5).isValid)
        XCTAssertFalse(Entry(target: 79, mmol: false, minutes: 60).isValid)
        XCTAssertFalse(Entry(target: 201, mmol: false, minutes: 60).isValid)
        XCTAssertFalse(Entry(target: 140, mmol: false, minutes: 0).isValid)
        XCTAssertFalse(Entry(target: 140, mmol: false, minutes: 1441).isValid)
        // crown values snap to the unit's step
        XCTAssertEqual(Entry(target: 7.0000001, mmol: true, minutes: 60).target, 7.0, accuracy: 1E-9)
        XCTAssertEqual(Entry(target: 139.6, mmol: false, minutes: 59.6).target, 140)
        XCTAssertEqual(Entry(target: 139.6, mmol: false, minutes: 59.6).minutes, 60)
    }

    func testTexts() {
        XCTAssertEqual(Entry(target: 7, mmol: true, minutes: 60).targetText, "7.0 mmol/L")
        XCTAssertEqual(Entry(target: 140, mmol: false, minutes: 60).targetText, "140 mg/dL")
        XCTAssertEqual(Entry.durationText(45), "45 min")
        XCTAssertEqual(Entry.durationText(60), "1 h")
        XCTAssertEqual(Entry.durationText(90), "1 h 30 min")
    }

    func testStartingValues() {
        XCTAssertEqual(Entry.initialTarget(lastMgdl: nil, mmol: false), 140)
        XCTAssertEqual(Entry.initialTarget(lastMgdl: nil, mmol: true), 7.8, accuracy: 1E-9)
        XCTAssertEqual(Entry.initialTarget(lastMgdl: 160, mmol: true), 8.9, accuracy: 1E-9)
        XCTAssertEqual(Entry.initialTarget(lastMgdl: 300, mmol: false), 200)
        XCTAssertEqual(Entry.initialDuration(last: nil), 60)
        XCTAssertEqual(Entry.initialDuration(last: 43), 45)
        XCTAssertEqual(Entry.initialDuration(last: 0), 5)
    }

    /// the watch's message reaches the phone's parser; the phone's answer tells a new phone from an older one
    func testMessageAndAnswer() {
        let entry = Entry(target: 7.5, mmol: true, minutes: 90)
        XCTAssertEqual(Entry(message: entry.message), entry)
        XCTAssertEqual(WatchMessage(entry.message).customTempTarget, entry)
        XCTAssertNil(WatchMessage(entry.message).tempTarget)
        XCTAssertNil(Entry(message: ["tempTargetCustom": ["target": 7.5, "mmol": true]]))
        XCTAssertNil(WatchMessage(["tempTarget": "cancel"]).customTempTarget)

        XCTAssertEqual(Entry.Outcome(reply: WatchReply(confirmation: true, customTempTarget: true).dict), .confirmed)
        XCTAssertEqual(Entry.Outcome(reply: WatchReply(confirmation: false, customTempTarget: true).dict), .denied)
        // an older phone denies what it does not know, without the acknowledgement
        XCTAssertEqual(Entry.Outcome(reply: WatchReply.denied.dict), .phoneTooOld)
        XCTAssertNil(WatchReply.confirmed.dict[Entry.messageKey])
    }
}

final class WatchCustomOverrideTests: XCTestCase {
    private typealias Entry = WatchCustomOverride

    private func context(
        units: GlucoseUnits = .mmolL,
        extended: Bool = false
    ) -> OverrideProfilesConfig.OverrideForm.Context {
        OverrideProfilesConfig.OverrideForm.Context(
            units: units,
            extendedOverrides: extended,
            defaultSmbMinutes: 45,
            defaultUamMinutes: 60,
            defaultMaxIOB: 7,
            currentAutoIsfSettings: AutoISFsettings()
        )
    }

    func testRangesAndDefaults() {
        XCTAssertEqual(Entry.percentageRange(extended: false), 10 ... 200)
        XCTAssertEqual(Entry.percentageRange(extended: true), 10 ... 400)
        XCTAssertEqual(Entry.percentageStep, 1)
        XCTAssertEqual(Entry.durationRange(), 0 ... 1440)
        XCTAssertEqual(Entry.defaultPercentage, OverrideProfilesConfig.OverrideForm().percentage)
    }

    func testCrownDuration() {
        func minutes(_ crown: Double) -> Double? {
            Entry(percentage: 120, crownMinutes: crown, smbIsOff: false).minutes
        }
        XCTAssertNil(minutes(0))
        XCTAssertNil(minutes(1.4))
        XCTAssertEqual(minutes(4.6), 5)
        XCTAssertEqual(minutes(62), 60)
    }

    func testValidation() {
        func isValid(_ percentage: Double, _ minutes: Double?, smbIsOff: Bool = false, extended: Bool = false) -> Bool {
            let entry = Entry(percentage: percentage, minutes: minutes, smbIsOff: smbIsOff)
            let isValid = entry.isValid(extended: extended)
            XCTAssertEqual(entry.preset(id: "x", context: context(extended: extended)) != nil, isValid)
            return isValid
        }
        XCTAssertTrue(isValid(10, 60))
        XCTAssertFalse(isValid(9, 60))
        XCTAssertTrue(isValid(200, 60))
        XCTAssertFalse(isValid(201, 60))
        XCTAssertTrue(isValid(400, 60, extended: true))
        XCTAssertFalse(isValid(401, 60, extended: true))
        XCTAssertFalse(isValid(.nan, 60))
        XCTAssertTrue(isValid(120, nil))
        XCTAssertFalse(isValid(120, 0))
        XCTAssertFalse(isValid(120, -5))
        XCTAssertFalse(isValid(120, 1441))
        XCTAssertFalse(isValid(120, .infinity))
        // the form does not start an override that changes nothing
        XCTAssertFalse(isValid(100, 60))
        XCTAssertFalse(isValid(100, nil))
        XCTAssertTrue(isValid(100, 60, smbIsOff: true))
    }

    func testTexts() {
        XCTAssertEqual(Entry(percentage: 130, minutes: 90, smbIsOff: false).summary, "130 % for 1 h 30 min")
        XCTAssertEqual(Entry(percentage: 80, minutes: nil, smbIsOff: true).summary, "80 % indefinitely, SMBs off")
        XCTAssertEqual(Entry(percentage: 80, minutes: nil, smbIsOff: true).durationText, "Indefinite")
    }

    func testMessageAndAnswer() throws {
        for entry in [
            Entry(percentage: 130, minutes: 90, smbIsOff: false),
            Entry(percentage: 70, minutes: nil, smbIsOff: true)
        ] {
            XCTAssertEqual(Entry(message: entry.message), entry)
            let received = WatchMessage(entry.message)
            XCTAssertEqual(received.customOverride, entry)
            // an older phone reads none of its own entries
            XCTAssertNil(received.override)
            XCTAssertNil(received.tempTarget)
            XCTAssertNil(received.customTempTarget)
            XCTAssertNil(received.bolus)
            XCTAssertNil(received.carbs)
        }
        let finite = try XCTUnwrap(
            Entry(percentage: 130, minutes: 90, smbIsOff: true)
                .message["overrideCustom"] as? [String: Any]
        )
        XCTAssertEqual(finite["percentage"] as? Double, 130)
        XCTAssertEqual(finite["minutes"] as? Double, 90)
        XCTAssertEqual(finite["indefinite"] as? Bool, false)
        XCTAssertEqual(finite["smbIsOff"] as? Bool, true)
        // a missing duration is not taken for no end
        XCTAssertNil(Entry(message: ["overrideCustom": ["percentage": 130, "indefinite": false, "smbIsOff": false]]))
        XCTAssertNil(Entry(message: ["overrideCustom": ["percentage": 130, "smbIsOff": false]]))
        XCTAssertNil(WatchMessage(["override": "cancel"]).customOverride)

        func outcome(_ reply: WatchReply) -> WatchCustomTempTarget.Outcome {
            WatchCustomTempTarget.Outcome(reply: reply.dict, key: Entry.messageKey)
        }
        XCTAssertEqual(outcome(WatchReply(confirmation: true, customOverride: true)), .confirmed)
        XCTAssertEqual(outcome(WatchReply(confirmation: false, customOverride: true)), .denied)
        XCTAssertEqual(outcome(.denied), .phoneTooOld)
    }

    /// the same draft as the phone's form gives for these values, the rest at its defaults
    func testStartsWhatThePhonesFormWould() throws {
        for units in [GlucoseUnits.mmolL, .mgdL] {
            let context = context(units: units)
            var form = OverrideProfilesConfig.OverrideForm.defaults(context: context)
            form.percentage = 130
            form._indefinite = false
            form.duration = 90
            let entry = Entry(percentage: 130, minutes: 90, smbIsOff: false)
            let preset = try XCTUnwrap(entry.preset(id: "x", context: context))
            XCTAssertEqual(preset, form.snapshot(id: "x", name: nil, emoji: nil, context: context))
            XCTAssertNil(preset.name)
            // no target of its own
            XCTAssertEqual(preset.target, 6)
            XCTAssertTrue(preset.isfAndCr)
            XCTAssertFalse(preset.advancedSettings)
            XCTAssertFalse(preset.smbIsOff)
            XCTAssertFalse(preset.overrideMaxIOB)
            XCTAssertFalse(preset.overrideAutoISF)
        }
        let withoutSMB = try XCTUnwrap(Entry(percentage: 100, minutes: nil, smbIsOff: true).preset(id: "x", context: context()))
        XCTAssertTrue(withoutSMB.indefinite)
        XCTAssertEqual(withoutSMB.duration, 0)
        XCTAssertTrue(withoutSMB.smbIsOff)
        XCTAssertTrue(withoutSMB.advancedSettings)
        XCTAssertFalse(withoutSMB.smbIsAlwaysOff)
        XCTAssertEqual(withoutSMB.smbMinutes, 45)
        XCTAssertEqual(withoutSMB.uamMinutes, 60)
        XCTAssertEqual(withoutSMB.maxIOB, 7)
    }

    func testExtendedOverridesReachTheWatch() throws {
        var state = WatchState()
        XCTAssertNil(try JSONDecoder().decode(WatchState.self, from: JSONEncoder().encode(state)).extendedOverrides)
        state.extendedOverrides = true
        XCTAssertEqual(try JSONDecoder().decode(WatchState.self, from: JSONEncoder().encode(state)).extendedOverrides, true)
    }
}

final class WatchOverridesListTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func preset(_ id: String, minutes: Double? = nil, unnamedPercentage: Int? = nil) -> OverridePresets_ {
        OverridePresets_(
            name: "Preset " + id,
            id: id,
            until: minutes.map { now.addingTimeInterval($0 * 60) },
            description: "80%",
            unnamedPercentage: unnamedPercentage
        )
    }

    private func custom(_ percentage: Double = 80, description: String = "80%") -> OverridePresets_ {
        .custom(id: "x", until: now.addingTimeInterval(60 * 60), description: description, percentage: percentage)
    }

    func testOnlyARunningOverrideThatIsNoPresetIsAddedAsCustom() {
        let presets = [preset("a", minutes: 10), preset("b")]
        XCTAssertEqual(OverridePresets_.list(presets: presets, running: nil).map(\.id), ["a", "b"])

        let list = OverridePresets_.list(presets: presets, running: custom())
        XCTAssertEqual(list.map(\.id), ["a", "b", "x"])
        XCTAssertEqual(list.map(\.isCustom), [nil, nil, true])

        let running = OverridePresets_.custom(id: "a", until: now, description: "", percentage: 80)
        XCTAssertEqual(OverridePresets_.list(presets: presets, running: running).map(\.isCustom), [nil, nil])
    }

    func testTapCancelsTheRunningOverrideAndStartsAnyOther() {
        XCTAssertTrue(custom().cancelsOnTap(at: now))
        XCTAssertTrue(preset("a", minutes: 1).cancelsOnTap(at: now))
        XCTAssertFalse(preset("a").cancelsOnTap(at: now))
        // no longer running
        XCTAssertFalse(preset("a", minutes: 0).cancelsOnTap(at: now))
    }

    func testRunningOverrideIsFirstAndTheOthersKeepTheirOrder() {
        func order(_ overrides: [OverridePresets_]) -> [String] {
            OverridePresets_.runningFirst(overrides, now: now).map(\.id)
        }
        XCTAssertEqual(order([preset("c"), preset("a"), preset("b"), custom()]), ["x", "c", "a", "b"])
        XCTAssertEqual(order([preset("c"), preset("a", minutes: 1), preset("b")]), ["a", "c", "b"])
        // none running, or no longer
        XCTAssertEqual(order([preset("c"), preset("a", minutes: 0), preset("b")]), ["c", "a", "b"])
        XCTAssertEqual(order([]), [])
    }

    func testCustomRowSaysWhatItIs() {
        XCTAssertEqual(custom().title, "Custom · 80%")
        XCTAssertNil(custom().detail)
        XCTAssertEqual(custom(description: "7.0 mmol/L, 80%").detail, "7.0 mmol/L, 80%")
        XCTAssertEqual(custom(100, description: "").title, "Custom · 100%")
        XCTAssertNil(custom(100, description: "").detail)
        XCTAssertEqual(custom(.nan).title, "Custom")

        // a preset keeps its name and description, also a running one the phone found no name for
        let running = preset("a", minutes: 10, unnamedPercentage: 80)
        XCTAssertEqual(running.title, "Preset a")
        XCTAssertEqual(running.detail, "80%")
        XCTAssertNil(running.isCustom)
    }

    func testCustomFlagReachesTheWatchAndIsOptional() throws {
        let sent = try JSONDecoder().decode(OverridePresets_.self, from: JSONEncoder().encode(custom()))
        XCTAssertEqual(sent.isCustom, true)
        for field in ["", #","isCustom":"x""#] {
            let json = #"{"name":"custom","id":"a","description":""\#(field)}"#
            let received = try JSONDecoder().decode(OverridePresets_.self, from: Data(json.utf8))
            XCTAssertNil(received.isCustom)
            XCTAssertEqual(received.title, "custom")
        }
    }
}

final class WatchRunningTempTargetTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 820_000_000)

    private func target(
        low: Decimal?,
        high: Decimal?,
        minutes: Decimal = 60,
        startedAgo: TimeInterval = 600,
        name: String? = "Exercise"
    ) -> TempTarget {
        TempTarget(
            name: name,
            createdAt: now.addingTimeInterval(-startedAgo),
            targetTop: high,
            targetBottom: low,
            duration: minutes,
            enteredBy: TempTarget.manual,
            reason: name
        )
    }

    func testAnyActiveTempTargetMapsWithItsTargetInThePhonesUnits() {
        let custom = WatchRunningTempTarget(target(low: 140, high: 140, name: nil), mmol: true, now: now)
        XCTAssertEqual(custom?.name, TempTarget.custom)
        XCTAssertEqual(custom?.until, now.addingTimeInterval(50 * 60))
        XCTAssertEqual(custom?.targetText, "7.8 mmol/L")
        XCTAssertEqual(WatchRunningTempTarget(target(low: 100, high: 120), mmol: false, now: now)?.targetText, "100–120 mg/dL")
        XCTAssertEqual(WatchRunningTempTarget(target(low: nil, high: 150), mmol: false, now: now)?.targetText, "150 mg/dL")
        XCTAssertNil(WatchRunningTempTarget(target(low: nil, high: nil), mmol: false, now: now)?.targetText)
    }

    func testOnlyWhileActive() {
        XCTAssertNil(WatchRunningTempTarget(nil, mmol: false, now: now))
        // ended, a cancel record, not started yet
        XCTAssertNil(WatchRunningTempTarget(target(low: 140, high: 140, minutes: 10), mmol: false, now: now))
        XCTAssertNil(WatchRunningTempTarget(TempTarget.cancel(at: now.addingTimeInterval(-60)), mmol: false, now: now))
        XCTAssertNil(WatchRunningTempTarget(target(low: 140, high: 140, startedAgo: -60), mmol: false, now: now))
    }

    /// the running temp target wins over the preset marks; from an older phone the marked preset stands in
    func testRunningTempTargetIsTheChip() {
        let preset = TempTargetWatchPreset(name: "Preset", id: "a", description: "", until: now.addingTimeInterval(600))
        let running = WatchRunningTempTarget(name: "Temp target", until: now.addingTimeInterval(1200), targetText: "7.0 mmol/L")
        XCTAssertEqual(
            WatchActiveAdjustment.active(tempTargets: [preset], running: running, overrides: [], now: now),
            [WatchActiveAdjustment(kind: .tempTarget, name: "Temp target", until: running.until, detail: "7.0 mmol/L")]
        )
        XCTAssertEqual(
            WatchActiveAdjustment.active(tempTargets: [preset], running: nil, overrides: [], now: now),
            [WatchActiveAdjustment(kind: .tempTarget, name: "Preset", until: preset.until!)]
        )
        XCTAssertEqual(
            WatchActiveAdjustment.active(tempTargets: [], running: running, overrides: [], now: running.until),
            []
        )
    }

    func testStateCarriesItAndToleratesBadFields() throws {
        var state = WatchState()
        state.runningTempTarget = WatchRunningTempTarget(name: "Exercise", until: now, targetText: "140 mg/dL")
        let data = try JSONEncoder().encode(state)
        XCTAssertEqual(try JSONDecoder().decode(WatchState.self, from: data).runningTempTarget, state.runningTempTarget)
        XCTAssertLessThan(try JSONEncoder().encode(state.runningTempTarget).count, 100)

        let bad = try JSONDecoder().decode(
            WatchState.self,
            from: Data(#"{"tempTargets":[],"overrides":[],"runningTempTarget":{"name":3,"targetText":"x"}}"#.utf8)
        )
        XCTAssertEqual(bad.runningTempTarget, WatchRunningTempTarget(name: "Temp target", until: .distantPast, targetText: "x"))
        let older = try JSONDecoder().decode(WatchState.self, from: Data(#"{"tempTargets":[],"overrides":[]}"#.utf8))
        XCTAssertNil(older.runningTempTarget)
    }
}

final class WatchQuickActionTests: XCTestCase {
    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "WatchQuickActionTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    func testDefaultsToNoneAndTapInTheStoreAndTheState() throws {
        try withDefaults { defaults in
            XCTAssertEqual(WatchAppSettingsStore.quickAction(in: defaults), .empty)
            XCTAssertEqual(WatchAppSettingsStore.quickActionTrigger(in: defaults), .tap)
            var state = WatchState()
            WatchAppSettingsStore.apply(to: &state, from: defaults)
            XCTAssertEqual(state.quickAction, "none")
            XCTAssertEqual(state.chosenQuickAction, .empty)
            XCTAssertEqual(state.chosenQuickActionTrigger, .tap)
        }
    }

    func testEveryChoiceRoundTripsThroughTheStoreAndTheState() throws {
        try withDefaults { defaults in
            for action in WatchQuickAction.allCases {
                for trigger in WatchQuickActionTrigger.allCases {
                    WatchAppSettingsStore.setQuickAction(action, in: defaults)
                    WatchAppSettingsStore.setQuickActionTrigger(trigger, in: defaults)
                    XCTAssertEqual(WatchAppSettingsStore.quickAction(in: defaults), action)
                    XCTAssertEqual(WatchAppSettingsStore.quickActionTrigger(in: defaults), trigger)
                    var state = WatchState()
                    WatchAppSettingsStore.apply(to: &state, from: defaults)
                    let decoded = try JSONDecoder().decode(WatchState.self, from: JSONEncoder().encode(state))
                    XCTAssertEqual(decoded.chosenQuickAction, action)
                    XCTAssertEqual(decoded.chosenQuickActionTrigger, trigger)
                }
            }
        }
    }

    func testUnknownAndMissingValuesFallBack() throws {
        try withDefaults { defaults in
            defaults.set("later", forKey: "watchApp.quickAction")
            defaults.set("later", forKey: "watchApp.quickActionTrigger")
            XCTAssertEqual(WatchAppSettingsStore.quickAction(in: defaults), .empty)
            XCTAssertEqual(WatchAppSettingsStore.quickActionTrigger(in: defaults), .tap)
        }
        for json in [
            #"{"tempTargets":[],"overrides":[]}"#,
            #"{"tempTargets":[],"overrides":[],"quickAction":"later","quickActionTrigger":"later"}"#
        ] {
            let state = try JSONDecoder().decode(WatchState.self, from: Data(json.utf8))
            XCTAssertEqual(state.chosenQuickAction, .empty)
            XCTAssertEqual(state.chosenQuickActionTrigger, .tap)
        }
    }

    func testEachActionOpensItsScreen() {
        let screens: [(WatchQuickAction, WatchEntryScreen?)] = [
            (.empty, nil), (.carbs, .carbs), (.bolus, .bolus), (.tempTarget, .tempTargets), (.override, .overrides)
        ]
        XCTAssertEqual(screens.map(\.0), WatchQuickAction.allCases)
        for (action, screen) in screens {
            XCTAssertEqual(WatchQuickButton(action: action, trigger: .tap)?.screen, screen)
        }
    }

    /// the button shows for every action but none, also for the one of temp targets and overrides the treatments page
    /// does not offer
    func testShowsWhateverTheTreatmentsPageOffers() {
        XCTAssertEqual(WatchEntryScreen.available(usesTempTargets: true), [.carbs, .tempTargets, .bolus])
        XCTAssertEqual(WatchEntryScreen.available(usesTempTargets: false), [.carbs, .overrides, .bolus])
        XCTAssertNil(WatchQuickButton(action: .empty, trigger: .tap))
        for action in WatchQuickAction.allCases where action != .empty {
            XCTAssertNotNil(WatchQuickButton(action: action, trigger: .tap))
        }
    }

    func testTriggerIsKept() {
        for trigger in WatchQuickActionTrigger.allCases {
            XCTAssertEqual(WatchQuickButton(action: .carbs, trigger: trigger)?.trigger, trigger)
        }
    }

    /// nothing moves without a button; with one the bottom line ends before it
    func testTrailingRoom() {
        XCTAssertEqual(WatchQuickButton.trailingRoom(for: nil), 0)
        let button = WatchQuickButton(action: .carbs, trigger: .tap)
        XCTAssertNotNil(button)
        XCTAssertGreaterThan(WatchQuickButton.trailingRoom(for: button), WatchQuickButton.diameter)
    }
}
