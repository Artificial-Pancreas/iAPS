import BoostCore
import Foundation

/// The bundled tree models, each loaded once per process. A model that fails to load stays nil and
/// V1 runs without it.
final class BoostModelCache: @unchecked Sendable {
    static let shared = BoostModelCache()

    private let lock = NSLock()
    private var loaded: [BoostBundledModel: BoostTreeModel?] = [:]
    private var identities: [BoostBundledModel: BoostModelIdentity?] = [:]

    func model(_ which: BoostBundledModel) -> BoostTreeModel? {
        lock.lock()
        defer { lock.unlock() }
        return locked(which)
    }

    /// The model's name, size and fingerprint; nil when it did not load.
    func identity(_ which: BoostBundledModel) -> BoostModelIdentity? {
        lock.lock()
        defer { lock.unlock() }
        if let cached = identities[which] { return cached }
        let identity = locked(which).map { BoostModelIdentity(which, $0) }
        identities[which] = identity
        return identity
    }

    private func locked(_ which: BoostBundledModel) -> BoostTreeModel? {
        if let cached = loaded[which] { return cached }
        let model = try? which.load()
        loaded[which] = model
        return model
    }
}

/// The models as V1 consults them during one cycle: the hypo model on the windowed feature vector
/// (the lookback ring pushed with this cycle's snapshot), or on the 8 legacy features when that is
/// what the model declares; the meal model on its 8 features. Records the ring and vector it built.
final class BoostMLScoring {
    private let hypoModel: BoostTreeModel?
    private let mealModel: BoostTreeModel?
    private let hour: Double
    private let ringBefore: BoostMlFeatureBuilder.RingBuffer

    /// Set when the hypo model scored this cycle.
    private(set) var ring: BoostMlFeatureBuilder.RingBuffer?
    private(set) var hypoVector: [Double]?
    /// The scores as the models returned them (V1 keeps them rounded), and the meal model's vector.
    private(set) var hypoScore: Double?
    private(set) var mealVector: [Double]?
    private(set) var mealScore: Double?

    init(
        hypoModel: BoostTreeModel?,
        mealModel: BoostTreeModel?,
        hour: Int,
        ring: BoostMlFeatureBuilder.RingBuffer
    ) {
        self.hypoModel = hypoModel
        self.mealModel = mealModel
        self.hour = Double(hour)
        ringBefore = ring
    }

    var models: V1MlModels {
        V1MlModels(
            hypoRisk: { [self] in hypoRisk($0) },
            mealLikely: { [self] in mealLikely($0) }
        )
    }

    private func features8(_ m: V1MlInputs) -> [Double] {
        [m.bg, m.iob, m.basaliob, m.bg - m.targetBg, m.directionNum, hour, m.activity, m.insulinReq]
    }

    private func hypoRisk(_ m: V1MlInputs) -> Double? {
        guard let model = hypoModel else { return nil }
        let names = model.featureNames
        guard names.count != 8 else {
            let vector = features8(m)
            hypoVector = vector
            let score = model.predict(vector)
            hypoScore = score
            return score
        }
        let statics: [String: Double] = [
            "cgm_mgdl": m.bg,
            "iob_iob": m.iob,
            "iob_basaliob": m.basaliob,
            "bg_above_target": m.bg - m.targetBg,
            "direction_num": m.directionNum,
            "hour": hour,
            "iob_activity": m.activity,
            "sug_insulinReq": m.insulinReq,
            "sug_COB": m.cob,
            "sug_eventualBG": m.eventualBG,
            "sug_expectedDelta": m.expectedDelta,
            "sug_minDelta": m.minDelta,
            "sug_TDD": m.tdd,
            "iob_bolusiob": max(0.0, m.iob - m.basaliob),
            "iob_netbasalinsulin": m.netbasalinsulin,
            "recent_smb_units_60m": m.recentSmbVolume60Min,
            "time_since_last_smb_min": m.timeSinceLastSmbMin
        ]
        let snapshot = BoostMlFeatureBuilder.CycleSnapshot(
            ts: m.currentTime,
            cgmMgdl: m.bg,
            iobIob: m.iob,
            iobActivity: m.activity,
            sugEventualBG: m.eventualBG,
            recentSmbUnits60m: m.recentSmbVolume60Min,
            sugMinDelta: m.minDelta
        )
        var ring = ringBefore
        ring.push(snapshot)
        self.ring = ring
        let vector = BoostMlFeatureBuilder.build(featureNames: names, current: snapshot, ring: ring, staticValues: statics)
        hypoVector = vector
        let score = model.predict(vector)
        hypoScore = score
        return score
    }

    private func mealLikely(_ m: V1MlInputs) -> Double? {
        guard let mealModel else { return nil }
        let vector = features8(m)
        mealVector = vector
        let score = mealModel.predict(vector)
        mealScore = score
        return score
    }

    /// The vectors and scores of this cycle as scored, for the model log; what V1 and V6 made of the scores.
    func readout(rT: V1Result, v5: V5Decision) -> BoostModelReadout {
        func model(_ loaded: Bool, _ vector: [Double]?, _ score: Double?) -> BoostModelReadout.Model {
            guard loaded else { return .init(unavailable: "model not loaded") }
            guard let vector, let score else { return .init(unavailable: "not scored (V1 stopped before the models)") }
            return .init(vector: vector, score: score)
        }
        return BoostModelReadout(
            hypo: model(hypoModel != nil, hypoVector, hypoScore),
            meal: model(mealModel != nil, mealVector, mealScore),
            v1RiskScale: rT.mlRiskScale,
            v1TierDowngrade: (hypoScore ?? 0) > 0.6,
            v1G3ReleasedBy: rT.mlMealG3Released == true ? rT.mlG3ReleaseSource : nil,
            v6HypoScale: v5.aggressionBudget.mlHypoRiskScale,
            v6PostActionScale: v5.phase3.reductions.postActionRiskCheck,
            v6MealTerm: v5.scoreComponents.mlMealLikelyTerm,
            v6MlRenormalized: v5.mlWeightsRenormalized
        )
    }

    /// The hypo model re-scored at a projected IOB: `vector` with the current IOB (and its lag-0 copy) set to
    /// the projection, the bolus IOB and the 60-minute SMB volume (and its lag-0 copy) moved by the same
    /// amount, and the minutes since the last SMB set to 0. Nil when the vector does not fit the model.
    static func riskAtProjectedIob(_ projectedIob: Double, vector: [Double]?, model: BoostTreeModel?) -> Double? {
        guard let model, var f = vector else { return nil }
        let names = model.featureNames
        guard f.count == names.count, let iobIndex = names.firstIndex(of: "iob_iob") else { return nil }
        let delta = projectedIob - f[iobIndex]
        f[iobIndex] = projectedIob
        func set(_ name: String, _ value: (Double) -> Double) {
            if let i = names.firstIndex(of: name) { f[i] = value(f[i]) }
        }
        set("iob_iob_lag0") { _ in projectedIob }
        set("iob_bolusiob") { max(0.0, $0 + delta) }
        set("recent_smb_units_60m") { max(0.0, $0 + delta) }
        set("recent_smb_units_60m_lag0") { max(0.0, $0 + delta) }
        set("time_since_last_smb_min") { _ in 0.0 }
        return model.predict(f)
    }
}
