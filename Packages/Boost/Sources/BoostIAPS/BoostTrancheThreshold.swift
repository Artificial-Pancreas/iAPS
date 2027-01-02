import BoostCore
import Foundation

/// AAPS's confirm-tranche threshold derivation (`TrancheThresholdDeriver`) and its resolution
/// (`BoostV5AutoConfigApply.resolveTrancheThreshold`). An episode is the first CONFIRMED cycle after a cycle in any
/// other state; its release probability is read 10 minutes after the confirm, and its 180-minute peak above glucose
/// at the confirm labels it large (75 mg/dL or more) or small (under 30). The threshold is the grid value with the
/// best Youden's J (small episodes withheld minus large ones withheld), ties to the lowest. Glucose in mg/dL, epoch ms.
public enum BoostTrancheThreshold {
    public static let lookbackDays = 45
    static let offsetMs = 10.0 * 60000
    static let forwardMs = 180.0 * 60000
    static let largeMgdl = 75.0
    static let smallMgdl = 30.0
    public static let minLabelled = 15
    public static let minPerClass = 5
    /// 0.20 to 0.80 in steps of 0.05: the setting's range.
    static let grid: [Double] = (0 ... 12).map { ((0.20 + 0.05 * Double($0)) * 100).rounded() / 100 }
    /// AAPS never lowers it automatically (`TRANCHE_ALLOW_LOWERING` false): once the tranche runs, the episodes it
    /// held back peak higher, so the derived value drifts down.
    public static let allowLowering = false
    static let minLabelledToLower = 30
    /// The ledger key of what auto-config last wrote, and of a value a person reverted to.
    static let ledgerKey = "trancheThreshold"

    public enum Label: Sendable {
        case small
        case large
    }

    public struct Episode: Equatable, Sendable {
        public var confirmMs: Double
        public var bgConfirm: Double
        public var bgNow: Double
        public var riseSince: Double
        public var maxRiseSince: Double
        public var slopeNow: Double
        public var peak: Double
        public var p: Double
        public var label: Label?
    }

    public enum Shortfall: String, Codable, Sendable {
        case none
        case tooFewLabelled
        case classTooSmall
    }

    public struct Derivation: Codable, Equatable, Sendable {
        /// Confirm onsets found in the cycles.
        public var confirms: Int
        /// Onsets with enough glucose around them to score.
        public var episodes: Int
        public var small: Int
        public var large: Int
        public var threshold: Double?
        public var youdenJ: Double?
        public var shortfall: Shortfall

        public var labelled: Int { small + large }

        /// Why there is no threshold: "7 of 15 labelled episodes (3 small, 4 large)"; nil with one.
        public var shortfallText: String? {
            switch shortfall {
            case .none: return nil
            case .tooFewLabelled:
                return "\(labelled) of \(BoostTrancheThreshold.minLabelled) labelled confirm episodes (\(small) small, \(large) large)"
            case .classTooSmall:
                return "\(small) small and \(large) large confirm episodes, at least \(BoostTrancheThreshold.minPerClass) of each needed"
            }
        }
    }

    /// The time of every CONFIRMED cycle whose predecessor was not CONFIRMED, oldest first; the first cycle never
    /// counts. The cycles must be the cycles themselves, not 5-minute buckets.
    public static func confirmOnsets(_ cycles: [(ms: Double, confirmed: Bool)]) -> [Double] {
        let c = cycles.sorted { $0.ms < $1.ms }
        guard c.count > 1 else { return [] }
        return (1 ..< c.count).compactMap { i in c[i].confirmed && !c[i - 1].confirmed ? c[i].ms : nil }
    }

    /// The scored episodes; `glucose` in any order.
    public static func episodes(confirmTimesMs: [Double], glucose: [(ms: Double, mgdl: Double)]) -> [Episode] {
        let g = glucose.filter { $0.mgdl.isFinite && $0.mgdl > 0 }.sorted { $0.ms < $1.ms }
        let ts = g.map(\.ms)
        let bg = g.map(\.mgdl)
        var out: [Episode] = []
        for t0 in confirmTimesMs {
            let j = bisectRight(ts, t0) - 1
            let m = bisectRight(ts, t0 + offsetMs) - 1
            if j < 1 || m <= j || m >= ts.count - 12 { continue }
            let b = bisectRight(ts, t0 + forwardMs)
            if b - j < 14 { continue }
            let segMax = bg[j ..< b].max() ?? -.infinity
            let winMax = bg[j ... m].max() ?? -.infinity
            let bgConfirm = bg[j]
            let bgNow = bg[m]
            let rise = bgNow - bgConfirm
            let maxRise = winMax - bgConfirm
            let slope = bgNow - bg[m - 1]
            let peak = segMax - bgConfirm
            let p = BoostTrancheState.releaseProbability(
                bgAtConfirm: bgConfirm, riseSince: rise, maxRiseSince: maxRise, slopeNow: slope, bgNow: bgNow
            )
            let label: Label? = peak >= largeMgdl ? .large : (peak < smallMgdl ? .small : nil)
            out.append(Episode(
                confirmMs: t0, bgConfirm: bgConfirm, bgNow: bgNow, riseSince: rise, maxRiseSince: maxRise,
                slopeNow: slope, peak: peak, p: p, label: label
            ))
        }
        return out
    }

    /// Share of small episodes withheld minus share of large ones withheld at `t` (withheld: p ≤ t).
    public static func youden(_ episodes: [Episode], _ t: Double) -> Double {
        let small = episodes.filter { $0.label == .small }
        let large = episodes.filter { $0.label == .large }
        let ws = Double(small.filter { $0.p <= t }.count) / Double(max(small.count, 1))
        let wl = Double(large.filter { $0.p <= t }.count) / Double(max(large.count, 1))
        return ws - wl
    }

    public static func derive(confirmTimesMs: [Double], glucose: [(ms: Double, mgdl: Double)]) -> Derivation {
        fromEpisodes(episodes(confirmTimesMs: confirmTimesMs, glucose: glucose), confirms: confirmTimesMs.count)
    }

    public static func fromEpisodes(_ eps: [Episode], confirms: Int) -> Derivation {
        let small = eps.filter { $0.label == .small }.count
        let large = eps.filter { $0.label == .large }.count
        let shortfall: Shortfall = small + large < minLabelled ? .tooFewLabelled
            : (small < minPerClass || large < minPerClass ? .classTooSmall : .none)
        var d = Derivation(
            confirms: confirms, episodes: eps.count, small: small, large: large, threshold: nil, youdenJ: nil,
            shortfall: shortfall
        )
        guard shortfall == .none else { return d }
        var bestT = grid[0]
        var bestJ = -Double.infinity
        for t in grid {
            let j = youden(eps, t)
            if j > bestJ {
                bestJ = j
                bestT = t
            }
        }
        d.threshold = bestT
        d.youdenJ = bestJ
        return d
    }

    /// The first index whose element is greater than `x`.
    static func bisectRight(_ a: [Double], _ x: Double) -> Int {
        var lo = 0
        var hi = a.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if x < a[mid] { hi = mid } else { lo = mid + 1 }
        }
        return lo
    }

    // MARK: Resolution

    public enum Outcome: Equatable, Sendable {
        case keptUserSet
        case insufficientEvidence
        case unchanged
        case loweringHeld
        case written(Double)
    }

    /// AAPS's rules for writing a derived threshold. `lastWritten` is what auto-config last wrote. A stored value off
    /// the 0.48 default that auto-config did not write was set by hand and is kept; no derivation writes nothing; a
    /// higher one (withholds more) is written; a lower one is held (AAPS ships lowering off, and would otherwise need
    /// a well-controlled window and 30 labelled episodes).
    public static func resolve(
        derivation: Derivation?,
        stored: Double,
        lastWritten: Double?,
        below70Pct: Double,
        below54Pct: Double,
        allowLowering: Bool = allowLowering
    ) -> (outcome: Outcome, reason: String) {
        let eps = BoostV5AutoConfigApply.defaultEps
        let factory = BoostSettings().v6TrancheThreshold
        let handSet = abs(stored - factory) > eps && (lastWritten.map { abs(stored - $0) > eps } ?? true)
        if handSet {
            return (.keptUserSet, "kept: set by you (\(BoostCycle.fmt(stored)))")
        }
        guard let derived = derivation?.threshold else {
            return (.insufficientEvidence, "held: " + (derivation?.shortfallText ?? "no confirm history read"))
        }
        let range = BoostSettingsLimits.v6TrancheThreshold
        let target = (min(max(derived, range.lowerBound), range.upperBound) * 100).rounded() / 100
        if abs(target - stored) <= eps { return (.unchanged, "unchanged \(BoostCycle.fmt(stored))") }
        if target < stored {
            var why: [String] = []
            if !allowLowering { why.append("lowering is off") }
            let wellControlled = below70Pct < BoostV5AutoConfig.wellControlledMaxTbr70
                && below54Pct < BoostV5AutoConfig.wellControlledMaxSev54
            if !wellControlled { why.append("not well controlled") }
            if (derivation?.labelled ?? 0) < minLabelledToLower { why.append("fewer than \(minLabelledToLower) episodes") }
            if !why.isEmpty {
                return (
                    .loweringHeld,
                    "held: lowering \(BoostCycle.fmt(stored)) to \(BoostCycle.fmt(target)) (\(why.joined(separator: ", ")))"
                )
            }
        }
        return (.written(target), "set \(BoostCycle.fmt(stored)) to \(BoostCycle.fmt(target))")
    }

    /// The derivation's basis for a proposal.
    static func basis(_ d: Derivation) -> String {
        "Best Youden's J (\(String(format: "%.2f", d.youdenJ ?? 0))) on 0.2–0.8 over \(d.small) small and \(d.large) large " +
            "confirm episodes (\(d.confirms) confirms in \(lookbackDays) days of the model log, Boost dosing)"
    }
}
