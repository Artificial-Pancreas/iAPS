import Foundation
import OrefCore
import OrefModels

/// Synthetic meal inputs: the profile, pump history and clock of a generated IOB case (`IOBCaseGenerator`),
/// meal boluses, the pump's basal schedule, carb entries as the app stores them (newest created first: meals,
/// backdated, ahead of the clock, older than 6 h, fat-and-protein equivalents, repeated) and up to 24 h of
/// glucose readings thinned as the app thins them (`FrequentGlucoseFiltering`, 4.5 minutes).
///
/// Some cases have what the app does not send, each named where it is made: readings under 2 minutes apart or
/// out of order, bolus-wizard and journal carb records, an empty pump schedule, a carb ratio under 0.1.
struct MealCaseGenerator {
    let timeZone: TimeZone
    private let iobCases: IOBCaseGenerator

    init(timeZone: TimeZone) {
        self.timeZone = timeZone
        iobCases = IOBCaseGenerator(timeZone: timeZone)
    }

    func make(seed: UInt64) -> MealCase {
        var rng = SeededGenerator(seed: seed &+ 0x3EA1_0000_0000)
        let base = iobCases.make(seed: seed)
        var profile = base.profile
        let clock = base.clock

        profile.iaps.noCarbs = rng.chance(0.05)
        if rng.chance(0.01) {
            // not from the app (its editor's ratios are 3 to 150); the generated profile has a few as well
            profile.carbRatio = rng.pick([0, 0.05])
        }

        let carbs = Self.carbHistory(&rng, clock: clock)
        var temporaryCarbs: CarbsEntry?
        if rng.chance(0.15) {
            let eaten: Date? = rng.chance(0.1) ? nil : clock.addingTimeInterval(-rng.pick([0, 0, 0, 120, 900, -600]))
            temporaryCarbs = MealCase.carbs(rng.pick("0 0.5 1 15 40 60"), at: eaten, createdAt: clock, id: "temporary")
        } else if rng.chance(0.03), let stored = carbs.randomElement(using: &rng) {
            // the same meal as a stored one
            temporaryCarbs = stored
        }

        let meals = (carbs + [temporaryCarbs].compactMap { $0 }).map(MealCase.mealTime)
        let glucose = Self.glucose(&rng, clock: clock, meals: meals)

        var pumpHistory = base.pumpHistory
        Self.addMealRecords(&rng, meals: carbs, profile: profile, clock: clock, into: &pumpHistory)

        var basalProfile = profile.basalProfile
        if basalProfile.isEmpty || rng.chance(0.15) {
            // the pump's schedule, other than the profile's (autotune's, or none there)
            basalProfile = [
                BasalProfileEntry(start: "00:00:00", minutes: 0, rate: rng.pick("0.5 0.85 1 1.35")),
                BasalProfileEntry(start: "06:00:00", minutes: 360, rate: rng.pick("0.7 1.1 1.6"))
            ]
        }
        if rng.chance(0.02) {
            // not from the app: the wrapper rejects an empty one
            basalProfile = []
        }

        return MealCase(
            profile: profile,
            pumpHistory: pumpHistory,
            basalProfile: basalProfile,
            carbs: carbs,
            glucose: glucose,
            temporaryCarbs: temporaryCarbs,
            clock: clock
        )
    }

    // MARK: Carbs

    /// Stored carb entries, newest created first.
    static func carbHistory(_ rng: inout SeededGenerator, clock: Date) -> [CarbsEntry] {
        var entries: [CarbsEntry] = []
        func id() -> String {
            "carbs-\(entries.count)"
        }

        for _ in 0 ..< rng.pick([0, 0, 1, 1, 1, 2, 2, 3, 4, 6, 8]) {
            // minutes before the clock the meal was eaten (negative: ahead of it)
            let age: Double = switch Int.random(in: 0 ..< 24, using: &rng) {
            case 0: 0
            // the window's edge: left out, and a millisecond inside it
            case 1: 360
            case 2: 360 - 1.0 / 60000
            case 3,
                 4: -Double(Int.random(in: 1 ... 180, using: &rng)) - Double.random(in: 0 ..< 1, using: &rng)
            case 5,
                 6: Double.random(in: 361 ..< 1400, using: &rng)
            default: Double.random(in: 0 ..< 360, using: &rng)
            }
            let eaten = clock.addingTimeInterval(-age * 60)
            // entered when eaten or later, never after the clock
            let entered = min(clock, eaten.addingTimeInterval(rng.pick([0, 0, 0, 2, 60, 600, 1800])))
            let createdAt = eaten > clock ? clock.addingTimeInterval(-Double(Int.random(in: 0 ... 600, using: &rng))) : entered
            let withoutActualDate = rng.chance(0.08)
            let meal = MealCase.carbs(
                rng.pick("0 0.5 0.9 1 1.5 5 10 12.5 20 25 30 45 60 75 100 150"),
                at: withoutActualDate ? nil : eaten,
                createdAt: withoutActualDate ? eaten : createdAt,
                id: id()
            )
            entries.append(meal)

            if rng.chance(0.2) {
                // fat and protein as carb equivalents: after a delay, one every interval, created with the meal
                let delay = rng.pick([60.0, 90, 120])
                let interval = rng.pick([30.0, 60])
                let equivalent = rng.pick("1 1.5 2.3 5 7.7 10")
                for index in 0 ..< rng.pick([1, 2, 3, 4, 6, 8]) {
                    let at = eaten.addingTimeInterval((delay + Double(index) * interval) * 60)
                    entries.append(MealCase.carbs(equivalent, at: at, createdAt: meal.createdAt, id: id(), isFPU: true))
                }
            }
        }

        if !entries.isEmpty {
            if rng.chance(0.08) {
                // an entry repeated
                let index = Int.random(in: 0 ..< entries.count, using: &rng)
                entries.insert(entries[index], at: Int.random(in: 0 ... entries.count, using: &rng))
            }
            if rng.chance(0.12) {
                // another meal under 2 s from one, another amount
                let other = rng.pick(entries)
                let at = MealCase.mealTime(other).addingTimeInterval(Double(Int.random(in: -1999 ... 1999, using: &rng)) / 1000)
                entries.append(MealCase.carbs(rng.pick("4 15 33"), at: at, createdAt: min(clock, at), id: id()))
            }
            if rng.chance(0.05) {
                // another meal of the same instant, another amount
                let other = rng.pick(entries)
                entries
                    .append(
                        MealCase
                            .carbs(rng.pick("2 8 21"), at: MealCase.mealTime(other), createdAt: other.createdAt, id: id())
                    )
            }
            if rng.chance(0.05) {
                // another meal exactly 2 s from one: both count
                let other = rng.pick(entries)
                let at = MealCase.mealTime(other).addingTimeInterval(rng.chance(0.5) ? 2 : -2)
                entries.append(MealCase.carbs(rng.pick("3 9"), at: at, createdAt: min(clock, at), id: id()))
            }
        }

        // as stored: newest created first; the same instant in the order made
        entries = entries.enumerated()
            .sorted {
                $0.element.createdAt != $1.element.createdAt ? $0.element.createdAt > $1.element.createdAt : $0.offset < $1
                    .offset }
            .map(\.element)
        if rng.chance(0.1) {
            // out of order
            entries.shuffle(using: &rng)
        }
        return entries
    }

    // MARK: Pump history

    /// Boluses at meal times; rarely the carb records the app never stores (bolus wizard, journal).
    static func addMealRecords(
        _ rng: inout SeededGenerator,
        meals: [CarbsEntry],
        profile: Profile,
        clock: Date,
        into history: inout [PumpHistoryEvent]
    ) {
        var count = 0
        func add(_ type: EventType, at date: Date, amount: Decimal? = nil, carbInput: Int? = nil) {
            count += 1
            let event = PumpHistoryEvent(
                id: "meal-\(type.rawValue)-\(count)",
                type: type,
                timestamp: date,
                isMutable: false,
                amount: amount,
                duration: amount.map { _ in 1 },
                carbInput: carbInput,
                isSMB: type == .bolus ? false : nil,
                isExternal: type == .bolus ? false : nil
            )
            // newest first; before the first record older than it
            let index = history.firstIndex { $0.timestamp < event.timestamp } ?? history.count
            history.insert(event, at: index)
        }

        let ratio = profile.carbRatio > 0 ? profile.carbRatio : 10
        for meal in meals where !(meal.isFPU ?? false) && meal.carbs >= 1 && rng.chance(0.5) {
            let at = MealCase.mealTime(meal).addingTimeInterval(rng.pick([-120, 0, 0, 30]))
            guard at <= clock else { continue }
            let units = min(10, (meal.carbs.double / ratio * 20).rounded() / 20)
            add(.bolus, at: at, amount: Decimal(string: String(format: "%.2f", units))!)
        }
        if rng.chance(0.04), let bolus = history.filter({ $0.type == .bolus }).randomElement(using: &rng) {
            // not from the app: a bolus wizard record, counted with a bolus under 2 s from it
            add(
                .bolusWizard,
                at: bolus.timestamp.addingTimeInterval(rng.pick([0, 0, 1, -1, 3])),
                carbInput: rng.pick([0, 15, 30])
            )
        }
        if rng.chance(0.03) {
            // not from the app: a journal carb record
            let at = clock.addingTimeInterval(-Double(Int.random(in: 0 ... 8 * 3600, using: &rng)))
            add(.journalCarbs, at: at, carbInput: rng.pick([0, 20, 35]))
        }
    }

    // MARK: Glucose

    /// Readings newest first over up to 24 h, thinned to 4.5 minutes as the app sends them.
    static func glucose(_ rng: inout SeededGenerator, clock: Date, meals: [Date]) -> [OrefGlucoseRecord] {
        // seconds before the clock of the newest reading
        let newest: Double = switch Int.random(in: 0 ..< 20, using: &rng) {
        case 0: 0
        // older than the app's limit of 12 minutes: from a bolus screen, or not from the app
        case 1: Double.random(in: 720 ... 3600, using: &rng)
        // ahead of the clock: a CGM clock running fast
        case 2: -Double.random(in: 1 ... 240, using: &rng)
        case 3,
             4,
             5: Double.random(in: 300 ... 720, using: &rng)
        default: Double.random(in: 0 ..< 300, using: &rng)
        }
        // seconds of history: a day, or a new sensor or install
        let span = rng.chance(0.08) ? 60 * rng.pick([5.0, 10, 15, 20, 30, 60, 120]) : 24 * 3600 - newest - 1
        enum Spacing { case fiveMinutes, oneMinute, irregular }
        let spacing = rng.pick([Spacing.fiveMinutes, .fiveMinutes, .fiveMinutes, .oneMinute, .irregular])
        // a sensor change: hours without readings, from that many seconds before the clock on
        var longGap: (start: Double, length: Double)? = rng.chance(0.06)
            ? (Double(Int.random(in: 1 ... 18, using: &rng) * 3600), Double(Int.random(in: 4 ... 6, using: &rng) * 3600))
            : nil

        // the trace: a level, a slow wave, a rise after each meal, noise
        let level = Double(Int.random(in: 70 ... 200, using: &rng))
        let wave = Double.random(in: 0 ... 40, using: &rng)
        let period = Double.random(in: 3 ... 9, using: &rng) * 3600
        let phase = Double.random(in: 0 ..< 2 * .pi, using: &rng)
        let rise = Double.random(in: 0 ... 90, using: &rng)
        let mealAges = meals.map { clock.timeIntervalSince($0) }
        func value(_ age: Double, _ rng: inout SeededGenerator) -> Int {
            var value = level + wave * sin(2 * .pi * age / period + phase) + Double.random(in: -3 ... 3, using: &rng)
            for mealAge in mealAges where mealAge > age {
                let x = (mealAge - age) / 2700
                value += rise * x * exp(1 - x)
            }
            return Int(min(400, max(40, value)).rounded())
        }

        var ages: [Double] = []
        var age = newest
        while age <= newest + span {
            ages.append(age)
            var step: Double = switch spacing {
            case .fiveMinutes: 300 + Double(Int.random(in: -15 ... 15, using: &rng))
            case .oneMinute: 60 + Double(Int.random(in: -3 ... 3, using: &rng))
            case .irregular: Double(Int.random(in: 240 ... 560, using: &rng))
            }
            if rng.chance(0.01) {
                // missed readings
                step += Double(Int.random(in: 300 ... 3600, using: &rng))
            }
            if let gap = longGap, age >= gap.start {
                step += gap.length
                longGap = nil
            }
            age += step + Double.random(in: 0 ..< 1, using: &rng)
        }

        var readings = ages.map { age in
            var type = "sgv"
            var glucose = value(age, &rng)
            if rng.chance(0.02) {
                // a fingerstick or a calibration, close to the trace
                type = rng.pick(["Manual", "cal"])
                glucose += Int.random(in: -10 ... 10, using: &rng)
            }
            return (age: age, glucose: glucose, type: type)
        }
        if rng.chance(0.05), readings.count > 2 {
            // an error code among the readings (the app passes them through)
            readings[Int.random(in: 1 ..< readings.count, using: &rng)].glucose = rng.pick([38, 5, 0, 12, 39])
        }
        if rng.chance(0.05), !readings.isEmpty {
            // the newest reading an error code; with a low one after it
            readings[0].glucose = rng.pick([38, 5, 0, 0, 12, 39])
            if rng.chance(0.6), readings.count > 1 {
                readings[1].glucose = Int.random(in: 40 ... 70, using: &rng)
            }
        }

        // as the app thins them: the newest, then each at least 4.5 minutes older than the last kept;
        // not from the app: one-minute readings left as they are
        if !(spacing == .oneMinute && rng.chance(0.15)) {
            var kept: [(age: Double, glucose: Int, type: String)] = []
            for reading in readings where kept.last.map({ reading.age - $0.age >= 270 }) ?? true {
                kept.append(reading)
            }
            readings = kept
        }
        if rng.chance(0.03), readings.count > 3 {
            // not from the app: two readings out of order
            let index = Int.random(in: 1 ..< readings.count - 1, using: &rng)
            readings.swapAt(index, index + 1)
        }
        if rng.chance(0.03), readings.count > 3 {
            // not from the app: a reading under 2 minutes from the one before it
            let index = Int.random(in: 1 ..< readings.count, using: &rng)
            let reading = readings[index]
            readings.insert(
                (age: reading.age - Double(Int.random(in: 20 ... 110, using: &rng)), glucose: reading.glucose + 2, type: "sgv"),
                at: index
            )
        }

        let noise: Int? = rng.chance(0.2) ? 1 : nil
        return readings
            .map { MealCase.reading(at: clock.addingTimeInterval(-$0.age), glucose: $0.glucose, type: $0.type, noise: noise) }
    }
}
