import Foundation
@testable import OrefCore
@testable import OrefIAPS
import OrefModels
import Testing

/// The dosing decision's pieces, with the values the JavaScript gives for the same inputs.
@Suite struct DetermineBasalTests {
    static let noon = Date(timeIntervalSince1970: 1_781_092_800)

    /// 1 U/h, ISF 50, CR 10, target 100–110, max IOB 5, max basal 4; no SMB preference; glucose flat at `bg`;
    /// 48 IOB ticks without insulin; no carbs, no autosens, no temp running.
    static func inputs(bg: Double = 150, change: (inout Oref0.DetermineBasalInputs) -> Void = unchanged)
        -> Oref0.DetermineBasalInputs
    {
        let profile = Oref0.DetermineBasalProfile(
            currentBasal: 1, sens: 50, carbRatio: 10, minBG: 100, maxBG: 110, temptargetSet: false, maxIOB: 5,
            maxBasal: 4, maxDailyBasal: 1, maxDailySafetyMultiplier: 3, currentBasalSafetyMultiplier: 4,
            autosensMax: 1.2, highTemptargetRaisesSensitivity: false, lowTemptargetLowersSensitivity: false,
            exerciseMode: false, halfBasalExerciseTarget: 160, sensitivityRaisesTarget: false,
            resistanceLowersTarget: false, noisyCGMTargetMultiplier: 1.3, thresholdSetting: 65, skipNeutralTemps: false,
            enableUAM: false, enableSMBAlways: false, enableSMBWithCOB: false, enableSMBAfterCarbs: false,
            enableSMBWithTemptarget: false, enableSMBHighBG: false, enableSMBHighBGTarget: 140,
            allowSMBWithHighTemptarget: false, maxSMBBasalMinutes: 30, maxUAMSMBBasalMinutes: 30, smbInterval: 3,
            bolusIncrement: 0.1, smbDeliveryRatio: 0.5, maxDeltaBGThreshold: 0.2, carbsReqThreshold: 1,
            remainingCarbsCap: 90, remainingCarbsFraction: 1, mmolOut: false, model: nil
        )
        var inputs = Oref0.DetermineBasalInputs(
            glucoseStatus: Oref0.GlucoseStatus(
                glucose: bg, delta: 0, shortAvgDelta: 0, longAvgDelta: 0, noise: .nan, date: noon.timeIntervalSince1970 * 1000
            ),
            currentTemp: Oref0.CurrentTemp(rate: 0, duration: 0),
            iob: Array(repeating: Oref0.DetermineBasalIOB(iob: 0, activity: 0, zeroTempActivity: 0), count: 48),
            lastBolusTime: 0,
            lastTemp: Oref0.DetermineBasalLastTemp(rate: nil, date: 0, duration: nil),
            profile: profile,
            autosensRatio: nil,
            meal: Oref0.DetermineBasalMeal(
                carbs: 0, mealCOB: 0, slopeFromMaxDeviation: 0, slopeFromMinDeviation: 0, lastCarbTime: 0, bwFound: false,
                bwCarbs: 0
            ),
            microBolusAllowed: true,
            reservoir: 100,
            clock: LocalClock(now: noon, timeZone: .gmt),
            recordsLog: true
        )
        change(&inputs)
        return inputs
    }

    static func unchanged(_: inout Oref0.DetermineBasalInputs) {}

    // MARK: Numbers

    /// Under 1 U/h to 1/20 (1/40 on a model ending in 54 or 23), under 10 to 1/20, else to 1/10; halves up.
    @Test func basalsAreRoundedForThePump() {
        let expected: [(Double, Double, Double)] = [
            (0.0125, 0, 0.025), (0.0375, 0.05, 0.05), (0.4875, 0.5, 0.5), (0.975, 1, 0.975), (0.9875, 1, 1), (1.025, 1.05, 1.05),
            (1.075, 1.1, 1.1), (2.675, 2.7, 2.7), (9.975, 10, 10), (10.05, 10.1, 10.1), (10.15, 10.2, 10.2), (12.25, 12.3, 12.3),
            (0.30000000000000004, 0.3, 0.3)
        ]
        for (rate, twentieths, fortieths) in expected {
            #expect(DetermineBasalRun.roundBasal(rate, model: "722") == twentieths, "\(rate)")
            #expect(DetermineBasalRun.roundBasal(rate, model: nil) == twentieths, "\(rate)")
            #expect(DetermineBasalRun.roundBasal(rate, model: "523") == fortieths, "\(rate)")
        }
        #expect(DetermineBasalRun.roundBasal(-0.0125, model: nil).javaScriptText == "0")
    }

    /// `toFixed(2)`: the double's exact value rounded, halves away from zero.
    @Test func twoDecimalsAreTheDoublesDigits() {
        let expected: [(Double, String)] = [
            (1.005, "1.00"), (0.125, "0.13"), (-0.001, "-0.00"), (2.675, "2.67"), (0.045, "0.04"), (-0.0, "0.00"),
            (1.4999999999999998, "1.50"), (123.455, "123.45"), (.nan, "NaN")
        ]
        for (value, text) in expected {
            #expect(DetermineBasalRun.fixed2(value) == text, "\(value)")
        }
    }

    // MARK: Glucose status

    static let minute = 60000.0
    static let now = 1_781_092_800_000.0

    /// Readings without a value or of 0 are dropped (sgv stands in); 38 is skipped; the windows' averages
    /// to 2 decimals; noise from the newest.
    @Test func glucoseStatusReadsTheWindows() throws {
        let readings = [
            Oref0.CGMReading(date: Self.now, glucose: 150, sgv: nil, noise: 1),
            Oref0.CGMReading(date: Self.now - Self.minute, glucose: 0, sgv: 149),
            Oref0.CGMReading(date: Self.now - 5 * Self.minute - 7000, glucose: 145, sgv: nil),
            Oref0.CGMReading(date: Self.now - 10 * Self.minute, glucose: nil, sgv: 141),
            Oref0.CGMReading(date: Self.now - 15 * Self.minute, glucose: 38, sgv: nil),
            Oref0.CGMReading(date: Self.now - 20 * Self.minute, glucose: 120, sgv: nil),
            Oref0.CGMReading(date: Self.now - 30 * Self.minute, glucose: 111, sgv: nil),
            Oref0.CGMReading(date: Self.now - 41 * Self.minute, glucose: 100, sgv: nil),
            Oref0.CGMReading(date: Self.now - 50 * Self.minute, glucose: 90, sgv: nil)
        ]
        var log: [String]? = []
        let status = try Oref0.glucoseStatus(readings, log: &log)
        #expect(status == Oref0.GlucoseStatus(
            glucose: 150, delta: 4.89, shortAvgDelta: 4.69, longAvgDelta: 6.7, noise: 1, date: Self.now
        ))
        #expect(log == [])
    }

    /// A calibration ends the scan; without a reading in the last window `delta` is the short average.
    @Test func aCalibrationEndsTheScan() throws {
        let readings = [
            Oref0.CGMReading(date: Self.now, glucose: 0, sgv: 100),
            Oref0.CGMReading(date: Self.now - 12 * Self.minute, glucose: 106, sgv: nil),
            Oref0.CGMReading(date: Self.now - 16 * Self.minute, glucose: 110, sgv: nil, isCalibration: true),
            Oref0.CGMReading(date: Self.now - 25 * Self.minute, glucose: 120, sgv: nil)
        ]
        var log: [String]?
        let status = try Oref0.glucoseStatus(readings, log: &log)
        #expect(status.glucose == 100 && status.delta == -2.5 && status.shortAvgDelta == -2.5 && status.longAvgDelta == 0)
        #expect(status.noise.isNaN)
        let one = try Oref0.glucoseStatus([Oref0.CGMReading(date: Self.now, glucose: 99, sgv: nil)], log: &log)
        #expect(one.delta == 0 && one.shortAvgDelta == 0 && one.longAvgDelta == 0 && one.glucose == 99)
    }

    @Test func noReadingWithAValueFails() {
        var log: [String]?
        #expect(throws: DetermineBasalError.noGlucose) {
            try Oref0.glucoseStatus([Oref0.CGMReading(date: Self.now, glucose: 0, sgv: nil)], log: &log)
        }
        #expect(throws: DetermineBasalError.noGlucose) { try Oref0.glucoseStatus([], log: &log) }
    }

    // MARK: The decision

    /// Above the target with no temp running: a high temp for the insulin required, the reason opened by the
    /// summary.
    @Test func aboveTheTargetSetsAHighTemp() {
        let result = Oref0.determineBasal(Self.inputs())
        #expect(
            result.reason == "COB: 0, Dev: 0, BGI: 0, ISF: 50, CR: 10, minPredBG: 150, minGuardBG: 150, IOBpredBG: 150; "
                + "Eventual BG 150 >= 110, no temp, setting 2.8U/hr. "
        )
        #expect(result.rate == 2.8 && result.duration == 30 && result.insulinReq == 0.9 && result.eventualBG == 150)
        #expect(result.predBGs?.iob.count == 13 && result.predBGs?.zt.count == 48 && result.predBGs?.cob == nil)
        #expect(result.tick == "0" && result.targetBG == 105 && result.sensitivityRatio == nil)
    }

    /// In range: the profile basal as a temp is a neutral temp, written after ". ", which gives ". . ".
    @Test func aNeutralTempDoublesThePeriod() {
        let result = Oref0.determineBasal(Self.inputs(bg: 105))
        let neutral =
            "105-105 in range: no temp required; setting current basal of 1 as temp. . Setting neutral temp basal of 1U/hr"
        #expect(result.reason?.hasSuffix(neutral) == true)
        #expect(result.rate == 1 && result.duration == 30)
        let skipping = Oref0.determineBasal(Self.inputs(bg: 105) { $0.profile.skipNeutralTemps = true })
        let skipped = "as temp. . Suggested rate is same as profile rate, no temp basal is active, doing nothing"
        #expect(skipping.reason?.hasSuffix(skipped) == true)
        #expect(skipping.rate == nil && skipping.duration == nil)
    }

    /// A neutral temp is the unrounded profile basal: a rounded rate never equals 1.2400000000000002.
    @Test func theNeutralCheckReadsTheUnroundedBasal() {
        let result = Oref0.determineBasal(Self.inputs(bg: 105) { $0.profile.currentBasal = 1.2400000000000002 })
        #expect(result.reason?.hasSuffix("setting current basal of 1.25 as temp. ") == true)
        #expect(result.rate == 1.25)
    }

    /// The CGM check stops with a reason that was never set: "undefined".
    @Test func aCGMStopStartsWithUndefined() {
        let result = Oref0.determineBasal(Self.inputs(bg: 38))
        #expect(result.reason == "undefined. Temp 0 <= current basal 1U/hr; doing nothing. ")
        #expect(result.deliverAt == nil && result.temp == nil && result.rate == nil)
        let high = Oref0.determineBasal(Self.inputs(bg: 38) { $0.currentTemp = Oref0.CurrentTemp(rate: 2, duration: 20) })
        #expect(high.reason == "undefined. Replacing high temp basal of 2 with neutral temp of 1")
        #expect(high.rate == 1 && high.duration == 30 && high.deliverAt == Self.now)
    }

    /// Answers without a reason: one IOB tick; an eventual BG that is not a number (an autosens ratio of 0).
    @Test func errorAnswersHaveNoReason() {
        let one = Oref0.determineBasal(Self.inputs { $0.iob = Array($0.iob.prefix(1)) })
        #expect(one.reason == nil && one.error == "Error: iob_data missing some property. " && one.deliverAt == nil)
        let nan = Oref0.determineBasal(Self.inputs { $0.autosensRatio = 0 })
        #expect(nan.reason == nil && nan.error == "Error: could not calculate eventualBG. ")
        #expect(nan.temp == "absolute" && nan.deliverAt == Self.now)
    }

    /// A running temp other than the history's is cancelled before any prediction.
    @Test func aTempOtherThanTheHistorysIsCancelled() {
        let result = Oref0.determineBasal(Self.inputs {
            $0.currentTemp = Oref0.CurrentTemp(rate: 2, duration: 20)
            $0.lastTemp = Oref0.DetermineBasalLastTemp(rate: 1.5, date: Self.now - 15 * Self.minute, duration: 30)
        })
        #expect(result.reason == "Warning: currenttemp rate 2 != lastTemp rate 1.5 from pumphistory; canceling temp")
        #expect(result.rate == 0 && result.duration == 0 && result.predBGs == nil && result.eventualBG == nil)
    }

    /// The max safe basal: max basal, 3 × max daily basal and 4 × current basal, NaN multipliers read as 3 and 4.
    @Test func theMaxSafeBasalHasDefaultMultipliers() {
        let run = DetermineBasalRun(inputs: Self.inputs {
            $0.profile.maxBasal = 10
            $0.profile.maxDailySafetyMultiplier = .nan
            $0.profile.currentBasalSafetyMultiplier = .nan
            $0.profile.maxDailyBasal = 1.5
        })
        #expect(run.maxSafeBasal == 4)
    }

    // MARK: iAPS

    #if canImport(JavaScriptCore)
        /// Dynamic ISF, logarithmic: round(ISF × factor × TDD × ln(BG / 55 + 1) / 1800, 2) as the autosens ratio.
        @Test func dynamicISFLogarithmic() throws {
            let input = try Self.dynamicCase(sigmoid: false, glucose: 150, adjustmentFactor: 0.8, weighted: 40, average: 40)
            let result = try Self.result(input)
            _ = try DetermineBasalOracleTests.answer(input)
            #expect(result.sensitivityRatio == 1.17)
            #expect(result.log?.contains("Dynamic ISF enabled. Dynamic Ratio (Logarithmic formula): 1.17") == true)
        }

        /// Dynamic ISF, sigmoid in the glucose's distance from the target scaled by the TDD factor; with an
        /// autosens maximum of 1 the offset's denominator is 0.01.
        @Test func dynamicISFSigmoid() throws {
            let input = try Self.dynamicCase(sigmoid: true, glucose: 180, adjustmentFactor: 0.5, weighted: 30, average: 25)
            #expect(try Self.result(input).sensitivityRatio == 1.18)
            _ = try DetermineBasalOracleTests.answer(input)
            var low = try Self.dynamicCase(sigmoid: true, glucose: 90, adjustmentFactor: 1, weighted: 40, average: 40)
            low.profile.autosensMin = 0.9
            low.profile.autosensMax = 1
            low.profile.enableDynamicCR = true
            let result = try Self.result(low)
            #expect(result.sensitivityRatio == 0.99 && result.cr == 10.1)
            _ = try DetermineBasalOracleTests.answer(low)
        }

        /// Profile ISF 50, CR 10, target 100, autosens 0.7–1.2, rapid-acting insulin, readings flat at `glucose`.
        static func dynamicCase(
            sigmoid: Bool,
            glucose: Int,
            adjustmentFactor: Double,
            weighted: Decimal,
            average: Decimal
        ) throws -> DetermineBasalCase {
            var input = try DetermineBasalOracleTests.plainCase(
                glucose: DetermineBasalOracleTests.readings(24) { _ in glucose }
            ) { profile in
                profile.sens = 50
                profile.carbRatio = 10
                profile.minBG = 100
                profile.maxBG = 100
                profile.autosensMin = 0.7
                profile.autosensMax = 1.2
                profile.curve = .rapidActing
                profile.useCustomPeakTime = false
                profile.useNewFormula = true
                profile.sigmoid = sigmoid
                profile.adjustmentFactor = adjustmentFactor
                profile.dynamicVariables.weightedAverage = weighted
                profile.dynamicVariables.average_total_data = average
            }
            input.profile.iaps.autoisf = false
            return input
        }

        static func result(_ input: DetermineBasalCase) throws -> Oref0.DetermineBasalResult {
            try IAPSAlgorithm.determineBasalResult(
                profile: input.profile, glucose: input.glucose, currentTemp: input.currentTemp, iob: input.iob,
                autosens: input.autosens, meal: input.meal, microBolusAllowed: input.microBolusAllowed,
                reservoir: input.reservoir, clock: input.clock, timeZone: .gmt, recordsLog: true
            )
        }
    #endif

    /// What the app's model cannot hold throws: a prediction that is not a number, a duration that is not
    /// whole, an answer without a reason; other numbers that are not finite are missing.
    @Test func theAppsModelHoldsWhatItCan() throws {
        var result = Oref0.DetermineBasalResult(
            temp: "absolute", eventualBG: 120, sensitivityRatio: .nan,
            predBGs: Oref0.DetermineBasalPredictions(iob: [120, 121], zt: [120]), isf: .infinity, reason: "r"
        )
        let suggestion = try IAPSAlgorithm.suggestion(result)
        #expect(suggestion.sensitivityRatio == nil && suggestion.isf == nil && suggestion.eventualBG == 120)
        #expect(suggestion.predictions == Predictions(iob: [120, 121], zt: [120], cob: nil, uam: nil))
        result.predBGs?.zt = [.nan]
        #expect(throws: IAPSDetermineBasalError.notANumber(field: "predBGs.ZT")) { try IAPSAlgorithm.suggestion(result) }
        result.predBGs?.zt = [120]
        result.duration = 30.5
        #expect(throws: IAPSDetermineBasalError.notWhole(field: "duration")) { try IAPSAlgorithm.suggestion(result) }
        #expect(throws: IAPSDetermineBasalError.noReason(error: "e")) {
            try IAPSAlgorithm.suggestion(Oref0.DetermineBasalResult(error: "e"))
        }
    }

    /// `deliverAt` is the clock's millisecond as the app's date decoding reads it back from the JSON text.
    @Test func deliverAtIsReadBackFromItsText() throws {
        let clock = Date(timeIntervalSinceReferenceDate: 807_151_921.5278559)
        let milliseconds = clock.millisecondsAsEncoded
        let text = Date(millisecondsAsEncoded: milliseconds).formatted(IAPSAlgorithm.isoWithMilliseconds)
        #expect(text == "2026-07-31T00:52:01.527Z")
        #expect(IAPSAlgorithm.decodedDate(milliseconds) == (try Date(text, strategy: IAPSAlgorithm.isoWithMilliseconds)))
    }
}
