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
