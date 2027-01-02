import Foundation
import OrefCore
import OrefModels

/// Synthetic IOB inputs: a generated profile (`ProfileCaseGenerator`) and a pump history of the events the app
/// stores (`PumpHistoryStorage.storePumpEvents`), newest first; some with records repeated, out of order or
/// after the clock.
struct IOBCaseGenerator {
    let timeZone: TimeZone
    private let calendar: Calendar
    private let profiles: ProfileCaseGenerator

    init(timeZone: TimeZone) {
        self.timeZone = timeZone
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        self.calendar = calendar
        profiles = ProfileCaseGenerator(timeZone: timeZone)
    }

    func make(seed: UInt64) -> IOBCase {
        var rng = SeededGenerator(seed: seed &+ 0x10B_0000_0000)
        var (profile, clock) = baseProfile(seed: seed)

        // otherwise the generated schedule: also unsorted, repeated offsets, not starting at midnight
        if rng.chance(0.85) {
            profile.basalProfile = basalSchedule(&rng, clock: clock)
        }
        profile.suspendZerosIOB = rng.chance(0.6)
        profile.curve = rng.pick(InsulinCurve.allCases)
        profile.useCustomPeakTime = rng.chance(0.5)
        profile.insulinPeakTime = rng.pick([75, 55, 34, 35, 35.5, 45, 49, 50, 62.5, 90, 100, 101, 119.9, 120, 121])
        profile.dia = rng.pick([3, 3.5, 4, 5, 5.5, 6, 6.5, 7.25, 8, 9, 10])
        // at or below 100 the exercise ratio is autosens_max, or held at it; 0 stands for 160
        profile.halfBasalExerciseTarget = rng.pick([160, 140, 120.5, 110, 101, 100, 100, 99.5, 90, 80, 50, 0])
        if rng.chance(0.5) {
            // 0: no ratio at all in exercise mode
            profile.autosensMax = rng.pick([1.2, 1, 0.7, 0.5, 1.5, 2, 3, 0])
        }
        if rng.chance(0.25) {
            let target: Double = rng.pick([104, 105, 110, 120, 140, 160, 200])
            profile.exerciseMode = true
            profile.temptargetSet = true
            profile.minBG = target
            profile.maxBG = target
        }

        var autosens: Autosens?
        if rng.chance(0.65) {
            autosens = Autosens(
                ratio: rng.pick("0.7 0.75 0.8 0.93 1 1 1.07 1.15 1.2 1.3"),
                newisf: rng.chance(0.5) ? rng.pick("35 48.5 60") : nil,
                timestamp: rng.chance(0.5) ? clock.addingTimeInterval(-600) : nil
            )
        }

        let pumpHistory = Self.pumpHistory(&rng, clock: clock)
        if rng.chance(0.02) {
            // no schedule: `current_basal` is the scheduled rate
            profile.basalProfile = []
        }
        return IOBCase(profile: profile, pumpHistory: pumpHistory, autosens: autosens, clock: clock)
    }

    // MARK: Profile

    /// The profile and clock of the first generated profile case, from `seed` on, that builds one.
    private func baseProfile(seed: UInt64) -> (Profile, Date) {
        for attempt in 0 ..< 64 {
            let input = profiles.make(seed: seed &* 64 &+ UInt64(attempt))
            if let profile = try? input.swiftProfile(timeZone: timeZone) {
                return (profile, input.clock)
            }
        }
        let input = ProfileCase()
        return (try! input.swiftProfile(timeZone: timeZone), input.clock)
    }

    /// 1…6 entries from midnight on, sorted; often with a boundary at or shortly before the clock's minute.
    private func basalSchedule(_ rng: inout SeededGenerator, clock: Date) -> [BasalProfileEntry] {
        let count = rng.pick([1, 1, 2, 2, 3, 3, 4, 5, 6])
        var offsets: Set<Int> = [0]
        if count > 1, rng.chance(0.5) {
            let before = clock.addingTimeInterval(-60 * rng.pick([0, 1, 5, 20, 30, 45, 125]))
            let components = calendar.dateComponents([.hour, .minute], from: before)
            offsets.insert((components.hour ?? 0) * 60 + (components.minute ?? 0))
        }
        while offsets.count < count {
            offsets
                .insert(rng.chance(0.85) ? 30 * Int.random(in: 1 ..< 48, using: &rng) : Int.random(in: 1 ..< 1440, using: &rng))
        }
        return offsets.sorted().map { minutes in
            // 0: under the minimum as entered, the lookup rejects the whole schedule (an override does not lift it)
            let rate = rng.chance(0.1)
                ? rng.pick("0.05 0.025 0.33 1.275 2.5 3.05 0")
                : Decimal(Int.random(in: 2 ... 40, using: &rng)) * dec("0.05")
            return BasalProfileEntry(start: ProfileCaseGenerator.start(minutes), minutes: minutes, rate: rate)
        }
    }

    // MARK: Pump history

    /// Events of one instant; a temp basal is two of them.
    private struct Record {
        let offset: TimeInterval
        var events: [PumpHistoryEvent]
    }

    private struct History {
        let clock: Date
        var records: [Record] = []
        private var count = 0

        init(clock: Date) {
            self.clock = clock
        }

        mutating func nextID() -> String {
            count += 1
            return String(format: "%032x", count)
        }

        /// `offset`: seconds after the clock (negative: before it).
        func date(_ offset: TimeInterval) -> Date {
            clock.addingTimeInterval(offset)
        }

        mutating func bolus(at offset: TimeInterval, amount: Decimal, isSMB: Bool, isExternal: Bool, isMutable: Bool = false) {
            let id = nextID()
            // 0.05 U every 2 seconds
            let minutes = amount.double * 40 / 60
            records.append(Record(offset: offset, events: [PumpHistoryEvent(
                id: id,
                type: .bolus,
                timestamp: date(offset),
                isMutable: isMutable,
                amount: amount,
                duration: Decimal(minutes).rounded(to: 1),
                isSMB: isSMB,
                isExternal: isExternal
            )]))
        }

        /// A finished temp basal carries what it delivered; `durationFirst` is the order the app stores.
        mutating func tempBasal(
            at offset: TimeInterval,
            rate: Decimal,
            minutes: Decimal,
            finished: Bool,
            durationFirst: Bool = true
        ) {
            let id = nextID()
            let duration = PumpHistoryEvent(
                id: id,
                type: .tempBasalDuration,
                timestamp: date(offset),
                isMutable: !finished,
                durationMin: minutes
            )
            let basal = PumpHistoryEvent(
                id: "_" + id,
                type: .tempBasal,
                timestamp: date(offset),
                isMutable: !finished,
                rate: rate,
                deliveredUnits: finished ? (rate * minutes / 60).rounded(to: 2) : nil,
                temp: .absolute
            )
            records.append(Record(offset: offset, events: durationFirst ? [duration, basal] : [basal, duration]))
        }

        mutating func event(_ type: EventType, at offset: TimeInterval, note: String? = nil) {
            let id = nextID()
            records
                .append(Record(
                    offset: offset,
                    events: [PumpHistoryEvent(id: id, type: type, timestamp: date(offset), note: note)]
                ))
        }

        /// Newest first; records of the same instant keep the order they were made in.
        var events: [PumpHistoryEvent] {
            records.enumerated()
                .sorted { $0.element.offset != $1.element.offset ? $0.element.offset > $1.element.offset : $0.offset < $1.offset }
                .flatMap(\.element.events)
        }
    }

    private static let rates = "0 0 0 0.05 0.3 0.5 0.85 1 1.2 1.5 2 2.35 3.5 5"

    /// `spans`: the minutes before the clock the history may start, one picked.
    static func pumpHistory(
        _ rng: inout SeededGenerator,
        clock: Date,
        spans: [Double] = [20, 60, 120, 240, 360, 480, 600]
    ) -> [PumpHistoryEvent] {
        if rng.chance(0.03) { return [] }
        // seconds before the clock the history starts
        let span = 60 * rng.pick(spans)
        var history = History(clock: clock)

        if rng.chance(0.9) { tempBasals(&rng, span: span, into: &history) }
        boluses(&rng, span: span, into: &history)
        if rng.chance(0.45) { suspensions(&rng, span: span, into: &history) }
        if rng.chance(0.12) {
            let at = -Double(Int.random(in: 120 ... Int(span), using: &rng))
            history.event(.rewind, at: at)
            history.event(.prime, at: at + Double(Int.random(in: 20 ... 110, using: &rng)))
        }
        if rng.chance(0.08) {
            history.event(.pumpAlarm, at: -Double(Int.random(in: 1 ... Int(span), using: &rng)), note: "Occlusion")
        }
        if rng.chance(0.15) {
            // records a few minutes ahead of the clock
            for _ in 0 ..< rng.pick([1, 1, 2, 3]) {
                let at = Double(Int.random(in: 1 ... 300, using: &rng))
                switch Int.random(in: 0 ..< 4, using: &rng) {
                case 0:
                    history.bolus(
                        at: at,
                        amount: rng.pick("0.1 1 2.5"),
                        isSMB: rng.chance(0.5),
                        isExternal: false,
                        isMutable: true
                    )
                case 1:
                    history.tempBasal(at: at, rate: rng.pick(rates), minutes: 30, finished: false)
                case 2:
                    history.event(.pumpSuspend, at: at)
                default:
                    history.event(.pumpResume, at: at)
                }
            }
        }
        if rng.chance(0.06) {
            // a temp basal of a negative duration, or of none
            history.tempBasal(
                at: -Double(Int.random(in: 1 ... Int(span), using: &rng)), rate: rng.pick(rates),
                minutes: rng.pick("-5 -30 -0.1 0"),
                finished: true
            )
        }

        var events = history.events
        guard !events.isEmpty else { return events }
        if rng.chance(0.2) {
            // the same records again, as where the 1 h and 24 h histories overlap: next to themselves or anywhere
            for _ in 0 ..< rng.pick([1, 1, 2, 4]) {
                let index = Int.random(in: 0 ..< events.count, using: &rng)
                events.insert(events[index], at: rng.chance(0.5) ? index : Int.random(in: 0 ... events.count, using: &rng))
            }
        }
        if rng.chance(0.05), let index = events.indices.filter({ events[$0].type == .bolus }).randomElement(using: &rng) {
            // a bolus under the id of another, with another amount and time: the first of the two is read
            let event = events[index]
            let other = PumpHistoryEvent(
                id: event.id, type: .bolus,
                timestamp: event.timestamp.addingTimeInterval(-Double(Int.random(in: 0 ... 600, using: &rng))),
                isMutable: event.isMutable, amount: rng.pick("0.3 1.5 4"), duration: event.duration, isSMB: event.isSMB,
                isExternal: event.isExternal
            )
            events.insert(other, at: Int.random(in: 0 ... events.count, using: &rng))
        }
        if rng.chance(0.2) {
            // out of order: a few records moved, or all of them shuffled or oldest first
            switch Int.random(in: 0 ..< 4, using: &rng) {
            case 0: events.shuffle(using: &rng)
            case 1: events.reverse()
            default:
                for _ in 0 ..< rng.pick([1, 1, 2, 3]) {
                    let moved = events.remove(at: Int.random(in: 0 ..< events.count, using: &rng))
                    events.insert(moved, at: Int.random(in: 0 ... events.count, using: &rng))
                }
            }
        }
        if rng.chance(0.1),
           let index = events.indices.filter({ events[$0].type == .tempBasalDuration }).randomElement(using: &rng)
        {
            // a temp basal that lost its duration record
            let lost = events[index]
            events.removeAll { $0.type == .tempBasalDuration && $0.timestamp == lost.timestamp }
        }
        if rng.chance(0.08), let index = events.indices.filter({ events[$0].type == .tempBasal }).randomElement(using: &rng) {
            let event = events[index]
            switch Int.random(in: 0 ..< 4, using: &rng) {
            case 0,
                 1:
                // a percent temp, which the app does not store
                events[index] = PumpHistoryEvent(
                    id: event.id, type: .tempBasal, timestamp: event.timestamp, isMutable: event.isMutable,
                    rate: rng.pick("0 50 100 150"), temp: .percent
                )
            case 2:
                // a temp basal without rate
                events[index] = PumpHistoryEvent(
                    id: event.id, type: .tempBasal, timestamp: event.timestamp, isMutable: event.isMutable, temp: .absolute
                )
            default:
                // a duration record that lost its temp basal
                events.remove(at: index)
            }
        }
        if rng.chance(0.03), let index = events.indices.filter({ events[$0].type == .bolus }).randomElement(using: &rng) {
            // a bolus without amount
            let event = events[index]
            events[index] = PumpHistoryEvent(
                id: event.id, type: .bolus, timestamp: event.timestamp, isMutable: event.isMutable, duration: event.duration,
                isSMB: event.isSMB, isExternal: event.isExternal
            )
        }
        return events
    }

    private static func tempBasals(_ rng: inout SeededGenerator, span: TimeInterval, into history: inout History) {
        var offset = -span
        if rng.chance(0.6) {
            // a running loop: a new 30-minute temp every 5 minutes or so, the one before it cut short
            while offset < 0 {
                let step = Double(Int.random(in: 280 ... 320, using: &rng))
                if rng.chance(0.9) {
                    let running = offset + step >= 0 || rng.chance(0.05)
                    history.tempBasal(
                        at: offset,
                        rate: rng.pick(rates),
                        // the app adds 0.1 min to the time a finished temp ran
                        minutes: running ? 30 : Decimal(step / 60 + 0.1).rounded(to: 1),
                        finished: !running,
                        durationFirst: !rng.chance(0.05)
                    )
                }
                offset += step
            }
        } else {
            // any durations: back to back, overlapping or with gaps
            while offset < 0 {
                let minutes = rng.pick("5 5.1 7.7 10 12.3 15.1 20 29.9 30 30.1 45 60 90 120")
                history.tempBasal(
                    at: offset,
                    rate: rng.pick(rates),
                    minutes: minutes,
                    finished: rng.chance(0.5),
                    durationFirst: !rng.chance(0.05)
                )
                let seconds = minutes.double * 60
                switch Int.random(in: 0 ..< 4, using: &rng) {
                case 0: offset += seconds
                case 1: offset += (seconds * Double.random(in: 0.05 ..< 1, using: &rng)).rounded(.down)
                case 2: offset += seconds + Double(Int.random(in: 1 ... 600, using: &rng))
                default: offset += seconds + Double(Int.random(in: 600 ... 7200, using: &rng))
                }
            }
        }
    }

    private static func boluses(_ rng: inout SeededGenerator, span: TimeInterval, into history: inout History) {
        for _ in 0 ..< rng.pick([0, 1, 1, 2, 3, 5, 8, 12]) {
            // some in the last minutes, down to the clock's own second
            let age = rng.chance(0.15) ? Int.random(in: 0 ... 90, using: &rng) : Int.random(in: 0 ... Int(span), using: &rng)
            if rng.chance(0.5) {
                history.bolus(
                    at: -Double(age),
                    amount: rng.pick("0.05 0.05 0.025 0.075 0.1 0.15 0.2 0.3"),
                    isSMB: true,
                    isExternal: false
                )
            } else {
                history.bolus(
                    at: -Double(age),
                    amount: rng.pick("0 0.05 0.1 0.5 1 1.35 2 2.35 4 7.5 10"),
                    isSMB: false,
                    isExternal: rng.chance(0.2)
                )
            }
        }
    }

    /// Suspends and resumes in turn: starting with either (a resume first: suspended before the history),
    /// ending with either (a suspend last: still suspended), sometimes a suspend repeated before its resume.
    private static func suspensions(_ rng: inout SeededGenerator, span: TimeInterval, into history: inout History) {
        var offset = -Double(Int.random(in: Int(span) / 4 ... Int(span), using: &rng))
        var suspend = !rng.chance(0.3)
        for _ in 0 ..< rng.pick([1, 1, 2, 2, 2, 3, 4, 5]) where offset < 0 {
            history.event(suspend ? .pumpSuspend : .pumpResume, at: offset)
            if suspend, rng.chance(0.2), offset + 600 < 0 {
                offset += Double(Int.random(in: 30 ... 600, using: &rng))
                history.event(.pumpSuspend, at: offset)
            }
            offset +=
                Double(rng.chance(0.3) ? Int.random(in: 20 ... 300, using: &rng) : Int.random(in: 300 ... 5400, using: &rng))
            suspend.toggle()
        }
    }
}

private extension Decimal {
    func rounded(to scale: Int) -> Decimal {
        var value = self
        var result = Decimal()
        NSDecimalRound(&result, &value, scale, .plain)
        return result
    }
}
