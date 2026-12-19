@testable import BoostCore
import XCTest

/// The 30-minute low temp set with an SMB when under 30 minutes of basal are to be held back: its rate
/// delivers the other minutes.
final class BoostSmbLowTempTests: XCTestCase {
    func testTheLowTempDeliversTheMinutesNotHeldBack() throws {
        // naive eventual BG 38 and lowest IOB prediction 142 around a target of 100: 0.2 U, 12 minutes of a 1 U/h basal
        let rT = try BoostV1Engine.determineBasal(input(iob: 1.64))
        XCTAssertGreaterThan(try XCTUnwrap(rT.units), 0)
        XCTAssertEqual(rT.duration, 30)
        XCTAssertEqual(try XCTUnwrap(rT.rate), 0.6, accuracy: 1E-9)
        XCTAssertTrue(rT.reason.contains("setting 30m low temp of 0.6U/h"), rT.reason)
    }

    func testMoreToHoldBackGivesALowerRate() throws {
        // naive eventual BG 28: 0.3 U, 18 minutes
        let rT = try BoostV1Engine.determineBasal(input(iob: 1.84))
        XCTAssertEqual(rT.duration, 30)
        XCTAssertEqual(try XCTUnwrap(rT.rate), 0.4, accuracy: 1E-9)
    }

    /// 120 rising 4 per 5 minutes at noon, no insulin activity, no target raise, Boost's gate closed (regular oref1),
    /// no ML models.
    private func input(iob: Double) -> V1Inputs {
        let now = 1_781_524_800_000.0
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let profile = V1Profile(
            maxIob: 6, maxDailyBasal: 1, maxBasal: 4, minBg: 100, maxBg: 100, carbRatio: 10, sens: 50,
            maxDailySafetyMultiplier: 3, currentBasalSafetyMultiplier: 4,
            sensitivityRaisesTarget: false, remainingCarbsCap: 90,
            enableUAM: true, smbInterval: 3, enableSMBWithCOB: true, enableSMBWithTemptarget: false,
            allowSMBWithHighTemptarget: false, enableSMBAlways: true, enableSMBAfterCarbs: true,
            maxSMBBasalMinutes: 30, maxUAMSMBBasalMinutes: 30, bolusIncrement: 0.05, carbsReqThreshold: 1,
            currentBasal: 1, temptargetSet: false, autosensMax: 1.2, lgsThreshold: 65,
            variableSens: 50, insulinDivisor: 55, tdd: 0, dynISFBgCap: 210, dynISFBgCapped: 120,
            sensNormalTarget: 50, normalTarget: 99, dynISFvelocity: 0, insulinPeak: 75,
            boostActive: false, profileSwitch: 100, boostBolus: 2.5, boostMaxIOB: 6, boostInsulinReq: 50,
            boostScale: 1, boostPercentScale: 200, enableBoostPercentScale: true, enableCircadianISF: false,
            recentLowBG: 120
        )
        return V1Inputs(
            glucoseStatus: V1GlucoseStatus(glucose: 120, delta: 4, shortAvgDelta: 4, longAvgDelta: 4, date: now - 60000),
            currentTemp: V1CurrentTemp(duration: 0, rate: 0),
            iobArray: [V1IobTick(iob: iob, activity: 0, zeroTempActivity: 0)]
                + Array(repeating: V1IobTick(iob: 0, activity: 0, zeroTempActivity: 0), count: 47),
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
            calendar: utc
        )
    }
}
