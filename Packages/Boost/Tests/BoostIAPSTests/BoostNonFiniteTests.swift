@testable import BoostCore
@testable import BoostIAPS
import Foundation
import XCTest

/// No dose from a non-finite value, and a trace of the cycle that met one.
final class BoostNonFiniteTests: XCTestCase {
    private let context = BoostSuggestionContext(reservoir: 100, totalDailyDose: nil, override: nil)

    /// Night window closing the gate (night mode stood aside for COB), flat 120, COB 10 with no carbs entered.
    /// Without the meal check V1's insulinReq was NaN and its SMB the whole max IOB room (5 U).
    private func contradictoryMealAtNight() -> (BoostFixture, BoostSettings) {
        var settings = BoostSettings()
        settings.nightModeEnabled = true
        settings.nightModeDisableWithCob = true
        var f = BoostFixture()
        f.clock = BoostFixture.at(hour: 2)
        f.glucose = Array(repeating: 120, count: 10)
        f.mealCOB = 10
        f.carbs = 0
        return (f, settings)
    }

    func testCarbsOnBoardWithoutCarbsGiveNoDoseAndARecord() throws {
        let (f, settings) = contradictoryMealAtNight()
        var thrown: Error?
        XCTAssertThrowsError(
            try BoostCycle.dose(f.inputs, settings: settings, state: .initial, context: context, advancesState: true)
        ) { thrown = $0 }
        let error = try XCTUnwrap(thrown)
        guard case let BoostCycleError.engine(text) = error else { return XCTFail("\(error)") }
        XCTAssertTrue(text.contains("invalidMeal"), text)
        XCTAssertThrowsError(try BoostCycle.run(f.inputs, settings: settings, state: .initial))

        // the record the runner keeps for a cycle with no decision
        let record = BoostDecisionRecord(date: f.clock, mode: .dosing, error: "\(error)", enacted: nil)
        let decoded = try JSONDecoder().decode(BoostDecisionRecord.self, from: JSONEncoder().encode(record))
        XCTAssertEqual(decoded, record)
        XCTAssertNil(decoded.enactedBy)
        XCTAssertFalse(decoded.dosed)
        XCTAssertTrue(decoded.error?.contains("invalidMeal") == true, decoded.error ?? "")

        // the same cycle with the carbs entered: a finite decision with the gate closed, and no SMB from the night
        var consistent = f
        consistent.carbs = 10
        let (suggestion, decision, state) = try BoostCycle.dose(
            consistent.inputs, settings: settings, state: .initial, context: context, advancesState: true
        )
        XCTAssertFalse(decision.boostActive)
        XCTAssertTrue(try XCTUnwrap(decision.insulinReq).isFinite)
        XCTAssertTrue(try XCTUnwrap(decision.v1.minGuardBG).isFinite)
        XCTAssertLessThan(decision.units ?? 0, 1)
        XCTAssertLessThan(NSDecimalNumber(decimal: suggestion.units ?? 0).doubleValue, 1)
        XCTAssertNoThrow(
            try JSONEncoder()
                .encode(BoostDecisionRecord(date: f.clock, mode: .dosing, decision: decision, enacted: nil))
        )
        XCTAssertNoThrow(try JSONEncoder().encode(state))
    }

    func testNoCarbsAndNoCOBStillDecides() throws {
        var f = BoostFixture()
        f.glucose = Array(repeating: 120, count: 10)
        f.carbs = 0
        f.mealCOB = 0
        let decision = try BoostCycle.run(f.inputs, settings: BoostSettings(), state: .initial).decision
        XCTAssertTrue(try XCTUnwrap(decision.insulinReq).isFinite)
        XCTAssertTrue(try XCTUnwrap(decision.v1.minGuardBG).isFinite)
        XCTAssertTrue(try XCTUnwrap(decision.v1.minPredBG).isFinite)
    }

    // MARK: The check after V1

    func testANonFiniteV1OutputThrows() {
        var finite = V1Result()
        finite.units = 0.5
        finite.rate = 1
        finite.insulinReq = 0.4
        finite.eventualBG = 150
        finite.minPredBG = 110
        finite.minGuardBG = 100
        XCTAssertNoThrow(try BoostCycle.requireFiniteOutput(finite))
        // nil: not set, as when V1 stops early
        XCTAssertNoThrow(try BoostCycle.requireFiniteOutput(V1Result()))

        let fields: [WritableKeyPath<V1Result, Double?>] = [
            \.units,
            \.rate,
            \.insulinReq,
            \.eventualBG,
            \.minPredBG,
            \.minGuardBG
        ]
        for field in fields {
            for value in [Double.nan, .infinity, -.infinity] {
                var rT = finite
                rT[keyPath: field] = value
                XCTAssertThrowsError(try BoostCycle.requireFiniteOutput(rT), "\(field) \(value)") { error in
                    guard case let BoostCycleError.nonFinite(text) = error else { return XCTFail("\(error)") }
                    XCTAssertTrue(text.hasPrefix("V1 "), text)
                }
            }
        }
        var two = finite
        two.insulinReq = .nan
        two.minPredBG = .nan
        XCTAssertThrowsError(try BoostCycle.requireFiniteOutput(two)) { error in
            XCTAssertEqual(error as? BoostCycleError, .nonFinite("V1 insulinReq nan, V1 minPredBG nan"))
        }
    }

    // MARK: The suggestion

    func testANonFiniteSMBOrRateIsAnErrorNotNoChange() throws {
        var f = BoostFixture()
        f.glucose = [200, 190, 180, 170, 160, 150, 140, 130, 120, 110]
        let decision = try BoostCycle.run(f.inputs, settings: BoostSettings(), state: .initial).decision
        XCTAssertNoThrow(try decision.suggestion(inputs: f.inputs, context: context))
        for value in [Double.nan, .infinity, -.infinity] {
            var units = decision
            units.units = value
            XCTAssertThrowsError(try units.suggestion(inputs: f.inputs, context: context), "units \(value)")
            var rate = decision
            rate.rate = value
            rate.duration = 30
            XCTAssertThrowsError(try rate.suggestion(inputs: f.inputs, context: context), "rate \(value)")
        }
    }

    func testTheDecimalConversionNeverTraps() throws {
        XCTAssertEqual(try BoostCycle.decimal(1.5, "rate"), Decimal(1.5))
        for value in [Double.nan, .infinity, -.infinity] {
            XCTAssertThrowsError(try BoostCycle.decimal(value, "rate")) { error in
                XCTAssertEqual(error as? BoostCycleError, .nonFinite("rate \(value)"))
            }
        }
    }

    // MARK: What is kept

    func testARecordLeavesOutNonFiniteNumbers() throws {
        let f = BoostFixture()
        var decision = try BoostCycle.run(f.inputs, settings: BoostSettings(), state: .initial).decision
        decision.units = .nan
        decision.rate = .infinity
        decision.v1Units = -.infinity
        decision.v6Score = .nan
        decision.v6FinalDose = .infinity
        decision.glucose = .nan
        decision.delta = .nan
        decision.eventualBG = .infinity
        decision.insulinReq = .nan
        decision.effectiveISF = .nan
        decision.profileISF = .infinity
        decision.sensitivityRatio = .nan
        decision.profilePercent = .nan
        decision.profileBasal = .nan
        decision.dosingBasal = .infinity
        decision.targetBG = .nan
        decision.mlHypoRisk = .nan
        decision.mlMealLikely = .infinity
        decision.v1.iob = .nan
        decision.v1.cob = .infinity
        let record = BoostDecisionRecord(date: f.clock, mode: .dosing, decision: decision, enacted: nil)
        XCTAssertNil(record.boost?.units)
        XCTAssertNil(record.boost?.rate)
        XCTAssertNil(record.v1Units)
        XCTAssertNil(record.v6Score)
        XCTAssertNil(record.v6Dose)
        XCTAssertNil(record.glucose)
        XCTAssertNil(record.delta)
        XCTAssertNil(record.eventualBG)
        XCTAssertNil(record.insulinReq)
        XCTAssertNil(record.isf)
        XCTAssertNil(record.profileISF)
        XCTAssertNil(record.sensitivityRatio)
        XCTAssertNil(record.profilePercent)
        XCTAssertNil(record.profileBasal)
        XCTAssertNil(record.dosingBasal)
        XCTAssertNil(record.target)
        XCTAssertNil(record.mlHypoRisk)
        XCTAssertNil(record.mlMealLikely)
        XCTAssertNil(record.iob)
        XCTAssertNil(record.cob)
        let decoded = try JSONDecoder().decode(BoostDecisionRecord.self, from: JSONEncoder().encode(record))
        XCTAssertEqual(decoded, record)
        XCTAssertNil(BoostDecisionRecord.Dose(units: .nan, rate: -.infinity, duration: 30).units)
        XCTAssertNil(BoostDecisionRecord.Dose(units: .nan, rate: -.infinity, duration: 30).rate)
    }

    func testTheStateLeavesOutNonFiniteNumbers() throws {
        func snapshot(_ ts: Double, eventualBG: Double) -> BoostMlFeatureBuilder.CycleSnapshot {
            .init(
                ts: ts,
                cgmMgdl: 120,
                iobIob: 1,
                iobActivity: 0.01,
                sugEventualBG: eventualBG,
                recentSmbUnits60m: 0,
                sugMinDelta: 0
            )
        }
        var state = BoostCycleState.initial
        state.lastOverrideKey = "key"
        state.mlRing = .init(snapshots: [snapshot(1, eventualBG: 130), snapshot(300_001, eventualBG: .nan)])
        state.lastHypoVector = [1, 2, 3]
        let finite = try JSONDecoder().decode(BoostCycleState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(finite.lastHypoVector, [1, 2, 3])
        XCTAssertEqual(finite.mlRing.snapshots, [snapshot(1, eventualBG: 130)])
        XCTAssertEqual(finite.lastOverrideKey, "key")

        state.lastHypoVector = [1, .nan, 3]
        let decoded = try JSONDecoder().decode(BoostCycleState.self, from: JSONEncoder().encode(state))
        XCTAssertNil(decoded.lastHypoVector)

        // a finite state round-trips whole
        state.mlRing = .init(snapshots: [snapshot(1, eventualBG: 130)])
        state.lastHypoVector = [1, 2, 3]
        XCTAssertEqual(try JSONDecoder().decode(BoostCycleState.self, from: JSONEncoder().encode(state)), state)
    }

    // MARK: Text

    func testThePreMealTextNeverTraps() {
        XCTAssertEqual(BoostPreMeal.whole(72.9), "72")
        XCTAssertEqual(BoostPreMeal.whole(.nan), "nan")
        XCTAssertEqual(BoostPreMeal.whole(.infinity), "inf")
        XCTAssertEqual(BoostPreMeal.whole(-.infinity), "-inf")
        XCTAssertEqual(BoostPreMeal.whole(1E20), BoostCycle.fmt(1E20))
    }
}
