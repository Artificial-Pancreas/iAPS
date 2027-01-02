import Foundation
@testable import OrefCore
import Testing

/// `Oref0.PumpSuspensions` against the pairing of suspends and resumes in `calcTempTreatments` of oref0's
/// `lib/iob/history.js`.
struct PumpSuspensionsTests {
    /// 2026-06-10T12:00:00Z
    static let now = 1_781_092_800_000.0

    static func date(_ minutes: Double) -> Double {
        now + minutes * 60000
    }

    struct Case: CustomTestStringConvertible, Sendable {
        let name: String
        /// minutes from `now`, in the order given to oref0
        let suspends: [Double]
        let resumes: [Double]
        /// start in minutes from `now`, minutes
        let suspensions: [(start: Double, duration: Double?)]
        /// minutes from `now`
        let priorEnd: Double?
        let currentStart: Double?

        init(
            _ name: String,
            suspends: [Double],
            resumes: [Double],
            suspensions: [(Double, Double?)],
            priorEnd: Double? = nil,
            currentStart: Double? = nil
        ) {
            self.name = name
            self.suspends = suspends
            self.resumes = resumes
            self.suspensions = suspensions.map { (start: $0.0, duration: $0.1) }
            self.priorEnd = priorEnd
            self.currentStart = currentStart
        }

        var testDescription: String { name }
    }

    @Test(arguments: cases) func pairingMatchesOref0(_ input: Case) {
        let suspensions = Oref0.PumpSuspensions(suspends: input.suspends.map(Self.date), resumes: input.resumes.map(Self.date))
        #expect(suspensions == Oref0.PumpSuspensions(
            suspensions: input.suspensions.map { Oref0.PumpSuspension(date: Self.date($0.start), duration: $0.duration) },
            priorSuspensionEnd: input.priorEnd.map(Self.date),
            currentSuspensionStart: input.currentStart.map(Self.date)
        ))
    }

    static func event(_ kind: Oref0.PumpHistoryRecord.Kind, _ minutes: Double) -> Oref0.PumpHistoryRecord {
        Oref0.PumpHistoryRecord(
            kind: kind,
            id: "\(kind) \(minutes)",
            timestamp: Date(timeIntervalSince1970: date(minutes) / 1000)
        )
    }

    /// The suspends and resumes after now are left out; those at now count.
    @Test func fromPumpHistoryLeavesOutWhatIsAfterNow() {
        let event = Self.event
        let ahead = [event(.pumpResume, 10), event(.pumpSuspend, 5), event(.pumpResume, 0.5)]
        let open = Oref0.PumpSuspensions(
            suspensions: [Oref0.PumpSuspension(date: Self.date(-10), duration: nil)],
            currentSuspensionStart: Self.date(-10)
        )
        #expect(Oref0.PumpSuspensions(pumpHistory: ahead + [event(.pumpSuspend, -10)], now: Self.now) == open)
        #expect(Oref0.PumpSuspensions(pumpHistory: ahead, now: Self.now) == .none)
        #expect(
            Oref0.PumpSuspensions(pumpHistory: [event(.pumpResume, 0), event(.pumpSuspend, -10)], now: Self.now)
                == Oref0.PumpSuspensions(suspensions: [Oref0.PumpSuspension(date: Self.date(-10), duration: 10)])
        )
        #expect(
            Oref0.PumpSuspensions(pumpHistory: [event(.pumpSuspend, 0)], now: Self.now) == Oref0.PumpSuspensions(
                suspensions: [Oref0.PumpSuspension(date: Self.now, duration: nil)], currentSuspensionStart: Self.now
            )
        )
    }

    /// Only the suspends and resumes of the history count, wherever they are in it.
    @Test func fromPumpHistory() {
        let event = Self.event
        let history = [
            event(.pumpSuspend, -10),
            event(.bolus, -20),
            event(.pumpResume, -30),
            event(.tempBasal, -60),
            event(.tempBasalDuration, -60),
            event(.pumpSuspend, -60),
            event(.pumpResume, -100),
            event(.pumpSuspend, -120),
            event(.other, -130),
            event(.pumpResume, -150)
        ]
        #expect(Oref0.PumpSuspensions(pumpHistory: history, now: Self.now) == Oref0.PumpSuspensions(
            suspensions: [
                Oref0.PumpSuspension(date: Self.date(-120), duration: 20),
                Oref0.PumpSuspension(date: Self.date(-60), duration: 30),
                Oref0.PumpSuspension(date: Self.date(-10), duration: nil)
            ],
            priorSuspensionEnd: Self.date(-150),
            currentSuspensionStart: Self.date(-10)
        ))
        #expect(Oref0.PumpSuspensions(pumpHistory: [event(.bolus, -20)], now: Self.now) == .none)
    }

    /// oref0's own pairing: the suspends, their durations and the two flags with their times, as
    /// `calcTempTreatments` holds them after the pairing, at `now`.
    static let cases: [Case] = [
        Case("nothing", suspends: [], resumes: [], suspensions: []),
        Case("plain pair", suspends: [-60], resumes: [-30], suspensions: [(-60, 30)]),
        Case("two pairs", suspends: [-120, -60], resumes: [-100, -30], suspensions: [(-120, 20), (-60, 30)]),
        Case("seconds", suspends: [-60.5], resumes: [-30.25], suspensions: [(-60.5, 30.25)]),
        Case("resume first", suspends: [-60], resumes: [-90, -30], suspensions: [(-60, 30)], priorEnd: -90),
        Case("resume only", suspends: [], resumes: [-90], suspensions: [], priorEnd: -90),
        Case("open suspend", suspends: [-60], resumes: [], suspensions: [(-60, nil)], currentStart: -60),
        Case(
            "pair, then open suspend",
            suspends: [-120, -60],
            resumes: [-100],
            suspensions: [(-120, 20), (-60, nil)],
            currentStart: -60
        ),
        Case(
            "suspend, suspend, resume: the second suspend ends the first",
            suspends: [-60, -45],
            resumes: [-30],
            suspensions: [(-60, 15), (-45, 15)]
        ),
        Case(
            "suspend, suspend: the later one is dropped",
            suspends: [-60, -45],
            resumes: [],
            suspensions: [(-60, nil)],
            currentStart: -60
        ),
        Case(
            "pair, then suspend, suspend",
            suspends: [-120, -60, -45],
            resumes: [-100],
            suspensions: [(-120, 20), (-60, nil)],
            currentStart: -60
        ),
        Case(
            "resume, resume, suspend",
            suspends: [-60],
            resumes: [-90, -75],
            suspensions: [(-60, nil)],
            priorEnd: -90,
            currentStart: -60
        ),
        Case(
            "resume, resume, suspend, resume",
            suspends: [-60],
            resumes: [-90, -75, -30],
            suspensions: [(-60, 30)],
            priorEnd: -90
        ),
        Case("suspend, resume, resume", suspends: [-60], resumes: [-30, -20], suspensions: [(-60, 30)]),
        Case("same-instant suspends are one", suspends: [-60, -60], resumes: [-30], suspensions: [(-60, 30)]),
        Case("same-instant suspends, open", suspends: [-60, -60], resumes: [], suspensions: [(-60, nil)], currentStart: -60),
        Case(
            "three same-instant suspends, then another",
            suspends: [-60, -60, -60, -50],
            resumes: [-30],
            suspensions: [(-60, 10), (-50, 20)]
        ),
        Case("same-instant resumes", suspends: [-60, -20], resumes: [-30, -30, -10], suspensions: [(-60, 30), (-20, 10)]),
        Case("a resume at the suspend's instant: no suspension", suspends: [-60], resumes: [-60], suspensions: []),
        Case(
            "a resume at the suspend's instant, a later resume: still none",
            suspends: [-60],
            resumes: [-60, -30],
            suspensions: []
        ),
        Case("a resume and the next suspend at the same instant", suspends: [-60, -30], resumes: [-30], suspensions: [(-60, 30)]),
        Case(
            "a resume and the next suspend at the same instant, then a resume",
            suspends: [-60, -30],
            resumes: [-30, -10],
            suspensions: [(-60, 30)]
        ),
        Case(
            "a resume and a suspend at the same instant after an earlier resume",
            suspends: [-60],
            resumes: [-90, -60],
            suspensions: [],
            priorEnd: -90
        ),
        Case("same-instant suspends with a resume at that instant", suspends: [-60, -60], resumes: [-60], suspensions: []),
        Case(
            "a suspension of no length, then an open suspend",
            suspends: [-60, -30],
            resumes: [-60],
            suspensions: [(-30, nil)],
            currentStart: -30
        ),
        Case(
            "a suspension of no length between two pairs",
            suspends: [-120, -80, -60],
            resumes: [-100, -80, -30],
            suspensions: [(-120, 20), (-60, 30)]
        ),
        Case("unsorted", suspends: [-120, -60], resumes: [-30, -100], suspensions: [(-120, 20), (-60, 30)]),
        Case(
            "unsorted, newest first",
            suspends: [-10, -60, -120],
            resumes: [-30, -100, -150],
            suspensions: [(-120, 20), (-60, 30), (-10, nil)],
            priorEnd: -150,
            currentStart: -10
        ),
        Case(
            "after now: paired all the same (the pump history's are left out before the pairing)",
            suspends: [-60, 60],
            resumes: [30],
            suspensions: [(-60, 90), (60, nil)],
            currentStart: 60
        )
    ]
}
