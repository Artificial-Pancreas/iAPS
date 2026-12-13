import XCTest

/// Holds the dosing inputs that must be passed explicitly to having no default value.
///
/// AAPS case C17 and the Trio review of 30 November 2026: an input that guards insulin (a sleep state,
/// a step feed, the Boost gate, the post-rescue window, the V1 bound) had a default value that let the
/// insulin through, so a new caller that left it out got the behaviour the guard exists to prevent,
/// and nothing failed. With no default the compiler rejects such a caller. This test reads the
/// initialisers' source, so putting a default back fails here as well as in review.
final class RequiredDosingInputsTests: XCTestCase {
    private let required: [(file: String, marker: String, labels: [String])] = [
        (
            "ActivityClassifier.swift",
            "public struct ActivityInputs",
            ["inNightWindow", "asleep", "sleepInActive", "raiseGateOpen", "stepsAvailable"]
        ),
        ("SleepStateDetector.swift", "public struct SleepDetectorInputs", ["hrFeedPresent", "stepsAvailable"]),
        ("NightMode.swift", "public struct NightModeInputs", ["sleepActive", "sleepInActive"]),
        (
            "BoostV5Engine.swift",
            "public struct V5Inputs",
            [
                "mlHypoRisk",
                "asleep",
                "postRescueWindow",
                "v1WouldDoseU",
                "profileSwitched",
                "pumpDisconnected",
                "mealAnnounced"
            ]
        ),
        (
            "BoostV1Engine.swift",
            "public struct V1Inputs",
            [
                "flatBGsDetected",
                "ml",
                "recentSmbVolume60Min",
                "cumulativeSmbCap60Min",
                "recentLowBG45Min",
                "timeSinceLastSmbMin",
                "postRescueTightRampCap"
            ]
        )
    ]

    /// The parameter list of the first `init(` after `marker`, with comments removed.
    private func initParameters(_ source: String, after marker: String) throws -> String {
        let start = try XCTUnwrap(source.range(of: marker), "marker \(marker) not found")
        let open = try XCTUnwrap(source.range(of: "init(", range: start.upperBound ..< source.endIndex))
        var depth = 1
        var i = open.upperBound
        while depth > 0, i < source.endIndex {
            if source[i] == "(" { depth += 1 }
            if source[i] == ")" { depth -= 1 }
            i = source.index(after: i)
        }
        return source[open.upperBound ..< i].split(separator: "\n")
            .map { $0.components(separatedBy: "//")[0] }.joined(separator: "\n")
    }

    func testDosingInputsThatGuardInsulinHaveNoDefault() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/BoostCore")
        var bad: [String] = []
        for entry in required {
            let text = try String(contentsOf: sources.appendingPathComponent(entry.file), encoding: .utf8)
            let params = try initParameters(text, after: entry.marker)
            for label in entry.labels {
                let declared = try NSRegularExpression(pattern: "\\b\(label)\\s*:\\s*[^,]*")
                let matches = declared.matches(in: params, range: NSRange(params.startIndex..., in: params))
                guard let m = matches.first, let r = Range(m.range, in: params) else {
                    bad.append("\(entry.file): \(label) is not a parameter of the initialiser")
                    continue
                }
                if params[r].contains("=") { bad.append("\(entry.file): \(label) has a default (\(params[r]))") }
            }
        }
        XCTAssertTrue(bad.isEmpty, "dosing inputs with a default value:\n" + bad.joined(separator: "\n"))
    }
}
