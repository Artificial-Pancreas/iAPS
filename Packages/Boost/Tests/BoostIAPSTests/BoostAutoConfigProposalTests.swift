@testable import BoostIAPS
import XCTest

final class BoostAutoConfigProposalTests: XCTestCase {
    /// 14 days, median TDD 40; SMB p95 1.83, p75 1.15; manual p90 6.0; below 70 3%, below 54 0.4%: neither
    /// hypo-prone nor well controlled, guard not tripped.
    private func history(
        totals: [Double] = [40, 42, 38, 44, 40, 36, 41, 39, 43, 40, 37, 45, 40, 42],
        smb: [Double] = [0.2, 0.3, 0.4, 0.5, 0.6, 0.8, 1.0, 1.2, 1.5, 2.1],
        manual: [Double] = [3, 3.5, 4, 4, 4.5, 5, 5, 5.5, 6, 6],
        readings: Int = 4000,
        coveredSeconds: Double? = nil,
        below70: Double = 0.03,
        below54: Double = 0.004,
        maxBolus: Double = 8,
        current: BoostSettings = BoostSettings()
    ) -> BoostHistorySummary {
        BoostHistorySummary(
            windowDays: 14, dailyTotalsU: totals, smbSizesU: smb, manualBolusSizesU: manual,
            readingCount: readings, cgmCoveredSeconds: coveredSeconds ?? Double(readings) * 300,
            fractionBelow70: below70, fractionBelow63: below70 / 2, fractionBelow54: below54,
            meanGlucoseMgdl: 130, maxBolusU: maxBolus, maxIOBU: 6, current: current
        )
    }

    private func item(_ p: BoostAutoConfigProposal, _ s: BoostDerivedSetting) -> BoostAutoConfigProposal.Item {
        p.items.first { $0.setting == s }!
    }

    private func number(_ p: BoostAutoConfigProposal, _ s: BoostDerivedSetting) -> Double {
        guard case let .number(v) = item(p, s).proposed else { XCTFail("not a number")
            return .nan }
        return v
    }

    private func flag(_ p: BoostAutoConfigProposal, _ s: BoostDerivedSetting) -> Bool {
        guard case let .flag(v) = item(p, s).proposed else { XCTFail("not a flag")
            return false }
        return v
    }

    // MARK: Derived values

    func testDerivedValuesMatchHandComputedNumbers() {
        let p = BoostAutoConfig.propose(history())
        XCTAssertNil(p.blockedBecause)
        // the tranche threshold only with a derived value
        XCTAssertEqual(p.items.map(\.setting), BoostDerivedSetting.allCases.filter { $0 != .v6TrancheThreshold })
        XCTAssertEqual(number(p, .v6Aggression), 1.0, accuracy: 1E-9)
        XCTAssertEqual(number(p, .v6HypoCaution), 1.0, accuracy: 1E-9)
        // max(manual p90 6.0, SMB p95 1.83)
        XCTAssertEqual(number(p, .v6ConfirmedCapU), 6.0, accuracy: 1E-9)
        // max(SMB p75 1.15, 40 / 40)
        XCTAssertEqual(number(p, .v6CommittedCapU), 1.15, accuracy: 1E-9)
        // 6.0 + 2 × 1.15
        XCTAssertEqual(number(p, .cumulativeSmbCap60Min), 8.3, accuracy: 1E-9)
        XCTAssertEqual(number(p, .boostBolus), 8.0, accuracy: 1E-9)
        // 1.15 × 0.6
        XCTAssertEqual(number(p, .v6PrimerCapU), 0.69, accuracy: 1E-9)
        XCTAssertTrue(flag(p, .v6FastCarbConfirm))
        XCTAssertFalse(flag(p, .v6AggressiveEarlyConfirm))
        XCTAssertTrue(flag(p, .primerAsTempBasal))
        XCTAssertTrue(p.items.allSatisfy { $0.heldBecause == nil })
        XCTAssertEqual(p.daysWithData, 14)
        XCTAssertEqual(p.readingEvidence, 4000)
        XCTAssertEqual(p.below70Pct, 3, accuracy: 1E-9)
        XCTAssertEqual(p.below63Pct, 1.5, accuracy: 1E-9)
    }

    func testBasisNamesThePercentilesAndCounts() {
        let p = BoostAutoConfig.propose(history())
        XCTAssertEqual(
            item(p, .v6ConfirmedCapU).basis,
            "Larger of the 90th percentile of 10 manual boluses (6 U) and the 95th percentile of 10 SMBs (1.83 U) " +
                "over 14 days, within 1.5–7.5 U"
        )
        XCTAssertEqual(
            item(p, .v6CommittedCapU).basis,
            "Larger of the 75th percentile of 10 SMBs (1.15 U) and the median TDD / 40 (40 U over 14 days), within 0.25–5 U"
        )
    }

    func testMedianTddIsAMedianNotAMean() {
        // mean 52, median 40: TDD / 40 is 1.0, so the committed cap stays at the SMB p75
        let totals: [Double] = [40, 40, 40, 40, 40, 40, 40, 40, 100, 100]
        let p = BoostAutoConfig.propose(history(totals: totals, smb: [0.1, 0.1, 0.1, 0.1]))
        XCTAssertEqual(number(p, .v6CommittedCapU), 1.0, accuracy: 1E-9)
    }

    func testFewManualBolusesUseTheSmbsOnly() {
        let p = BoostAutoConfig.propose(history(manual: [6, 6, 6]))
        // SMB p95 1.5 + 0.6 × 0.55
        XCTAssertEqual(number(p, .v6ConfirmedCapU), 1.83, accuracy: 1E-9)
        XCTAssertTrue(item(p, .v6ConfirmedCapU).basis.contains("3 manual boluses, 10 needed"))
        // 1.83 + 2 × 1.15
        XCTAssertEqual(number(p, .cumulativeSmbCap60Min), 4.1, accuracy: 1E-9)
    }

    func testHypoProneHistory() {
        // below 54 2%: hypo-prone; caution 1 + (2 − 1) × 0.5
        let p = BoostAutoConfig.propose(history(below54: 0.02))
        XCTAssertEqual(number(p, .v6Aggression), 0.85, accuracy: 1E-9)
        XCTAssertEqual(number(p, .v6HypoCaution), 1.5, accuracy: 1E-9)
        XCTAssertFalse(flag(p, .v6FastCarbConfirm))
        XCTAssertTrue(flag(p, .primerAsTempBasal))
        // tightenings apply under the guard
        XCTAssertNil(item(p, .v6Aggression).heldBecause)
        XCTAssertNil(item(p, .v6HypoCaution).heldBecause)
        XCTAssertNil(item(p, .v6FastCarbConfirm).heldBecause)
        XCTAssertTrue(item(p, .v6FastCarbConfirm).isChange)
        // the committed cap raise is held, so the primer is sized from the current 0.5 at the hypo-prone 0.375
        XCTAssertEqual(number(p, .v6PrimerCapU), 0.19, accuracy: 1E-9)
    }

    func testWellControlledHistory() {
        let current: BoostSettings = {
            var s = BoostSettings()
            s.primerAsTempBasal = true
            return s
        }()
        let p = BoostAutoConfig.propose(history(below70: 0.01, below54: 0.001, current: current))
        XCTAssertTrue(flag(p, .v6AggressiveEarlyConfirm))
        XCTAssertTrue(flag(p, .v6VelocityBudgetFloor))
        XCTAssertTrue(item(p, .v6VelocityBudgetFloor).isChange)
        XCTAssertNil(item(p, .v6VelocityBudgetFloor).heldBecause)
        XCTAssertFalse(flag(p, .primerAsTempBasal))
        XCTAssertTrue(item(p, .primerAsTempBasal).isChange)
        // 1.15 × 0.75 = 0.8625
        XCTAssertEqual(number(p, .v6PrimerCapU), 0.86, accuracy: 1E-9)
    }

    func testProposedValuesStayInTheSettingsRanges() {
        let p = BoostAutoConfig.propose(history(
            totals: Array(repeating: 400, count: 14), smb: Array(repeating: 9, count: 20),
            manual: Array(repeating: 20, count: 20), maxBolus: 25
        ))
        XCTAssertEqual(number(p, .v6ConfirmedCapU), 7.5, accuracy: 1E-9)
        XCTAssertEqual(number(p, .v6CommittedCapU), 5, accuracy: 1E-9)
        XCTAssertEqual(number(p, .cumulativeSmbCap60Min), 10, accuracy: 1E-9)
        XCTAssertEqual(number(p, .boostBolus), 10, accuracy: 1E-9)
        XCTAssertEqual(number(p, .v6PrimerCapU), 2.5, accuracy: 1E-9)
        let applied = p.applied(to: BoostSettings())
        XCTAssertEqual(applied, applied.clamped())
    }

    // MARK: Guards

    func testTooFewDaysBlocksEverything() {
        // 6 days with insulin, the rest without
        let totals: [Double] = [40, 40, 40, 40, 40, 40, 0, 0, 0, 0, 0, 0, 0, 0]
        let p = BoostAutoConfig.propose(history(totals: totals))
        XCTAssertEqual(p.daysWithData, 6)
        XCTAssertNotNil(p.blockedBecause)
        XCTAssertTrue(p.items.isEmpty)
        XCTAssertFalse(p.hasChanges)
        XCTAssertEqual(p.applied(to: BoostSettings()), BoostSettings())
    }

    func testSevenDaysAreEnough() {
        let totals: [Double] = [40, 40, 40, 40, 40, 40, 40, 0, 0, 0, 0, 0, 0, 0]
        XCTAssertNil(BoostAutoConfig.propose(history(totals: totals)).blockedBecause)
    }

    func testTooFewReadingsBlocks() {
        XCTAssertNotNil(BoostAutoConfig.propose(history(readings: 1499)).blockedBecause)
        XCTAssertNil(BoostAutoConfig.propose(history(readings: 1500)).blockedBecause)
    }

    func testOneMinuteReadingsCountByCoveredTime() {
        // 5000 1-minute readings cover 5000 minutes: 1000 five-minute readings
        let p = BoostAutoConfig.propose(history(readings: 5000, coveredSeconds: 5000 * 60))
        XCTAssertEqual(p.readingEvidence, 1000)
        XCTAssertNotNil(p.blockedBecause)
    }

    func testBelow70GuardHoldsDoseCapRaises() {
        // below 70 5.5%: guard tripped, not hypo-prone; caution 1 + 1.5 / 4
        let p = BoostAutoConfig.propose(history(below70: 0.055))
        for setting in [BoostDerivedSetting.v6ConfirmedCapU, .v6CommittedCapU, .boostBolus] {
            XCTAssertNotNil(item(p, setting).heldBecause, setting.rawValue)
            XCTAssertFalse(item(p, setting).isChange)
        }
        XCTAssertTrue(item(p, .v6ConfirmedCapU).heldBecause!.contains("time below 70 mg/dL is 5.5%"))
        // the cumulative cap follows the caps in effect: 2.5 + 2 × 0.5, a lowering from 10
        XCTAssertEqual(number(p, .cumulativeSmbCap60Min), 3.5, accuracy: 1E-9)
        XCTAssertNil(item(p, .cumulativeSmbCap60Min).heldBecause)
        XCTAssertEqual(number(p, .v6Aggression), 0.92, accuracy: 1E-9)
        XCTAssertEqual(number(p, .v6HypoCaution), 1.4, accuracy: 1E-9)
        // provisioned from off at 0.5 × 0.6, as a temp basal
        XCTAssertEqual(number(p, .v6PrimerCapU), 0.3, accuracy: 1E-9)
        XCTAssertNil(item(p, .v6PrimerCapU).heldBecause)
        XCTAssertTrue(flag(p, .primerAsTempBasal))

        let applied = p.applied(to: BoostSettings())
        XCTAssertEqual(applied.v6ConfirmedCapU, 2.5)
        XCTAssertEqual(applied.v6CommittedCapU, 0.5)
        XCTAssertEqual(applied.boostBolus, 2.5)
        XCTAssertEqual(applied.cumulativeSmbCap60Min, 3.5, accuracy: 1E-9)
        XCTAssertEqual(applied.v6Aggression, 0.92, accuracy: 1E-9)
        XCTAssertTrue(applied.primerAsTempBasal)
    }

    func testBelow54GuardAtOnePercentHolds() {
        let p = BoostAutoConfig.propose(history(below54: 0.01))
        XCTAssertNotNil(item(p, .v6ConfirmedCapU).heldBecause)
        XCTAssertTrue(item(p, .v6ConfirmedCapU).heldBecause!.contains("time below 54 mg/dL is 1.0%"))
        XCTAssertNil(BoostAutoConfig.propose(history(below54: 0.0099)).items.first { $0.heldBecause != nil })
    }

    func testGuardDoesNotHoldLowerings() {
        var current = BoostSettings()
        current.v6ConfirmedCapU = 7
        current.v6CommittedCapU = 3
        current.boostBolus = 9
        let p = BoostAutoConfig.propose(history(below70: 0.055, current: current))
        XCTAssertTrue(item(p, .v6ConfirmedCapU).isChange)
        XCTAssertTrue(item(p, .v6CommittedCapU).isChange)
        XCTAssertTrue(item(p, .boostBolus).isChange)
        XCTAssertEqual(number(p, .cumulativeSmbCap60Min), 8.3, accuracy: 1E-9)
    }

    func testGuardHoldsOtherInsulinAddingMoves() {
        // below 54 1.2%: guard tripped, not hypo-prone: aggression 1.0, caution 1.1, fast-carb confirm on
        var current = BoostSettings()
        current.v6Aggression = 0.8
        current.v6HypoCaution = 1.8
        current.v6FastCarbConfirm = false
        current.v6PrimerCapU = 0.1
        // the caps in effect give 3.5; the route already the temp basal
        current.cumulativeSmbCap60Min = 3.5
        current.primerAsTempBasal = true
        let p = BoostAutoConfig.propose(history(below54: 0.012, current: current))
        XCTAssertNotNil(item(p, .v6Aggression).heldBecause)
        XCTAssertNotNil(item(p, .v6HypoCaution).heldBecause)
        XCTAssertNotNil(item(p, .v6FastCarbConfirm).heldBecause)
        // a primer already on is not raised under the guard
        XCTAssertNotNil(item(p, .v6PrimerCapU).heldBecause)
        XCTAssertEqual(p.applied(to: current), current)
    }

    func testCumulativeCapOffIsNotARaise() {
        var current = BoostSettings()
        current.cumulativeSmbCap60Min = 0
        let p = BoostAutoConfig.propose(history(below70: 0.055, current: current))
        XCTAssertEqual(number(p, .cumulativeSmbCap60Min), 3.5, accuracy: 1E-9)
        XCTAssertTrue(item(p, .cumulativeSmbCap60Min).isChange)
    }

    // MARK: Apply

    func testApplyChangesOnlyTheDerivedSettings() {
        var current = BoostSettings()
        current.enabled = true
        current.logOnly = true
        current.boostMaxIOB = 5
        current.boostInsulinReqPct = 70
        current.boostScale = 2
        current.boostPercentScale = 300
        current.enableBoostPercentScale = false
        current.allowBoostWithHighTempTarget = true
        current.normalTargetMgdl = 110
        current.nightStartMinute = 23 * 60
        current.nightEndMinute = 6 * 60
        current.nightModeEnabled = true
        current.nightModeBgOffsetMgdl = 40
        current.nightModeDisableWithCob = true
        current.nightModeDisableWithLowTempTarget = true
        current.v6Sensitivity = 1.1
        current.primerAsTempBasal = false
        let p = BoostAutoConfig.propose(history(current: current))
        XCTAssertTrue(p.hasChanges)
        var applied = p.applied(to: current)
        XCTAssertEqual(applied.v6ConfirmedCapU, 6.0, accuracy: 1E-9)
        XCTAssertTrue(applied.primerAsTempBasal)
        for setting in BoostDerivedSetting.allCases {
            setting.write(setting.value(in: current), to: &applied)
        }
        XCTAssertEqual(applied, current)
    }

    func testApplyLeavesAnUnchangedRouteAlone() {
        // fallback off with bolus mode off is a bolus route; the derived bolus route must not rewrite the flags
        var current = BoostSettings()
        current.v6PrimerTempBasalFallback = false
        current.v6PrimerBolusMode = false
        let p = BoostAutoConfig.propose(history(below70: 0.01, below54: 0.001, current: current))
        XCTAssertFalse(item(p, .primerAsTempBasal).isChange)
        XCTAssertFalse(p.applied(to: current).v6PrimerBolusMode)
    }

    func testIsCurrentDetectsAnEditAfterDeriving() {
        let p = BoostAutoConfig.propose(history())
        XCTAssertTrue(p.isCurrent(for: BoostSettings()))
        var edited = BoostSettings()
        edited.v6ConfirmedCapU = 3
        XCTAssertFalse(p.isCurrent(for: edited))
        var other = BoostSettings()
        other.boostScale = 2
        XCTAssertTrue(p.isCurrent(for: other))
    }

    func testTheTrancheThresholdIsProposedOnlyWithADerivation() {
        func with(_ threshold: Double?, stored: Double = 0.48, unavailable: String? = nil) -> BoostAutoConfigProposal {
            var current = BoostSettings()
            current.v6TrancheThreshold = stored
            var h = history(current: current)
            h.tranche = threshold.map {
                BoostTrancheThreshold.Derivation(
                    confirms: 30, episodes: 28, small: 12, large: 9, threshold: $0, youdenJ: 0.71, shortfall: .none
                )
            }
            h.trancheUnavailable = unavailable
            return BoostAutoConfig.propose(h)
        }
        let raised = with(0.55)
        XCTAssertEqual(number(raised, .v6TrancheThreshold), 0.55, accuracy: 1E-9)
        XCTAssertNil(item(raised, .v6TrancheThreshold).heldBecause)
        XCTAssertEqual(
            item(raised, .v6TrancheThreshold).basis,
            "Best Youden's J (0.71) on 0.2–0.8 over 12 small and 9 large confirm episodes (30 confirms in 45 days of the model log, Boost dosing)"
        )
        XCTAssertEqual(raised.applied(to: BoostSettings()).v6TrancheThreshold, 0.55, accuracy: 1E-9)
        XCTAssertFalse(raised.notDerived.contains { $0.title == "Tranche release threshold" })

        // lowering is held: AAPS only raises it
        let lowered = with(0.4, stored: 0.6)
        XCTAssertNotNil(item(lowered, .v6TrancheThreshold).heldBecause)
        var stored = BoostSettings()
        stored.v6TrancheThreshold = 0.6
        XCTAssertEqual(lowered.applied(to: stored).v6TrancheThreshold, 0.6)

        // a shortfall is named
        var h = history()
        h.tranche = BoostTrancheThreshold.fromEpisodes([], confirms: 7)
        XCTAssertEqual(
            BoostAutoConfig.propose(h).notDerived.last?.reason,
            "Not derived: 0 of 15 labelled confirm episodes (0 small, 0 large)."
        )
        XCTAssertEqual(
            with(nil, unavailable: "the model log is off and has no days").notDerived.last?.reason,
            "Not derived: the model log is off and has no days."
        )
    }

    func testDoseSettingsCarryTheNamesOfBoost645() {
        XCTAssertEqual(BoostDerivedSetting.boostBolus.title, "Standard dose cap")
        XCTAssertEqual(BoostDerivedSetting.v6ConfirmedCapU.title, "Meal dose cap, confirmed")
        XCTAssertEqual(BoostDerivedSetting.v6CommittedCapU.title, "Meal dose cap, committed")
        // stored names are unchanged
        XCTAssertEqual(BoostDerivedSetting.boostBolus.rawValue, "boostBolus")
        XCTAssertEqual(BoostDerivedSetting.v6ConfirmedCapU.rawValue, "v6ConfirmedCapU")
        XCTAssertEqual(BoostDerivedSetting.v6CommittedCapU.rawValue, "v6CommittedCapU")
        let p = BoostAutoConfig.propose(history())
        XCTAssertEqual(
            item(p, .cumulativeSmbCap60Min).basis,
            "Meal dose cap, confirmed + 2 × Meal dose cap, committed, as they are after Apply, within 1–10 U"
        )
        XCTAssertTrue(item(p, .v6PrimerCapU).basis.hasPrefix("Meal dose cap, committed after Apply ("))
        XCTAssertTrue(item(p, .v6PrimerCapU).basis.hasSuffix("at most the committed meal dose cap and 2.5 U"))
    }

    func testNotDerivedSettingsAreListed() {
        let p = BoostAutoConfig.propose(history())
        XCTAssertEqual(p.notDerived.map(\.title), ["Boost max IOB", "Tranche release threshold"])
        XCTAssertEqual(p.notDerived[0].reason, "Not derived: the lower of it and max IOB (6 U) applies.")
        XCTAssertEqual(p.notDerived[1].reason, "Not derived: no confirm history was read.")
    }
}
