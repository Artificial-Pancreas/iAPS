import BoostCore
@testable import BoostIAPS
import Foundation
import XCTest

/// Parity of the ML path with the real AAPS model classes: BoostRiskModel, BoostMealModel,
/// BoostMlFeatureBuilder and DetermineBasalBoost's ring buffer, all reading the same model JSON (the
/// bundled BoostCore resources are byte-identical to the AAPS assets).
///
/// BOOST_ML_PARITY_DIR names a directory holding ml_items.jsonl and kotlin_out.jsonl, written by the
/// local oracle in `artificial-pancreas/boost-oracle` (run.sh); without them the test skips. Items:
///  - tree: one feature vector, scored by one model (raw probability, to 1e-9);
///  - ring: a snapshot sequence through the ring buffer: the ring after every push, the built hypo
///    vector (exactly) and its score;
///  - v1seq: V1 cases in sequence with the real models, one ring threaded through the sequence as
///    BoostCycle threads it, compared field by field as BoostV1ParityTests does, plus the ring after each
///    cycle and the projected-IOB re-score BoostCycle hands V6 (BoostMLScoring.riskAtProjectedIob on the
///    last hypo vector, against BoostRiskModel.predictAtProjectedIob).
///
/// One deliberate difference is built into the oracle as the `ml-ring-interval-anchor` patch: when a
/// push lands within 4.5 minutes of the last snapshot, AAPS replaces that snapshot whole, timestamp
/// included, so on a feed faster than five minutes the slot's time creeps forward; the port keeps the
/// slot's opening timestamp. `BOOST_ML_PARITY_KOTLIN` names another Kotlin output in the directory, such
/// as the one from the oracle built without that patch.
final class BoostMLParityTests: XCTestCase {
    private typealias Obj = [String: Any]

    private func fixtureDir() -> URL? {
        guard let env = ProcessInfo.processInfo.environment["BOOST_ML_PARITY_DIR"] else { return nil }
        let dir = URL(fileURLWithPath: env)
        return FileManager.default.fileExists(atPath: dir.appendingPathComponent("ml_items.jsonl").path) ? dir : nil
    }

    private func lines(_ url: URL) throws -> [Obj] {
        try String(contentsOf: url, encoding: .utf8)
            .split(separator: "\n")
            .map { try JSONSerialization.jsonObject(with: Data($0.utf8)) as! Obj }
    }

    /// A JSON number as the Double its text denotes. JSONSerialization returns long literals (17
    /// significant digits, as Kotlin and Python print them) as NSDecimalNumber, whose doubleValue can be
    /// a few ULPs off; those are read through their decimal text, which Double(String) rounds correctly.
    private func num(_ v: Any?) -> Double? {
        if let d = v as? NSDecimalNumber { return Double(d.description) }
        return (v as? NSNumber)?.doubleValue
    }

    private func dbl(_ o: Obj, _ k: String) -> Double { num(o[k])! }
    private func dblN(_ o: Obj, _ k: String) -> Double? {
        if let n = num(o[k]) { return n }
        switch o[k] as? String {
        case "NaN": return .nan
        case "Infinity": return .infinity
        case "-Infinity": return -.infinity
        default: return nil
        }
    }

    private func bool(_ o: Obj, _ k: String) -> Bool { (o[k] as! NSNumber).boolValue }
    private func boolN(_ o: Obj, _ k: String) -> Bool? { (o[k] as? NSNumber)?.boolValue }
    private func int(_ o: Obj, _ k: String) -> Int { (o[k] as! NSNumber).intValue }
    private func doubles(_ v: Any?) -> [Double?]? { (v as? [Any])?.map { num($0) } }

    private func same(_ a: Double?, _ b: Double?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (x?, y?): return x == y || (x.isNaN && y.isNaN) || abs(x - y) <= 1E-9
        default: return false
        }
    }

    private func snapshot(_ o: Obj) -> BoostMlFeatureBuilder.CycleSnapshot {
        BoostMlFeatureBuilder.CycleSnapshot(
            ts: dbl(o, "ts"), cgmMgdl: dbl(o, "cgm_mgdl"), iobIob: dbl(o, "iob_iob"), iobActivity: dbl(o, "iob_activity"),
            sugEventualBG: dbl(o, "sug_eventualBG"), recentSmbUnits60m: dbl(o, "recent_smb_units_60m"),
            sugMinDelta: dbl(o, "sug_minDelta")
        )
    }

    /// Ring contents must agree exactly: they are copies of the inputs, no arithmetic.
    private func sameRing(_ ring: BoostMlFeatureBuilder.RingBuffer, _ kotlin: Any?) -> Bool {
        guard let k = kotlin as? [Obj] else { return false }
        return ring.snapshots == k.map(snapshot)
    }

    // MARK: - V1 inputs, as BoostV1ParityTests reads them

    private func v1Inputs(_ c: Obj, ml: V1MlModels, calendar: Calendar) -> V1Inputs {
        let gs = c["glucoseStatus"] as! Obj
        let ct = c["currentTemp"] as! Obj
        let p = c["profile"] as! Obj
        let meal = c["meal"] as! Obj
        let ticks = (c["iobArray"] as! [Obj]).map {
            V1IobTick(
                iob: dbl($0, "iob"), activity: dbl($0, "activity"), basaliob: dbl($0, "basaliob"),
                netbasalinsulin: dbl($0, "netbasalinsulin"), lastBolusTime: dbl($0, "lastBolusTime"),
                zeroTempActivity: dbl($0, "zeroTempActivity")
            )
        }
        let profile = V1Profile(
            maxIob: dbl(p, "maxIob"), maxDailyBasal: dbl(p, "maxDailyBasal"), maxBasal: dbl(p, "maxBasal"),
            minBg: dbl(p, "minBg"), maxBg: dbl(p, "maxBg"), carbRatio: dbl(p, "carbRatio"), sens: dbl(p, "sens"),
            maxDailySafetyMultiplier: dbl(p, "maxDailySafetyMultiplier"),
            currentBasalSafetyMultiplier: dbl(p, "currentBasalSafetyMultiplier"),
            sensitivityRaisesTarget: bool(p, "sensitivityRaisesTarget"),
            resistanceLowersTarget: bool(p, "resistanceLowersTarget"),
            advTargetAdjustments: bool(p, "advTargetAdjustments"), halfBasalExerciseTarget: int(p, "halfBasalExerciseTarget"),
            skipNeutralTemps: bool(p, "skipNeutralTemps"), remainingCarbsCap: int(p, "remainingCarbsCap"),
            enableUAM: bool(p, "enableUAM"), smbInterval: int(p, "smbInterval"), enableSMBWithCOB: bool(p, "enableSMBWithCOB"),
            enableSMBWithTemptarget: bool(p, "enableSMBWithTemptarget"),
            allowSMBWithHighTemptarget: bool(p, "allowSMBWithHighTemptarget"),
            enableSMBAlways: bool(p, "enableSMBAlways"), enableSMBAfterCarbs: bool(p, "enableSMBAfterCarbs"),
            maxSMBBasalMinutes: int(p, "maxSMBBasalMinutes"), maxUAMSMBBasalMinutes: int(p, "maxUAMSMBBasalMinutes"),
            bolusIncrement: dbl(p, "bolusIncrement"), carbsReqThreshold: int(p, "carbsReqThreshold"),
            currentBasal: dbl(p, "currentBasal"), temptargetSet: bool(p, "temptargetSet"), autosensMax: dbl(p, "autosensMax"),
            lgsThreshold: (p["lgsThreshold"] as? NSNumber)?.intValue,
            variableSens: dbl(p, "variableSens"), insulinDivisor: int(p, "insulinDivisor"), tdd: dbl(p, "tdd"),
            dynISFBgCap: dbl(p, "dynISFBgCap"), dynISFBgCapped: dbl(p, "dynISFBgCapped"),
            sensNormalTarget: dbl(p, "sensNormalTarget"),
            normalTarget: dbl(p, "normalTarget"), dynISFvelocity: dbl(p, "dynISFvelocity"), insulinPeak: int(p, "insulinPeak"),
            boostActive: bool(p, "boostActive"), profileSwitch: int(p, "profileSwitch"), boostBolus: dbl(p, "boostBolus"),
            boostMaxIOB: dbl(p, "boostMaxIOB"), boostInsulinReq: dbl(p, "boostInsulinReq"), boostScale: dbl(p, "boostScale"),
            boostPercentScale: dbl(p, "boostPercentScale"), enableBoostPercentScale: bool(p, "enableBoostPercentScale"),
            enableCircadianISF: bool(p, "enableCircadianISF"), recentLowBG: dbl(p, "recentLowBG"),
            dynIsfMode: bool(p, "dynIsfMode")
        )
        return V1Inputs(
            glucoseStatus: V1GlucoseStatus(
                glucose: dbl(gs, "glucose"), noise: dbl(gs, "noise"), delta: dbl(gs, "delta"),
                shortAvgDelta: dbl(gs, "shortAvgDelta"), longAvgDelta: dbl(gs, "longAvgDelta"), date: dbl(gs, "date")
            ),
            currentTemp: V1CurrentTemp(duration: int(ct, "duration"), rate: dbl(ct, "rate")),
            iobArray: ticks,
            profile: profile,
            autosensRatio: dbl(c, "autosensRatio"),
            meal: V1MealData(
                carbs: dbl(meal, "carbs"), mealCOB: dbl(meal, "mealCOB"), lastCarbTime: dbl(meal, "lastCarbTime"),
                slopeFromMaxDeviation: dbl(meal, "slopeFromMaxDeviation"),
                slopeFromMinDeviation: dbl(meal, "slopeFromMinDeviation")
            ),
            microBolusAllowed: bool(c, "microBolusAllowed"),
            currentTime: dbl(c, "currentTime"),
            flatBGsDetected: bool(c, "flatBGsDetected"),
            ml: ml,
            recentSmbVolume60Min: dbl(c, "recentSmbVolume60Min"),
            cumulativeSmbCap60Min: dbl(c, "cumulativeSmbCap60Min"),
            recentLowBG45Min: dbl(c, "recentLowBG45Min"),
            timeSinceLastSmbMin: dbl(c, "timeSinceLastSmbMin"),
            postRescueTightRampCap: dblN(c, "postRescueTightRampCap"),
            calendar: calendar
        )
    }

    /// The V1 fields BoostV1ParityTests compares; the names of those that differ.
    private func v1Diff(_ s: V1Result, _ k: Obj) -> [String] {
        var out: [String] = []
        let numeric: [(String, Double?)] = [
            ("units", s.units), ("rate", s.rate), ("duration", s.duration.map(Double.init)),
            ("insulinReq", s.insulinReq), ("eventualBG", s.eventualBG), ("targetBG", s.targetBG),
            ("sensitivityRatio", s.sensitivityRatio), ("bg", s.bg), ("cob", s.cob), ("iob", s.iob),
            ("variableSens", s.variableSens), ("dynamicISF", s.dynamicISF), ("minGuardBG", s.minGuardBG),
            ("carbsReq", s.carbsReq.map(Double.init)), ("carbsReqWithin", s.carbsReqWithin.map(Double.init)),
            ("insulinReqPctEffective", s.insulinReqPctEffective), ("mlHypoRisk", s.mlHypoRisk),
            ("mlMealLikely", s.mlMealLikely), ("mlRiskScale", s.mlRiskScale),
            ("deltaAcceleration", s.deltaAcceleration), ("deliverAt", s.deliverAt)
        ]
        for (name, value) in numeric where !same(value, dblN(k, name)) { out.append(name) }
        let series: [(String, [Int]?)] = [
            ("predIOB", s.predIOB), ("predZT", s.predZT), ("predCOB", s.predCOB), ("predUAM", s.predUAM)
        ]
        for (name, value) in series where value != (k[name] as? [NSNumber])?.map(\.intValue) { out.append(name) }
        if s.boostTier != (k["boostTier"] as? String) { out.append("boostTier") }
        if s.fastCarbProtection != boolN(k, "fastCarbProtection") { out.append("fastCarbProtection") }
        if s.mlMealG3Released != boolN(k, "mlMealG3Released") { out.append("mlMealG3Released") }
        if s.reason.contains(BoostV1Engine.lowSuspendTag) != boolN(k, "lowSuspend") { out.append("lowSuspend") }
        if s.mlG3ReleaseSource != (k["mlG3ReleaseSource"] as? String) { out.append("mlG3ReleaseSource") }
        return out
    }

    /// For a tree-walk mismatch: the splits on this vector's path whose value is within 1e-12 of the
    /// threshold, as feature, threshold and value with their IEEE bit patterns, to show which side read
    /// which number differently.
    private func nearSplits(_ model: BoostTreeModel, _ v: [Double]) -> String {
        var out: [String] = []
        func walk(_ n: BoostTreeModel.Node) {
            guard case let .split(f, t, l, r) = n else { return }
            if abs(v[f] - t) <= 1E-12 {
                out
                    .append(
                        "f\(f) t=\(t) (0x\(String(t.bitPattern, radix: 16))) v=\(v[f]) (0x\(String(v[f].bitPattern, radix: 16)))"
                    )
            }
            walk(v[f] <= t ? l : r)
        }
        model.trees.forEach(walk)
        return out.joined(separator: "; ")
    }

    // MARK: -

    func testMlPathMatchesKotlin() throws {
        guard let dir = fixtureDir() else { throw XCTSkip("no ML parity fixtures (set BOOST_ML_PARITY_DIR)") }
        let items = try lines(dir.appendingPathComponent("ml_items.jsonl"))
        let kotlinFile = ProcessInfo.processInfo.environment["BOOST_ML_PARITY_KOTLIN"] ?? "kotlin_out.jsonl"
        let kotlin = try lines(dir.appendingPathComponent(kotlinFile))
        var byKey: [String: Obj] = [:]
        for k in kotlin { byKey["\(int(k, "id"))/\((k["cycle"] as? NSNumber)?.intValue ?? -1)"] = k }

        let hypo = try XCTUnwrap(BoostModelCache.shared.model(.hypoRisk))
        let meal = try XCTUnwrap(BoostModelCache.shared.model(.mealLikelihood))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!

        var counts: [String: Int] = [:]
        var mismatches: [String: Int] = [:]
        var firstDivergence: [String] = []
        func miss(_ kind: String, _ id: Int, _ cycle: Int, _ fields: [String]) {
            guard !fields.isEmpty else { return }
            for f in fields { mismatches["\(kind).\(f)", default: 0] += 1 }
            if firstDivergence
                .count < 30 { firstDivergence.append("\(kind) \(id) cycle \(cycle): \(fields.joined(separator: ", "))") }
        }

        for item in items {
            let id = int(item, "id")
            switch item["kind"] as! String {
            case "tree":
                counts["tree", default: 0] += 1
                let k = try XCTUnwrap(byKey["\(id)/-1"])
                let vector = (item["vector"] as! [Any]).map { num($0)! }
                let model = (item["model"] as! String) == "hypo" ? hypo : meal
                if !same(model.predict(vector), dblN(k, "p")) {
                    miss("tree", id, -1, ["p"])
                    if firstDivergence
                        .count <= 30 { firstDivergence.append("  near-threshold splits: " + nearSplits(model, vector)) }
                }

            case "ring":
                var ring = BoostMlFeatureBuilder.RingBuffer()
                var diverged = false
                for (i, step) in (item["steps"] as! [Obj]).enumerated() {
                    counts["ring step", default: 0] += 1
                    let k = try XCTUnwrap(byKey["\(id)/\(i)"])
                    let current = snapshot(step["snapshot"] as! Obj)
                    let statics = (step["statics"] as! Obj).mapValues { num($0)! }
                    ring.push(current)
                    let vector = BoostMlFeatureBuilder.build(
                        featureNames: hypo.featureNames, current: current, ring: ring, staticValues: statics
                    )
                    var fields: [String] = []
                    if !sameRing(ring, k["ring"]) { fields.append("ring") }
                    if vector != (k["vector"] as! [Any]).map({ num($0)! }) { fields.append("vector") }
                    if !same(hypo.predict(vector), dblN(k, "p")) { fields.append("p") }
                    if !diverged { miss("ring", id, i, fields) }
                    diverged = diverged || !fields.isEmpty
                }

            case "v1seq":
                var ring = BoostMlFeatureBuilder.RingBuffer()
                var lastVector: [Double]?
                var diverged = false
                for (i, c) in (item["cycles"] as! [Obj]).enumerated() {
                    counts["v1seq cycle", default: 0] += 1
                    let k = try XCTUnwrap(byKey["\(id)/\(i)"])
                    let now = Date(timeIntervalSince1970: dbl(c, "currentTime") / 1000)
                    let scoring = BoostMLScoring(
                        hypoModel: hypo, mealModel: meal, hour: calendar.component(.hour, from: now), ring: ring
                    )
                    var fields: [String] = []
                    do {
                        let rT = try BoostV1Engine.determineBasal(v1Inputs(c, ml: scoring.models, calendar: calendar))
                        if let r = scoring.ring { ring = r }
                        if let v = scoring.hypoVector { lastVector = v }
                        if rT.mlHypoRisk != nil { counts["v1seq cycle scored", default: 0] += 1 }
                        if k["error"] != nil { fields.append("error (Kotlin threw)") } else {
                            fields += v1Diff(rT, k)
                            if !sameRing(ring, k["ring"]) { fields.append("ring") }
                            let projected = (c["projectedIob"] as! [Any]).map {
                                BoostMLScoring.riskAtProjectedIob(num($0)!, vector: lastVector, model: hypo)
                            }
                            let kp = doubles(k["projectedRisk"]) ?? []
                            if projected.count != kp.count || zip(projected, kp).contains(where: { !same($0, $1) }) {
                                fields.append("projectedRisk")
                            }
                        }
                    } catch {
                        if k["error"] == nil { fields.append("error (Swift threw)") }
                    }
                    if !diverged { miss("v1seq", id, i, fields) }
                    diverged = diverged || !fields.isEmpty
                }

            default:
                XCTFail("unknown kind")
            }
        }
        print("ML parity: \(counts.sorted { $0.key < $1.key })")
        print(
            "ML parity mismatches by field (first divergence per sequence, every tree item): \(mismatches.sorted { $0.key < $1.key })"
        )
        firstDivergence.forEach { print("ML parity first divergence: " + $0) }
        XCTAssertTrue(mismatches.isEmpty, "ML parity mismatches: \(mismatches)")
    }
}
