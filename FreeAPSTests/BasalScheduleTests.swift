@testable import FreeAPS
import LoopKit
import XCTest

final class BasalScheduleTests: XCTestCase {
    private struct PumpRejected: LocalizedError {
        var errorDescription: String? { "rejected" }
    }

    private func entry(_ minutes: Int, _ rate: Decimal) -> BasalProfileEntry {
        BasalProfileEntry(start: String(format: "%02d:%02d:00", minutes / 60, minutes % 60), minutes: minutes, rate: rate)
    }

    private func rate(_ string: String) -> Decimal { Decimal(string: string)! }

    /// 0 to 30 U/hr in 0.05 steps, like a DASH pod
    private let podRates = (0 ... 600).map { Double($0) / 20 }
    /// A Medtronic x23: 0.025 steps below 1 U/hr, 0.05 to 10, 0.1 to 35
    private let minimedRates = (0 ... 39).map { Double($0) / 40 } + (20 ... 199).map { Double($0) / 20 }
        + (100 ... 350).map { Double($0) / 10 }
    /// A Dana: 0 to 3 U/hr in 0.01 steps
    private let danaRates = (0 ... 300).map { Double($0) / 100 }

    // MARK: - Rounding for the pump

    func testRoundingKeepsRatesThePumpCanDeliver() {
        let profile = [entry(0, rate("0.5")), entry(180, rate("0.85"))]
        XCTAssertEqual(profile.roundedForPump(supportedBasalRates: podRates, concentration: 1), profile)
        XCTAssertTrue(profile.isDeliverable(supportedBasalRates: podRates, concentration: 1))
    }

    func testRoundingMovesRatesToTheNearestPumpRate() {
        let profile = [entry(0, rate("0.83")), entry(180, rate("0.01"))]
        XCTAssertEqual(
            profile.roundedForPump(supportedBasalRates: podRates, concentration: 1),
            [entry(0, rate("0.85")), entry(180, rate("0.05"))]
        )
        XCTAssertFalse(profile.isDeliverable(supportedBasalRates: podRates, concentration: 1))
    }

    func testRoundingNeverGivesAZeroRate() {
        // the pod accepts 0 U/hr, the algorithm does not
        XCTAssertEqual(
            [entry(0, rate("0.02")), entry(60, 0)].roundedForPump(supportedBasalRates: podRates, concentration: 1),
            [entry(0, rate("0.05")), entry(60, rate("0.05"))]
        )
        XCTAssertEqual(
            [entry(0, rate("0.02"))].roundedForPump(supportedBasalRates: podRates, concentration: 2),
            [entry(0, rate("0.1"))]
        )
    }

    func testAZeroRateIsRefused() {
        let profile = [entry(0, 1), entry(60, 0)]
        XCTAssertFalse(profile.isValidSchedule)
        XCTAssertThrowsError(try profile.checkedForPump(supportedBasalRates: podRates, concentration: 1)) {
            XCTAssertEqual($0 as? BasalScheduleError, .zeroRate)
        }
        XCTAssertThrowsError(try PumpConfig.initialBasalSchedule(from: profile, concentration: 1))
        XCTAssertFalse(profile.isDeliverable(supportedBasalRates: podRates, concentration: 1))
    }

    func testRoundingAccountsForTheInsulinConcentration() {
        // U200: the pump gets half the rate, so only multiples of 0.1 U/hr can be delivered.
        let rounded = [entry(0, rate("0.83")), entry(180, rate("1.2")), entry(360, rate("0.15"))]
            .roundedForPump(supportedBasalRates: podRates, concentration: 2)
        XCTAssertEqual(rounded, [entry(0, rate("0.8")), entry(180, rate("1.2")), entry(360, rate("0.1"))])
        // U50: the pump gets twice the rate, steps of 0.025 U/hr.
        XCTAssertEqual(
            [entry(0, rate("0.83"))].roundedForPump(supportedBasalRates: podRates, concentration: 0.5),
            [entry(0, rate("0.825"))]
        )
    }

    func testThePumpIsSentItsOwnValueForEveryRoundedRate() {
        // bit for bit: a pump that truncates runs the step below for a value just under its own
        for (name, pumpRates) in [("pod", podRates), ("minimed", minimedRates), ("dana", danaRates)] {
            for concentration in [0.1, 0.25, 0.4, 0.5, 1, 2] {
                // up to the highest rate the pump reaches at this concentration: above it nothing is rounded
                let highest = Decimal(pumpRates.max()!) * Decimal(concentration)
                let wanted = ((1 ... 300).map { entry(0, Decimal($0) / 1000) } + (1 ... 300).map { entry(0, Decimal($0) / 100) })
                    .filter { $0.rate <= highest }
                let rounded = wanted.roundedForPump(supportedBasalRates: pumpRates, concentration: concentration)
                let sent = rounded.pumpScheduleItems(supportedBasalRates: pumpRates, concentration: concentration)
                for (item, value) in zip(rounded, sent) {
                    XCTAssertTrue(pumpRates.contains(value.value), "\(name): \(item.rate) U/hr at \(concentration)")
                    XCTAssertGreaterThan(value.value, 0)
                }
                // rounding again changes nothing
                XCTAssertEqual(rounded.roundedForPump(supportedBasalRates: pumpRates, concentration: concentration), rounded)
            }
        }
    }

    func testARateHalfwayBetweenTwoGoesToTheLowerOne() {
        for hundredths in stride(from: 15, through: 995, by: 10) {
            // x.x5 at U200 on a pod is halfway between two multiples of 0.1
            let rounded = [entry(0, Decimal(hundredths) / 100)].roundedForPump(supportedBasalRates: podRates, concentration: 2)
            XCTAssertEqual(rounded.first?.rate, Decimal(hundredths - 5) / 100)
        }
    }

    func testRatesReadFromAFileAreRoundedLikeTheirExactValues() throws {
        // the profile is decoded through Double
        let json = "[{\"start\":\"00:00:00\",\"minutes\":0,\"rate\":0.15},{\"start\":\"01:00:00\",\"minutes\":60,\"rate\":0.3}]"
        let decoded = try JSONCoding.decoder.decode([BasalProfileEntry].self, from: Data(json.utf8))
        XCTAssertTrue(decoded.isDeliverable(supportedBasalRates: podRates, concentration: 1))
        XCTAssertEqual(
            decoded.roundedForPump(supportedBasalRates: podRates, concentration: 2).map(\.rate),
            [rate("0.1"), rate("0.3")]
        )
    }

    func testRoundingDoesNotLowerARateAboveThePumpsHighest() {
        let profile = [entry(0, rate("3.5")), entry(60, rate("1.234"))]
        XCTAssertEqual(
            profile.roundedForPump(supportedBasalRates: danaRates, concentration: 1),
            [entry(0, rate("3.5")), entry(60, rate("1.23"))]
        )
        // so the check still refuses it after a rounding
        let rounded = profile.roundedForPump(supportedBasalRates: danaRates, concentration: 1)
        XCTAssertThrowsError(try rounded.checkedForPump(supportedBasalRates: danaRates, concentration: 1)) {
            XCTAssertEqual($0 as? BasalScheduleError, .rateTooHigh(rate: rate("3.5"), maximum: 3))
        }
        // 2 U/hr on a Dana with U50 insulin would need 4 U/hr from the pump
        XCTAssertThrowsError(try [entry(0, 2)].checkedForPump(supportedBasalRates: danaRates, concentration: 0.5))
    }

    func testEntriesThePumpHasNoPlaceForAreRefused() {
        let halfHours = [entry(0, 1), entry(90, 2), entry(180, 1)]
        XCTAssertThrowsError(
            try halfHours.checkedForPump(supportedBasalRates: danaRates, concentration: 1, minimumEntryDuration: 3600)
        ) {
            XCTAssertEqual($0 as? BasalScheduleError, .entryBetweenSteps(minutes: 60))
        }
        XCTAssertNoThrow(
            try halfHours.checkedForPump(supportedBasalRates: podRates, concentration: 1, minimumEntryDuration: 1800)
        )
        XCTAssertThrowsError(
            try halfHours.checkedForPump(supportedBasalRates: podRates, concentration: 1, maximumEntryCount: 2)
        ) {
            XCTAssertEqual($0 as? BasalScheduleError, .tooManyEntries(maximum: 2))
        }
    }

    func testRoundingLeavesTheProfileAloneWithoutPumpRates() {
        let profile = [entry(0, rate("0.83"))]
        XCTAssertEqual(profile.roundedForPump(supportedBasalRates: [], concentration: 1), profile)
        XCTAssertEqual(profile.roundedForPump(supportedBasalRates: podRates, concentration: 0), profile)
    }

    // MARK: - What must not be sent

    func testARateAboveThePumpsHighestIsRefused() {
        XCTAssertThrowsError(
            try [entry(0, 31)].checkedForPump(supportedBasalRates: podRates, concentration: 1)
        ) { error in
            XCTAssertEqual(error as? BasalScheduleError, .rateTooHigh(rate: 31, maximum: 30))
        }
        // U200 doubles what the pump can deliver in real units
        XCTAssertEqual(
            try [entry(0, 31)].checkedForPump(supportedBasalRates: podRates, concentration: 2),
            [entry(0, 31)]
        )
        XCTAssertThrowsError(try [entry(0, 16)].checkedForPump(supportedBasalRates: podRates, concentration: 0.5))
    }

    func testAnInvalidProfileOrConcentrationIsRefused() {
        let invalid: [String: [BasalProfileEntry]] = [
            "empty": [],
            "not from midnight": [entry(30, 1)],
            "duplicate time": [entry(0, 1), entry(0, 2)],
            "out of order": [entry(0, 1), entry(120, 2), entry(60, 1)],
            "past the day": [entry(0, 1), entry(1440, 2)],
            "negative rate": [entry(0, -1)]
        ]
        for (name, profile) in invalid {
            XCTAssertFalse(profile.isValidSchedule, name)
            XCTAssertThrowsError(try profile.checkedForPump(supportedBasalRates: podRates, concentration: 1), name) {
                XCTAssertEqual($0 as? BasalScheduleError, .invalidProfile, name)
            }
        }
        XCTAssertThrowsError(try [entry(0, 1)].checkedForPump(supportedBasalRates: podRates, concentration: 0)) {
            XCTAssertEqual($0 as? BasalScheduleError, .invalidConcentration)
        }
    }

    // MARK: - The algorithm's minimum rate

    func testARateUnderTheMinimumIsRefusedLikeZero() {
        XCTAssertThrowsError(try [entry(0, rate("0.005"))].checkSchedule()) {
            XCTAssertEqual($0 as? BasalScheduleError, .zeroRate)
        }
        XCTAssertNoThrow(try [entry(0, rate("0.01"))].checkSchedule())
    }

    func testRoundingAndTheEditorStayAtOrAboveTheMinimum() {
        // a pod with U10 insulin delivers 0.005 U/hr steps: 0.005 is under the minimum, 0.01 is the lowest allowed
        XCTAssertEqual(
            [entry(0, rate("0.004"))].roundedForPump(supportedBasalRates: podRates, concentration: 0.1),
            [entry(0, rate("0.01"))]
        )
        XCTAssertEqual(BasalProfileEditor.rateValues(supportedBasalRates: podRates, concentration: 0.1).first, rate("0.01"))
    }

    // MARK: - Pump setup

    func testSetupUsesEveryEntryOfTheSavedProfileScaledToTheConcentration() throws {
        let profile = [entry(0, rate("0.5")), entry(180, rate("0.8")), entry(1410, rate("0.6"))]
        let u100 = try XCTUnwrap(try PumpConfig.initialBasalSchedule(from: profile, concentration: 1))
        XCTAssertEqual(u100.items.map(\.startTime), [0, 10800, 84600])
        XCTAssertEqual(u100.items.map(\.value), [0.5, 0.8, 0.6])
        let u200 = try XCTUnwrap(try PumpConfig.initialBasalSchedule(from: profile, concentration: 2))
        XCTAssertEqual(u200.items.map(\.value), [0.25, 0.4, 0.3])
    }

    func testSetupGivesAKnownPumpOnlyRatesItCanDeliver() throws {
        // 0.15 U/hr of U200 is 0.075 for the pod, which would run 0.05: it is given the nearest, 0.05 (0.1 U/hr)
        let schedule = try XCTUnwrap(try PumpConfig.initialBasalSchedule(
            from: [entry(0, rate("0.15")), entry(60, rate("0.02"))],
            concentration: 2,
            supportedBasalRates: podRates,
            maximumEntryCount: 24
        ))
        XCTAssertEqual(schedule.items.map(\.value), [0.05, 0.05])
        XCTAssertThrowsError(try PumpConfig.initialBasalSchedule(
            from: [entry(0, 4)],
            concentration: 1,
            supportedBasalRates: danaRates
        ))
    }

    func testSetupHasNoScheduleWithoutAValidSavedProfile() {
        XCTAssertNil(try PumpConfig.initialBasalSchedule(from: nil, concentration: 1))
        XCTAssertThrowsError(try PumpConfig.initialBasalSchedule(from: [], concentration: 1))
        XCTAssertThrowsError(try PumpConfig.initialBasalSchedule(from: [entry(30, 1)], concentration: 1))
        XCTAssertThrowsError(try PumpConfig.initialBasalSchedule(from: [entry(0, 1), entry(0, 2)], concentration: 1))
        XCTAssertThrowsError(try PumpConfig.initialBasalSchedule(from: [entry(0, 1)], concentration: 0))
    }

    // MARK: - Editor rate list

    func testEditorOffersThePumpRatesInRealUnits() {
        let u100 = BasalProfileEditor.rateValues(supportedBasalRates: podRates, concentration: 1)
        XCTAssertEqual(Array(u100.prefix(3)), [rate("0.05"), rate("0.1"), rate("0.15")])
        let u200 = BasalProfileEditor.rateValues(supportedBasalRates: podRates, concentration: 2)
        XCTAssertEqual(Array(u200.prefix(3)), [rate("0.1"), rate("0.2"), rate("0.3")])
        XCTAssertEqual(u200.last, 60)
        let u50 = BasalProfileEditor.rateValues(supportedBasalRates: podRates, concentration: 0.5)
        XCTAssertEqual(Array(u50.prefix(3)), [rate("0.025"), rate("0.05"), rate("0.075")])
        XCTAssertEqual(BasalProfileEditor.rateValues(supportedBasalRates: nil, concentration: 2).first, rate("0.05"))
    }

    func testEditorFindsEveryRateRoundedForThePump() {
        for concentration in [0.1, 0.4, 0.5, 1, 2] {
            let list = BasalProfileEditor.rateValues(supportedBasalRates: podRates, concentration: concentration)
            let wanted = (1 ... 300).map { entry(0, Decimal($0) / 100) }
            for item in wanted.roundedForPump(supportedBasalRates: podRates, concentration: concentration) {
                XCTAssertTrue(list.contains(item.rate), "\(item.rate) U/hr at \(concentration)")
            }
        }
    }

    func testEditorShowsTheNearestRateForOneNotInTheList() {
        let list: [Decimal] = [0, rate("0.1"), rate("0.2"), rate("0.3")]
        XCTAssertEqual(BasalProfileEditor.rateIndex(for: rate("0.22"), in: list), 2)
        XCTAssertEqual(BasalProfileEditor.rateIndex(for: rate("0.15"), in: list), 1)
        XCTAssertEqual(BasalProfileEditor.rateIndex(for: 5, in: list), 3)
    }

    // MARK: - Editor saves

    /// An editor with one valid entry, whatever the test host has saved. No pump in the host: the list is the
    /// 0.05 to 10 one at every concentration.
    @MainActor private func editor() async throws -> BasalProfileEditor.StateModel {
        let state = BasalProfileEditor.StateModel(resolver: FreeAPSApp.resolver)
        for _ in 0 ..< 500 where state.rateValues.isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try XCTSkipIf(state.rateValues.isEmpty, "the editor did not load")
        state.items = [BasalProfileEditor.Item(rateIndex: 3, timeIndex: 0)]
        return state
    }

    // Both saves are refused before anything is written: nothing in the host's storage changes.

    @MainActor func testEditorShowsARejectedSaveAndIsNotSaved() async throws {
        let state = try await editor()
        await state.syncProfile(newConcentration: nil) { _, _ in throw PumpRejected() }
        XCTAssertEqual(state.saveError, "rejected")
        XCTAssertFalse(state.saved)
        XCTAssertFalse(state.syncInProgress)
    }

    @MainActor func testAConcentrationChangeSyncsThePumpWithTheNewConcentrationFirst() async throws {
        let state = try await editor()
        let shown = state.items.map { state.rateValues[$0.rateIndex] }
        var sent: (profile: [BasalProfileEntry], concentration: Double)?
        await state.syncProfile(newConcentration: 2) { profile, concentration in
            sent = (profile, concentration)
            throw PumpRejected()
        }
        XCTAssertEqual(sent?.concentration, 2)
        XCTAssertEqual(sent?.profile.map(\.rate), shown)
        XCTAssertEqual(state.saveError, "rejected")
        XCTAssertFalse(state.saved)
        XCTAssertEqual(state.items.map { state.rateValues[$0.rateIndex] }, shown)
    }

    @MainActor func testEditorRefusesAProfileThatIsNotAValidSchedule() async throws {
        let state = try await editor()
        state.items = []
        var synced = false
        await state.syncProfile(newConcentration: nil) { _, _ in
            synced = true
            return nil
        }
        XCTAssertFalse(synced)
        XCTAssertNotNil(state.saveError)
        XCTAssertFalse(state.saved)
    }

    /// 00:00 and 06:00, then an entry added at the end and moved to 03:00
    @MainActor private func editorWithAnEntryMovedEarlier() async throws -> BasalProfileEditor.StateModel {
        let state = try await editor()
        state.items.append(BasalProfileEditor.Item(rateIndex: 5, timeIndex: 12))
        state.add()
        let added = try XCTUnwrap(state.items.last)
        added.rateIndex = 7
        added.timeIndex = 6
        state.calcTotal()
        return state
    }

    @MainActor func testAnEntryMovedEarlierIsPutInOrderWhenItsPickersClose() async throws {
        let state = try await editorWithAnEntryMovedEarlier()
        state.orderAfterEdit()
        XCTAssertEqual(state.items.map(\.timeIndex), [0, 6, 12])
        XCTAssertEqual(state.items.map(\.rateIndex), [3, 7, 5])
        let rates = state.rateValues
        XCTAssertEqual(state.total, rates[3] * 3 + rates[7] * 3 + rates[5] * 18)
    }

    @MainActor func testClosingThePickersWithoutAnEditKeepsTheSavedNote() async throws {
        let state = try await editor()
        state.saved = true
        state.orderAfterEdit()
        XCTAssertTrue(state.saved)
    }

    @MainActor func testEditorSavesAnEntryMovedEarlierInOrder() async throws {
        let state = try await editorWithAnEntryMovedEarlier()
        let storage = try XCTUnwrap(FreeAPSApp.resolver.resolve(FileStorage.self))
        let appCoordinator = try XCTUnwrap(FreeAPSApp.resolver.resolve(AppCoordinator.self))
        let stored = await storage.retrieveRaw(OpenAPS.Settings.basalProfile)
        let current = appCoordinator.basalProfile.value

        var sent: [BasalProfileEntry]?
        await state.syncProfile(newConcentration: nil) { profile, _ in
            sent = profile
            return profile
        }
        let saved = appCoordinator.basalProfile.value

        if let stored {
            await storage.save(stored, as: OpenAPS.Settings.basalProfile)
        } else {
            await storage.remove(OpenAPS.Settings.basalProfile)
        }
        appCoordinator.setBasalProfile(current)

        let rates = state.rateValues
        XCTAssertEqual(sent, [entry(0, rates[3]), entry(180, rates[7]), entry(360, rates[5])])
        XCTAssertEqual(saved, sent)
        XCTAssertNil(state.saveError)
        XCTAssertTrue(state.saved)
        XCTAssertEqual(state.items.map(\.timeIndex), [0, 6, 12])
    }
}

/// What the other schedule editors save after an entry is added at the end and moved to an earlier time
final class ScheduleEditorOrderTests: XCTestCase {
    /// The editor loads in a main actor task started by its init: this one runs after it
    @MainActor private func loaded<State>(_ state: State) async -> State {
        await Task { @MainActor in }.value
        return state
    }

    @MainActor func testSensitivitiesAreSavedInOrder() async throws {
        let state = await loaded(ISFEditor.StateModel(resolver: FreeAPSApp.resolver))
        state.items = [ISFEditor.Item(rateIndex: 3, timeIndex: 0), ISFEditor.Item(rateIndex: 5, timeIndex: 12)]
        state.add()
        let added = try XCTUnwrap(state.items.last)
        added.rateIndex = 7
        added.timeIndex = 6
        state.items.append(ISFEditor.Item(rateIndex: 9, timeIndex: 12)) // a second one at 06:00

        let schedule = state.orderedSchedule()
        XCTAssertEqual(schedule.map(\.offset), [0, 180, 360])
        XCTAssertEqual(schedule.map(\.start), ["00:00:00", "03:00:00", "06:00:00"])
        XCTAssertEqual(schedule.prefix(2).map(\.sensitivity), [state.rateValues[3], state.rateValues[7]])
        XCTAssertEqual(state.items.map(\.timeIndex), [0, 6, 12])
    }

    @MainActor func testCarbRatiosAreSavedInOrder() async throws {
        let state = await loaded(CREditor.StateModel(resolver: FreeAPSApp.resolver))
        state.items = [CREditor.Item(rateIndex: 3, timeIndex: 0), CREditor.Item(rateIndex: 5, timeIndex: 12)]
        state.add()
        let added = try XCTUnwrap(state.items.last)
        added.rateIndex = 7
        added.timeIndex = 6
        state.items.append(CREditor.Item(rateIndex: 9, timeIndex: 12)) // a second one at 06:00

        let schedule = state.orderedSchedule()
        XCTAssertEqual(schedule.map(\.offset), [0, 180, 360])
        XCTAssertEqual(schedule.map(\.start), ["00:00:00", "03:00:00", "06:00:00"])
        XCTAssertEqual(schedule.prefix(2).map(\.ratio), [state.rateValues[3], state.rateValues[7]])
        XCTAssertEqual(state.items.map(\.timeIndex), [0, 6, 12])
    }

    @MainActor func testTargetsAreSavedInOrder() async throws {
        let state = await loaded(TargetsEditor.StateModel(resolver: FreeAPSApp.resolver))
        state.items = [
            TargetsEditor.Item(lowIndex: 3, highIndex: 3, timeIndex: 0),
            TargetsEditor.Item(lowIndex: 5, highIndex: 5, timeIndex: 12)
        ]
        state.add()
        let added = try XCTUnwrap(state.items.last)
        added.lowIndex = 7
        added.timeIndex = 6
        state.items.append(TargetsEditor.Item(lowIndex: 9, highIndex: 9, timeIndex: 12)) // a second one at 06:00

        let schedule = state.orderedSchedule()
        XCTAssertEqual(schedule.map(\.offset), [0, 180, 360])
        XCTAssertEqual(schedule.map(\.start), ["00:00:00", "03:00:00", "06:00:00"])
        XCTAssertEqual(schedule.prefix(2).map(\.low), [state.rateValues[3], state.rateValues[7]])
        XCTAssertEqual(schedule.prefix(2).map(\.high), schedule.prefix(2).map(\.low))
        XCTAssertEqual(state.items.map(\.timeIndex), [0, 6, 12])
    }
}
