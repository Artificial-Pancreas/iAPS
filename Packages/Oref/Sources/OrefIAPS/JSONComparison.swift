import Foundation

/// One place where two JSON documents differ.
public struct JSONDifference: Equatable, Sendable, CustomStringConvertible {
    /// `basalprofile[2].rate`; `$` for the root.
    public let path: String
    public let lhs: String
    public let rhs: String

    public init(path: String, lhs: String, rhs: String) {
        self.path = path
        self.lhs = lhs
        self.rhs = rhs
    }

    public var description: String {
        "\(path): \(lhs) ≠ \(rhs)"
    }
}

/// Compares two JSON documents value by value.
///
/// Objects by key (a missing key equals an explicit `null`), arrays by index (a length difference is one
/// difference, the common prefix is still compared), numbers within a tolerance, booleans apart from numbers,
/// strings exactly, except that two ISO-8601 timestamps are equal within `dateTolerance`.
///
/// A path pattern is a path, with `*` in place of an array index for every index: `basalprofile[*].rate`.
public struct JSONComparison: Sendable {
    /// Numbers are equal when `|a − b| ≤ max(relative × max(|a|, |b|), absolute)`.
    public struct Tolerance: Equatable, Sendable {
        public var relative: Double
        public var absolute: Double

        public init(relative: Double = 1E-9, absolute: Double = 1E-12) {
            self.relative = relative
            self.absolute = absolute
        }

        public static let `default` = Tolerance()

        public static func absolute(_ value: Double) -> Tolerance {
            Tolerance(relative: 0, absolute: value)
        }

        public func equal(_ lhs: Double, _ rhs: Double) -> Bool {
            if lhs == rhs { return true }
            guard lhs.isFinite, rhs.isFinite else { return false }
            return abs(lhs - rhs) <= max(relative * max(abs(lhs), abs(rhs)), absolute)
        }
    }

    public static let missing = "<missing>"

    public var tolerance: Tolerance
    /// Path pattern → the tolerance for numbers there.
    public var pathTolerances: [String: Tolerance]
    /// Path patterns left out, with everything below them.
    public var ignoredPaths: Set<String>
    /// Seconds two `yyyy-MM-ddTHH:mm:ss[.SSS](Z|±HH:mm)` strings may differ by (a JSON round trip drifts
    /// sub-second dates by 1–2 ms); 0 compares them as strings.
    public var dateTolerance: TimeInterval

    public init(
        tolerance: Tolerance = .default,
        pathTolerances: [String: Tolerance] = [:],
        ignoredPaths: Set<String> = [],
        dateTolerance: TimeInterval = 0.002
    ) {
        self.tolerance = tolerance
        self.pathTolerances = pathTolerances
        self.ignoredPaths = ignoredPaths
        self.dateTolerance = dateTolerance
    }

    public func differences(_ lhs: Data, _ rhs: Data) throws -> [JSONDifference] {
        let left = try JSONSerialization.jsonObject(with: lhs, options: [.fragmentsAllowed])
        let right = try JSONSerialization.jsonObject(with: rhs, options: [.fragmentsAllowed])
        var result: [JSONDifference] = []
        compare(left, right, at: Path(), into: &result)
        return result
    }

    public func differences(
        _ lhs: some Encodable,
        _ rhs: some Encodable,
        encoder: JSONEncoder
    ) throws -> [JSONDifference] {
        try differences(encoder.encode(lhs), encoder.encode(rhs))
    }

    // MARK: - Walk

    private struct Path {
        var exact = ""
        /// the same path with `*` for every array index
        var pattern = ""

        func key(_ key: String) -> Path {
            Path(
                exact: exact.isEmpty ? key : "\(exact).\(key)",
                pattern: pattern.isEmpty ? key : "\(pattern).\(key)"
            )
        }

        func index(_ index: Int) -> Path {
            Path(exact: "\(exact)[\(index)]", pattern: "\(pattern)[*]")
        }

        var display: String { exact.isEmpty ? "$" : exact }
    }

    private func compare(_ lhs: Any?, _ rhs: Any?, at path: Path, into result: inout [JSONDifference]) {
        if ignoredPaths.contains(path.exact) || ignoredPaths.contains(path.pattern) { return }

        let left = Self.kind(lhs)
        let right = Self.kind(rhs)

        switch (left, right) {
        case (.null, .null):
            return
        case let (.object(l), .object(r)):
            for key in Set(l.keys).union(r.keys).sorted() {
                compare(l[key], r[key], at: path.key(key), into: &result)
            }
        case let (.array(l), .array(r)):
            if l.count != r.count {
                result.append(JSONDifference(
                    path: path.display,
                    lhs: "\(l.count) element(s)",
                    rhs: "\(r.count) element(s)"
                ))
            }
            for index in 0 ..< min(l.count, r.count) {
                compare(l[index], r[index], at: path.index(index), into: &result)
            }
        case let (.number(l), .number(r)):
            let tolerance = pathTolerances[path.exact] ?? pathTolerances[path.pattern] ?? tolerance
            if !tolerance.equal(l.doubleValue, r.doubleValue) {
                append(lhs, rhs, at: path, into: &result)
            }
        case let (.bool(l), .bool(r)):
            if l != r { append(lhs, rhs, at: path, into: &result) }
        case let (.string(l), .string(r)):
            if l != r, !datesEqual(l, r) { append(lhs, rhs, at: path, into: &result) }
        default:
            append(lhs, rhs, at: path, into: &result)
        }
    }

    private func append(_ lhs: Any?, _ rhs: Any?, at path: Path, into result: inout [JSONDifference]) {
        result.append(JSONDifference(path: path.display, lhs: Self.text(lhs), rhs: Self.text(rhs)))
    }

    // MARK: - Dates

    private func datesEqual(_ lhs: String, _ rhs: String) -> Bool {
        guard dateTolerance > 0, let left = Self.date(lhs), let right = Self.date(rhs) else { return false }
        // whole milliseconds, so 309 vs 311 ms is not pushed over 2 ms by the doubles' error
        func milliseconds(_ date: Date) -> Double { (date.timeIntervalSince1970 * 1000).rounded() }
        return abs(milliseconds(left) - milliseconds(right)) <= (dateTolerance * 1000).rounded()
    }

    /// `yyyy-MM-ddTHH:mm:ss[.SSS](Z|±HH:mm)`, nil for any other string.
    private static func date(_ string: String) -> Date? {
        let utf8 = string.utf8
        guard (20 ... 40).contains(utf8.count), utf8.dropFirst(10).first == UInt8(ascii: "T") else { return nil }
        // wholeMatch: `parse` ignores trailing text; the second style for Foundation that wants the fraction
        return string.wholeMatch(of: Date.ISO8601FormatStyle(includingFractionalSeconds: true))?.output
            ?? string.wholeMatch(of: Date.ISO8601FormatStyle())?.output
    }

    // MARK: - Values

    private enum Kind {
        case null
        case bool(Bool)
        case number(NSNumber)
        case string(String)
        case array([Any])
        case object([String: Any])
        case unknown
    }

    private static func kind(_ value: Any?) -> Kind {
        switch value {
        case nil,
             is NSNull:
            return .null
        case let number as NSNumber:
            // JSONSerialization gives true/false as the CFBoolean singletons; a number 1 is not one
            return CFGetTypeID(number) == CFBooleanGetTypeID() ? .bool(number.boolValue) : .number(number)
        case let string as String:
            return .string(string)
        case let array as [Any]:
            return .array(array)
        case let object as [String: Any]:
            return .object(object)
        default:
            return .unknown
        }
    }

    private static let maxTextLength = 120

    private static func text(_ value: Any?) -> String {
        guard let value else { return missing }
        let text: String
        switch kind(value) {
        case .null:
            text = "null"
        case let .bool(bool):
            text = bool ? "true" : "false"
        case let .number(number):
            // shortest digits of the double (`stringValue` gives 0.07000000000000001 for 0.07)
            let digits = number.doubleValue.description
            text = digits.hasSuffix(".0") ? String(digits.dropLast(2)) : digits
        case let .string(string):
            text = "\"\(string)\""
        case .array,
             .object:
            let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
            text = data.flatMap { String(data: $0, encoding: .utf8) } ?? String(describing: value)
        case .unknown:
            text = String(describing: value)
        }
        return text.count > maxTextLength ? text.prefix(maxTextLength) + "…" : text
    }
}
