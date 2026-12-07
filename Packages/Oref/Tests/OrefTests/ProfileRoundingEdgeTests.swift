import Foundation
import OrefCore
@testable import OrefIAPS
import OrefModels
import Testing

/// The inputs on which Swift and the shipped JavaScript differ by design: basal rates only.
///
/// Swift rounds in doubles. The JavaScript rounds the schedule's rates through their decimal text
/// (`+(Math.round(rate + 'e+3') + 'e-3')`) and only `current_basal` in doubles. The sweep keeps these inputs
/// out (`ProfileCaseGenerator.roundsDifferently`); the JavaScript result is asserted here too, so that the
/// difference stays a known one.
@Suite struct ProfileRoundingEdgeTests {
    private let newYork = TimeZone(identifier: ProfileCase.newYork)!

    private func entry(_ minutes: Int, rate: String) -> BasalProfileEntry {
        BasalProfileEntry(start: ProfileCaseGenerator.start(minutes), minutes: minutes, rate: dec(rate))
    }

    // MARK: A 5 in the 4th decimal

    /// Swift: `rate × 1000` in doubles decides (0.5005 × 1000 is 500.49999999999994 → 0.5), and current_basal,
    /// the schedule and max_daily_basal agree. JavaScript: the schedule and max_daily_basal are rounded by
    /// text, always up (0.501 next to a current_basal of 0.5).
    @Test(arguments: [
        // rate, Swift (all three fields), JavaScript schedule rate and max_daily_basal
        ("0.5005", 0.5, 0.501), // one step apart
        ("2.0035", 2.003, 2.004), // one step apart
        ("0.5115", 0.511, 0.512), // one step apart
        ("1.0005", 1.001, 1.001),
        ("0.3335", 0.334, 0.334),
        ("1.2345", 1.235, 1.235),
        ("0.1235", 0.124, 0.124),
        ("0.0005", 0.001, 0.001),
        ("0.0015", 0.002, 0.002),
        ("0.0025", 0.003, 0.003),
        ("-0.5005", -0.5, -0.5) // halves go towards +∞ on both sides
    ]) func rateOnAHalfOfTheThirdDecimal(rate: String, swift: Double, javaScript: Double) throws {
        #expect(ProfileCaseGenerator.roundsDifferently(dec(rate)))
        var input = ProfileCase()
        input.basalProfile = [entry(0, rate: rate)]
        let profile = try input.swiftProfile(timeZone: newYork)
        #expect(profile.currentBasal == swift)
        #expect(profile.basalProfile.map(\.rate) == [swift.decimal])
        #expect(profile.maxDailyBasal == swift)

        #if canImport(JavaScriptCore)
            let expected = try #require(try input.javaScriptProfile())
            #expect(expected.currentBasal == swift)
            #expect(Tolerance.equal(expected.basalProfile[0].rate.double, javaScript))
            #expect(Tolerance.equal(expected.maxDailyBasal, javaScript))
            // everything else is the same
            var aligned = expected
            aligned.basalProfile = profile.basalProfile
            aligned.maxDailyBasal = profile.maxDailyBasal
            #expect(differences(profile, aligned).isEmpty)
        #endif
    }

    // MARK: Rates too small for the JavaScript's text rounding

    /// JavaScript prints a non-zero rate below 1e-6 as "1e-7" and its text rounding makes NaN of that: no
    /// profile, wherever the entry is. Swift rounds it to 0, like 0.0004 on both sides: a profile with a 0 in
    /// that place, unless the entry is in effect.
    @Test func rateBelowAMillionthIsRoundedToZero() throws {
        var input = ProfileCase() // 08:00: the first entry is in effect
        for tiny in ["0.0000001", "0.00000099", "-0.0000001"] {
            #expect(ProfileCaseGenerator.roundsDifferently(dec(tiny)))

            // not in effect, in the middle or last: Swift builds a profile, JavaScript does not
            for schedule in [
                [entry(0, rate: "1"), entry(600, rate: tiny), entry(1200, rate: "0.8")],
                [entry(0, rate: "1"), entry(600, rate: "0.8"), entry(1200, rate: tiny)]
            ] {
                input.basalProfile = schedule
                let profile = try input.swiftProfile(timeZone: newYork)
                #expect(profile.currentBasal == 1)
                #expect(profile.maxDailyBasal == 1)
                #expect(profile.basalProfile.map(\.rate).sorted() == [0, dec("0.8"), 1])
                #if canImport(JavaScriptCore)
                    #expect(try input.javaScriptProfile() == nil)
                #endif
            }

            // in effect: no profile on either side
            input.basalProfile = [entry(0, rate: tiny), entry(600, rate: "1")]
            #expect(input.failure() == .unsupportedCurrentBasal(0))
            input.basalProfile = [entry(0, rate: tiny)]
            #expect(input.failure() == .unsupportedCurrentBasal(0))
        }

        // the JavaScript's own behaviour for a rate that rounds to 0 and prints without an exponent
        input.basalProfile = [entry(0, rate: "1"), entry(600, rate: "0.8"), entry(1200, rate: "0.0004")]
        #expect(try input.profile().basalProfile.map(\.rate) == [1, dec("0.8"), 0])
        input.basalProfile = [entry(0, rate: "0.000001"), entry(600, rate: "1")] // prints as 0.000001
        #expect(input.failure() == .unsupportedCurrentBasal(0))
    }

    // MARK: Targets

    /// `roundHalfUp` is `Math.round` except for the double just below 0.5. As a target that is only reachable
    /// in an entry not in effect: Swift writes 1 into the schedule copy, the JavaScript 0.
    @Test func targetJustBelowAHalf() throws {
        var input = ProfileCase() // 08:00: the first entry is in effect
        input.bgTargets = BGTargets(units: .mgdL, userPreferredUnits: .mgdL, targets: [
            BGTargetEntry(low: 100, high: 100, start: "00:00:00", offset: 0),
            BGTargetEntry(low: dec("0.49999999999999994"), high: dec("0.5"), start: "12:00:00", offset: 720)
        ])
        let profile = try input.swiftProfile(timeZone: newYork)
        #expect(profile.bgTargets.targets.map(\.low) == [100, 1])
        #expect(profile.bgTargets.targets.map(\.high) == [100, 1])
        #if canImport(JavaScriptCore)
            let expected = try #require(try input.javaScriptProfile())
            #expect(expected.bgTargets.targets.map(\.low) == [100, 0])
            #expect(expected.bgTargets.targets.map(\.high) == [100, 1])
        #endif

        // every other half is the same on both sides
        input.bgTargets = BGTargets(units: .mgdL, userPreferredUnits: .mgdL, targets: [
            BGTargetEntry(low: dec("94.5"), high: 100, start: "00:00:00", offset: 0),
            BGTargetEntry(low: dec("0.5"), high: dec("-0.5"), start: "12:00:00", offset: 720),
            BGTargetEntry(low: dec("-1.5"), high: dec("120.5"), start: "18:00:00", offset: 1080)
        ])
        let halves = try input.profile()
        #expect(halves.bgTargets.targets.map(\.low) == [95, 1, -1])
        #expect(halves.bgTargets.targets.map(\.high) == [95, 0, 121])
    }

    // MARK: The generator's filter

    @Test func theSweepAvoidsExactlyTheseRates() {
        for rate in ["0.5005", "1.0005", "0.0005", "0.0015", "-0.0005", "0.0000001", "0.00000099", "12.3455"] {
            #expect(ProfileCaseGenerator.roundsDifferently(dec(rate)), "\(rate)")
        }
        for rate in [
            "0",
            "1",
            "0.05",
            "0.5",
            "0.025",
            "0.0004",
            "0.000001",
            "0.50049",
            "0.50051",
            "1.005",
            "2.675",
            "0.07000000000000001024",
            "1.0049999999999999",
            "35",
            "-0.5",
            "999999"
        ]
        {
            #expect(!ProfileCaseGenerator.roundsDifferently(dec(rate)), "\(rate)")
        }
    }
}
