import BoostCore
@testable import BoostIAPS
import OrefModels
import XCTest

final class BoostSuggestionTests: XCTestCase {
    private let context = BoostSuggestionContext(reservoir: 123.4, totalDailyDose: 42.5, override: nil)

    /// A fast rise well above target with no insulin on board: Boost doses.
    private func rising() -> BoostFixture {
        var f = BoostFixture()
        f.glucose = [250, 240, 230, 220, 210, 200, 190, 180, 170, 160]
        f.iob = 0
        f.activity = 0
        f.lastBolusMinutesAgo = nil
        return f
    }

    private func decide(_ inputs: BoostCycleInputs) throws -> BoostDecision {
        try BoostCycle.run(inputs, settings: BoostSettings(), state: .initial).decision
    }

    // The app's reason readers, mirrored: `OpenAPS.parseReason` (FreeAPS/Sources/APS/OpenAPS/OpenAPS.swift) and
    // `Suggestion.reasonParts` / `reasonConclusion` (FreeAPS/Sources/Models/Suggestion.swift), which the Home
    // popup shows.
    private func parseReason(_ reason: String) -> [String: String] {
        reason
            .split(separator: ",")
            .flatMap { part in part.split(separator: ";") }
            .reduce(into: [String: String]()) { acc, pair in
                let parts = pair.split(separator: ":", maxSplits: 1).map { String($0) }
                if parts.count == 2 {
                    acc[parts[0].trimmingCharacters(in: .whitespaces)] = parts[1].trimmingCharacters(in: .whitespaces)
                }
            }
    }

    private func reasonParts(_ reason: String) -> [String] {
        reason.components(separatedBy: "; ").first?.components(separatedBy: ", ") ?? []
    }

    private func reasonConclusion(_ reason: String) -> String {
        reason.components(separatedBy: "; ").last ?? ""
    }

    // MARK: Fields

    func testEveryFieldOfADosingDecision() throws {
        let f = rising()
        let decision = try decide(f.inputs)
        let v1 = decision.v1
        let s = try decision.suggestion(inputs: f.inputs, context: context)

        let units = try XCTUnwrap(decision.units)
        XCTAssertGreaterThan(units, 0)
        XCTAssertEqual(s.units, Decimal(string: String(format: "%.3f", units)))
        if let rate = decision.rate, decision.duration != nil {
            XCTAssertEqual(
                s.rate,
                BoostDecision.decimal(BoostDecision.roundBasal(rate, model: nil, rule: .toNearestOrAwayFromZero), 3)
            )
            XCTAssertEqual(s.duration, decision.duration)
        } else {
            XCTAssertNil(s.rate)
            XCTAssertNil(s.duration)
        }
        XCTAssertEqual(s.temp, .absolute)
        XCTAssertEqual(s.deliverAt, f.clock)
        XCTAssertEqual(s.timestamp, f.clock)
        XCTAssertEqual(s.bg, 250)
        XCTAssertEqual(s.eventualBG, Int(try XCTUnwrap(v1.eventualBG).rounded()))
        XCTAssertEqual(s.predictions, Predictions(iob: v1.predIOB, zt: v1.predZT, cob: v1.predCOB, uam: v1.predUAM))
        XCTAssertNotNil(s.predictions?.iob)
        XCTAssertEqual(s.iob, 0)
        XCTAssertEqual(s.cob, 0)
        XCTAssertEqual(s.insulinReq, BoostDecision.decimal(try XCTUnwrap(v1.insulinReq), 2))
        XCTAssertEqual(s.sensitivityRatio, 1)
        XCTAssertEqual(s.carbsReq, v1.carbsReq.map { Decimal($0) })
        XCTAssertEqual(s.reservoir, 123.4)
        XCTAssertEqual(s.targetBG, 100)
        XCTAssertEqual(s.isf, 50)
        XCTAssertEqual(s.cr, 10)
        XCTAssertNil(s.error)
        XCTAssertNil(s.bgi)
        XCTAssertNil(s.deviation)
        XCTAssertNil(s.recieved)

        let iaps = try XCTUnwrap(s.iaps)
        XCTAssertNil(iaps.aisfReasons)
        XCTAssertNil(iaps.maxSafeBasal)
        XCTAssertNil(iaps.units)
        XCTAssertFalse(iaps.overrideActive)
        XCTAssertEqual(iaps.totalDailyDose, 42.5)
        XCTAssertEqual(iaps.isf, 50)
        XCTAssertEqual(iaps.cr, 10)
        XCTAssertEqual(iaps.minPredBG, BoostDecision.decimal(try XCTUnwrap(v1.minPredBG), 1))
    }

    func testGlucoseInMmolWhereOref0GivesIt() throws {
        var inputs = rising().inputs
        inputs.profile.outUnits = .mmolL
        let decision = try decide(inputs)
        let s = try decision.suggestion(inputs: inputs, context: context)
        // ISF, target and the reason's glucose in mmol/L; bg, eventualBG and the predictions in mg/dL
        XCTAssertEqual(s.isf, Decimal(string: "2.8"))
        XCTAssertEqual(s.targetBG, Decimal(string: "5.6"))
        XCTAssertEqual(s.iaps?.isf, Decimal(string: "2.8"))
        XCTAssertEqual(s.iaps?.units, .mmolL)
        XCTAssertEqual(s.bg, 250)
        XCTAssertEqual(s.eventualBG, Int(try XCTUnwrap(decision.v1.eventualBG).rounded()))
        let minPred = BoostInputAssembly.roundHalfUp(try XCTUnwrap(decision.v1.minPredBG) / 18, 1)
        XCTAssertEqual(parseReason(s.reason)["minPredBG"], BoostCycle.fmt(minPred))
        XCTAssertEqual(s.iaps?.minPredBG, BoostDecision.decimal(minPred, 1))
    }

    // MARK: The reason

    func testReasonTokensParseAsTheAppParsesThem() throws {
        let f = rising()
        let s = try decide(f.inputs).suggestion(inputs: f.inputs, context: context)
        let parsed = parseReason(s.reason)
        XCTAssertEqual(parsed["ISF"].flatMap { Decimal(string: $0) }, s.iaps?.isf)
        XCTAssertEqual(parsed["CR"].flatMap { Decimal(string: $0) }, s.iaps?.cr)
        XCTAssertEqual(parsed["minPredBG"].flatMap { Decimal(string: $0) }, s.iaps?.minPredBG)
        XCTAssertEqual(parsed["Target"].flatMap { Decimal(string: $0) }, s.targetBG)

        let tags = reasonParts(s.reason)
        XCTAssertEqual(tags.first, "Boost")
        XCTAssertTrue(tags.contains("ISF: 50"), s.reason)
        XCTAssertTrue(tags.contains("Target: 100"), s.reason)
        // V1 lowered its target for the high glucose
        XCTAssertTrue(tags.contains("Dosing target: 80"), s.reason)
        XCTAssertFalse(reasonConclusion(s.reason).isEmpty, s.reason)
        // V1's own header is replaced, not repeated
        XCTAssertEqual(s.reason.components(separatedBy: "COB: ").count, 2)
        XCTAssertTrue(s.reason.contains("Microbolusing") || s.reason.contains("V6-ACTIVE"))
        XCTAssertFalse(s.reason.hasSuffix(" "))
    }

    func testThePopupConclusionIsV1sLastPartThenTheCyclesParts() {
        let v1 = "COB: 0, ISF: 50; Eventual BG 180 >= 100, insulinReq 1.2; setting 30m low temp of 0U/h. Microbolusing 0.7U. "
        let body = BoostDecision.suggestionBody(
            reason: v1
                + "V6-ACTIVE drove SMB 0.7U (base would=0.7U, state=CONFIRMED); V6 pre-meal skipped (target 72 ≥ current 72); "
                + "lowGate=closed: not computed yet; ",
            v1Reason: v1
        )
        XCTAssertEqual(
            body,
            "Eventual BG 180 >= 100, insulinReq 1.2; setting 30m low temp of 0U/h. Microbolusing 0.7U. "
                + "V6-ACTIVE drove SMB 0.7U (base would=0.7U, state=CONFIRMED). V6 pre-meal skipped (target 72 ≥ current 72). "
                + "lowGate=closed: not computed yet"
        )
        XCTAssertEqual(
            reasonConclusion("Boost, ISF: 50; " + body),
            "setting 30m low temp of 0U/h. Microbolusing 0.7U. V6-ACTIVE drove SMB 0.7U (base would=0.7U, state=CONFIRMED). "
                + "V6 pre-meal skipped (target 72 ≥ current 72). lowGate=closed: not computed yet"
        )

        // V1's text ending mid-sentence, then the cycle's separator; the cycle's reason starts with V1's readable text
        let low = "COB: 0, ISF: 50; minGuardBG 60 (UAM) < 70lowSuspend=1;  120m left and 0 ~ req 0U/hr: no temp required"
        XCTAssertEqual(
            BoostDecision.suggestionBody(
                reason: BoostReasonText.readableEngineReason(low)
                    + "; V6 override skipped (V1 low suspend, state=IDLE) — base SMB 0U; ",
                v1Reason: low
            ),
            "minGuardBG 60 (UAM) < 70. 120m left and 0 ~ req 0U/hr: no temp required. "
                + "V6 override skipped (V1 low suspend, state=IDLE) — base SMB 0U"
        )
        // V1 alone: as V1 wrote it
        XCTAssertEqual(
            BoostDecision.suggestionBody(reason: v1, v1Reason: v1),
            "Eventual BG 180 >= 100, insulinReq 1.2; setting 30m low temp of 0U/h. Microbolusing 0.7U."
        )
    }

    /// The popup shows the decision with the low gate after it while the gate holds a feature off; while it is open
    /// the reason leaves it out and the decision and its record keep it.
    func testThePopupShowsTheDecisionAndAClosedLowGate() throws {
        var settings = BoostSettings.enabledDefaults
        settings.v6ComposedFloor = true
        var inputs = rising().inputs
        let decision = "adj. req. rate: 11.72 to maxSafeBasal: 3, no temp, setting 3U/hr. "
            + "V6-ACTIVE drove SMB 1.15U (base would=1.15U, state=OBSERVING, non-meal-capped from 1.6U)"

        let closed = try BoostCycle.run(inputs, settings: settings, state: .initial).decision
        let s = try closed.suggestion(inputs: inputs, context: context)
        XCTAssertEqual(reasonConclusion(s.reason), decision + ". lowGate=closed: not computed yet")
        XCTAssertEqual(reasonParts(s.reason).first, "Boost")
        XCTAssertTrue(reasonParts(s.reason).contains("Dosing target: 80"), s.reason)

        inputs.lowExposureGate = BoostLowExposureGate(computedAt: inputs.clock, readings: 4000, below63: 4, below70: 12)
        let open = try BoostCycle.run(inputs, settings: settings, state: .initial).decision
        XCTAssertEqual(try reasonConclusion(open.suggestion(inputs: inputs, context: context).reason), decision)
        XCTAssertFalse(open.reason.contains("lowGate"), open.reason)
        XCTAssertEqual(open.lowExposureGate, "open (below 63: 0.1%, below 70: 0.3%)")
        let record = BoostDecisionRecord(date: inputs.clock, mode: .dosing, decision: open, enacted: nil)
        XCTAssertEqual(record.lowGate, "open (below 63: 0.1%, below 70: 0.3%)")
    }

    func testTheOverrideIsInTheReasonAsIAPSWritesIt() throws {
        let f = rising()
        let override = BoostSuggestionContext(
            reservoir: 100, totalDailyDose: nil, override: .init(percentage: 80, smbIsOff: true)
        )
        let s = try decide(f.inputs).suggestion(inputs: f.inputs, context: override)
        XCTAssertTrue(reasonParts(s.reason).contains("Override: 80. SMBs off. Target 100"))
        XCTAssertEqual(s.iaps?.overrideActive, true)
        XCTAssertNil(s.iaps?.totalDailyDose)
    }

    func testV1HeaderRemoval() {
        XCTAssertEqual(
            BoostDecision
                .withoutV1Header(
                    "Dosing sensitivity: 45 using current BG;COB: 0, ISF: 50, Target: 100; Eventual BG 180 >= 100, "
                ),
            "Dosing sensitivity: 45 using current BG;Eventual BG 180 >= 100, "
        )
        XCTAssertEqual(BoostDecision.withoutV1Header("CGM is calibrating"), "CGM is calibrating")
    }

    // MARK: Rate and units

    func testNoTempAndNoSMB() throws {
        let f = rising()
        var decision = try decide(f.inputs)
        decision.rate = nil
        decision.duration = 15
        decision.units = 0
        let s = try decision.suggestion(inputs: f.inputs, context: context)
        // the running temp stays and no bolus goes
        XCTAssertNil(s.rate)
        XCTAssertNil(s.duration)
        XCTAssertNil(s.units)
    }

    func testACancelIsKept() throws {
        let f = rising()
        var decision = try decide(f.inputs)
        decision.rate = 0
        decision.duration = 0
        let s = try decision.suggestion(inputs: f.inputs, context: context)
        XCTAssertEqual(s.rate, 0)
        XCTAssertEqual(s.duration, 0)
    }

    func testTheRateRoundsAsOref0AndStaysWithinTheMaxSafeBasal() throws {
        var decision = try decide(rising().inputs)
        decision.maxSafeBasal = 3
        decision.rate = 1.234
        XCTAssertEqual(try XCTUnwrap(decision.deliverableRate(model: nil)), 1.25, accuracy: 1E-12)
        decision.rate = 0.4126
        XCTAssertEqual(try XCTUnwrap(decision.deliverableRate(model: "754")), 0.425, accuracy: 1E-12)
        decision.rate = 12.34
        decision.maxSafeBasal = 20
        XCTAssertEqual(try XCTUnwrap(decision.deliverableRate(model: nil)), 12.3, accuracy: 1E-12)
        // rounding up would pass the max safe basal
        decision.maxSafeBasal = 1.24
        decision.rate = 1.24
        XCTAssertEqual(try XCTUnwrap(decision.deliverableRate(model: nil)), 1.2, accuracy: 1E-12)
        decision.rate = -1
        XCTAssertEqual(decision.deliverableRate(model: nil), 0)
        decision.rate = .nan
        XCTAssertNil(decision.deliverableRate(model: nil))
    }

    func testTheSMBStaysWithinMaxIOB() throws {
        var f = rising()
        f.iob = 1
        f.maxIOB = 1.3
        let decision = try decide(f.inputs)
        XCTAssertLessThanOrEqual(decision.units ?? 0, 0.3 + 1E-9)
    }

    func testTheTempStaysWithinTheMaxSafeBasal() throws {
        let decision = try decide(rising().inputs)
        // fixture: max basal 3, max daily basal 1 × 3, current basal 1 × 4
        XCTAssertEqual(decision.maxSafeBasal, 3)
        XCTAssertLessThanOrEqual(decision.rate ?? 0, 3)
    }

    func testNoV6DoseWhenV1Stops() throws {
        var inputs = rising().inputs
        // the newest reading 16 minutes old: V1 stops before deciding
        inputs.clock = inputs.clock.addingTimeInterval(15 * 60)
        let decision = try decide(inputs)
        XCTAssertNil(decision.v1.eventualBG)
        XCTAssertFalse(decision.v6Drove)
        XCTAssertNil(decision.units)
        XCTAssertTrue(decision.reason.contains("V6 skipped (V1 stopped)"))
        let s = try decision.suggestion(inputs: inputs, context: context)
        XCTAssertNil(s.units)
        XCTAssertEqual(s.deliverAt, inputs.clock)
    }

    // MARK: The middleware's built-in steps

    func testTheOverrideBasalPercentageScalesTheCurrentBasal() throws {
        var f = BoostFixture()
        f.dynamicVariables = BoostFixture.overrideVariables(percentage: 50)
        let a = try BoostInputAssembly.assemble(f.inputs, settings: BoostSettings())
        // before Boost's own profile percentage
        XCTAssertEqual(a.profileBasal, 0.5, accuracy: 1E-12)

        var variables = BoostFixture.overrideVariables(percentage: 50)
        variables.basal = false
        f.dynamicVariables = variables
        let unscaled = try BoostInputAssembly.assemble(f.inputs, settings: BoostSettings())
        XCTAssertEqual(unscaled.profileBasal, 1, accuracy: 1E-12)
    }

    func testAnExerciseTempTargetTurnsDynamicISFOff() {
        var profile = BoostFixture().profile
        profile.useNewFormula = true
        profile.temptargetSet = true
        profile.highTemptargetRaisesSensitivity = true
        profile.minBG = 120
        XCTAssertFalse(BoostInputAssembly.middlewareBuiltIns(profile).useNewFormula)
        profile.minBG = 110
        XCTAssertTrue(BoostInputAssembly.middlewareBuiltIns(profile).useNewFormula)
        profile.minBG = 120
        profile.temptargetSet = false
        XCTAssertTrue(BoostInputAssembly.middlewareBuiltIns(profile).useNewFormula)
    }

    // MARK: Preview and failure

    func testOnlyALoopCycleAdvancesTheState() throws {
        let f = rising()
        let prior = try BoostCycle.run(f.inputs, settings: BoostSettings(), state: .initial).state
        var later = f
        later.clock = f.clock.addingTimeInterval(300)
        later.glucose = [260] + f.glucose.dropLast()

        let preview = try BoostCycle.dose(later.inputs, settings: BoostSettings(), state: prior, context: context)
        XCTAssertEqual(preview.state, prior)
        let cycle = try BoostCycle.dose(
            later.inputs, settings: BoostSettings(), state: prior, context: context, advancesState: true
        )
        // the same suggestion, and the state a cycle keeps did move on
        XCTAssertEqual(preview.suggestion, cycle.suggestion)
        XCTAssertNotEqual(cycle.state, prior)
    }

    func testAThrowGivesNoSuggestion() {
        var inputs = rising().inputs
        inputs.iob = []
        XCTAssertThrowsError(
            try BoostCycle.dose(inputs, settings: BoostSettings(), state: .initial, context: context, advancesState: true)
        ) {
            XCTAssertEqual($0 as? BoostCycleError, .emptyIOB)
        }
    }
}
