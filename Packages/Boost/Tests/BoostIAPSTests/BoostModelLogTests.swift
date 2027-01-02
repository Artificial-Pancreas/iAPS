import BoostCore
@testable import BoostIAPS
import XCTest

final class BoostModelLogTests: XCTestCase {
    private let utc = BoostFixture.utc

    private func cycle(_ inputs: BoostCycleInputs) throws -> (BoostDecision, BoostCycleState) {
        try BoostCycle.run(inputs, settings: BoostSettings(), state: .initial)
    }

    private var identities: (hypo: BoostModelIdentity?, meal: BoostModelIdentity?) { BoostModelIdentity.bundled }

    func testTheVectorsAreTheOnesScored() throws {
        let (decision, state) = try cycle(BoostFixture().inputs)
        let hypoModel = try XCTUnwrap(BoostModelCache.shared.model(.hypoRisk))
        let mealModel = try XCTUnwrap(BoostModelCache.shared.model(.mealLikelihood))
        let hypo = decision.model.hypo
        let vector = try XCTUnwrap(hypo.vector)
        XCTAssertNil(hypo.unavailable)
        XCTAssertEqual(vector.count, hypoModel.featureNames.count)
        // the same vector the state keeps for V6's projection, scoring to the same score as V1 used
        XCTAssertEqual(vector, state.lastHypoVector)
        XCTAssertEqual(hypoModel.predict(vector), hypo.score)
        XCTAssertEqual(decision.mlHypoRisk, (try XCTUnwrap(hypo.score) * 1000).rounded() / 1000)
        // in the model's order
        let names = hypoModel.featureNames
        XCTAssertEqual(vector[try XCTUnwrap(names.firstIndex(of: "cgm_mgdl"))], decision.glucose)
        XCTAssertEqual(vector[try XCTUnwrap(names.firstIndex(of: "hour"))], 12)
        let meal = decision.model.meal
        let mealVector = try XCTUnwrap(meal.vector)
        XCTAssertEqual(mealVector.count, 8)
        XCTAssertEqual(mealModel.predict(mealVector), meal.score)
        XCTAssertEqual(decision.mlMealLikely, (try XCTUnwrap(meal.score) * 1000).rounded() / 1000)
        XCTAssertEqual(Array(vector.prefix(8)), mealVector)
        XCTAssertEqual(decision.model.v1RiskScale, decision.v1.mlRiskScale)
    }

    func testNotScoredIsSaidSo() throws {
        var inputs = BoostFixture().inputs
        // the newest reading 16 minutes old: V1 stops before the models
        inputs.clock = inputs.clock.addingTimeInterval(15 * 60)
        let (decision, _) = try cycle(inputs)
        XCTAssertNil(decision.model.hypo.vector)
        XCTAssertNil(decision.model.hypo.score)
        XCTAssertEqual(decision.model.hypo.unavailable, "not scored (V1 stopped before the models)")
        XCTAssertEqual(decision.model.meal.unavailable, "not scored (V1 stopped before the models)")
        let record = BoostDecisionRecord(date: inputs.clock, mode: .dosing, decision: decision, enacted: nil)
        let text = logText([.init(record: record, model: decision.model, timeZone: utc)])
        let row = try XCTUnwrap(BoostModelLog.rows(text).first)
        XCTAssertEqual(row["hypo_score"], "")
        XCTAssertEqual(row["hypo_status"], "not scored (V1 stopped before the models)")
        XCTAssertEqual(row["h_cgm_mgdl"], "")
        XCTAssertEqual(BoostModelReadout.none.hypo.unavailable, "no decision")
    }

    func testAVectorThatDoesNotFitTheHeaderIsLeftEmpty() throws {
        let (decision, _) = try cycle(BoostFixture().inputs)
        var model = decision.model
        model.hypo.vector = [1, 2, 3]
        let record = BoostDecisionRecord(date: BoostFixture.noon, mode: .dosing, decision: decision, enacted: nil)
        let line = BoostModelLog.line(.init(record: record, model: model, timeZone: utc), hypoCount: 53, mealCount: 8)
        XCTAssertTrue(line.contains("vector of 3 values does not fit the header's 53"))
    }

    private func logText(_ entries: [BoostModelLog.Entry]) -> String {
        let (hypo, meal) = identities
        return BoostModelLog.header(hypo: hypo, meal: meal) + entries.map {
            BoostModelLog.line($0, hypoCount: hypo?.featureNames.count ?? 0, mealCount: meal?.featureNames.count ?? 0) + "\n"
        }.joined()
    }

    func testHeaderAndRowRoundTrip() throws {
        var f = BoostFixture()
        f.glucose = [250, 240, 230, 220, 210, 200, 190, 180, 170, 160]
        let (decision, _) = try cycle(f.inputs)
        let enacted = BoostDecisionRecord.Dose(units: 0.3, rate: 1.5, duration: 30)
        let record = BoostDecisionRecord(date: f.clock, mode: .logOnly, decision: decision, enacted: enacted)
        let text = logText([.init(record: record, model: decision.model, timeZone: TimeZone(secondsFromGMT: 3600)!)])
        XCTAssertTrue(text.hasPrefix("# iAPS Boost model log\n# hypo model: hypo_risk_model, 100 trees, 53 features"))
        let rows = BoostModelLog.rows(text)
        XCTAssertEqual(rows.count, 1)
        let row = rows[0]
        XCTAssertEqual(row["time"], String(record.time))
        XCTAssertEqual(row["utc_offset_min"], "60")
        XCTAssertEqual(row["mode"], "l")
        XCTAssertEqual(row["smb"], "0.3")
        XCTAssertEqual(row["rate"], "1.5")
        XCTAssertEqual(row["duration"], "30")
        XCTAssertEqual(row["boost_smb"], BoostModelLog.num(decision.units, 3))
        XCTAssertEqual(row["glucose"], "250")
        XCTAssertEqual(row["tier"], decision.tier)
        XCTAssertEqual(row["hypo_status"], "")
        let names = try XCTUnwrap(identities.hypo).featureNames
        let vector = try XCTUnwrap(decision.model.hypo.vector)
        for (name, value) in zip(names, vector) {
            let logged = try XCTUnwrap(Double(try XCTUnwrap(row["h_" + name])), name)
            XCTAssertEqual(logged, value, accuracy: 0.00005, name)
        }
        XCTAssertEqual(
            try XCTUnwrap(Double(try XCTUnwrap(row["hypo_score"]))),
            try XCTUnwrap(decision.model.hypo.score),
            accuracy: 5E-7
        )
        XCTAssertEqual(row["m_hour"], "12")
        XCTAssertEqual(BoostModelLog.lastHeader(text), BoostModelLog.header(hypo: identities.hypo, meal: identities.meal))
        XCTAssertEqual(BoostModelLog.rowCount(Data(text.utf8)), 1)
    }

    func testARepeatedHeaderAndATruncatedLastLine() throws {
        let (decision, _) = try cycle(BoostFixture().inputs)
        let record = BoostDecisionRecord(date: BoostFixture.noon, mode: .dosing, decision: decision, enacted: nil)
        let entry = BoostModelLog.Entry(record: record, model: decision.model, timeZone: utc)
        let full = logText([entry, entry])
        let truncated = String(full.dropLast(40))
        XCTAssertEqual(BoostModelLog.rows(truncated).count, 1)
        XCTAssertEqual(BoostModelLog.rowCount(Data(truncated.utf8)), 1)
        // a header block again after a model change; the appender ends a torn line first
        let again = truncated + "\n" + logText([entry])
        XCTAssertEqual(BoostModelLog.rows(again).count, 2)
        XCTAssertEqual(BoostModelLog.rowCount(Data(again.utf8)), 2)
        XCTAssertEqual(BoostModelLog.rows("garbage\n1,2,3\n").count, 0)
    }

    func testNumbers() {
        XCTAssertEqual(BoostModelLog.num(0.01234567, 4), "0.0123")
        XCTAssertEqual(BoostModelLog.num(150, 4), "150")
        XCTAssertEqual(BoostModelLog.num(-0.00001, 4), "0")
        XCTAssertEqual(BoostModelLog.num(.nan, 4), "nan")
        XCTAssertEqual(BoostModelLog.num(-.infinity, 4), "-inf")
        XCTAssertEqual(BoostModelLog.num(nil, 4), "")
    }

    func testDayFilesAndPruning() {
        let tokyo = TimeZone(identifier: "Asia/Tokyo")!
        // 2026-06-15 12:00 UTC is 21:00 in Tokyo; 16:00 UTC is the next day there
        XCTAssertEqual(BoostModelLog.fileName(for: BoostFixture.noon, timeZone: utc), "2026-06-15.csv")
        XCTAssertEqual(
            BoostModelLog.fileName(for: BoostFixture.noon.addingTimeInterval(4 * 3600), timeZone: tokyo),
            "2026-06-16.csv"
        )
        let names = ["2026-02-14.csv", "2026-02-15.csv", "2026-02-16.csv", "2026-06-15.csv", "notes.txt", "2025-12-31.csv"]
        // 120 days before 2026-06-15 is 2026-02-15
        XCTAssertEqual(BoostModelLog.expired(names, now: BoostFixture.noon, timeZone: utc), ["2026-02-14.csv", "2025-12-31.csv"])
        XCTAssertFalse(BoostModelLog.isDayFile("notes.txt"))
    }

    /// Consecutive cycles with IOB and activity at oref0's own precision and a filled lookback ring, logged
    /// with Boost's own dose too: the measured size, against 15 MB for 120 days at 288 cycles a day.
    func testSizePerEntryIsWithinTheBudget() throws {
        let (hypo, meal) = identities
        var state = BoostCycleState.initial
        var sizes: [Int] = []
        for i in 0 ..< 12 {
            var f = BoostFixture()
            f.clock = BoostFixture.noon.addingTimeInterval(Double(i) * 300)
            f.glucose = (0 ..< 10).map { 163 + 4 * i - 3 * $0 + ($0 % 3) }
            f.iob = Decimal(string: String(format: "%.3f", 1.234 + 0.137 * Double(i)))!
            f.activity = Decimal(string: String(format: "%.4f", 0.0123 + 0.0011 * Double(i)))!
            f.mealCOB = 37
            let run = try BoostCycle.run(f.inputs, settings: BoostSettings(), state: state)
            state = run.state
            let record = BoostDecisionRecord(
                date: f.clock, mode: .logOnly, decision: run.decision, enacted: .init(units: 0.35, rate: 1.235, duration: 30)
            )
            let entry = BoostModelLog.Entry(record: record, model: run.decision.model, timeZone: utc)
            XCTAssertNotNil(run.decision.model.hypo.vector)
            let line = BoostModelLog.line(entry, hypoCount: 53, mealCount: 8)
            sizes.append(line.utf8.count + 1)
            if i == 11 { print("model log line: \(line)") }
        }
        let bytesPerEntry = try XCTUnwrap(sizes.max())
        let headerBytes = BoostModelLog.header(hypo: hypo, meal: meal).utf8.count
        let total = bytesPerEntry * 288 * BoostModelLog.keepDays + headerBytes * (BoostModelLog.keepDays + 1)
        print("model log: \(sizes) bytes per entry, header \(headerBytes) bytes, 120 days \(total) bytes")
        XCTAssertLessThan(total, 15_000_000)
    }

    func testTheFingerprintIsStable() throws {
        let hypo = try XCTUnwrap(identities.hypo)
        XCTAssertEqual(hypo.trees, 100)
        XCTAssertEqual(hypo.featureNames.count, 53)
        XCTAssertEqual(hypo.fingerprint, BoostModelIdentity.fingerprint(try BoostBundledModel.hypoRisk.load()))
        XCTAssertNotEqual(hypo.fingerprint, try XCTUnwrap(identities.meal).fingerprint)
    }

    func testOldSettingsKeepTheModelLog() throws {
        let old = try JSONDecoder().decode(BoostSettings.self, from: Data(#"{"enabled":true,"logOnly":false}"#.utf8))
        XCTAssertTrue(old.keepModelLog)
        var s = BoostSettings()
        s.keepModelLog = false
        XCTAssertFalse(s.resetToDefaults().keepModelLog)
        let back = try JSONDecoder().decode(BoostSettings.self, from: JSONEncoder().encode(s))
        XCTAssertFalse(back.keepModelLog)
    }
}
