@testable import FreeAPS
import XCTest

class FileStorageTests: XCTestCase {
    let fileStorage = BaseFileStorage()

    struct DummyObject: JSON {
        let id: String
        let value: Decimal
    }

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    /// Every stored setting must survive a save and a reload: `FreeAPSSettings` decodes key by key (to accept
    /// incomplete files), so a property the decoder misses silently reverts to its default on every app start.
    /// Every encoded value gets a non-default one, a nested object's field by field (`nightTime.startHour`), so a new
    /// property, or a field a nested decoder misses, is covered without listing it here; one whose type rejects the
    /// generic change (an enum, a date) gets its value in `seed` (which sets only that value, not its object's others).
    func testFreeAPSSettingsRoundTripKeepsEveryProperty() throws {
        var seed = FreeAPSSettings()
        seed.units = .mgdL
        seed.displayOnWatch = .steps
        seed.lightMode = .dark
        seed.birthDate = Date(timeIntervalSince1970: 643_000_000)
        seed.loopEventsPlacement = .top
        for keyPath in [
            \FreeAPSSettings.glucoseUploadSchedule,
            \.treatmentsAndLoopsUploadSchedule,
            \.deviceStatusUploadSchedule
        ] {
            seed[keyPath: keyPath].onWifi.interval = .everyHour
            seed[keyPath: keyPath].onCellular.interval = .every12Hours
        }
        seed.glucoseSmoothing.algorithm = .kalman
        seed.glucoseSmoothing.savitzkyGolay.passes = .two
        seed.glucoseSmoothing.kalman.responsiveness = .calm

        let defaults = try leaves(jsonObject(FreeAPSSettings()))
        let expected = try nonDefault(jsonObject(seed), defaults: jsonObject(FreeAPSSettings()))
        let expectedLeaves = leaves(expected)
        for (path, value) in expectedLeaves {
            XCTAssertNotEqual(value as? NSObject, defaults[path] as? NSObject, "\(path): give it a non-default value in seed")
        }

        let decoded = try JSONCoding.decoder.decode(
            FreeAPSSettings.self,
            from: JSONSerialization.data(withJSONObject: expected)
        )
        let actual = try leaves(jsonObject(decoded))

        XCTAssertEqual(Set(actual.keys), Set(expectedLeaves.keys))
        for (path, value) in expectedLeaves {
            XCTAssertEqual(actual[path] as? NSObject, value as? NSObject, "\(path) is not decoded")
        }
        XCTAssertEqual(decoded.ketoProtectBasalPercent, 21)
    }

    private func jsonObject(_ settings: FreeAPSSettings) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONCoding.encoder.encode(settings)) as? [String: Any])
    }

    /// `seed`'s values, each one equal to its default changed (`nonDefault`); a nested object field by field, whatever
    /// `seed` set in it.
    private func nonDefault(_ seed: [String: Any], defaults: [String: Any]) -> [String: Any] {
        var result: [String: Any] = [:]
        for (key, value) in seed {
            if let nested = value as? [String: Any] {
                result[key] = nonDefault(nested, defaults: defaults[key] as? [String: Any] ?? [:])
            } else if (value as? NSObject) == (defaults[key] as? NSObject) {
                result[key] = nonDefault(value)
            } else {
                result[key] = value
            }
        }
        return result
    }

    private func nonDefault(_ value: Any) -> Any {
        switch value {
        case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID():
            return !number.boolValue
        case let number as NSNumber:
            // A whole number, so Decimal and Double settings round-trip exactly
            return Int(number.doubleValue.rounded(.down)) + 1
        case let string as String:
            return string + " (changed)"
        default:
            return value
        }
    }

    /// Every value of `object` that is not an object, by its path (`nightTime.startHour`).
    private func leaves(_ object: [String: Any], prefix: String = "") -> [String: Any] {
        var result: [String: Any] = [:]
        for (key, value) in object {
            if let nested = value as? [String: Any] {
                result.merge(leaves(nested, prefix: prefix + key + "."), uniquingKeysWith: { first, _ in first })
            } else {
                result[prefix + key] = value
            }
        }
        return result
    }
}

final class LoopEventFailureTests: XCTestCase {
    func testNoPumpIsNotAnEvent() {
        XCTAssertNil(LoopEvent.failure(APSError.pumpNotConfigured))
        XCTAssertNil(LoopEvent.failure(APSError.invalidPumpState(message: "Pump not set")))
        XCTAssertNil(LoopEventType(failure: APSError.pumpNotConfigured))
        XCTAssertNil(LoopEventType(failure: APSError.invalidPumpState(message: "Pump not set")))
    }

    func testInvalidPumpStateMapping() {
        XCTAssertEqual(LoopEventType(failure: APSError.invalidPumpState(message: "Pump suspended")), .pumpSuspended)
        XCTAssertEqual(
            LoopEventType(failure: APSError.invalidPumpState(message: "Basal delivery state is unavailable")),
            .pumpError
        )
        XCTAssertEqual(
            LoopEventType(failure: APSError.invalidPumpState(message: "Invalid basal delivery state: nil")),
            .pumpError
        )
    }

    func testOtherFailuresAreStillRecorded() {
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
        let suspended = LoopEvent.failure(APSError.invalidPumpState(message: "Pump suspended"), timestamp: timestamp)
        XCTAssertEqual(suspended?.type, .pumpSuspended)
        XCTAssertEqual(suspended?.timestamp, timestamp)
        XCTAssertEqual(LoopEvent.failure(APSError.glucoseError(message: "Glucose data is stale"))?.type, .glucoseData)
        XCTAssertEqual(LoopEvent.failure(APSError.bolusInProgress(message: "busy"))?.type, .pumpBusy)
        XCTAssertEqual(LoopEvent.failure(APSError.apsError(message: "no suggestion"))?.type, .algorithm)
        XCTAssertEqual(LoopEvent.failure(NSError(domain: "test", code: 1))?.type, .loopFailed)
        // a pump command failure is recorded by the device data manager, not here
        XCTAssertNil(LoopEvent.failure(APSError.pumpError(NSError(domain: "test", code: 1))))
    }

    func testStoredPumpNotConfiguredEventsAreDropped() {
        let now = Date()
        let events = [
            LoopEvent(id: "old", timestamp: now.addingTimeInterval(-27 * 3600), type: .pumpBusy),
            LoopEvent(id: "noPump", timestamp: now.addingTimeInterval(-120), type: .pumpNotConfigured),
            LoopEvent(id: "earlier", timestamp: now.addingTimeInterval(-180), type: .glucoseData),
            LoopEvent(id: "later", timestamp: now.addingTimeInterval(-60), type: .pumpSuspended)
        ]
        XCTAssertEqual(BaseLoopEventsStorage.filterOldAndSort(events).map(\.id), ["later", "earlier"])
    }

    func testStoredPumpNotConfiguredEventStillDecodes() throws {
        let data = Data(#""pumpNotConfigured""#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(LoopEventType.self, from: data), .pumpNotConfigured)
    }
}

final class LoopEventSpanTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func event(_ type: LoopEventType, at minutes: Double) -> LoopEvent {
        LoopEvent(id: "\(type.rawValue)-\(minutes)", timestamp: t0.addingTimeInterval(minutes * 60), type: type)
    }

    func testNoEvents() {
        let result = LoopEvent.collapsingRuns(in: [])
        XCTAssertTrue(result.spans.isEmpty)
        XCTAssertTrue(result.singles.isEmpty)
    }

    func testSingleSuspendedEventStaysADot() {
        let events = [event(.pumpSuspended, at: 0)]
        let result = LoopEvent.collapsingRuns(in: events)
        XCTAssertTrue(result.spans.isEmpty)
        XCTAssertEqual(result.singles, events)
    }

    func testRunBecomesOneSpan() {
        let events = [0, 5, 10, 15].map { event(.pumpSuspended, at: $0) }
        let result = LoopEvent.collapsingRuns(in: events)
        XCTAssertEqual(result.spans.count, 1)
        XCTAssertEqual(result.spans.first?.type, .pumpSuspended)
        XCTAssertEqual(result.spans.first?.events, events)
        XCTAssertEqual(result.spans.first?.start, events.first?.timestamp)
        XCTAssertEqual(result.spans.first?.end, events.last?.timestamp)
        XCTAssertTrue(result.singles.isEmpty)
    }

    func testRunSurvivesHolesUpToTheLimit() {
        // cycles with nothing to enact record no event
        let events = [0, 15, 31].map { event(.pumpSuspended, at: $0) }
        let result = LoopEvent.collapsingRuns(in: events)
        XCTAssertEqual(result.spans.map(\.events.count), [3])
    }

    func testLongerPauseSplitsTheRun() {
        let events = [0, 5, 22, 27, 60].map { event(.pumpSuspended, at: $0) }
        let result = LoopEvent.collapsingRuns(in: events)
        XCTAssertEqual(result.spans.map(\.events.count), [2, 2])
        XCTAssertEqual(result.spans.map(\.start), [events[0].timestamp, events[2].timestamp])
        XCTAssertEqual(result.spans.map(\.end), [events[1].timestamp, events[3].timestamp])
        XCTAssertEqual(result.singles, [events[4]])
    }

    func testAnotherEventEndsTheRun() {
        let events = [
            event(.pumpSuspended, at: 0),
            event(.pumpSuspended, at: 5),
            event(.appStart, at: 7),
            event(.pumpSuspended, at: 10),
            event(.cgmError, at: 12)
        ]
        let result = LoopEvent.collapsingRuns(in: events)
        XCTAssertEqual(result.spans.map(\.events), [[events[0], events[1]]])
        XCTAssertEqual(result.singles, [events[2], events[3], events[4]])
    }

    func testOtherTypesAreNotCollapsed() {
        let events = [0, 5, 10].map { event(.pumpCommunication, at: $0) }
        let result = LoopEvent.collapsingRuns(in: events)
        XCTAssertTrue(result.spans.isEmpty)
        XCTAssertEqual(result.singles, events)
    }

    func testUnsortedInputAndACustomSet() {
        let events = [10, 0, 5].map { event(.pumpBusy, at: $0) }
        let result = LoopEvent.collapsingRuns(in: events, types: [.pumpBusy, .pumpSuspended])
        XCTAssertEqual(result.spans.count, 1)
        XCTAssertEqual(result.spans.first?.events.map(\.id), [events[1], events[2], events[0]].map(\.id))
    }

    func testAdjacentRunsOfDifferentTypesStayApart() {
        let events = [
            event(.pumpBusy, at: 0),
            event(.pumpBusy, at: 5),
            event(.pumpSuspended, at: 10),
            event(.pumpSuspended, at: 15)
        ]
        let result = LoopEvent.collapsingRuns(in: events, types: [.pumpBusy, .pumpSuspended])
        XCTAssertEqual(result.spans.map(\.type), [.pumpBusy, .pumpSuspended])
        XCTAssertTrue(result.singles.isEmpty)
    }
}

/// The oref `profile` result copies `half_basal_exercise_target` and `SMBInterval` from `Preferences`, where both are
/// `Decimal`: a half-basal target entered in mmol/L is stored in mg/dL unrounded (8.5 mmol/L = 153.1531531531531).
final class ProfileDecodingTests: XCTestCase {
    private static let halfBasalKey = "half_basal_exercise_target"
    private static let smbIntervalKey = "SMBInterval"

    /// A complete profile JSON (every key `Profile` requires), with the two values written as the given number literals.
    private func profileJSON(halfBasalExerciseTarget: String, smbInterval: String) throws -> Data {
        let dynamicVariables = DynamicVariables(
            average_total_data: 0,
            weightedAverage: 0,
            weigthPercentage: 0,
            past2hoursAverage: 0,
            date: Date(timeIntervalSince1970: 1_800_000_000),
            isEnabled: false,
            presetActive: false,
            overridePercentage: 100,
            useOverride: false,
            duration: 0,
            unlimited: false,
            hbt: 160,
            overrideTarget: 0,
            smbIsOff: false,
            advancedSettings: false,
            isfAndCr: false,
            isf: false,
            cr: false,
            basal: false,
            smbIsAlwaysOff: false,
            start: 0,
            end: 0,
            smbMinutes: 0,
            uamMinutes: 0,
            maxIOB: 0,
            overrideMaxIOB: false,
            preset: "",
            autoISFoverrides: AutoISFsettings(),
            aisfOverridden: false
        )
        let template = Profile(
            halfBasalExerciseTarget: 987_654_321,
            smbInterval: 123_456_789,
            curve: .rapidActing,
            carbRatios: .initial,
            isfProfile: .initial,
            bgTargets: .initial,
            iaps: FreeAPSSettings(),
            dynamicVariables: dynamicVariables
        )
        var json = try XCTUnwrap(String(data: JSONCoding.encoder.encode(template), encoding: .utf8))
        for (key, placeholder, value) in [
            (Self.halfBasalKey, "987654321", halfBasalExerciseTarget),
            (Self.smbIntervalKey, "123456789", smbInterval)
        ] {
            let range = try XCTUnwrap(json.range(of: "\"\(key)\" : \(placeholder)"), "\(key) is not in the template")
            json.replaceSubrange(range, with: "\"\(key)\" : \(value)")
        }
        return Data(json.utf8)
    }

    /// The number literal a profile is encoded with for `key`, as the JS side receives it.
    private func encodedLiteral(_ key: String, of profile: Profile) throws -> String {
        let json = try XCTUnwrap(String(data: JSONCoding.encoder.encode(profile), encoding: .utf8))
        let line = try XCTUnwrap(
            json.components(separatedBy: "\n").first { $0.contains("\"\(key)\" : ") },
            "\(key) is not encoded"
        )
        return line.components(separatedBy: " : ")[1].trimmingCharacters(in: CharacterSet(charactersIn: ", "))
    }

    func testFractionalHalfBasalExerciseTargetDecodes() throws {
        let data = try profileJSON(halfBasalExerciseTarget: "153.1531531531531", smbInterval: "3")
        let profile = try JSONCoding.decoder.decode(Profile.self, from: data)

        XCTAssertEqual(profile.halfBasalExerciseTarget, Decimal(string: "153.1531531531531"))
        XCTAssertEqual(profile.smbInterval, 3)
        XCTAssertEqual(try Double(encodedLiteral(Self.halfBasalKey, of: profile)), 153.1531531531531)
    }

    func testFractionalSMBIntervalDecodes() throws {
        let data = try profileJSON(halfBasalExerciseTarget: "160", smbInterval: "3.5")
        let profile = try JSONCoding.decoder.decode(Profile.self, from: data)

        XCTAssertEqual(profile.smbInterval, Decimal(string: "3.5"))
        XCTAssertEqual(profile.halfBasalExerciseTarget, 160)
        XCTAssertEqual(try Double(encodedLiteral(Self.smbIntervalKey, of: profile)), 3.5)
    }

    func testWholeNumbersDecodeAndEncodeUnchanged() throws {
        let data = try profileJSON(halfBasalExerciseTarget: "160", smbInterval: "3")
        let profile = try JSONCoding.decoder.decode(Profile.self, from: data)

        XCTAssertEqual(profile.halfBasalExerciseTarget, 160)
        XCTAssertEqual(profile.smbInterval, 3)
        // encoded as before the fields became Decimal: `160` and `3`, not `160.0`
        XCTAssertEqual(try encodedLiteral(Self.halfBasalKey, of: profile), "160")
        XCTAssertEqual(try encodedLiteral(Self.smbIntervalKey, of: profile), "3")
    }
}

final class TempBasalDisplayConcentrationTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func tempBasal(_ rate: String) -> TempBasalDisplay {
        TempBasalDisplay(rate: Decimal(string: rate)!, startDate: start, endDate: start.addingTimeInterval(.minutes(30)))
    }

    func testStandardConcentrationLeavesTheRate() {
        XCTAssertEqual(tempBasal("1.35").adjustedForConcentration(1).rate, Decimal(string: "1.35"))
        XCTAssertEqual(tempBasal("0").adjustedForConcentration(1).rate, 0)
    }

    func testU200DoublesTheRate() {
        XCTAssertEqual(tempBasal("1.5").adjustedForConcentration(2).rate, 3)
        XCTAssertEqual(tempBasal("0").adjustedForConcentration(2).rate, 0)
    }

    func testFractionalRateAtU200() {
        XCTAssertEqual(tempBasal("0.35").adjustedForConcentration(2).rate, Decimal(string: "0.7"))
        XCTAssertEqual(tempBasal("0.025").adjustedForConcentration(2).rate, Decimal(string: "0.05"))
    }

    func testDilutedInsulinHalvesTheRate() {
        XCTAssertEqual(tempBasal("1.3").adjustedForConcentration(0.5).rate, Decimal(string: "0.65"))
    }

    func testDatesAreUntouched() {
        let original = tempBasal("0.35")
        let adjusted = original.adjustedForConcentration(2)
        XCTAssertEqual(adjusted.startDate, original.startDate)
        XCTAssertEqual(adjusted.endDate, original.endDate)
        XCTAssertEqual(original.adjustedForConcentration(1), original)
    }
}
