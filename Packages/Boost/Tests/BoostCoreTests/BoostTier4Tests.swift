@testable import BoostCore
import XCTest

/// Tier 4 (UAM_HIGH_BOOST) divides the boosted share of insulin required by the insulin-required factor a
/// second time: the author's reduction of this tier's bolus, kept as upstream has it.
final class BoostTier4Tests: XCTestCase {
    func testUAMHighBoostDividesTheBoostedShareAgain() throws {
        let now = 1_781_524_800_000.0
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let profile = V1Profile(
            maxIob: 6, maxDailyBasal: 1, maxBasal: 4, minBg: 100, maxBg: 100, carbRatio: 10, sens: 50,
            maxDailySafetyMultiplier: 3, currentBasalSafetyMultiplier: 4,
            enableUAM: true, smbInterval: 3, enableSMBWithCOB: true, enableSMBWithTemptarget: false,
            allowSMBWithHighTemptarget: false, enableSMBAlways: true, enableSMBAfterCarbs: true,
            maxSMBBasalMinutes: 30, maxUAMSMBBasalMinutes: 30, bolusIncrement: 0.05, carbsReqThreshold: 1,
            currentBasal: 1, temptargetSet: false, autosensMax: 1.2, lgsThreshold: 65,
            variableSens: 50, insulinDivisor: 55, tdd: 0, dynISFBgCap: 210, dynISFBgCapped: 200,
            sensNormalTarget: 50, normalTarget: 99, dynISFvelocity: 0, insulinPeak: 75,
            boostActive: true, profileSwitch: 100, boostBolus: 2.5, boostMaxIOB: 6, boostInsulinReq: 50,
            boostScale: 1, boostPercentScale: 200, enableBoostPercentScale: true, enableCircadianISF: false,
            recentLowBG: 160
        )
        // delta 9 > 8 at 200 mg/dL; the deltas are equal, so UAM Boost (tier 3) does not fire
        let input = V1Inputs(
            glucoseStatus: V1GlucoseStatus(glucose: 200, delta: 9, shortAvgDelta: 9, longAvgDelta: 9, date: now - 60000),
            currentTemp: V1CurrentTemp(duration: 0, rate: 0),
            iobArray: Array(repeating: V1IobTick(iob: 0, activity: 0, zeroTempActivity: 0), count: 48),
            profile: profile,
            autosensRatio: 1,
            meal: V1MealData(),
            microBolusAllowed: true,
            currentTime: now,
            flatBGsDetected: false,
            ml: V1MlModels(),
            recentSmbVolume60Min: 0,
            cumulativeSmbCap60Min: 10,
            recentLowBG45Min: 999,
            timeSinceLastSmbMin: 720,
            postRescueTightRampCap: nil,
            calendar: utc
        )
        let rT = try BoostV1Engine.determineBasal(input)
        XCTAssertEqual(rT.boostTier, "UAM_HIGH_BOOST")
        let insulinReq = try XCTUnwrap(rT.insulinReq)
        // insulinReqPCT = 100 / 50 = 2; the boost starts at the basal, 1 U
        let share = insulinReq / 2
        XCTAssertGreaterThan(share, 1)
        let boosted = min(1 + 0.5 * share, share)
        let expected = (min(boosted / 2, 2.5) * 20).rounded(.down) / 20
        XCTAssertEqual(try XCTUnwrap(rT.units), expected, accuracy: 1E-9)
        // a single divide would give twice as much
        XCTAssertLessThan(expected, (min(boosted, 2.5) * 20).rounded(.down) / 20)
    }
}
