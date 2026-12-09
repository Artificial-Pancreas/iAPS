import Foundation
import SwiftDate
import Swinject

protocol CarbsStorage: Sendable {
    func storeCarbs(_ carbs: [CarbsEntry]) async
    func storeMeal(_ entry: CarbsEntry) async
    func syncDate() async -> Date
    func deleteCarbsAndFPUs(at date: Date) async

    func saveRawJSON(_ raw: RawJSON) async throws
}

actor BaseCarbsStorage: CarbsStorage, AppService {
    private let storage: FileStorage
    private let settingsManager: SettingsManager
    private let appCoordinator: AppCoordinator
    private let coreDataStorage = CoreDataStorage()

    /// Last "Carb entry stored" line written, so a repeated store of the same entry is logged once.
    private var lastLoggedCarbEntry: String?

    init(
        storage: FileStorage,
        settingsManager: SettingsManager,
        appCoordinator: AppCoordinator
    ) {
        self.storage = storage
        self.settingsManager = settingsManager
        self.appCoordinator = appCoordinator
    }

    // this is called on app start
    func start() async {
        await resetCache()
    }

    func saveRawJSON(_ raw: RawJSON) async throws {
        try await storage.save(raw: raw, as: OpenAPS.Monitor.carbHistory, decodingInto: [CarbsEntry].self)
        await resetCache()
    }

    private func resetCache() async {
        // newest -> oldest
        let carbs = await storage.retrieve(OpenAPS.Monitor.carbHistory, as: [CarbsEntry].self) ?? []
        appCoordinator.setCarbHistory(carbs)
    }

    /// A user-confirmed meal: the Meals row (+ micronutrients, savedToFile) first, then the carbs file (+ FPU split).
    /// Row first: Home refreshes its meal totals on the carbHistory publish of storeCarbs
    func storeMeal(_ entry: CarbsEntry) async {
        await coreDataStorage.saveMeal([entry], now: entry.createdAt, savedToFile: true)
        await storeCarbs([entry])
    }

    func storeCarbs(_ entries: [CarbsEntry]) async {
        let file = OpenAPS.Monitor.carbHistory
        var uniqEvents: [CarbsEntry] = []

        let entries = entries.map { entry -> CarbsEntry in
            var entry = entry
            entry.createdAt = entry.createdAt.truncatedToSecond
            return entry
        }

        let fat = entries.last?.fat ?? 0
        let protein = entries.last?.protein ?? 0
        let creationDate = entries.last?.createdAt ?? Date.now.truncatedToSecond

        let settings = await settingsManager.settings

        // Fat/protein are stored with the meal below either way; the conversion into future carb
        // equivalents is its own setting (Settings → Fat and Protein).
        if fat > 0 || protein > 0, settings.fatProteinConversion {
            // -------------------------- FPU--------------------------------------
            let interval = settings.minuteInterval // Interval between carbs
            let timeCap = settings.timeCap // Max Duration
            let adjustment = settings.individualAdjustmentFactor
            let delay = settings.delay // Tme before first future carb entry
            let kcal = protein * 4 + fat * 9
            let carbEquivalents = (kcal / 10) * adjustment
            let fpus = carbEquivalents / 10
            // Duration in hours used for extended boluses with Warsaw Method. Here used for total duration of the computed carb equivalents instead, excluding the configurable delay.
            var computedDuration = 0
            switch fpus {
            case ..<2:
                computedDuration = 3
            case 2 ..< 3:
                computedDuration = 4
            case 3 ..< 4:
                computedDuration = 5
            default:
                computedDuration = timeCap
            }
            // Size of each created carb equivalent if 60 minutes interval
            var equivalent: Decimal = carbEquivalents / Decimal(computedDuration)
            // Adjust for interval setting other than 60 minutes
            equivalent /= Decimal(60 / interval)
            // Round to 1 fraction digit
            equivalent = Decimal(round(Double(equivalent * 10)) / 10)
            // Round up to 1 or done to 0 as oref0 only accepts carbs >= 1
            equivalent = equivalent > IAPSconfig.minimumCarbEquivalent ? max(equivalent, 1) : 0
            // Number of equivalents
            var numberOfEquivalents = equivalent > 0 ? carbEquivalents / equivalent : 0
            // Only use delay in first loop
            var firstIndex = true
            // New date for each carb equivalent
            var useDate = entries.last?.actualDate ?? Date()
            // Group and Identify all FPUs together
            // Create an array of all future carb equivalents.
            var futureCarbArray = [CarbsEntry]()
            while carbEquivalents > 0, numberOfEquivalents > 0 {
                if firstIndex {
                    useDate = useDate.addingTimeInterval(.minutes(delay))
                    firstIndex = false
                } else { useDate = useDate.addingTimeInterval(.minutes(interval)) }

                let eachCarbEntry = CarbsEntry(
                    id: UUID().uuidString, createdAt: creationDate, actualDate: useDate,
                    carbs: equivalent, fat: 0, protein: 0, fiber: nil, note: nil,
                    enteredBy: CarbsEntry.manual, isFPU: true
                )
                futureCarbArray.append(eachCarbEntry)
                numberOfEquivalents -= 1
            }
            let now = Date()
            // Save the array
            if carbEquivalents > 0 {
                uniqEvents = await self.storage.appendAndModify(futureCarbArray, to: file, uniqBy: \.id) {
                    $0
                        .filter { $0.createdAt.addingTimeInterval(.hours(24)) > now }
                        .sorted { $0.createdAt > $1.createdAt }
                }
            }
        } // ------------------------- END OF FPU ----------------------------------------
        // Store the actual (normal) carbs
        if let entry = entries.last {
            // uniqEvents = []
            let onlyCarbs = CarbsEntry(
                id: entry.id ?? "",
                createdAt: creationDate,
                actualDate: entry.actualDate ?? entry.createdAt,
                carbs: entry.carbs,
                fat: fat,
                protein: protein, fiber: entry.fiber,
                note: entry.note,
                enteredBy: entry.enteredBy ?? "",
                isFPU: false,
                micronutrient: entry.micronutrient
            )

            let now = Date()
            // If fetched en masse from NS
            if entries.filter({ $0.carbs > 0 }).count > 1 {
                uniqEvents = await self.storage.appendAndModify(entries, to: file, uniqBy: \.createdAt) {
                    $0
                        .filter { $0.createdAt.addingTimeInterval(.hours(24)) > now }
                        .sorted { $0.createdAt > $1.createdAt }
                }
            } else {
                // A noted entry gets its own log line. The oref "Carb entry" line carries only time
                // and grams, so the note, who entered it and the fat/protein of the same meal would
                // otherwise not be in the log. An entry without a note adds nothing and is skipped.
                let note = (onlyCarbs.note ?? "")
                    .components(separatedBy: .newlines).joined(separator: " ")
                    .trimmingCharacters(in: .whitespaces)
                if !note.isEmpty {
                    let when = (onlyCarbs.actualDate ?? creationDate).formatted(.iso8601WithFractionalSeconds)
                    let line = "Carb entry stored \(when), carbs: \(onlyCarbs.carbs), fat: \(fat), protein: \(protein), " +
                        "entered by: \(onlyCarbs.enteredBy ?? ""), note: \(note)"
                    // The Nightscout fetch hands a lone remote entry back every minute. Log it once.
                    if line != lastLoggedCarbEntry {
                        lastLoggedCarbEntry = line
                        debug(.default, line)
                    }
                }
                uniqEvents = await self.storage.appendAndModify([onlyCarbs], to: file, uniqBy: \.id) {
                    $0
                        .filter { $0.createdAt.addingTimeInterval(.hours(24)) > now }
                        .sorted { $0.createdAt > $1.createdAt }
                }
            }
        }

        // newest -> oldest
        appCoordinator.setCarbHistory(uniqEvents)
    }

    func syncDate() -> Date {
        Date().subtractingTimeInterval(.hours(24))
    }

    func deleteCarbsAndFPUs(at date: Date) async {
        let (allValues, deleted) = await storage.delete(file: OpenAPS.Monitor.carbHistory, as: CarbsEntry.self) {
            $0.createdAt == date
        }
        // newest -> oldest
        if let deleted {
            appCoordinator.setCarbHistory(allValues)
            appCoordinator.sendCarbDeleted(deleted)
        }
    }
}
