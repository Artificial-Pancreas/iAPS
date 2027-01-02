#if canImport(JavaScriptCore)
    import Foundation
    import OrefModels
    import Testing

    extension AutotuneOracleTests {
        /// Swift answers every generated case as the app decodes the bundle's answer, exactly, with the numbers
        /// the bundle wrote on the way, and fails where the bundle fails (`autotuneMismatch`). The bundle's
        /// answers are those the other tests of the suite look at.
        @Test(arguments: zones.indices) func generatedCasesMatchTheBundle(zoneIndex: Int) throws {
            let runs = try Self.runs(zoneIndex: zoneIndex)
            let timeZone = try #require(TimeZone(identifier: Self.zones[zoneIndex]))
            var matched = 0
            for run in runs {
                if let mismatch = try JavaScriptOracle.autotuneMismatch(
                    run.input, javaScript: run.outcome, log: run.log, timeZone: timeZone
                ) {
                    Issue.record("seed \(run.seed), \(timeZone.identifier): \(mismatch)")
                } else {
                    matched += 1
                }
            }
            #expect(runs.count == Self.casesPerZone)
            print("AUTOTUNE MATCHED \(timeZone.identifier): \(matched)/\(runs.count)")
        }
    }
#endif
