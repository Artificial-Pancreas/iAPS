@testable import BoostCore
import XCTest

/// V1 gives no SMB from a non-finite value, refuses carbs on board without carbs, and formats any Double.
final class BoostV1NonFiniteTests: XCTestCase {
    func testTheMaxIOBClampGivesNothingForANonFiniteSMB() {
        for value in [Double.nan, .infinity, -.infinity] {
            XCTAssertEqual(BoostV1Engine.smbWithinMaxIob(value, maxIob: 6, iob: 1, bolusIncrement: 0.1), 0, "\(value)")
            XCTAssertEqual(BoostV1Engine.smbWithinMaxIob(0.5, maxIob: value, iob: 1, bolusIncrement: 0.1), 0, "\(value)")
            XCTAssertEqual(BoostV1Engine.smbWithinMaxIob(0.5, maxIob: 6, iob: value, bolusIncrement: 0.1), 0, "\(value)")
        }
        // finite: as before
        XCTAssertEqual(BoostV1Engine.smbWithinMaxIob(0.5, maxIob: 6, iob: 1, bolusIncrement: 0.1), 0.5)
        XCTAssertEqual(BoostV1Engine.smbWithinMaxIob(7, maxIob: 6, iob: 1.03, bolusIncrement: 0.1), 4.9, accuracy: 1E-9)
        XCTAssertEqual(BoostV1Engine.smbWithinMaxIob(7, maxIob: 6, iob: 1.03, bolusIncrement: 0), 4.97, accuracy: 1E-9)
        XCTAssertEqual(BoostV1Engine.smbWithinMaxIob(0.5, maxIob: 1, iob: 1, bolusIncrement: 0.1), 0)
        // a non-finite increment: the headroom unrounded, never NaN
        XCTAssertEqual(BoostV1Engine.smbWithinMaxIob(7, maxIob: 6, iob: 1.03, bolusIncrement: .infinity), 4.97, accuracy: 1E-9)
    }

    func testFmtFormatsEveryDouble() {
        XCTAssertEqual(BoostV1Engine.fmt(.nan), "NaN")
        XCTAssertEqual(BoostV1Engine.fmt(.infinity), "Infinity")
        XCTAssertEqual(BoostV1Engine.fmt(-.infinity), "-Infinity")
        XCTAssertEqual(BoostV1Engine.fmt(3), "3")
        XCTAssertEqual(BoostV1Engine.fmt(-2), "-2")
        XCTAssertEqual(BoostV1Engine.fmt(1.25), "1.25")
        XCTAssertEqual(BoostV1Engine.fmt(1E20), String(1E20))
        XCTAssertEqual(BoostV1Engine.fmt(-1E20), String(-1E20))
    }

    func testCarbsOnBoardWithoutCarbsThrow() {
        for (carbs, cob) in [(0.0, 10.0), (-5, 10), (0, -3), (.nan, 0), (0, .nan), (.infinity, 10), (10, .infinity)] {
            XCTAssertThrowsError(
                try BoostV1Engine.determineBasal(input(carbs: carbs, mealCOB: cob)),
                "\(carbs) \(cob)"
            ) { error in
                guard case V1EngineError.invalidMeal = error else { return XCTFail("\(error)") }
            }
        }
    }

    func testNoCarbsAndNoCOBDecideAsBefore() throws {
        let rT = try BoostV1Engine.determineBasal(input(carbs: 0, mealCOB: 0))
        for value in [rT.insulinReq, rT.minGuardBG, rT.minPredBG, rT.eventualBG] {
            XCTAssertTrue(try XCTUnwrap(value).isFinite)
        }
        XCTAssertFalse(rT.reason.contains("NaN"), rT.reason)
        XCTAssertNoThrow(try BoostV1Engine.determineBasal(input(carbs: 20, mealCOB: 10)))
    }

    /// Flat 120 at noon, the profile Boost runs with (remaining carbs cap 90), no ML models.
    private func input(carbs: Double, mealCOB: Double) -> V1Inputs {
        let now = 1_781_524_800_000.0
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let profile = V1Profile(
            maxIob: 6, maxDailyBasal: 1, maxBasal: 4, minBg: 100, maxBg: 100, carbRatio: 10, sens: 50,
            maxDailySafetyMultiplier: 3, currentBasalSafetyMultiplier: 4, remainingCarbsCap: 90,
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
            glucoseStatus: V1GlucoseStatus(glucose: 120, delta: 0, shortAvgDelta: 0, longAvgDelta: 0, date: now - 60000),
            currentTemp: V1CurrentTemp(duration: 0, rate: 0),
            iobArray: (0 ..< 48).map { V1IobTick(iob: 1 - Double($0) / 48, activity: 0.01, zeroTempActivity: 0.005) },
            profile: profile,
            autosensRatio: 1,
            meal: V1MealData(carbs: carbs, mealCOB: mealCOB, lastCarbTime: carbs > 0 ? now - 30 * 60000 : 0),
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
    }
}
