import Foundation
import OrefCore
@testable import OrefIAPS
import OrefModels
import Testing

/// Every `profile()` / `failure()` call also checks the result against the shipped JavaScript.
///
/// The default case: 08:00 on 2026-06-10 in New York, one entry per schedule (basal 1 U/h, target 100,
/// ISF 50, carb ratio 10 g/U), DIA 6 h, max basal 2 U/h, default preferences.
@Suite struct IAPSProfileTests {
    private func entry(_ minutes: Int, rate: String) -> BasalProfileEntry {
        BasalProfileEntry(start: ProfileCaseGenerator.start(minutes), minutes: minutes, rate: dec(rate))
    }

    private func isf(_ units: GlucoseUnits, _ entries: (offset: Int, sensitivity: String)...) -> InsulinSensitivities {
        InsulinSensitivities(units: units, userPreferredUnits: units, sensitivities: entries.map {
            InsulinSensitivityEntry(
                sensitivity: dec($0.sensitivity),
                offset: $0.offset,
                start: ProfileCaseGenerator.start($0.offset)
            )
        })
    }

    private func targets(
        _ units: GlucoseUnits, preferred: GlucoseUnits = .mgdL, _ entries: (offset: Int, low: String, high: String)...
    ) -> BGTargets {
        BGTargets(units: units, userPreferredUnits: preferred, targets: entries.map {
            BGTargetEntry(low: dec($0.low), high: dec($0.high), start: ProfileCaseGenerator.start($0.offset), offset: $0.offset)
        })
    }

    private func carbs(_ units: CarbUnit, _ entries: (offset: Int, ratio: String)...) -> CarbRatios {
        CarbRatios(units: units, schedule: entries.map {
            CarbRatioEntry(start: ProfileCaseGenerator.start($0.offset), offset: $0.offset, ratio: dec($0.ratio))
        })
    }

    private func autotune(
        basal: [BasalProfileEntry], isf: InsulinSensitivities, carbRatio: Double
    ) -> Profile {
        Profile(
            curve: .rapidActing, basalProfile: basal, carbRatios: carbs(.grams, (0, "99")), isfProfile: isf,
            bgTargets: targets(.mgdL, (0, "99", "99")), carbRatio: carbRatio, iaps: OrefSettings(),
            dynamicVariables: ProfileCase.neutralDynamicVariables
        )
    }

    @Test func defaultCase() throws {
        let profile = try ProfileCase().profile()

        #expect(profile.type == "iAPS")
        #expect(profile.dia == 6)
        #expect(profile.currentBasal == 1)
        #expect(profile.maxDailyBasal == 1)
        #expect(profile.maxBasal == 2)
        #expect(profile.minBG == 100)
        #expect(profile.maxBG == 100)
        #expect(profile.temptargetSet == nil)
        #expect(profile.sens == 50)
        #expect(profile.carbRatio == 10)
        #expect(profile.outUnits == .mgdL)
        #expect(profile.model == "Dash") // quotes removed
        #expect(profile.basalProfile == [entry(0, rate: "1")])
        #expect(profile.bgTargets.targets.map(\.low) == [100])
        #expect(profile.bgTargets.targets.map(\.high) == [100]) // the schedule said 110
        #expect(profile.isfProfile.sensitivities.map(\.sensitivity) == [50])
        #expect(profile.carbRatios.schedule.map(\.ratio) == [10])
        #expect(profile.iaps == OrefSettings())

        // filled in by later stages
        #expect(profile.oldCR == nil)
        #expect(profile.oldISF == nil)
        #expect(profile.old_basal == nil)
        #expect(profile.setBasal == nil)
        #expect(profile.basalRate == nil)
        #expect(profile.aisf == nil)
        #expect(profile.microbolusAllowed == nil)
        #expect(profile.autoISFReasons == nil)
        #expect(profile.autoISFString == nil)
        #expect(profile.mw == nil)
        #expect(profile.createdAt == nil)
    }

    @Test func preferencesAreCopied() throws {
        var input = ProfileCase()
        input.preferences = Preferences(
            maxIOB: 9.5, maxDailySafetyMultiplier: 2.5, currentBasalSafetyMultiplier: 3.5, autosensMax: 1.3,
            autosensMin: 0.8, smbDeliveryRatio: 0.65, rewindResetsAutosens: false,
            highTemptargetRaisesSensitivity: true, lowTemptargetLowersSensitivity: true,
            sensitivityRaisesTarget: true, resistanceLowersTarget: true, exerciseMode: true,
            halfBasalExerciseTarget: 140, maxCOB: 90, skipNeutralTemps: true, min5mCarbimpact: 3,
            maxMealAbsorptionTime: 20, cobApplyCurrentDeviation: false,
            autotuneISFAdjustmentFraction: 0.5, remainingCarbsFraction: 0.75, remainingCarbsCap: 60,
            enableUAM: true, enableSMBWithCOB: true, enableSMBWithTemptarget: true, enableSMBAlways: true,
            enableSMBAfterCarbs: true, allowSMBWithHighTemptarget: true, maxSMBBasalMinutes: 60,
            maxUAMSMBBasalMinutes: 45, smbInterval: 2, bolusIncrement: 0.05, curve: .bilinear,
            useCustomPeakTime: true, insulinPeakTime: 42, carbsReqThreshold: 2, noisyCGMTargetMultiplier: 1.1,
            suspendZerosIOB: true, maxDeltaBGthreshold: 0.25, adjustmentFactor: 0.8, sigmoid: true,
            enableDynamicCR: true, useNewFormula: true, weightPercentage: 0.35, enableSMB_high_bg: true,
            enableSMB_high_bg_target: 140, threshold_setting: 70
        )
        let profile = try input.profile()

        #expect(profile.maxIOB == 9.5)
        #expect(profile.maxDailySafetyMultiplier == 2.5)
        #expect(profile.currentBasalSafetyMultiplier == 3.5)
        #expect(profile.autosensMax == 1.3)
        #expect(profile.autosensMin == 0.8)
        #expect(profile.smbDeliveryRatio == 0.65)
        #expect(profile.rewindResetsAutosens == false)
        #expect(profile.highTemptargetRaisesSensitivity)
        #expect(profile.lowTemptargetLowersSensitivity)
        #expect(profile.sensitivityRaisesTarget)
        #expect(profile.resistanceLowersTarget)
        #expect(profile.exerciseMode)
        #expect(profile.halfBasalExerciseTarget == 140)
        #expect(profile.maxCOB == 90)
        #expect(profile.skipNeutralTemps)
        #expect(profile.min5mCarbImpact == 3)
        #expect(profile.maxMealAbsorptionTime == 20) // held to its range by the meal calculation
        #expect(profile.cobApplyCurrentDeviation == false)
        #expect(profile.autotuneISFAdjustmentFraction == 0.5)
        #expect(profile.remainingCarbsFraction == 0.75)
        #expect(profile.remainingCarbsCap == 60)
        #expect(profile.enableUAM)
        #expect(profile.enableSMBWithCOB)
        #expect(profile.enableSMBWithTemptarget)
        #expect(profile.enableSMBAlways)
        #expect(profile.enableSMBAfterCarbs)
        #expect(profile.allowSMBWithHighTemptarget)
        #expect(profile.maxSMBBasalMinutes == 60)
        #expect(profile.maxUAMSMBBasalMinutes == 45)
        #expect(profile.smbInterval == 2)
        #expect(profile.bolusIncrement == 0.05)
        #expect(profile.curve == .bilinear)
        #expect(profile.useCustomPeakTime)
        #expect(profile.insulinPeakTime == 42)
        #expect(profile.carbsReqThreshold == 2)
        #expect(profile.noisyCGMTargetMultiplier == 1.1)
        #expect(profile.suspendZerosIOB)
        #expect(profile.maxDeltaBGThreshold == 0.25)
        #expect(profile.adjustmentFactor == 0.8)
        #expect(profile.sigmoid)
        #expect(profile.enableDynamicCR)
        #expect(profile.useNewFormula)
        #expect(profile.weightPercentage == 0.35)
        #expect(profile.enableSMBHighBG)
        #expect(profile.enableSMBHighBGTarget == 140)
        #expect(profile.thresholdSetting == 70)
    }

    /// Forced to the curve's default, or clamped to its range when custom; bilinear leaves it as it is.
    @Test(arguments: [
        (InsulinCurve.rapidActing, false, 99.0, 75.0),
        (.rapidActing, true, 49, 50), (.rapidActing, true, 62.5, 62.5), (.rapidActing, true, 121, 120),
        (.ultraRapid, false, 99, 55),
        (.ultraRapid, true, 34, 35), (.ultraRapid, true, 62.5, 62.5), (.ultraRapid, true, 101, 100),
        (.bilinear, false, 99, 99), (.bilinear, true, 300, 300)
    ]) func insulinPeakTime(curve: InsulinCurve, custom: Bool, preference: Double, expected: Double) throws {
        var input = ProfileCase()
        input.preferences.curve = curve
        input.preferences.useCustomPeakTime = custom
        input.preferences.insulinPeakTime = Decimal(preference)
        let profile = try input.profile()
        #expect(profile.insulinPeakTime == expected)
        #expect(profile.useCustomPeakTime == custom)
    }

    @Test func modelLosesItsQuotesAndAnEmptyModelIsLeftOut() throws {
        var input = ProfileCase()
        input.model = "\"7\"23\""
        #expect(try input.profile().model == "723")
        input.model = "\"\""
        #expect(try input.profile().model == nil)
        input.model = ""
        #expect(try input.profile().model == nil)
    }

    // MARK: Units

    /// Targets are rounded after ×18, ISF is not.
    @Test func mmolSchedulesBecomeMgdL() throws {
        var input = ProfileCase()
        input.bgTargets = targets(.mmolL, preferred: .mmolL, (0, "5.3", "7"), (720, "6.1", "6.5"))
        input.isf = isf(.mmolL, (0, "5.3"))
        let profile = try input.profile()

        #expect(profile.outUnits == .mmolL) // the user's units, not the schedule's
        #expect(profile.bgTargets.units == .mgdL)
        #expect(profile.bgTargets.userPreferredUnits == .mmolL)
        #expect(profile.minBG == 95) // 5.3 × 18 = 95.39999999999999
        #expect(profile.maxBG == 95)
        #expect(profile.bgTargets.targets.map(\.low) == [95, 110]) // 6.1 × 18 = 109.8
        #expect(profile.bgTargets.targets.map(\.high) == [95, 117]) // in effect: high = low; the other: 6.5 × 18

        #expect(profile.isfProfile.units == .mgdL)
        #expect(profile.isfProfile.userPreferredUnits == .mmolL)
        #expect(profile.sens == 95.39999999999999)
        #expect(profile.isfProfile.sensitivities.map(\.sensitivity) == [dec("95.39999999999999")])
    }

    // MARK: Targets

    /// oref0: max_bg equals min_bg, and the entry in effect is rewritten in the profile's schedule copy;
    /// the other entries are only rounded.
    @Test func targetInEffect() throws {
        var input = ProfileCase()
        input.bgTargets = targets(.mgdL, (0, "94.5", "120.4"), (720, "110.4", "130.5"))
        let profile = try input.profile() // 08:00 → the first entry
        #expect(profile.minBG == 95) // Math.round(94.5)
        #expect(profile.maxBG == 95)
        #expect(profile.bgTargets.targets.map(\.low) == [95, 110])
        #expect(profile.bgTargets.targets.map(\.high) == [95, 131])
    }

    @Test func activeTempTarget() throws {
        var input = ProfileCase()
        input.tempTargets = [TempTarget(
            name: nil, createdAt: input.clock.addingTimeInterval(-600), targetTop: 140.4, targetBottom: 120.5,
            duration: 30, enteredBy: nil, reason: nil
        )]
        let profile = try input.profile()
        #expect(profile.temptargetSet == true)
        #expect(profile.minBG == 121)
        #expect(profile.maxBG == 140)
        // the temp target is written into the schedule entry in effect
        #expect(profile.bgTargets.targets.map(\.low) == [121])
        #expect(profile.bgTargets.targets.map(\.high) == [140])
    }

    @Test func tempTargetInMmolAndOutOfRange() throws {
        var input = ProfileCase()
        input.tempTargets = [TempTarget(
            name: nil, createdAt: input.clock, targetTop: 19.9, targetBottom: 4,
            duration: 30, enteredBy: nil, reason: nil
        )]
        let profile = try input.profile()
        #expect(profile.minBG == 80) // 4 × 18 = 72, clamped
        #expect(profile.maxBG == 200) // 19.9 × 18 = 358.2, clamped
        #expect(profile.bgTargets.targets.map(\.low) == [72]) // the schedule copy keeps the unclamped values
        #expect(profile.bgTargets.targets.map(\.high) == [358])
    }

    /// JavaScript dates hold whole milliseconds: a fraction of a millisecond before expiry is expired.
    @Test func tempTargetExpiryIsCutToWholeMilliseconds() throws {
        var input = ProfileCase()
        input.tempTargets = [TempTarget(
            name: nil, createdAt: input.clock, targetTop: 140, targetBottom: 120,
            duration: dec("0.00001"), enteredBy: nil, reason: nil
        )]
        #expect(try input.profile().temptargetSet == nil)
    }

    /// JavaScript reads `created_at` from the JSON text: 12:00:00.004 is held as …00.00399999 and written as .003.
    @Test func tempTargetStartsAtTheMillisecondItsTextHolds() throws {
        var input = ProfileCase()
        let createdAt = try OracleJSON.decoder.decode([Date].self, from: Data(#"["2026-06-10T12:00:00.004Z"]"#.utf8))[0]
        #expect(createdAt.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)) == "2026-06-10T12:00:00.003Z")
        input.clock = ProfileCase.instant("2026-06-10T12:00:00Z").addingTimeInterval(0.0033)
        input.tempTargets = [TempTarget(
            name: nil, createdAt: createdAt, targetTop: 140, targetBottom: 140,
            duration: 60, enteredBy: nil, reason: nil
        )]
        #if canImport(JavaScriptCore)
            let expected = try #require(try input.javaScriptProfile())
            #expect(expected.temptargetSet == true)
            #expect(expected.minBG == 140)
        #endif
        let profile = try input.profile()
        #expect(profile.temptargetSet == true)
        #expect(profile.minBG == 140)
        #expect(profile.maxBG == 140)
    }

    // MARK: Basal

    /// Rates exactly on a half (a 5 in the 4th decimal) are in `ProfileRoundingEdgeTests`.
    @Test func basalRatesAreRoundedToThreeDecimals() throws {
        var input = ProfileCase()
        input.basalProfile = [entry(0, rate: "0.50051"), entry(600, rate: "1.2344"), entry(1200, rate: "0.07")]
        let profile = try input.profile()
        #expect(profile.currentBasal == 0.501)
        // clean decimals, not the digits of the doubles' binary expansion
        #expect(profile.basalProfile.map(\.rate) == [dec("0.501"), dec("1.234"), dec("0.07")])
        #expect(profile.maxDailyBasal == 1.234)
    }

    @Test func unsupportedBasal() {
        var input = ProfileCase()
        input.basalProfile = []
        #expect(input.failure() == .emptyBasalSchedule)
        // a rate under the minimum, in effect (08:00) or not (JavaScript: a profile without current_basal,
        // which the app cannot decode)
        for low in ["0", "0.0004", "0.0099", "-0.5"] {
            for schedule in [
                [entry(0, rate: low)],
                [entry(0, rate: low), entry(600, rate: "1"), entry(1200, rate: "0.5")],
                [entry(0, rate: "1"), entry(600, rate: low), entry(1200, rate: "0.5")],
                [entry(0, rate: "1"), entry(600, rate: "0.5"), entry(1200, rate: low)]
            ] {
                input.basalProfile = schedule
                #expect(input.failure() == .basalRateBelowMinimum, "\(low)")
            }
        }
        // nothing above 0 in the schedule
        input.basalProfile = [entry(0, rate: "-0.5"), entry(600, rate: "0"), entry(1200, rate: "-1")]
        #expect(input.failure() == .basalRateBelowMinimum)
        // an autotune schedule replaces the basal profile: its rates are the ones checked
        input.basalProfile = [entry(0, rate: "1")]
        input.autotune = autotune(
            basal: [entry(0, rate: "1"), entry(600, rate: "0.009")], isf: isf(.mgdL, (0, "50")), carbRatio: 0
        )
        #expect(input.failure() == .basalRateBelowMinimum)
        input.basalProfile = [entry(0, rate: "0")]
        input.autotune = autotune(basal: [entry(0, rate: "0.75")], isf: isf(.mgdL, (0, "50")), carbRatio: 0)
        #expect(input.failure() == nil)
    }

    /// Rates at the minimum, in effect (08:00) or not, and just above it.
    @Test func basalSchedulesThatAreAccepted() throws {
        var input = ProfileCase()
        input.basalProfile = [entry(0, rate: "1"), entry(600, rate: "0.01"), entry(1200, rate: "0.5")]
        #expect(try input.profile().currentBasal == 1)
        input.basalProfile = [entry(0, rate: "0.01"), entry(600, rate: "1")]
        var profile = try input.profile()
        #expect(profile.currentBasal == 0.01)
        #expect(profile.maxDailyBasal == 1)
        input.basalProfile = [entry(0, rate: "0.01")]
        profile = try input.profile()
        #expect(profile.currentBasal == 0.01)
        #expect(profile.maxDailyBasal == 0.01)
        #expect(profile.basalProfile.map(\.rate) == [dec("0.01")])
        input.basalProfile = [entry(0, rate: "0.0100001"), entry(600, rate: "0.0104")]
        profile = try input.profile()
        #expect(profile.currentBasal == 0.01)
        #expect(profile.basalProfile.map(\.rate) == [dec("0.01"), dec("0.01")])
        // the digits of the double 0.01, as a rate decoded from JSON carries them
        input.basalProfile = [BasalProfileEntry(start: "00:00:00", minutes: 0, rate: Decimal(floatLiteral: 0.01))]
        #expect(try input.profile().currentBasal == 0.01)
    }

    @Test func pumpLimits() throws {
        var input = ProfileCase()
        input.pumpSettings = PumpSettings(insulinActionCurve: 1, maxBolus: 10, maxBasal: 2)
        #expect(input.failure() == .unsupportedDIA(1))
        input.pumpSettings = PumpSettings(insulinActionCurve: dec("1.01"), maxBolus: 10, maxBasal: dec("0.1"))
        let profile = try input.profile()
        #expect(profile.dia == 1.01)
        #expect(profile.maxBasal == 0.1)
        input.pumpSettings = PumpSettings(insulinActionCurve: 6, maxBolus: 10, maxBasal: dec("0.09"))
        #expect(input.failure() == .unsupportedMaxBasal(0.09))
    }

    // MARK: ISF

    @Test func unsupportedISF() throws {
        var input = ProfileCase()
        input.isf = isf(.mgdL, (0, "4.99"))
        #expect(input.failure() == .unsupportedISF(4.99))
        input.isf = isf(.mgdL, (0, "5"))
        #expect(try input.profile().sens == 5)
        input.isf = isf(.mmolL, (0, "0.27")) // 4.86 mg/dL
        #expect(input.failure() == .unsupportedISF(0.27 * 18))
        input.isf = isf(.mgdL, (30, "50"), (600, "40"))
        #expect(input.failure() == .isfScheduleDoesNotStartAtMidnight)
        input.isf = isf(.mgdL)
        #expect(input.failure() == .emptyISFSchedule)
    }

    @Test func isfProfileKeepsItsOrder() throws {
        var input = ProfileCase()
        input.isf = isf(.mgdL, (600, "40"), (0, "50"))
        let profile = try input.profile() // 08:00
        #expect(profile.sens == 50)
        #expect(profile.isfProfile.sensitivities.map(\.offset) == [600, 0])
    }

    // MARK: Carb ratio

    @Test func carbRatioValidation() throws {
        var input = ProfileCase()
        input.carbRatios = carbs(.grams)
        #expect(input.failure() == .emptyCarbRatioSchedule)
        input.carbRatios = carbs(.grams, (0, "0"), (600, "10"))
        #expect(input.failure() == .invalidFirstCarbRatioEntry)
        input.carbRatios = CarbRatios(units: .grams, schedule: [CarbRatioEntry(start: "", offset: 0, ratio: 10)])
        #expect(input.failure() == .invalidFirstCarbRatioEntry)
        // only the FIRST entry is validated: a zero ratio later in the day becomes carb_ratio 0
        input.carbRatios = carbs(.grams, (0, "10"), (420, "0"))
        #expect(try input.profile().carbRatio == 0)
    }

    /// Rejected up front, never read as grams.
    @Test func exchangesAreNotSupported() {
        var input = ProfileCase()
        input.carbRatios = carbs(.exchanges, (0, "1.5"), (720, "2"))
        #expect(swiftFailure(input) == .carbRatiosInExchanges)
        input.carbRatios = carbs(.exchanges)
        #expect(swiftFailure(input) == .carbRatiosInExchanges)
        // before the JavaScript's own checks …
        input.carbRatios = carbs(.exchanges, (0, "0"))
        input.pumpSettings = PumpSettings(insulinActionCurve: 1, maxBolus: 10, maxBasal: 2)
        #expect(swiftFailure(input) == .carbRatiosInExchanges)
        // … and after the check of the numbers
        input.carbRatios = carbs(.exchanges, (0, "1000000"))
        #expect(swiftFailure(input) == .inputOutOfRange(field: "carbRatios.ratio"))
    }

    // MARK: Autotune

    @Test func autotuneReplacesBasalISFAndTheFirstCarbRatio() throws {
        var input = ProfileCase()
        input.carbRatios = carbs(.grams, (0, "10"), (720, "12"))
        input.autotune = autotune(
            basal: [entry(0, rate: "0.75"), entry(720, rate: "1.3")],
            isf: isf(.mgdL, (0, "61.5")),
            carbRatio: 9.25
        )
        var profile = try input.profile()
        #expect(profile.currentBasal == 0.75)
        #expect(profile.maxDailyBasal == 1.3)
        #expect(profile.basalProfile.map(\.minutes) == [0, 720])
        #expect(profile.sens == 61.5)
        #expect(profile.isfProfile.sensitivities.map(\.sensitivity) == [61.5])
        #expect(profile.carbRatio == 9.25)
        #expect(profile.carbRatios.schedule.map(\.ratio) == [9.25, 12]) // only the first entry

        input.onlyAutotuneBasals = true
        profile = try input.profile()
        #expect(profile.currentBasal == 0.75)
        #expect(profile.sens == 50)
        #expect(profile.carbRatio == 10)
    }

    /// The autotune carb ratio goes into the first entry even when another entry is in effect.
    @Test func autotuneCarbRatioIsNotUsedOutsideTheFirstEntry() throws {
        var input = ProfileCase()
        input.carbRatios = carbs(.grams, (0, "10"), (420, "12")) // 08:00 → the second entry
        input.autotune = autotune(basal: [entry(0, rate: "1")], isf: isf(.mgdL, (0, "50")), carbRatio: 9.25)
        let profile = try input.profile()
        #expect(profile.carbRatio == 12)
        #expect(profile.carbRatios.schedule.map(\.ratio) == [9.25, 12])
    }

    @Test func autotuneWithoutACarbRatioKeepsTheSchedule() throws {
        var input = ProfileCase()
        input.autotune = autotune(basal: [entry(0, rate: "1")], isf: isf(.mgdL, (0, "50")), carbRatio: 0)
        #expect(try input.profile().carbRatio == 10)
    }

    /// oref0: an autotune ISF profile that says mmol/L is not converted, so 5.5 is read as 5.5 mg/dL per U.
    @Test func autotuneISFInMmolIsNotConverted() throws {
        var input = ProfileCase()
        input.autotune = autotune(basal: [entry(0, rate: "1")], isf: isf(.mmolL, (0, "5.5")), carbRatio: 0)
        let profile = try input.profile()
        #expect(profile.sens == 5.5)
        #expect(profile.isfProfile.units == .mmolL)

        input.autotune = autotune(basal: [entry(0, rate: "1")], isf: isf(.mmolL, (0, "3")), carbRatio: 0)
        #expect(input.failure() == .unsupportedISF(3))
    }

    @Test func autotuneWithAnEmptyBasalProfileFails() {
        var input = ProfileCase()
        input.autotune = autotune(basal: [], isf: isf(.mgdL, (0, "50")), carbRatio: 0)
        #expect(input.failure() == .emptyBasalSchedule)
    }

    // MARK: Inputs out of range

    // The JavaScript has no such rule (it builds a profile for a basal rate of 1e6): these tests run Swift alone.

    /// Swift's error for this input (nil for a profile); the JavaScript is not asked.
    private func swiftFailure(_ input: ProfileCase) -> ProfileError? {
        do {
            _ = try input.swiftProfile(timeZone: TimeZone(identifier: ProfileCase.newYork)!)
            return nil
        } catch {
            return error as? ProfileError
        }
    }

    /// One input of each kind, set where the default case does not look: an entry not in effect, an expired
    /// temp target, an autotune ISF under `onlyAutotuneBasals`.
    private static let decimalInputs: [(field: String, set: @Sendable(inout ProfileCase, Decimal) -> Void)] = {
        @Sendable func autotune(rate: Decimal, sensitivity: Decimal) -> Profile {
            Profile(
                curve: .rapidActing,
                basalProfile: [
                    BasalProfileEntry(start: "00:00:00", minutes: 0, rate: 1),
                    BasalProfileEntry(start: "12:00:00", minutes: 720, rate: rate)
                ],
                carbRatios: CarbRatios(units: .grams, schedule: []),
                isfProfile: InsulinSensitivities(units: .mgdL, userPreferredUnits: .mgdL, sensitivities: [
                    InsulinSensitivityEntry(sensitivity: 50, offset: 0, start: "00:00:00"),
                    InsulinSensitivityEntry(sensitivity: sensitivity, offset: 720, start: "12:00:00")
                ]),
                bgTargets: BGTargets(units: .mgdL, userPreferredUnits: .mgdL, targets: []),
                carbRatio: 0, iaps: OrefSettings(), dynamicVariables: ProfileCase.neutralDynamicVariables
            )
        }
        @Sendable func tempTarget(
            _ input: ProfileCase,
            top: Decimal? = 140,
            bottom: Decimal? = 120,
            duration: Decimal = 30
        ) -> TempTarget {
            TempTarget( // expired yesterday
                name: nil, createdAt: input.clock.addingTimeInterval(-86400), targetTop: top, targetBottom: bottom,
                duration: duration, enteredBy: nil, reason: nil
            )
        }
        var inputs: [(field: String, set: @Sendable(inout ProfileCase, Decimal) -> Void)] = [
            ("basalProfile.rate", { $0.basalProfile.append(BasalProfileEntry(start: "12:00:00", minutes: 720, rate: $1)) }),
            ("bgTargets.low", { $0.bgTargets = BGTargets(units: .mgdL, userPreferredUnits: .mgdL, targets: [
                $0.bgTargets.targets[0], BGTargetEntry(low: $1, high: 110, start: "12:00:00", offset: 720)
            ]) }),
            ("bgTargets.high", { $0.bgTargets = BGTargets(units: .mmolL, userPreferredUnits: .mmolL, targets: [
                BGTargetEntry(low: 6, high: 6, start: "00:00:00", offset: 0),
                BGTargetEntry(low: 6, high: $1, start: "12:00:00", offset: 720)
            ]) }),
            ("isf.sensitivity", { $0.isf = InsulinSensitivities(units: .mgdL, userPreferredUnits: .mgdL, sensitivities: [
                $0.isf.sensitivities[0], InsulinSensitivityEntry(sensitivity: $1, offset: 720, start: "12:00:00")
            ]) }),
            ("carbRatios.ratio", { $0.carbRatios = CarbRatios(units: .grams, schedule: [
                $0.carbRatios.schedule[0], CarbRatioEntry(start: "12:00:00", offset: 720, ratio: $1)
            ]) }),
            ("tempTargets.targetTop", { $0.tempTargets = [tempTarget($0, top: $1)] }),
            ("tempTargets.targetBottom", { $0.tempTargets = [tempTarget($0, bottom: $1)] }),
            ("tempTargets.duration", { $0.tempTargets = [tempTarget($0, duration: $1)] }),
            (
                "pumpSettings.insulinActionCurve",
                { $0.pumpSettings = PumpSettings(insulinActionCurve: $1, maxBolus: 10, maxBasal: 2) }
            ),
            ("pumpSettings.maxBasal", { $0.pumpSettings = PumpSettings(insulinActionCurve: 6, maxBolus: 10, maxBasal: $1) }),
            ("autotune.basalProfile.rate", { $0.autotune = autotune(rate: $1, sensitivity: 50) }),
            ("autotune.isfProfile.sensitivity", {
                $0.autotune = autotune(rate: 1, sensitivity: $1)
                $0.onlyAutotuneBasals = true // not used in this run: validated all the same
            })
        ]
        let preferences: [(String, WritableKeyPath<Preferences, Decimal> & Sendable)] = [
            ("maxIOB", \.maxIOB), ("maxDailySafetyMultiplier", \.maxDailySafetyMultiplier),
            ("currentBasalSafetyMultiplier", \.currentBasalSafetyMultiplier), ("autosensMax", \.autosensMax),
            ("autosensMin", \.autosensMin), ("smbDeliveryRatio", \.smbDeliveryRatio),
            ("halfBasalExerciseTarget", \.halfBasalExerciseTarget), ("maxCOB", \.maxCOB),
            ("min5mCarbimpact", \.min5mCarbimpact), ("maxMealAbsorptionTime", \.maxMealAbsorptionTime),
            ("autotuneISFAdjustmentFraction", \.autotuneISFAdjustmentFraction),
            ("remainingCarbsFraction", \.remainingCarbsFraction), ("remainingCarbsCap", \.remainingCarbsCap),
            ("maxSMBBasalMinutes", \.maxSMBBasalMinutes), ("maxUAMSMBBasalMinutes", \.maxUAMSMBBasalMinutes),
            ("smbInterval", \.smbInterval), ("bolusIncrement", \.bolusIncrement), ("insulinPeakTime", \.insulinPeakTime),
            ("carbsReqThreshold", \.carbsReqThreshold), ("noisyCGMTargetMultiplier", \.noisyCGMTargetMultiplier),
            ("maxDeltaBGthreshold", \.maxDeltaBGthreshold), ("adjustmentFactor", \.adjustmentFactor),
            ("weightPercentage", \.weightPercentage), ("enableSMB_high_bg_target", \.enableSMB_high_bg_target),
            ("threshold_setting", \.threshold_setting)
        ]
        for (name, keyPath) in preferences {
            inputs.append(("preferences.\(name)", { $0.preferences[keyPath: keyPath] = $1 }))
        }
        return inputs
    }()

    /// Validation covers what the run does not use: the temp target expired yesterday.
    @Test func expiredTempTargetOutOfRangeFailsTheProfile() {
        func expired(top: Decimal) -> ProfileCase {
            var input = ProfileCase()
            input.tempTargets = [TempTarget(
                name: nil, createdAt: input.clock.addingTimeInterval(-86400), targetTop: top, targetBottom: 120,
                duration: 30, enteredBy: nil, reason: nil
            )]
            return input
        }
        #expect(swiftFailure(expired(top: 140)) == nil)
        #expect(swiftFailure(expired(top: 1_000_000)) == .inputOutOfRange(field: "tempTargets.targetTop"))
    }

    /// NaN, at the bound or beyond it → `inputOutOfRange` naming the input; just below → a profile.
    @Test(arguments: decimalInputs.indices) func decimalInputOutOfRange(index: Int) {
        let (field, set) = Self.decimalInputs[index]
        #expect(IAPSAlgorithm.inputMagnitudeLimit == 1_000_000)
        for value in [dec("1000000"), dec("-1000000"), dec("1000000.001"), dec("1e21"), dec("1e127"), Decimal.nan] {
            var input = ProfileCase()
            set(&input, value)
            #expect(swiftFailure(input) == .inputOutOfRange(field: field), "\(field) = \(value)")
        }
        var input = ProfileCase()
        set(&input, dec("999999.999"))
        #expect(swiftFailure(input) == nil, "\(field) just below the bound")
        input = ProfileCase()
        set(&input, dec("-999999.999"))
        if case .inputOutOfRange = swiftFailure(input) {
            Issue.record("\(field) just above the negative bound is in range")
        }
        // small is fine: only the magnitude is bounded
        input = ProfileCase()
        set(&input, dec("1e-128"))
        if case .inputOutOfRange = swiftFailure(input) {
            Issue.record("\(field) = 1e-128 is in range")
        }
    }

    @Test func preferencesListCoversEveryConvertedPreference() {
        // 12 other inputs + the 25 preferences `makeProfile` converts to `Double`
        #expect(Self.decimalInputs.count == 12 + 25)
        #expect(Set(Self.decimalInputs.map(\.field)).count == Self.decimalInputs.count)
    }

    @Test func notANumberInEffect() {
        var input = ProfileCase()
        input.isf = isf(.mgdL, (0, "50"))
        input.isf = InsulinSensitivities(units: .mgdL, userPreferredUnits: .mgdL, sensitivities: [
            InsulinSensitivityEntry(sensitivity: .nan, offset: 0, start: "00:00:00")
        ])
        #expect(swiftFailure(input) == .inputOutOfRange(field: "isf.sensitivity"))
        input = ProfileCase()
        input.carbRatios = CarbRatios(units: .grams, schedule: [CarbRatioEntry(start: "00:00:00", offset: 0, ratio: .nan)])
        #expect(swiftFailure(input) == .inputOutOfRange(field: "carbRatios.ratio"))
        input = ProfileCase()
        input.basalProfile = [BasalProfileEntry(start: "00:00:00", minutes: 0, rate: .nan)]
        #expect(swiftFailure(input) == .inputOutOfRange(field: "basalProfile.rate"))
        input = ProfileCase()
        input.bgTargets = BGTargets(units: .mgdL, userPreferredUnits: .mgdL, targets: [
            BGTargetEntry(low: .nan, high: 100, start: "00:00:00", offset: 0)
        ])
        #expect(swiftFailure(input) == .inputOutOfRange(field: "bgTargets.low"))
    }

    /// A `Double`: NaN and ±∞ too. Validated whether or not this run uses it.
    @Test func autotuneCarbRatioOutOfRange() throws {
        var input = ProfileCase()
        input.carbRatios = carbs(.grams, (0, "10"), (420, "12")) // 08:00 → the second entry
        for ratio in [Double.nan, .infinity, -.infinity, 1E6, -1E6, 1E300, -1E300] {
            for onlyBasals in [false, true] {
                input.onlyAutotuneBasals = onlyBasals
                input.autotune = autotune(basal: [entry(0, rate: "1")], isf: isf(.mgdL, (0, "50")), carbRatio: ratio)
                #expect(swiftFailure(input) == .inputOutOfRange(field: "autotune.carbRatio"), "\(ratio)")
            }
        }
        input.onlyAutotuneBasals = false
        for ratio in [1E6.nextDown, 999_999.5, -999_999.5, 5E-324, 0.1 + 0.2] {
            input.autotune = autotune(basal: [entry(0, rate: "1")], isf: isf(.mgdL, (0, "50")), carbRatio: ratio)
            let profile = try input.swiftProfile(timeZone: TimeZone(identifier: ProfileCase.newYork)!)
            // written into the first entry (a number too small for a `Decimal` as 0)
            #expect(profile.carbRatios.schedule.map(\.ratio) == [ratio == 5E-324 ? 0 : ratio.decimal, 12], "\(ratio)")
            #expect(profile.carbRatios.schedule[0].ratio.double == (ratio == 5E-324 ? 0 : ratio), "\(ratio)")
        }
    }

    @Test func inputsAreValidatedBeforeEverythingElse() {
        var input = ProfileCase()
        input.pumpSettings = PumpSettings(insulinActionCurve: 1, maxBolus: 10, maxBasal: 2)
        input.carbRatios = carbs(.grams)
        input.isf = isf(.mgdL)
        input.basalProfile = [entry(0, rate: "1000000"), entry(600, rate: "0")]
        #expect(swiftFailure(input) == .inputOutOfRange(field: "basalProfile.rate"))
        // … then the checks that were there, in their order
        input.basalProfile = [entry(0, rate: "1"), entry(600, rate: "0")]
        #expect(input.failure() == .emptyCarbRatioSchedule)
        input.carbRatios = carbs(.grams, (0, "10"))
        #expect(input.failure() == .unsupportedDIA(1))
        input.pumpSettings = PumpSettings(insulinActionCurve: 6, maxBolus: 10, maxBasal: 2)
        #expect(input.failure() == .basalRateBelowMinimum)
        input.basalProfile = [entry(0, rate: "1")]
        #expect(input.failure() == .emptyISFSchedule)
    }

    /// Not validated: what is only passed through, and the two numbers that are not read.
    @Test func whatIsNotValidated() throws {
        var input = ProfileCase()
        input.settings.autoisf_max = dec("1e21")
        input.dynamicVariables.average_total_data = dec("123456789012345678")
        input.preferences.updateInterval = dec("1e21")
        input.pumpSettings = PumpSettings(insulinActionCurve: 6, maxBolus: dec("1e21"), maxBasal: 2)
        let profile = try input.profile()
        #expect(profile.iaps.autoisf_max == dec("1e21"))
        #expect(profile.dynamicVariables.average_total_data == dec("123456789012345678"))
    }

    /// In-range numbers at the edges of what is computed: × 18, rounded, written back as clean decimals.
    @Test func largeAndSmallInRangeNumbers() throws {
        var input = ProfileCase() // 08:00 → the first entries
        input.basalProfile = [entry(0, rate: "1"), entry(600, rate: "999999.9994"), entry(1200, rate: "0.01000001")]
        input.bgTargets = targets(.mmolL, (0, "6", "6"), (720, "999999.99", "0.00000001"))
        input.isf = isf(.mmolL, (0, "3"), (720, "999999.99"), (900, "0.00000001"))
        let profile = try input.swiftProfile(timeZone: TimeZone(identifier: ProfileCase.newYork)!)
        #expect(profile.basalProfile.map(\.rate) == [1, dec("999999.999"), dec("0.01")])
        #expect(profile.maxDailyBasal == 999_999.999)
        #expect(profile.bgTargets.targets.map(\.low) == [108, 18_000_000])
        #expect(profile.bgTargets.targets.map(\.high) == [108, 0])
        #expect(profile.isfProfile.sensitivities.map(\.sensitivity) == [54, dec("17999999.82"), dec("0.00000018")])
    }

    // MARK: Clock and zone

    /// One instant, three zones: each reads the schedules at its own local time.
    @Test func schedulesAreReadInTheGivenZone() throws {
        var input = ProfileCase() // 08:00 in New York = 12:00 UTC = 17:30 in Kolkata
        input.basalProfile = [entry(0, rate: "1"), entry(600, rate: "2"), entry(1020, rate: "3")]
        #expect(try input.profile(zone: "America/New_York").currentBasal == 1)
        #expect(try input.profile(zone: "UTC").currentBasal == 2)
        #expect(try input.profile(zone: "Asia/Kolkata").currentBasal == 3)
    }

    /// 03:30 on the spring-forward day in New York: basal and ISF read the wall clock (03:30), BG targets and
    /// carb ratios read the time since midnight (2 h 30 min). All four schedules change at 03:00.
    @Test func dstDaySplitsTheSchedules() throws {
        var input = ProfileCase()
        input.clock = ProfileCase.instant("2026-03-08T03:30:00-04:00")
        input.basalProfile = [entry(0, rate: "1"), entry(180, rate: "2")]
        input.isf = isf(.mgdL, (0, "50"), (180, "40"))
        input.bgTargets = targets(.mgdL, (0, "100", "100"), (180, "120", "120"))
        input.carbRatios = carbs(.grams, (0, "10"), (180, "8"))
        let profile = try input.profile()
        #expect(profile.currentBasal == 2)
        #expect(profile.sens == 40)
        #expect(profile.minBG == 100)
        #expect(profile.carbRatio == 10)
    }

    // MARK: Pass-through values

    /// Digit for digit and to the instant. Through JavaScript's doubles the two long values below came back as
    /// 0.3333333333333333 and 41.666666666666664; the comparison made by `profile()` allows for that.
    @Test func passThroughValuesAreUntouched() throws {
        var input = ProfileCase()
        input.settings.autoisf_max = dec("1.35")
        input.settings.bgBrakeISFweight = Decimal(1) / Decimal(3)
        input.dynamicVariables.average_total_data = dec("41.666666666666666666667")
        input.dynamicVariables.overridePercentage = 120
        input.dynamicVariables.date = Date(timeIntervalSince1970: 1_770_000_000.123456)
        input.dynamicVariables.autoISFoverrides.iobThresholdPercent = dec("0.07000000000000001024")
        input.preferences.halfBasalExerciseTarget = dec("123456.789123456789123456789")
        input.preferences.smbInterval = Decimal(1) / Decimal(3)
        let profile = try input.profile()
        #expect(profile.iaps == input.settings)
        #expect(profile.iaps.bgBrakeISFweight == Decimal(1) / Decimal(3))
        #expect(profile.dynamicVariables.average_total_data == dec("41.666666666666666666667"))
        #expect(profile.dynamicVariables.date == input.dynamicVariables.date)
        #expect(profile.dynamicVariables.autoISFoverrides == input.dynamicVariables.autoISFoverrides)
        #expect(String(describing: profile.dynamicVariables) == String(describing: input.dynamicVariables))
        // `Double` in the profile: the nearest double, no further rounding
        #expect(profile.halfBasalExerciseTarget == dec("123456.789123456789123456789").double)
        #expect(profile.smbInterval == (Decimal(1) / Decimal(3)).double)
    }

    /// ISF and carb-ratio entries.
    @Test func copiedScheduleValuesAreUntouched() throws {
        var input = ProfileCase()
        input.isf = isf(.mgdL, (0, "41.666666666666666666667"), (720, "50.123456789012345678901"))
        input.carbRatios = carbs(.grams, (0, "9.3333333333333333333333"), (720, "10.000000000000000000001"))
        let profile = try input.profile()
        #expect(profile.isfProfile.sensitivities.map(\.sensitivity) == input.isf.sensitivities.map(\.sensitivity))
        #expect(profile.carbRatios.schedule.map(\.ratio) == input.carbRatios.schedule.map(\.ratio))
        #expect(profile.sens == 41.666666666666664) // the nearest double
    }
}

@Suite struct NumbersTests {
    @Test func roundHalfUpRoundsHalvesTowardsPlusInfinity() {
        #expect(2.5.roundHalfUp == 3)
        #expect(3.5.roundHalfUp == 4)
        #expect(2.4999.roundHalfUp == 2)
        #expect(94.5.roundHalfUp == 95)
        #expect(0.5.roundHalfUp == 1)
        #expect(0.0.roundHalfUp == 0)
        #expect((-0.5).roundHalfUp == 0)
        #expect((-1.5).roundHalfUp == -1)
        #expect((-2.5).roundHalfUp == -2)
        #expect((-2.51).roundHalfUp == -3)
        #expect((-0.4).roundHalfUp == 0)
        #expect(7.0.roundHalfUp == 7)
        #expect(Double.nan.roundHalfUp.isNaN)
        #expect(Double.infinity.roundHalfUp == .infinity)
        // x + 0.5 is not exact for the double just below 0.5, nor for odd integers from 2^52
        #expect(0.49999999999999994.roundHalfUp == 0)
        #expect(4_503_599_627_370_497.0.roundHalfUp == 4_503_599_627_370_497)
    }

    @Test func roundToScale() {
        #expect(1.2344.roundToScale(3) == 1.234)
        #expect(1.2346.roundToScale(3) == 1.235)
        #expect(0.0004.roundToScale(3) == 0)
        #expect(0.0005.roundToScale(3) == 0.001) // 0.0005 × 1000 is exactly 0.5
        #expect((-0.0005).roundToScale(3) == 0)
        #expect((-1.2346).roundToScale(3) == -1.235)
        #expect(0.0000001.roundToScale(3) == 0)
        #expect(2.675.roundToScale(3) == 2.675)
        #expect(2.5.roundToScale(0) == 3)
        #expect(0.25.roundToScale(1) == 0.3)
        #expect((-0.25).roundToScale(1) == -0.2)
        #expect(1234.5678.roundToScale(2) == 1234.57)
        // binary, not decimal: the product decides, and 0.5005 × 1000 is 500.49999999999994
        #expect(0.5005 * 1000 < 500.5)
        #expect(0.5005.roundToScale(3) == 0.5)
        #expect(1.0005.roundToScale(3) == 1.001) // 1000.4999999999999 + 0.5 is 1001 in doubles
    }

    @Test func decimalToDoubleIsTheNearestDouble() {
        #expect(dec("0.1").double == 0.1)
        #expect(dec("-2.5").double == -2.5)
        #expect(Decimal(0).double == 0)
        #expect((Decimal(1) / Decimal(3)).double == 1.0 / 3)
        #expect(dec("41.666666666666666666667").double == 125.0 / 3)
        #expect(dec("123456789.123456789123456789").double == 123_456_789.123456789123456789)
        #expect(dec("0.0000001").double == 1E-7)
        #expect(dec("1e21").double == 1E21)
        // what the model makes of a decoded 0.07 (see BasalProfileEntry) still reads back as 0.07
        #expect(Decimal(floatLiteral: 0.07) == dec("0.07000000000000001024"))
        #expect(Decimal(floatLiteral: 0.07).double == 0.07)
    }

    /// The double's shortest digits, reading back as the same double.
    @Test func doubleToDecimalIsClean() {
        #expect(0.07.decimal == dec("0.07"))
        #expect(0.501.decimal == dec("0.501"))
        #expect(95.0.decimal == 95)
        #expect((5.3 * 18).decimal == dec("95.39999999999999"))
        #expect((0.1 + 0.2).decimal == dec("0.30000000000000004"))
        #expect((-0.0).decimal == 0)
        #expect(1E-7.decimal == dec("0.0000001"))
        #expect(1E21.decimal == dec("1000000000000000000000"))
        #expect((-12.5).decimal == dec("-12.5"))

        var rng = SeededGenerator(seed: 11)
        for _ in 0 ..< 500 {
            for value in [
                Double.random(in: -1000 ... 1000, using: &rng),
                Double(Int.random(in: 0 ... 100_000, using: &rng)) / 1000
            ] {
                #expect(value.decimal.double == value, "\(value)")
            }
        }
    }

    // MARK: Against the conversions through the number's text

    struct Random {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state ^ (state >> 29)
        }
    }

    static func throughText(_ decimal: Decimal) -> Double {
        Double(decimal.description) ?? .nan
    }

    static func throughText(_ double: Double) -> Decimal {
        guard double.isFinite,
              let decimal = Decimal(string: double.description, locale: Locale(identifier: "en_US_POSIX")),
              !decimal.isNaN else { return 0 }
        return decimal
    }

    /// Every field of the two, not their value alone.
    static func identical(_ a: Decimal, _ b: Decimal) -> Bool {
        func words(_ decimal: Decimal) -> [UInt16] {
            let m = decimal._mantissa
            return [m.0, m.1, m.2, m.3, m.4, m.5, m.6, m.7]
        }
        return a._exponent == b._exponent && a._length == b._length && a._isNegative == b._isNegative
            && a._isCompact == b._isCompact && words(a) == words(b)
    }

    @Test func decimalToDoubleIsTheTextsDouble() {
        var random = Random(state: 7)
        var decimals: [Decimal] = [0, 1, -1, .nan, Decimal(1) / Decimal(3), Decimal(floatLiteral: 0.07), .greatestFiniteMagnitude]
        // pump amounts, rates and durations
        decimals += (0 ... 4000).map { Decimal($0) / 20 }
        decimals += (0 ... 4000).map { Decimal($0) / 10 + Decimal(string: "0.1")! }
        // digits a double holds and digits it does not, at every exponent near the exact powers of ten
        for _ in 0 ..< 40000 {
            let bits = random.next()
            let significand = bits >> (random.next() % 64)
            let exponent = Int(random.next() % 61) - 30
            let sign: FloatingPointSign = random.next() % 2 == 0 ? .plus : .minus
            decimals.append(Decimal(sign: sign, exponent: exponent, significand: Decimal(significand)))
        }
        for exponent in -30 ... 30 {
            for significand: UInt64 in [1, 9, 1 << 53 - 1, 1 << 53, 1 << 53 + 1, .max] {
                decimals.append(Decimal(sign: .plus, exponent: exponent, significand: Decimal(significand)))
            }
        }
        // more digits than 64 bits
        decimals += [Decimal(UInt64.max) * Decimal(UInt64.max), Decimal(UInt64.max) * 65536 / 10000]

        var different = 0
        for decimal in decimals where decimal.double.bitPattern != Self.throughText(decimal).bitPattern {
            // every NaN is the same answer
            if decimal.double.isNaN, Self.throughText(decimal).isNaN { continue }
            different += 1
            if different <= 5 { Issue.record("\(decimal): \(decimal.double) ≠ \(Self.throughText(decimal))") }
        }
        #expect(different == 0)
    }

    @Test func doubleToDecimalIsTheTextsDecimal() {
        var random = Random(state: 11)
        var doubles: [Double] = [
            0, -0.0, .nan, .infinity, -.infinity, 0.1 + 0.2, 0.07, 1E15, -1E15, 999_999_999_999_999, 99_999_999_999.9999,
            100_000_000_000, 1E-4, 5E-5, 4.9999E-5, 1E-5, 5E-324, .greatestFiniteMagnitude, 1E128, 1E-112, 0.30000000000000004
        ]
        // what the totals round to, and around it
        for tenThousandths in -200_000 ... 200_000 {
            let value = Double(tenThousandths) / 10000
            doubles += [value, value.nextUp, value.nextDown]
        }
        for _ in 0 ..< 40000 {
            doubles.append(Double(bitPattern: random.next()))
            let whole = Double(Int64(bitPattern: random.next()) >> (random.next() % 63))
            doubles += [whole / 10000, whole / 1000, whole / 100, whole, whole / 100_000]
        }

        var different = 0
        for double in doubles where !Self.identical(double.decimal, Self.throughText(double)) {
            different += 1
            if different <= 5 { Issue.record("\(double): \(double.decimal) ≠ \(Self.throughText(double))") }
        }
        #expect(different == 0)
    }

    /// Never NaN, never a crash. Profile generation validates its inputs first, so only a magnitude below
    /// 1e-112 gets here.
    @Test func whatADecimalCannotHoldBecomesZero() {
        for value in [
            Double.nan, -.nan, .signalingNaN, .infinity, -.infinity, 12 / 0.0, 1E300, -1E300, 5E-324, 1E128, 1E150,
            1.5E-128, 1.2600000000000001E-126, .greatestFiniteMagnitude, .leastNormalMagnitude
        ] {
            #expect(value.decimal == 0, "\(value)")
            #expect(!value.decimal.isNaN, "\(value)")
        }
    }

    /// 0 and every magnitude from 1e-112 to below 1e128 converts exactly.
    @Test func representableMagnitudes() {
        var rng = SeededGenerator(seed: 12)
        for exponent in -112 ..< 128 {
            for _ in 0 ..< 40 {
                let magnitude = Double.random(in: 1 ..< 10, using: &rng) * pow(10, Double(exponent))
                let value = min(max(magnitude, 1E-112), 1E128.nextDown) * (rng.chance(0.5) ? 1 : -1)
                #expect(value.decimal.double == value, "\(value)")
            }
        }
        for value in [0, -0.0, 1E-112, -1E-112, 1E128.nextDown, 9.999999999999999E127, 1.2345678901234567E-112] {
            #expect(value.decimal.double == value, "\(value)")
        }
    }
}

/// Each kind of difference the comparison is there to catch is reported; only what `Tolerance` allows passes.
@Suite struct ProfileComparisonTests {
    private let profile: Profile

    init() throws {
        var input = ProfileCase()
        input.tempTargets = [TempTarget(
            name: nil, createdAt: input.clock, targetTop: 140, targetBottom: 120, duration: 30, enteredBy: nil, reason: nil
        )]
        input.settings.autoisf_max = dec("1.35")
        profile = try input.swiftProfile(timeZone: TimeZone(identifier: ProfileCase.newYork)!)
    }

    private static func isf(_ values: [Decimal]) -> InsulinSensitivities {
        InsulinSensitivities(units: .mgdL, userPreferredUnits: .mgdL, sensitivities: values.map {
            InsulinSensitivityEntry(sensitivity: $0, offset: 0, start: "00:00:00")
        })
    }

    private static func carbs(ratio: Decimal) -> CarbRatios {
        CarbRatios(units: .grams, schedule: [CarbRatioEntry(start: "00:00:00", offset: 0, ratio: ratio)])
    }

    private static func targets(low: Decimal, offset: Int) -> BGTargets {
        BGTargets(units: .mgdL, userPreferredUnits: .mgdL, targets: [
            BGTargetEntry(low: low, high: 140, start: "00:00:00", offset: offset)
        ])
    }

    private func changed(_ change: (inout Profile) -> Void) -> [String] {
        var other = profile
        change(&other)
        return differences(profile, other)
    }

    @Test func equalProfilesHaveNoDifferences() {
        #expect(differences(profile, profile).isEmpty)
        #expect(changed { $0.isfProfile = Self.isf([50]) }.isEmpty)
        #expect(changed { $0.carbRatios = Self.carbs(ratio: 10) }.isEmpty)
        #expect(changed { $0.bgTargets = Self.targets(low: 120, offset: 0) }.isEmpty)
        #expect(profile.temptargetSet == true)
        #expect(profile.model == "Dash")
    }

    @Test func numbersWithinToleranceAreEqual() {
        #expect(changed { $0.currentBasal *= 1 + 1E-10 }.isEmpty)
        #expect(changed { $0.sens = 50.00000000001 }.isEmpty)
        #expect(changed { $0.iaps.autoisf_max = dec("1.3500000000001") }.isEmpty)
        #expect(
            changed { $0.basalProfile[0] = BasalProfileEntry(start: "00:00:00", minutes: 0, rate: Decimal(floatLiteral: 1)) }
                .isEmpty
        )
        #expect(changed { $0.maxIOB = 1E-13 }.isEmpty) // was 0: the absolute floor
        #expect(changed { $0.dynamicVariables.date += 0.0005 }.isEmpty)
        #expect(Tolerance.equal(dec("0.3333333333333333"), Decimal(1) / Decimal(3)))
        #expect(Tolerance.equal(Decimal(floatLiteral: 0.07), dec("0.07")))
    }

    @Test func aNumberOffByAMillionthIsReported() {
        #expect(changed { $0.currentBasal *= 1 + 1E-6 } == ["currentBasal: swift 1.0 ≠ js 1.000001"])
        #expect(changed { $0.currentBasal *= 1 - 1E-6 }.count == 1)
        #expect(changed { $0.sens *= 1 + 1E-8 }.count == 1)
        #expect(changed { $0.minBG += 1 }.count == 1)
        #expect(changed { $0.maxIOB = 1E-9 }.count == 1) // was 0
        #expect(changed { $0.maxIOB = .nan }.count == 1)
        #expect(changed { $0.currentBasal = -$0.currentBasal }.count == 1)
        #expect(changed { $0.halfBasalExerciseTarget *= 1 + 1E-6 }.count == 1)
        // Decimals, at every depth
        #expect(changed { $0.iaps.autoisf_max *= dec("1.000001") } == ["iaps.autoisf_max: swift 1.35 ≠ js 1.35000135"])
        #expect(changed { $0.dynamicVariables.overridePercentage *= dec("1.000001") }.count == 1)
        #expect(changed { $0.dynamicVariables.autoISFoverrides.autoisf_max *= dec("1.000001") }.count == 1)
        #expect(
            changed { $0.isfProfile = Self.isf([dec("50.00005")]) } ==
                ["isfProfile.sensitivities[0].sensitivity: swift 50 ≠ js 50.00005"]
        )
        #expect(changed { $0.carbRatios = Self.carbs(ratio: dec("10.00001")) }.count == 1)
        #expect(changed { $0.bgTargets = Self.targets(low: 121, offset: 0) }.count == 1)
        // one rounding step of a basal rate is far outside the tolerance
        #expect(
            changed { $0.basalProfile[0] = BasalProfileEntry(start: "00:00:00", minutes: 0, rate: dec("1.001")) }
                == ["basalProfile[0].rate: swift 1 ≠ js 1.001"]
        )
        #expect(!Tolerance.equal(0.5, 0.501))
    }

    @Test func everythingElseIsExact() {
        // booleans
        #expect(changed { $0.enableUAM.toggle() } == ["enableUAM: swift false ≠ js true"])
        #expect(changed { $0.iaps.closedLoop.toggle() }.count == 1)
        #expect(changed { $0.dynamicVariables.useOverride.toggle() }.count == 1)
        #expect(changed { $0.dynamicVariables.autoISFoverrides.autoisf.toggle() }.count == 1)
        // nil against a value
        #expect(changed { $0.temptargetSet = nil } == ["temptargetSet: swift Optional(true) ≠ js nil"])
        #expect(changed { $0.model = nil }.count == 1)
        #expect(changed { $0.oldISF = 50 }.count == 1)
        #expect(changed { $0.createdAt = Date() }.count == 1)
        // strings, enums, integers
        #expect(changed { $0.model = "Dash " }.count == 1)
        #expect(changed { $0.type = "iaps" }.count == 1)
        #expect(changed { $0.curve = .ultraRapid }.count == 1)
        #expect(changed { $0.outUnits = .mmolL }.count == 1)
        #expect(changed { $0.bgTargets = Self.targets(low: 120, offset: 1) } == ["bgTargets.targets[0].offset: swift 0 ≠ js 1"])
        #expect(changed { $0.iaps.nightTime.startHour += 1 }.count == 1)
        // array lengths
        #expect(changed { $0.basalProfile.append($0.basalProfile[0]) }.count == 1)
        #expect(changed { $0.isfProfile = Self.isf([]) }.count == 1)
        #expect(changed { $0.isfProfile = Self.isf([50, 50]) }.count == 1)
        // dates beyond a millisecond
        #expect(changed { $0.dynamicVariables.date += 0.002 }.count == 1)
        // several at once: each is listed
        #expect(changed { $0.enableUAM.toggle()
            $0.sens = 51
            $0.temptargetSet = nil }.count == 3)
    }
}
