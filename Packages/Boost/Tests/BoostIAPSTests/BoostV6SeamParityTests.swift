@testable import BoostCore
@testable import BoostIAPS
import Foundation
import XCTest

/// Parity of the V6 seam with AAPS: the 14-day low gate on the three insulin-adding switches, the override caps
/// and the confirm tranche around decide() (`BoostLowExposureGate`, `SafetyGates.applyV6OverrideCaps`,
/// `BoostTrancheSeam`), and the tranche threshold derivation (`BoostTrancheThreshold`) against AAPS
/// `TrancheThresholdDeriver`.
///
/// BOOST_V6SEAM_PARITY_DIR names a directory with sequences.jsonl and kotlin_out.jsonl from the local oracle
/// (`artificial-pancreas/boost-oracle`, run.sh). Without them the test skips.
final class BoostV6SeamParityTests: XCTestCase {
    private typealias Obj = [String: Any]

    private func fixtureDir() -> URL? {
        guard let env = ProcessInfo.processInfo.environment["BOOST_V6SEAM_PARITY_DIR"] else { return nil }
        let dir = URL(fileURLWithPath: env)
        return FileManager.default.fileExists(atPath: dir.appendingPathComponent("sequences.jsonl").path) ? dir : nil
    }

    private func lines(_ url: URL) throws -> [Obj] {
        try String(contentsOf: url, encoding: .utf8)
            .split(separator: "\n")
            .map { try JSONSerialization.jsonObject(with: Data($0.utf8)) as! Obj }
    }

    /// A JSON number as the Double its text denotes (long literals come as NSDecimalNumber).
    private func num(_ v: Any?) -> Double? {
        if let d = v as? NSDecimalNumber { return Double(d.description) }
        return (v as? NSNumber)?.doubleValue
    }

    private func dbl(_ o: Obj, _ k: String) -> Double { num(o[k])! }
    private func dblN(_ o: Obj, _ k: String) -> Double? { num(o[k]) }
    private func bool(_ o: Obj, _ k: String) -> Bool { (o[k] as! NSNumber).boolValue }
    private func int(_ o: Obj, _ k: String) -> Int { (o[k] as! NSNumber).intValue }

    /// The oracle's cycle as V5Inputs, with the gated switches.
    private func inputs(_ c: Obj, aec: Bool, composed: Bool, velocity: Bool) -> V5Inputs {
        let mlHypo = dblN(c, "mlHypoRisk")
        let iob = dbl(c, "iob")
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
            aggressiveEarlyConfirmEnabled: aec,
            sensorQualityOk: bool(c, "sensorQualityOk"), postRescueWindow: bool(c, "postRescueWindow"),
            v1WouldDoseU: dblN(c, "v1WouldDoseU"), composedFloorActive: composed,
            velocityBudgetActive: velocity,
            primerCapU: dbl(c, "primerCapU"), primerUseTempBasal: bool(c, "primerUseTempBasal"), nowMs: dbl(c, "nowMs"),
            profileSwitched: bool(c, "profileSwitched"), pumpDisconnected: bool(c, "pumpDisconnected"),
            loopSuspended: bool(c, "loopSuspended"), timeJumpMinutes: dbl(c, "timeJumpMinutes"),
            aggressionUserKnob: dbl(c, "aggressionUserKnob"), hypoCautionUserKnob: dbl(c, "hypoCautionUserKnob"),
            sensitivityUserKnob: dbl(c, "sensitivityUserKnob"), confirmedCapU: dbl(c, "confirmedCapU"),
            committedCapU: dbl(c, "committedCapU"), mealAnnounced: bool(c, "mealAnnounced")
        )
    }

    private func same(_ a: Double?, _ b: Double?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (x?, y?): return x == y || abs(x - y) <= 1E-9
        default: return false
        }
    }

    /// A note with every number in one spelling: "clamped:1->0.3" and "clamped:1.0->0.3" read the same.
    private func normalized(_ note: String) -> String {
        var out = ""
        var token = ""
        func flush() {
            if let d = Double(token) { out += String(d) } else { out += token }
            token = ""
        }
        for ch in note {
            if ch.isNumber || ch == "." {
                token.append(ch)
            } else {
                flush()
                out.append(ch)
            }
        }
        flush()
        return out
    }

    func testTheSeamMatchesKotlin() throws {
        guard let dir = fixtureDir() else { throw XCTSkip("no V6 seam fixtures (set BOOST_V6SEAM_PARITY_DIR)") }
        let input = try lines(dir.appendingPathComponent("sequences.jsonl"))
        let kotlin = try lines(dir.appendingPathComponent("kotlin_out.jsonl"))
        var byKey: [String: Obj] = [:]
        var deriverOut: [Int: Obj] = [:]
        for k in kotlin {
            if k["kind"] as? String == "deriver" { deriverOut[int(k, "id")] = k }
            else { byKey["\(int(k, "id"))/\(int(k, "cycle"))"] = k }
        }

        var sequences = 0, cycles = 0
        var diverged: [(id: Int, cycle: Int, fields: [String])] = []
        var counts: [String: Int] = [:]
        var deriverCases = 0
        var deriverDiverged: [(id: Int, fields: [String])] = []
        for seq in input {
            if seq["kind"] as? String == "deriver" {
                deriverCases += 1
                let fields = deriverDiff(seq, try XCTUnwrap(deriverOut[int(seq, "id")]), counts: &counts)
                if !fields.isEmpty { deriverDiverged.append((int(seq, "id"), fields)) }
                continue
            }
            sequences += 1
            let id = int(seq, "id")
            let seam = seq["seam"] as! Obj
            var settings = BoostSettings()
            settings.enabled = true
            settings.v6AggressiveEarlyConfirm = bool(seam, "aggressiveEarlyConfirm")
            settings.v6ComposedFloor = bool(seam, "composedFloor")
            settings.v6VelocityBudgetFloor = bool(seam, "velocityBudgetFloor")
            let trancheOn = bool(seam, "trancheEnabled")
            let fraction = dbl(seam, "trancheFraction")
            let threshold = dbl(seam, "trancheThreshold")
            let computedAt = Date(timeIntervalSince1970: 0)
            let gate = BoostLowExposureGate(
                computedAt: computedAt, readings: int(seam, "readings"), below63: int(seam, "below63"),
                below70: int(seam, "below70")
            )
            let effect = BoostLowExposureGate.effect(gate, settings: settings, now: computedAt)
            counts["gate " + (effect.open ? "open" : "closed"), default: 0] += 1

            var persisted = V5PersistedState()
            var tranche = BoostTrancheState()
            var first: (Int, [String])?
            for (i, c) in (seq["cycles"] as! [Obj]).enumerated() {
                cycles += 1
                guard let k = byKey["\(id)/\(i)"] else { XCTFail("no Kotlin output for \(id)/\(i)")
                    continue }
                XCTAssertNil(k["error"], "Kotlin threw on \(id)/\(i): \(k["error"] ?? "")")
                var fields: [String] = []
                func check(_ name: String, _ ok: Bool) { if !ok { fields.append(name) } }
                check("gate", effect.open == bool(k, "gate"))
                check("aec", effect.aggressiveEarlyConfirm == bool(k, "aec"))
                check("composed", effect.composedFloor == bool(k, "composed"))
                check("velocity", effect.velocityBudgetFloor == bool(k, "velocity"))

                let d = BoostV5Engine.decide(
                    inputs(
                        c,
                        aec: effect.aggressiveEarlyConfirm,
                        composed: effect.composedFloor,
                        velocity: effect.velocityBudgetFloor
                    ),
                    persisted: persisted
                )
                persisted = d.newPersistedState
                check("finalDose", same(d.finalDose, dblN(k, "finalDose")))
                check("mealHypothesis", d.mealHypothesis.rawValue == k["mealHypothesis"] as? String)
                let hardGate = d.phase3.reductions.hardGateFired != nil
                check("hardGate", hardGate == bool(k, "hardGate"))

                var outcome: BoostTrancheOutcome?
                var capsDose: Double?
                let postRescue = bool(c, "postRescueWindow")
                if bool(c, "seamRuns") {
                    let inMeal = d.mealHypothesis == .confirmed || d.mealHypothesis == .committed
                        || d.velocityBudgetExempt || (d.primerBolusU > 0 && !d.primerUseTempBasal)
                    let caps = SafetyGates.applyV6OverrideCaps(
                        inMealState: inMeal, inPostRescueWindow: postRescue, v5FinalDose: d.finalDose,
                        orefWouldDose: dblN(c, "v1WouldDoseU") ?? 0
                    )
                    capsDose = caps.dose
                    if trancheOn {
                        outcome = BoostTrancheSeam.apply(
                            &tranche, mealState: d.mealHypothesis, hardGateFired: hardGate, postRescueWindow: postRescue,
                            nowMs: dbl(c, "nowMs"), bg: dbl(c, "bg"), before: caps.dose, fraction: fraction,
                            threshold: threshold, maxIobU: dbl(c, "maxIob"), iobU: dbl(c, "iob"),
                            confirmedCapU: dbl(c, "confirmedCapU"),
                            // AAPS splits exactly and floors at the pump
                            increment: 0
                        )
                    }
                }
                if outcome == nil { outcome = BoostTrancheSeam.dropIfSkipped(&tranche) }
                let ran = trancheOn && bool(c, "seamRuns")
                check("capsDose", same(capsDose, dblN(k, "capsDose")))
                check("trancheRan", ran == bool(k, "trancheRan"))
                check("before", same(ran ? outcome?.before : nil, dblN(k, "before")))
                check("after", same(ran ? outcome?.after : nil, dblN(k, "after")))
                check("held", same(tranche.heldU, dblN(k, "held")))
                check("probe", same(ran ? outcome?.probability : nil, dblN(k, "probe")))
                check("note", normalized(outcome?.note ?? "") == normalized(k["note"] as? String ?? ""))
                if let o = outcome, o.action != .none { counts["tranche \(o.action.rawValue)", default: 0] += 1 }
                if let note = outcome?.note, !note.isEmpty {
                    counts["note " + String(note.prefix { $0 != "," && $0 != "-" }), default: 0] += 1
                }
                if first == nil, !fields.isEmpty { first = (i, fields) }
            }
            if let (cycle, fields) = first { diverged.append((id, cycle, fields)) }
        }
        print(
            "V6 seam parity: \(sequences) sequences, \(cycles) cycles, \(diverged.count) diverge; \(counts.sorted { $0.key < $1.key })"
        )
        for d in diverged.prefix(20) {
            print("V6 seam parity first divergence: sequence \(d.id) cycle \(d.cycle): \(d.fields.joined(separator: ", "))")
        }
        print("Deriver parity: \(deriverCases) cases, \(deriverDiverged.count) diverge")
        for d in deriverDiverged.prefix(20) {
            print("Deriver parity divergence: case \(d.id): \(d.fields.joined(separator: ", "))")
        }
        XCTAssertGreaterThan(sequences, 0)
        XCTAssertGreaterThan(deriverCases, 0)
        XCTAssertTrue(diverged.isEmpty, "\(diverged.count) of \(sequences) seam sequences diverge")
        XCTAssertTrue(deriverDiverged.isEmpty, "\(deriverDiverged.count) of \(deriverCases) derivations diverge")
    }

    private func deriverDiff(_ input: Obj, _ k: Obj, counts: inout [String: Int]) -> [String] {
        let cycles = (input["cycles"] as! [[Any]]).map { (ms: num($0[0])!, confirmed: ($0[1] as? String) == "CONFIRMED") }
        let glucose = (input["glucose"] as! [[Any]]).map { (ms: num($0[0])!, mgdl: num($0[1])!) }
        let onsets = BoostTrancheThreshold.confirmOnsets(cycles)
        let eps = BoostTrancheThreshold.episodes(confirmTimesMs: onsets, glucose: glucose)
        let d = BoostTrancheThreshold.fromEpisodes(eps, confirms: onsets.count)
        var fields: [String] = []
        if onsets != (k["onsets"] as! [Any]).map({ num($0)! }) { fields.append("onsets") }
        let ke = k["episodes"] as! [Obj]
        if ke.count != eps.count {
            fields.append("episodes.count \(eps.count) vs \(ke.count)")
        } else {
            for (e, x) in zip(eps, ke) {
                let label = e.label.map { $0 == .small ? "SMALL" : "LARGE" }
                let ok = same(e.confirmMs, dblN(x, "confirmMs")) && same(e.bgConfirm, dblN(x, "bgConfirm"))
                    && same(e.bgNow, dblN(x, "bgNow")) && same(e.riseSince, dblN(x, "riseSince"))
                    && same(e.maxRiseSince, dblN(x, "maxRiseSince")) && same(e.slopeNow, dblN(x, "slopeNow"))
                    && same(e.peak, dblN(x, "peak")) && abs(e.p - dbl(x, "p")) <= 1E-12 && label == x["label"] as? String
                if !ok {
                    fields.append("episode \(e.confirmMs)")
                    break
                }
            }
        }
        let shortfall = [
            "none": "NONE",
            "tooFewLabelled": "TOO_FEW_LABELLED",
            "classTooSmall": "CLASS_TOO_SMALL"
        ][d.shortfall.rawValue]
        if d.small != int(k, "small") { fields.append("small") }
        if d.large != int(k, "large") { fields.append("large") }
        if !same(d.threshold, dblN(k, "threshold")) { fields.append("threshold") }
        if !same(d.youdenJ, dblN(k, "youdenJ")) { fields.append("youdenJ") }
        if shortfall != k["shortfall"] as? String { fields.append("shortfall") }
        counts["deriver " + d.shortfall.rawValue, default: 0] += 1
        counts["deriver episodes", default: 0] += eps.count
        return fields
    }
}
