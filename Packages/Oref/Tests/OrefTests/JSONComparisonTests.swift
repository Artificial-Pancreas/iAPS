import Foundation
import OrefEngine
import Testing

@Suite struct JSONComparisonTests {
    private func diff(
        _ lhs: String,
        _ rhs: String,
        _ comparison: JSONComparison = JSONComparison()
    ) throws -> [JSONDifference] {
        try comparison.differences(Data(lhs.utf8), Data(rhs.utf8))
    }

    private func paths(
        _ lhs: String,
        _ rhs: String,
        _ comparison: JSONComparison = JSONComparison()
    ) throws -> [String] {
        try diff(lhs, rhs, comparison).map(\.path)
    }

    @Test func identicalDocuments() throws {
        let json = #"{"a":1,"b":[1,2,{"c":"x","d":null}],"e":true,"f":{"g":1.5}}"#
        #expect(try diff(json, json).isEmpty)
    }

    @Test func keyOrderDoesNotMatter() throws {
        #expect(try diff(#"{"a":1,"b":{"x":1,"y":2}}"#, #"{"b":{"y":2,"x":1},"a":1}"#).isEmpty)
    }

    @Test func nestedDifferencesCarryPathAndBothValues() throws {
        let result = try diff(
            #"{"a":{"b":[{"c":1},{"c":2,"s":"x"}]},"z":1}"#,
            #"{"a":{"b":[{"c":1},{"c":3,"s":"y"}]},"z":1}"#
        )
        #expect(result == [
            JSONDifference(path: "a.b[1].c", lhs: "2", rhs: "3"),
            JSONDifference(path: "a.b[1].s", lhs: "\"x\"", rhs: "\"y\"")
        ])
    }

    @Test func differencesAreSortedByKey() throws {
        #expect(try paths(#"{"b":1,"a":1,"c":1}"#, #"{"c":2,"b":2,"a":2}"#) == ["a", "b", "c"])
    }

    @Test func missingKeyOnEitherSide() throws {
        #expect(try diff(#"{"a":1,"b":2}"#, #"{"a":1}"#) == [
            JSONDifference(path: "b", lhs: "2", rhs: JSONComparison.missing)
        ])
        #expect(try diff(#"{"a":1}"#, #"{"a":1,"b":"x"}"#) == [
            JSONDifference(path: "b", lhs: JSONComparison.missing, rhs: "\"x\"")
        ])
    }

    @Test func missingKeyEqualsNull() throws {
        #expect(try diff(#"{"a":1,"b":null}"#, #"{"a":1}"#).isEmpty)
        #expect(try diff(#"{"a":1}"#, #"{"a":1,"b":null}"#).isEmpty)
        #expect(try diff(#"{"a":null}"#, #"{"a":null}"#).isEmpty)
    }

    @Test func nullAgainstValue() throws {
        #expect(try diff(#"{"a":null}"#, #"{"a":0}"#) == [JSONDifference(path: "a", lhs: "null", rhs: "0")])
        #expect(try diff("[null]", "[1]") == [JSONDifference(path: "[0]", lhs: "null", rhs: "1")])
    }

    @Test func arrayLengthMismatchIsReportedOnce() throws {
        let result = try diff(#"{"a":[1,2,3,4]}"#, #"{"a":[1,9]}"#)
        #expect(result == [
            JSONDifference(path: "a", lhs: "4 element(s)", rhs: "2 element(s)"),
            JSONDifference(path: "a[1]", lhs: "2", rhs: "9")
        ])
    }

    @Test func rootArraysAndFragments() throws {
        #expect(try paths("[1,2]", "[1,3]") == ["[1]"])
        #expect(try diff("1", "2") == [JSONDifference(path: "$", lhs: "1", rhs: "2")])
        #expect(try diff("[]", "{}").map(\.path) == ["$"])
    }

    @Test func relativeTolerance() throws {
        #expect(try diff("1000000", "1000000.0005").isEmpty) // 5e-10 relative
        #expect(try paths("1000000", "1000000.002") == ["$"]) // 2e-9 relative
        #expect(try diff("0.07", "0.07000000000000001").isEmpty)
        #expect(try diff("1", "1.0").isEmpty)
    }

    @Test func absoluteFloorNextToZero() throws {
        #expect(try diff("0", "0.0000000000005").isEmpty) // 5e-13
        #expect(try paths("0", "0.000000000002") == ["$"]) // 2e-12
        #expect(try diff("0", "-0.0").isEmpty)
    }

    @Test func customDefaultTolerance() throws {
        let loose = JSONComparison(tolerance: .init(relative: 0.01, absolute: 0))
        #expect(try diff("100", "100.9", loose).isEmpty)
        #expect(try paths("100", "102", loose) == ["$"])
    }

    @Test func boolIsNotANumber() throws {
        #expect(try diff(#"{"a":true}"#, #"{"a":1}"#) == [JSONDifference(path: "a", lhs: "true", rhs: "1")])
        #expect(try diff(#"{"a":0}"#, #"{"a":false}"#) == [JSONDifference(path: "a", lhs: "0", rhs: "false")])
        #expect(try paths(#"{"a":true}"#, #"{"a":false}"#) == ["a"])
        #expect(try diff(#"{"a":true}"#, #"{"a":true}"#).isEmpty)
    }

    @Test func stringsAreExact() throws {
        #expect(try paths(#"{"a":"x"}"#, #"{"a":"X"}"#) == ["a"])
        #expect(try paths(#"{"a":"1"}"#, #"{"a":1}"#) == ["a"])
    }

    @Test func datesWithinTwoMillisecondsAreEqual() throws {
        #expect(try diff(#"{"d":"2026-12-07T11:27:52.309Z"}"#, #"{"d":"2026-12-07T11:27:52.310Z"}"#).isEmpty)
        #expect(try diff(#"{"d":"2026-12-07T11:27:52.309Z"}"#, #"{"d":"2026-12-07T11:27:52.311Z"}"#).isEmpty)
        #expect(try diff(#"{"d":"2026-12-07T23:59:59.999Z"}"#, #"{"d":"2026-12-08T00:00:00.001Z"}"#).isEmpty)
    }

    @Test func datesThreeMillisecondsApartDiffer() throws {
        #expect(try diff(#"{"d":"2026-12-07T11:27:52.309Z"}"#, #"{"d":"2026-12-07T11:27:52.312Z"}"#) == [
            JSONDifference(path: "d", lhs: "\"2026-12-07T11:27:52.309Z\"", rhs: "\"2026-12-07T11:27:52.312Z\"")
        ])
        #expect(try paths(#"{"d":"2026-12-07T11:27:52Z"}"#, #"{"d":"2026-12-07T11:27:53Z"}"#) == ["d"])
    }

    @Test func sameInstantInDifferentOffsetsIsEqual() throws {
        let utc = #"{"d":"2026-12-07T11:27:52.309Z"}"#
        #expect(try diff(utc, #"{"d":"2026-12-07T13:27:52.309+02:00"}"#).isEmpty)
        #expect(try diff(utc, #"{"d":"2026-12-07T06:57:52.310-0430"}"#).isEmpty)
        #expect(try diff(utc, #"{"d":"2026-12-07T11:27:52.309+00:00"}"#).isEmpty)
        #expect(try paths(utc, #"{"d":"2026-12-07T11:27:52.309+01:00"}"#) == ["d"])
    }

    @Test func datesWithAndWithoutFractionalSeconds() throws {
        #expect(try diff(#"{"d":"2026-12-07T11:27:52Z"}"#, #"{"d":"2026-12-07T11:27:52.000Z"}"#).isEmpty)
        #expect(try diff(#"{"d":"2026-12-07T11:27:52Z"}"#, #"{"d":"2026-12-07T11:27:52.0015Z"}"#).isEmpty)
        #expect(try diff(#"{"d":"2026-12-07T11:27:52.3Z"}"#, #"{"d":"2026-12-07T11:27:52.301999999Z"}"#).isEmpty)
        #expect(try paths(#"{"d":"2026-12-07T11:27:52Z"}"#, #"{"d":"2026-12-07T11:27:52.5Z"}"#) == ["d"])
    }

    @Test func dateAgainstNonDateDiffers() throws {
        #expect(try paths(#"{"d":"2026-12-07T11:27:52.309Z"}"#, #"{"d":"2026-12-07 11:27:52.309Z"}"#) == ["d"])
        #expect(try paths(#"{"d":"2026-12-07T11:27:52.309Z"}"#, #"{"d":"2026-12-07T11:27:52.309"}"#) == ["d"])
        #expect(try paths(#"{"d":"2026-12-07T11:27:52.309Z"}"#, #"{"d":"2026-12-07"}"#) == ["d"])
        #expect(try paths(#"{"d":"2026-12-07T11:27:52.309Z"}"#, #"{"d":"x"}"#) == ["d"])
    }

    @Test func nonDateStringsStayExact() throws {
        #expect(try paths(#"{"a":"2026-12-07T11:27:52.309Zx"}"#, #"{"a":"2026-12-07T11:27:52.310Zx"}"#) == ["a"])
        #expect(try paths(#"{"a":"2026-13-07T11:27:52.309Z"}"#, #"{"a":"2026-13-07T11:27:52.310Z"}"#) == ["a"])
        #expect(try paths(#"{"a":"12:00"}"#, #"{"a":"12:01"}"#) == ["a"])
        #expect(try diff(#"{"a":"normal"}"#, #"{"a":"normal"}"#).isEmpty)
    }

    @Test func zeroDateToleranceComparesStrings() throws {
        let exact = JSONComparison(dateTolerance: 0)
        #expect(try paths(#"{"d":"2026-12-07T11:27:52.309Z"}"#, #"{"d":"2026-12-07T11:27:52.310Z"}"#, exact) == ["d"])
        #expect(try paths(#"{"d":"2026-12-07T11:27:52.309Z"}"#, #"{"d":"2026-12-07T13:27:52.309+02:00"}"#, exact) == ["d"])
        #expect(try diff(#"{"d":"2026-12-07T11:27:52.309Z"}"#, #"{"d":"2026-12-07T11:27:52.309Z"}"#, exact).isEmpty)
    }

    @Test func kindMismatchShowsBothValues() throws {
        #expect(try diff(#"{"a":{"b":1}}"#, #"{"a":[1]}"#) == [
            JSONDifference(path: "a", lhs: #"{"b":1}"#, rhs: "[1]")
        ])
    }

    @Test func longValuesAreCut() throws {
        let long = String(repeating: "x", count: 500)
        let result = try diff("{\"a\":\"\(long)\"}", #"{"a":1}"#)
        #expect(result.first?.lhs.count == 121)
    }

    @Test func perPathTolerance() throws {
        let comparison = JSONComparison(pathTolerances: [
            "basalprofile[*].rate": .absolute(0.0010001),
            "max_daily_basal": .absolute(0.0010001)
        ])
        let lhs = #"{"basalprofile":[{"rate":0.5,"minutes":0},{"rate":0.7,"minutes":60}],"max_daily_basal":0.7,"sens":50}"#

        let withinStep =
            #"{"basalprofile":[{"rate":0.501,"minutes":0},{"rate":0.699,"minutes":60}],"max_daily_basal":0.701,"sens":50}"#
        #expect(try diff(lhs, withinStep, comparison).isEmpty)
        #expect(try paths(lhs, withinStep) == ["basalprofile[0].rate", "basalprofile[1].rate", "max_daily_basal"])

        let twoSteps =
            #"{"basalprofile":[{"rate":0.502,"minutes":0},{"rate":0.7,"minutes":61}],"max_daily_basal":0.7,"sens":50.001}"#
        #expect(try paths(lhs, twoSteps, comparison) == ["basalprofile[0].rate", "basalprofile[1].minutes", "sens"])
    }

    @Test func exactPathToleranceWinsOverPattern() throws {
        let comparison = JSONComparison(pathTolerances: ["a[*]": .absolute(1), "a[1]": .absolute(0)])
        #expect(try paths(#"{"a":[1,1,1]}"#, #"{"a":[1.5,1.5,1.5]}"#, comparison) == ["a[1]"])
    }

    @Test func ignoredPaths() throws {
        let comparison = JSONComparison(ignoredPaths: ["a[*].time", "meta", "b[0]"])
        let lhs = #"{"a":[{"time":"x","v":1},{"time":"y","v":2}],"meta":{"deep":[1,2]},"b":[1,2]}"#
        let rhs = #"{"a":[{"time":"p","v":1},{"time":"q","v":3}],"meta":"gone","b":[5,6]}"#
        #expect(try paths(lhs, rhs, comparison) == ["a[1].v", "b[1]"])
    }

    @Test func encodables() throws {
        struct Value: Encodable {
            var name: String
            var rate: Decimal
            var flag: Bool?
            var items: [Double]
        }
        let encoder = JSONEncoder()
        let lhs = Value(name: "a", rate: Decimal(string: "0.07")!, flag: nil, items: [1, 2])
        #expect(try JSONComparison().differences(lhs, lhs, encoder: encoder).isEmpty)

        let rhs = Value(name: "a", rate: Decimal(string: "0.08")!, flag: false, items: [1, 2])
        #expect(try JSONComparison().differences(lhs, rhs, encoder: encoder) == [
            JSONDifference(path: "flag", lhs: JSONComparison.missing, rhs: "false"),
            JSONDifference(path: "rate", lhs: "0.07", rhs: "0.08")
        ])
    }

    @Test func invalidJSONThrows() {
        #expect(throws: Error.self) { try diff("{", "{}") }
    }
}
