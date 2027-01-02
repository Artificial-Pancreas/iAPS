import Foundation
import OrefCore

extension IAPSAlgorithm {
    /// `value` as the app reads it back after sending it to JavaScript and receiving it unchanged: encoded
    /// with dates as ISO 8601 text with milliseconds, every number read as a `Double` and written with its
    /// shortest digits (a `Decimal` of more digits comes back as its double's: `0.07000000000000001024` as
    /// `0.07`; `-0` as `0`), then decoded.
    static func javaScriptRoundTrip<Value: Codable>(_ value: Value) throws -> Value {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.formatted(isoWithMilliseconds))
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            if let date = (try? Date(text, strategy: isoWithMilliseconds)) ?? (try? Date(text, strategy: .iso8601)) {
                return date
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid date: \(text)")
        }
        let text = try String(decoding: encoder.encode(value), as: UTF8.self)
        return try decoder.decode(Value.self, from: Data(javaScriptNumbers(text).utf8))
    }

    /// JSON text with every number written as JavaScript writes the double it reads.
    static func javaScriptNumbers(_ json: String) -> String {
        var output = ""
        output.reserveCapacity(json.utf8.count)
        var number = ""
        var inString = false
        var escaped = false
        func flushNumber() {
            guard !number.isEmpty else { return }
            output += Double(number).map(\.javaScriptText) ?? number
            number = ""
        }
        for character in json {
            if inString {
                output.append(character)
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                }
            } else if character.isASCII, character.isNumber || "-".contains(character) ||
                !number.isEmpty && "+.eE".contains(character)
            {
                number.append(character)
            } else {
                flushNumber()
                if character == "\"" { inString = true }
                output.append(character)
            }
        }
        flushNumber()
        return output
    }
}
