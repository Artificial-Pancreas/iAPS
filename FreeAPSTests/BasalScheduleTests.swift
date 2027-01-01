import Combine
@testable import FreeAPS
import LoopKit
import XCTest

class BasalScheduleTests: XCTestCase {
    private struct PumpRejected: LocalizedError {
        var errorDescription: String? { "rejected" }
    }

    private func entry(_ minutes: Int, _ rate: Decimal) -> BasalProfileEntry {
        BasalProfileEntry(start: String(format: "%02d:%02d:00", minutes / 60, minutes % 60), minutes: minutes, rate: rate)
    }

    // MARK: - Rounding for the pump (Autotune, Nightscout import)

    private let podRates = stride(from: 0.05, through: 30, by: 0.05).map { ($0 * 100).rounded() / 100 }

    func testRoundingKeepsRatesThePumpCanDeliver() {
        let profile = [entry(0, 0.5), entry(180, 0.85)]
        XCTAssertEqual(profile.roundedForPump(supportedBasalRates: podRates, concentration: 1), profile)
    }

    func testRoundingMovesRatesToTheNearestPumpRate() {
        let rounded = [entry(0, 0.83), entry(180, 0.01)].roundedForPump(supportedBasalRates: podRates, concentration: 1)
        XCTAssertEqual(rounded, [entry(0, 0.85), entry(180, 0.05)])
    }

    func testRoundingAccountsForTheInsulinConcentration() {
        // U200: the pump gets half the rate, so only multiples of 0.1 U/hr can be delivered.
        let rounded = [entry(0, 0.83), entry(180, 1.2)].roundedForPump(supportedBasalRates: podRates, concentration: 2)
        XCTAssertEqual(rounded, [entry(0, 0.8), entry(180, 1.2)])
        for item in rounded {
            XCTAssertTrue(podRates.contains { abs($0 - Double(item.rate) / 2) < 1E-9 })
        }
    }

    func testRoundingLeavesTheProfileAloneWithoutPumpRates() {
        let profile = [entry(0, 0.83)]
        XCTAssertEqual(profile.roundedForPump(supportedBasalRates: [], concentration: 1), profile)
        XCTAssertEqual(profile.roundedForPump(supportedBasalRates: podRates, concentration: 0), profile)
    }

    // MARK: - Editor rate list

    func testEditorOffersThePumpRatesInRealUnits() {
        let supported = podRates.map { Decimal($0) }
        let u100 = BasalProfileEditor.rateValues(supportedBasalRates: supported, concentration: 1)
        XCTAssertEqual(Array(u100.prefix(3)), [0.05, 0.1, 0.15])
        let u200 = BasalProfileEditor.rateValues(supportedBasalRates: supported, concentration: 2)
        XCTAssertEqual(Array(u200.prefix(3)), [0.1, 0.2, 0.3])
        let u50 = BasalProfileEditor.rateValues(supportedBasalRates: supported, concentration: 0.5)
        XCTAssertEqual(Array(u50.prefix(3)), [0.025, 0.05, 0.075])
        XCTAssertEqual(BasalProfileEditor.rateValues(supportedBasalRates: nil, concentration: 2).first, 0.05)
    }

    func testEditorFindsEveryRateRoundedForThePump() {
        let supported = podRates.map { Decimal($0) }
        for concentration in [0.1, 0.5, 1, 2] {
            let list = BasalProfileEditor.rateValues(supportedBasalRates: supported, concentration: concentration)
            let wanted = stride(from: 0.01, through: 3, by: 0.01).map { entry(0, Decimal($0)) }
            for item in wanted.roundedForPump(supportedBasalRates: podRates, concentration: concentration) {
                let index = BasalProfileEditor.rateIndex(for: item.rate, in: list)
                XCTAssertEqual(list[index], item.rate, "U\(concentration * 100)")
            }
        }
    }

    func testEditorShowsTheNearestRateForOneNotInTheList() {
        let list: [Decimal] = [0, 0.1, 0.2, 0.3]
        XCTAssertEqual(BasalProfileEditor.rateIndex(for: 0.22, in: list), 2)
        XCTAssertEqual(BasalProfileEditor.rateIndex(for: 0.15, in: list), 1)
        XCTAssertEqual(BasalProfileEditor.rateIndex(for: 5, in: list), 3)
    }

    // MARK: - Pump setup

    func testSetupUsesEveryEntryOfTheSavedProfile() throws {
        let schedule = try XCTUnwrap(PumpConfig.initialBasalSchedule(
            from: [entry(0, 0.5), entry(180, 0.8), entry(1410, 0.65)],
            concentration: 1
        ))
        XCTAssertEqual(schedule.items.map(\.startTime), [0, 10800, 84600])
        XCTAssertEqual(schedule.items.map(\.value), [0.5, 0.8, 0.65])
    }

    func testSetupScalesRatesToTheInsulinConcentration() throws {
        let schedule = try XCTUnwrap(PumpConfig.initialBasalSchedule(from: [entry(0, 1), entry(60, 0.5)], concentration: 2))
        XCTAssertEqual(schedule.items.map(\.value), [0.5, 0.25])
    }

    func testSetupHasNoScheduleWithoutAValidProfile() {
        let invalid: [String: [BasalProfileEntry]?] = [
            "missing": nil,
            "malformed": [BasalProfileEntry](from: "[{\"start\": \"00:00:00\"}]"),
            "empty": [],
            "not from midnight": [entry(30, 1)],
            "duplicate time": [entry(0, 1), entry(0, 2)],
            "out of order": [entry(0, 1), entry(120, 2), entry(60, 1)],
            "past the day": [entry(0, 1), entry(1440, 2)],
            "negative rate": [entry(0, -1)]
        ]
        for (name, profile) in invalid {
            XCTAssertNil(PumpConfig.initialBasalSchedule(from: profile, concentration: 1), name)
        }
        XCTAssertNil(PumpConfig.initialBasalSchedule(from: [entry(0, 1)], concentration: 0))
    }

    // MARK: - Editor

    private func finishSave(
        _ state: BasalProfileEditor.StateModel,
        _ result: Result<Void, Error>,
        whileSaving: () -> Void = {}
    ) {
        let done = expectation(description: "save finished")
        let pump = PassthroughSubject<Void, Error>()
        state.save { _ in pump.eraseToAnyPublisher() }
        XCTAssertTrue(state.syncInProgress)
        whileSaving()
        switch result {
        case .success:
            pump.send(())
            pump.send(completion: .finished)
        case let .failure(error):
            pump.send(completion: .failure(error))
        }
        DispatchQueue.main.async { done.fulfill() }
        wait(for: [done], timeout: 2)
        XCTAssertFalse(state.syncInProgress)
    }

    func testEditorKeepsTheErrorOfARejectedSaveUntilTheNextOne() {
        let state = BasalProfileEditor.StateModel(resolver: FreeAPSApp.resolver)

        finishSave(state, .success(()))
        XCTAssertTrue(state.saved)
        XCTAssertNil(state.saveError)

        finishSave(state, .failure(PumpRejected()))
        XCTAssertFalse(state.saved)
        XCTAssertEqual(state.saveError, "rejected")

        state.calcTotal() // an edit
        XCTAssertEqual(state.saveError, "rejected")

        finishSave(state, .success(()))
        XCTAssertTrue(state.saved)
        XCTAssertNil(state.saveError)
    }

    func testEditorIsNotSavedAfterAnEdit() {
        let state = BasalProfileEditor.StateModel(resolver: FreeAPSApp.resolver)
        state.items = [BasalProfileEditor.Item(rateIndex: 0, timeIndex: 0)]

        finishSave(state, .success(()))
        XCTAssertTrue(state.saved)
        state.add()
        XCTAssertFalse(state.saved)

        finishSave(state, .success(()), whileSaving: { state.add() })
        XCTAssertFalse(state.saved)
        XCTAssertNil(state.saveError)
    }
}
