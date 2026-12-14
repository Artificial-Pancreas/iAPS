@testable import FreeAPS
import LoopKit
import XCTest

final class SMBIncrementTests: XCTestCase {
    func testStandardConcentrationKeepsThePreference() {
        XCTAssertEqual(OpenAPS.smbIncrement(preference: 0.05, concentration: 1), 0.05)
        XCTAssertEqual(OpenAPS.smbIncrement(preference: 0.1, concentration: 1), 0.1)
    }

    func testConcentratedInsulinWidensTheStep() {
        XCTAssertEqual(OpenAPS.smbIncrement(preference: 0.05, concentration: 2), Decimal(string: "0.1"))
        XCTAssertEqual(OpenAPS.smbIncrement(preference: 0.025, concentration: 2), Decimal(string: "0.05"))
    }

    func testDilutedInsulinNarrowsTheStep() {
        XCTAssertEqual(OpenAPS.smbIncrement(preference: 0.05, concentration: 0.5), Decimal(string: "0.025"))
        XCTAssertEqual(OpenAPS.smbIncrement(preference: 0.05, concentration: 0.4), Decimal(string: "0.02"))
        XCTAssertEqual(OpenAPS.smbIncrement(preference: 0.025, concentration: 0.5), Decimal(string: "0.0125"))
    }

    func testEveryStepIsOnePumpStepInDeviceUnits() {
        for concentration in [0.4, 0.5, 1, 2, 5] {
            let step = OpenAPS.smbIncrement(preference: 0.05, concentration: concentration)
            XCTAssertEqual(DoseEntry.toDeviceUnits(step, concentration: concentration), 0.05, accuracy: 1E-9)
        }
    }

    func testInvalidConcentrationKeepsThePreference() {
        XCTAssertEqual(OpenAPS.smbIncrement(preference: 0.05, concentration: 0), 0.05)
        XCTAssertEqual(OpenAPS.smbIncrement(preference: 0.05, concentration: -2), 0.05)
    }
}

final class BolusThresholdTests: XCTestCase {
    private let mmolL: Decimal = 0.0555
    private let mgdL: Decimal = 1

    private func threshold(target: Decimal, setting: Decimal, conversion: Decimal) -> Double {
        let value = Bolus.StateModel.glucoseThreshold(target: target, setting: setting, conversion: conversion)
        return NSDecimalNumber(decimal: value).doubleValue
    }

    func testMmolLSettingAboveFloorIsKeptOnEveryCalculation() {
        // floor 5.5 - 0.5 * (5.5 - 2.22) = 3.86, setting 70 mg/dL = 3.885 mmol/L
        for _ in 0 ..< 3 {
            XCTAssertEqual(threshold(target: 5.5, setting: 70, conversion: mmolL), 3.885, accuracy: 1E-9)
        }
    }

    func testMmolLMinPredBGBetweenFloorAndSettingIsGatedOnEveryCalculation() {
        let minPredBG = 3.87
        for _ in 0 ..< 3 {
            XCTAssertLessThan(minPredBG, threshold(target: 5.5, setting: 70, conversion: mmolL))
        }
    }

    func testMmolLFloorAboveSetting() {
        // setting 60 mg/dL = 3.33 mmol/L, below the floor
        XCTAssertEqual(threshold(target: 5.5, setting: 60, conversion: mmolL), 3.86, accuracy: 1E-9)
    }

    func testMgdL() {
        // floor 100 - 0.5 * (100 - 40) = 70
        for _ in 0 ..< 3 {
            XCTAssertEqual(threshold(target: 100, setting: 75, conversion: mgdL), 75, accuracy: 1E-9)
            XCTAssertEqual(threshold(target: 100, setting: 65, conversion: mgdL), 70, accuracy: 1E-9)
        }
    }
}
