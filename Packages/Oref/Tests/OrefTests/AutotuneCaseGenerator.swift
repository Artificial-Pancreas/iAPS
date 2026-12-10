import Foundation
import OrefCore
import OrefModels

/// Synthetic autotune inputs: the profile, clock and pump history of a generated IOB case (`IOBCaseGenerator`)
/// as the pump profile, a day of pump history with meal and correction boluses and runs of SMBs, carb entries
/// over the day (backdated, fat-and-protein equivalents, under 1 g, near-duplicates: `MealCaseGenerator`) and
/// up to 24 h of glucose readings as the app sends them, with meal rises, unannounced rises, drift, gaps and
/// error codes.
///
/// The previous result is the profile itself (the first run), the pump profile, or one drifted from the pump
/// profile (hourly basals, ISF and carb ratio moved, as autotune leaves them), used by the profile or not.
///
/// Each seed has a scenario (`Scenario`); each round of seven seeds has every scenario once, and the edges
/// and curves of a round take turns, so that a few rounds reach each part of the stage. Some cases have what
/// the app does not send, each named where it is made: a previous result with a basal rate under the minimum
/// or a schedule not starting at midnight, no readings at all, no carb ratio, and what the IOB and meal cases
/// name. Glucose is always thinned as the app thins it, and percent temps are left out. The app always sends
/// both options off; they are switched on here.
struct AutotuneCaseGenerator {
    enum Scenario: CaseIterable {
        /// Meals with and without boluses, over a day.
        case meals
        /// Rises without carb entries, corrected by boluses.
        case unannounced
        /// Correction boluses, few or no carbs, a flat or drifting trace.
        case corrections
        /// A trace drifting all day, no carbs.
        case drift
        /// Only a few readings, or a few hours of them.
        case sparse
        /// The insulin curve tuned, over a few hours of readings (each tried curve is a whole run again).
        case curve
        /// Limits, options and inputs the stage fails on.
        case edges
    }

    let timeZone: TimeZone
    private let iobCases: IOBCaseGenerator

    init(timeZone: TimeZone) {
        self.timeZone = timeZone
        iobCases = IOBCaseGenerator(timeZone: timeZone)
    }

    /// Seed `n` has scenario `n % 7`; seeds `7k ..< 7k + 7` (round `k`) have each scenario once.
    static func scenario(seed: UInt64) -> Scenario {
        Scenario.allCases[Int(seed % UInt64(Scenario.allCases.count))]
    }

    static func round(seed: UInt64) -> Int {
        Int(seed / UInt64(Scenario.allCases.count))
    }

    func make(seed: UInt64) -> AutotuneCase {
        var rng = SeededGenerator(seed: seed &+ 0xA070_0000_0000)
        let scenario = Self.scenario(seed: seed)
        let round = Self.round(seed: seed)
        let base = iobCases.make(seed: seed)
        let clock = base.clock
        var pumpProfile = base.profile

        // a pump schedule of at most 2 U/h: every reading works out the insulin of a 4 h zero temp against it,
        // so a high schedule makes a run take seconds
        let highest = pumpProfile.basalProfile.map(\.rate.double).max() ?? 0
        if highest > 2 {
            pumpProfile.basalProfile = pumpProfile.basalProfile.map {
                let rate = max(0.05, ($0.rate.double * 2 / highest / 0.05).rounded() * 0.05)
                return BasalProfileEntry(start: $0.start, minutes: $0.minutes, rate: rate.decimal)
            }
        }
        // the curve scenario: a few hours of readings with insulin in them (every insulin end time and peak
        // tried runs the categorisation again), an end time with neighbours to try, a peak mostly not custom
        let curveHours = rng.pick([2.0, 2.5, 3])
        if scenario == .curve {
            pumpProfile.dia = rng.pick([6, 7, 8])
            pumpProfile.useCustomPeakTime = rng.chance(0.3)
        }
        pumpProfile.autotuneISFAdjustmentFraction = rng.pick([1, 1, 0.5, 0.75, 0])
        pumpProfile.min5mCarbImpact = rng.pick([8, 8, 3, 12])
        pumpProfile.autosensMin = 0.7
        pumpProfile.autosensMax = 1.2
        if scenario == .edges || rng.chance(0.3) {
            // the editor has no bounds: a minimum above the maximum, and 0, are possible
            let limits = rng.pick([
                (0.5, 2), (0.8, 1.2), (0.9, 1.1), (1, 1), (0, 1.2), (0.7, 3), (1.3, 1.2), (0.7, 0)
            ] as [(Double, Double)])
            pumpProfile.autosensMin = limits.0
            pumpProfile.autosensMax = limits.1
        }

        // the previous result, and whether the loop's profile is made with it
        var previous = pumpProfile
        var profile = pumpProfile
        switch Int.random(in: 0 ..< 10, using: &rng) {
        case 0,
             1:
            // the first run: the profile itself
            break
        case 2:
            previous.createdAt = clock.addingTimeInterval(-86400)
        case 3:
            // stored, but autotune is not in use (a run from the autotune screen)
            previous = Self.drifted(&rng, from: pumpProfile, clock: clock)
        default:
            previous = Self.drifted(&rng, from: pumpProfile, clock: clock)
            profile = AutotuneCase.profile(pumpProfile, withAutotune: previous, onlyBasals: rng.chance(0.3))
            if scenario != .curve, rng.chance(0.1) {
                // the profile of a run that tuned the curve
                previous.useCustomPeakTime = true
                previous.dia = max(5, pumpProfile.dia + rng.pick([-1.0, 1]))
            }
        }

        // percent temps are left out: not from the app, and a rate of 150 read as U/h makes the run take seconds
        var pumpHistory = IOBCaseGenerator.pumpHistory(&rng, clock: clock, spans: [1440, 1440, 1440, 1500, 720])
            .filter { $0.temp != .percent }
        var carbs: [CarbsEntry] = []
        var rises: [Date] = []
        switch scenario {
        case .curve:
            rises = (0 ..< rng.pick([1, 2]))
                .map { _ in clock.addingTimeInterval(-Double.random(in: 1800 ... curveHours * 3600, using: &rng)) }
            if rng.chance(0.5) {
                carbs = Self.meals(&rng, clock: clock, count: 1)
            }
        case .edges,
             .meals:
            carbs = Self.meals(&rng, clock: clock)
            if rng.chance(0.4) {
                carbs = Self.newestCreatedFirst(carbs + MealCaseGenerator.carbHistory(&rng, clock: clock))
            }
        case .unannounced:
            rises = (0 ..< rng.pick([2, 3, 4]))
                .map { _ in clock.addingTimeInterval(-Double.random(in: 1800 ... 84000, using: &rng)) }
            if rng.chance(0.3) {
                carbs = MealCaseGenerator.carbHistory(&rng, clock: clock)
            }
        case .corrections:
            if rng.chance(0.4) {
                carbs = Self.meals(&rng, clock: clock, count: 1)
            }
        case .drift,
             .sparse:
            if rng.chance(0.3) {
                carbs = Self.meals(&rng, clock: clock)
            }
        }
        MealCaseGenerator.addMealRecords(&rng, meals: carbs, profile: pumpProfile, clock: clock, into: &pumpHistory)
        AutosensCaseGenerator.addSMBRuns(&rng, clock: clock, into: &pumpHistory)
        let corrections = switch scenario {
        case .corrections,
             .unannounced: rng.pick([3, 5, 8])
        case .curve: rises.count
        default: rng.pick([0, 0, 1, 2])
        }
        Self.addCorrections(&rng, count: corrections, after: rises, clock: clock, into: &pumpHistory)

        var glucose = MealCaseGenerator.glucose(&rng, clock: clock, meals: carbs.map(MealCase.mealTime) + rises)
        switch scenario {
        case .corrections,
             .drift:
            glucose = AutosensCaseGenerator.drifting(glucose, by: rng.pick([-4.0, -2, -1, 1, 2, 4]), clock: clock)
        case .sparse:
            let keep = rng.pick([0, 3, 5, 6, 9, 14, 30, 60, 100])
            glucose = Array(glucose.prefix(keep))
        case .curve:
            glucose = glucose.filter { Double($0.date) >= (clock.timeIntervalSince1970 - curveHours * 3600) * 1000 }
            pumpHistory = pumpHistory.filter { $0.timestamp >= clock.addingTimeInterval(-(curveHours + 6) * 3600) }
        default:
            break
        }
        glucose = Self.thinned(glucose)
        if rng.chance(0.08), glucose.count > 10 {
            // a sensor's LOW (39) among the readings
            let index = Int.random(in: 1 ..< glucose.count, using: &rng)
            let reading = glucose[index]
            glucose[index] = MealCase.reading(
                at: Date(timeIntervalSince1970: Double(reading.date) / 1000), glucose: 39, type: reading.type ?? "sgv"
            )
        }

        var input = AutotuneCase(
            profile: profile,
            pumpProfile: pumpProfile,
            pumpHistory: pumpHistory,
            glucose: glucose,
            carbs: carbs,
            categorizeUamAsBasal: rng.chance(scenario == .edges ? 0.4 : 0.1),
            tuneInsulinCurve: scenario == .curve,
            previousAutotuneResult: previous,
            clock: clock
        )
        if scenario == .curve {
            // only exponential curves are tuned
            let curve: InsulinCurve = round % 4 == 3 ? .bilinear : pumpProfile.curve == .bilinear ? .rapidActing : pumpProfile
                .curve
            input.pumpProfile.curve = curve
        }
        if scenario == .sparse, round % 4 == 2 {
            // not from the app: no carb ratio in either profile
            input.profile.carbRatio = 0
            input.pumpProfile.carbRatio = 0
        }
        if scenario == .edges {
            // one kind of edge each round, in turn
            switch round % 4 {
            case 0:
                // not from the app: no readings at all (no sensor for a day)
                input.glucose = []
            case 1:
                // not from the app: a previous result with a rate under the minimum
                input.previousAutotuneResult.basalProfile = [BasalProfileEntry(start: "00:00:00", minutes: 0, rate: dec("0.005"))]
                // with a carb ratio, so that the run gets that far
                input.pumpProfile.carbRatio = max(input.pumpProfile.carbRatio, 5)
            case 2:
                // not from the app: a previous schedule not starting at midnight
                input.previousAutotuneResult.basalProfile = [BasalProfileEntry(start: "01:00:00", minutes: 60, rate: 1)]
            default:
                // a loop profile with an hour of 0 U/h (a pump schedule allowing it, autotune not in use)
                var schedule = input.profile.basalProfile
                if !schedule.isEmpty {
                    let index = Int.random(in: 0 ..< schedule.count, using: &rng)
                    schedule[index] = BasalProfileEntry(start: schedule[index].start, minutes: schedule[index].minutes, rate: 0)
                    input.profile.basalProfile = schedule
                }
            }
        }
        return input
    }

    /// The newest reading, then each at least 4.5 minutes older than the last kept, as the app sends them.
    static func thinned(_ glucose: [OrefGlucoseRecord]) -> [OrefGlucoseRecord] {
        var kept: [OrefGlucoseRecord] = []
        for reading in glucose where kept.last.map({ $0.date - reading.date >= 270_000 }) ?? true {
            kept.append(reading)
        }
        return kept
    }

    // MARK: Previous result

    /// A previous result: the pump profile with the basal schedule made hourly and each hour moved by up to
    /// 30%, the first ISF and the carb ratio moved as well, created a day before.
    static func drifted(_ rng: inout SeededGenerator, from pumpProfile: Profile, clock: Date) -> Profile {
        var previous = pumpProfile
        previous.createdAt = clock.addingTimeInterval(-86400)
        let schedule = pumpProfile.basalProfile.sorted { $0.minutes < $1.minutes }
        if !schedule.isEmpty, rng.chance(0.85) {
            var factor = Double.random(in: 0.8 ... 1.2, using: &rng)
            previous.basalProfile = (0 ..< 24).map { hour in
                let rate = (schedule.last { $0.minutes <= hour * 60 } ?? schedule[0]).rate.double
                factor = min(1.3, max(0.7, factor + Double.random(in: -0.05 ... 0.05, using: &rng)))
                let tuned = max(0.01, (rate * factor * 1000).rounded() / 1000)
                return BasalProfileEntry(start: ProfileCaseGenerator.start(hour * 60), minutes: hour * 60, rate: tuned.decimal)
            }
        }
        var sensitivities = pumpProfile.isfProfile.sensitivities
        if let first = sensitivities.first {
            let sens = (first.sensitivity.double * Double.random(in: 0.75 ... 1.35, using: &rng) * 1000).rounded() / 1000
            sensitivities[0] = InsulinSensitivityEntry(sensitivity: sens.decimal, offset: first.offset, start: first.start)
            previous.sens = sens
        }
        previous.isfProfile = InsulinSensitivities(
            units: pumpProfile.isfProfile.units,
            userPreferredUnits: pumpProfile.isfProfile.userPreferredUnits,
            sensitivities: sensitivities
        )
        previous.carbRatio = (pumpProfile.carbRatio * Double.random(in: 0.7 ... 1.4, using: &rng) * 1000).rounded() / 1000
        return previous
    }

    // MARK: Carbs

    /// Newest created first; those of one instant in the order given.
    static func newestCreatedFirst(_ entries: [CarbsEntry]) -> [CarbsEntry] {
        entries.enumerated()
            .sorted {
                $0.element.createdAt != $1.element.createdAt ? $0.element.createdAt > $1.element.createdAt : $0.offset < $1
                    .offset }
            .map(\.element)
    }

    /// Meals over the day as stored, newest created first: some entered late with the time eaten, some
    /// with fat-and-protein equivalents after them, rarely one of a gram.
    static func meals(_ rng: inout SeededGenerator, clock: Date, count: Int? = nil) -> [CarbsEntry] {
        var entries: [CarbsEntry] = []
        func id() -> String {
            "meal-\(entries.count)"
        }
        for _ in 0 ..< (count ?? rng.pick([1, 2, 3, 3, 4, 5])) {
            let eaten = clock.addingTimeInterval(-Double(Int.random(in: 20 ... 1430, using: &rng)) * 60)
            let createdAt = min(clock, eaten.addingTimeInterval(rng.pick([0, 0, 0, 60, 900, 2400])))
            let grams: Decimal = rng.chance(0.08) ? rng.pick("0.5 1 2") : rng.pick("10 15 20 30 40 45 60 75 90")
            let meal = MealCase.carbs(grams, at: eaten, createdAt: createdAt, id: id())
            entries.append(meal)
            if rng.chance(0.2) {
                for index in 0 ..< rng.pick([2, 3, 4]) {
                    let at = eaten.addingTimeInterval(Double(90 + 60 * index) * 60)
                    entries.append(MealCase.carbs(rng.pick("2 5 8"), at: at, createdAt: createdAt, id: id(), isFPU: true))
                }
            }
        }
        return newestCreatedFirst(entries)
    }

    // MARK: Insulin

    /// Boluses of 1 to 4 U: 20 to 60 minutes after each rise, else anywhere in the day.
    static func addCorrections(
        _ rng: inout SeededGenerator,
        count: Int,
        after rises: [Date],
        clock: Date,
        into history: inout [PumpHistoryEvent]
    ) {
        for index in 0 ..< count {
            let at: Date = index < rises.count
                ? rises[index].addingTimeInterval(Double(Int.random(in: 20 ... 60, using: &rng)) * 60)
                : clock.addingTimeInterval(-Double(Int.random(in: 30 ... 1400, using: &rng)) * 60)
            guard at < clock else { continue }
            let event = PumpHistoryEvent(
                id: "correction-\(index)", type: .bolus, timestamp: at, isMutable: false,
                amount: rng.pick("1 1.5 2 3 4"), duration: 1, isSMB: false, isExternal: false
            )
            let position = history.firstIndex { $0.timestamp < event.timestamp } ?? history.count
            history.insert(event, at: position)
        }
    }
}
