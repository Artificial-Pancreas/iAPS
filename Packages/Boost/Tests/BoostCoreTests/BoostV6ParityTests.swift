@testable import BoostCore
import Foundation
import XCTest

/// Parity of BoostV5Engine.decide with the real AAPS DetermineBasalBoostV5.decide over multi-cycle
/// sequences.
///
/// BOOST_V6_PARITY_DIR names a directory holding sequences.jsonl (one sequence per line: an id and
/// its cycles' V5Inputs, keyed by the field names the two ports share) and kotlin_out.jsonl (one line
/// per cycle: the decision and the new persisted state). The local oracle in
/// `artificial-pancreas/boost-oracle` (run.sh) writes both against AAPS Boost 6.4.1. Without them the
/// test skips.
///
/// Each side starts a sequence from the default persisted state and threads its own state from cycle
/// to cycle, so a divergence carries forward and the first diverging cycle is the one to read. Every
/// decision field the two ports share is compared, numbers to 1e-9, and so is the whole persisted
/// state except the adapter-managed `lastRunMs`. The primer sizing text is compared only as empty or
/// not (whether the primer gate opened).
final class BoostV6ParityTests: XCTestCase {
    private typealias Obj = [String: Any]

    private func fixtureDir() -> URL? {
        guard let env = ProcessInfo.processInfo.environment["BOOST_V6_PARITY_DIR"] else { return nil }
        let dir = URL(fileURLWithPath: env)
        return FileManager.default.fileExists(atPath: dir.appendingPathComponent("sequences.jsonl").path) ? dir : nil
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
    private func dblN(_ o: Obj, _ k: String) -> Double? { num(o[k]) }
    private func bool(_ o: Obj, _ k: String) -> Bool { (o[k] as! NSNumber).boolValue }
    private func int(_ o: Obj, _ k: String) -> Int { (o[k] as! NSNumber).intValue }

    private func inputs(_ c: Obj) -> V5Inputs {
        let mlHypo = dblN(c, "mlHypoRisk")
        let iob = dbl(c, "iob")
        // The stand-in for the ML re-run at projected IOB, identical to v6Inputs in the oracle.
        let risk: ((Double) -> Double)? = dblN(c, "riskSlope").map { s in
            { proj in Swift.min(1.0, Swift.max(0.0, (mlHypo ?? 0.0) + s * (proj - iob))) }
        }
        return V5Inputs(
            delta: dbl(c, "delta"), shortAvgDelta: dbl(c, "shortAvgDelta"), deltaAccl: dbl(c, "deltaAccl"),
            bg: dbl(c, "bg"), eventualBg: dbl(c, "eventualBg"), targetBg: dbl(c, "targetBg"),
            maxDelta: dbl(c, "maxDelta"), minGuardBg: dbl(c, "minGuardBg"), minGuardThreshold: dbl(c, "minGuardThreshold"),
            deltaHistory: (c["deltaHistory"] as! [Any]).map { num($0)! },
            iob: iob, maxIob: dbl(c, "maxIob"), baseInsulinReq: dbl(c, "baseInsulinReq"), roundSmbTo: dbl(c, "roundSmbTo"),
            enableSmbPreChecks: bool(c, "enableSmbPreChecks"),
            mlHypoRisk: mlHypo, mlMealLikely: dblN(c, "mlMealLikely"), riskAtProjectedIob: risk,
            recentLowBg: dbl(c, "recentLowBg"), cumulativeRise30min: dbl(c, "cumulativeRise30min"), hour: int(c, "hour"),
            exerciseActive: bool(c, "exerciseActive"), inPostExerciseWindow: bool(c, "inPostExerciseWindow"),
            asleep: bool(c, "asleep"), fastCarbConfirmEnabled: bool(c, "fastCarbConfirmEnabled"),
            aggressiveEarlyConfirmEnabled: bool(c, "aggressiveEarlyConfirmEnabled"),
            sensorQualityOk: bool(c, "sensorQualityOk"), postRescueWindow: bool(c, "postRescueWindow"),
            v1WouldDoseU: dblN(c, "v1WouldDoseU"), composedFloorActive: bool(c, "composedFloorActive"),
            velocityBudgetActive: bool(c, "velocityBudgetActive"),
            primerCapU: dbl(c, "primerCapU"), primerUseTempBasal: bool(c, "primerUseTempBasal"), nowMs: dbl(c, "nowMs"),
            profileSwitched: bool(c, "profileSwitched"), pumpDisconnected: bool(c, "pumpDisconnected"),
            loopSuspended: bool(c, "loopSuspended"), timeJumpMinutes: dbl(c, "timeJumpMinutes"),
            aggressionUserKnob: dbl(c, "aggressionUserKnob"), hypoCautionUserKnob: dbl(c, "hypoCautionUserKnob"),
            sensitivityUserKnob: dbl(c, "sensitivityUserKnob"), confirmedCapU: dbl(c, "confirmedCapU"),
            committedCapU: dbl(c, "committedCapU"), mealAnnounced: bool(c, "mealAnnounced")
        )
    }

    private func opt(_ v: Any?) -> Any { v ?? NSNull() }

    /// The Swift decision in the oracle's output layout, so the two can be walked together.
    private func layout(_ d: V5Decision) -> Obj {
        let s = d.scoreComponents, b = d.aggressionBudget, r = d.phase3.reductions
        let p = d.newPersistedState, h = p.mealHypothesis
        return [
            "finalDose": d.finalDose, "score": d.score,
            "scoreComponents": [
                "deltaTerm": s.deltaTerm, "deltaAcclTerm": s.deltaAcclTerm, "mlMealLikelyTerm": s.mlMealLikelyTerm,
                "notRecentlyLowTerm": s.notRecentlyLowTerm, "mealTimeOfDayTerm": s.mealTimeOfDayTerm,
                "notExercisingTerm": s.notExercisingTerm, "sustainedRiseTerm": s.sustainedRiseTerm
            ] as Obj,
            "mlWeightsRenormalized": d.mlWeightsRenormalized,
            "mealHypothesis": d.mealHypothesis.rawValue, "mealHypothesisAge": d.mealHypothesisAge,
            "stateReset": d.stateReset,
            "aggressionBudget": [
                "budget": b.budget, "mlHypoRiskScale": b.mlHypoRiskScale,
                "postExerciseRecoveryScale": b.postExerciseRecoveryScale, "aggressionModifier": b.aggressionModifier,
                "rawBudget": b.rawBudget, "floorBudget": b.floorBudget
            ] as Obj,
            "actionMultiplier": d.actionMultiplier, "insulinToDeliver": d.insulinToDeliver,
            "phase3": [
                "finalDose": d.phase3.finalDose, "hardGateFired": opt(r.hardGateFired),
                "maxIobClampApplied": r.maxIobClampApplied, "iobHeadroomBrake": r.iobHeadroomBrake,
                "postActionRiskCheck": r.postActionRiskCheck, "decelerationBrake": r.decelerationBrake,
                "sensorQualityCheck": r.sensorQualityCheck, "dynamicSpikeCapped": r.dynamicSpikeCapped
            ] as Obj,
            "floorWouldAdd": opt(d.floorWouldAdd), "velocityBudgetWouldAdd": opt(d.velocityBudgetWouldAdd),
            "velocityBudgetExempt": d.velocityBudgetExempt, "primerBolusU": d.primerBolusU,
            "primerUseTempBasal": d.primerUseTempBasal, "primerGateOpened": !d.primerScaleDebug.isEmpty,
            "mealSessionStarted": d.mealSessionStarted,
            "newPersistedState": [
                "mealHypothesis": [
                    "state": h.state.rawValue, "ageCycles": h.ageCycles, "maxScoreInObserving": h.maxScoreInObserving,
                    "maxEventualBgOffsetInObserving": h.maxEventualBgOffsetInObserving,
                    "committedInSession": h.committedInSession, "lastAgeMs": h.lastAgeMs, "lastCommitMs": h.lastCommitMs,
                    "nonPositiveRunStartMs": h.nonPositiveRunStartMs, "maxScoreAtMs": h.maxScoreAtMs,
                    "maxOffsetAtMs": h.maxOffsetAtMs
                ] as Obj,
                "mlMealLikelyNullStreak": p.mlMealLikelyNullStreak, "lastCycleScore": opt(p.lastCycleScore),
                "primerAppliedU": p.primerAppliedU, "primerNettingResidualU": p.primerNettingResidualU,
                "primerIobU": p.primerIobU, "primerIobUpdatedMs": p.primerIobUpdatedMs,
                "mlNullStreakLastMs": p.mlNullStreakLastMs, "scoreReadySinceMs": p.scoreReadySinceMs
            ] as Obj
        ]
    }

    /// Keys only the Kotlin output carries (telemetry the Swift port does not have), not compared.
    private static let kotlinOnly: Set<String> = ["id", "cycle", "confirmGate"]

    /// The paths at which the two differ.
    private func diff(_ swift: Obj, _ kotlin: Obj, prefix: String = "") -> [String] {
        var out: [String] = []
        for (key, sv) in swift {
            let path = prefix + key
            let kv = kotlin[key]
            if let so = sv as? Obj {
                guard let ko = kv as? Obj else { out.append(path)
                    continue }
                out += diff(so, ko, prefix: path + ".")
                continue
            }
            let sNil = sv is NSNull
            let kNil = kv == nil || kv is NSNull
            if sNil || kNil {
                if sNil != kNil { out.append(path) }
                continue
            }
            switch sv {
            case let s as String: if s != (kv as? String) { out.append(path) }
            case let b as Bool: if b != (kv as? NSNumber)?.boolValue { out.append(path) }
            case let i as Int: if i != (kv as? NSNumber)?.intValue { out.append(path) }
            case let d as Double:
                guard let k = num(kv) else { out.append(path)
                    break }
                if !(d == k || (d.isNaN && k.isNaN) || abs(d - k) <= 1E-9) { out.append(path) }
            default: out.append(path + "(type)")
            }
        }
        for key in kotlin.keys where swift[key] == nil && !Self.kotlinOnly.contains(key) && prefix.isEmpty {
            out.append(prefix + key + "(kotlin only)")
        }
        return out
    }

    func testDecideMatchesKotlinOverSequences() throws {
        guard let dir = fixtureDir() else { throw XCTSkip("no V6 parity fixtures (set BOOST_V6_PARITY_DIR)") }
        let sequences = try lines(dir.appendingPathComponent("sequences.jsonl"))
        let kotlin = try lines(dir.appendingPathComponent("kotlin_out.jsonl"))
        var byKey: [String: Obj] = [:]
        for k in kotlin { byKey["\(int(k, "id"))/\(int(k, "cycle"))"] = k }

        var cycles = 0
        var diverged: [(id: Int, cycle: Int, story: String, fields: [String])] = []
        var fieldCounts: [String: Int] = [:]
        var states: [String: Int] = [:]
        for seq in sequences {
            let id = int(seq, "id")
            var persisted = V5PersistedState()
            var first: (Int, [String])?
            for (i, c) in (seq["cycles"] as! [Obj]).enumerated() {
                cycles += 1
                guard let k = byKey["\(id)/\(i)"] else { XCTFail("no Kotlin output for \(id)/\(i)")
                    continue }
                XCTAssertNil(k["error"], "Kotlin threw on \(id)/\(i): \(k["error"] ?? "")")
                let d = BoostV5Engine.decide(inputs(c), persisted: persisted)
                persisted = d.newPersistedState
                states[d.mealHypothesis.rawValue, default: 0] += 1
                let fields = diff(layout(d), k)
                for f in fields { fieldCounts[f, default: 0] += 1 }
                if first == nil, !fields.isEmpty { first = (i, fields.sorted()) }
            }
            if let (cycle, fields) = first {
                diverged.append((id, cycle, seq["story"] as? String ?? "?", fields))
            }
        }
        print("V6 parity: \(sequences.count) sequences, \(cycles) cycles, Swift states \(states.sorted { $0.key < $1.key })")
        print(
            "V6 parity: \(diverged.count) sequences diverge; mismatches by field (all cycles) \(fieldCounts.sorted { $0.key < $1.key })"
        )
        for d in diverged.prefix(30) {
            print(
                "V6 parity first divergence: sequence \(d.id) (\(d.story)) cycle \(d.cycle): \(d.fields.joined(separator: ", "))"
            )
        }
        XCTAssertTrue(diverged.isEmpty, "\(diverged.count) of \(sequences.count) sequences diverge")
    }
}
