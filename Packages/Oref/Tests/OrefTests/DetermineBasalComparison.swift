import Foundation
@testable import OrefCore
@testable import OrefIAPS
import OrefModels

/// How Swift's dosing decision is compared with the bundle's.
enum DetermineBasalComparison {
    /// The bundle's JSON against oref0's answer written as the bundle writes it: every number exactly, dates as
    /// text.
    static let text = JSONComparison(tolerance: .absolute(0), ignoredPaths: [], dateTolerance: 0)

    /// What Swift throws where the bundle reports a script error.
    static func isScriptError(_ error: any Error) -> Bool {
        if let error = error as? IAPSDetermineBasalError { return error == .missingAutosens }
        return error as? DetermineBasalError == .noGlucose
    }

    /// oref0's answer as the bundle's JSON: the keys it has, a number that is not finite as null, `deliverAt`
    /// as ISO 8601 text with milliseconds.
    static func json(_ result: Oref0.DetermineBasalResult) throws -> Data {
        var object: [String: Any] = [:]
        func number(_ value: Double) -> Any {
            value.isFinite ? value : NSNull()
        }
        func put(_ key: String, _ value: Double?) {
            if let value { object[key] = number(value) }
        }
        object["temp"] = result.temp
        put("bg", result.bg)
        object["tick"] = result.tick
        put("eventualBG", result.eventualBG)
        put("insulinReq", result.insulinReq)
        put("reservoir", result.reservoir)
        if let deliverAt = result.deliverAt {
            object["deliverAt"] = Date(millisecondsAsEncoded: deliverAt).formatted(IAPSAlgorithm.isoWithMilliseconds)
        }
        put("sensitivityRatio", result.sensitivityRatio)
        if let predictions = result.predBGs {
            var curves: [String: Any] = ["IOB": predictions.iob.map(number), "ZT": predictions.zt.map(number)]
            curves["COB"] = predictions.cob?.map(number)
            curves["UAM"] = predictions.uam?.map(number)
            object["predBGs"] = curves
        }
        put("COB", result.cob)
        put("IOB", result.iob)
        put("BGI", result.bgi)
        put("deviation", result.deviation)
        put("ISF", result.isf)
        put("CR", result.cr)
        put("target_bg", result.targetBG)
        object["reason"] = result.reason
        put("carbsReq", result.carbsReq)
        put("units", result.units)
        put("rate", result.rate)
        put("duration", result.duration)
        object["error"] = result.error
        return try Data(jsonText(object).utf8)
    }

    /// JSON text with numbers written as JavaScript writes them (shortest digits), so that both sides read
    /// the same digits.
    static func jsonText(_ value: Any) throws -> String {
        switch value {
        case let number as Double:
            return number.javaScriptText
        case let object as [String: Any]:
            return try "{" + object.keys.sorted().map { try jsonText($0) + ":" + jsonText(object[$0]!) }
                .joined(separator: ",") + "}"
        case let array as [Any]:
            return try "[" + array.map(jsonText).joined(separator: ",") + "]"
        case is NSNull:
            return "null"
        default:
            return try String(
                decoding: JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]),
                as: UTF8.self
            )
        }
    }

    /// Fields at which two suggestions differ, with both values; every field exactly.
    static func suggestionDifferences(_ lhs: Suggestion, _ rhs: Suggestion) -> [String] {
        var found: [String] = []
        func check<T: Equatable>(_ name: String, _ left: T, _ right: T) {
            if left != right { found.append("\(name): swift \(String(describing: left)) ≠ js \(String(describing: right))") }
        }
        if lhs.reason != rhs.reason {
            let common = zip(lhs.reason, rhs.reason).prefix { $0 == $1 }.count
            found.append(
                "reason from character \(common): swift \"\(lhs.reason.dropFirst(common).prefix(80))\" ≠ js \"\(rhs.reason.dropFirst(common).prefix(80))\""
            )
        }
        check("units", lhs.units, rhs.units)
        check("insulinReq", lhs.insulinReq, rhs.insulinReq)
        check("eventualBG", lhs.eventualBG, rhs.eventualBG)
        check("sensitivityRatio", lhs.sensitivityRatio, rhs.sensitivityRatio)
        check("rate", lhs.rate, rhs.rate)
        check("duration", lhs.duration, rhs.duration)
        check("iob", lhs.iob, rhs.iob)
        check("cob", lhs.cob, rhs.cob)
        check("predictions.iob", lhs.predictions?.iob, rhs.predictions?.iob)
        check("predictions.zt", lhs.predictions?.zt, rhs.predictions?.zt)
        check("predictions.cob", lhs.predictions?.cob, rhs.predictions?.cob)
        check("predictions.uam", lhs.predictions?.uam, rhs.predictions?.uam)
        check("predictions", lhs.predictions == nil, rhs.predictions == nil)
        check("deliverAt", lhs.deliverAt?.timeIntervalSinceReferenceDate, rhs.deliverAt?.timeIntervalSinceReferenceDate)
        check("carbsReq", lhs.carbsReq, rhs.carbsReq)
        check("temp", lhs.temp, rhs.temp)
        check("bg", lhs.bg, rhs.bg)
        check("reservoir", lhs.reservoir, rhs.reservoir)
        check("timestamp", lhs.timestamp, rhs.timestamp)
        check("recieved", lhs.recieved, rhs.recieved)
        check("targetBG", lhs.targetBG, rhs.targetBG)
        check("error", lhs.error, rhs.error)
        check("bgi", lhs.bgi, rhs.bgi)
        check("deviation", lhs.deviation, rhs.deviation)
        check("isf", lhs.isf, rhs.isf)
        check("cr", lhs.cr, rhs.cr)
        check("iaps", lhs.iaps, rhs.iaps)
        if found.isEmpty, lhs != rhs {
            found.append("the suggestions differ")
        }
        return found
    }

    /// The first line at which two logs differ, and a difference in their length.
    static func logDifferences(_ swift: [String], _ javaScript: [String]) -> [String] {
        var found: [String] = []
        if let index = zip(swift, javaScript).enumerated().first(where: { $0.element.0 != $0.element.1 })?.offset {
            found.append("log line \(index): swift \"\(swift[index])\" ≠ js \"\(javaScript[index])\"")
        }
        if swift.count != javaScript.count {
            let common = min(swift.count, javaScript.count)
            found.append(
                "log: swift \(swift.count) line(s) ≠ js \(javaScript.count); next swift \(swift.dropFirst(common).first ?? "-"), js \(javaScript.dropFirst(common).first ?? "-")"
            )
        }
        return found
    }
}
