#if canImport(JavaScriptCore)
    import Foundation
    @testable import OrefCore
    @testable import OrefIAPS
    import OrefModels
    import Testing

    /// `IAPSAlgorithm.determineBasal` against the shipped JavaScript on the generated cases.
    @Suite(.serialized) struct DetermineBasalMatchTests {
        typealias Run = DetermineBasalOracleTests.Run

        /// Every generated case of every zone, the bundle's answers worked out once (`DetermineBasalOracleTests`).
        static func runs(zoneIndex: Int) throws -> [Run] {
            let zone = DetermineBasalOracleTests.zones[zoneIndex]
            return try DetermineBasalOracleTests.runs.get().filter { $0.zone == zone }
        }

        /// Swift answers every generated case as the app decodes the bundle's answer, exactly, and fails
        /// where the bundle fails or answers what the app cannot decode; oref0's answer is the bundle's JSON
        /// and the log its log (`determineBasalMismatch`).
        @Test(arguments: DetermineBasalOracleTests.zones.indices) func generatedCasesMatchTheBundle(zoneIndex: Int) throws {
            let runs = try Self.runs(zoneIndex: zoneIndex)
            let timeZone = try #require(TimeZone(identifier: DetermineBasalOracleTests.zones[zoneIndex]))
            var matched = 0
            for run in runs {
                if let mismatch = try JavaScriptOracle.determineBasalMismatch(
                    run.input,
                    javaScript: run.outcome,
                    log: run.log,
                    timeZone: timeZone
                ) {
                    Issue.record("seed \(run.seed), \(run.zone): \(mismatch)")
                } else {
                    matched += 1
                }
            }
            #expect(runs.count == DetermineBasalOracleTests.casesPerZone)
            print("DETERMINE-BASAL MATCHED \(timeZone.identifier): \(matched)/\(runs.count)")
        }

        /// The bundle keeps state between calls in one context (`COBpredBG`, `UAMpredBG`, `bolusIncrement`), as
        /// the app's long-lived web view does; the answers and logs of one zone's cases run in reverse order in a
        /// fresh context are those of the forward run.
        @Test func bundleAnswersDoNotDependOnCallOrder() throws {
            let runs = try Self.runs(zoneIndex: 1)
            let zone = DetermineBasalOracleTests.zones[1]
            try JavaScriptOracle.withLocalTimeZone(zone) { oracle in
                for run in runs.reversed() {
                    let (outcome, log) = try oracle.determineBasalWithLog(for: run.input)
                    #expect(Self.text(outcome) == Self.text(run.outcome), "seed \(run.seed)")
                    #expect(log == run.log, "seed \(run.seed)")
                }
            }
        }

        static func text(_ outcome: JavaScriptOracle.DetermineBasalOutcome) -> String {
            switch outcome {
            case let .suggestion(_, text): text
            case let .scriptError(reason): "script error: \(reason)"
            case let .undecodable(_, text): text
            }
        }
    }
#endif
