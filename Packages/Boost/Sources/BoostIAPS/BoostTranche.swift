import BoostCore
import Foundation

/// AAPS's confirm tranche (`ConfirmTrancheController`) as a value, so it can live in `BoostCycleState`: on a
/// confirming cycle part of the dose is given and the rest held; one test 7.5 to 30 minutes later releases the rest
/// or drops it. The rule, its coefficients and the release ceiling are BoostCore's `ConfirmTranche`. Kept in memory
/// only, as AAPS keeps it: a restart drops a hold.
public struct BoostTrancheState: Equatable, Sendable {
    public struct Pending: Equatable, Sendable {
        public var heldU: Double
        public var bgAtConfirm: Double
        public var confirmMs: Double
        public var maxBgSince: Double
    }

    static let holdMinutes = 10.0
    static let expiryMinutes = 30.0

    public private(set) var pending: Pending?
    private var lastBg: Double?

    public init() {}

    /// Held back now; 0 without a hold.
    public var heldU: Double { pending?.heldU ?? 0 }

    /// A confirming cycle: what to give now. A new hold replaces an older one; a dose of 0 leaves things as they are.
    /// With an `increment` the dose is split in whole increments: the part now floored, the held part the rest of
    /// the dose floored, so both together are the dose floored. An `increment` of 0 splits exactly, as AAPS does.
    public mutating func onConfirm(
        nowMs: Double,
        bg: Double,
        sizedDose: Double,
        fraction: Double,
        increment: Double
    ) -> Double {
        guard sizedDose > 0, bg.isFinite else { return sizedDose }
        let f = min(max(fraction, 0), 1)
        let now: Double
        let held: Double
        if increment > 0 {
            let steps = (sizedDose / increment + 1E-9).rounded(.down)
            let nowSteps = (steps * f + 1E-9).rounded(.down)
            now = nowSteps * increment
            held = (steps - nowSteps) * increment
        } else {
            now = sizedDose * f
            held = max(0, sizedDose - now)
        }
        pending = held > 0 ? Pending(heldU: held, bgAtConfirm: bg, confirmMs: nowMs, maxBgSince: bg) : nil
        lastBg = bg
        return now
    }

    /// Any other cycle: the held units when the rule releases them, else 0. The hold is decided once, from 7.5
    /// minutes after the confirm; past 30 minutes it is dropped.
    public mutating func onCycle(nowMs: Double, bg: Double?, threshold: Double) -> Double {
        guard var p = pending, let bg, bg.isFinite else { return 0 }
        p.maxBgSince = max(p.maxBgSince, bg)
        pending = p
        let previous = lastBg
        lastBg = bg
        let minutes = (nowMs - p.confirmMs) / 60000
        if minutes < Self.holdMinutes - ConfirmTranche.holdSlackMin { return 0 }
        if minutes > Self.expiryMinutes {
            pending = nil
            return 0
        }
        let p0 = Self.releaseProbability(
            bgAtConfirm: p.bgAtConfirm,
            riseSince: bg - p.bgAtConfirm,
            maxRiseSince: p.maxBgSince - p.bgAtConfirm,
            slopeNow: previous.map { bg - $0 } ?? 0,
            bgNow: bg
        )
        pending = nil
        return p0 > threshold ? p.heldU : 0
    }

    /// The release probability now, for the log; nil without a hold.
    public func probeProbability(bg: Double?) -> Double? {
        guard let p = pending, let bg, bg.isFinite else { return nil }
        return Self.releaseProbability(
            bgAtConfirm: p.bgAtConfirm,
            riseSince: bg - p.bgAtConfirm,
            maxRiseSince: max(p.maxBgSince, bg) - p.bgAtConfirm,
            slopeNow: lastBg.map { bg - $0 } ?? 0,
            bgNow: bg
        )
    }

    /// `onCycle` within the cycle's bounds: the hold is dropped outside COMMITTED, after a hard gate and in the
    /// post-rescue window; a release is held to `ceilingU`. The note is empty unless it was dropped or clamped.
    public mutating func onCycleBounded(
        nowMs: Double,
        bg: Double?,
        threshold: Double,
        bounds: ConfirmTranche.ReleaseBounds
    ) -> (units: Double, note: String) {
        guard pending != nil else { return (0, "") }
        let drop: String? = !bounds.inMealState ? "state"
            : bounds.hardGateFired ? "hard-gate"
            : bounds.postRescueWindow ? "post-rescue"
            : nil
        if let drop {
            let held = heldU
            reset()
            return (0, "dropped:\(drop),\(Self.milli(held))")
        }
        let granted = onCycle(nowMs: nowMs, bg: bg, threshold: threshold)
        guard granted > 0 else { return (0, "") }
        let ceiling = max(0, bounds.ceilingU)
        if granted > ceiling {
            return (ceiling, "clamped:\(Self.milli(granted))->\(Self.milli(ceiling))")
        }
        return (granted, "")
    }

    /// Drops the hold.
    public mutating func reset() {
        pending = nil
    }

    /// The release rule's probability, shared with the threshold derivation.
    public static func releaseProbability(
        bgAtConfirm: Double,
        riseSince: Double,
        maxRiseSince: Double,
        slopeNow: Double,
        bgNow: Double
    ) -> Double {
        typealias C = ConfirmTranche.Coefficients
        let z = C.intercept + C.bgAtConfirm * bgAtConfirm + C.riseSince * riseSince + C.maxRiseSince * maxRiseSince
            + C.slopeNow * slopeNow + C.bgNow * bgNow
        return 1 / (1 + exp(-z))
    }

    static func milli(_ x: Double) -> String {
        BoostCycle.fmt((x * 1000).rounded() / 1000)
    }
}

/// What the tranche did on one cycle.
public struct BoostTrancheOutcome: Equatable, Sendable {
    public enum Action: String, Codable, Sendable {
        /// A confirming cycle held part of the dose.
        case held
        /// The held part was added to this cycle's dose.
        case released
        /// The test ran and kept it back.
        case withheld
        /// The hold was dropped: the state left COMMITTED, a hard gate, the post-rescue window, or a cycle where
        /// the meal engine did not drive the SMB.
        case dropped
        /// Waiting for the test.
        case waiting
        /// Nothing held.
        case none
    }

    public var action: Action
    /// The dose before and after the tranche, U.
    public var before: Double
    public var after: Double
    /// Held after this cycle, U.
    public var heldU: Double
    /// The units this cycle dropped, U.
    public var droppedU: Double
    /// Of a split, the units of an earlier hold it replaced, U; those are never given. nil without one.
    public var replacedU: Double?
    public var probability: Double?
    /// "dropped:state,0.6", "clamped:0.6->0.4", "dropped:seam-skipped,0.6", or empty.
    public var note: String
    /// The meal state of the cycle the tranche ran on; nil for a seam-skipped drop.
    public var mealState: MealHypothesis?
    /// The cycle's SMB after the limits that follow the tranche (SMB interval, max bolus, max IOB), U; set by the
    /// cycle for the record, nil before it.
    public var finalUnits: Double?

    /// Of a release, the part the final SMB carries: the release up to the SMB, so the record never names insulin
    /// not given; nil without a release.
    public var deliveredReleaseU: Double? {
        guard action == .released else { return nil }
        let released = max(0, after - before)
        guard let finalUnits else { return released }
        return min(released, max(0, finalUnits))
    }

    /// A confirming cycle's part now was withheld by a later limit; its hold stands.
    public var nowPartWithheld: Bool {
        action == .held && after > 0 && (finalUnits.map { $0 <= 0 } ?? false)
    }

    /// The loop reason's part, as AAPS writes it.
    public var reasonText: String {
        guard let mealState else { return note.isEmpty ? "" : "trancheGate=\(note); " }
        var text =
            "tranche=\(BoostTrancheState.milli(before)),\(BoostTrancheState.milli(after)),\(BoostTrancheState.milli(heldU)),"
                + "\(probability.map { BoostTrancheState.milli($0) } ?? "-"),\(mealState.rawValue); "
        if !note.isEmpty { text += "trancheGate=\(note); " }
        return text
    }

    /// For the decision record: "held 0.6 U", "holding 0.6 U (none given now)", "held 1.3 U, replaces 0.6 U held
    /// earlier", "released 0.6 U", "released 0.2 U of 0.6 U (limited)", "dropped 0.6 U (state)"; nil when nothing
    /// happened. A release states what the final SMB carried of it.
    public var shortText: String? {
        func u(_ x: Double) -> String { "\(BoostCycle.fmt((x * 1000).rounded() / 1000)) U" }
        switch action {
        case .held:
            let text = nowPartWithheld ? "holding \(u(heldU)) (none given now)" : "held \(u(heldU))"
            return text + (replacedU.map { ", replaces \(u($0)) held earlier" } ?? "")
        case .released:
            let released = max(0, after - before)
            let delivered = deliveredReleaseU ?? released
            var flags = note.hasPrefix("clamped") ? ["clamped"] : []
            var text = "released \(u(delivered))"
            if delivered < released - 0.0005 {
                text += " of \(u(released))"
                flags.append("limited")
            }
            return text + (flags.isEmpty ? "" : " (\(flags.joined(separator: ", ")))")
        case .withheld: return "withheld"
        case .dropped:
            let why = note.split(separator: ":").dropFirst().first?.split(separator: ",").first.map(String.init) ?? "-"
            return "dropped \(u(droppedU)) (\(why))"
        case .waiting: return "holding \(u(heldU))"
        case .none: return nil
        }
    }
}

/// The tranche at the V6 seam, as AAPS's `OpenAPSBoostPlugin` runs it.
public enum BoostTrancheSeam {
    /// On a cycle where the meal engine drove the SMB with the tranche on: a CONFIRMED cycle holds part of `before`
    /// (the dose after the override caps); any other cycle may release the hold within the bounds. The ceiling is
    /// what is left of `min(Boost max IOB, max IOB)` and the confirmed cap after this cycle's dose. With an
    /// `increment` the split is in whole increments and a release is floored to it (a whole hold is already on it,
    /// a release clamped to the ceiling may not be); 0 keeps AAPS's exact amounts.
    public static func apply(
        _ state: inout BoostTrancheState,
        mealState: MealHypothesis,
        hardGateFired: Bool,
        postRescueWindow: Bool,
        nowMs: Double,
        bg: Double,
        before: Double,
        fraction: Double,
        threshold: Double,
        maxIobU: Double,
        iobU: Double,
        confirmedCapU: Double,
        increment: Double
    ) -> BoostTrancheOutcome {
        let heldBefore = state.heldU
        let after: Double
        var note = ""
        var released = false
        if mealState == .confirmed {
            after = state.onConfirm(nowMs: nowMs, bg: bg, sizedDose: before, fraction: fraction, increment: increment)
        } else {
            let release = state.onCycleBounded(
                nowMs: nowMs,
                bg: bg,
                threshold: threshold,
                bounds: ConfirmTranche.ReleaseBounds(
                    inMealState: mealState == .committed,
                    hardGateFired: hardGateFired,
                    postRescueWindow: postRescueWindow,
                    ceilingU: ConfirmTranche.releaseCeiling(
                        cycleDoseU: before, maxIobU: maxIobU, iobU: iobU, confirmedCapU: confirmedCapU
                    )
                )
            )
            note = release.note
            released = release.units > 0
            after = before + (increment > 0 ? BoostCycle.floorToIncrement(release.units, increment) : release.units)
        }
        let action: BoostTrancheOutcome.Action
        var dropped = 0.0
        if mealState == .confirmed {
            action = state.heldU > 0 && after < before ? .held : (state.heldU > 0 ? .waiting : .none)
        } else if note.hasPrefix("dropped") {
            action = .dropped
            dropped = heldBefore
        } else if released {
            action = .released
        } else if heldBefore > 0, state.heldU == 0 {
            action = .withheld
        } else {
            action = state.heldU > 0 ? .waiting : .none
        }
        return BoostTrancheOutcome(
            action: action, before: before, after: after, heldU: state.heldU, droppedU: dropped,
            replacedU: action == .held && heldBefore > 0 ? heldBefore : nil,
            probability: state.probeProbability(bg: bg), note: note, mealState: mealState
        )
    }

    /// Any cycle where the block above did not run (the meal engine did not drive the SMB, or the tranche is off)
    /// drops a hold; nil when there was none.
    public static func dropIfSkipped(_ state: inout BoostTrancheState) -> BoostTrancheOutcome? {
        let held = state.heldU
        guard held > 0 else { return nil }
        state.reset()
        return BoostTrancheOutcome(
            action: .dropped, before: 0, after: 0, heldU: 0, droppedU: held, probability: nil,
            note: "dropped:seam-skipped,\(BoostTrancheState.milli(held))", mealState: nil
        )
    }
}
