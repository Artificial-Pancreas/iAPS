@testable import FreeAPS
import XCTest

final class CarbRatiosExchangesMigrationTests: XCTestCase {
    private func ratios(_ units: CarbUnit, _ entries: [(start: String, offset: Int, ratio: String)]) throws -> CarbRatios {
        CarbRatios(units: units, schedule: try entries.map {
            CarbRatioEntry(
                start: $0.start,
                offset: $0.offset,
                ratio: try XCTUnwrap(Decimal(string: $0.ratio, locale: Locale(identifier: "en_US_POSIX")))
            )
        })
    }

    private func decimal(_ text: String) throws -> Decimal {
        try XCTUnwrap(Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")))
    }

    /// The carb ratio editor's picker values (as `CREditor.StateModel.rateValues`): 3.0…150.0 by 0.1.
    private let editorGrid = stride(from: 30.0, to: 1501.0, by: 1.0).map { Decimal($0) / 10 }

    private func hasAtMostOneFractionalDigit(_ value: Decimal) -> Bool {
        var tenths = value * 10
        var whole = Decimal()
        NSDecimalRound(&whole, &tenths, 0, .plain)
        return whole == tenths
    }

    private func json(_ carbRatios: CarbRatios) throws -> String {
        try XCTUnwrap(String(data: JSONCoding.encoder.encode(carbRatios), encoding: .utf8))
    }

    // MARK: - The conversion

    func testExchangesBecomeGrams() throws {
        // not sorted, and an offset that doesn't match its start: both kept as they are
        let stored = try ratios(.exchanges, [
            (start: "06:00:00", offset: 360, ratio: "1.2"),
            (start: "00:00:00", offset: 0, ratio: "1"),
            (start: "12:30:00", offset: 751, ratio: "0.8"),
            (start: "18:00:00", offset: 1080, ratio: "0.7"),
            (start: "21:00:00", offset: 1260, ratio: "24")
        ])
        let converted = try XCTUnwrap(stored.convertedFromExchangesToGrams())

        XCTAssertEqual(converted.units, .grams)
        XCTAssertEqual(converted.schedule.map(\.start), ["06:00:00", "00:00:00", "12:30:00", "18:00:00", "21:00:00"])
        XCTAssertEqual(converted.schedule.map(\.offset), [360, 0, 751, 1080, 1260])
        // 12 / 0.7 = 17.142857… → 17.1; 12 / 24 = 0.5, below the editor's range: kept, not clamped
        XCTAssertEqual(
            converted.schedule.map(\.ratio),
            [10, 12, 15, try decimal("17.1"), try decimal("0.5")]
        )
        for ratio in converted.schedule.map(\.ratio) {
            XCTAssertTrue(hasAtMostOneFractionalDigit(ratio), "\(ratio)")
        }
        // in the editor's range: found on its grid
        for ratio in converted.schedule.prefix(4).map(\.ratio) {
            XCTAssertNotNil(editorGrid.firstIndex(of: ratio), "\(ratio)")
        }
        XCTAssertNil(editorGrid.firstIndex(of: converted.schedule[4].ratio))
    }

    func testRoundingIsHalfUpToATenth() throws {
        // 12 / ratio lands exactly on x.x5: rounded up (banker's rounding would give 6.2, 31.2, 1.2)
        let stored = try ratios(.exchanges, [
            (start: "00:00:00", offset: 0, ratio: "1.92"), // 6.25
            (start: "06:00:00", offset: 360, ratio: "0.384"), // 31.25
            (start: "12:00:00", offset: 720, ratio: "0.64"), // 18.75
            (start: "18:00:00", offset: 1080, ratio: "9.6"), // 1.25, below the editor's range
            (start: "21:00:00", offset: 1260, ratio: "0.05") // 240, above it
        ])
        let converted = try XCTUnwrap(stored.convertedFromExchangesToGrams())
        XCTAssertEqual(
            converted.schedule.map(\.ratio),
            [try decimal("6.3"), try decimal("31.3"), try decimal("18.8"), try decimal("1.3"), 240]
        )
        for ratio in converted.schedule.prefix(3).map(\.ratio) {
            XCTAssertNotNil(editorGrid.firstIndex(of: ratio), "\(ratio)")
        }
        // out of the editor's range: not clamped
        XCTAssertNil(editorGrid.firstIndex(of: converted.schedule[3].ratio))
        XCTAssertNil(editorGrid.firstIndex(of: converted.schedule[4].ratio))
        for ratio in converted.schedule.map(\.ratio) {
            XCTAssertTrue(hasAtMostOneFractionalDigit(ratio), "\(ratio)")
        }
    }

    func testGramsAreNotConverted() throws {
        let stored = try ratios(
            .grams,
            [(start: "00:00:00", offset: 0, ratio: "1.2"), (start: "12:00:00", offset: 720, ratio: "0")]
        )
        XCTAssertNil(stored.convertedFromExchangesToGrams())
        XCTAssertNil(CarbRatios.initial.convertedFromExchangesToGrams())
    }

    func testZeroOrNegativeRatioIsNotConverted() throws {
        for bad in ["0", "-1.5", "-0.0001"] {
            for position in 0 ..< 3 {
                var entries = [
                    (start: "00:00:00", offset: 0, ratio: "1"),
                    (start: "08:00:00", offset: 480, ratio: "1.5"),
                    (start: "16:00:00", offset: 960, ratio: "2")
                ]
                entries[position].ratio = bad
                XCTAssertNil(try ratios(.exchanges, entries).convertedFromExchangesToGrams(), "\(bad) at \(position)")
            }
        }
        let notANumber = CarbRatios(units: .exchanges, schedule: [CarbRatioEntry(start: "00:00:00", offset: 0, ratio: .nan)])
        XCTAssertNil(notANumber.convertedFromExchangesToGrams())
        // the smallest positive ratio converts
        let small = try ratios(.exchanges, [(start: "00:00:00", offset: 0, ratio: "0.0001")])
        XCTAssertEqual(try XCTUnwrap(small.convertedFromExchangesToGrams()).schedule[0].ratio, 120_000)
    }

    func testConvertingTwiceIsANoOp() throws {
        let stored = try ratios(.exchanges, [(start: "00:00:00", offset: 0, ratio: "1.5")])
        let converted = try XCTUnwrap(stored.convertedFromExchangesToGrams())
        XCTAssertEqual(converted.schedule[0].ratio, 8)
        XCTAssertNil(converted.convertedFromExchangesToGrams())

        let rounded = try XCTUnwrap(
            try ratios(.exchanges, [(start: "00:00:00", offset: 0, ratio: "0.7")])
                .convertedFromExchangesToGrams()
        )
        XCTAssertEqual(rounded.schedule[0].ratio, try decimal("17.1"))
        XCTAssertNil(rounded.convertedFromExchangesToGrams())
    }

    func testConvertedScheduleDecodesAsGrams() throws {
        let stored = try ratios(.exchanges, [
            (start: "00:00:00", offset: 0, ratio: "1.2"),
            (start: "18:00:00", offset: 1080, ratio: "0.7")
        ])
        let converted = try XCTUnwrap(stored.convertedFromExchangesToGrams())
        let text = try json(converted)
        XCTAssertTrue(text.contains("\"grams\""), text)
        XCTAssertFalse(text.contains("exchanges"), text)

        let decoded = try CarbRatios.decodeFrom(json: text)
        XCTAssertEqual(decoded.units, .grams)
        XCTAssertEqual(decoded.schedule.map(\.start), ["00:00:00", "18:00:00"])
        XCTAssertEqual(decoded.schedule.map(\.offset), [0, 1080])
        XCTAssertEqual(decoded.schedule[0].ratio, 10)
        XCTAssertEqual(decoded.schedule[1].ratio, try decimal("17.1"))
        XCTAssertTrue(text.contains("17.1"), text)
        XCTAssertNotNil(editorGrid.firstIndex(of: decoded.schedule[1].ratio))
        XCTAssertNil(decoded.convertedFromExchangesToGrams())
    }

    // MARK: - The migration at the start (DataMigrations)

    func testMigrationRewritesAFileInExchangesOnce() async throws {
        let files = IsolatedFileStorage()
        let file = OpenAPS.Settings.carbRatios
        await files.save(
            #"{"units":"exchanges","schedule":[{"start":"00:00:00","offset":0,"ratio":1.2},{"start":"17:00:00","offset":1020,"ratio":0.8}]}"#,
            as: file
        )

        await DataMigrations.migrateCarbRatiosFromExchangesToGrams(storage: files)
        let retrieved = await files.retrieve(file, as: CarbRatios.self)
        let migrated = try XCTUnwrap(retrieved)
        XCTAssertEqual(migrated.units, .grams)
        XCTAssertEqual(migrated.schedule.map(\.ratio), [10, 15])
        XCTAssertEqual(migrated.schedule.map(\.start), ["00:00:00", "17:00:00"])
        XCTAssertEqual(migrated.schedule.map(\.offset), [0, 1020])

        // the next start: nothing more to do, the file's text stays as it is
        let written = await files.retrieveRaw(file)
        await DataMigrations.migrateCarbRatiosFromExchangesToGrams(storage: files)
        let again = await files.retrieveRaw(file)
        XCTAssertEqual(again, written)
        await files.remove(file)
    }

    func testMigrationLeavesOtherFilesUntouched() async throws {
        let file = OpenAPS.Settings.carbRatios
        for raw in [
            // grams, not in the app's own spacing: not rewritten
            #"{"units":"grams","schedule":[{"start":"00:00:00","offset":0,"ratio":1.2}]}"#,
            // exchanges with a ratio that can't be converted: nothing changed
            #"{"units":"exchanges","schedule":[{"start":"00:00:00","offset":0,"ratio":1.2},{"start":"17:00:00","offset":1020,"ratio":0}]}"#,
            #"{"units":"exchanges","schedule":[{"start":"00:00:00","offset":0,"ratio":-1.2}]}"#,
            // not a carb ratio schedule
            #"{"units":"exchanges"}"#,
            "not json"
        ] {
            let files = IsolatedFileStorage()
            await files.save(raw, as: file)
            await DataMigrations.migrateCarbRatiosFromExchangesToGrams(storage: files)
            let after = await files.retrieveRaw(file)
            XCTAssertEqual(after, raw)
            await files.remove(file)
        }

        // no file: none is created
        let none = IsolatedFileStorage()
        await DataMigrations.migrateCarbRatiosFromExchangesToGrams(storage: none)
        let created = await none.retrieveRaw(file)
        XCTAssertNil(created)
    }
}
