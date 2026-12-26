import Foundation
@testable import OrefCore
import Testing

/// The Auto ISF stage's pieces on hand-made inputs. Expected values are the shipped bundle's for the same
/// inputs: 1 U/h (max 3), ISF 50, target 100, max IOB 5, 30 SMB and UAM minutes, a fixed SMB delivery ratio of
/// 0.5, Auto ISF's default settings, 0.5 U on board, an autosens ratio of 1, readings every 5 minutes back from
/// noon.
@Suite struct AutoISFTests {
    static let clock = ProfileCase.instant("2026-06-10T12:00:00Z")
    static let now = 1_781_092_800_000.0

    /// `count` readings `step` minutes apart back from noon, newest first; `value(k)` of the k-th.
    static func series(_ count: Int, step: Double = 5, _ value: (Double) -> Double) -> [Oref0.GlucoseReading] {
        (0 ..< count).map { index in
            let glucose = value(Double(index))
            return Oref0.GlucoseReading(date: now - Double(index) * step * 60000, glucose: glucose, sgv: glucose)
        }
    }

    static let settings = Oref0.AutoISFSettings(
        enableBGacceleration: true, bgAccelISFweight: 0, bgBrakeISFweight: 0.1, higherISFrangeWeight: 0,
        lowerISFrangeWeight: 0, postMealISFweight: 0, autoISFhourlyChange: 1, autoisfMin: 0.8, autoisfMax: 1.2,
        smbDeliveryRatioBGrange: 0, smbDeliveryRatioMin: 0.5, smbDeliveryRatioMax: 0.5, iobThresholdPercent: 100, b30: nil
    )

    static func inputs(_ glucose: [Oref0.GlucoseReading] = series(24) { _ in 150 }) -> Oref0.AutoISFInputs {
        Oref0.AutoISFInputs(
            settings: settings, sens: 50, minBG: 100, temptargetSet: false, overrideTarget: nil, exerciseSetting: false,
            currentBasal: 1, maxBasal: 3, maxIOB: 5, fixedSMBDeliveryRatio: 0.5, maxSMBBasalMinutes: 30,
            maxUAMSMBBasalMinutes: 30, mmolOut: false, glucose: glucose, fastGlucose: nil, currentIOB: 0.5,
            autosensRatio: 1, manualBolus: nil, clock: clock
        )
    }

    static func run(_ inputs: Oref0.AutoISFInputs, sourceLocation: SourceLocation = #_sourceLocation) throws -> Oref0.AutoISFRun {
        guard case let .ran(run) = try Oref0.autoISF(inputs) else {
            Issue.record("the stage did not run", sourceLocation: sourceLocation)
            throw CancellationError()
        }
        return run
    }

    static func statusLine(_ inputs: Oref0.AutoISFInputs) throws -> String? {
        try AutoISFLog.glucoseStatusLine(Oref0.autoISFGlucoseStatus(glucose: inputs.glucose, fastGlucose: inputs.fastGlucose))
    }

    // MARK: Number text

    @Test func numbersAreWrittenAsJavaScriptWritesThem() {
        let cases: [(Double, String)] = [
            (1.2, "1.2"), (50, "50"), (0.1, "0.1"), (-2.5, "-2.5"), (1E21, "1e+21"), (1E20, "100000000000000000000"),
            (123_456_789_012_345_680_000, "123456789012345680000"), (1.5E21, "1.5e+21"), (0.000001, "0.000001"),
            (1E-7, "1e-7"), (1.25E-7, "1.25e-7"), (0.0000012, "0.0000012"), (2.533333333333333, "2.533333333333333"),
            (0.1 + 0.2, "0.30000000000000004"), (Self.now, "1781092800000"), (5E-324, "5e-324"),
            (1.7976931348623157E308, "1.7976931348623157e+308"), (-0.0, "0"), (.nan, "NaN"), (.infinity, "Infinity"),
            (-.infinity, "-Infinity"), (100, "100"), (0.0000015, "0.0000015"), (1.005, "1.005"), (0.000123, "0.000123"),
            (-1E-7, "-1e-7"), (12345.6789, "12345.6789"), (1E-6 * 0.99, "9.9e-7")
        ]
        for (value, text) in cases {
            #expect(value.javaScriptText == text, "\(value)")
        }
    }

    // MARK: Glucose status

    /// A flat trace: no deltas, 115 minutes at the level, a fit of correlation 0.64 (no spread).
    @Test func aFlatTraceHasAParabolaOfCorrelation064() throws {
        #expect(
            try Self
                .statusLine(Self.inputs()) ==
                "glucose: 150, noise: 0 , delta: 0, short_avgdelta:  0, long_avgdelta: 0, cgmFlatMinutes: 60, date: 1781092800000, dura_ISF_minutes: 115, dura_ISF_average: 150, slope05 : 0, slope15: 0, slope40: 0, parabola_fit_correlation: 0.64, parabola_fit_minutes: 45, parabola_fit_last_delta: 0, parabola_fit_next_delta: 0, parabola_fit_a0: 150, parabola_fit_a1: 0, parabola_fit_a2: 0, bg_acceleration: 0"
        )
    }

    @Test func aParabolaIsFittedExactly() throws {
        let rising = Self.inputs(Self.series(24) { 200 - 3 * $0 })
        #expect(
            try Self
                .statusLine(rising) ==
                "glucose: 200, noise: 0 , delta: 3, short_avgdelta:  3, long_avgdelta: 3, cgmFlatMinutes: 0, date: 1781092800000, dura_ISF_minutes: 30, dura_ISF_average: 191, slope05 : 3, slope15: 3, slope40: 3, parabola_fit_correlation: 1, parabola_fit_minutes: 45, parabola_fit_last_delta: 3, parabola_fit_next_delta: 3, parabola_fit_a0: 200, parabola_fit_a1: 3, parabola_fit_a2: 0, bg_acceleration: 0"
        )
        let minimum = Self.inputs(Self.series(24) { 150 - 4 * $0 + $0 * $0 })
        #expect(
            try Self
                .statusLine(minimum) ==
                "glucose: 150, noise: 0 , delta: 3, short_avgdelta:  2, long_avgdelta: -2, cgmFlatMinutes: 0, date: 1781092800000, dura_ISF_minutes: 25, dura_ISF_average: 149.17, slope05 : 3, slope15: 1, slope40: -4, parabola_fit_correlation: 1, parabola_fit_minutes: 45, parabola_fit_last_delta: 3, parabola_fit_next_delta: 5, parabola_fit_a0: 150, parabola_fit_a1: 4, parabola_fit_a2: 1, bg_acceleration: 2"
        )
        let status = try Oref0.autoISFGlucoseStatus(glucose: minimum.glucose, fastGlucose: nil).rounded
        #expect(status.rSquared == 1 && status.a2 == 1 && status.duraP == 45 && status.duraISFAverage == 149.1667)
    }

    /// With more than 3 readings at 1 minute, those are fitted (back 29 minutes); with 3 or fewer the 5-minute
    /// ones; with 1-minute readings covering under 10 minutes there is no fit.
    @Test func oneMinuteReadingsAreFittedWhenThereAreMoreThan3() throws {
        var fast = Self.inputs()
        fast.fastGlucose = Self.series(30, step: 1) { 150 - 1.5 * $0 + 0.05 * $0 * $0 }
        #expect(
            try Self.statusLine(fast)?
                .hasSuffix(
                    "parabola_fit_correlation: 1, parabola_fit_minutes: 29, parabola_fit_last_delta: 6.25, parabola_fit_next_delta: 8.75, parabola_fit_a0: 150, parabola_fit_a1: 7.5, parabola_fit_a2: 1.25, bg_acceleration: 2.5"
                ) ==
                true
        )
        fast.fastGlucose = Self.series(8, step: 1) { 150 - 1.5 * $0 }
        #expect(
            try Self.statusLine(fast)?
                .hasSuffix(
                    "parabola_fit_correlation: 0, parabola_fit_minutes: 0, parabola_fit_last_delta: 0, parabola_fit_next_delta: 0, parabola_fit_a0: 0, parabola_fit_a1: 0, parabola_fit_a2: 0, bg_acceleration: 0"
                ) ==
                true
        )
        fast.fastGlucose = Self.series(3, step: 1) { 150 - 1.5 * $0 }
        #expect(
            try Self.statusLine(fast)?
                .hasSuffix(
                    "parabola_fit_correlation: 0.64, parabola_fit_minutes: 45, parabola_fit_last_delta: 0, parabola_fit_next_delta: 0, parabola_fit_a0: 150, parabola_fit_a1: 0, parabola_fit_a2: 0, bg_acceleration: 0"
                ) ==
                true
        )
    }

    /// A calibration stops the deltas (0 when it is the second reading) but is fitted.
    @Test func aCalibrationStopsTheDeltas() throws {
        var glucose = [
            Oref0.GlucoseReading(date: Self.now, glucose: 150, sgv: 150),
            Oref0.GlucoseReading(date: Self.now - 300_000, glucose: 140, sgv: 140, isCalibration: true)
        ]
        glucose += Self.series(22) { 130 - $0 }.map {
            Oref0.GlucoseReading(date: $0.date - 600_000, glucose: $0.glucose, sgv: $0.sgv)
        }
        #expect(
            try Self
                .statusLine(Self.inputs(glucose)) ==
                "glucose: 150, noise: 0 , delta: 0, short_avgdelta:  0, long_avgdelta: 0, cgmFlatMinutes: 0, date: 1781092800000, dura_ISF_minutes: 5, dura_ISF_average: 145, slope05 : 10, slope15: 7.3, slope40: 2.65, parabola_fit_correlation: 0.9871, parabola_fit_minutes: 20, parabola_fit_last_delta: 11.29, parabola_fit_next_delta: 15.14, parabola_fit_a0: 150.26, parabola_fit_a1: 13.21, parabola_fit_a2: 1.93, bg_acceleration: 3.86"
        )
    }

    /// An error code is left out of the deltas but fitted, and counts towards the duration.
    @Test func anErrorCodeIsFitted() throws {
        var glucose = Self.series(24) { 150 + 2 * $0 }
        glucose[3].glucose = 38
        glucose[3].sgv = 38
        #expect(
            try Self
                .statusLine(Self.inputs(glucose)) ==
                "glucose: 150, noise: 0 , delta: -2, short_avgdelta:  -2, long_avgdelta: -2, cgmFlatMinutes: 5, date: 1781092800000, dura_ISF_minutes: 10, dura_ISF_average: 152, slope05 : -2, slope15: 33.4, slope40: -3.97, parabola_fit_correlation: 0.9286, parabola_fit_minutes: 15, parabola_fit_last_delta: -25.6, parabola_fit_next_delta: -84.6, parabola_fit_a0: 144.1, parabola_fit_a1: -55.1, parabola_fit_a2: -29.5, bg_acceleration: -59"
        )
    }

    /// A gap over 11 minutes within the first 3 readings leaves no fit: its minutes are those before the gap.
    @Test func aGapEarlyLeavesNoFit() throws {
        var glucose = Self.series(24) { 150 + 2 * $0 }
        glucose.removeSubrange(2 ..< 4)
        #expect(
            try Self
                .statusLine(Self.inputs(glucose)) ==
                "glucose: 150, noise: 0 , delta: -2, short_avgdelta:  -2, long_avgdelta: -2, cgmFlatMinutes: 5, date: 1781092800000, dura_ISF_minutes: 5, dura_ISF_average: 151, slope05 : -2, slope15: -2, slope40: -2, parabola_fit_correlation: 0, parabola_fit_minutes: 5, parabola_fit_last_delta: 0, parabola_fit_next_delta: 0, parabola_fit_a0: 0, parabola_fit_a1: 0, parabola_fit_a2: 0, bg_acceleration: 0"
        )
    }

    /// A reading's `sgv` stands in for a `glucose` of 0.
    @Test func sgvStandsInForAMissingValue() throws {
        var glucose = Self.series(24) { 150 + $0 }
        glucose[0].glucose = 0
        #expect(
            try Self
                .statusLine(Self.inputs(glucose)) ==
                "glucose: 150, noise: 0 , delta: -1, short_avgdelta:  -1, long_avgdelta: -1, cgmFlatMinutes: 10, date: 1781092800000, dura_ISF_minutes: 75, dura_ISF_average: 157.5, slope05 : -1, slope15: -1, slope40: -1, parabola_fit_correlation: 1, parabola_fit_minutes: 45, parabola_fit_last_delta: -1, parabola_fit_next_delta: -1, parabola_fit_a0: 150, parabola_fit_a1: -1, parabola_fit_a2: 0, bg_acceleration: 0"
        )
    }

    /// No readings: all 0; one: its value; of two or more, none with a value: an error.
    @Test func fewReadings() throws {
        #expect(try Oref0.autoISFGlucoseStatus(glucose: [], fastGlucose: nil) == .empty)
        let one = try Oref0.autoISFGlucoseStatus(glucose: Self.series(1) { _ in 150 }, fastGlucose: nil)
        #expect(one.basis == .oneReading && one.glucose == 150 && one.duraISFAverage == 150 && one.rSquared == 0)
        let none = [
            Oref0.GlucoseReading(date: Self.now, glucose: 0, sgv: 0),
            Oref0.GlucoseReading(date: Self.now - 300_000, glucose: nil, sgv: nil)
        ]
        #expect(throws: AutoISFError.noGlucoseValue) { try Oref0.autoISFGlucoseStatus(glucose: none, fastGlucose: nil) }

        var empty = Self.inputs([])
        var run = try Self.run(empty)
        #expect(
            run.ratio == 1 && run.messages
                .joined(separator: ". ") ==
                "bg_acce: 0. Acce_ISF bypassed: correlation 0 is too low. Post Prandial ISF adaptation bypassed: average glucose < 100+10. Dura ISF bypassed: BG is only 0 min at level 0. Auto ISF does not modify. Auto ISF = Autosens"
        )
        empty.glucose = Self.series(1) { _ in 150 }
        run = try Self.run(empty)
        #expect(
            run.messages
                .joined(separator: ". ") ==
                "bg_acce: 0. Acce_ISF bypassed: correlation 0 is too low. Post Prandial ISF adaptation: 1. Dura ISF bypassed: BG is only 0 min at level 150. Auto ISF does not modify. Auto ISF = Autosens"
        )
    }

    // MARK: Ratio

    /// Above the target: the level's part (weighted), the duration at the level, held at the maximum.
    @Test func aHighLevelIsLimitedByTheMaximum() throws {
        var inputs = Self.inputs()
        inputs.settings.higherISFrangeWeight = 0.3
        let run = try Self.run(inputs)
        #expect(run.bg == 1.1125 && run.final == 1.2 && run.ratio == 1.2)
        #expect(
            run.messages
                .joined(separator: ". ") ==
                "bg_acce: 0. Acce_ISF bypassed: correlation 0.64 is too low. Post Prandial ISF adaptation: 1. Dura ISF adaptation: 1.96 because ISF 50 did not do it for 115 min. Strongest autoISF factor 1.96 limited by autoISF_max 1.2"
        )
        #expect(run.reasons == ["acce: 1", "bg: 1.11", "dura: 1.96", "pp: 1"])
        #expect(run.decisions.contains(.highBG) && run.decisions.contains(.limitedByMax))

        inputs.mmolOut = true
        let mmol = try Self.run(inputs)
        #expect(mmol.oldISF == 2.8 && mmol.messages[3] == "Dura ISF adaptation: 1.96 because ISF 2.8 did not do it for 115 min")
    }

    /// Below the target the level's part is returned at once, without the others.
    @Test func aLowLevelReturnsAtOnce() throws {
        var inputs = Self.inputs(Self.series(24) { _ in 80 })
        inputs.settings.lowerISFrangeWeight = 0.5
        let run = try Self.run(inputs)
        #expect(run.ratio == 0.8 && run.bg == 0.8 && run.dura == 1 && run.pp == 1)
        #expect(run.messages == ["bg_acce: 0", "BG-ISF < 1", "liftISF: 0.8(minimal)"])
        #expect(run.reasons == ["acce: 1", "bg: 0.8", "dura: 1", "pp: 1"])

        inputs.glucose = Self.series(24) { _ in 60 }
        inputs.settings.lowerISFrangeWeight = 1
        let limited = try Self.run(inputs)
        #expect(limited.ratio == 0.8 && limited.bg == 0.5)
        #expect(limited.messages.suffix(2) == ["liftISF: 0.5(minimal)", "Weakest autoISF factor 0.5 limited by autoISF_min 0.8"])
    }

    /// A rise after a meal: delta times the weight.
    @Test func aRiseAddsThePostMealPart() throws {
        var inputs = Self.inputs(Self.series(24) { 200 - 3 * $0 })
        inputs.settings.postMealISFweight = 0.05
        inputs.settings.higherISFrangeWeight = 0.2
        let run = try Self.run(inputs)
        #expect(run.pp == 1.15 && run.ratio == 1.2)
        #expect(run.reasons == ["acce: 1", "bg: 1.14", "dura: 1.46", "pp: 1.15"])
    }

    /// The acceleration: rising faster (away from the target) by the acceleration weight; falling faster by
    /// the brake weight, which weakens the strongest part.
    @Test func theAccelerationWeighsTheFit() throws {
        var rising = Self.inputs(Self.series(24) { 150 - 4 * $0 + $0 * $0 })
        rising.settings.bgAccelISFweight = 0.15
        let up = try Self.run(rising)
        #expect(AutoISFStage.round(up.acce, 2) == 1.3 && up.ratio == 1.2)
        #expect(up.messages.prefix(2) == ["bg_acce: 2", "Parabolic fit, acce-ISF: 1.3"] && up.decisions.contains(.fitSawMin))

        var falling = Self.inputs(Self.series(24) { 150 + 4 * $0 - $0 * $0 })
        falling.settings.bgAccelISFweight = 0.15
        falling.settings.bgBrakeISFweight = 0.35
        let down = try Self.run(falling)
        #expect(down.ratio == 0.8 && down.final == 0.8)
        #expect(
            down.messages
                .joined(separator: ". ") ==
                "bg_acce: -2. Parabolic fit, acce-ISF: 0.3. Post Prandial ISF adaptation bypassed: no rise or too short lived. Dura ISF adaptation: 1.21 because ISF 50 did not do it for 25 min. Strongest autoISF factor 1.21 weakened to 0.36 as bg decelerates already. Weakest autoISF factor 0.36 limited by autoISF_min 0.8"
        )
    }

    /// A fit predicting a minimum below the target within 30 minutes brakes.
    @Test func aMinimumBelowTheTargetBrakes() throws {
        var inputs = Self.inputs(Self.series(24) { 110 + 3 * $0 + 0.3 * $0 * $0 })
        inputs.minBG = 110
        inputs.settings.bgBrakeISFweight = 0.4
        inputs.settings.bgAccelISFweight = 0.1
        let run = try Self.run(inputs)
        #expect(run.ratio == 0.8 && run.decisions.contains(.brake))
        #expect(
            run.messages
                .joined(separator: ". ") ==
                "bg_acce: 0.6. Parabolic fit prediction of min 103 in about 25 min. Parabolic fit: BG below target soon, BG brake of 0.4. Parabolic fit, acce-ISF: 0.76. Post Prandial ISF adaptation bypassed: average glucose < 110+10. Dura ISF bypassed: avg. glucose 114 below target 116. Strongest autoISF factor 1 weakened to 0.76 as bg decelerates already. Weakest autoISF factor 0.76 limited by autoISF_min 0.8"
        )
    }

    /// The duration at a high level, unlimited, and the final factor unrounded.
    @Test func theDurationAtALevel() throws {
        var inputs = Self.inputs(Self.series(24) { _ in 180 })
        inputs.settings.autoisfMax = 3
        let run = try Self.run(inputs)
        #expect(run.final?.javaScriptText == "2.533333333333333" && run.ratio == 2.53)
    }

    /// With an override target above 6 the ratio is worked out against it, a temp target set or not.
    @Test func anOverrideTargetIsUsedOverATempTarget() throws {
        var inputs = Self.inputs(Self.series(24) { _ in 130 })
        inputs.settings.lowerISFrangeWeight = 0.5
        inputs.settings.higherISFrangeWeight = 0.3
        inputs.temptargetSet = true
        inputs.minBG = 80
        inputs.overrideTarget = 140
        let run = try Self.run(inputs)
        #expect(run.ratio == 0.85 && run.messages == [
            "bg_acce: 0",
            "Acce_ISF bypassed: correlation 0.64 is too low",
            "BG-ISF < 1",
            "liftISF: 0.85(minimal)"
        ])
    }

    /// Nothing adapts the ratio: 1, and equal to autosens.
    @Test func nothingModifiesTheRatio() throws {
        let run = try Self.run(Self.inputs(Self.series(24) { _ in 95 }))
        #expect(run.ratio == 1 && run.final == nil)
        #expect(run.messages.suffix(2) == ["Auto ISF does not modify", "Auto ISF = Autosens"])
    }

    // MARK: Exits

    @Test func exerciseAndMissingAutosens() throws {
        var inputs = Self.inputs()
        inputs.exerciseSetting = true
        inputs.temptargetSet = true
        inputs.minBG = 118
        guard case .disabledByExercise = try Oref0.autoISF(inputs) else {
            Issue.record("not stopped by exercise")
            return
        }
        inputs.minBG = 117
        #expect(try Self.run(inputs).ratio == 1.2)
        inputs.overrideTarget = 118
        #expect(
            try Oref0
                .autoISF(inputs) == .disabledByExercise(Oref0.autoISFGlucoseStatus(glucose: inputs.glucose, fastGlucose: nil))
        )

        inputs = Self.inputs()
        inputs.autosensRatio = nil
        #expect(throws: AutoISFError.missingAutosens) { try Oref0.autoISF(inputs) }
    }

    // MARK: SMB delivery ratio

    @Test func smbDeliveryRatio() throws {
        func ratio(glucose: Double, range: Double, min: Double, max: Double) throws -> Double {
            var inputs = Self.inputs(Self.series(24) { _ in glucose })
            inputs.settings.smbDeliveryRatioBGrange = range
            inputs.settings.smbDeliveryRatioMin = min
            inputs.settings.smbDeliveryRatioMax = max
            return try Self.run(inputs).smbDeliveryRatio
        }
        #expect(try ratio(glucose: 120, range: 40, min: 0.5, max: 1) == 0.75)
        // a range under 10 is read as mmol/L
        #expect(try ratio(glucose: 120, range: 9, min: 1, max: 0.5) == 0.56)
        #expect(try ratio(glucose: 120, range: -20, min: 0.4, max: 0.8) == 0.8)
        #expect(try ratio(glucose: 95, range: 40, min: 0.4, max: 0.8) == 0.4)
        #expect(try ratio(glucose: 300, range: 40, min: 0.4, max: 0.8) == 0.8)
        #expect(try ratio(glucose: 300, range: 0, min: 0.4, max: 0.8) == 0.5)
    }

    // MARK: IOB threshold

    @Test func iobThreshold() throws {
        var inputs = Self.inputs()
        inputs.settings.iobThresholdPercent = 50
        inputs.currentIOB = 2.5
        var run = try Self.run(inputs)
        #expect(!run.microbolusAllowed && run.reasons.last == "SMBs disabled (threshold)")

        inputs.currentIOB = 2.2
        inputs.maxUAMSMBBasalMinutes = 120
        run = try Self.run(inputs)
        #expect(run.microbolusAllowed && run.maxSMBBasalMinutes == nil && run.maxUAMSMBBasalMinutes == 63)
        #expect(run.reasons.last == "Max UAM: 120 \u{2192} 63")

        inputs.maxSMBBasalMinutes = 90
        run = try Self.run(inputs)
        #expect(run.maxSMBBasalMinutes == 63 && run.reasons.suffix(2) == ["Max SMB: 90 \u{2192} 63", "Max UAM: 120 \u{2192} 63"])

        inputs.currentIOB = nil
        run = try Self.run(inputs)
        #expect(run.microbolusAllowed && run.decisions.contains(.iobMissing) && run.maxUAMSMBBasalMinutes == nil)
    }

    // MARK: B30

    @Test func b30() throws {
        var inputs = Self.inputs(Self.series(24) { _ in 120 })
        inputs.settings.b30 = Oref0.B30Settings(
            closedLoop: true, targetLevel: 100, duration: 30, startBolus: 1.5, factor: 5, upperDelta: 8, upperLimit: 130
        )
        inputs.temptargetSet = true
        inputs.minBG = 90
        inputs.manualBolus = Oref0.ManualBolus(date: Self.clock.addingTimeInterval(-12.5 * 60), amount: 2)
        var run = try Self.run(inputs)
        #expect(run.b30Rate == 3 && !run.microbolusAllowed)
        #expect(run.messages.prefix(2) == ["SMBs disabled (B30)", "B30 active, min remaining: 17.5"])
        #expect(run.reasons.first == "B30 Active")

        inputs.currentBasal = 0.45
        inputs.settings.b30?.factor = 3
        run = try Self.run(inputs)
        #expect(run.b30Rate == 1.35)

        inputs.manualBolus?.amount = 1
        #expect(try Self.run(inputs).b30Rate == nil)
        inputs.manualBolus = Oref0.ManualBolus(date: Self.clock.addingTimeInterval(-30 * 60 - 4), amount: 2)
        #expect(try Self.run(inputs).b30Rate == nil)
        inputs.manualBolus = Oref0.ManualBolus(date: Self.clock.addingTimeInterval(-30 * 60 - 2), amount: 2)
        #expect(try Self.run(inputs).b30Rate == 1.35)
        // a temp target at or above the level
        inputs.minBG = 100
        #expect(try Self.run(inputs).b30Rate == nil)
    }
}

/// The stage's log lines Swift can write.
enum AutoISFLog {
    /// The glucose status line the stage writes (`glucose: …, bg_acceleration: …`); nil without readings or
    /// with one.
    static func glucoseStatusLine(_ status: Oref0.AutoISFGlucoseStatus) -> String? {
        guard status.basis == .readings else { return nil }
        func r(_ value: Double, _ digits: Int) -> String {
            AutoISFStage.round(value, digits).javaScriptText
        }
        return "glucose: " + r(status.glucose, 0) + ", noise: 0 , delta: " + r(status.delta, 0)
            + ", short_avgdelta:  " + r(status.shortAvgDelta, 2) + ", long_avgdelta: " + r(status.longAvgDelta, 2)
            + ", cgmFlatMinutes: " + r(status.cgmFlatMinutes, 0) + ", date: " + status.date.javaScriptText
            + ", dura_ISF_minutes: " + r(status.duraISFMinutes, 0) + ", dura_ISF_average: " + r(status.duraISFAverage, 2)
            + ", slope05 : " + r(status.slope05, 2) + ", slope15: " + r(status.slope15, 2)
            + ", slope40: " + r(status.slope40, 2) + ", parabola_fit_correlation: " + r(status.rSquared, 4)
            + ", parabola_fit_minutes: " + r(status.duraP, 2) + ", parabola_fit_last_delta: " + r(status.deltaPl, 2)
            + ", parabola_fit_next_delta: " + r(status.deltaPn, 2) + ", parabola_fit_a0: " + r(status.a0, 2)
            + ", parabola_fit_a1: " + r(status.a1, 2) + ", parabola_fit_a2: " + r(status.a2, 2)
            + ", bg_acceleration: " + r(status.bgAcceleration, 2)
    }
}
