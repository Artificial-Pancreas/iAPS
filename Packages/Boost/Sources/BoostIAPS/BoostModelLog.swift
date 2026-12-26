import BoostCore
import Foundation

/// A bundled model as the model log names it. The bundle has no version metadata, so the identity is the
/// resource name, the tree and feature counts and a fingerprint of the trees (FNV-1a over the feature names
/// and every node), which changes with any change to the model.
public struct BoostModelIdentity: Equatable, Sendable {
    public var name: String
    public var trees: Int
    public var featureNames: [String]
    public var fingerprint: String

    init(_ which: BoostBundledModel, _ model: BoostTreeModel) {
        name = which.rawValue
        trees = model.trees.count
        featureNames = model.featureNames
        fingerprint = Self.fingerprint(model)
    }

    static func fingerprint(_ model: BoostTreeModel) -> String {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        func mix(_ value: UInt64) {
            var v = value
            for _ in 0 ..< 8 {
                hash = (hash ^ (v & 0xFF)) &* 0x0000_0100_0000_01B3
                v >>= 8
            }
        }
        for name in model.featureNames {
            for byte in name.utf8 { mix(UInt64(byte)) }
            mix(0)
        }
        func walk(_ node: BoostTreeModel.Node) {
            switch node {
            case let .leaf(value):
                mix(1)
                mix(value.bitPattern)
            case let .split(feature, threshold, left, right):
                mix(2)
                mix(UInt64(bitPattern: Int64(feature)))
                mix(threshold.bitPattern)
                walk(left)
                walk(right)
            }
        }
        model.trees.forEach(walk)
        return String(hash, radix: 16)
    }

    /// The bundled models; nil for one that did not load.
    public static var bundled: (hypo: BoostModelIdentity?, meal: BoostModelIdentity?) {
        (BoostModelCache.shared.identity(.hypoRisk), BoostModelCache.shared.identity(.mealLikelihood))
    }
}

/// The two models' inputs and scores in one cycle, exactly as scored, and what V1 and V6 made of the scores.
public struct BoostModelReadout: Equatable, Sendable {
    public struct Model: Equatable, Sendable {
        /// In the model's feature order.
        public var vector: [Double]?
        public var score: Double?
        /// Why there is no vector or score.
        public var unavailable: String?

        public init(vector: [Double]? = nil, score: Double? = nil, unavailable: String? = nil) {
            self.vector = vector
            self.score = score
            self.unavailable = unavailable
        }
    }

    public var hypo: Model
    public var meal: Model
    /// V1's SMB scale from the hypo score (1 at or below 0.3).
    public var v1RiskScale: Double?
    /// The hypo score was above 0.6, so V1's boost tiers were off.
    public var v1TierDowngrade: Bool
    /// What released V1's pre-UAM hold ("meal_model", "delta_accl", "bg_threshold"); nil when it was not
    /// released or did not apply.
    public var v1G3ReleasedBy: String?
    /// V6's aggression budget scale from the hypo score.
    public var v6HypoScale: Double
    /// V6's scale from the hypo model re-scored at the IOB after the dose.
    public var v6PostActionScale: Double
    /// The meal score's term in V6's meal signal score.
    public var v6MealTerm: Double
    /// V6 renormalised its weights without the meal score.
    public var v6MlRenormalized: Bool

    public static let none = BoostModelReadout(
        hypo: .init(unavailable: "no decision"), meal: .init(unavailable: "no decision"), v1RiskScale: nil,
        v1TierDowngrade: false, v1G3ReleasedBy: nil, v6HypoScale: 1, v6PostActionScale: 1, v6MealTerm: 0,
        v6MlRenormalized: false
    )
}

/// The model log: one CSV line per loop cycle with a Boost decision, in one file per local day, kept 120 days.
/// Each file starts with a header naming the models and the columns; a new header follows whenever the models
/// change. Readers skip comment lines and lines whose field count does not match the columns (a truncated
/// last line). Glucose in mg/dL; time in Unix seconds with the local UTC offset in minutes.
public enum BoostModelLog {
    public static let directory = "boost/model_log"
    public static let keepDays = 120
    public static let fileExtension = "csv"
    static let marker = "# iAPS Boost model log"

    public struct Entry: Sendable {
        public var record: BoostDecisionRecord
        public var model: BoostModelReadout
        public var timeZone: TimeZone

        public init(record: BoostDecisionRecord, model: BoostModelReadout, timeZone: TimeZone) {
            self.record = record
            self.model = model
            self.timeZone = timeZone
        }
    }

    static let leadingColumns = [
        "time", "utc_offset_min", "mode", "smb", "rate", "duration", "boost_smb", "boost_rate", "boost_duration",
        "glucose", "delta", "iob", "cob", "eventual_bg", "target", "isf", "insulin_req", "tier", "meal_state", "blocked",
        "hypo_score", "hypo_status", "meal_score", "meal_status", "v1_risk_scale", "v1_tier_downgrade",
        "v1_g3_released_by", "v6_hypo_scale", "v6_post_action_scale", "v6_meal_term", "v6_ml_renormalized"
    ]

    /// The columns for these models: the leading ones, then the hypo model's features (`h_`) and the meal
    /// model's (`m_`) in each model's order.
    public static func columns(hypo: BoostModelIdentity?, meal: BoostModelIdentity?) -> [String] {
        leadingColumns + (hypo?.featureNames ?? []).map { "h_" + $0 } + (meal?.featureNames ?? []).map { "m_" + $0 }
    }

    public static func header(hypo: BoostModelIdentity?, meal: BoostModelIdentity?) -> String {
        func describe(_ label: String, _ m: BoostModelIdentity?) -> String {
            guard let m else { return "# \(label): not loaded" }
            return "# \(label): \(m.name), \(m.trees) trees, \(m.featureNames.count) features, fingerprint \(m.fingerprint)"
        }
        return [
            marker,
            describe("hypo model", hypo),
            describe("meal model", meal),
            "# mode: d = Boost dosing, l = log only, s = stood down (Auto ISF); smb, rate, duration = enacted; boost_* = Boost's own when it did not dose",
            "# glucose mg/dL; time Unix seconds; vectors as scored, 4 decimals, nan where the model saw NaN; scores 6 decimals; an empty vector has its reason in *_status",
            columns(hypo: hypo, meal: meal).joined(separator: ",")
        ].joined(separator: "\n") + "\n"
    }

    /// One line, without the newline. `hypoCount` and `mealCount` are the header's feature counts: a vector
    /// that does not fit them is left empty with its reason.
    public static func line(_ entry: Entry, hypoCount: Int, mealCount: Int) -> String {
        let r = entry.record
        let m = entry.model
        let boost = r.boostWouldHave
        var hypoStatus = m.hypo.unavailable
        var mealStatus = m.meal.unavailable
        let hypo = fitted(m.hypo.vector, hypoCount, &hypoStatus)
        let meal = fitted(m.meal.vector, mealCount, &mealStatus)
        var fields: [String] = [
            String(r.time),
            String(entry.timeZone.secondsFromGMT(for: r.date) / 60),
            r.mode.rawValue,
            num(r.enactedDose?.units, 3), num(r.enactedDose?.rate, 3), r.enactedDose?.duration.map(String.init) ?? "",
            num(boost?.units, 3), num(boost?.rate, 3), boost?.duration.map(String.init) ?? "",
            num(r.glucose, 1), num(r.delta, 1), num(r.iob, 3), num(r.cob, 1), num(r.eventualBG, 1), num(r.target, 1),
            num(r.isf, 1), num(r.insulinReq, 3),
            text(r.tier), text(r.v6State), text(r.blockedReason),
            num(m.hypo.score, 6), text(hypoStatus), num(m.meal.score, 6), text(mealStatus),
            num(m.v1RiskScale, 3), m.v1TierDowngrade ? "1" : "0", text(m.v1G3ReleasedBy),
            num(m.v6HypoScale, 3), num(m.v6PostActionScale, 3), num(m.v6MealTerm, 4), m.v6MlRenormalized ? "1" : "0"
        ]
        fields += hypo.map { num($0, 4) }
        fields += meal.map { num($0, 4) }
        return fields.joined(separator: ",")
    }

    private static func fitted(_ vector: [Double]?, _ count: Int, _ status: inout String?) -> [Double?] {
        guard let vector else { return Array(repeating: nil, count: count) }
        guard vector.count == count else {
            status = "vector of \(vector.count) values does not fit the header's \(count)"
            return Array(repeating: nil, count: count)
        }
        return vector
    }

    /// Fixed decimals, trailing zeros dropped; empty for nil, "nan" / "inf" / "-inf" as the value was.
    static func num(_ x: Double?, _ places: Int) -> String {
        guard let x else { return "" }
        guard x.isFinite else { return x.isNaN ? "nan" : (x > 0 ? "inf" : "-inf") }
        var s = String(format: "%.\(places)f", x)
        if s.contains(".") {
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
        }
        return s == "-0" ? "0" : s
    }

    private static func text(_ s: String?) -> String {
        (s ?? "").replacingOccurrences(of: ",", with: ";").replacingOccurrences(of: "\n", with: " ")
    }

    /// The rows of a file: each a column → value map, under the header in force at that point. Comment lines,
    /// rows before any header and rows with the wrong number of fields are skipped.
    public static func rows(_ text: String) -> [[String: String]] {
        var columns: [String]?
        var rows: [[String: String]] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.hasPrefix("#") { continue }
            let fields = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            if fields.first == "time" {
                columns = fields
                continue
            }
            guard let columns, fields.count == columns.count else { continue }
            rows.append(Dictionary(uniqueKeysWithValues: zip(columns, fields)))
        }
        return rows
    }

    /// The cycles Boost dosed (mode d) in a file, with whether the meal state was CONFIRMED: the tranche threshold's
    /// cycle stream, as AAPS reads it from the cycles on which V6 was the doser. Rows are skipped as `rows` skips them.
    public static func dosingCycles(_ text: String) -> [(ms: Double, confirmed: Bool)] {
        var index: (time: Int, mode: Int, state: Int, count: Int)?
        var out: [(ms: Double, confirmed: Bool)] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.hasPrefix("#") { continue }
            let fields = line.split(separator: ",", omittingEmptySubsequences: false)
            if fields.first == "time" {
                if let t = fields.firstIndex(of: "time"), let m = fields.firstIndex(of: "mode"),
                   let st = fields.firstIndex(of: "meal_state")
                {
                    index = (t, m, st, fields.count)
                } else {
                    index = nil
                }
                continue
            }
            guard let index, fields.count == index.count, fields[index.mode] == "d",
                  let seconds = Double(fields[index.time]) else { continue }
            out.append((seconds * 1000, fields[index.state] == "CONFIRMED"))
        }
        return out
    }

    /// The header block last written to a file, to tell whether the models changed since.
    public static func lastHeader(_ text: String) -> String? {
        guard let start = text.range(of: marker, options: .backwards) else { return nil }
        let rest = text[start.lowerBound...]
        guard let columnsLine = rest.range(of: "\ntime,"),
              let end = rest[columnsLine.upperBound...].firstIndex(of: "\n") else { return nil }
        return String(rest[..<rest.index(after: end)])
    }

    /// Rows in a file without parsing it: lines with as many fields as the column row above them (comments,
    /// column rows and torn lines are not rows).
    public static func rowCount(_ data: Data) -> Int {
        let hash = UInt8(ascii: "#"), t = UInt8(ascii: "t"), comma = UInt8(ascii: ","), newline = UInt8(ascii: "\n")
        var count = 0
        var columnCommas: Int?
        var first: UInt8?
        var commas = 0
        for byte in data {
            if first == nil { first = byte }
            if byte == comma { commas += 1 }
            guard byte == newline else { continue }
            if first == t {
                columnCommas = commas
            } else if first != hash, first != newline, commas == columnCommas {
                count += 1
            }
            first = nil
            commas = 0
        }
        return count
    }

    /// "2026-12-10.csv": the local day of `date`.
    public static func fileName(for date: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d.%@", c.year ?? 0, c.month ?? 0, c.day ?? 0, fileExtension)
    }

    /// The day files to delete: older than `keepDays` before the day of `now`. Other files are left alone.
    public static func expired(_ names: [String], now: Date, timeZone: TimeZone) -> [String] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let oldest = calendar.date(byAdding: .day, value: -keepDays, to: calendar.startOfDay(for: now)) else {
            return []
        }
        let cutoff = fileName(for: oldest, timeZone: timeZone)
        // the names sort as their days do
        return names.filter { isDayFile($0) && $0 < cutoff }
    }

    /// The day files from `days` days before the day of `now` on, oldest first.
    public static func recent(_ names: [String], days: Int, now: Date, timeZone: TimeZone) -> [String] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let oldest = calendar.date(byAdding: .day, value: -days, to: calendar.startOfDay(for: now)) else { return [] }
        let cutoff = fileName(for: oldest, timeZone: timeZone)
        return names.filter { isDayFile($0) && $0 >= cutoff }.sorted()
    }

    public static func isDayFile(_ name: String) -> Bool {
        name.count == 14 && name.hasSuffix("." + fileExtension) && name.prefix(10).allSatisfy { $0.isNumber || $0 == "-" }
    }
}
