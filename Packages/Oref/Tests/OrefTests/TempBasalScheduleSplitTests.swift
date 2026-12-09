import Foundation
@testable import OrefCore
import Testing

/// `Oref0.splitTimespan` against `splitTimespan` of oref0's `lib/iob/history.js`.
struct TempBasalScheduleSplitTests {
    struct Case: CustomTestStringConvertible, Sendable {
        let name: String
        let zone: String
        /// ISO-8601, on a whole second
        let start: String
        /// minutes
        let duration: Double?
        /// minutes of the day, in the schedule's order
        let boundaries: [Int]
        /// milliseconds from `start`, minutes
        let expected: [(offset: Double, duration: Double?)]

        init(_ name: String, zone: String, start: String, duration: Double?, boundaries: [Int], expected: [(Double, Double?)]) {
            self.name = name
            self.zone = zone
            self.start = start
            self.duration = duration
            self.boundaries = boundaries
            self.expected = expected.map { (offset: $0.0, duration: $0.1) }
        }

        var testDescription: String { "\(zone): \(name)" }
    }

    @Test(arguments: cases) func partsMatchOref0(_ input: Case) throws {
        let timeZone = try #require(TimeZone(identifier: input.zone))
        let start = ProfileCase.instant(input.start).timeIntervalSince1970 * 1000
        let piece = Oref0.TempBasalPiece(date: start, rate: 1.5, duration: input.duration)
        let parts = try Oref0.splitTimespan(piece, atMinutes: input.boundaries, timeZone: timeZone)
        #expect(parts == input.expected.map { Oref0.TempBasalPiece(date: start + $0.offset, rate: 1.5, duration: $0.duration) })
    }

    /// A piece of `Oref0.longestSplitPiece` minutes is cut into parts of 30.
    @Test func longestPieceIsCut() throws {
        let start = ProfileCase.instant("2026-06-10T00:00:00Z").timeIntervalSince1970 * 1000
        let piece = Oref0.TempBasalPiece(date: start, rate: 1.5, duration: 43200)
        let parts = try Oref0.splitTimespan(piece, atMinutes: [0, 720], timeZone: .gmt)
        #expect(parts == (0 ..< 1440).map {
            Oref0.TempBasalPiece(date: start + Double($0) * 1_800_000, rate: 1.5, duration: 30)
        })
    }

    /// Longer, up to no end: too long to cut.
    @Test(arguments: [43200.001, 1E9, 1E300, .infinity]) func longerPieceThrows(duration: Double) {
        let piece = Oref0.TempBasalPiece(date: 1_781_092_800_000, rate: 1.5, duration: duration)
        #expect(throws: InsulinHistoryError.endlessTempBasalSteps) {
            try Oref0.splitTimespan(piece, atMinutes: [0], timeZone: .gmt)
        }
    }

    /// Without boundaries, or without a duration, nothing is cut, whatever the length.
    @Test func uncutPieceOfAnyLength() throws {
        let inputs: [(duration: Double?, boundaries: [Int])] = [(nil, [0]), (1E300, []), (.infinity, [])]
        for input in inputs {
            let piece = Oref0.TempBasalPiece(date: 1_781_092_800_000, rate: 1.5, duration: input.duration)
            #expect(try Oref0.splitTimespan(piece, atMinutes: input.boundaries, timeZone: .gmt) == [piece])
        }
        let nan = Oref0.TempBasalPiece(date: 1_781_092_800_000, rate: 1.5, duration: .nan)
        let parts = try Oref0.splitTimespan(nan, atMinutes: [0], timeZone: .gmt)
        #expect(parts.count == 1 && parts[0].duration?.isNaN == true)
    }

    /// oref0's own parts: `splitTimespan` run under `TZ=<zone>`. The comment above a case is the wall-clock
    /// start of each part.
    static let cases: [Case] = [
        // 12:00:00 12:30:00 13:00:00 13:30:00 14:00:00 14:30:00 15:00:00 15:30:00
        Case(
            "240 minutes: 8 parts of 30",
            zone: "UTC",
            start: "2026-06-10T12:00:00Z",
            duration: 240,
            boundaries: [0],
            expected: [
                (0, 30),
                (1_800_000, 30),
                (3_600_000, 30),
                (5_400_000, 30),
                (7_200_000, 30),
                (9_000_000, 30),
                (10_800_000, 30),
                (12_600_000, 30)
            ]
        ),
        // 12:00:00 12:30:00
        Case(
            "31 minutes",
            zone: "UTC",
            start: "2026-06-10T12:00:00Z",
            duration: 31,
            boundaries: [0],
            expected: [(0, 30), (1_800_000, 1)]
        ),
        // 12:00:00
        Case(
            "exactly 30 minutes",
            zone: "UTC",
            start: "2026-06-10T12:00:00Z",
            duration: 30,
            boundaries: [0],
            expected: [(0, 30)]
        ),
        // 09:45:00 10:00:00
        Case(
            "30 minutes over a boundary",
            zone: "UTC",
            start: "2026-06-10T09:45:00Z",
            duration: 30,
            boundaries: [0, 600],
            expected: [(0, 15), (900_000, 15)]
        ),
        // 09:50:00 10:00:00
        Case(
            "one boundary",
            zone: "UTC",
            start: "2026-06-10T09:50:00Z",
            duration: 20,
            boundaries: [0, 600],
            expected: [(0, 10), (600_000, 10)]
        ),
        // 10:00:00
        Case(
            "starts at the boundary",
            zone: "UTC",
            start: "2026-06-10T10:00:00Z",
            duration: 20,
            boundaries: [0, 600],
            expected: [(0, 20)]
        ),
        // 09:40:00
        Case(
            "ends at the boundary",
            zone: "UTC",
            start: "2026-06-10T09:40:00Z",
            duration: 20,
            boundaries: [0, 600],
            expected: [(0, 20)]
        ),
        // 09:40:30
        Case(
            "ends at the boundary by the minute, 30 s past it",
            zone: "UTC",
            start: "2026-06-10T09:40:30Z",
            duration: 20,
            boundaries: [0, 600],
            expected: [(0, 20)]
        ),
        // 09:50:45 10:00:45
        Case(
            "seconds carry over a boundary",
            zone: "UTC",
            start: "2026-06-10T09:50:45Z",
            duration: 20,
            boundaries: [0, 600],
            expected: [(0, 10), (600_000, 10)]
        ),
        // 23:50:30 00:00:30
        Case(
            "midnight with seconds",
            zone: "UTC",
            start: "2026-06-10T23:50:30Z",
            duration: 20,
            boundaries: [0],
            expected: [(0, 10), (600_000, 10)]
        ),
        // 23:50:00 00:00:00 00:05:00
        Case(
            "midnight, then a boundary right after it",
            zone: "UTC",
            start: "2026-06-10T23:50:00Z",
            duration: 20,
            boundaries: [5],
            expected: [(0, 10), (600_000, 5), (900_000, 5)]
        ),
        // 23:50:00
        Case(
            "midnight, the only boundary later in the day: whole",
            zone: "UTC",
            start: "2026-06-10T23:50:00Z",
            duration: 20,
            boundaries: [600],
            expected: [(0, 20)]
        ),
        // 23:40:00 23:50:00 00:00:00
        Case(
            "a boundary before midnight and midnight",
            zone: "UTC",
            start: "2026-06-10T23:40:00Z",
            duration: 25,
            boundaries: [0, 1430],
            expected: [(0, 10), (600_000, 10), (1_200_000, 5)]
        ),
        // 23:50:00 00:00:00 00:20:00
        Case(
            "over 30 minutes across midnight",
            zone: "UTC",
            start: "2026-06-10T23:50:00Z",
            duration: 45,
            boundaries: [0],
            expected: [(0, 10), (600_000, 20), (1_800_000, 15)]
        ),
        // 09:50:00 10:00:00
        Case(
            "fractional duration over a boundary",
            zone: "UTC",
            start: "2026-06-10T09:50:00Z",
            duration: 12.5,
            boundaries: [0, 600],
            expected: [(0, 10), (600_000, 2.5)]
        ),
        // 12:00:00 12:30:00
        Case(
            "fractional duration over 30",
            zone: "UTC",
            start: "2026-06-10T12:00:00Z",
            duration: 45.25,
            boundaries: [0],
            expected: [(0, 30), (1_800_000, 15.25)]
        ),
        // 09:50:00 10:00:00
        Case(
            "half a minute past the boundary",
            zone: "UTC",
            start: "2026-06-10T09:50:00Z",
            duration: 10.5,
            boundaries: [0, 600],
            expected: [(0, 10), (600_000, 0.5)]
        ),
        // 09:59:00 10:00:00
        Case(
            "a third of a minute",
            zone: "UTC",
            start: "2026-06-10T09:59:00Z",
            duration: 1.3333333333333333,
            boundaries: [0, 600],
            expected: [(0, 1), (60000, 0.33333333333333326)]
        ),
        // 09:50:00
        Case(
            "no duration",
            zone: "UTC",
            start: "2026-06-10T09:50:00Z",
            duration: nil,
            boundaries: [0, 600],
            expected: [(0, nil)]
        ),
        // 09:50:00
        Case("zero duration", zone: "UTC", start: "2026-06-10T09:50:00Z", duration: 0, boundaries: [0, 600], expected: [(0, 0)]),
        // 10:10:00
        Case(
            "negative duration",
            zone: "UTC",
            start: "2026-06-10T10:10:00Z",
            duration: -20,
            boundaries: [0, 600],
            expected: [(0, -20)]
        ),
        // 12:00:00
        Case(
            "no boundaries: whole",
            zone: "UTC",
            start: "2026-06-10T12:00:00Z",
            duration: 240,
            boundaries: [],
            expected: [(0, 240)]
        ),
        // 09:55:00 10:00:00 10:10:00
        Case(
            "two boundaries inside, in order",
            zone: "UTC",
            start: "2026-06-10T09:55:00Z",
            duration: 20,
            boundaries: [0, 600, 610],
            expected: [(0, 5), (300_000, 10), (900_000, 5)]
        ),
        // 09:55:00 10:00:00 10:10:00
        Case(
            "two boundaries inside, unsorted",
            zone: "UTC",
            start: "2026-06-10T09:55:00Z",
            duration: 20,
            boundaries: [610, 0, 600],
            expected: [(0, 5), (300_000, 10), (900_000, 5)]
        ),
        // 09:45:00 10:00:00 10:15:00
        Case(
            "31 minutes over a boundary",
            zone: "UTC",
            start: "2026-06-10T09:45:00Z",
            duration: 31,
            boundaries: [0, 600],
            expected: [(0, 15), (900_000, 15), (1_800_000, 1)]
        ),
        // 09:45:00 10:00:00 10:10:00 10:15:00
        Case(
            "31 minutes over two boundaries",
            zone: "UTC",
            start: "2026-06-10T09:45:00Z",
            duration: 31,
            boundaries: [0, 600, 610],
            expected: [(0, 15), (900_000, 10), (1_500_000, 5), (1_800_000, 1)]
        ),
        // 09:45:00 10:00:00 10:10:00 10:15:00
        Case(
            "31 minutes over two boundaries, the later listed first",
            zone: "UTC",
            start: "2026-06-10T09:45:00Z",
            duration: 31,
            boundaries: [0, 610, 600],
            expected: [(0, 15), (900_000, 10), (1_500_000, 5), (1_800_000, 1)]
        ),
        // 09:45:00 10:00:00 10:10:00 10:15:00 10:45:00
        Case(
            "61 minutes over two boundaries",
            zone: "UTC",
            start: "2026-06-10T09:45:00Z",
            duration: 61,
            boundaries: [0, 600, 610],
            expected: [(0, 15), (900_000, 10), (1_500_000, 5), (1_800_000, 30), (3_600_000, 1)]
        ),
        // 09:20:00 09:50:00 10:00:00 10:20:00 10:30:00
        Case(
            "unsorted boundaries, 90 minutes",
            zone: "UTC",
            start: "2026-06-10T09:20:00Z",
            duration: 90,
            boundaries: [720, 630, 0, 600],
            expected: [(0, 30), (1_800_000, 10), (2_400_000, 20), (3_600_000, 10), (4_200_000, 20)]
        ),
        // 01:40:00 03:00:00 03:10:00
        Case(
            "clocks go forward at 02:00",
            zone: "America/New_York",
            start: "2026-03-08T06:40:00Z",
            duration: 60,
            boundaries: [0, 120, 180],
            expected: [(0, 20), (1_200_000, 10), (1_800_000, 30)]
        ),
        // 01:50:00
        Case(
            "clocks go forward: the skipped hour holds a boundary",
            zone: "America/New_York",
            start: "2026-03-08T06:50:00Z",
            duration: 20,
            boundaries: [0, 150],
            expected: [(0, 20)]
        ),
        // 01:50:00
        Case(
            "clocks go forward: 03:00 is not cut",
            zone: "America/New_York",
            start: "2026-03-08T06:50:00Z",
            duration: 20,
            boundaries: [0, 180],
            expected: [(0, 20)]
        ),
        // 01:40:00 01:00:00 01:10:00
        Case(
            "clocks go back at 02:00",
            zone: "America/New_York",
            start: "2026-11-01T05:40:00Z",
            duration: 60,
            boundaries: [0, 60, 120],
            expected: [(0, 20), (1_200_000, 10), (1_800_000, 30)]
        ),
        // 01:20:00 01:30:00 01:50:00 01:20:00 01:30:00
        Case(
            "clocks go back: 01:30 comes twice",
            zone: "America/New_York",
            start: "2026-11-01T05:20:00Z",
            duration: 90,
            boundaries: [0, 90],
            expected: [(0, 10), (600_000, 20), (1_800_000, 30), (3_600_000, 10), (4_200_000, 20)]
        ),
        // 23:50:15 00:00:15
        Case(
            "local midnight",
            zone: "America/New_York",
            start: "2026-06-11T03:50:15Z",
            duration: 20,
            boundaries: [0],
            expected: [(0, 10), (600_000, 10)]
        ),
        // 01:50:00 02:30:00 02:50:00
        Case(
            "clocks go forward half an hour at 02:00",
            zone: "Australia/Lord_Howe",
            start: "2026-10-03T15:20:00Z",
            duration: 40,
            boundaries: [0, 120, 150],
            expected: [(0, 10), (600_000, 20), (1_800_000, 10)]
        ),
        // 01:40:00 01:30:00 01:40:00 02:00:00
        Case(
            "clocks go back half an hour at 02:00",
            zone: "Australia/Lord_Howe",
            start: "2026-04-04T14:40:00Z",
            duration: 60,
            boundaries: [0, 90, 120],
            expected: [(0, 20), (1_200_000, 10), (1_800_000, 20), (3_000_000, 10)]
        ),
        // 23:55:00 00:00:00
        Case(
            "local midnight",
            zone: "Australia/Lord_Howe",
            start: "2026-06-10T13:25:00Z",
            duration: 10,
            boundaries: [0],
            expected: [(0, 5), (300_000, 5)]
        )
    ]
}
