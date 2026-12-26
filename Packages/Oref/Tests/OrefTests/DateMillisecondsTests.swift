import Foundation
@testable import OrefCore
import Testing
#if canImport(JavaScriptCore)
    import JavaScriptCore
#endif

/// `Date.millisecondsAsEncoded` against the text the app's JSON encoder writes for the date.
@Suite struct DateMillisecondsTests {
    /// Milliseconds since 1970 of "2026-06-10T12:00:00.003Z", by arithmetic on its digits.
    static func milliseconds(ofText text: String) throws -> Double {
        let bytes = Array(text.utf8)
        try #require(
            bytes
                .count == 24 && bytes[10] == UInt8(ascii: "T") && bytes[19] == UInt8(ascii: ".") && bytes[23] == UInt8(ascii: "Z")
        )
        func number(_ range: Range<Int>) -> Int {
            bytes[range].reduce(0) { $0 * 10 + Int($1) - 48 }
        }
        // days from civil (proleptic Gregorian), with the year starting in March
        let month = number(5 ..< 7)
        let year = number(0 ..< 4) - (month <= 2 ? 1 : 0)
        let era = year / 400
        let yearOfEra = year - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + number(8 ..< 10) - 1
        let days = era * 146_097 + yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear - 719_468
        let seconds = days * 86400 + number(11 ..< 13) * 3600 + number(14 ..< 16) * 60 + number(17 ..< 19)
        return Double(seconds * 1000 + number(20 ..< 23))
    }

    /// The dates as the app's encoder writes them.
    static func encoded(_ dates: [Date]) throws -> [String] {
        try JSONDecoder().decode([String].self, from: OracleJSON.encoder.encode(dates))
    }

    static func decoded(_ texts: [String]) throws -> [Date] {
        try OracleJSON.decoder.decode([Date].self, from: JSONEncoder().encode(texts))
    }

    /// Number of dates checked.
    @discardableResult static func expectHelperMatchesEncoder(
        _ dates: [Date],
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> Int {
        var mismatches = 0
        for start in stride(from: 0, to: dates.count, by: 20000) {
            let batch = Array(dates[start ..< min(start + 20000, dates.count)])
            for (date, text) in zip(batch, try encoded(batch))
                where try date.millisecondsAsEncoded != milliseconds(ofText: text)
            {
                mismatches += 1
                if mismatches <= 5 {
                    Issue.record(
                        "\(date.timeIntervalSinceReferenceDate) is written as \(text), the helper gives \(date.millisecondsAsEncoded)",
                        sourceLocation: sourceLocation
                    )
                }
            }
        }
        #expect(mismatches == 0, sourceLocation: sourceLocation)
        return dates.count
    }

    static let year2020 = 1_577_836_800.0
    static let year2036 = 2_082_758_400.0

    @Test func textParser() throws {
        #expect(try Self.milliseconds(ofText: "1970-01-01T00:00:00.000Z") == 0)
        #expect(try Self.milliseconds(ofText: "2026-01-01T00:00:00.250Z") == 1_767_225_600_250)
        #expect(try Self.milliseconds(ofText: "2028-02-29T23:59:59.999Z") == 1_835_481_599_999)
    }

    @Test func knownExample() throws {
        let date = try Self.decoded(["2026-06-10T12:00:00.004Z"])[0]
        #expect(try Self.encoded([date]) == ["2026-06-10T12:00:00.003Z"])
        #expect(date.millisecondsAsEncoded == 1_781_092_800_003)
        #expect((date.timeIntervalSince1970 * 1000).rounded(.down) == 1_781_092_800_004)
    }

    @Test func randomInstants() throws {
        var rng = SeededGenerator(seed: 2026)
        let dates = (0 ..< 300_000).map { _ in
            Date(timeIntervalSince1970: Double.random(in: Self.year2020 ..< Self.year2036, using: &rng))
        }
        try Self.expectHelperMatchesEncoder(dates)
    }

    /// Every millisecond of a few seconds, as text, and what the app reads back from it.
    @Test func datesDecodedFromMillisecondText() throws {
        var texts: [String] = []
        for second in [
            "2020-01-01T00:00:00",
            "2026-06-10T12:00:00",
            "2028-02-29T23:59:59",
            "2034-01-09T23:59:59",
            "2035-12-31T23:59:58"
        ] {
            for millisecond in 0 ..< 1000 {
                texts.append(second + String(format: ".%03dZ", millisecond))
            }
        }
        let dates = try Self.decoded(texts)
        try Self.expectHelperMatchesEncoder(dates)
        // text → date → text does not always give the text back; the helper follows the second text
        let rewritten = try Self.encoded(dates)
        let changed = zip(texts, rewritten).count(where: { $0 != $1 })
        #expect(changed > 0)
        for (date, text) in zip(dates, texts) {
            let difference = try Self.milliseconds(ofText: text) - date.millisecondsAsEncoded
            #expect(difference == 0 || difference == 1, "\(text)")
        }
    }

    @Test func wholeSecondsAndSubMillisecondOffsets() throws {
        var rng = SeededGenerator(seed: 11)
        var dates: [Date] = []
        for _ in 0 ..< 20000 {
            let second = Double(Int.random(in: Int(Self.year2020) ..< Int(Self.year2036), using: &rng))
            dates.append(Date(timeIntervalSince1970: second))
            dates.append(Date(timeIntervalSince1970: second + Double.random(in: 0 ..< 0.001, using: &rng)))
            dates
                .append(Date(
                    timeIntervalSince1970: second + rng
                        .pick([0.0000001, 0.0000005, 0.00001, 0.0004, 0.0005, 0.000999, 0.0009999])
                ))
        }
        try Self.expectHelperMatchesEncoder(dates)
    }

    /// The doubles next to whole seconds and whole milliseconds, counted from 1970 and from 2001.
    @Test func instantsNextToSecondAndMillisecondBoundaries() throws {
        var rng = SeededGenerator(seed: 12)
        var dates: [Date] = []
        for _ in 0 ..< 20000 {
            let second = Double(Int.random(in: Int(Self.year2020) ..< Int(Self.year2036), using: &rng))
            let millisecond = Double(Int.random(in: 0 ..< 1000, using: &rng)) / 1000
            for boundary in [second, second + millisecond] {
                var above = boundary
                var below = boundary
                var aboveSince2001 = Date(timeIntervalSince1970: boundary).timeIntervalSinceReferenceDate
                var belowSince2001 = aboveSince2001
                for _ in 0 ..< 3 {
                    above = above.nextUp
                    below = below.nextDown
                    aboveSince2001 = aboveSince2001.nextUp
                    belowSince2001 = belowSince2001.nextDown
                    dates.append(Date(timeIntervalSince1970: above))
                    dates.append(Date(timeIntervalSince1970: below))
                    dates.append(Date(timeIntervalSinceReferenceDate: aboveSince2001))
                    dates.append(Date(timeIntervalSinceReferenceDate: belowSince2001))
                }
                dates.append(Date(timeIntervalSince1970: boundary + rng.pick([-0.000001, 0.000001, -0.0000003, 0.0000003])))
            }
        }
        #expect(try Self.expectHelperMatchesEncoder(dates) == 20000 * 26)
    }

    /// `Date(millisecondsAsEncoded:)` gives a date that carries exactly those milliseconds, in the helper
    /// and in the encoder's text.
    @Test func dateOfMillisecondsCarriesThem() throws {
        var rng = SeededGenerator(seed: 17)
        var milliseconds = (0 ..< 20000).map { _ in
            (Double.random(in: Self.year2020 ..< Self.year2036, using: &rng) * 1000).rounded(.down)
        }
        // every millisecond of a second, and of the second before 2001
        milliseconds += (0 ..< 1000).map { 1_781_092_800_000 + Double($0) }
        milliseconds += (0 ..< 1000).map { 978_307_199_000 + Double($0) }
        let dates = milliseconds.map { Date(millisecondsAsEncoded: $0) }
        #expect(dates.map(\.millisecondsAsEncoded) == milliseconds)
        #expect(try Self.encoded(dates).map { try Self.milliseconds(ofText: $0) } == milliseconds)
        // a fraction of a millisecond is cut
        #expect(Date(millisecondsAsEncoded: 1_781_092_800_123.75).millisecondsAsEncoded == 1_781_092_800_123)
    }

    #if canImport(JavaScriptCore)
        /// JavaScript's reading of the encoded text is the helper's value.
        @Test func javaScriptParsesTheEncodedTextToTheSameMilliseconds() throws {
            let context = try #require(JSContext())
            let parse = try #require(
                context
                    .evaluateScript("(function (texts) { return texts.map(function (t) { return new Date(t).getTime(); }); })")
            )
            var rng = SeededGenerator(seed: 13)
            var dates = (0 ..< 5000).map { _ in
                Date(timeIntervalSince1970: Double.random(in: Self.year2020 ..< Self.year2036, using: &rng))
            }
            dates += try Self.decoded((0 ..< 1000).map { String(format: "2026-06-10T12:00:00.%03dZ", $0) })
            let parsed = try #require(parse.call(withArguments: [try Self.encoded(dates)]).toArray() as? [Double])
            #expect(parsed == dates.map(\.millisecondsAsEncoded))
        }
    #endif
}
