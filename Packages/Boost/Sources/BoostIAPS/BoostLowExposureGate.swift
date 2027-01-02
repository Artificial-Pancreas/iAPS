import Foundation

/// AAPS's 14-day time-below-range gate (`OpenAPSBoostV5Plugin.composedFloorTbrAllowed` over
/// `composedFloorAllowedByTbr`): the composed floor, the velocity-budget floor and aggressive early confirm add
/// insulin, so each runs only while, over the last 14 days, under 2.0% of the readings are below 63 mg/dL and
/// under 3.5% below 70. Fail-closed: fewer than 1000 readings, no computation yet, or one too old, is closed.
/// Computed off the dosing path at most hourly and handed to the cycle.
public struct BoostLowExposureGate: Codable, Equatable, Sendable {
    public static let windowDays = 14
    public static let minReadings = 1000
    public static let max63Pct = 2.0
    public static let max70Pct = 3.5
    /// AAPS recomputes it at most hourly.
    public static let refreshInterval: TimeInterval = 3600
    /// A computation older than this no longer opens the gate (the refresh failed or did not run).
    public static let maxAge: TimeInterval = 2 * 3600

    public var computedAt: Date
    /// Readings in the 14 days.
    public var readings: Int
    /// % of the readings; nil with fewer than `minReadings`.
    public var below63Pct: Double?
    public var below70Pct: Double?
    /// Set when the history could not be read.
    public var failure: String?

    public init(computedAt: Date, readings: Int, below63: Int, below70: Int) {
        self.computedAt = computedAt
        self.readings = readings
        if readings >= Self.minReadings {
            below63Pct = 100 * Double(below63) / Double(readings)
            below70Pct = 100 * Double(below70) / Double(readings)
        }
    }

    /// From the 14 days' readings, mg/dL; a value under 1 is counted as a reading but not as low, as AAPS counts.
    public init(computedAt: Date, valuesMgdl: some Sequence<Double>) {
        var n = 0, b63 = 0, b70 = 0
        for v in valuesMgdl {
            n += 1
            if v >= 1, v < 63 { b63 += 1 }
            if v >= 1, v < 70 { b70 += 1 }
        }
        self.init(computedAt: computedAt, readings: n, below63: b63, below70: b70)
    }

    public static func unreadable(at date: Date, _ error: String) -> BoostLowExposureGate {
        var gate = BoostLowExposureGate(computedAt: date, readings: 0, below63: 0, below70: 0)
        gate.failure = error
        return gate
    }

    /// Both shares known and under their limits (strictly).
    public var allows: Bool {
        guard failure == nil, let b63 = below63Pct, let b70 = below70Pct else { return false }
        return b63 < Self.max63Pct && b70 < Self.max70Pct
    }

    /// Whether the gate is open at `now`: it allows, and the computation is recent enough.
    public func isOpen(at now: Date) -> Bool {
        allows && now.timeIntervalSince(computedAt) <= Self.maxAge
    }

    public func isStale(at now: Date) -> Bool {
        now.timeIntervalSince(computedAt) >= Self.refreshInterval || now < computedAt
    }

    /// "open (below 63: 0.8%, below 70: 2.1%)", "closed: below 70 is 4.2% (3.5% or more)".
    public func status(at now: Date) -> String {
        if let failure { return "closed: could not read the glucose history (\(failure))" }
        guard let b63 = below63Pct, let b70 = below70Pct else {
            return "closed: \(readings) readings in \(Self.windowDays) days, \(Self.minReadings) needed"
        }
        let shares = "below 63: \(Self.pct(b63)), below 70: \(Self.pct(b70))"
        if !allows {
            var why: [String] = []
            if b63 >= Self.max63Pct { why.append("below 63 is \(Self.pct(b63)) (\(Self.pct(Self.max63Pct)) or more)") }
            if b70 >= Self.max70Pct { why.append("below 70 is \(Self.pct(b70)) (\(Self.pct(Self.max70Pct)) or more)") }
            return "closed: " + why.joined(separator: ", ")
        }
        if now.timeIntervalSince(computedAt) > Self.maxAge { return "closed: computed over 2 h ago (\(shares))" }
        return "open (\(shares))"
    }

    static func pct(_ x: Double) -> String { String(format: "%.1f%%", x) }

    /// Whether a setting reads the gate, so the 14-day read is needed.
    public static func isNeeded(_ s: BoostSettings) -> Bool {
        (s.enabled || s.logOnly) && (s.v6ComposedFloor || s.v6VelocityBudgetFloor || s.v6AggressiveEarlyConfirm)
    }

    /// What the gate lets the engine have this cycle; `gate` nil (not computed) is closed.
    public struct Effect: Equatable, Sendable {
        public var composedFloor: Bool
        public var velocityBudgetFloor: Bool
        public var aggressiveEarlyConfirm: Bool
        public var open: Bool
        /// For the reason and the record; nil when no setting reads the gate.
        public var status: String?

        /// Everything off: no gate.
        public static let closed = Effect(
            composedFloor: false, velocityBudgetFloor: false, aggressiveEarlyConfirm: false, open: false, status: nil
        )
    }

    public static func effect(_ gate: BoostLowExposureGate?, settings s: BoostSettings, now: Date) -> Effect {
        let open = gate?.isOpen(at: now) ?? false
        let reads = s.v6ComposedFloor || s.v6VelocityBudgetFloor || s.v6AggressiveEarlyConfirm
        return Effect(
            composedFloor: s.v6ComposedFloor && open,
            velocityBudgetFloor: s.v6VelocityBudgetFloor && open,
            aggressiveEarlyConfirm: s.v6AggressiveEarlyConfirm && open,
            open: open,
            status: reads ? (gate?.status(at: now) ?? "closed: not computed yet") : nil
        )
    }
}
