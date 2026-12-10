import Foundation
@testable import OrefModels
import Testing

// All fixtures are synthetic.

private func decode<T: Decodable>(_: T.Type, _ json: String) throws -> T {
    try AppJSON.decoder.decode(T.self, from: Data(json.utf8))
}

private let date = Date(timeIntervalSince1970: 1_773_480_413) // 2026-03-14T09:26:53Z

@Suite struct PumpHistoryEventCoding {
    private static let fullJSON = """
    {
      "id": "E1", "_type": "TempBasal", "timestamp": "2026-03-14T09:26:53.500Z", "isMutable": false,
      "amount": 1.5, "duration": 30, "duration (min)": 30.5, "rate": 0.75, "deliveredUnits": 0.375,
      "temp": "absolute", "carb_input": 20, "note": "synthetic", "isSMB": true, "isExternal": false
    }
    """

    @Test func roundTrip() throws {
        try AppJSON.expectRoundTrip(PumpHistoryEvent.self, Self.fullJSON)
        try AppJSON.expectRoundTrip(
            PumpHistoryEvent.self,
            #"{"id":"E2","_type":"PumpSuspend","timestamp":"2026-03-14T09:26:53.000Z"}"#
        )
    }

    @Test func decodedValues() throws {
        let event = try decode(PumpHistoryEvent.self, Self.fullJSON)
        #expect(event.id == "E1")
        #expect(event.type == .tempBasal)
        #expect(event.isMutable == false)
        #expect(event.amount == 1.5)
        #expect(event.duration == 30)
        #expect(event.durationMin == 30.5)
        #expect(event.rate == 0.75)
        #expect(event.deliveredUnits == 0.375)
        #expect(event.temp == .absolute)
        #expect(event.carbInput == 20)
        #expect(event.note == "synthetic")
        #expect(event.isSMB == true)
        #expect(event.isExternal == false)
    }

    @Test func encodedKeys() throws {
        let full = try decode(PumpHistoryEvent.self, Self.fullJSON)
        #expect(try AppJSON.keys(full) == [
            "id", "_type", "timestamp", "isMutable", "amount", "duration", "duration (min)", "rate", "deliveredUnits",
            "temp", "carb_input", "note", "isSMB", "isExternal"
        ])
        let minimal = PumpHistoryEvent(id: "E3", type: .bolus, timestamp: date)
        #expect(try AppJSON.text(minimal) == #"{"_type":"Bolus","id":"E3","timestamp":"2026-03-14T09:26:53.000Z"}"#)
    }

    /// The initializer truncates the timestamp to the second; decoding keeps it as stored
    @Test func timestampTruncation() throws {
        let created = PumpHistoryEvent(id: "E4", type: .bolus, timestamp: date.addingTimeInterval(0.75))
        #expect(created.timestamp == date)
        let negative = PumpHistoryEvent(id: "E5", type: .bolus, timestamp: Date(timeIntervalSinceReferenceDate: -10.25))
        #expect(negative.timestamp == Date(timeIntervalSinceReferenceDate: -11))
        let decoded = try decode(PumpHistoryEvent.self, Self.fullJSON)
        #expect(decoded.timestamp == date.addingTimeInterval(0.5))
    }

    @Test func requiredKeysAndUnknownType() {
        #expect(throws: DecodingError.self) {
            try decode(PumpHistoryEvent.self, #"{"_type":"Bolus","timestamp":"2026-03-14T09:26:53.000Z"}"#)
        }
        #expect(throws: DecodingError.self) {
            try decode(PumpHistoryEvent.self, #"{"id":"E6","timestamp":"2026-03-14T09:26:53.000Z"}"#)
        }
        #expect(throws: DecodingError.self) {
            try decode(PumpHistoryEvent.self, #"{"id":"E6","_type":"Bolus"}"#)
        }
        #expect(throws: DecodingError.self) {
            try decode(PumpHistoryEvent.self, #"{"id":"E6","_type":"Nonsense","timestamp":"2026-03-14T09:26:53.000Z"}"#)
        }
    }

    /// Synthesized: every stored property takes part
    @Test func equality() {
        let a = PumpHistoryEvent(id: "E7", type: .bolus, timestamp: date, amount: 1)
        #expect(a == PumpHistoryEvent(id: "E7", type: .bolus, timestamp: date, amount: 1))
        #expect(a != PumpHistoryEvent(id: "E7", type: .bolus, timestamp: date, amount: 2))
        #expect(a != PumpHistoryEvent(id: "E8", type: .bolus, timestamp: date, amount: 1))
    }

    @Test func eventTypeRawValues() throws {
        let table: [(EventType, String)] = [
            (.bolus, "Bolus"),
            (.smb, "SMB"),
            (.isExternal, "External Insulin"),
            (.mealBolus, "Meal Bolus"),
            (.correctionBolus, "Correction Bolus"),
            (.snackBolus, "Snack Bolus"),
            (.bolusWizard, "BolusWizard"),
            (.tempBasal, "TempBasal"),
            (.tempBasalDuration, "TempBasalDuration"),
            (.pumpSuspend, "PumpSuspend"),
            (.pumpResume, "PumpResume"),
            (.pumpAlarm, "PumpAlarm"),
            (.pumpBattery, "PumpBattery"),
            (.rewind, "Rewind"),
            (.prime, "Prime"),
            (.journalCarbs, "JournalEntryMealMarker"),
            (.nsTempBasal, "Temp Basal"),
            (.nsCarbCorrection, "Carb Correction"),
            (.nsTempTarget, "Temporary Target"),
            (.nsInsulinChange, "Insulin Change"),
            (.nsSiteChange, "Site Change"),
            (.nsBatteryChange, "Pump Battery Change"),
            (.nsAnnouncement, "Announcement"),
            (.nsSensorChange, "Sensor Start"),
            (.capillaryGlucose, "BG Check"),
            (.nsExercise, "Exercise")
        ]
        #expect(Set(table.map(\.1)).count == 26)
        for (type, raw) in table {
            #expect(type.rawValue == raw)
            #expect(EventType(rawValue: raw) == type)
            #expect(try AppJSON.text([type]) == "[\"\(raw)\"]")
            #expect(try decode([EventType].self, "[\"\(raw)\"]") == [type])
        }
        #expect(EventType(rawValue: "bolus") == nil)
    }

    @Test func tempTypeRawValues() throws {
        #expect(try AppJSON.text([TempType.absolute, .percent]) == #"["absolute","percent"]"#)
        #expect(try decode([TempType].self, #"["percent","absolute"]"#) == [.percent, .absolute])
        #expect(TempType(rawValue: "Absolute") == nil)
    }
}

@Suite struct OrefGlucoseRecordCoding {
    @Test func roundTrip() throws {
        let json = """
        {
          "date": 1773480413000, "dateString": "2026-03-14T09:26:53.000Z",
          "sgv": 123, "glucose": 124, "type": "sgv", "noise": 1
        }
        """
        try AppJSON.expectRoundTrip(OrefGlucoseRecord.self, json)
        let entry = try decode(OrefGlucoseRecord.self, json)
        #expect(entry.date == 1_773_480_413_000)
        #expect(entry.dateString == "2026-03-14T09:26:53.000Z")
        #expect(entry.sgv == 123)
        #expect(entry.glucose == 124)
        #expect(entry.type == "sgv")
        #expect(entry.noise == 1)
        #expect(try AppJSON.keys(entry) == ["date", "dateString", "sgv", "glucose", "type", "noise"])
    }

    @Test func onlyDateIsRequired() throws {
        let entry = try decode(OrefGlucoseRecord.self, #"{"date":1773480413000}"#)
        #expect(entry.date == 1_773_480_413_000)
        #expect(entry.dateString == nil && entry.sgv == nil && entry.glucose == nil && entry.noise == nil)
        #expect(try AppJSON.text(entry) == #"{"date":1773480413000}"#)
        try AppJSON.expectRoundTrip(OrefGlucoseRecord.self, #"{"date":1773480413000,"glucose":98}"#)
        #expect(throws: DecodingError.self) { try decode(OrefGlucoseRecord.self, "{}") }
        #expect(throws: DecodingError.self) {
            try decode(OrefGlucoseRecord.self, #"{"dateString":"2026-03-14T09:26:53.000Z","glucose":98}"#) }
    }

    @Test func displayTimeIsNotCarried() throws {
        let entry = try decode(OrefGlucoseRecord.self, #"{"date":1,"display_time":"2026-03-14T10:26:53"}"#)
        #expect(try AppJSON.text(entry) == #"{"date":1}"#)
    }

    @Test func memberwiseInit() throws {
        let entry = OrefGlucoseRecord(
            date: 1,
            dateString: "d",
            sgv: 100,
            glucose: nil,
            type: nil,
            noise: nil
        )
        #expect(try AppJSON.text(entry) == #"{"date":1,"dateString":"d","sgv":100}"#)
    }
}

@Suite struct CarbsEntryCoding {
    private static let fullJSON = """
    {
      "_id": "C1", "created_at": "2026-03-14T09:26:53.000Z", "actualDate": "2026-03-14T09:20:00.000Z",
      "carbs": 42.5, "fat": 10, "protein": 12.5, "fiber": 3, "note": "synthetic", "enteredBy": "iAPS", "isFPU": false,
      "micronutrient": [
        {"id": "11111111-2222-3333-4444-555555555555", "substance": "calcium", "amount": 120, "amountPer100": 60}
      ]
    }
    """

    @Test func roundTrip() throws {
        try AppJSON.expectRoundTrip(CarbsEntry.self, Self.fullJSON)
        let entry = try decode(CarbsEntry.self, Self.fullJSON)
        #expect(entry.id == "C1")
        #expect(entry.createdAt == date)
        #expect(entry.actualDate == date.addingTimeInterval(-413))
        #expect(entry.carbs == 42.5)
        #expect(entry.fat == 10)
        #expect(entry.protein == 12.5)
        #expect(entry.fiber == 3)
        #expect(entry.note == "synthetic")
        #expect(entry.enteredBy == "iAPS")
        #expect(entry.isFPU == false)
        #expect(entry.micronutrient?.count == 1)
        #expect(entry.uploadedID == nil)
        #expect(try AppJSON.keys(entry) == [
            "_id", "created_at", "actualDate", "carbs", "fat", "protein", "fiber", "note", "enteredBy", "isFPU",
            "micronutrient"
        ])
    }

    /// Decoding always yields a micronutrient array, so a minimal entry re-encodes with an empty one
    @Test func optionals() throws {
        let entry = try decode(CarbsEntry.self, #"{"created_at":"2026-03-14T09:26:53Z","carbs":15}"#)
        #expect(entry.id == nil)
        #expect(entry.actualDate == nil)
        #expect(entry.fat == nil && entry.protein == nil && entry.fiber == nil)
        #expect(entry.micronutrient == [])
        #expect(try AppJSON.text(entry) == #"{"carbs":15,"created_at":"2026-03-14T09:26:53.000Z","micronutrient":[]}"#)

        let created = CarbsEntry(
            id: nil,
            createdAt: date,
            actualDate: nil,
            carbs: 15,
            fat: nil,
            protein: nil,
            fiber: nil,
            note: nil,
            enteredBy: nil,
            isFPU: nil
        )
        #expect(created.micronutrient == nil)
        #expect(try AppJSON.text(created) == #"{"carbs":15,"created_at":"2026-03-14T09:26:53.000Z"}"#)
    }

    @Test func requiredKeys() {
        #expect(throws: DecodingError.self) { try decode(CarbsEntry.self, #"{"carbs":15}"#) }
        #expect(throws: DecodingError.self) { try decode(CarbsEntry.self, #"{"created_at":"2026-03-14T09:26:53Z"}"#) }
        #expect(throws: DecodingError.self) {
            try decode(CarbsEntry.self, #"{"created_at":"2026-03-14T09:26:53Z","carbs":"15"}"#)
        }
    }

    /// fat, protein and fiber take a number or a string of one; anything else is nil
    @Test func lenientMacros() throws {
        let entry = try decode(
            CarbsEntry.self,
            #"{"created_at":"2026-03-14T09:26:53Z","carbs":1,"fat":" 7.5 ","protein":"","fiber":true}"#
        )
        #expect(entry.fat == Decimal(string: "7.5"))
        #expect(entry.protein == nil)
        #expect(entry.fiber == nil)
        let other = try decode(
            CarbsEntry.self,
            #"{"created_at":"2026-03-14T09:26:53Z","carbs":1,"fat":"abc","protein":"nan","fiber":null}"#
        )
        #expect(other.fat == nil && other.protein == nil && other.fiber == nil)
    }

    /// Nightscout's `id` is read into `uploadedID` and never written
    @Test func uploadedID() throws {
        let entry = try decode(
            CarbsEntry.self,
            #"{"_id":"N1","id":"L1","created_at":"2026-03-14T09:26:53Z","carbs":5}"#
        )
        #expect(entry.id == "N1")
        #expect(entry.uploadedID == "L1")
        #expect(try AppJSON.keys(entry) == ["_id", "created_at", "carbs", "micronutrient"])
        let mistyped = try decode(CarbsEntry.self, #"{"id":7,"created_at":"2026-03-14T09:26:53Z","carbs":5}"#)
        #expect(mistyped.uploadedID == nil)
    }

    /// Micronutrients that fail to decode are dropped, the entry is kept
    @Test func undecodableMicronutrientsAreDropped() throws {
        let entry = try decode(
            CarbsEntry.self,
            """
            {"created_at":"2026-03-14T09:26:53Z","carbs":5,"micronutrient":[
              {"substance":"unobtainium","amount":1},
              {"substance":"iron","amount":2.5},
              {"substance":"zinc"}
            ]}
            """
        )
        #expect(entry.micronutrient?.map(\.substance) == [.iron])
        #expect(entry.micronutrient?.first?.amount == 2.5)
    }

    /// `==` and the hash use `createdAt` only
    @Test func equality() {
        func entry(_ carbs: Decimal, at createdAt: Date, id: String?) -> CarbsEntry {
            CarbsEntry(
                id: id,
                createdAt: createdAt,
                actualDate: nil,
                carbs: carbs,
                fat: nil,
                protein: nil,
                fiber: nil,
                note: nil,
                enteredBy: nil,
                isFPU: nil
            )
        }
        let a = entry(10, at: date, id: "a")
        let b = entry(20, at: date, id: "b")
        #expect(a == b)
        #expect(a.hashValue == b.hashValue)
        #expect(a != entry(10, at: date.addingTimeInterval(1), id: "a"))
        #expect(Set([a, b]).count == 1)
    }
}

@Suite struct MicronutrientValueCoding {
    @Test func roundTrip() throws {
        let json = #"{"id":"11111111-2222-3333-4444-555555555555","substance":"magnesium","amount":37.5,"amountPer100":12.5}"#
        try AppJSON.expectRoundTrip(MicronutrientValue.self, json)
        let value = try decode(MicronutrientValue.self, json)
        #expect(value.id == UUID(uuidString: "11111111-2222-3333-4444-555555555555"))
        #expect(value.substance == .magnesium)
        #expect(value.amount == 37.5)
        #expect(value.amountPer100 == 12.5)
        #expect(try AppJSON.keys(value) == ["id", "substance", "amount", "amountPer100"])
    }

    /// A missing id is generated, a missing amountPer100 is 0
    @Test func defaults() throws {
        let json = #"{"substance":"salt","amount":1.5}"#
        let a = try decode(MicronutrientValue.self, json)
        let b = try decode(MicronutrientValue.self, json)
        #expect(a.id != b.id)
        #expect(a.amountPer100 == 0)
        #expect(a != b)
        #expect(throws: DecodingError.self) { try decode(MicronutrientValue.self, #"{"substance":"salt"}"#) }
        #expect(throws: DecodingError.self) { try decode(MicronutrientValue.self, #"{"amount":1}"#) }
    }

    /// The substance is matched after lowercasing, so only all-lowercase raw values decode
    @Test func substanceMatching() throws {
        #expect(try decode(MicronutrientValue.self, #"{"substance":"Calcium","amount":1}"#).substance == .calcium)
        #expect(try decode(MicronutrientValue.self, #"{"substance":"IRON","amount":1}"#).substance == .iron)
        #expect(throws: DecodingError.self) {
            try decode(MicronutrientValue.self, #"{"substance":"vitaminA","amount":1}"#)
        }
        #expect(throws: DecodingError.self) {
            try decode(MicronutrientValue.self, #"{"substance":"unobtainium","amount":1}"#)
        }
        let vitamin = MicronutrientValue(substance: .vitaminB12, amount: 2, amountPer100: 1)
        #expect(try AppJSON.object(vitamin)["substance"] as? String == "vitaminB12")
    }

    @Test func microNutrientRawValues() throws {
        let raw = [
            "vitaminA", "vitaminB1", "vitaminB2", "vitaminB3", "vitaminB5", "vitaminB6", "vitaminB7", "vitaminB9",
            "vitaminB12", "vitaminC", "vitaminD", "vitaminE", "vitaminK",
            "calcium", "iron", "magnesium", "potassium", "zinc", "phosphorus", "copper", "manganese", "selenium",
            "iodine", "salt"
        ]
        #expect(MicroNutrient.allCases.map(\.rawValue) == raw)
        #expect(MicroNutrient.allCases.map(\.id) == raw)
        #expect(try decode([MicroNutrient].self, AppJSON.text(MicroNutrient.allCases)) == MicroNutrient.allCases)
        #expect(try AppJSON.text([MicroNutrient.vitaminA, .salt]) == #"["vitaminA","salt"]"#)
    }
}

@Suite struct TempBasalCoding {
    @Test func roundTrip() throws {
        let json = #"{"duration":30,"rate":0.75,"temp":"absolute","timestamp":"2026-03-14T09:26:53.000Z"}"#
        try AppJSON.expectRoundTrip(TempBasal.self, json)
        let value = try decode(TempBasal.self, json)
        #expect(value.duration == 30)
        #expect(value.rate == 0.75)
        #expect(value.temp == .absolute)
        #expect(value.timestamp == date)
        #expect(try AppJSON.keys(value) == ["duration", "rate", "temp", "timestamp"])
        #expect(
            try AppJSON.text(TempBasal(duration: 0, rate: 0, temp: .percent, timestamp: date)) ==
                #"{"duration":0,"rate":0,"temp":"percent","timestamp":"2026-03-14T09:26:53.000Z"}"#
        )
    }

    @Test func everyKeyIsRequired() throws {
        let full: [String: Any] = ["duration": 30, "rate": 1, "temp": "absolute", "timestamp": "2026-03-14T09:26:53.000Z"]
        for key in full.keys {
            var partial = full
            partial[key] = nil
            let data = try JSONSerialization.data(withJSONObject: partial)
            #expect(throws: DecodingError.self, "\(key)") { try AppJSON.decoder.decode(TempBasal.self, from: data) }
        }
    }
}

@Suite struct IOBEntryCoding {
    private static let fullJSON = """
    {
      "iob": 1.25, "activity": 0.0125, "basaliob": 0.5, "bolusiob": 0.75, "netbasalinsulin": 0.25, "bolusinsulin": 2.5,
      "iobWithZeroTemp": {
        "iob": 1.125, "activity": 0.0125, "basaliob": 0.375, "bolusiob": 0.75, "netbasalinsulin": 0.125,
        "bolusinsulin": 2.5, "time": "2026-03-14T09:26:53.000Z"
      },
      "lastBolusTime": 1773480113000,
      "lastTemp": {
        "rate": 1.5, "timestamp": "2026-03-14T09:20:00.000Z", "started_at": "2026-03-14T09:20:00.000Z",
        "date": 1773480000000, "duration": 6.5
      },
      "time": "2026-03-14T09:26:53.000Z"
    }
    """

    @Test func roundTrip() throws {
        try AppJSON.expectRoundTrip(IOBEntry.self, Self.fullJSON)
        let entry = try decode(IOBEntry.self, Self.fullJSON)
        #expect(entry.iob == 1.25)
        #expect(entry.activity == 0.0125)
        #expect(entry.basaliob == 0.5)
        #expect(entry.bolusiob == 0.75)
        #expect(entry.netbasalinsulin == 0.25)
        #expect(entry.bolusinsulin == 2.5)
        #expect(entry.lastBolusTime == 1_773_480_113_000)
        #expect(entry.time == date)
        #expect(entry.iobWithZeroTemp?.iob == 1.125)
        #expect(entry.iobWithZeroTemp?.time == date)
        #expect(entry.lastTemp?.rate == 1.5)
        #expect(entry.lastTemp?.date == 1_773_480_000_000)
        #expect(entry.lastTemp?.duration == 6.5)
        #expect(entry.lastTemp?.started_at == date.addingTimeInterval(-413))
        #expect(try AppJSON.keys(entry) == [
            "iob", "activity", "basaliob", "bolusiob", "netbasalinsulin", "bolusinsulin", "iobWithZeroTemp",
            "lastBolusTime", "lastTemp", "time"
        ])
        #expect(try AppJSON.keys(#require(entry.iobWithZeroTemp)) == [
            "iob", "activity", "basaliob", "bolusiob", "netbasalinsulin", "bolusinsulin", "time"
        ])
        #expect(try AppJSON.keys(#require(entry.lastTemp)) == ["rate", "timestamp", "started_at", "date", "duration"])
    }

    @Test func optionals() throws {
        let json = #"{"iob":0,"activity":0,"basaliob":0,"bolusiob":0,"netbasalinsulin":0,"bolusinsulin":0}"#
        try AppJSON.expectRoundTrip(IOBEntry.self, json)
        let entry = try decode(IOBEntry.self, json)
        #expect(entry.iobWithZeroTemp == nil && entry.lastBolusTime == nil && entry.lastTemp == nil && entry.time == nil)
        try AppJSON.expectRoundTrip(IOBEntry.LastTemp.self, #"{"date":1773480000000}"#)
    }

    @Test func requiredKeys() {
        #expect(throws: DecodingError.self) {
            try decode(IOBEntry.self, #"{"iob":0,"activity":0,"basaliob":0,"bolusiob":0,"netbasalinsulin":0}"#)
        }
        #expect(throws: DecodingError.self) { try decode(IOBEntry.LastTemp.self, #"{"rate":1}"#) }
        #expect(throws: DecodingError.self) {
            try decode(
                IOBEntry.WithZeroTemp.self,
                #"{"iob":0,"activity":0,"basaliob":0,"bolusiob":0,"netbasalinsulin":0,"bolusinsulin":0}"#
            )
        }
    }

    @Test func equality() throws {
        let a = try decode(IOBEntry.self, Self.fullJSON)
        var b = a
        #expect(a == b)
        b.time = date.addingTimeInterval(300)
        #expect(a != b)
    }
}

@Suite struct RecentCarbsCoding {
    private static let fullJSON = """
    {
      "carbs": 45, "nsCarbs": 45, "bwCarbs": 0, "journalCarbs": 0, "mealCOB": 22.5, "currentDeviation": 3.25,
      "maxDeviation": 6.5, "minDeviation": -1.25, "slopeFromMaxDeviation": -0.75, "slopeFromMinDeviation": 0.5,
      "allDeviations": [3, 6.5, -1.25], "lastCarbTime": 1773480113000, "bwFound": false
    }
    """

    @Test func roundTrip() throws {
        try AppJSON.expectRoundTrip(RecentCarbs.self, Self.fullJSON)
        let meal = try decode(RecentCarbs.self, Self.fullJSON)
        #expect(meal.carbs == 45)
        #expect(meal.mealCOB == 22.5)
        #expect(meal.currentDeviation == 3.25)
        #expect(meal.minDeviation == -1.25)
        #expect(meal.allDeviations == [3, 6.5, -1.25])
        #expect(meal.lastCarbTime == 1_773_480_113_000)
        #expect(meal.bwFound == false)
        #expect(try AppJSON.keys(meal) == [
            "carbs", "nsCarbs", "bwCarbs", "journalCarbs", "mealCOB", "currentDeviation", "maxDeviation", "minDeviation",
            "slopeFromMaxDeviation", "slopeFromMinDeviation", "allDeviations", "lastCarbTime", "bwFound"
        ])
    }

    @Test func optionals() throws {
        let meal = RecentCarbs(
            carbs: 0,
            nsCarbs: 0,
            bwCarbs: 0,
            journalCarbs: 0,
            mealCOB: 0,
            maxDeviation: 0,
            minDeviation: 0,
            slopeFromMaxDeviation: 0,
            slopeFromMinDeviation: 0,
            allDeviations: [],
            bwFound: true
        )
        let keys = try AppJSON.keys(meal)
        #expect(!keys.contains("currentDeviation") && !keys.contains("lastCarbTime"))
        #expect(keys.count == 11)
        try AppJSON.expectRoundTrip(RecentCarbs.self, AppJSON.text(meal))
    }

    @Test func requiredKeys() throws {
        let full = try #require(AppJSON.object(Self.fullJSON) as? [String: Any])
        for key in full.keys where key != "currentDeviation" && key != "lastCarbTime" {
            var partial = full
            partial[key] = nil
            let data = try JSONSerialization.data(withJSONObject: partial)
            #expect(throws: DecodingError.self, "\(key)") { try AppJSON.decoder.decode(RecentCarbs.self, from: data) }
        }
    }
}

@Suite struct AutosensCoding {
    @Test func roundTrip() throws {
        let json = #"{"ratio":1.125,"newisf":45.5,"timestamp":"2026-03-14T09:26:53.000Z"}"#
        try AppJSON.expectRoundTrip(Autosens.self, json)
        let value = try decode(Autosens.self, json)
        #expect(value.ratio == 1.125)
        #expect(value.newisf == 45.5)
        #expect(value.timestamp == date)
        #expect(try AppJSON.keys(value) == ["ratio", "newisf", "timestamp"])
    }

    @Test func optionals() throws {
        try AppJSON.expectRoundTrip(Autosens.self, #"{"ratio":1}"#)
        #expect(try AppJSON.text(Autosens(ratio: 0.75, newisf: nil)) == #"{"ratio":0.75}"#)
        #expect(throws: DecodingError.self) { try decode(Autosens.self, #"{"newisf":40}"#) }
    }
}

@Suite struct SuggestionCoding {
    private static let fullJSON = """
    {
      "reason": "COB: 20, Dev: 5, BGI: -1.5; Eventual BG 110 >= 100, setting 30m temp 1.25U/h. ",
      "units": 0.25, "insulinReq": 0.5, "eventualBG": 110, "sensitivityRatio": 1.125, "rate": 1.25, "duration": 30,
      "IOB": 1.5, "COB": 20,
      "predBGs": {"IOB": [120, 118, 115], "ZT": [120, 112], "COB": [120, 125, 130], "UAM": [120, 119]},
      "deliverAt": "2026-03-14T09:26:53.000Z", "carbsReq": 15, "temp": "absolute", "bg": 120, "reservoir": 87.5,
      "timestamp": "2026-03-14T09:26:53.500Z", "recieved": true, "target_bg": 100, "error": "none", "BGI": -1.5,
      "deviation": 5, "ISF": 45, "CR": 9.5,
      "iaps": {
        "aisfReasons": "acce: 1.25", "maxSafeBasal": 3.5, "units": "mmol/L", "overrideActive": false,
        "totalDailyDose": 38.5, "isf": 2.5, "cr": 9.5, "minPredBG": 98
      }
    }
    """

    @Test func roundTrip() throws {
        try AppJSON.expectRoundTrip(Suggestion.self, Self.fullJSON)
        let value = try decode(Suggestion.self, Self.fullJSON)
        #expect(value.units == 0.25)
        #expect(value.insulinReq == 0.5)
        #expect(value.eventualBG == 110)
        #expect(value.sensitivityRatio == 1.125)
        #expect(value.rate == 1.25)
        #expect(value.duration == 30)
        #expect(value.iob == 1.5)
        #expect(value.cob == 20)
        #expect(value.predictions == Predictions(iob: [120, 118, 115], zt: [120, 112], cob: [120, 125, 130], uam: [120, 119]))
        #expect(value.deliverAt == date)
        #expect(value.carbsReq == 15)
        #expect(value.temp == .absolute)
        #expect(value.bg == 120)
        #expect(value.reservoir == 87.5)
        #expect(value.timestamp == date.addingTimeInterval(0.5))
        #expect(value.recieved == true)
        #expect(value.targetBG == 100)
        #expect(value.error == "none")
        #expect(value.bgi == -1.5)
        #expect(value.deviation == 5)
        #expect(value.isf == 45)
        #expect(value.cr == 9.5)
        #expect(value.iaps == SuggestionExtraFields(
            aisfReasons: "acce: 1.25",
            maxSafeBasal: 3.5,
            units: .mmolL,
            overrideActive: false,
            totalDailyDose: 38.5,
            isf: 2.5,
            cr: 9.5,
            minPredBG: 98
        ))
    }

    @Test func encodedKeys() throws {
        let value = try decode(Suggestion.self, Self.fullJSON)
        #expect(try AppJSON.keys(value) == [
            "reason", "units", "insulinReq", "eventualBG", "sensitivityRatio", "rate", "duration", "IOB", "COB", "predBGs",
            "deliverAt", "carbsReq", "temp", "bg", "reservoir", "timestamp", "recieved", "target_bg", "error", "BGI",
            "deviation", "ISF", "CR", "iaps"
        ])
        #expect(try AppJSON.keys(#require(value.predictions)) == ["IOB", "ZT", "COB", "UAM"])
        #expect(try AppJSON.keys(#require(value.iaps)) == [
            "aisfReasons", "maxSafeBasal", "units", "overrideActive", "totalDailyDose", "isf", "cr", "minPredBG"
        ])
    }

    @Test func optionals() throws {
        try AppJSON.expectRoundTrip(Suggestion.self, #"{"reason":"synthetic"}"#)
        try AppJSON.expectRoundTrip(Suggestion.self, #"{"reason":"synthetic","predBGs":{},"iaps":{"overrideActive":true}}"#)
        let value = Suggestion(
            reason: "r",
            insulinReq: nil,
            eventualBG: nil,
            sensitivityRatio: nil,
            iob: nil,
            cob: nil,
            carbsReq: nil,
            bg: nil,
            reservoir: nil
        )
        #expect(try AppJSON.text(value) == #"{"reason":"r"}"#)
        #expect(try AppJSON.text(Predictions(iob: [1], zt: nil, cob: nil, uam: nil)) == #"{"IOB":[1]}"#)
    }

    @Test func requiredKeys() {
        #expect(throws: DecodingError.self) { try decode(Suggestion.self, #"{"rate":1}"#) }
        #expect(throws: DecodingError.self) { try decode(SuggestionExtraFields.self, #"{"isf":1}"#) }
        #expect(throws: DecodingError.self) { try decode(Suggestion.self, #"{"reason":"r","temp":"relative"}"#) }
        // lower-case spellings of the upper-case keys are not read
        let value = try? decode(Suggestion.self, #"{"reason":"r","iob":1,"cob":2,"isf":3,"cr":4,"bgi":5,"targetBG":6}"#)
        #expect(value?.iob == nil && value?.cob == nil && value?.isf == nil && value?.cr == nil)
        #expect(value?.bgi == nil && value?.targetBG == nil)
        #expect(value?.reason == "r")
    }

    @Test func equality() throws {
        let a = try decode(Suggestion.self, Self.fullJSON)
        var b = a
        #expect(a == b)
        b.iaps = nil
        #expect(a != b)
    }
}
