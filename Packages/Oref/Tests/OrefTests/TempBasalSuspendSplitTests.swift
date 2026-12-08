import Foundation
@testable import OrefCore
import Testing

/// `Oref0.splitAroundSuspends` against `splitAroundSuspends` of oref0's `lib/iob/history.js`, with the
/// suspensions `PumpSuspensions` pairs from the same suspends and resumes.
struct TempBasalSuspendSplitTests {
    /// 2026-06-10T12:00:00Z
    static let now = 1_781_092_800_000.0

    struct Case: CustomTestStringConvertible, Sendable {
        let name: String
        /// start in minutes from `now`, minutes
        let piece: (start: Double, duration: Double?)
        /// minutes from `now`
        let suspends: [Double]
        let resumes: [Double]
        /// milliseconds from `now`, minutes
        let expected: [(offset: Double, duration: Double?)]

        init(_ name: String, piece: (Double, Double?), suspends: [Double], resumes: [Double], expected: [(Double, Double?)]) {
            self.name = name
            self.piece = (start: piece.0, duration: piece.1)
            self.suspends = suspends
            self.resumes = resumes
            self.expected = expected.map { (offset: $0.0, duration: $0.1) }
        }

        var testDescription: String { name }
    }

    @Test(arguments: cases) func partsMatchOref0(_ input: Case) {
        let suspensions = Oref0.PumpSuspensions(
            suspends: input.suspends.map { Self.now + $0 * 60000 },
            resumes: input.resumes.map { Self.now + $0 * 60000 }
        )
        let piece = Oref0.TempBasalPiece(date: Self.now + input.piece.start * 60000, rate: 1.5, duration: input.piece.duration)
        let parts = Oref0.splitAroundSuspends(piece, suspensions, now: Self.now)
        #expect(
            parts == input.expected
                .map { Oref0.TempBasalPiece(date: Self.now + $0.offset, rate: 1.5, duration: $0.duration) }
        )
    }

    /// oref0 does not return from a suspension without length under a piece; here the piece stays whole.
    @Test(arguments: [0, -5] as [Double]) func suspensionNoLongerThanNothingCutsNothing(duration: Double) {
        let piece = Oref0.TempBasalPiece(date: Self.now - 60 * 60000, rate: 1.5, duration: 30)
        let suspensions = Oref0.PumpSuspensions(suspensions: [
            Oref0.PumpSuspension(date: Self.now - 50 * 60000, duration: duration),
            Oref0.PumpSuspension(date: Self.now - 60 * 60000, duration: duration)
        ])
        #expect(Oref0.splitAroundSuspends(piece, suspensions, now: Self.now) == [piece])
    }

    /// oref0's own parts: `splitAroundSuspends` on a copy of the piece, at `now`.
    static let cases: [Case] = [
        Case("no suspensions", piece: (-60, 30), suspends: [], resumes: [], expected: [(-3_600_000, 30)]),
        Case(
            "suspended before: ends before the first resume",
            piece: (-90, 30),
            suspends: [],
            resumes: [-30],
            expected: [(-5_400_000, 0)]
        ),
        Case(
            "suspended before: ends at the first resume",
            piece: (-60, 30),
            suspends: [],
            resumes: [-30],
            expected: [(-1_800_000, 0)]
        ),
        Case(
            "suspended before: over the first resume",
            piece: (-45, 30),
            suspends: [],
            resumes: [-30],
            expected: [(-1_800_000, 15)]
        ),
        Case(
            "suspended before: starts at the first resume",
            piece: (-30, 30),
            suspends: [],
            resumes: [-30],
            expected: [(-1_800_000, 30)]
        ),
        Case(
            "a first resume after a suspend is not a suspension before",
            piece: (-45, 30),
            suspends: [-100],
            resumes: [-30],
            expected: [(-1_800_000, 15)]
        ),
        Case(
            "still suspended: starts after the suspend",
            piece: (-30, 30),
            suspends: [-60],
            resumes: [],
            expected: [(-1_800_000, 0)]
        ),
        Case("still suspended: over the suspend", piece: (-75, 30), suspends: [-60], resumes: [], expected: [(-4_500_000, 15)]),
        Case(
            "still suspended: starts at the suspend",
            piece: (-60, 30),
            suspends: [-60],
            resumes: [],
            expected: [(-3_600_000, 0)]
        ),
        Case(
            "still suspended: ends at the suspend",
            piece: (-90, 30),
            suspends: [-60],
            resumes: [],
            expected: [(-5_400_000, 30)]
        ),
        Case(
            "both: moved to the resume, then cut at the suspend",
            piece: (-60, 30),
            suspends: [-40],
            resumes: [-50],
            expected: [(-3_000_000, 10)]
        ),
        Case(
            "a pair, then still suspended",
            piece: (-60, 30),
            suspends: [-58, -40],
            resumes: [-55],
            expected: [(-3_600_000, 2), (-3_300_000, 15)]
        ),
        Case(
            "suspension in the middle",
            piece: (-60, 30),
            suspends: [-50],
            resumes: [-40],
            expected: [(-3_600_000, 10), (-2_400_000, 10)]
        ),
        Case("suspension over the end", piece: (-60, 30), suspends: [-40], resumes: [-20], expected: [(-3_600_000, 20)]),
        Case("suspension over the start", piece: (-60, 30), suspends: [-70], resumes: [-50], expected: [(-3_000_000, 20)]),
        Case(
            "suspension from the start",
            piece: (-60, 30),
            suspends: [-60],
            resumes: [-50],
            expected: [(-3_600_000, 0), (-3_000_000, 20)]
        ),
        Case("suspension to the end", piece: (-60, 30), suspends: [-40], resumes: [-30], expected: [(-3_600_000, 20)]),
        Case("suspension ends at the start", piece: (-60, 30), suspends: [-70], resumes: [-60], expected: [(-3_600_000, 30)]),
        Case("suspension starts at the end", piece: (-60, 30), suspends: [-30], resumes: [-20], expected: [(-3_600_000, 30)]),
        Case(
            "inside a suspension: emptied where it is",
            piece: (-60, 30),
            suspends: [-70],
            resumes: [-20],
            expected: [(-3_600_000, 0)]
        ),
        Case("exactly a suspension", piece: (-60, 30), suspends: [-60], resumes: [-30], expected: [(-3_600_000, 0)]),
        Case(
            "inside a suspension, a later suspension leaves it",
            piece: (-60, 30),
            suspends: [-70, -10],
            resumes: [-20, -5],
            expected: [(-3_600_000, 0)]
        ),
        Case(
            "over two suspensions",
            piece: (-60, 30),
            suspends: [-55, -40],
            resumes: [-50, -35],
            expected: [(-3_600_000, 5), (-3_000_000, 10), (-2_100_000, 5)]
        ),
        Case(
            "over a repeated suspend",
            piece: (-60, 30),
            suspends: [-55, -45],
            resumes: [-35],
            expected: [(-3_600_000, 5), (-2_700_000, 0), (-2_100_000, 5)]
        ),
        Case(
            "inside a repeated suspend, from its first part into the second",
            piece: (-60, 20),
            suspends: [-70, -50],
            resumes: [-20],
            expected: [(-3_000_000, 0)]
        ),
        Case(
            "inside the first part of a repeated suspend",
            piece: (-65, 10),
            suspends: [-70, -50],
            resumes: [-20],
            expected: [(-3_900_000, 0)]
        ),
        Case(
            "starts in a repeated suspend, ends after it",
            piece: (-60, 30),
            suspends: [-70, -50],
            resumes: [-40],
            expected: [(-3_000_000, 0), (-2_400_000, 10)]
        ),
        Case(
            "suspended before and a suspension",
            piece: (-60, 30),
            suspends: [-45],
            resumes: [-55, -40],
            expected: [(-3_300_000, 10), (-2_400_000, 10)]
        ),
        Case(
            "ends at the end of the suspension it started in",
            piece: (-60, 30),
            suspends: [-70],
            resumes: [-30],
            expected: [(-3_600_000, 0)]
        ),
        Case(
            "a suspend and a resume at the same instant under the piece",
            piece: (-60, 30),
            suspends: [-50],
            resumes: [-50],
            expected: [(-3_600_000, 30)]
        ),
        Case(
            "a resume and the next suspend at the same instant under the piece",
            piece: (-60, 30),
            suspends: [-55, -45],
            resumes: [-45, -40],
            expected: [(-3_600_000, 5), (-2_700_000, 15)]
        ),
        Case(
            "seconds",
            piece: (-60.75, 30.1),
            suspends: [-50.5],
            resumes: [-40.25],
            expected: [(-3_645_000, 10.25), (-2_415_000, 9.6)]
        ),
        Case(
            "an end between milliseconds",
            piece: (-60, 30.333333333333332),
            suspends: [-55],
            resumes: [-40],
            expected: [(-3_600_000, 5), (-2_400_000, 10.333333333333334)]
        ),
        Case(
            "no duration: moved to the first resume",
            piece: (-60, nil),
            suspends: [],
            resumes: [-30],
            expected: [(-1_800_000, nil)]
        ),
        Case(
            "no duration: moved to the end of a suspension",
            piece: (-60, nil),
            suspends: [-70],
            resumes: [-50],
            expected: [(-3_000_000, nil)]
        ),
        Case(
            "still suspended: a piece after now (the zero temp ahead) keeps its length",
            piece: (1, 240),
            suspends: [-8],
            resumes: [],
            expected: [(60000, 240)]
        ),
        Case("still suspended: a piece at now is emptied", piece: (0, 30), suspends: [-8], resumes: [], expected: [(0, 0)]),
        Case("no duration, still suspended", piece: (-30, nil), suspends: [-60], resumes: [], expected: [(-1_800_000, nil)]),
        Case("zero duration", piece: (-60, 0), suspends: [-70], resumes: [-50], expected: [(-3_600_000, 0)]),
        Case("negative duration", piece: (-60, -5), suspends: [-70], resumes: [-50], expected: [(-3_600_000, 0)])
    ]
}
