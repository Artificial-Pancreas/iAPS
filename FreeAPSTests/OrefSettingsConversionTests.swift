@testable import FreeAPS
import XCTest

/// `OrefSettings.init(_:)`: every field the JavaScript reads through `profile.iaps` keeps the key and value it
/// has in `FreeAPSSettings`.
final class OrefSettingsConversionTests: XCTestCase {
    /// Every `OrefSettings` field non-default and the numbers all distinct, so a field converted from another is caught.
    private func nonDefaultSettings() -> FreeAPSSettings {
        var settings = FreeAPSSettings()
        settings.closedLoop = true
        settings.noCarbs = true
        settings.autoisf = true
        settings.autocr = true
        settings.enableBGacceleration = false
        settings.use_B30 = true
        // exact in binary too, so a Double on the way cannot change them
        settings.smbDeliveryRatioBGrange = 11.5
        settings.smbDeliveryRatioMin = 0.375
        settings.smbDeliveryRatioMax = 0.875
        settings.autoISFhourlyChange = 1.25
        settings.higherISFrangeWeight = 0.3125
        settings.lowerISFrangeWeight = 0.4375
        settings.postMealISFweight = 0.0625
        settings.bgAccelISFweight = 0.15625
        settings.bgBrakeISFweight = 0.1875
        settings.iobThresholdPercent = 85
        settings.autoisf_max = 1.75
        settings.autoisf_min = 0.625
        settings.iTime_Start_Bolus = 2.5
        settings.b30targetLevel = 95
        settings.b30upperLimit = 145
        settings.b30upperdelta = 7
        settings.b30factor = 4.5
        settings.b30_duration = 35
        settings.nightTime = NightTimeConfiguration(startHour: 21, startMinute: 15, endHour: 6, endMinute: 45, enabled: true)
        return settings
    }

    /// Each is also checked set alone (`testEachBoolAlone`).
    private let boolFields: [WritableKeyPath<FreeAPSSettings, Bool>] = [
        \.closedLoop, \.noCarbs, \.autoisf, \.autocr, \.enableBGacceleration, \.use_B30
    ]

    private func jsonObject(_ value: some Encodable) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONCoding.encoder.encode(value)) as? [String: Any])
    }

    private func isNumber(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) != CFBooleanGetTypeID()
    }

    /// The JSON text of one value, so `true`, `1` and `"1"` differ (`NSNumber`'s `==` has `true == 1`).
    private func text(_ value: Any?, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        let value = try XCTUnwrap(value, file: file, line: line)
        let data = try JSONSerialization.data(withJSONObject: [value], options: [.sortedKeys, .fragmentsAllowed])
        return String(decoding: data, as: UTF8.self)
    }

    /// Every converted key is an app settings key with the same JSON value, and the app settings JSON decodes as
    /// the converted settings.
    private func assertConversion(
        _ settings: FreeAPSSettings,
        _ label: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let converted = OrefSettings(settings)
        let settingsObject = try jsonObject(settings)
        let convertedObject = try jsonObject(converted)

        XCTAssertFalse(convertedObject.isEmpty, label, file: file, line: line)
        for key in convertedObject.keys.sorted() {
            XCTAssertNotNil(settingsObject[key], "\(label): \(key) is not a FreeAPSSettings key", file: file, line: line)
            guard settingsObject[key] != nil else { continue }
            XCTAssertEqual(
                try text(convertedObject[key]),
                try text(settingsObject[key]),
                "\(label): \(key)",
                file: file,
                line: line
            )
        }

        let decoded = try JSONCoding.decoder.decode(OrefSettings.self, from: JSONCoding.encoder.encode(settings))
        XCTAssertEqual(decoded, converted, "\(label): the full settings JSON decoded as OrefSettings", file: file, line: line)
    }

    func testEveryFieldKeepsItsKeyAndValue() throws {
        let settings = nonDefaultSettings()
        let defaults = try jsonObject(FreeAPSSettings())
        let object = try jsonObject(settings)
        let keys = try jsonObject(OrefSettings(settings)).keys.sorted()

        // the fixture itself: every value non-default, the numbers (night time's included) distinct
        var numbers: [String] = []
        for key in keys {
            XCTAssertNotEqual(try text(object[key]), try text(defaults[key]), "\(key): give it a non-default value")
            if let nested = object[key] as? [String: Any] {
                for (nestedKey, value) in nested where isNumber(value) {
                    numbers.append("\(nestedKey): \(try text(value))")
                }
            } else if isNumber(object[key]) {
                numbers.append(try text(object[key]))
            }
        }
        XCTAssertEqual(numbers.count, 18 + 4)
        let values = numbers.map { $0.components(separatedBy: ": ").last ?? $0 }
        XCTAssertEqual(Set(values).count, values.count, "the numbers are not distinct: \(values.sorted())")

        try assertConversion(settings, "all fields")
    }

    func testEachBoolAlone() throws {
        for field in boolFields {
            var settings = FreeAPSSettings()
            settings[keyPath: field].toggle()
            try assertConversion(settings, "\(field)")
        }
    }

    func testDefaults() throws {
        try assertConversion(FreeAPSSettings(), "defaults")
        XCTAssertEqual(OrefSettings(FreeAPSSettings()), OrefSettings())
    }
}
