import Foundation

/// A `Meals` row as the statistics use it (g).
struct MealPoint: Sendable, Equatable {
    let id: String?
    let actualDate: Date
    let createdAt: Date?
    let carbs: Double
    let fat: Double
    let protein: Double
    let fiber: Double
    /// its `Micronutrient` rows, in the unit stored (`MicroNutrient.unit`), summed by nutrient
    let micronutrients: [MicroNutrient: Double]

    init(
        id: String?,
        actualDate: Date,
        createdAt: Date? = nil,
        carbs: Double,
        fat: Double = 0,
        protein: Double = 0,
        fiber: Double = 0,
        micronutrients: [MicroNutrient: Double] = [:]
    ) {
        self.id = id
        self.actualDate = actualDate
        self.createdAt = createdAt
        self.carbs = carbs
        self.fat = fat
        self.protein = protein
        self.fiber = fiber
        self.micronutrients = micronutrients
    }

    /// Fiber or a micronutrient row: a food from food search or a preset (zero amounts are never stored). A nutrient
    /// it doesn't list is 0 ("not listed").
    var hasNutrientData: Bool {
        fiber > 0 || micronutrients.isNotEmpty
    }

    /// Nutrient data without carbs, fat or protein (a supplement: a vitamin D preset): not a Meals entry
    /// (`MealStatsEngine.clean`), only the Nutrients screen's (`NutrientStatsEngine.nutrientOnly`).
    var isNutrientOnly: Bool {
        carbs <= 0 && fat <= 0 && protein <= 0 && hasNutrientData
    }
}

/// A calendar day of the Meals tab (`MealStatsEngine.period`). Today is "so far".
struct DayMeals: Sendable, Equatable {
    /// the whole calendar day (23, 24 or 25 h)
    let day: DateInterval
    let isToday: Bool
    /// the entries starting in it, oldest -> newest
    let entries: [MealPoint]
    /// g
    let carbs: Double
    let fat: Double
    let protein: Double
    /// g, from the fat and protein with the current factor (`MealStatsEngine.carbEquivalents`)
    let carbEquivalents: Double

    var hasEntries: Bool { entries.isNotEmpty }
    /// In the averages: a complete day (not today) with entries.
    var isAveraged: Bool { !isToday && hasEntries }
}

/// A clock hour of the By-time-of-day chart, by the local hour of the entries, over the averaged days.
struct HourMeals: Sendable, Equatable {
    let hour: Int
    /// g, Σ of the averaged days
    let carbs: Double
    /// g per day: Σ carbs / days with entries, so the 24 hours sum to the headline
    let carbsPerDay: Double
    let entries: Int
    /// "entries on {d} of {N} days": the averaged days with an entry in this hour
    let daysWithEntries: Int
    /// g per entry with carbs; nil without one
    let perEntry: Double?
    /// of the period's carbs, 0...1
    let share: Double
}

/// The Meals tab's headline numbers, over the complete days (today excluded) with entries (D5).
struct MealSummary: Sendable, Equatable {
    /// from the first day's start to the last day's end
    let window: DateInterval
    /// N of "Carb entries on n of N days": the complete days (6 for 7 d)
    let completeDays: Int
    /// n: the complete days with entries
    let daysWithEntries: Int
    /// over those days
    let entries: Int
    /// g, Σ over those days
    let carbs: Double
    /// g per day; nil without a day with entries
    let carbsPerDay: Double?
    let entriesPerDay: Double?
    /// g per entry with carbs; nil without one
    let perEntry: Double?
    let fatPerDay: Double?
    let proteinPerDay: Double?
    let carbEquivalentsPerDay: Double?
    /// any entry in the last 90 days has fat or protein: the fat, protein and equivalent tiles are shown (D6)
    let logsFatOrProtein: Bool
    /// no entry in the period, today included: "No carb entries in this period"
    let isEmpty: Bool

    /// "Carb entries on n of N days"
    var isLimited: Bool { daysWithEntries < completeDays }
}

/// One request's result for the Meals tab.
struct MealPeriod: Sendable, Equatable {
    let summary: MealSummary
    /// oldest -> newest, the last one today
    let days: [DayMeals]
    /// 24, by hour
    let hours: [HourMeals]
    /// "Most carbs": up to `MealStatsEngine.topHourCount` hours with carbs, the most first (ties to the earlier hour)
    let topHours: [HourMeals]
}

/// The meals statistics, as pure functions: no Core Data, no `Date()`, no global calendar.
enum MealStatsEngine {
    /// "Most carbs" shows this many hours.
    static let topHourCount = 3
    /// The fat/protein tiles are shown when an entry of this many days (today included) has fat or protein.
    static let fatOrProteinDays = 90

    /// The entries: `deduplicated`, rows without carbs, fat and protein dropped (a nutrient-only one,
    /// `MealPoint.isNutrientOnly`, is the Nutrients screen's alone). Oldest -> newest.
    static func clean(_ points: [MealPoint]) -> [MealPoint] {
        deduplicated(points).filter { $0.carbs > 0 || $0.fat > 0 || $0.protein > 0 }
    }

    /// Rows with the same non-empty id are one, the one with the earliest `actualDate` (the leftover duplicates of the
    /// old Nightscout save, which dated each copy at its poll). Oldest -> newest.
    static func deduplicated(_ points: [MealPoint]) -> [MealPoint] {
        let sorted = points.sorted {
            ($0.actualDate, $0.createdAt ?? .distantPast, $0.carbs) < ($1.actualDate, $1.createdAt ?? .distantPast, $1.carbs)
        }
        var seen = Set<String>()
        return sorted.filter { point in
            guard let id = point.id, id.isNotEmpty else { return true }
            return seen.insert(id).inserted
        }
    }

    /// g: `(4 × protein + 9 × fat) / 10 × factor`, unrounded (the total `CarbsStorage.storeCarbs` splits into entries;
    /// its per-entry rounding and minimum are left out). 20 g fat and 30 g protein at 0.5 give 15 g.
    static func carbEquivalents(fat: Double, protein: Double, factor: Double) -> Double {
        (4 * Swift.max(protein, 0) + 9 * Swift.max(fat, 0)) / 10 * factor
    }

    /// An entry of the last `fatOrProteinDays` days (up to `now`) has fat or protein (D6). Independent of the period.
    static func logsFatOrProtein(_ points: [MealPoint], now: Date, calendar: Calendar) -> Bool {
        let today = calendar.startOfDay(for: now)
        let start = StatsClock.dayStart(fatOrProteinDays - 1, before: today, calendar: calendar) ?? today
        return points.contains { $0.actualDate >= start && $0.actualDate <= now && ($0.fat > 0 || $0.protein > 0) }
    }

    /// The whole computation of a period: its days (`InsulinStatsEngine.periodDays`), the averages over the complete
    /// days with entries (today joins them at midnight), the hours and the top hours. Entries after `now` are left out.
    /// - Parameters:
    ///   - points: the rows of the period (any order, duplicates included)
    ///   - fatOrProteinLogged: `logsFatOrProtein` of the last 90 days
    ///   - factor: the current `individualAdjustmentFactor`
    static func period(
        _ period: StatsPeriod,
        points: [MealPoint],
        fatOrProteinLogged: Bool,
        factor: Double,
        now: Date,
        calendar: Calendar
    ) -> MealPeriod {
        let dayIntervals = InsulinStatsEngine.periodDays(period, now: now, calendar: calendar)
        let start = dayIntervals.first?.start ?? calendar.startOfDay(for: now)
        let window = DateInterval(start: start, end: Swift.max(start, dayIntervals.last?.end ?? start))
        let today = calendar.startOfDay(for: now)
        let entries = clean(points).filter { $0.actualDate >= window.start && $0.actualDate <= now }

        var index = 0
        let days = dayIntervals.map { day -> DayMeals in
            var inDay: [MealPoint] = []
            while index < entries.count, entries[index].actualDate < day.end {
                if entries[index].actualDate >= day.start {
                    inDay.append(entries[index])
                }
                index += 1
            }
            let fat = inDay.reduce(0) { $0 + $1.fat }
            let protein = inDay.reduce(0) { $0 + $1.protein }
            return DayMeals(
                day: day,
                isToday: day.start == today,
                entries: inDay,
                carbs: inDay.reduce(0) { $0 + $1.carbs },
                fat: fat,
                protein: protein,
                carbEquivalents: inDay.reduce(0) { $0 + carbEquivalents(fat: $1.fat, protein: $1.protein, factor: factor) }
            )
        }

        let averaged = days.filter(\.isAveraged)
        let count = Double(averaged.count)
        let averagedEntries = averaged.flatMap(\.entries)
        let carbs = averaged.reduce(0) { $0 + $1.carbs }
        let withCarbs = averagedEntries.filter { $0.carbs > 0 }.count
        func perDay(_ value: (DayMeals) -> Double) -> Double? {
            averaged.isEmpty ? nil : averaged.reduce(0) { $0 + value($1) } / count
        }

        let summary = MealSummary(
            window: window,
            completeDays: days.filter { !$0.isToday }.count,
            daysWithEntries: averaged.count,
            entries: averagedEntries.count,
            carbs: carbs,
            carbsPerDay: perDay(\.carbs),
            entriesPerDay: perDay { Double($0.entries.count) },
            perEntry: withCarbs > 0 ? carbs / Double(withCarbs) : nil,
            fatPerDay: perDay(\.fat),
            proteinPerDay: perDay(\.protein),
            carbEquivalentsPerDay: perDay(\.carbEquivalents),
            logsFatOrProtein: fatOrProteinLogged,
            isEmpty: entries.isEmpty
        )

        let timeZone = calendar.timeZone
        let hours = (0 ..< 24).map { hour -> HourMeals in
            var hourCarbs = 0.0
            var hourEntries = 0
            var hourWithCarbs = 0
            var hourDays = 0
            for day in averaged {
                let inHour = day.entries.filter { StatsClock.clockHour($0.actualDate, in: timeZone) == hour }
                guard inHour.isNotEmpty else { continue }
                hourDays += 1
                hourEntries += inHour.count
                hourWithCarbs += inHour.filter { $0.carbs > 0 }.count
                hourCarbs += inHour.reduce(0) { $0 + $1.carbs }
            }
            return HourMeals(
                hour: hour,
                carbs: hourCarbs,
                carbsPerDay: averaged.isEmpty ? 0 : hourCarbs / count,
                entries: hourEntries,
                daysWithEntries: hourDays,
                perEntry: hourWithCarbs > 0 ? hourCarbs / Double(hourWithCarbs) : nil,
                share: carbs > 0 ? hourCarbs / carbs : 0
            )
        }
        let topHours = hours
            .filter { $0.carbs > 0 }
            .sorted { $0.carbs > $1.carbs || ($0.carbs == $1.carbs && $0.hour < $1.hour) }
            .prefix(topHourCount)

        return MealPeriod(summary: summary, days: days, hours: hours, topHours: Array(topHours))
    }
}

// MARK: - Backfill

/// A meal found in Nightscout or Apple Health, for the Meals rows only (the statistics): never a carbs entry.
struct MealBackfillEntry: Sendable, Equatable {
    /// the ids a row of it can have, the one a new row gets first
    let ids: [String]
    let date: Date
    var createdAt: Date?
    /// g
    let carbs: Double
    var fat: Double = 0
    var protein: Double = 0
    var fiber: Double = 0
    var note: String?
}

/// A Meals row, as the backfill compares it.
struct MealBackfillRow: Sendable, Equatable {
    let id: String?
    let actualDate: Date?
    let carbs: Double
    var fat: Double = 0
    var protein: Double = 0
    /// `savedToFile`
    var isSaved = true
}

/// What a backfill writes.
struct MealBackfillPlan: Sendable, Equatable {
    /// an unsaved row that is marked saved
    struct Promotion: Sendable, Equatable {
        /// in the rows given
        let row: Int
        /// the entry's, for a row without a date
        let date: Date
    }

    var inserts: [MealBackfillEntry] = []
    var promotions: [Promotion] = []
}

/// What a backfill did.
struct MealBackfillOutcome: Sendable, Equatable {
    /// the meals the source has from the window's start up to now
    let found: Int
    /// the meals added (or marked saved), and the calendar days they are on
    let added: Int
    let days: Int
}

/// The backfill's reads of one source, mapped to meals (the tests fake the reads).
struct MealBackfillReader: Sendable {
    /// the meals of the interval, without carb equivalents; the ids are the Meals rows' (a row of an id: a meal)
    let entries: @Sendable(DateInterval, Set<String>) async throws -> [MealBackfillEntry]

    /// - Parameter page: one page of a query's treatments in the interval (both ends included), newest first
    static func nightscout(
        page: @escaping @Sendable(NightscoutMealQuery, DateInterval) async throws -> [NightscoutMealTreatment]
    ) -> MealBackfillReader {
        MealBackfillReader { interval, knownIDs in
            var treatments: [NightscoutMealTreatment] = []
            for query in NightscoutMealQuery.allCases {
                let pages = await BaseNightscoutManager.fetchTreatmentPages(
                    since: interval.start,
                    until: interval.end,
                    date: { $0.createdAt },
                    key: { $0.pagingKey },
                    page: { try await page(query, $0) },
                    reached: { _ in }
                )
                // nothing of a partial fetch: a meal cut off from its carb equivalents would leave them as meals
                if let error = pages.error {
                    throw error
                }
                treatments += pages.entries
            }
            return MealBackfill.entries(nightscout: treatments, knownIDs: knownIDs)
        }
    }

    static func health(
        samples: @escaping @Sendable(DateInterval) async throws -> [HealthMealSample]
    ) -> MealBackfillReader {
        MealBackfillReader { interval, knownIDs in
            MealBackfill.entries(health: try await samples(interval), knownIDs: knownIDs)
        }
    }
}

/// The meals backfill's rules, as pure functions: which records of a source are meals, and which of those the Meals rows
/// lack.
enum MealBackfill {
    /// The source is read this much past both ends of the window: a meal and its carb equivalents are told apart
    /// together, and they are up to half a day apart (the ones ahead dated in the future).
    static let margin: TimeInterval = .hours(24)
    /// Two entries less than this apart with the same amount are one meal.
    static let sameMoment: TimeInterval = .minutes(1)
    /// g
    static let sameAmount = 0.05

    // MARK: Which rows

    /// The entries the rows lack, dated in the window. An entry is there already when a saved row has one of its ids, or
    /// its moment and amount; an unsaved row of it is marked saved instead of adding one. Entries are matched among
    /// themselves the same way. Rows are never changed otherwise.
    static func plan(_ entries: [MealBackfillEntry], rows: [MealBackfillRow], window: DateInterval) -> MealBackfillPlan {
        var plan = MealBackfillPlan()
        var known = rows
        var byID: [String: [Int]] = [:]
        var byMinute: [Int: [Int]] = [:]
        func index(_ row: MealBackfillRow, at position: Int, ids: [String]) {
            for id in ids where !id.isEmpty {
                byID[id, default: []].append(position)
            }
            if let date = row.actualDate {
                byMinute[minute(date), default: []].append(position)
            }
        }
        for (position, row) in rows.enumerated() {
            index(row, at: position, ids: [row.id].compactMap { $0 })
        }

        for entry in inWindow(entries, window) {
            let sameID = entry.ids.flatMap { byID[$0] ?? [] }
            let around = minute(entry.date)
            let sameMeal = (around - 1 ... around + 1)
                .flatMap { byMinute[$0] ?? [] }
                .filter { isSameMeal(entry, known[$0]) }
            let matches = sameID + sameMeal
            if let row = matches.first(where: { known[$0].isSaved }) ?? matches.first {
                // a later copy of the entry can have another moment
                for id in entry.ids where !id.isEmpty {
                    byID[id, default: []].append(row)
                }
                guard !known[row].isSaved else { continue }
                known[row].isSaved = true
                plan.promotions.append(MealBackfillPlan.Promotion(row: row, date: entry.date))
                continue
            }
            let row = MealBackfillRow(
                id: entry.ids.first,
                actualDate: entry.date,
                carbs: entry.carbs,
                fat: entry.fat,
                protein: entry.protein
            )
            index(row, at: known.count, ids: entry.ids)
            known.append(row)
            plan.inserts.append(entry)
        }
        return plan
    }

    /// The entries with carbs, fat or protein dated in the window (both ends included), oldest -> newest.
    static func inWindow(_ entries: [MealBackfillEntry], _ window: DateInterval) -> [MealBackfillEntry] {
        entries
            .filter { $0.date >= window.start && $0.date <= window.end }
            .filter { $0.carbs > 0 || $0.fat > 0 || $0.protein > 0 }
            .sorted { ($0.date, $0.ids.first ?? "") < ($1.date, $1.ids.first ?? "") }
    }

    private static func minute(_ date: Date) -> Int {
        Int((date.timeIntervalSince1970 / sameMoment).rounded(.down))
    }

    /// The same moment and carbs; without carbs also the same fat and protein.
    private static func isSameMeal(_ entry: MealBackfillEntry, _ row: MealBackfillRow) -> Bool {
        guard let date = row.actualDate, abs(date.timeIntervalSince(entry.date)) < sameMoment else { return false }
        guard abs(row.carbs - entry.carbs) < sameAmount else { return false }
        return entry.carbs > 0
            || (abs(row.fat - entry.fat) < sameAmount && abs(row.protein - entry.protein) < sameAmount)
    }

    // MARK: Which records are meals

    /// A record of a source, before the carb equivalents are taken out.
    struct Candidate: Sendable {
        let entry: MealBackfillEntry
        /// iAPS's created-at: a meal and its carb equivalents share it. nil: a meal of its own
        let group: Date?
        /// has nothing only a meal has (fat, protein, a note, another source than this phone)
        let canBeEquivalent: Bool
    }

    /// Takes out the carb equivalents of fat and protein that iAPS writes as carb entries (`BaseCarbsStorage`): one
    /// created-at for the meal and all of them, one amount, evenly spaced, the first one the delay after the meal, never
    /// only one. In a created-at's group:
    /// - with a sure meal (a known row's id, or not `canBeEquivalent`, or `parents` has the created-at: another
    ///   uploader's meal), every other record is an equivalent
    /// - else the earliest is the meal and the others its equivalents, unless it is one of them itself (a meal without
    ///   carbs has only those): it has their amount, isn't at the created-at, and isn't out of their step
    static func withoutEquivalents(
        _ candidates: [Candidate],
        knownIDs: Set<String>,
        parents: [Date] = []
    ) -> [MealBackfillEntry] {
        func key(_ date: Date) -> Int { Int((date.timeIntervalSince1970 * 1000).rounded()) }
        let parentKeys = Set(parents.map(key))
        var meals = candidates.filter { $0.group == nil }.map(\.entry)
        let groups = Dictionary(grouping: candidates.filter { $0.group != nil }) { key($0.group ?? $0.entry.date) }
        for (groupKey, group) in groups {
            let sure = group.filter { !$0.canBeEquivalent || !knownIDs.isDisjoint(with: $0.entry.ids) }
            // a time read back from the carbs file can be a millisecond or two off
            let hasParent = (groupKey - 2 ... groupKey + 2).contains(where: parentKeys.contains)
            guard sure.isEmpty, !hasParent else {
                meals += sure.map(\.entry)
                continue
            }
            let sorted = group.map(\.entry).sorted { $0.date < $1.date }
            guard let first = sorted.first, let createdAt = group.first?.group else { continue }
            let others = Array(sorted.dropFirst())
            let isEquivalent = others.isNotEmpty
                && others.allSatisfy { abs($0.carbs - first.carbs) < sameAmount }
                && abs(first.date.timeIntervalSince(createdAt)) > sameMoment
                && !(isOneSplit(others) && !isOneSplit(sorted))
            if !isEquivalent {
                meals.append(first)
            }
        }
        return meals
    }

    private static func isOneSplit(_ entries: [MealBackfillEntry]) -> Bool {
        BaseCarbsStorage.isOneSplitShape(entries.map {
            CarbsEntry(
                id: nil, createdAt: $0.date, actualDate: $0.date, carbs: Decimal($0.carbs), fat: nil, protein: nil,
                fiber: nil, note: nil, enteredBy: nil, isFPU: true
            )
        })
    }

    /// Nightscout's treatments as meals, any uploader's. Left out: deleted ones (`isValid` false), marked carb
    /// equivalents (`isFPU`, `fpuID`) and iAPS's unmarked ones (`withoutEquivalents`), and older copies of an edited iAPS
    /// meal (of one uploaded id the newest document stays). A row's id is iAPS's own for its uploads, else Nightscout's,
    /// as the regular download has it.
    static func entries(nightscout treatments: [NightscoutMealTreatment], knownIDs: Set<String>) -> [MealBackfillEntry] {
        var seen = Set<String>()
        let meals = treatments.filter { treatment in
            seen.insert(treatment.pagingKey).inserted
                && treatment.isValid != false
                && treatment.isFPU != true
                && (treatment.fpuID ?? "").isEmpty
                && (treatment.carbs ?? 0) >= 0
        }
        var newest: [String: String] = [:]
        for meal in meals where meal.isFromIAPS {
            guard let uploadedID = meal.uploadedID, uploadedID.isNotEmpty else { continue }
            newest[uploadedID] = Swift.max(newest[uploadedID] ?? "", meal.id ?? "")
        }
        let current = meals.filter { meal in
            guard meal.isFromIAPS, let uploadedID = meal.uploadedID, let id = newest[uploadedID] else { return true }
            return (meal.id ?? "") == id
        }

        let candidates = current.compactMap { meal -> Candidate? in
            guard let date = meal.createdAt else { return nil }
            let isOwn = meal.isFromIAPS
            let ids = (isOwn ? [meal.uploadedID, meal.id] : [meal.id, meal.identifier, meal.uploadedID])
                .compactMap { $0 }
                .filter(\.isNotEmpty)
            let fat = Swift.max(meal.fat ?? 0, 0)
            let protein = Swift.max(meal.protein ?? 0, 0)
            let note = [meal.foodType, meal.notes].compactMap { $0 }.first(where: \.isNotEmpty)
            return Candidate(
                entry: MealBackfillEntry(
                    ids: ids,
                    date: date,
                    createdAt: meal.creationDate,
                    carbs: meal.carbs ?? 0,
                    fat: fat,
                    protein: protein,
                    fiber: Swift.max(meal.fiber ?? 0, 0),
                    note: note
                ),
                group: isOwn ? meal.creationDate : nil,
                // the equivalents are entered by "iAPS", whatever the meal's source
                canBeEquivalent: meal.enteredBy == CarbsEntry.manual && fat == 0 && protein == 0 && note == nil
            )
        }
        let parents = current.filter { !$0.isFromIAPS }.compactMap(\.createdAt)
        return withoutEquivalents(candidates, knownIDs: knownIDs, parents: parents)
    }

    /// iAPS's own Health samples as meals: the carbs, with the fat and protein samples of the same entry. The released
    /// versions write the created-at as the external id, for the meal and its carb equivalents alike
    /// (`withoutEquivalents`), a meal without carbs as 0 g; this one writes the sample's own id there, and no
    /// equivalents.
    static func entries(health samples: [HealthMealSample], knownIDs: Set<String>) -> [MealBackfillEntry] {
        func grams(_ kind: HealthMealSample.Kind) -> [String: HealthMealSample] {
            Dictionary(samples.filter { $0.kind == kind }.map { ($0.entryID, $0) }) { first, _ in first }
        }
        let fats = grams(.fat)
        let proteins = grams(.protein)
        let carbs = samples.filter { $0.kind == .carbs }
        var candidates = carbs.map { sample -> Candidate in
            let fat = fats[sample.entryID]?.grams ?? 0
            let protein = proteins[sample.entryID]?.grams ?? 0
            let createdAt = sample.externalID.flatMap(HealthMealSample.createdAt)
            return Candidate(
                entry: MealBackfillEntry(
                    ids: [sample.entryID],
                    date: sample.date,
                    createdAt: createdAt,
                    carbs: sample.grams,
                    fat: fat,
                    protein: protein
                ),
                group: createdAt,
                canBeEquivalent: fat == 0 && protein == 0 && sample.grams > 0
            )
        }
        let withCarbs = Set(carbs.map(\.entryID))
        for id in Set(fats.keys).union(proteins.keys).subtracting(withCarbs) {
            guard let sample = fats[id] ?? proteins[id] else { continue }
            candidates.append(Candidate(
                entry: MealBackfillEntry(
                    ids: [id],
                    date: sample.date,
                    carbs: 0,
                    fat: fats[id]?.grams ?? 0,
                    protein: proteins[id]?.grams ?? 0
                ),
                group: nil,
                canBeEquivalent: false
            ))
        }
        return withoutEquivalents(candidates, knownIDs: knownIDs)
    }
}
