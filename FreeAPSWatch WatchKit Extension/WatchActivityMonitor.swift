import CoreMotion
import Foundation
import HealthKit
import WatchConnectivity
import WatchKit

// Heart rate and steps for the watch app, independent of which page is visible.

/// Lives for the app's lifetime; the root view starts it once and refreshes it on each return to the foreground
/// and on its periodic tick. Values are published on the main actor.
///
/// Steps are today's total from this watch's pedometer, which updates every few seconds while walking.
/// Health's daily sum is the fallback when the pedometer is unavailable or not allowed: it moves only when the
/// system writes step samples to Health, which happens in batches minutes apart.
@MainActor final class WatchActivityMonitor: ObservableObject {
    static let shared = WatchActivityMonitor()

    /// the newest sample of this watch, beats per minute; nil until one arrives
    @Published private(set) var heartRate: Int?
    /// today's steps; nil until a source delivers
    @Published private(set) var steps: Int?

    private let healthStore = HKHealthStore()
    private let pedometer = CMPedometer()
    private var isStarted = false
    /// start of the day the step sources count from
    private var day: Date?
    private var pedometerSteps: DayStepCount?
    private var healthSteps: DayStepCount?
    private var healthStepsQuery: HKStatisticsCollectionQuery?
    private var isHealthAuthorizationRequested = false

    private init() {}

    func start() {
        guard !isStarted else { return }
        isStarted = true
        requestHealthAuthorization()
        restartSteps(at: Date())
    }

    /// On a return to the foreground: live updates may have stopped while the app was suspended,
    /// so the step sources restart from the current start of day.
    func refresh(at date: Date = Date()) {
        guard isStarted else { return }
        restartSteps(at: date)
    }

    /// The periodic tick: restarts the step sources once the day has changed.
    func refreshDayIfNeeded(at date: Date) {
        guard isStarted, Calendar.current.startOfDay(for: date) != day else { return }
        restartSteps(at: date)
    }

    private func restartSteps(at date: Date) {
        let day = Calendar.current.startOfDay(for: date)
        self.day = day
        startPedometer(from: day, to: date)
        if isHealthAuthorizationRequested {
            startHealthStepsQuery(from: day)
        }
        publishSteps()
    }

    private func publishSteps() {
        guard let day else { return }
        let value = TodaySteps.value(pedometer: pedometerSteps, health: healthSteps, today: day)
        if steps != value { steps = value }
    }

    // MARK: - Pedometer

    private func startPedometer(from day: Date, to now: Date) {
        pedometer.stopUpdates()
        guard CMPedometer.isStepCountingAvailable() else { return pedometerFailed(day: day) }
        switch CMPedometer.authorizationStatus() {
        case .denied,
             .restricted:
            return pedometerFailed(day: day)
        default:
            break
        }
        // the count up to now at once; the live updates follow
        pedometer.queryPedometerData(from: day, to: now) { @Sendable [weak self] data, error in
            let steps = error == nil ? data?.numberOfSteps.intValue : nil
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.pedometerUpdated(steps, day: day, isLive: false) }
            }
        }
        pedometer.startUpdates(from: day) { @Sendable [weak self] data, error in
            let steps = error == nil ? data?.numberOfSteps.intValue : nil
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.pedometerUpdated(steps, day: day, isLive: true) }
            }
        }
    }

    /// nil steps: an error, for example access denied; Health's count is shown instead
    private func pedometerUpdated(_ steps: Int?, day: Date, isLive: Bool) {
        guard day == self.day else { return }
        guard let steps else { return pedometerFailed(day: day) }
        // the one-shot query can answer after a live update; the count only grows within a day
        if !isLive, let current = pedometerSteps, current.day == day, current.steps > steps { return }
        pedometerSteps = DayStepCount(day: day, steps: steps)
        publishSteps()
    }

    private func pedometerFailed(day: Date) {
        guard day == self.day else { return }
        pedometerSteps = nil
        publishSteps()
    }

    // MARK: - Health

    private func requestHealthAuthorization() {
        let types: Set = [HKQuantityType(.stepCount), HKQuantityType(.heartRate)]
        healthStore.requestAuthorization(toShare: types, read: types) { @Sendable [weak self] _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.healthAuthorizationRequested() }
            }
        }
    }

    private func healthAuthorizationRequested() {
        guard !isHealthAuthorizationRequested else { return }
        isHealthAuthorizationRequested = true
        startHeartRateQuery()
        if let day { startHealthStepsQuery(from: day) }
    }

    /// Today's sum. The collection's statistics for `day` are read, not the changed interval's, so a late sample
    /// for an earlier day does not replace today's count.
    private func startHealthStepsQuery(from day: Date) {
        if let healthStepsQuery { healthStore.stop(healthStepsQuery) }
        var interval = DateComponents()
        interval.day = 1
        let query = HKStatisticsCollectionQuery(
            quantityType: HKQuantityType(.stepCount),
            quantitySamplePredicate: HKQuery.predicateForSamples(withStart: day, end: nil, options: .strictStartDate),
            options: [.cumulativeSum],
            anchorDate: day,
            intervalComponents: interval
        )
        let handler: @Sendable(HKStatisticsCollection?) -> Void = { [weak self] collection in
            guard let collection else { return }
            let steps = collection.statistics(for: day)?.sumQuantity().map { Int($0.doubleValue(for: .count())) } ?? 0
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.healthStepsUpdated(steps, day: day) }
            }
        }
        query.initialResultsHandler = { @Sendable _, collection, _ in handler(collection) }
        query.statisticsUpdateHandler = { @Sendable _, _, collection, _ in handler(collection) }
        healthStepsQuery = query
        healthStore.execute(query)
    }

    private func healthStepsUpdated(_ steps: Int, day: Date) {
        guard day == self.day else { return }
        healthSteps = DayStepCount(day: day, steps: steps)
        publishSteps()
    }

    /// Anchored to this watch's samples from the last 15 minutes: without a start date the first result is the
    /// watch's whole heart-rate history. The newest sample wins.
    private func startHeartRateQuery() {
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForObjects(from: [HKDevice.local()]),
            HKQuery.predicateForSamples(withStart: Date().addingTimeInterval(-15 * 60), end: nil, options: .strictStartDate)
        ])
        let handler: @Sendable(HKAnchoredObjectQuery, [HKSample]?, [HKDeletedObject]?, HKQueryAnchor?, Error?) -> Void = {
            [weak self] _, samples, _, _, _ in
            guard let samples = samples as? [HKQuantitySample],
                  let latest = samples.max(by: { $0.endDate < $1.endDate }) else { return }
            let value = Int(latest.quantity.doubleValue(for: HKUnit.count().unitDivided(by: .minute())))
            let date = latest.endDate
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.heartRateUpdated(value, at: date) }
            }
        }
        let query = HKAnchoredObjectQuery(
            type: HKQuantityType(.heartRate),
            predicate: predicate,
            anchor: nil,
            limit: HKObjectQueryNoLimit,
            resultsHandler: handler
        )
        query.updateHandler = handler
        healthStore.execute(query)
    }

    private var heartRateDate: Date?

    private func heartRateUpdated(_ value: Int, at date: Date) {
        if let heartRateDate, heartRateDate > date { return }
        heartRateDate = date
        heartRate = value
    }
}

/// Heart rate and steps for the phone, also outside workouts; display only on the phone.
/// Heart rate is Health's newest sample of this watch, steps the pedometer's counts since the start of the day and
/// over the last hour, all from one-shot queries: no sensor or workout session is started for them.
///
/// Wakes keep the chain of background refreshes going (`WatchRefreshSchedule`; only one is ever pending): a push,
/// leaving the front or a launch restarts it, a refresh asks for the next, and any other wake restarts it when its
/// refresh is overdue. A WatchConnectivity wake without a push and a Bluetooth wake must not restart it: such wakes can
/// come every few minutes and would keep moving the refresh away. A wake sends a sample when due.
/// - A background wake whose pull is due (`WatchSnapshotPull`: a refresh always) sends the sample in one message
///   that also pulls the phone's state, waits at most `WatchPullResult.timeout` for the answer and stores the
///   complication from it; without an answer the sample goes by the queued route.
/// - Another background wake (a complication push, which already carries the state) queues the sample.
/// - A Bluetooth wake for the sensor the watch reads itself sends it directly when the phone is reachable, to be
///   there as the phone handles the same reading (`WatchActivityRoute`).
/// - In front: when the app becomes active and about once a minute (the root's tick); the root's state requests
///   pull the state.
/// - During a recorded workout the workout's samples carry it, and the tick only keeps the reading current.
/// `sendMessage` while the phone is reachable, otherwise `transferUserInfo` with only the newest few queued.
@MainActor final class WatchActivityPhoneFeed {
    static let shared = WatchActivityPhoneFeed()

    private static let pendingRefreshKey = "activityFeed.pendingRefresh"
    private static let lastPullKey = "activityFeed.lastPull"
    private static let lastSampleKey = "activityFeed.lastSample"
    /// scheduled refreshes since the chain's last reset
    private static let refreshChainKey = "activityFeed.refreshChain"

    private struct Reading {
        var heartRate: (bpm: Double, date: Date)?
        /// the measurements since the previous sample, oldest first
        var heartRates: [WatchHeartRateSample] = []
        var steps: WatchStepCount?
        var lastHourSteps: WatchStepInterval?
        let readAt: Date
    }

    /// Set by the app: stores a complication snapshot from the phone the way a push is stored, and reloads the
    /// complication's timeline when the stored snapshot changed. Returns whether it did.
    var complicationReceiver: ((Data) -> Bool)?

    private let healthStore = HKHealthStore()
    private let pedometer = CMPedometer()
    private let defaults = UserDefaults.standard
    private var lastSent: Date?
    /// the newest reading, also for a workout's samples
    private var reading: Reading?
    /// a push or a refresh that finds a reading in flight waits for it, a tick or a return to the front is dropped
    private let wakes = WatchWakeSerializer()
    /// until the first sample of this process is built
    private var isFirstWake = true

    private init() {}

    /// At launch: restarts the chain unless a refresh is pending, so a refresh that launched the app still finds
    /// its requested date and its place in the chain.
    func launched(now: Date = Date()) {
        restartRefreshChainIfOverdue(now: now, margin: WatchRefreshSchedule.droppedAtLaunchAfter)
    }

    /// On a wake that is neither a refresh nor a push: restarts the chain when its pending refresh is overdue, so a
    /// refresh the system never delivered does not end it.
    func restartRefreshChainIfOverdue(now: Date = Date(), margin: TimeInterval = WatchRefreshSchedule.overdueAfter) {
        let pending = defaults.object(forKey: Self.pendingRefreshKey) as? Date
        guard WatchRefreshSchedule.restartsChain(pending: pending, now: now, margin: margin) else { return }
        restartRefreshChain(now: now)
    }

    /// After a push and when the app leaves the front: a refresh in 10 minutes.
    func restartRefreshChain(now: Date = Date()) {
        defaults.set(0, forKey: Self.refreshChainKey)
        scheduleRefresh(in: WatchRefreshSchedule.delay(afterRefreshes: 0), now: now)
    }

    /// A scheduled refresh ran: asks for the next one at its place in the chain.
    /// - Returns: the refresh's place, 0 for the first after a reset
    private func advanceRefreshChain(now: Date) -> Int {
        let position = defaults.integer(forKey: Self.refreshChainKey)
        defaults.set(position + 1, forKey: Self.refreshChainKey)
        scheduleRefresh(in: WatchRefreshSchedule.delay(afterRefreshes: position + 1), now: now)
        return position
    }

    /// The next background refresh, replacing a pending one.
    private func scheduleRefresh(in delay: TimeInterval, now: Date) {
        let date = now.addingTimeInterval(delay)
        defaults.set(date, forKey: Self.pendingRefreshKey)
        WKApplication.shared().scheduleBackgroundRefresh(
            withPreferredDate: date,
            userInfo: WatchRefreshSchedule.identifier as NSString
        ) { @Sendable error in
            guard let error else { return }
            print("Background refresh not scheduled: " + error.localizedDescription)
        }
    }

    /// A wake: asks for the next refresh (once per wake, here), then reads and sends when due. Nil when nothing more
    /// is done. During a recorded workout only refreshes the reading a workout's samples carry.
    @discardableResult func trigger(
        _ trigger: WatchActivitySendSchedule.Trigger,
        now: Date = Date(),
        isWorkoutRecording: Bool
    ) -> Task<Void, Never>? {
        let refreshPreferredDate = trigger == .refresh ? defaults.object(forKey: Self.pendingRefreshKey) as? Date : nil
        let refreshChain: Int?
        switch WatchRefreshSchedule.step(on: trigger) {
        case .restart:
            restartRefreshChain(now: now)
            refreshChain = nil
        case .advance:
            refreshChain = advanceRefreshChain(now: now)
        case .restartIfOverdue:
            restartRefreshChainIfOverdue(now: now)
            refreshChain = nil
        }
        if isWorkoutRecording {
            return wakes.run(waitsForInFlight: false) { [self] in
                WatchActivitySendSchedule.isDue(.tick, now: now, lastSent: reading?.readAt, isWorkoutRecording: false)
            } work: { [self] in
                reading = await read(at: now)
            }
        }
        let pulls = WatchSnapshotPull.isDue(trigger, stored: ComplicationStore.read(), now: now)
        return wakes.run(waitsForInFlight: trigger.waitsForReadingInFlight) { [self] in
            guard pulls || WatchActivitySendSchedule.isDue(trigger, now: now, lastSent: lastSent, isWorkoutRecording: false)
            else { return false }
            lastSent = now
            return true
        } work: { [self] in
            let reading = await read(at: now)
            self.reading = reading
            let isBackground = trigger.waitsForReadingInFlight || WatchAppState.current == .background
            let sample = makeSample(
                reading,
                at: now,
                source: isBackground ? .background : .foreground,
                wake: trigger.wakeKind,
                refreshPreferredDate: refreshPreferredDate,
                refreshChain: refreshChain
            )
            switch trigger {
            case .connectivity,
                 .push,
                 .refresh:
                if pulls {
                    await pullState(sending: sample)
                } else {
                    send(sample, on: trigger)
                }
            case .becameActive,
                 .sensorReading,
                 .tick:
                send(sample, on: trigger)
            }
        }
    }

    /// For a workout's sample: the session's heart rate when it is newer than the last reading's, the last
    /// reading's steps (the workout's ticks renew the reading about once a minute). Counts as a send.
    func workoutSample(at now: Date, heartRate: Double?, heartRateDate: Date?) -> WatchActivitySample {
        lastSent = now
        var sample = makeSample(reading, at: now, source: .workout, wake: .workout, refreshPreferredDate: nil, refreshChain: nil)
        if let heartRate, heartRate > 0, let heartRateDate, heartRateDate >= sample.heartRateDate ?? .distantPast {
            sample.heartRate = heartRate
            sample.heartRateDate = heartRateDate
        }
        return sample
    }

    private func makeSample(
        _ reading: Reading?,
        at now: Date,
        source: WatchActivitySample.Source,
        wake: WatchWakeKind,
        refreshPreferredDate: Date?,
        refreshChain: Int?
    ) -> WatchActivitySample {
        let launched = isFirstWake
        isFirstWake = false
        defaults.set(now, forKey: Self.lastSampleKey)
        return WatchActivitySample(
            timestamp: now,
            source: source,
            heartRate: reading?.heartRate?.bpm,
            heartRateDate: reading?.heartRate?.date,
            steps: reading?.steps?.count,
            stepsDate: reading?.steps?.date,
            stepsDayStart: reading?.steps?.dayStart,
            lastHourSteps: reading?.lastHourSteps,
            heartRates: reading?.heartRates,
            wake: wake,
            launched: launched ? true : nil,
            refreshPreferredDate: refreshPreferredDate,
            refreshChain: refreshChain,
            lastPull: lastPull
        )
    }

    // MARK: - Pull

    private var lastPull: WatchPullOutcome? {
        get {
            defaults.data(forKey: Self.lastPullKey).flatMap { try? JSONDecoder().decode(WatchPullOutcome.self, from: $0) }
        }
        set {
            defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.lastPullKey)
        }
    }

    /// One message with the sample that also asks for the phone's state; the complication from the answer is
    /// stored. Without an answer, or with the phone not reachable, the sample is queued instead.
    private func pullState(sending sample: WatchActivitySample) async {
        let session = WCSession.default
        guard session.activationState == .activated, let data = sample.encoded() else { return }
        let started = Date()
        guard session.isReachable else {
            queue(data)
            lastPull = WatchPullOutcome(at: started, replied: false, duration: nil, reloaded: nil)
            return
        }
        let result = await pull(data)
        let duration = Date().timeIntervalSince(started)
        var reloaded: Bool?
        switch result {
        case let .complication(snapshot):
            reloaded = complicationReceiver?(snapshot) ?? false
        case .replyWithoutComplication:
            reloaded = false
        case .noReply:
            queue(data)
        }
        lastPull = WatchPullOutcome(at: started, replied: result.replied, duration: duration, reloaded: reloaded)
    }

    /// The answer, or `.noReply` after the timeout or when the refresh's time runs out.
    private func pull(_ data: Data) async -> WatchPullResult {
        let answer = PullAnswer()
        let timeout = Task.detached {
            do {
                try await Task.sleep(nanoseconds: UInt64(WatchPullResult.timeout * 1_000_000_000))
            } catch {
                return
            }
            answer.answer(.noReply)
        }
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                answer.wait(continuation)
                WCSession.default.sendMessage(
                    [WatchActivitySample.transferKey: data, WatchPullResult.requestKey: true],
                    replyHandler: { @Sendable reply in answer.answer(WatchPullResult(reply: reply)) },
                    errorHandler: { @Sendable _ in answer.answer(.noReply) }
                )
            }
        } onCancel: {
            answer.answer(.noReply)
        }
        timeout.cancel()
        return result
    }

    // MARK: - Reading

    private func read(at now: Date) async -> Reading {
        // at the same time: the phone handles a sensor reading within seconds
        async let steps = stepsToday(at: now)
        async let lastHourSteps = stepsLastHour(at: now)
        let measurements = await heartRates(at: now)
        let batch = WatchHeartRateBatch.batch(
            measurements,
            start: WatchHeartRateBatch.start(lastSent: defaults.object(forKey: Self.lastSampleKey) as? Date, now: now)
        )
        return await Reading(
            heartRate: measurements.max { $0.date < $1.date }.map { (bpm: $0.bpm, date: $0.date) },
            heartRates: batch,
            steps: steps,
            lastHourSteps: lastHourSteps,
            readAt: now
        )
    }

    /// One query: this watch's heart-rate measurements of the last hour, the newest `WatchHeartRateBatch.limit`.
    /// The newest is the sample's single value; those since the previous sample are its batch.
    private func heartRates(at now: Date) async -> [WatchHeartRateSample] {
        guard HKHealthStore.isHealthDataAvailable() else { return [] }
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForObjects(from: [HKDevice.local()]),
            HKQuery.predicateForSamples(
                withStart: now.addingTimeInterval(-WatchHeartRateBatch.lookBack),
                end: nil,
                options: []
            )
        ])
        return await withCheckedContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: HKQuantityType(.heartRate),
                predicate: predicate,
                limit: WatchHeartRateBatch.limit,
                sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)]
            ) { @Sendable _, samples, _ in
                let unit = HKUnit.count().unitDivided(by: .minute())
                let measurements = (samples as? [HKQuantitySample] ?? []).map {
                    WatchHeartRateSample(date: $0.endDate, bpm: $0.quantity.doubleValue(for: unit))
                }
                continuation.resume(returning: measurements.filter(\.isValid))
            }
            healthStore.execute(query)
        }
    }

    /// the pedometer's count from the start of today up to now; nil when not available or not allowed
    private func stepsToday(at now: Date) async -> WatchStepCount? {
        guard Self.isPedometerUsable else { return nil }
        let dayStart = Calendar.current.startOfDay(for: now)
        return await withCheckedContinuation { continuation in
            pedometer.queryPedometerData(from: dayStart, to: now) { @Sendable data, error in
                guard error == nil, let data else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: WatchStepCount(
                    count: data.numberOfSteps.intValue,
                    date: min(data.endDate, now),
                    dayStart: dayStart
                ))
            }
        }
    }

    /// the pedometer's count over the hour up to now; nil when not available, not allowed or failed
    private func stepsLastHour(at now: Date) async -> WatchStepInterval? {
        guard Self.isPedometerUsable else { return nil }
        let start = now.addingTimeInterval(-WatchStepInterval.lastHour)
        return await withCheckedContinuation { continuation in
            pedometer.queryPedometerData(from: start, to: now) { @Sendable data, error in
                guard error == nil, let data else {
                    continuation.resume(returning: nil)
                    return
                }
                let interval = WatchStepInterval(
                    count: data.numberOfSteps.intValue,
                    start: max(data.startDate, start),
                    end: min(data.endDate, now)
                )
                continuation.resume(returning: interval.isValid ? interval : nil)
            }
        }
    }

    /// step counting available and not denied
    private static var isPedometerUsable: Bool {
        guard CMPedometer.isStepCountingAvailable() else { return false }
        switch CMPedometer.authorizationStatus() {
        case .denied,
             .restricted:
            return false
        default:
            return true
        }
    }

    // MARK: - Transport

    /// Returns at once: waiting for the outcome would hold the wake's runtime. A direct send that fails is queued, also
    /// when the app hears of it only after a suspension. If it never does (terminated meanwhile), the sample is lost:
    /// the next one, a reading later, carries the day's and the last hour's steps again, but not the lost one's older
    /// heart rates. The phone keeps one sample per timestamp, so a message that failed here and still arrived does no
    /// harm.
    private func send(_ sample: WatchActivitySample, on trigger: WatchActivitySendSchedule.Trigger) {
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        let route = WatchActivityRoute(trigger: trigger, isReachable: session.isReachable)
        guard let data = Self.encoded(sample, route: route) else { return }
        guard route == .direct else {
            queue(data)
            return
        }
        session.sendMessage([WatchActivitySample.transferKey: data], replyHandler: nil) { @Sendable _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let fallback = route.fallback, let data = Self.encoded(sample, route: fallback) else { return }
                    WatchActivityPhoneFeed.shared.queue(data)
                }
            }
        }
    }

    private static func encoded(_ sample: WatchActivitySample, route: WatchActivityRoute) -> Data? {
        var sample = sample
        sample.route = route.rawValue
        return sample.encoded()
    }

    /// queued for delivery when the phone can take it, the oldest queued samples cancelled beyond the limit
    private func queue(_ data: Data) {
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        let key = WatchActivitySample.transferKey
        let queued = session.outstandingUserInfoTransfers.filter { $0.isTransferring && $0.userInfo[key] != nil }
        let timestamps = queued.map { ($0.userInfo[key] as? Data).flatMap(WatchActivitySample.decoded(from:))?.timestamp }
        for index in WatchActivityTransferQueue.cancellations(queued: timestamps) {
            queued[index].cancel()
        }
        session.transferUserInfo([key: data])
    }
}

/// The first of the answer, the timeout and the cancellation wins; the waiting continuation resumes once.
private final class PullAnswer: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<WatchPullResult, Never>?
    private var result: WatchPullResult?

    func wait(_ continuation: CheckedContinuation<WatchPullResult, Never>) {
        lock.lock()
        if let result {
            lock.unlock()
            continuation.resume(returning: result)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func answer(_ result: WatchPullResult) {
        lock.lock()
        guard self.result == nil else {
            lock.unlock()
            return
        }
        self.result = result
        let continuation = continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: result)
    }
}

extension WatchAppState {
    @MainActor static var current: WatchAppState {
        switch WKApplication.shared().applicationState {
        case .active: return .active
        case .inactive: return .inactive
        case .background: return .background
        @unknown default: return .active
        }
    }
}
