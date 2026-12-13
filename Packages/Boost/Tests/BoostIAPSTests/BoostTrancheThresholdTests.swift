@testable import BoostIAPS
import XCTest

final class BoostTrancheThresholdTests: XCTestCase {
    private typealias T = BoostTrancheThreshold
    private let minute = 60000.0

    private func episode(_ p: Double, _ label: T.Label?) -> T.Episode {
        T.Episode(
            confirmMs: 0,
            bgConfirm: 110,
            bgNow: 110,
            riseSince: 0,
            maxRiseSince: 0,
            slopeNow: 0,
            peak: 0,
            p: p,
            label: label
        )
    }

    private func small(_ ps: Double...) -> [T.Episode] { ps.map { episode($0, .small) } }
    private func large(_ ps: Double...) -> [T.Episode] { ps.map { episode($0, .large) } }

    func testTheGridIsTheSettingsRange() {
        XCTAssertEqual(T.grid.first, 0.2)
        XCTAssertEqual(T.grid.last, 0.8)
        XCTAssertEqual(T.grid.count, 13)
        XCTAssertEqual(BoostSettingsLimits.v6TrancheThreshold, 0.2 ... 0.8)
    }

    func testACleanSeparationTakesTheLowestBestValue() {
        // small up to 0.39, large from 0.56: J = 1 from 0.40 to 0.55
        let eps = small(0.25, 0.27, 0.29, 0.3, 0.32, 0.34, 0.35, 0.37, 0.38, 0.39)
            + large(0.56, 0.58, 0.61, 0.64, 0.66, 0.7, 0.74, 0.79, 0.85, 0.93)
        let d = T.fromEpisodes(eps, confirms: 25)
        XCTAssertEqual(d.threshold, 0.4)
        XCTAssertEqual(d.youdenJ!, 1, accuracy: 1E-12)
        XCTAssertEqual(d.small, 10)
        XCTAssertEqual(d.large, 10)
        XCTAssertEqual(d.confirms, 25)
        XCTAssertEqual(d.episodes, 20)
        XCTAssertNil(d.shortfallText)
    }

    func testOneHigherSmallEpisodeMovesItUp() {
        let eps = small(0.25, 0.27, 0.29, 0.3, 0.32, 0.34, 0.35, 0.37, 0.38, 0.39, 0.43)
            + large(0.56, 0.58, 0.61, 0.64, 0.66, 0.7, 0.74, 0.79, 0.85, 0.93)
        let d = T.fromEpisodes(eps, confirms: 21)
        XCTAssertEqual(d.threshold, 0.45)
        XCTAssertEqual(T.youden(eps, 0.4), 10.0 / 11.0, accuracy: 1E-12)
    }

    func testAPartlyOverlappingSetPicksTheBestJ() {
        // 0.45: 7 of 9 small withheld, no large; 0.5: 8 of 9 small, 1 of 6 large
        let eps = small(0.22, 0.31, 0.38, 0.44, 0.49, 0.62, 0.21, 0.23, 0.24) + large(0.47, 0.55, 0.6, 0.71, 0.77, 0.9)
        let d = T.fromEpisodes(eps, confirms: 15)
        XCTAssertEqual(d.threshold, 0.45)
        XCTAssertEqual(d.youdenJ!, 7.0 / 9.0, accuracy: 1E-12)
        XCTAssertEqual(T.youden(eps, 0.5), 8.0 / 9.0 - 1.0 / 6.0, accuracy: 1E-12)
    }

    func testTooLittleEvidenceGivesNoThreshold() {
        let few = T.fromEpisodes(
            small(0.3, 0.3, 0.3, 0.3, 0.3, 0.3, 0.3) + large(0.7, 0.7, 0.7, 0.7, 0.7, 0.7, 0.7),
            confirms: 14
        )
        XCTAssertNil(few.threshold)
        XCTAssertNil(few.youdenJ)
        XCTAssertEqual(few.shortfall, .tooFewLabelled)
        XCTAssertEqual(few.shortfallText, "14 of 15 labelled confirm episodes (7 small, 7 large)")

        // unlabelled episodes are not evidence
        let withUnlabelled = T.fromEpisodes(
            small(0.3, 0.3, 0.3, 0.3, 0.3, 0.3, 0.3) + large(0.7, 0.7, 0.7, 0.7, 0.7, 0.7, 0.7)
                + Array(repeating: episode(0.5, nil), count: 30),
            confirms: 44
        )
        XCTAssertEqual(withUnlabelled.shortfall, .tooFewLabelled)
        XCTAssertEqual(withUnlabelled.episodes, 44)

        let oneClass = T.fromEpisodes(Array(repeating: episode(0.3, .small), count: 40), confirms: 40)
        XCTAssertEqual(oneClass.shortfall, .classTooSmall)
        XCTAssertEqual(oneClass.shortfallText, "40 small and 0 large confirm episodes, at least 5 of each needed")
        XCTAssertNil(
            T.fromEpisodes(Array(repeating: episode(0.3, .small), count: 30) + large(0.7, 0.7, 0.7, 0.7), confirms: 34)
                .threshold
        )
        XCTAssertNotNil(T.fromEpisodes(
            Array(repeating: episode(0.3, .small), count: 30) + large(0.7, 0.7, 0.7, 0.7, 0.7),
            confirms: 35
        ).threshold)
    }

    func testOnsetsAreTheFirstConfirmedCycleAfterAnyOther() {
        let cycles: [(ms: Double, confirmed: Bool)] = [
            (0, true), // no predecessor
            (300_000, false),
            (600_000, true), // onset
            (900_000, true),
            (1_200_000, false),
            (1_500_000, true), // onset
            (1_800_000, false),
            (2_100_000, true) // onset
        ]
        XCTAssertEqual(T.confirmOnsets(Array(cycles.reversed())), [600_000, 1_500_000, 2_100_000])
        XCTAssertEqual(T.confirmOnsets([(0, true)]), [])
    }

    /// Five-minute readings, flat at 110 to the confirm at 50 minutes, then 2.5 mg/dL a minute up to 90 above.
    func testAnEpisodeIsReadTenMinutesOn() {
        let glucose = (0 ... 70).map { k -> (ms: Double, mgdl: Double) in
            let since = Double(k * 5 - 50)
            return (Double(k * 5) * minute, 110 + (since <= 0 ? 0 : min(90, 2.5 * since)))
        }
        let eps = T.episodes(confirmTimesMs: [50 * minute], glucose: glucose.shuffled())
        XCTAssertEqual(eps.count, 1)
        let e = eps[0]
        XCTAssertEqual(e.bgConfirm, 110)
        XCTAssertEqual(e.bgNow, 135)
        XCTAssertEqual(e.riseSince, 25)
        XCTAssertEqual(e.maxRiseSince, 25)
        XCTAssertEqual(e.slopeNow, 12.5)
        XCTAssertEqual(e.peak, 90)
        XCTAssertEqual(e.label, .large)
        XCTAssertEqual(
            e.p,
            BoostTrancheState.releaseProbability(bgAtConfirm: 110, riseSince: 25, maxRiseSince: 25, slopeNow: 12.5, bgNow: 135)
        )
        // a peak of 29 is small, 30 to 74 neither
        let flat = (0 ... 70).map { k in (ms: Double(k * 5) * minute, mgdl: k > 12 ? 139.0 : 110.0) }
        XCTAssertEqual(T.episodes(confirmTimesMs: [50 * minute], glucose: flat).first?.label, .small)
        let middling = (0 ... 70).map { k in (ms: Double(k * 5) * minute, mgdl: k > 12 ? 140.0 : 110.0) }
        XCTAssertNil(T.episodes(confirmTimesMs: [50 * minute], glucose: middling).first?.label)
    }

    func testAConfirmWithoutEnoughReadingsIsSkipped() {
        let short = (0 ... 20).map { k in (ms: Double(k * 5) * minute, mgdl: 110.0) }
        XCTAssertTrue(T.episodes(confirmTimesMs: [60 * minute], glucose: short).isEmpty) // too few after
        XCTAssertTrue(T.episodes(confirmTimesMs: [0], glucose: short).isEmpty) // none before
        // a gap after the confirm: too few readings within 180 minutes
        let before: [(ms: Double, mgdl: Double)] = (0 ... 14).map { k in (Double(k * 5) * minute, 110) }
        let after: [(ms: Double, mgdl: Double)] = (0 ..< 15).map { k in (Double(300 + k * 5) * minute, 110) }
        let gap = before + after
        XCTAssertTrue(T.episodes(confirmTimesMs: [60 * minute], glucose: gap).isEmpty)
        // readings of 0 are dropped
        let zeros = (0 ... 70).map { k in (ms: Double(k * 5) * minute, mgdl: k % 2 == 0 ? 0.0 : 110.0) }
        XCTAssertTrue(T.episodes(confirmTimesMs: [60 * minute], glucose: zeros).allSatisfy { $0.bgConfirm == 110 })
    }

    /// 20 synthetic meals over 20 days: the derivation end to end.
    func testDerivingFromCyclesAndGlucose() {
        var cycles: [(ms: Double, confirmed: Bool)] = []
        var glucose: [(ms: Double, mgdl: Double)] = []
        for day in 0 ..< 20 {
            let start = Double(day) * 86_400_000
            let big = day % 2 == 0
            for k in 0 ..< 72 { // 6 hours of 5-minute cycles, confirm at 60 minutes
                let t = start + Double(k * 5) * minute
                cycles.append((t, k >= 12 && k < 16))
                let since = Double(k * 5 - 60)
                let rise = since <= 0 ? 0 : (big ? min(120, 3 * since) : min(20, 1 * since))
                glucose.append((t, 110 + rise))
            }
        }
        let onsets = T.confirmOnsets(cycles)
        XCTAssertEqual(onsets.count, 20)
        let d = T.derive(confirmTimesMs: onsets, glucose: glucose)
        XCTAssertEqual(d.large, 10)
        XCTAssertEqual(d.small, 10)
        XCTAssertNotNil(d.threshold)
        XCTAssertEqual(d.youdenJ!, 1, accuracy: 1E-12)
    }

    // MARK: Resolution (AAPS resolveTrancheThreshold)

    private func derivation(_ threshold: Double?, small: Int = 20, large: Int = 20) -> T.Derivation {
        T.Derivation(
            confirms: small + large, episodes: small + large, small: small, large: large, threshold: threshold,
            youdenJ: threshold.map { _ in 0.6 }, shortfall: threshold == nil ? .tooFewLabelled : .none
        )
    }

    private let well = (below70: 1.0, below54: 0.1)
    private let notWell = (below70: 2.0, below54: 0.1)

    private func resolve(
        _ d: T.Derivation?,
        stored: Double = 0.48,
        written: Double? = nil,
        _ tbr: (below70: Double, below54: Double),
        allowLowering: Bool = T.allowLowering
    ) -> T.Outcome {
        T.resolve(
            derivation: d, stored: stored, lastWritten: written, below70Pct: tbr.below70, below54Pct: tbr.below54,
            allowLowering: allowLowering
        ).outcome
    }

    func testARaiseIsWrittenWhateverTheControl() {
        XCTAssertEqual(resolve(derivation(0.65, small: 8, large: 8), notWell), .written(0.65))
        XCTAssertEqual(resolve(derivation(0.7), stored: 0.6, written: 0.6, notWell), .written(0.7))
    }

    func testALoweringIsHeld() {
        XCTAssertEqual(resolve(derivation(0.3, small: 30, large: 30), well), .loweringHeld)
        XCTAssertEqual(resolve(derivation(0.5, small: 10, large: 10), stored: 0.65, written: 0.65, well), .loweringHeld)
        // with lowering on, AAPS would still need a well-controlled window and 30 labelled episodes
        XCTAssertEqual(resolve(derivation(0.3, small: 30, large: 30), notWell, allowLowering: true), .loweringHeld)
        XCTAssertEqual(resolve(derivation(0.3, small: 30, large: 30), (1.0, 0.3), allowLowering: true), .loweringHeld)
        XCTAssertEqual(resolve(derivation(0.3, small: 15, large: 14), well, allowLowering: true), .loweringHeld)
        XCTAssertEqual(resolve(derivation(0.3, small: 15, large: 15), well, allowLowering: true), .written(0.3))
        XCTAssertEqual(
            T.resolve(
                derivation: derivation(0.3, small: 15, large: 14),
                stored: 0.48,
                lastWritten: nil,
                below70Pct: 2,
                below54Pct: 0.1
            ).reason,
            "held: lowering 0.48 to 0.3 (lowering is off, not well controlled, fewer than 30 episodes)"
        )
    }

    func testAValueSetByHandIsKept() {
        XCTAssertEqual(resolve(derivation(0.3, small: 40, large: 40), stored: 0.65, well), .keptUserSet)
        XCTAssertEqual(resolve(derivation(0.75, small: 40, large: 40), stored: 0.65, well), .keptUserSet)
        XCTAssertEqual(resolve(derivation(0.75), stored: 0.55, written: 0.6, well), .keptUserSet)
    }

    func testNoDerivationAndNoChange() {
        XCTAssertEqual(resolve(derivation(nil, small: 3, large: 2), well), .insufficientEvidence)
        XCTAssertEqual(resolve(nil, well), .insufficientEvidence)
        XCTAssertEqual(resolve(derivation(0.48), well), .unchanged)
    }

    func testTheWrittenValueIsInTheRange() {
        XCTAssertEqual(resolve(derivation(0.95), notWell), .written(0.8))
        XCTAssertEqual(resolve(derivation(0.05, small: 40, large: 40), well, allowLowering: true), .written(0.2))
    }

    // MARK: The model log as its source

    func testTheModelLogsDosingCycles() {
        let text = """
        # iAPS Boost model log
        time,utc_offset_min,mode,meal_state,x
        1000,0,d,OBSERVING,1
        1300,0,d,CONFIRMED,1
        1600,0,l,CONFIRMED,1
        1900,0,d,CONFIRMED
        2200,0,s,IDLE,1
        # a new header with another column order
        mode,time,meal_state
        time,mode,meal_state
        2500,d,COMMITTED
        2800,d,CONFIRMED
        oops,d,CONFIRMED
        """
        let cycles = BoostModelLog.dosingCycles(text)
        XCTAssertEqual(cycles.map(\.ms), [1_000_000, 1_300_000, 2_500_000, 2_800_000])
        XCTAssertEqual(cycles.map(\.confirmed), [false, true, false, true])
        // without a meal_state column nothing is read
        XCTAssertTrue(BoostModelLog.dosingCycles("time,mode\n1000,d\n").isEmpty)
    }

    func testTheRecentDayFiles() {
        let utc = TimeZone(identifier: "UTC")!
        let names = ["2026-04-30.csv", "2026-05-01.csv", "2026-06-14.csv", "2026-06-15.csv", "notes.txt", "2026-05-02.csv"]
        // 45 days before 2026-06-15 is 2026-05-01
        XCTAssertEqual(
            BoostModelLog.recent(names, days: 45, now: BoostFixture.noon, timeZone: utc),
            ["2026-05-01.csv", "2026-05-02.csv", "2026-06-14.csv", "2026-06-15.csv"]
        )
    }
}
