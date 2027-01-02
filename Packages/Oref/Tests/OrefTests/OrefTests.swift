import Foundation
@testable import OrefModels
import Testing

// MARK: - The app's JSON coding (`JSONCoding`)

private extension Date.ISO8601FormatStyle {
    static let withFractionalSeconds = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
}

enum AppJSON {
    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.formatted(Date.ISO8601FormatStyle.withFractionalSeconds))
        }
        return encoder
    }

    /// Compact with sorted keys, to pin the exact text of an encoded value.
    static var sortedEncoder: JSONEncoder {
        let encoder = AppJSON.encoder
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            if let date = (try? Date(string, strategy: Date.ISO8601FormatStyle.withFractionalSeconds))
                ?? (try? Date(string, strategy: .iso8601))
            {
                return date
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid date: \(string)")
        }
        return decoder
    }

    static func text(_ value: some Encodable) throws -> String {
        try String(decoding: sortedEncoder.encode(value), as: UTF8.self)
    }

    static func object(_ value: some Encodable) throws -> NSDictionary {
        try object(encoder.encode(value))
    }

    static func object(_ data: Data) throws -> NSDictionary {
        try #require(JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    static func object(_ json: String) throws -> NSDictionary {
        try object(Data(json.utf8))
    }

    static func keys(_ value: some Encodable) throws -> Set<String> {
        try Set(#require(object(value).allKeys as? [String]))
    }

    /// decode → encode gives the fixture's JSON object: same keys, same values of the same kinds
    static func expectRoundTrip<T: Codable>(_: T.Type, _ json: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let decoded = try decoder.decode(T.self, from: Data(json.utf8))
        let encoded = try object(decoded)
        let expected = try object(json)
        StrictJSON.expectEqual(encoded, expected, sourceLocation: sourceLocation)
    }
}

// MARK: - Strict comparison of JSON trees

/// Compares `JSONSerialization` trees kind by kind (`NSNumber`'s `==` has `true == 1`): a bool is not a number,
/// a null is not a missing key. Numbers compare by value (`1` equals `1.0`).
enum StrictJSON {
    enum Kind: String {
        case null
        case bool
        case number
        case string
        case array
        case object
        case other
    }

    static func kind(_ value: Any) -> Kind {
        if value is NSNull { return .null }
        if value is String { return .string }
        if let number = value as? NSNumber {
            return CFGetTypeID(number) == CFBooleanGetTypeID() ? .bool : .number
        }
        if value is NSArray { return .array }
        if value is NSDictionary { return .object }
        return .other
    }

    /// nil when equal, otherwise where and how they differ
    static func difference(_ actual: Any?, _ expected: Any?, path: String = "$") -> String? {
        guard let actual, let expected else {
            return actual == nil && expected == nil ? nil : "\(path): \(actual == nil ? "missing" : "unexpected")"
        }
        let actualKind = kind(actual)
        let expectedKind = kind(expected)
        guard actualKind == expectedKind else {
            return "\(path): \(actualKind.rawValue) \(actual), expected \(expectedKind.rawValue) \(expected)"
        }
        switch actualKind {
        case .null:
            return nil
        case .bool:
            return (actual as! NSNumber).boolValue == (expected as! NSNumber).boolValue ? nil :
                "\(path): \(actual), expected \(expected)"
        case .number:
            return (actual as! NSNumber).isEqual(to: expected as! NSNumber) ? nil : "\(path): \(actual), expected \(expected)"
        case .string:
            return actual as! String == expected as! String ? nil : "\(path): \"\(actual)\", expected \"\(expected)\""
        case .array:
            let actual = actual as! NSArray, expected = expected as! NSArray
            guard actual.count == expected.count else {
                return "\(path): \(actual.count) elements, expected \(expected.count)"
            }
            for index in 0 ..< actual.count {
                if let difference = difference(actual[index], expected[index], path: "\(path)[\(index)]") {
                    return difference
                }
            }
            return nil
        case .object:
            let actual = actual as! NSDictionary, expected = expected as! NSDictionary
            let actualKeys = Set(actual.allKeys.map { "\($0)" })
            let expectedKeys = Set(expected.allKeys.map { "\($0)" })
            guard actualKeys == expectedKeys else {
                return "\(path): extra keys \(actualKeys.subtracting(expectedKeys).sorted()), missing keys \(expectedKeys.subtracting(actualKeys).sorted())"
            }
            for key in actualKeys.sorted() {
                if let difference = difference(actual[key], expected[key], path: "\(path).\(key)") {
                    return difference
                }
            }
            return nil
        case .other:
            return "\(path): not a JSON value: \(actual)"
        }
    }

    static func expectEqual(
        _ actual: Any?,
        _ expected: Any?,
        _ comment: String = "",
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let difference = difference(actual, expected)
        #expect(difference == nil, "\(comment) \(difference ?? "")", sourceLocation: sourceLocation)
    }
}

// MARK: - Fixtures

private let preferencesJSON = """
{
  "max_iob": 9, "max_daily_safety_multiplier": 3, "current_basal_safety_multiplier": 4,
  "autosens_max": 1.25, "autosens_min": 0.75, "smb_delivery_ratio": 0.5,
  "rewind_resets_autosens": true, "high_temptarget_raises_sensitivity": false,
  "low_temptarget_lowers_sensitivity": false, "sensitivity_raises_target": false,
  "resistance_lowers_target": false, "adv_target_adjustments": false, "exercise_mode": false,
  "half_basal_exercise_target": 160, "maxCOB": 120, "wide_bg_target_range": false,
  "skip_neutral_temps": false, "unsuspend_if_no_temp": false, "min_5m_carbimpact": 8,
  "max_meal_absorption_time": 7.5, "cob_apply_current_deviation": false,
  "autotune_isf_adjustmentFraction": 1, "remainingCarbsFraction": 1, "remainingCarbsCap": 90,
  "enableUAM": true, "A52_risk_enable": false, "enableSMB_with_COB": true,
  "enableSMB_with_temptarget": false, "enableSMB_always": true, "enableSMB_after_carbs": false,
  "allowSMB_with_high_temptarget": false, "maxSMBBasalMinutes": 60, "maxUAMSMBBasalMinutes": 75,
  "SMBInterval": 3, "bolus_increment": 0.05, "curve": "ultra-rapid", "useCustomPeakTime": false,
  "insulinPeakTime": 55, "carbsReqThreshold": 1, "noisyCGMTargetMultiplier": 1.25,
  "suspend_zeros_iob": true, "maxDelta_bg_threshold": 0.25, "adjustmentFactor": 0.75,
  "sigmoid": false, "enableDynamicCR": false, "useNewFormula": false, "useWeightedAverage": false,
  "weightPercentage": 0.65, "enableSMB_high_bg": false, "enableSMB_high_bg_target": 110,
  "threshold_setting": 65, "updateInterval": 20
}
"""

private let autoISFJSON = """
{
  "autoisf": true, "autocr": false, "smbDeliveryRatioBGrange": 8, "smbDeliveryRatioMin": 0.5,
  "smbDeliveryRatioMax": 0.75, "autoISFhourlyChange": 1, "higherISFrangeWeight": 0.25,
  "lowerISFrangeWeight": 0.5, "postMealISFweight": 0.0625, "enableBGacceleration": true,
  "bgAccelISFweight": 0.125, "bgBrakeISFweight": 0.25, "iobThresholdPercent": 100,
  "autoisf_max": 1.5, "autoisf_min": 0.75, "use_B30": false, "iTime_Start_Bolus": 1.5,
  "iTime_target": 90, "b30targetLevel": 100, "b30upperLimit": 130, "b30upperdelta": 8,
  "b30factor": 5, "b30_duration": 30, "ketoProtect": false, "variableKetoProtect": false,
  "ketoProtectBasalPercent": 20, "ketoProtectAbsolut": false, "ketoProtectBasalAbsolut": 0,
  "id": "6B1F5E0C-58A1-4B0E-9C39-2C4B7E1D9A10",
  "nightTime": { "startHour": 23, "startMinute": 30, "endHour": 7, "endMinute": 0, "enabled": true }
}
"""

private let dynamicVariablesJSON = """
{
  "average_total_data": 41.5, "weightedAverage": 40.25, "weigthPercentage": 0.65,
  "past2hoursAverage": 1.75, "date": "2026-03-14T09:26:53.500Z", "isEnabled": false,
  "presetActive": false, "overridePercentage": 100, "useOverride": false, "duration": 0,
  "unlimited": false, "hbt": 160, "overrideTarget": 0, "smbIsOff": false,
  "advancedSettings": false, "isfAndCr": true, "isf": true, "cr": true, "basal": true,
  "smbIsAlwaysOff": false, "start": 0, "end": 0, "smbMinutes": 30, "uamMinutes": 30,
  "maxIOB": 9, "overrideMaxIOB": false, "preset": "", "aisfOverridden": false,
  "autoISFoverrides": \(autoISFJSON)
}
"""

private let orefSettingsJSON = """
{
  "closedLoop": true, "noCarbs": true, "autoisf": true, "autocr": true,
  "smbDeliveryRatioBGrange": 8, "smbDeliveryRatioMin": 0.25, "smbDeliveryRatioMax": 0.75,
  "autoISFhourlyChange": 2, "higherISFrangeWeight": 0.25, "lowerISFrangeWeight": 0.5,
  "postMealISFweight": 0.0625, "enableBGacceleration": false, "bgAccelISFweight": 0.125,
  "bgBrakeISFweight": 0.25, "iobThresholdPercent": 80, "autoisf_max": 1.5, "autoisf_min": 0.75,
  "use_B30": true, "iTime_Start_Bolus": 2.5, "b30targetLevel": 90, "b30upperLimit": 140,
  "b30upperdelta": 6, "b30factor": 4, "b30_duration": 45,
  "nightTime": { "startHour": 22, "startMinute": 15, "endHour": 6, "endMinute": 45, "enabled": true }
}
"""

private let orefSettingsKeys: Set<String> = [
    "closedLoop", "noCarbs", "autoisf", "autocr", "smbDeliveryRatioBGrange", "smbDeliveryRatioMin",
    "smbDeliveryRatioMax", "autoISFhourlyChange", "higherISFrangeWeight", "lowerISFrangeWeight",
    "postMealISFweight", "enableBGacceleration", "bgAccelISFweight", "bgBrakeISFweight",
    "iobThresholdPercent", "autoisf_max", "autoisf_min", "use_B30", "iTime_Start_Bolus",
    "b30targetLevel", "b30upperLimit", "b30upperdelta", "b30factor", "b30_duration", "nightTime"
]

@Suite struct InputModelsCoding {
    @Test func glucoseUnits() throws {
        #expect(try AppJSON.text([GlucoseUnits.mgdL, .mmolL]) == #"["mg/dL","mmol/L"]"#)
        #expect(try AppJSON.decoder.decode([GlucoseUnits].self, from: Data(#"["mmol/L","mg/dL"]"#.utf8)) == [.mmolL, .mgdL])
        #expect(GlucoseUnits.exchangeRate == 0.0555)
    }

    @Test func insulinCurveAndCarbUnit() throws {
        #expect(try AppJSON.text(InsulinCurve.allCases) == #"["rapid-acting","ultra-rapid","bilinear"]"#)
        #expect(try AppJSON.text([CarbUnit.grams, .exchanges]) == #"["grams","exchanges"]"#)
    }

    @Test func pumpSettings() throws {
        let value = PumpSettings(insulinActionCurve: 6, maxBolus: 10, maxBasal: 4.5)
        #expect(try AppJSON.text(value) == #"{"insulin_action_curve":6,"maxBasal":4.5,"maxBolus":10}"#)
        try AppJSON.expectRoundTrip(PumpSettings.self, #"{"insulin_action_curve":7,"maxBolus":12.5,"maxBasal":3}"#)
    }

    @Test func bgTargets() throws {
        let value = BGTargets(
            units: .mmolL,
            userPreferredUnits: .mgdL,
            targets: [BGTargetEntry(low: 5.5, high: 6, start: "00:00:00", offset: 0)]
        )
        #expect(
            try AppJSON.text(value) ==
                #"{"targets":[{"high":6,"low":5.5,"offset":0,"start":"00:00:00"}],"units":"mmol/L","user_preferred_units":"mg/dL"}"#
        )
        try AppJSON.expectRoundTrip(
            BGTargets.self,
            #"{"units":"mg/dL","user_preferred_units":"mmol/L","targets":[{"low":100,"high":110,"start":"06:30:00","offset":390}]}"#
        )
    }

    @Test func basalProfile() throws {
        let value = [BasalProfileEntry(start: "00:00:00", minutes: 0, rate: 0.75)]
        #expect(try AppJSON.text(value) == #"[{"minutes":0,"rate":0.75,"start":"00:00:00"}]"#)

        let json = #"[{"start":"00:00:00","minutes":0,"rate":0.875},{"start":"13:30:00","minutes":810,"rate":1.25}]"#
        let decoded = try AppJSON.decoder.decode([BasalProfileEntry].self, from: Data(json.utf8))
        #expect(decoded == [
            BasalProfileEntry(start: "00:00:00", minutes: 0, rate: 0.875),
            BasalProfileEntry(start: "13:30:00", minutes: 810, rate: 1.25)
        ])
        #expect(
            try AppJSON
                .text(decoded) ==
                #"[{"minutes":0,"rate":0.875,"start":"00:00:00"},{"minutes":810,"rate":1.25,"start":"13:30:00"}]"#
        )
    }

    @Test func basalRateIsDecodedThroughDouble() throws {
        let decoded = try AppJSON.decoder.decode(
            BasalProfileEntry.self,
            from: Data(#"{"start":"00:00:00","minutes":0,"rate":0.35}"#.utf8)
        )
        #expect(decoded.rate == Decimal(floatLiteral: 0.35))
    }

    @Test func insulinSensitivities() throws {
        let value = InsulinSensitivities(
            units: .mmolL,
            userPreferredUnits: .mmolL,
            sensitivities: [InsulinSensitivityEntry(sensitivity: 2.5, offset: 0, start: "00:00:00")]
        )
        #expect(
            try AppJSON.text(value) ==
                #"{"sensitivities":[{"offset":0,"sensitivity":2.5,"start":"00:00:00"}],"units":"mmol/L","user_preferred_units":"mmol/L"}"#
        )
        try AppJSON.expectRoundTrip(
            InsulinSensitivities.self,
            #"{"units":"mg/dL","user_preferred_units":"mmol/L","sensitivities":[{"sensitivity":54,"offset":0,"start":"00:00:00"},{"sensitivity":45,"offset":480,"start":"08:00:00"}]}"#
        )
    }

    @Test func carbRatios() throws {
        let value = CarbRatios(units: .grams, schedule: [CarbRatioEntry(start: "00:00:00", offset: 0, ratio: 10.5)])
        #expect(try AppJSON.text(value) == #"{"schedule":[{"offset":0,"ratio":10.5,"start":"00:00:00"}],"units":"grams"}"#)
        try AppJSON.expectRoundTrip(
            CarbRatios.self,
            #"{"units":"exchanges","schedule":[{"start":"00:00:00","offset":0,"ratio":9},{"start":"17:00:00","offset":1020,"ratio":8}]}"#
        )
    }

    @Test func schedulesRequireEveryKey() {
        #expect(throws: DecodingError.self) {
            try AppJSON.decoder.decode(CarbRatioEntry.self, from: Data(#"{"start":"00:00:00","ratio":9}"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            try AppJSON.decoder.decode(InsulinSensitivityEntry.self, from: Data(#"{"start":"00:00:00","sensitivity":9}"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            try AppJSON.decoder.decode(BasalProfileEntry.self, from: Data(#"{"start":"00:00:00","rate":1}"#.utf8))
        }
    }

    @Test func tempTarget() throws {
        let value = TempTarget(
            id: "A1",
            name: "Activity",
            createdAt: Date(timeIntervalSince1970: 1_800_000_000.25),
            targetTop: 140,
            targetBottom: 140,
            duration: 60,
            enteredBy: "iAPS",
            reason: "Activity"
        )
        #expect(
            try AppJSON.text(value) ==
                #"{"_id":"A1","created_at":"2027-01-15T08:00:00.250Z","duration":60,"enteredBy":"iAPS","name":"Activity","reason":"Activity","targetBottom":140,"targetTop":140}"#
        )
        try AppJSON.expectRoundTrip(
            TempTarget.self,
            #"{"_id":"B2","name":"Eating soon","created_at":"2026-03-14T09:26:53.500Z","targetTop":80,"targetBottom":80,"duration":45.5,"enteredBy":"iAPS","reason":"Eating soon"}"#
        )
    }

    /// nil optionals are left out, and a date without fractional seconds decodes (Nightscout's)
    @Test func tempTargetOptionals() throws {
        let json = #"{"_id":"C3","created_at":"2026-03-14T09:26:53Z","duration":0}"#
        let decoded = try AppJSON.decoder.decode(TempTarget.self, from: Data(json.utf8))
        #expect(decoded.name == nil)
        #expect(decoded.targetTop == nil)
        #expect(decoded.createdAt == Date(timeIntervalSince1970: 1_773_480_413))
        #expect(try AppJSON.text(decoded) == #"{"_id":"C3","created_at":"2026-03-14T09:26:53.000Z","duration":0}"#)
    }

    /// `==` and the hash use `createdAt` only
    @Test func tempTargetEquality() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let a = TempTarget(name: "a", createdAt: date, targetTop: 1, targetBottom: 1, duration: 1, enteredBy: nil, reason: nil)
        let b = TempTarget(name: "b", createdAt: date, targetTop: 2, targetBottom: 2, duration: 2, enteredBy: nil, reason: nil)
        #expect(a == b)
        #expect(a.hashValue == b.hashValue)
        #expect(a.id != b.id)
    }
}

@Suite struct PreferencesCoding {
    @Test func roundTrip() throws {
        try AppJSON.expectRoundTrip(Preferences.self, preferencesJSON)
    }

    /// `timestamp` has no coding key: never encoded, never decoded
    @Test func timestampIsNotCoded() throws {
        var preferences = Preferences()
        preferences.timestamp = Date(timeIntervalSince1970: 1_800_000_000)
        let keys = try AppJSON.keys(preferences)
        #expect(keys == Set(try #require(AppJSON.object(preferencesJSON).allKeys as? [String])))
        #expect(keys.count == 52)
        #expect(!keys.contains("timestamp"))
        #expect(try AppJSON.decoder.decode(Preferences.self, from: AppJSON.encoder.encode(preferences)).timestamp == nil)
    }

    @Test func defaults() throws {
        let object = try AppJSON.object(Preferences())
        StrictJSON.expectEqual(object["max_iob"], 0)
        StrictJSON.expectEqual(object["curve"], "rapid-acting")
        StrictJSON.expectEqual(object["half_basal_exercise_target"], 160)
        StrictJSON.expectEqual(object["rewind_resets_autosens"], true)
        StrictJSON.expectEqual(object["updateInterval"], 20)
        StrictJSON.expectEqual(object["max_meal_absorption_time"], 6)
        StrictJSON.expectEqual(object["cob_apply_current_deviation"], true)
    }

    @Test func everyKeyIsRequired() throws {
        let object = try AppJSON.object(preferencesJSON).mutableCopy() as! NSMutableDictionary
        object.removeObject(forKey: "updateInterval")
        let data = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: DecodingError.self) { try AppJSON.decoder.decode(Preferences.self, from: data) }
    }

    /// The keys of settings added since, with their defaults.
    private static var addedKeys: [String: NSObject] {
        ["max_meal_absorption_time": NSNumber(value: 6), "cob_apply_current_deviation": NSNumber(value: true)]
    }

    /// Preferences saved without the added keys keep every other value and have the defaults for those.
    @Test func preferencesWithoutTheAddedKeysHaveTheirDefaults() throws {
        let saved = try AppJSON.object(preferencesJSON).mutableCopy() as! NSMutableDictionary
        let expected = saved.mutableCopy() as! NSMutableDictionary
        for (key, value) in Self.addedKeys {
            saved.removeObject(forKey: key)
            expected[key] = value
        }
        let decoded = try AppJSON.decoder.decode(Preferences.self, from: JSONSerialization.data(withJSONObject: saved))
        #expect(try AppJSON.object(decoded) == expected)
    }

    /// Each key alone changed from the default changes that key alone.
    @Test func everyKeyIsDecodedIntoItsOwnSetting() throws {
        let defaults = try AppJSON.object(Preferences())
        for case let key as String in defaults.allKeys {
            let changed = defaults.mutableCopy() as! NSMutableDictionary
            if key == "curve" {
                changed[key] = "bilinear"
            } else {
                let value = try #require(defaults[key] as? NSNumber)
                let isBool = CFGetTypeID(value) == CFBooleanGetTypeID()
                changed[key] = isBool ? NSNumber(value: !value.boolValue) : NSNumber(value: value.intValue + 7)
            }
            let data = try JSONSerialization.data(withJSONObject: changed)
            let decoded = try AppJSON.object(AppJSON.decoder.decode(Preferences.self, from: data))
            #expect(decoded == changed, "\(key)")
        }
    }
}

@Suite struct DynamicVariablesCoding {
    @Test func autoISFSettingsRoundTrip() throws {
        try AppJSON.expectRoundTrip(AutoISFsettings.self, autoISFJSON)
    }

    @Test func autoISFSettingsDefaults() throws {
        let object = try AppJSON.object(AutoISFsettings(id: "X"))
        #expect(object.count == 30)
        StrictJSON.expectEqual(object["id"], "X")
        StrictJSON.expectEqual(object["enableBGacceleration"], true)
        StrictJSON.expectEqual(object["iTime_target"], 90)
        StrictJSON.expectEqual(
            object["nightTime"],
            ["startHour": 23, "startMinute": 30, "endHour": 7, "endMinute": 0, "enabled": false]
        )
    }

    @Test func nightTime() throws {
        #expect(
            try AppJSON.text(NightTimeConfiguration.default) ==
                #"{"enabled":false,"endHour":7,"endMinute":0,"startHour":23,"startMinute":30}"#
        )
    }

    @Test func roundTrip() throws {
        try AppJSON.expectRoundTrip(DynamicVariables.self, dynamicVariablesJSON)
        let decoded = try AppJSON.decoder.decode(DynamicVariables.self, from: Data(dynamicVariablesJSON.utf8))
        #expect(try AppJSON.keys(decoded).count == 29)
        #expect(decoded.date == Date(timeIntervalSince1970: 1_773_480_413.5))
        #expect(decoded.autoISFoverrides.nightTime.enabled)
    }
}

@Suite struct OrefSettingsCoding {
    @Test func roundTrip() throws {
        try AppJSON.expectRoundTrip(OrefSettings.self, orefSettingsJSON)
        #expect(try AppJSON.decoder.decode(OrefSettings.self, from: Data(orefSettingsJSON.utf8)) != OrefSettings())
    }

    @Test func encodesExactlyTheNarrowFields() throws {
        #expect(try AppJSON.keys(OrefSettings()) == orefSettingsKeys)
    }

    /// the defaults are the app settings' defaults for the same fields
    @Test func defaults() throws {
        #expect(
            try AppJSON.text(OrefSettings()) ==
                #"{"autoISFhourlyChange":1,"autocr":false,"autoisf":false,"autoisf_max":1.2,"autoisf_min":0.8,"b30_duration":30,"b30factor":5,"b30targetLevel":100,"b30upperLimit":130,"b30upperdelta":8,"bgAccelISFweight":0,"bgBrakeISFweight":0.1,"closedLoop":false,"enableBGacceleration":true,"higherISFrangeWeight":0,"iTime_Start_Bolus":1.5,"iobThresholdPercent":100,"lowerISFrangeWeight":0,"nightTime":{"enabled":false,"endHour":7,"endMinute":0,"startHour":23,"startMinute":30},"noCarbs":false,"postMealISFweight":0,"smbDeliveryRatioBGrange":0,"smbDeliveryRatioMax":0.5,"smbDeliveryRatioMin":0.5,"use_B30":false}"#
        )
    }

    @Test func missingAndMistypedKeysKeepDefaults() throws {
        #expect(try AppJSON.decoder.decode(OrefSettings.self, from: Data("{}".utf8)) == OrefSettings())

        let json = #"{"autoisf":"yes","autoisf_max":2,"nightTime":{"enabled":true},"closedLoop":true}"#
        let decoded = try AppJSON.decoder.decode(OrefSettings.self, from: Data(json.utf8))
        #expect(decoded == OrefSettings(closedLoop: true, autoisf_max: 2))
    }

    /// e.g. what autoISF leaves in `profile.iaps` when an override replaces the settings
    @Test func unknownKeysAreIgnored() throws {
        let decoded = try AppJSON.decoder.decode(OrefSettings.self, from: Data(autoISFJSON.utf8))
        #expect(decoded.autoisf)
        #expect(decoded.smbDeliveryRatioMax == 0.75)
        #expect(
            decoded
                .nightTime == NightTimeConfiguration(startHour: 23, startMinute: 30, endHour: 7, endMinute: 0, enabled: true)
        )
        #expect(try AppJSON.keys(decoded) == orefSettingsKeys)
    }
}

@Suite struct ProfileCoding {
    private static func fixture() throws -> Data {
        let url = try #require(Bundle.module.url(forResource: "profile", withExtension: "json", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    /// Keys of the JS profile that `Profile` does not model (dropped on decode).
    private static let unmodelledKeys: Set<String> = [
        "A52_risk_enable", "bolussnooze_dia_divisor", "calc_glucose_noise", "edison_battery_shutdown_voltage",
        "enableEnliteBgproxy", "offline_hotspot", "pi_battery_shutdown_percent", "target_bg", "unsuspend_if_no_temp"
    ]

    /// A JS profile with the app's whole settings under `iaps` encodes back to the same keys and values, `iaps`
    /// narrowed to `OrefSettings`.
    @Test func fullProfileRoundTrip() throws {
        let data = try Self.fixture()
        let source = try AppJSON.object(data)
        let profile = try AppJSON.decoder.decode(Profile.self, from: data)
        let encoded = try AppJSON.object(profile)

        let sourceKeys = try Set(#require(source.allKeys as? [String]))
        let encodedKeys = try Set(#require(encoded.allKeys as? [String]))
        #expect(encodedKeys == sourceKeys.subtracting(Self.unmodelledKeys))

        for key in encodedKeys.sorted() where !["iaps", "dynamicVariables", "bg_targets", "isfProfile"].contains(key) {
            StrictJSON.expectEqual(encoded[key], source[key], "\(key)")
        }

        // schedules: the entries keep the modelled keys only
        let targets = try #require((encoded["bg_targets"] as? NSDictionary)?["targets"] as? [NSDictionary])
        StrictJSON.expectEqual(targets, [["start": "00:00:00", "offset": 0, "low": 100, "high": 100]])
        let sensitivities = try #require((encoded["isfProfile"] as? NSDictionary)?["sensitivities"] as? [NSDictionary])
        StrictJSON.expectEqual(sensitivities, [
            ["start": "00:00:00", "offset": 0, "sensitivity": 54],
            ["start": "08:00:00", "offset": 480, "sensitivity": 45]
        ])

        // dynamicVariables: every modelled key, same values
        let sourceVariables = try #require(source["dynamicVariables"] as? NSDictionary)
        let encodedVariables = try #require(encoded["dynamicVariables"] as? NSDictionary)
        #expect(encodedVariables.count == 29)
        for case let key as String in encodedVariables.allKeys {
            StrictJSON.expectEqual(encodedVariables[key], sourceVariables[key], "dynamicVariables.\(key)")
        }

        // iaps: exactly the narrow fields, with the values the full settings had
        let sourceSettings = try #require(source["iaps"] as? NSDictionary)
        let encodedSettings = try #require(encoded["iaps"] as? NSDictionary)
        #expect(Set(try #require(encodedSettings.allKeys as? [String])) == orefSettingsKeys)
        // the fixture's `iaps` also carries keys `OrefSettings` does not know and `anubis`, a setting the app has
        // removed: dropped on decode, not an error
        #expect(sourceSettings.count > orefSettingsKeys.count)
        StrictJSON.expectEqual(sourceSettings["anubis"], false)
        for key in orefSettingsKeys {
            StrictJSON.expectEqual(encodedSettings[key], sourceSettings[key], "iaps.\(key)")
        }
    }

    @Test func decodedValues() throws {
        let profile = try AppJSON.decoder.decode(Profile.self, from: Self.fixture())
        #expect(profile.maxIOB == 9)
        #expect(profile.halfBasalExerciseTarget == 160)
        #expect(profile.smbInterval == 3)
        #expect(profile.curve == .ultraRapid)
        #expect(profile.model == "722")
        #expect(profile.outUnits == .mmolL)
        #expect(profile.basalProfile.count == 24)
        #expect(profile.basalProfile[6] == BasalProfileEntry(start: "06:00:00", minutes: 360, rate: 1.25))
        #expect(profile.carbRatios.schedule.map(\.ratio) == [9, 10.5, 8])
        #expect(profile.temptargetSet == false)
        #expect(profile.iaps.closedLoop)
        #expect(profile.iaps.autoisf)
        #expect(profile.iaps.nightTime.enabled)
        #expect(profile.dynamicVariables.autoISFoverrides.autoisf == false)
        #expect(profile.type == "iAPS")
        #expect(profile.oldISF == nil)
        #expect(profile.createdAt == nil)
    }

    /// The keys a profile encodes, as the JavaScript reads them.
    private static let encodedProfileKeys: Set<String> = [
        "SMBInterval", "adjustmentFactor", "allowSMB_with_high_temptarget", "autosens_max", "autosens_min",
        "autotune_isf_adjustmentFraction", "basalprofile", "bg_targets", "bolus_increment", "carb_ratio", "carb_ratios",
        "carbsReqThreshold", "current_basal", "current_basal_safety_multiplier", "curve", "dia", "dynamicVariables",
        "enableDynamicCR", "enableSMB_after_carbs", "enableSMB_always", "enableSMB_high_bg", "enableSMB_high_bg_target",
        "enableSMB_with_COB", "enableSMB_with_temptarget", "enableUAM", "exercise_mode", "half_basal_exercise_target",
        "high_temptarget_raises_sensitivity", "iaps", "insulinPeakTime", "isfProfile", "low_temptarget_lowers_sensitivity",
        "maxCOB", "maxDelta_bg_threshold", "maxSMBBasalMinutes", "maxUAMSMBBasalMinutes", "max_basal", "max_bg",
        "max_daily_basal", "max_daily_safety_multiplier", "max_iob", "min_5m_carbimpact", "min_bg", "model",
        "noisyCGMTargetMultiplier", "out_units", "remainingCarbsCap", "remainingCarbsFraction", "resistance_lowers_target",
        "rewind_resets_autosens", "sens", "sensitivity_raises_target", "sigmoid", "skip_neutral_temps", "smb_delivery_ratio",
        "suspend_zeros_iob", "temptargetSet", "threshold_setting", "type", "useCustomPeakTime", "useNewFormula",
        "weightPercentage"
    ]

    /// The fixture encodes to exactly `Fixtures/profile-encoded.json` (compact, sorted keys), and a second
    /// decode → encode changes nothing.
    @Test func encodingIsStable() throws {
        let first = try AppJSON.decoder.decode(Profile.self, from: Self.fixture())
        let firstData = try AppJSON.sortedEncoder.encode(first)

        let encoded = try AppJSON.object(firstData)
        let encodedKeys = try Set(#require(encoded.allKeys as? [String]))
        #expect(encodedKeys.subtracting(Self.encodedProfileKeys).isEmpty, "keys not pinned")
        #expect(Self.encodedProfileKeys.subtracting(encodedKeys).isEmpty, "pinned keys not encoded")
        #expect(Set(try #require((encoded["iaps"] as? NSDictionary)?.allKeys as? [String])) == orefSettingsKeys)

        let url = try #require(Bundle.module.url(forResource: "profile-encoded", withExtension: "json", subdirectory: "Fixtures"))
        let pinned = try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(String(decoding: firstData, as: UTF8.self) == pinned)

        let second = try AppJSON.decoder.decode(Profile.self, from: firstData)
        #expect(try AppJSON.sortedEncoder.encode(second) == firstData)
    }

    /// the optional fields JS adds later (autoISF, middleware, autotune), and how numbers are written
    @Test func optionalFieldsAndNumberText() throws {
        var profile = try AppJSON.decoder.decode(Profile.self, from: Self.fixture())
        profile.oldCR = 9.5
        profile.oldISF = 45
        profile.old_basal = 0.875
        profile.setBasal = true
        profile.basalRate = 1.5
        profile.autoISFReasons = "acce: 1.1"
        profile.autoISFString = "table"
        profile.aisf = 1.25
        profile.microbolusAllowed = true
        profile.mw = "Nothing changed"
        profile.createdAt = Date(timeIntervalSince1970: 1_800_000_000)

        let text = try AppJSON.text(profile)
        for fragment in [
            #""old_cr":9.5"#, #""old_isf":45"#, #""old_basal":0.875"#, #""set_basal":true"#, #""basal_rate":1.5"#,
            #""autoISFreasons":"acce: 1.1""#, #""autoISFstring":"table""#, #""aisf":1.25"#, #""microbolusAllowed":true"#,
            #""mw":"Nothing changed""#, #""created_at":"2027-01-15T08:00:00.000Z""#,
            #""half_basal_exercise_target":160"#, #""SMBInterval":3"#, #""max_iob":9"#, #""out_units":"mmol/L""#,
            #""basalprofile":[{"minutes":0,"rate":0.75,"start":"00:00:00"}"#
        ] {
            #expect(text.contains(fragment), "\(fragment)")
        }

        let again = try AppJSON.decoder.decode(Profile.self, from: Data(text.utf8))
        #expect(again.oldCR == 9.5)
        #expect(again.createdAt == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(again.mw == "Nothing changed")
    }

    /// a stored profile may lack recent settings keys
    @Test func decodesWithPartialSettings() throws {
        let object = try AppJSON.object(Self.fixture()).mutableCopy() as! NSMutableDictionary
        object["iaps"] = ["closedLoop": true, "units": "mg/dL"]
        let profile = try AppJSON.decoder.decode(Profile.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(profile.iaps == OrefSettings(closedLoop: true))
    }

    @Test func requiredKeysStayRequired() throws {
        for key in [
            "max_iob",
            "curve",
            "carb_ratios",
            "isfProfile",
            "bg_targets",
            "iaps",
            "dynamicVariables",
            "smb_delivery_ratio"
        ] {
            let object = try AppJSON.object(Self.fixture()).mutableCopy() as! NSMutableDictionary
            object.removeObject(forKey: key)
            let data = try JSONSerialization.data(withJSONObject: object)
            #expect(throws: DecodingError.self, "\(key)") { try AppJSON.decoder.decode(Profile.self, from: data) }
        }
    }
}

@Suite struct StrictJSONComparison {
    private func parsed(_ json: String) throws -> Any {
        try JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed)
    }

    @Test func boolIsNotANumber() throws {
        #expect(try parsed("[true, 1]") as? NSArray == [1, 1] as NSArray) // what `NSObject ==` lets through
        #expect(StrictJSON.difference(try parsed("true"), try parsed("1")) != nil)
        #expect(StrictJSON.difference(try parsed("false"), 0) != nil)
        #expect(StrictJSON.difference(try parsed(#"{"a":[true]}"#), ["a": [1]]) != nil)
        #expect(StrictJSON.difference(try parsed("true"), true) == nil)
    }

    @Test func kinds() throws {
        #expect(StrictJSON.difference(try parsed("1"), try parsed("1.0")) == nil)
        #expect(StrictJSON.difference(try parsed("0.5"), 0.5) == nil)
        #expect(StrictJSON.difference(try parsed(#""1""#), 1) != nil)
        #expect(StrictJSON.difference(try parsed("null"), nil) != nil)
        #expect(StrictJSON.difference(try parsed("null"), NSNull()) == nil)
        #expect(StrictJSON.difference(try parsed("[1,2]"), [2, 1]) != nil)
        #expect(StrictJSON.difference(try parsed(#"{"a":1}"#), ["a": 1, "b": 2]) != nil)
        #expect(StrictJSON.difference(try parsed(#"{"a":{"b":"x"}}"#), ["a": ["b": "x"]]) == nil)
    }
}
