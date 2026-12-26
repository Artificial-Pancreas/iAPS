import Combine
import Foundation
import HealthKit
import LoopKit
import LoopKitUI
import Swinject
import UIKit

protocol HealthKitManager {
    /// Check all needed permissions
    /// Return false if one or more permissions are deny or not choosen
    var areAllowAllPermissions: Bool { get }
    /// Check availability to save data of BG type to Health store
    func checkAvailabilitySaveBG() -> Bool
    /// Requests user to give permissions on using HealthKit
    func requestPermission(completion: ((Bool, Error?) -> Void)?)
    /// Save blood glucose to Health store (dublicate of bg will ignore)
    func saveIfNeeded(bloodGlucose: [BloodGlucose])
    /// Save carbs to Health store (dublicate of bg will ignore)
    func saveIfNeeded(carbs: [CarbsEntry])
    /// Save Insulin to Health store
    func saveIfNeeded(pumpEvents events: [PumpHistoryEvent])
    /// Delete glucose with syncID
    func deleteGlucose(syncID: String)
    /// delete carbs with syncID
    func deleteCarbs(date: Date)
    /// delete insulin with syncID
    func deleteInsulin(syncID: String)
    /// Requests READ access to sleep and workouts, for the opt-in "Log sleep and workouts" setting
    func requestSleepAndWorkoutReadPermission(completion: ((Bool, Error?) -> Void)?)
}

final class BaseHealthKitManager: HealthKitManager, Injectable {
    private enum Config {
        // unwraped HKObjects
        static var readPermissions: Set<HKSampleType> {
            Set([healthBGObject].compactMap { $0 }) }

        static var writePermissions: Set<HKSampleType> {
            Set([healthBGObject, healthCarbObject, healthInsulinObject].compactMap { $0 }) }

        // link to object in HealthKit
        static let healthBGObject = HKObjectType.quantityType(forIdentifier: .bloodGlucose)
        static let healthCarbObject = HKObjectType.quantityType(forIdentifier: .dietaryCarbohydrates)
        static let healthInsulinObject = HKObjectType.quantityType(forIdentifier: .insulinDelivery)

        // Meta-data key of iAPS data in HealthStore
        static let freeAPSMetaKey = "From iAPS"
    }

    @Injected() private var glucoseStorage: GlucoseStorage!
    @Injected() private var healthKitStore: HKHealthStore!
    @Injected() private var settingsManager: SettingsManager!
    @Injected() private var broadcaster: Broadcaster!
    @Injected() var carbsStorage: CarbsStorage!

    private let processQueue = DispatchQueue(label: "BaseHealthKitManager.processQueue")
    private var lifetime = Lifetime()
    /// Only read and written on `processQueue`: a sleep/workout log run is in progress.
    private var activityLogRunning = false

    var isAvailableOnCurrentDevice: Bool {
        HKHealthStore.isHealthDataAvailable()
    }

    var areAllowAllPermissions: Bool {
        Set(Config.readPermissions.map { healthKitStore.authorizationStatus(for: $0) })
            .intersection([.notDetermined])
            .isEmpty &&
            Set(Config.writePermissions.map { healthKitStore.authorizationStatus(for: $0) })
            .intersection([.sharingDenied, .notDetermined])
            .isEmpty
    }

    init(resolver: Resolver) {
        injectServices(resolver)
        guard isAvailableOnCurrentDevice,
              Config.healthBGObject != nil else { return }

        broadcaster.register(CarbsObserver.self, observer: self)
        broadcaster.register(PumpHistoryObserver.self, observer: self)
        broadcaster.register(NewGlucoseObserver.self, observer: self)

        // Opt-in sleep/workout logging. Health data is locked while the phone is locked, so it is
        // read when the app comes to the foreground, not on a timer or in the background.
        Foundation.NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                self?.logSleepAndWorkoutsIfNeeded()
            }
            .store(in: &lifetime)
        // This service can be created after the launch's own didBecomeActive has been posted, so
        // also check once now if the app is already in the foreground.
        DispatchQueue.main.async { [weak self] in
            guard UIApplication.shared.applicationState == .active else { return }
            self?.logSleepAndWorkoutsIfNeeded()
        }

        debug(.service, "HealthKitManager did create")
    }

    func checkAvailabilitySave(objectTypeToHealthStore: HKObjectType) -> Bool {
        healthKitStore.authorizationStatus(for: objectTypeToHealthStore) == .sharingAuthorized
    }

    func checkAvailabilitySaveBG() -> Bool {
        Config.healthBGObject.map { checkAvailabilitySave(objectTypeToHealthStore: $0) } ?? false
    }

    func requestPermission(completion: ((Bool, Error?) -> Void)? = nil) {
        guard isAvailableOnCurrentDevice else {
            completion?(false, HKError.notAvailableOnCurrentDevice)
            return
        }
        guard Config.readPermissions.isNotEmpty, Config.writePermissions.isNotEmpty else {
            completion?(false, HKError.dataNotAvailable)
            return
        }

        healthKitStore.requestAuthorization(toShare: Config.writePermissions, read: Config.readPermissions) { status, error in
            completion?(status, error)
        }
    }

    func saveIfNeeded(bloodGlucose: [BloodGlucose]) {
        guard settingsManager.settings.useAppleHealth,
              let sampleType = Config.healthBGObject,
              checkAvailabilitySave(objectTypeToHealthStore: sampleType),
              bloodGlucose.isNotEmpty
        else { return }

        func save(samples: [HKSample]) {
            let sampleIDs = samples.compactMap(\.syncIdentifier)
            let samplesToSave = bloodGlucose
                .filter { !sampleIDs.contains($0.id) }
                .map {
                    HKQuantitySample(
                        type: sampleType,
                        quantity: HKQuantity(unit: .milligramsPerDeciliter, doubleValue: Double($0.glucose ?? 0)),
                        start: $0.dateString,
                        end: $0.dateString,
                        metadata: [
                            HKMetadataKeyExternalUUID: $0.id,
                            HKMetadataKeySyncIdentifier: $0.id,
                            HKMetadataKeySyncVersion: 1,
                            Config.freeAPSMetaKey: true
                        ]
                    )
                }
            healthKitStore.save(samplesToSave) { (success: Bool, error: Error?) -> Void in
                if !success, let error = error {
                    debug(.service, "Failed to store blood glucose in HealthKit Store! Error: " + error.localizedDescription)
                }
            }
        }

        loadSamplesFromHealth(sampleType: sampleType, withIDs: bloodGlucose.map(\.id))
            .receive(on: processQueue)
            .sink(receiveValue: save)
            .store(in: &lifetime)
    }

    func saveIfNeeded(carbs: [CarbsEntry]) {
        guard settingsManager.settings.useAppleHealth,
              let sampleType = Config.healthCarbObject,
              checkAvailabilitySave(objectTypeToHealthStore: sampleType),
              carbs.isNotEmpty
        else { return }

        let carbsWithId = carbs.filter { c in
            guard c.id != nil else { return false }
            return true
        }

        func save(samples: [HKSample]) {
            let sampleIDs = samples.compactMap(\.syncIdentifier)
            let sampleDates = samples.map(\.startDate)
            let samplesToSave = carbsWithId
                .filter { !sampleIDs.contains($0.id ?? "") } // id existing in AH
                .filter { !sampleDates.contains($0.actualDate ?? $0.createdAt) } // not id but exactly the same datetime
                .map {
                    HKQuantitySample(
                        type: sampleType,
                        quantity: HKQuantity(unit: .gram(), doubleValue: Double($0.carbs)),
                        start: $0.actualDate ?? $0.createdAt,
                        end: $0.actualDate ?? $0.createdAt,
                        metadata: [
                            HKMetadataKeyExternalUUID: "\($0.createdAt)",
                            HKMetadataKeySyncIdentifier: $0.id ?? "_id",
                            HKMetadataKeySyncVersion: 1,
                            Config.freeAPSMetaKey: true
                        ]
                    )
                }

            healthKitStore.save(samplesToSave) { (success: Bool, error: Error?) -> Void in
                if !success, let error = error {
                    debug(.service, "Failed to store carb entry in HealthKit Store! Error: " + error.localizedDescription)
                }
            }
        }

        loadSamplesFromHealth(sampleType: sampleType)
            .receive(on: processQueue)
            .sink(receiveValue: save)
            .store(in: &lifetime)
    }

    func saveIfNeeded(pumpEvents events: [PumpHistoryEvent]) {
        guard settingsManager.settings.useAppleHealth,
              let sampleType = Config.healthInsulinObject,
              checkAvailabilitySave(objectTypeToHealthStore: sampleType),
              events.isNotEmpty
        else { return }

        func delete(syncIds: [String]?) {
            syncIds?.forEach { syncID in
                let predicate = HKQuery.predicateForObjects(
                    withMetadataKey: HKMetadataKeySyncIdentifier,
                    operatorType: .equalTo,
                    value: syncID
                )

                self.healthKitStore.deleteObjects(of: sampleType, predicate: predicate) { _, _, error in
                    if let error = error {
                        warning(.service, "Cannot delete sample with syncID: \(syncID)", error: error)
                    }
                }
            }
        }

        func save(bolus: [InsulinBolus], basal: [InsulinBasal]) {
            let bolusSamples = bolus
                .map {
                    HKQuantitySample(
                        type: sampleType,
                        quantity: HKQuantity(unit: .internationalUnit(), doubleValue: Double($0.amount)),
                        start: $0.date,
                        end: $0.date,
                        metadata: [
                            HKMetadataKeyInsulinDeliveryReason: NSNumber(2),
                            HKMetadataKeyExternalUUID: NSString(string: $0.id),
                            HKMetadataKeySyncIdentifier: NSString(string: $0.id),
                            HKMetadataKeySyncVersion: 1,
                            Config.freeAPSMetaKey: true
                        ]
                    )
                }

            let basalSamples = basal
                .map {
                    HKQuantitySample(
                        type: sampleType,
                        quantity: HKQuantity(unit: .internationalUnit(), doubleValue: Double($0.amount)),
                        start: $0.startDelivery,
                        end: $0.endDelivery,
                        metadata: [
                            HKMetadataKeyInsulinDeliveryReason: NSNumber(1),
                            HKMetadataKeyExternalUUID: NSString(string: $0.id),
                            HKMetadataKeySyncIdentifier: NSString(string: $0.id),
                            HKMetadataKeySyncVersion: 1,
                            Config.freeAPSMetaKey: true
                        ]
                    )
                }

            healthKitStore.save(bolusSamples + basalSamples) { (success: Bool, error: Error?) -> Void in
                if !success, let error = error {
                    debug(.service, "Failed to store insulin entry in HealthKit Store! Error: " + error.localizedDescription)
                }
            }
        }
        // delete existing event in HK where the amount is not the last value in the pumphistory
        loadSamplesFromHealth(sampleType: sampleType, withIDs: events.map(\.id))
            .receive(on: processQueue)
            .compactMap { samples -> [String] in
                let sampleIDs = samples.compactMap(\.syncIdentifier)
                let bolusToDelete = events
                    .filter { $0.type == .bolus && sampleIDs.contains($0.id) }
                    .compactMap { event -> String? in
                        guard let amount = event.amount else { return nil }
                        guard let sampleAmount = samples.first(where: { $0.syncIdentifier == event.id }) as? HKQuantitySample
                        else { return nil }
                        if Double(amount) != sampleAmount.quantity.doubleValue(for: .internationalUnit()) {
                            return sampleAmount.syncIdentifier
                        } else { return nil }
                    }
                return bolusToDelete
            }
            .sink(receiveValue: delete)
            .store(in: &lifetime)

        loadSamplesFromHealth(sampleType: sampleType, withIDs: events.map(\.id))
            .receive(on: processQueue)
            .compactMap { samples -> ([InsulinBolus], [InsulinBasal]) in
                let sampleIDs = samples.compactMap(\.syncIdentifier)
                let bolus = events
                    .filter { $0.type == .bolus && !sampleIDs.contains($0.id) }
                    .compactMap { event -> InsulinBolus? in
                        guard let amount = event.amount else { return nil }
                        return InsulinBolus(id: event.id, amount: amount, date: event.timestamp)
                    }
                let basalEvents = events
                    .filter { $0.type == .tempBasal && !sampleIDs.contains($0.id) }
                    .sorted(by: { $0.timestamp < $1.timestamp })
                let basal = basalEvents.enumerated()
                    .compactMap { item -> InsulinBasal? in
                        let nextElementEventIndex = item.offset + 1
                        guard basalEvents.count > nextElementEventIndex else { return nil }

                        var minimalDose = self.settingsManager.preferences.bolusIncrement
                        if (minimalDose != 0.05) || (minimalDose != 0.025) {
                            minimalDose = Decimal(0.05)
                        }

                        let nextBasalEvent = basalEvents[nextElementEventIndex]
                        let secondsOfCurrentBasal = nextBasalEvent.timestamp.timeIntervalSince(item.element.timestamp)
                        let amount = Decimal(secondsOfCurrentBasal / 3600) * (item.element.rate ?? 0)
                        let incrementsRaw = amount / minimalDose

                        var amountRounded: Decimal
                        if incrementsRaw >= 1 {
                            let incrementsRounded = floor(Double(incrementsRaw))
                            amountRounded = Decimal(round(incrementsRounded * Double(minimalDose) * 100_000.0) / 100_000.0)
                        } else {
                            amountRounded = 0
                        }

                        let id = String(item.element.id.dropFirst())
                        guard amountRounded > 0,
                              id != ""
                        else { return nil }

                        return InsulinBasal(
                            id: id,
                            amount: amountRounded,
                            startDelivery: item.element.timestamp,
                            endDelivery: nextBasalEvent.timestamp
                        )
                    }
                return (bolus, basal)
            }
            .sink(receiveValue: save)
            .store(in: &lifetime)
    }

    /// Try to load samples from Health store
    private func loadSamplesFromHealth(
        sampleType: HKQuantityType
    ) -> Future<[HKSample], Never> {
        Future { promise in
            let query = HKSampleQuery(
                sampleType: sampleType,
                predicate: nil,
                limit: 100,
                sortDescriptors: nil
            ) { _, results, _ in
                promise(.success((results as? [HKQuantitySample]) ?? []))
            }
            self.healthKitStore.execute(query)
        }
    }

    /// Try to load samples from Health store with id and do some work
    private func loadSamplesFromHealth(
        sampleType: HKQuantityType,
        withIDs ids: [String]
    ) -> Future<[HKSample], Never> {
        Future { promise in
            let predicate = HKQuery.predicateForObjects(
                withMetadataKey: HKMetadataKeySyncIdentifier,
                allowedValues: ids
            )

            let query = HKSampleQuery(
                sampleType: sampleType,
                predicate: predicate,
                limit: 100,
                sortDescriptors: nil
            ) { _, results, _ in
                promise(.success((results as? [HKQuantitySample]) ?? []))
            }
            self.healthKitStore.execute(query)
        }
    }

    func deleteGlucose(syncID: String) {
        guard settingsManager.settings.useAppleHealth,
              let sampleType = Config.healthBGObject,
              checkAvailabilitySave(objectTypeToHealthStore: sampleType)
        else { return }

        processQueue.async {
            let predicate = HKQuery.predicateForObjects(
                withMetadataKey: HKMetadataKeySyncIdentifier,
                operatorType: .equalTo,
                value: syncID
            )

            self.healthKitStore.deleteObjects(of: sampleType, predicate: predicate) { success, int, error in
                if let error = error {
                    warning(.service, "Cannot delete sample with syncID: \(syncID)", error: error)
                } else if success {
                    debug(.service, "\(int) glucose entries deleted from Health Store", printToConsole: true)
                }
            }
        }
    }

    // - MARK Carbs function

    func deleteCarbs(date: Date) {
        guard settingsManager.settings.useAppleHealth,
              let sampleType = Config.healthCarbObject,
              checkAvailabilitySave(objectTypeToHealthStore: sampleType)
        else { return }

        let predicate = HKQuery.predicateForObjects(
            withMetadataKey: HKMetadataKeyExternalUUID,
            operatorType: .equalTo,
            value: "\(date)"
        )

        healthKitStore.deleteObjects(of: sampleType, predicate: predicate) { success, int, error in
            if let error = error {
                warning(.service, "Cannot delete sample with date: \(date)", error: error)
            } else if success {
                debug(.service, "\(int) carb entries with date: \(date) deleted from Health Store", printToConsole: true)
            }
        }
    }

    // - MARK Insulin function

    func deleteInsulin(syncID: String) {
        guard settingsManager.settings.useAppleHealth,
              let sampleType = Config.healthInsulinObject,
              checkAvailabilitySave(objectTypeToHealthStore: sampleType)
        else { return }

        processQueue.async {
            let predicate = HKQuery.predicateForObjects(
                withMetadataKey: HKMetadataKeySyncIdentifier,
                operatorType: .equalTo,
                value: syncID
            )

            self.healthKitStore.deleteObjects(of: sampleType, predicate: predicate) { success, int, error in
                if let error = error {
                    warning(.service, "Cannot delete sample with syncID: \(syncID)", error: error)
                } else if success {
                    debug(.service, "\(int) insulin entries with ID: \(syncID) deleted from Health Store", printToConsole: true)
                }
            }
        }
    }
}

// MARK: - Sleep and workouts from Apple Health into the app log

/// Opt-in (`logHealthSleepWorkouts`), read only. Sleep periods and workouts are written to the app
/// log so that log analysis can tell an overnight rise or a post-exercise drop apart from a settings
/// problem. Nothing is written to Health, nothing is stored besides three dates, nothing affects dosing.
private enum ActivityLog {
    static let lastRunKey = "BaseHealthKitManager.activityLog.lastRun"
    static let lastSleepEndKey = "BaseHealthKitManager.activityLog.lastLoggedSleepEnd"
    static let lastWorkoutEndKey = "BaseHealthKitManager.activityLog.lastLoggedWorkoutEnd"

    /// At most one run per this interval
    static let minimumInterval: TimeInterval = 30 * 60
    /// Look-back when nothing has been logged yet
    static let firstRunLookback: TimeInterval = 24 * 60 * 60
    /// Never look back further than this, however old the high-water marks are
    static let maximumLookback: TimeInterval = 72 * 60 * 60
    /// Sleep is queried from this much before its high-water mark, so a period is assembled whole
    static let sleepAssemblyMargin: TimeInterval = 12 * 60 * 60
    /// Asleep intervals closer together than this belong to one sleep period
    static let sleepMergeGap: TimeInterval = 30 * 60
    /// A period that ended more recently than this may still be syncing from the watch
    static let sleepSettleTime: TimeInterval = 60 * 60
    /// Shorter periods (total asleep) are not logged
    static let minimumAsleep: TimeInterval = 20 * 60

    static let asleepValues: Set<Int> = [
        HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue,
        HKCategoryValueSleepAnalysis.asleepCore.rawValue,
        HKCategoryValueSleepAnalysis.asleepDeep.rawValue,
        HKCategoryValueSleepAnalysis.asleepREM.rawValue
    ]

    /// UTC ISO-8601 without fractional seconds, locale-free (parsed server-side)
    static let dateFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
}

extension BaseHealthKitManager {
    func requestSleepAndWorkoutReadPermission(completion: ((Bool, Error?) -> Void)?) {
        guard isAvailableOnCurrentDevice else {
            completion?(false, HKError.notAvailableOnCurrentDevice)
            return
        }
        // Read only. iOS never tells an app whether read access was granted: a denied read just
        // returns no samples, so there is nothing to check afterwards.
        let readTypes: Set<HKObjectType> = [HKCategoryType(.sleepAnalysis), HKObjectType.workoutType()]
        healthKitStore.requestAuthorization(toShare: nil, read: readTypes) { ok, error in
            completion?(ok, error)
            // The user just turned the setting on, so the app is in the foreground: read now.
            if ok {
                self.logSleepAndWorkoutsIfNeeded()
            }
        }
    }

    /// Safe to call from any thread. All state of this feature lives on `processQueue`.
    private func logSleepAndWorkoutsIfNeeded() {
        processQueue.async {
            guard self.settingsManager.settings.logHealthSleepWorkouts,
                  HKHealthStore.isHealthDataAvailable(),
                  !self.activityLogRunning
            else { return }

            let now = Date()
            let defaults = UserDefaults.standard
            if let lastRun = defaults.object(forKey: ActivityLog.lastRunKey) as? Date,
               now.timeIntervalSince(lastRun) < ActivityLog.minimumInterval
            {
                return
            }
            self.activityLogRunning = true
            defaults.set(now, forKey: ActivityLog.lastRunKey)

            let oldestAllowed = now.addingTimeInterval(-ActivityLog.maximumLookback)
            let firstRunStart = now.addingTimeInterval(-ActivityLog.firstRunLookback)
            let sleepNotBefore = (defaults.object(forKey: ActivityLog.lastSleepEndKey) as? Date) ?? firstRunStart
            let workoutNotBefore = max(
                oldestAllowed,
                (defaults.object(forKey: ActivityLog.lastWorkoutEndKey) as? Date) ?? firstRunStart
            )
            let sleepQueryStart = max(oldestAllowed, sleepNotBefore.addingTimeInterval(-ActivityLog.sleepAssemblyMargin))
            let byStartDate = [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]

            let workoutQuery = HKSampleQuery(
                sampleType: HKObjectType.workoutType(),
                predicate: HKQuery.predicateForSamples(withStart: workoutNotBefore, end: now, options: []),
                limit: HKObjectQueryNoLimit,
                sortDescriptors: byStartDate
            ) { _, results, error in
                self.processQueue.async {
                    if let error = error {
                        debug(.service, "Health activity log: workout query failed: \(error.localizedDescription)")
                    }
                    self.logWorkouts((results as? [HKWorkout]) ?? [], notBefore: workoutNotBefore)
                    self.activityLogRunning = false
                }
            }

            // Sleep first, then workouts: one query at a time, chained through the callbacks.
            let sleepQuery = HKSampleQuery(
                sampleType: HKCategoryType(.sleepAnalysis),
                predicate: HKQuery.predicateForSamples(withStart: sleepQueryStart, end: now, options: []),
                limit: HKObjectQueryNoLimit,
                sortDescriptors: byStartDate
            ) { _, results, error in
                self.processQueue.async {
                    if let error = error {
                        debug(.service, "Health activity log: sleep query failed: \(error.localizedDescription)")
                    }
                    self.logSleep((results as? [HKCategorySample]) ?? [], notBefore: sleepNotBefore, now: now)
                    self.healthKitStore.execute(workoutQuery)
                }
            }
            self.healthKitStore.execute(sleepQuery)
        }
    }

    /// Merges asleep samples into sleep periods and logs each finished period not logged before.
    private func logSleep(_ samples: [HKCategorySample], notBefore: Date, now: Date) {
        // Union of the asleep intervals first: iPhone and watch can both record the same night, and
        // "asleep" minutes must not count an overlap twice.
        var intervals: [(start: Date, end: Date)] = []
        for sample in samples.sorted(by: { $0.startDate < $1.startDate })
            where ActivityLog.asleepValues.contains(sample.value) && sample.endDate > sample.startDate
        {
            if let last = intervals.last, sample.startDate <= last.end {
                if sample.endDate > last.end {
                    intervals[intervals.count - 1].end = sample.endDate
                }
            } else {
                intervals.append((start: sample.startDate, end: sample.endDate))
            }
        }

        // Then intervals separated by less than the merge gap form one period.
        var periods: [(start: Date, end: Date, asleep: TimeInterval)] = []
        for interval in intervals {
            let duration = interval.end.timeIntervalSince(interval.start)
            if let last = periods.last, interval.start.timeIntervalSince(last.end) < ActivityLog.sleepMergeGap {
                periods[periods.count - 1].end = interval.end
                periods[periods.count - 1].asleep += duration
            } else {
                periods.append((start: interval.start, end: interval.end, asleep: duration))
            }
        }

        let settledBefore = now.addingTimeInterval(-ActivityLog.sleepSettleTime)
        var newMark: Date?
        // Periods are disjoint and in start order, so also in end order.
        for period in periods where period.end > notBefore && period.end <= settledBefore {
            guard period.asleep >= ActivityLog.minimumAsleep else { continue }
            let start = ActivityLog.dateFormatter.string(from: period.start)
            let end = ActivityLog.dateFormatter.string(from: period.end)
            debug(.service, "Health sleep: \(start) to \(end), asleep \(Int(period.asleep / 60)) min")
            newMark = period.end
        }
        if let newMark = newMark {
            UserDefaults.standard.set(newMark, forKey: ActivityLog.lastSleepEndKey)
        }
    }

    /// Logs each workout that ended after the last logged one.
    private func logWorkouts(_ workouts: [HKWorkout], notBefore: Date) {
        var newMark: Date?
        for workout in workouts.sorted(by: { $0.endDate < $1.endDate }) where workout.endDate > notBefore {
            let kilocalories = workout.statistics(for: HKQuantityType(.activeEnergyBurned))?
                .sumQuantity()?
                .doubleValue(for: .kilocalorie())
            let energy = kilocalories.flatMap { $0.isFinite ? String(Int($0.rounded())) : nil } ?? "unknown"
            let start = ActivityLog.dateFormatter.string(from: workout.startDate)
            let end = ActivityLog.dateFormatter.string(from: workout.endDate)
            let type = Self.workoutToken(workout.workoutActivityType)
            debug(.service, "Health workout: \(start) to \(end), type: \(type), energy: \(energy)")
            newMark = workout.endDate
        }
        if let newMark = newMark {
            UserDefaults.standard.set(newMark, forKey: ActivityLog.lastWorkoutEndKey)
        }
    }

    /// Stable, locale-free token for the log (parsed server-side). Do not rename existing tokens.
    private static func workoutToken(_ type: HKWorkoutActivityType) -> String {
        switch type {
        case .running: return "running"
        case .walking: return "walking"
        case .cycling: return "cycling"
        case .swimming: return "swimming"
        case .hiking: return "hiking"
        case .functionalStrengthTraining,
             .traditionalStrengthTraining: return "strength_training"
        case .highIntensityIntervalTraining: return "hiit"
        case .yoga: return "yoga"
        case .elliptical: return "elliptical"
        case .rowing: return "rowing"
        case .stairClimbing,
             .stairs: return "stairs"
        case .cardioDance,
             .socialDance: return "dance"
        case .soccer: return "soccer"
        case .tennis: return "tennis"
        case .basketball: return "basketball"
        case .golf: return "golf"
        case .crossCountrySkiing,
             .downhillSkiing,
             .snowboarding: return "skiing"
        case .other: return "other"
        default: return "other_\(type.rawValue)"
        }
    }
}

extension BaseHealthKitManager: PumpHistoryObserver {
    func pumpHistoryDidUpdate(_ events: [PumpHistoryEvent]) {
        processQueue.async {
            self.saveIfNeeded(pumpEvents: events)
        }
    }
}

extension BaseHealthKitManager: NewGlucoseObserver {
    func newGlucoseStored(_ bloodGlucose: [BloodGlucose]) {
        processQueue.async {
            self.saveIfNeeded(bloodGlucose: bloodGlucose)
        }
    }
}

extension BaseHealthKitManager: CarbsObserver {
    func carbsDidUpdate(_ carbs: [CarbsEntry]) {
        processQueue.async {
            self.saveIfNeeded(carbs: carbs)
        }
    }
}

enum HealthKitPermissionRequestStatus {
    case needRequest
    case didRequest
}

enum HKError: Error {
    // HealthKit work only iPhone (not on iPad)
    case notAvailableOnCurrentDevice
    // Some data can be not available on current iOS-device
    case dataNotAvailable
}

private struct InsulinBolus {
    var id: String
    var amount: Decimal
    var date: Date
}

private struct InsulinBasal {
    var id: String
    var amount: Decimal
    var startDelivery: Date
    var endDelivery: Date
}
