import Foundation
import OrefCore
import OrefModels

/// Synthetic autosens inputs: the profile and clock of a generated IOB case (`IOBCaseGenerator`) with the
/// settings autosens reads, a pump history of up to a day with meal boluses and runs of SMBs, carb entries
/// and up to 24 h of glucose as the meal cases have them (`MealCaseGenerator`), the trace drifting up or down
/// over the day, sometimes only the last hours of it, and temp targets as the app stores them (newest created
/// first, a cancel marker 1 s before one enacted while another runs, the last 24 h).
///
/// Some cases have what the app does not send, each named where it is made: temp targets overlapping without
/// a cancel marker, out of order or older than 24 h, an empty pump schedule or one with a rate under the
/// minimum, and what the meal cases name.
struct AutosensCaseGenerator {
    let timeZone: TimeZone
    private let iobCases: IOBCaseGenerator

    init(timeZone: TimeZone) {
        self.timeZone = timeZone
        iobCases = IOBCaseGenerator(timeZone: timeZone)
    }

    func make(seed: UInt64) -> AutosensCase {
        var rng = SeededGenerator(seed: seed &+ 0xA5E5_0000_0000)
        let base = iobCases.make(seed: seed)
        var profile = base.profile
        let clock = base.clock

        profile.rewindResetsAutosens = !rng.chance(0.25)
        profile.highTemptargetRaisesSensitivity = rng.chance(0.3)
        if rng.chance(0.2) {
            profile.exerciseMode = true
        }
        // read by meal, not by autosens
        profile.iaps.noCarbs = rng.chance(0.05)
        if rng.chance(0.6) {
            // the editor has no bounds: a minimum above the maximum, and 0, are possible
            let limits = rng.pick([
                (0.7, 1.2), (0.7, 1.2), (0.5, 2), (0.8, 1.2), (0.9, 1.1), (1, 1), (0, 1.2), (0.7, 3), (1.3, 1.2), (0, 0)
            ] as [(Double, Double)])
            profile.autosensMin = limits.0
            profile.autosensMax = limits.1
        }

        let carbs = MealCaseGenerator.carbHistory(&rng, clock: clock)

        var pumpHistory = IOBCaseGenerator.pumpHistory(&rng, clock: clock, spans: [360, 720, 1080, 1440, 1440, 1440, 1500])
        MealCaseGenerator.addMealRecords(&rng, meals: carbs, profile: profile, clock: clock, into: &pumpHistory)
        Self.addSMBRuns(&rng, clock: clock, into: &pumpHistory)
        Self.addRewinds(&rng, clock: clock, into: &pumpHistory)

        var glucose = Self.drifting(
            MealCaseGenerator.glucose(&rng, clock: clock, meals: carbs.map(MealCase.mealTime)),
            by: rng.pick([-4.0, -1.5, -0.5, 0, 0, 0.5, 1.5, 4]),
            clock: clock
        )
        if rng.chance(0.08), glucose.count > 2 {
            // a sensor's LOW (39) among the readings
            let index = Int.random(in: 1 ..< glucose.count, using: &rng)
            let reading = glucose[index]
            glucose[index] = OrefGlucoseRecord(
                date: reading.date, dateString: reading.dateString, sgv: 39, glucose: 39, type: reading.type,
                noise: reading.noise
            )
        }
        if rng.chance(0.12) {
            // a new sensor or install: only the last hours
            let hours = rng.pick([6.0, 8, 10, 14, 20])
            glucose = glucose.filter { Double($0.date) >= (clock.timeIntervalSince1970 - hours * 3600) * 1000 }
        }

        var basalProfile = profile.basalProfile
        if basalProfile.isEmpty || rng.chance(0.15) {
            // the pump's schedule, other than the profile's (autotune's, or none there)
            basalProfile = [
                BasalProfileEntry(start: "00:00:00", minutes: 0, rate: rng.pick("0.5 0.85 1 1.35")),
                BasalProfileEntry(start: "06:00:00", minutes: 360, rate: rng.pick("0.7 1.1 1.6"))
            ]
        }
        if rng.chance(0.02) {
            // not from the app: an empty pump schedule
            basalProfile = []
        } else if rng.chance(0.02) {
            // not from the app: a pump schedule with a rate under the minimum
            basalProfile = [BasalProfileEntry(start: "00:00:00", minutes: 0, rate: dec("0.005"))]
        }

        return AutosensCase(
            profile: profile,
            glucose: glucose,
            pumpHistory: pumpHistory,
            basalProfile: basalProfile,
            carbs: carbs,
            tempTargets: Self.tempTargets(&rng, clock: clock),
            clock: clock
        )
    }

    // MARK: Glucose

    /// The readings with `perHour` mg/dL added per hour of age (positive: falling towards the clock); error
    /// codes left as they are.
    static func drifting(_ readings: [OrefGlucoseRecord], by perHour: Double, clock: Date) -> [OrefGlucoseRecord] {
        guard perHour != 0 else { return readings }
        let now = clock.timeIntervalSince1970 * 1000
        return readings.map { reading in
            guard let value = reading.glucose, value >= 40 else { return reading }
            let hours = (now - Double(reading.date)) / 3_600_000
            let drifted = Int(min(400, max(40, Double(value) + perHour * hours)).rounded())
            return OrefGlucoseRecord(
                date: reading.date, dateString: reading.dateString, sgv: drifted, glucose: drifted, type: reading.type,
                noise: reading.noise
            )
        }
    }

    // MARK: Pump history

    /// Inserted newest first, before the first record older than it.
    private static func insert(_ event: PumpHistoryEvent, into history: inout [PumpHistoryEvent]) {
        let index = history.firstIndex { $0.timestamp < event.timestamp } ?? history.count
        history.insert(event, at: index)
    }

    /// Sometimes runs of SMBs 3 to 5 minutes apart for up to 3 h.
    static func addSMBRuns(_ rng: inout SeededGenerator, clock: Date, into history: inout [PumpHistoryEvent]) {
        guard rng.chance(0.35) else { return }
        var count = 0
        for _ in 0 ..< rng.pick([1, 1, 2, 3]) {
            var age = Double(Int.random(in: 0 ... 1380, using: &rng)) * 60
            let end = max(0, age - Double(Int.random(in: 30 ... 180, using: &rng)) * 60)
            while age > end {
                count += 1
                insert(
                    PumpHistoryEvent(
                        id: "smb-\(count)", type: .bolus, timestamp: clock.addingTimeInterval(-age), isMutable: false,
                        amount: rng.pick("0.05 0.1 0.15 0.3 0.5"), duration: 1, isSMB: true, isExternal: false
                    ),
                    into: &history
                )
                age -= Double(Int.random(in: 180 ... 300, using: &rng))
            }
        }
    }

    /// Sometimes a rewind (a reservoir or site change) with its prime: within the day, as the newest record,
    /// or a few minutes ahead of the clock.
    static func addRewinds(_ rng: inout SeededGenerator, clock: Date, into history: inout [PumpHistoryEvent]) {
        func event(_ type: EventType, _ age: Double, _ id: String) -> PumpHistoryEvent {
            PumpHistoryEvent(id: id, type: type, timestamp: clock.addingTimeInterval(-age), isMutable: false)
        }
        if rng.chance(0.15) {
            let age = Double(Int.random(in: 600 ... 86000, using: &rng))
            insert(event(.rewind, age, "rewind-day"), into: &history)
            insert(event(.prime, age - Double(Int.random(in: 20 ... 300, using: &rng)), "prime-day"), into: &history)
        }
        if rng.chance(0.06) {
            // the newest record, whatever is ahead of it
            history.insert(event(.rewind, Double(Int.random(in: 0 ... 300, using: &rng)), "rewind-newest"), at: 0)
        }
        if rng.chance(0.03) {
            insert(event(.rewind, -Double(Int.random(in: 1 ... 300, using: &rng)), "rewind-ahead"), into: &history)
        }
    }

    // MARK: Temp targets

    /// Temp targets newest created first, as stored.
    static func tempTargets(_ rng: inout SeededGenerator, clock: Date) -> [TempTarget] {
        var entries: [TempTarget] = []
        func id() -> String {
            "target-\(entries.count)"
        }

        for _ in 0 ..< rng.pick([0, 0, 1, 1, 2, 3, 4, 6]) {
            // minutes before the clock it was enacted (negative: ahead of it)
            let age: Double = switch Int.random(in: 0 ..< 20, using: &rng) {
            case 0: -Double(Int.random(in: 1 ... 120, using: &rng))
            // not from the app: storage keeps 24 h
            case 1: Double(Int.random(in: 1441 ... 1700, using: &rng))
            case 2,
                 3,
                 4: Double(Int.random(in: 0 ... 120, using: &rng))
            default: Double.random(in: 0 ..< 1440, using: &rng)
            }
            let start = clock.addingTimeInterval(-age * 60)
            let minutes = rng.pick("15 30 45 60 60 90 120 180 240 480 0.5 37.5")
            let target = rng.pick("80 90 100 100.5 101 110 120 120 130 140 160 180 200")
            if rng.chance(0.06) {
                // from Nightscout: a temp target without targets
                entries.append(AutosensCase.tempTarget(nil, at: start, minutes: minutes, id: id()))
            } else if rng.chance(0.12) {
                entries
                    .append(AutosensCase.tempTarget(nil, at: start, minutes: minutes, id: id(), top: target + 20, bottom: target))
            } else {
                entries.append(AutosensCase.tempTarget(target, at: start, minutes: minutes, id: id()))
            }
            if rng.chance(0.25) {
                // cancelled before it ended
                let cancelled = start.addingTimeInterval(Double.random(in: 1 ..< max(2, minutes.double * 60), using: &rng))
                entries.append(AutosensCase.cancelMarker(at: cancelled, id: id()))
            }
        }

        // as stored: enacting one while another runs stores a cancel marker 1 s before it
        let byStart = entries.sorted { $0.createdAt < $1.createdAt }
        let keepsOverlaps = rng.chance(0.25)
        if !keepsOverlaps {
            for (index, entry) in byStart.enumerated() where entry.duration > 0 && index > 0 {
                let running = byStart[..<index].contains {
                    $0.duration > 0 && $0.createdAt.addingTimeInterval($0.duration.double * 60) > entry.createdAt
                }
                if running {
                    entries.append(AutosensCase.cancelMarker(at: entry.createdAt.addingTimeInterval(-1), id: id()))
                }
            }
        }

        entries = entries.enumerated()
            .sorted {
                $0.element.createdAt != $1.element.createdAt
                    ? $0.element.createdAt > $1.element.createdAt
                    : $0.offset < $1.offset
            }
            .map(\.element)
        if rng.chance(0.1) {
            // not from the app: out of order
            entries.shuffle(using: &rng)
        }
        return entries
    }
}
