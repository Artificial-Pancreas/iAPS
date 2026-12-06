import Foundation
@testable import OrefEngine
import OrefModels
import Testing

// MARK: - The app's JSON coding (`JSONCoding`)

enum OracleJSON {
    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.formatted(fractional))
        }
        return encoder
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            if let date = (try? Date(string, strategy: fractional)) ?? (try? Date(string, strategy: .iso8601)) {
                return date
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid date: \(string)")
        }
        return decoder
    }
}

// MARK: - Inputs

/// Everything profile generation takes; the input of both sides of the comparison.
struct ProfileCase {
    var preferences = Preferences()
    var pumpSettings = PumpSettings(insulinActionCurve: 6, maxBolus: 10, maxBasal: 2)
    var bgTargets = BGTargets(
        units: .mgdL,
        userPreferredUnits: .mgdL,
        targets: [BGTargetEntry(low: 100, high: 110, start: "00:00:00", offset: 0)]
    )
    var basalProfile = [BasalProfileEntry(start: "00:00:00", minutes: 0, rate: 1)]
    var isf = InsulinSensitivities(
        units: .mgdL,
        userPreferredUnits: .mgdL,
        sensitivities: [InsulinSensitivityEntry(sensitivity: 50, offset: 0, start: "00:00:00")]
    )
    var carbRatios = CarbRatios(units: .grams, schedule: [CarbRatioEntry(start: "00:00:00", offset: 0, ratio: 10)])
    var tempTargets: [TempTarget] = []
    var model = "\"Dash\""
    var autotune: Profile?
    var onlyAutotuneBasals = false
    var dynamicVariables = ProfileCase.neutralDynamicVariables
    var settings = OrefSettings()
    /// 2026-06-10 08:00 in New York (EDT)
    var clock = ProfileCase.instant("2026-06-10T08:00:00-04:00")

    static let neutralDynamicVariables = DynamicVariables(
        average_total_data: 0, weightedAverage: 0, weigthPercentage: 1, past2hoursAverage: 0,
        date: Date(timeIntervalSince1970: 1_770_000_000), isEnabled: false, presetActive: false,
        overridePercentage: 100, useOverride: false, duration: 0, unlimited: false, hbt: 160,
        overrideTarget: 0, smbIsOff: false, advancedSettings: false, isfAndCr: true, isf: true, cr: true,
        basal: true, smbIsAlwaysOff: false, start: 0, end: 0, smbMinutes: 30, uamMinutes: 30, maxIOB: 0,
        overrideMaxIOB: false, preset: "", autoISFoverrides: AutoISFsettings(id: "fixed"), aisfOverridden: false
    )

    func swiftProfile(timeZone: TimeZone) throws -> Profile {
        try ProfileGenerator.makeProfile(
            preferences: preferences,
            pumpSettings: pumpSettings,
            bgTargets: bgTargets,
            basalProfile: basalProfile,
            isf: isf,
            carbRatios: carbRatios,
            tempTargets: tempTargets,
            model: model,
            autotune: autotune,
            onlyAutotuneBasals: onlyAutotuneBasals,
            dynamicVariables: dynamicVariables,
            settings: settings,
            clock: clock,
            timeZone: timeZone
        )
    }

    /// The Swift result, after checking that the shipped JavaScript agrees in `zone`: a profile equal within
    /// `Tolerance`, or a failure where Swift throws. Without JavaScriptCore only Swift runs.
    func profile(
        zone: String = ProfileCase.newYork,
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> Profile {
        checkAgainstJavaScript(self, zone: zone, sourceLocation: sourceLocation)
        return try swiftProfile(timeZone: TimeZone(identifier: zone)!)
    }

    /// Swift's error for this input (nil for a profile), after the same check.
    func failure(zone: String = ProfileCase.newYork, sourceLocation: SourceLocation = #_sourceLocation) -> ProfileError? {
        do {
            _ = try profile(zone: zone, sourceLocation: sourceLocation)
            return nil
        } catch {
            return error as? ProfileError
        }
    }

    /// True if a basal rate of this case is one the two implementations round differently by design.
    var hasBasalRoundingEdge: Bool {
        (basalProfile + (autotune?.basalProfile ?? [])).contains { ProfileCaseGenerator.roundsDifferently($0.rate) }
    }

    static let newYork = "America/New_York"

    /// The instant of an ISO-8601 time, e.g. "2026-06-10T08:00:00-04:00".
    static func instant(_ text: String) -> Date {
        try! Date(text, strategy: .iso8601)
    }

    /// The input of `iaps.invoke('profile', …)` as the app encodes it (`PrepareProfileInput`).
    func javaScriptInput() throws -> String {
        let input = Input(
            preferences: preferences,
            pump_settings: pumpSettings,
            bg_targets: bgTargets,
            basal_profile: basalProfile,
            isf: isf,
            carb_ratio: carbRatios,
            temp_targets: tempTargets,
            model: model,
            autotune: autotune,
            freeaps: .init(onlyAutotuneBasals: onlyAutotuneBasals),
            dynamic_variables: dynamicVariables,
            settings: settings,
            clock: clock
        )
        return try String(decoding: OracleJSON.encoder.encode(input), as: UTF8.self)
    }

    private struct Input: Encodable {
        /// The app sends all of its settings here; the JavaScript reads this one.
        struct AppSettings: Encodable {
            let onlyAutotuneBasals: Bool
        }

        let preferences: Preferences
        let pump_settings: PumpSettings
        let bg_targets: BGTargets
        let basal_profile: [BasalProfileEntry]
        let isf: InsulinSensitivities
        let carb_ratio: CarbRatios
        let temp_targets: [TempTarget]
        let model: String
        let autotune: Profile?
        let freeaps: AppSettings
        let dynamic_variables: DynamicVariables
        let settings: OrefSettings
        let clock: Date
    }
}

// MARK: - Comparison

/// When a Swift and a JavaScript value count as the same. The two differ in the last digits, never by a
/// rounding step: 0.5 against 0.501 is a million times the tolerance.
enum Tolerance {
    /// numbers: `|a − b| ≤ relative × max(|a|, |b|)` …
    static let relative = 1E-9
    /// … or `|a − b| ≤ absolute` (for values at or next to zero)
    static let absolute = 1E-12
    /// dates: JavaScript returns `dynamicVariables.date` cut to whole milliseconds
    static let date: TimeInterval = 0.001

    static func equal(_ lhs: Double, _ rhs: Double) -> Bool {
        if lhs == rhs { return true }
        guard lhs.isFinite, rhs.isFinite else { return false }
        return abs(lhs - rhs) <= max(relative * max(abs(lhs), abs(rhs)), absolute)
    }

    static func equal(_ lhs: Decimal, _ rhs: Decimal) -> Bool {
        lhs == rhs || equal(lhs.double, rhs.double)
    }

    static func equal(_ lhs: Date, _ rhs: Date) -> Bool {
        abs(lhs.timeIntervalSince(rhs)) <= date
    }
}

/// Paths, with both values, at which the two differ. `Double`, `Decimal` and `Date` leaves are compared with
/// `Tolerance`, everything else exactly.
func differences(_ lhs: Any, _ rhs: Any, path: String = "") -> [String] {
    func leaf(_ equal: Bool) -> [String] {
        equal ? [] : ["\(path.isEmpty ? "value" : path): swift \(lhs) ≠ js \(rhs)"]
    }
    switch (lhs, rhs) {
    case let (l as Double, r as Double): return leaf(Tolerance.equal(l, r))
    case let (l as Decimal, r as Decimal): return leaf(Tolerance.equal(l, r))
    case let (l as Bool, r as Bool): return leaf(l == r)
    case let (l as Int, r as Int): return leaf(l == r)
    case let (l as String, r as String): return leaf(l == r)
    case let (l as Date, r as Date): return leaf(Tolerance.equal(l, r))
    default: break
    }
    let left = Mirror(reflecting: lhs)
    let right = Mirror(reflecting: rhs)
    guard left.displayStyle == right.displayStyle, left.children.count == right.children.count else {
        // nil against a value, arrays of different lengths, different kinds of value
        return leaf(false)
    }
    switch left.displayStyle {
    case .optional:
        guard let l = left.children.first, let r = right.children.first else { return [] }
        return differences(l.value, r.value, path: path)
    case .collection:
        return zip(left.children, right.children).enumerated().flatMap { index, pair in
            differences(pair.0.value, pair.1.value, path: "\(path)[\(index)]")
        }
    case .struct:
        return zip(left.children, right.children).flatMap { l, r in
            differences(l.value, r.value, path: path.isEmpty ? l.label ?? "?" : "\(path).\(l.label ?? "?")")
        }
    case .enum where left.children.isEmpty:
        return leaf(String(describing: lhs) == String(describing: rhs))
    default:
        return ["\(path): the comparison does not know \(type(of: lhs))"]
    }
}
