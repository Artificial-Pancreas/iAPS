import Foundation
import HealthKit
import WatchConnectivity
import WatchKit

// Owns the HealthKit workout session of the watch app.

/// One workout session at a time. Starting one ends another app's session; when ours is ended from outside
/// (another app, the system) the `.ended` state runs the same path as an end from the controls.
/// The session never changes dosing inputs: it only reads sensors and optionally saves the workout.
@MainActor final class WorkoutManager: NSObject, ObservableObject {
    static let shared = WorkoutManager()

    @Published private(set) var phase: WorkoutPhase = .idle {
        didSet {
            guard phase != oldValue else { return }
            reportToPhone()
            if let haptic = WorkoutHaptic(from: oldValue, to: phase) {
                WKInterfaceDevice.current().play(haptic == .start ? .start : .stop)
            }
            if oldValue == .starting, phase == .running { lockWaterForSwims() }
        }
    }

    @Published private(set) var activity: WorkoutActivity?
    @Published private(set) var metrics = WorkoutMetrics.empty
    /// when the heart rate in `metrics` was measured
    private var heartRateDate: Date?
    @Published private(set) var clock = WorkoutClock.stopped
    /// why the last start failed; cleared by the next start
    @Published private(set) var startError: String?
    /// the last finished session, until dismissed or the next start; memory only
    @Published private(set) var summary: WorkoutSummary?
    /// set by the intents; the pages view selects the workout page and clears it
    @Published private(set) var isWorkoutPageRequested = false

    /// glucose as the watch shows it now, for the summary; set by the app
    var glucoseReading: (() -> WorkoutGlucoseReading?)?

    private let healthStore = HKHealthStore()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    /// set once ending begins, so `.ended` and a failure do not both finish the builder
    private var isFinishing = false
    /// chosen at the end: saved to Health with the save setting off (`WorkoutHealthSave`)
    private var savesThisOne = false
    private var sessionStart: Date?
    private var glucoseAtStart: WorkoutGlucoseReading?
    private let phoneFeed = WorkoutPhoneFeed()

    override private init() {
        super.init()
    }

    // MARK: - Controls

    /// From the type list: asks for every type a session can read, so the Action button later finds them answered.
    /// - Parameter poolLength: for a pool swim; the last one chosen when nil, and kept as the last one when given
    @discardableResult func start(_ activity: WorkoutActivity, poolLength: WorkoutPoolLength? = nil) async -> WorkoutStartResult {
        await start(activity, poolLength: poolLength, read: Set(WorkoutHealthRead.allCases))
    }

    private func start(
        _ activity: WorkoutActivity,
        poolLength: WorkoutPoolLength?,
        read: Set<WorkoutHealthRead>
    ) async -> WorkoutStartResult {
        switch phase {
        case .idle: break
        case .ending: return .failed("The last workout is still ending. Try again in a moment.")
        case .paused,
             .running,
             .starting: return .alreadyActive
        }
        guard HKHealthStore.isHealthDataAvailable() else {
            startError = "Health is not available on this watch."
            return .failed("Health is not available on this watch.")
        }
        startError = nil
        dropSummary()
        phase = .starting

        do {
            // a running session requires share permission for workouts, also when the workout is discarded
            try await healthStore.requestAuthorization(toShare: HealthTypes.share, read: HealthTypes.read(read))
        } catch {
            return failStart("Health authorization failed.")
        }
        guard healthStore.authorizationStatus(for: HKObjectType.workoutType()) == .sharingAuthorized else {
            return failStart("Allow iAPS to save workouts in the Health settings to start a workout.")
        }

        poolLength?.store()
        guard let builder = startSession(activity, poolLength: poolLength) else {
            return failStart("The workout could not start.")
        }
        return await beginCollection(builder, activity: activity)
    }

    /// For the Action button. The system shows the app only after the intent returns, and fails the start unless
    /// a session is running by then: so nothing here waits. Sharing workouts must already be allowed (a session
    /// needs it); the read types are asked for after the return, where a sheet for a type added in an update can
    /// show, and collection begins after that.
    func startFromActionButton(_ activity: WorkoutActivity) -> WorkoutStartResult {
        requestWorkoutPage()
        switch phase {
        case .idle: break
        case .ending:
            return .failed("The last workout is still ending. Try again in a moment.")
        case .paused,
             .running,
             .starting:
            return .alreadyActive
        }
        guard HKHealthStore.isHealthDataAvailable() else {
            startError = "Health is not available on this watch."
            return .failed("Health is not available on this watch.")
        }
        guard healthStore.authorizationStatus(for: HKObjectType.workoutType()) == .sharingAuthorized else {
            let message = "Choose a workout here once to allow Health access, then use the Action button."
            startError = message
            return .failed(message)
        }
        startError = nil
        dropSummary()
        phase = .starting
        guard let builder = startSession(activity, poolLength: nil) else {
            return failStart("The workout could not start.")
        }
        let read = HealthTypes.read(WorkoutHealthRead.types(for: activity))
        Task {
            // returns at once for types already asked for
            _ = try? await healthStore.requestAuthorization(toShare: HealthTypes.share, read: read)
            _ = await beginCollection(builder, activity: activity)
        }
        return .started
    }

    /// Creates and starts the session; its builder collects nothing until `beginCollection`.
    private func startSession(_ activity: WorkoutActivity, poolLength: WorkoutPoolLength?) -> HKLiveWorkoutBuilder? {
        let configuration = activity.configuration(poolLength: poolLength ?? WorkoutPoolLength.stored() ?? .standard)
        guard let session = try? HKWorkoutSession(healthStore: healthStore, configuration: configuration) else {
            return nil
        }
        let builder = attach(session, configuration: configuration)
        self.activity = activity
        activity.storeAsLastUsed()
        let startDate = Date()
        sessionStart = startDate
        glucoseAtStart = glucoseReading?()
        session.startActivity(with: startDate)
        return builder
    }

    private func beginCollection(_ builder: HKLiveWorkoutBuilder, activity: WorkoutActivity) async -> WorkoutStartResult {
        do {
            try await builder.beginCollection(at: sessionStart ?? Date())
        } catch {
            guard self.builder === builder else { return .failed("The workout could not start.") }
            session?.end()
            builder.discardWorkout()
            return failStart("The workout could not start.")
        }
        Task { await WorkoutActionButton.setNextAction(for: activity) }
        return .started
    }

    /// pause while running, resume while paused
    func togglePause() {
        switch phase {
        case .running: pause()
        case .paused: resume()
        default: break
        }
    }

    func pause() {
        guard phase == .running else { return }
        session?.pause()
    }

    func resume() {
        guard phase == .paused else { return }
        session?.resume()
    }

    /// The `.ended` state change saves or discards the workout (`WorkoutHealthSave`).
    func end(_ choice: WorkoutEndChoice = .end) {
        guard phase == .running || phase == .paused else { return }
        savesThisOne = choice == .endAndSave
        guard let session else {
            reset()
            return
        }
        phase = .ending
        session.end()
    }

    func dismissSummary() {
        summary = nil
    }

    /// A new workout's start drops the last summary.
    private func dropSummary() {
        summary = nil
    }

    // MARK: - Workout page

    func requestWorkoutPage() {
        isWorkoutPageRequested = true
    }

    func workoutPageShown() {
        isWorkoutPageRequested = false
    }

    // MARK: - Recovery

    /// After the system relaunches the app during a workout.
    func recoverActiveSession() {
        Task {
            guard session == nil else { return }
            guard let recovered = try? await healthStore.recoverActiveWorkoutSession(), session == nil else { return }
            restore(recovered)
        }
    }

    private func restore(_ session: HKWorkoutSession) {
        let configuration = session.workoutConfiguration
        let builder = attach(session, configuration: configuration)
        let activity = WorkoutActivity(configuration: configuration)
        self.activity = activity
        sessionStart = builder.startDate ?? session.startDate

        let now = Date()
        let elapsed = builder.elapsedTime(at: now)
        metrics = Self.metrics(from: builder)
        heartRateDate = Self.heartRateDate(from: builder)
        switch session.state {
        case .running:
            clock = WorkoutClock(accumulated: elapsed, runningSince: now)
            phase = .running
            requestWorkoutPage()
            Task { await WorkoutActionButton.setNextAction(for: activity) }
        case .paused:
            clock = WorkoutClock(accumulated: elapsed, runningSince: nil)
            phase = .paused
            requestWorkoutPage()
            Task { await WorkoutActionButton.setNextAction(for: activity) }
        case .ended,
             .stopped:
            clock = WorkoutClock(accumulated: elapsed, runningSince: nil)
            requestWorkoutPage()
            finish(at: now)
        default:
            // not started yet: nothing worth keeping
            session.end()
            builder.discardWorkout()
            reset()
        }
    }

    // MARK: - Session lifecycle

    @discardableResult private func attach(
        _ session: HKWorkoutSession,
        configuration: HKWorkoutConfiguration
    ) -> HKLiveWorkoutBuilder {
        let builder = session.associatedWorkoutBuilder()
        let dataSource = HKLiveWorkoutDataSource(healthStore: healthStore, workoutConfiguration: configuration)
        // not among the default types of any configuration
        dataSource.enableCollection(for: HealthTypes.stepCount, predicate: nil)
        builder.dataSource = dataSource
        session.delegate = self
        builder.delegate = self
        self.session = session
        self.builder = builder
        isFinishing = false
        savesThisOne = false
        return builder
    }

    private func sessionChanged(_ id: ObjectIdentifier, to state: HKWorkoutSessionState, at date: Date) {
        guard let session, ObjectIdentifier(session) == id else { return }
        switch state {
        case .running:
            clock.resume(at: date)
            if phase != .ending { phase = .running }
        case .paused:
            clock.pause(at: date)
            if phase != .ending { phase = .paused }
        case .stopped:
            clock.pause(at: date)
        case .ended:
            clock.pause(at: date)
            finish(at: date)
        default:
            break
        }
    }

    private func sessionFailed(_ id: ObjectIdentifier, state: HKWorkoutSessionState) {
        guard let session, ObjectIdentifier(session) == id else { return }
        switch state {
        case .ended:
            finish(at: Date())
        case .paused,
             .running,
             .stopped:
            // still recording; a later `.ended` cleans up
            break
        default:
            // never started (for example not authorized)
            session.end()
            builder?.discardWorkout()
            _ = failStart("The workout could not start.")
        }
    }

    /// Saves the workout when the setting is on or it was chosen at the end, otherwise discards it, keeps its
    /// summary, then returns to idle.
    private func finish(at date: Date) {
        guard !isFinishing else { return }
        isFinishing = true
        phase = .ending
        let saves = WorkoutHealthSave.saves(
            activity,
            setting: UserDefaults.standard.bool(forKey: WatchStateModel.saveWorkoutsKey),
            savesThisOne: savesThisOne
        )
        guard let builder else {
            reset()
            return
        }
        let draft = summaryDraft(at: date, glucoseAtEnd: glucoseReading?())
        Task {
            let summary = await close(builder, at: date, saves: saves, draft: draft)
            guard self.builder === builder else { return }
            self.summary = summary
            reset()
        }
    }

    /// The ending session's summary from the manager's values; `completed` adds the builder's final figures.
    private func summaryDraft(at date: Date, glucoseAtEnd: WorkoutGlucoseReading?) -> WorkoutSummary? {
        guard let activity else { return nil }
        return WorkoutSummary(
            activity: activity,
            duration: clock.elapsed(at: date),
            distance: metrics.distance,
            activeEnergy: metrics.activeEnergy,
            steps: metrics.steps,
            averageHeartRate: nil,
            glucoseAtStart: glucoseAtStart,
            glucoseAtEnd: glucoseAtEnd,
            start: sessionStart,
            end: date
        )
    }

    /// Read once collection has ended, before the builder is finished or discarded.
    private static func completed(_ draft: WorkoutSummary, from builder: HKLiveWorkoutBuilder) -> WorkoutSummary {
        let final = metrics(from: builder)
        var summary = draft
        summary.distance = final.distance ?? draft.distance
        summary.activeEnergy = final.activeEnergy ?? draft.activeEnergy
        summary.steps = final.steps ?? draft.steps
        summary.averageHeartRate = builder.statistics(for: HealthTypes.heartRate)?.averageQuantity()?
            .doubleValue(for: HealthTypes.beatsPerMinute)
        return summary
    }

    /// Ends collection and saves or discards the workout; a failure (collection never began) discards it, without a
    /// summary. The summary is `draft` with the builder's final figures.
    private func close(
        _ builder: HKLiveWorkoutBuilder,
        at date: Date,
        saves: Bool,
        draft: WorkoutSummary?
    ) async -> WorkoutSummary? {
        let collected = (try? await builder.endCollection(at: date)) != nil
        let summary = collected ? draft.map { Self.completed($0, from: builder) } : nil
        if saves, collected {
            _ = try? await builder.finishWorkout()
        } else {
            builder.discardWorkout()
        }
        return summary
    }

    private func reset() {
        session = nil
        builder = nil
        isFinishing = false
        savesThisOne = false
        sessionStart = nil
        glucoseAtStart = nil
        activity = nil
        metrics = .empty
        heartRateDate = nil
        clock = .stopped
        phase = .idle
    }

    /// The system's Water Lock for a swim that has just started; only possible in the foreground.
    private func lockWaterForSwims() {
        guard activity?.swimmingLocation != nil, WKInterfaceDevice.current().waterResistanceRating.hasWaterLock,
              WKApplication.shared().applicationState == .active else { return }
        WKInterfaceDevice.current().enableWaterLock()
    }

    private func failStart(_ message: String) -> WorkoutStartResult {
        reset()
        startError = message
        return .failed(message)
    }

    private func metricsCollected(_ id: ObjectIdentifier, _ metrics: WorkoutMetrics, heartRateDate: Date?) {
        guard let builder, ObjectIdentifier(builder) == id else { return }
        self.metrics = metrics
        self.heartRateDate = heartRateDate
        reportToPhone()
    }

    // MARK: - Phone feed

    /// The app's periodic tick; with the builder's data callbacks it drives the once-a-minute samples,
    /// also while paused, when the builder may collect nothing.
    func tick(at date: Date) {
        reportToPhone(at: date)
        fillGlucoseAtStart(at: date)
    }

    /// a session started before the phone's first state (for example from the Action button at launch)
    private func fillGlucoseAtStart(at date: Date) {
        guard glucoseAtStart == nil, phase.isRecording, let sessionStart,
              WorkoutGlucoseReading.acceptsLateStart(now: date, sessionStart: sessionStart) else { return }
        glucoseAtStart = glucoseReading?()
    }

    /// Sends a sample when the phase the phone sees changed or the last sample is due for a repeat.
    private func reportToPhone(at now: Date = Date()) {
        let samplePhase: WorkoutSamplePhase
        switch phase {
        case .running: samplePhase = .running
        case .paused: samplePhase = .paused
        case .ending,
             .idle: samplePhase = .ended
        case .starting: return
        }
        phoneFeed.update(
            samplePhase,
            now: now,
            makeSample: {
                guard let activity else { return nil }
                return WorkoutSample(
                    timestamp: now,
                    activity: activity,
                    phase: samplePhase,
                    metrics: metrics,
                    elapsed: clock.elapsed(at: now)
                )
            },
            makeActivity: {
                WatchActivityPhoneFeed.shared.workoutSample(
                    at: now,
                    heartRate: metrics.heartRate,
                    heartRateDate: heartRateDate
                )
            }
        )
    }

    nonisolated private static func heartRateDate(from builder: HKLiveWorkoutBuilder) -> Date? {
        builder.statistics(for: HealthTypes.heartRate)?.mostRecentQuantityDateInterval()?.end
    }

    nonisolated private static func metrics(from builder: HKLiveWorkoutBuilder) -> WorkoutMetrics {
        func sum(_ type: HKQuantityType, _ unit: HKUnit) -> Double? {
            builder.statistics(for: type)?.sumQuantity()?.doubleValue(for: unit)
        }
        let distanceType: HKQuantityType
        switch builder.workoutConfiguration.activityType {
        case .cycling: distanceType = HealthTypes.distanceCycling
        case .swimming: distanceType = HealthTypes.distanceSwimming
        default: distanceType = HealthTypes.distanceWalkingRunning
        }
        return WorkoutMetrics(
            heartRate: builder.statistics(for: HealthTypes.heartRate)?.mostRecentQuantity()?
                .doubleValue(for: HealthTypes.beatsPerMinute),
            activeEnergy: sum(HealthTypes.activeEnergy, .kilocalorie()),
            distance: sum(distanceType, .meter()),
            steps: sum(HealthTypes.stepCount, .count()),
            elapsed: builder.elapsedTime
        )
    }
}

// Delegate callbacks arrive on a HealthKit queue. `DispatchQueue.main.async` keeps their order,
// which separate `Task`s would not.

extension WorkoutManager: HKWorkoutSessionDelegate {
    nonisolated func workoutSession(
        _ workoutSession: HKWorkoutSession,
        didChangeTo toState: HKWorkoutSessionState,
        from _: HKWorkoutSessionState,
        date: Date
    ) {
        let id = ObjectIdentifier(workoutSession)
        DispatchQueue.main.async {
            MainActor.assumeIsolated { self.sessionChanged(id, to: toState, at: date) }
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError _: any Error) {
        let id = ObjectIdentifier(workoutSession)
        let state = workoutSession.state
        DispatchQueue.main.async {
            MainActor.assumeIsolated { self.sessionFailed(id, state: state) }
        }
    }
}

extension WorkoutManager: HKLiveWorkoutBuilderDelegate {
    nonisolated func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf _: Set<HKSampleType>) {
        let id = ObjectIdentifier(workoutBuilder)
        let metrics = Self.metrics(from: workoutBuilder)
        let heartRateDate = Self.heartRateDate(from: workoutBuilder)
        DispatchQueue.main.async {
            MainActor.assumeIsolated { self.metricsCollected(id, metrics, heartRateDate: heartRateDate) }
        }
    }

    nonisolated func workoutBuilderDidCollectEvent(_: HKLiveWorkoutBuilder) {}
}

/// Workout samples for the phone, only while a session is active, each with an activity sample (`WatchActivitySample`)
/// beside it. A phase change (start, pause, resume, end) goes out at once with `sendMessage` when the phone is
/// reachable and always into the application context; a repeat, about once a minute, goes with `sendMessage` when
/// reachable, otherwise (or when the message fails) into the application context. The context keeps only the latest
/// dictionary and is delivered by the system when it can, also to a phone app launched later, so the end of a
/// workout always arrives and no backlog builds up.
@MainActor private final class WorkoutPhoneFeed {
    /// the phone treats a workout without a sample for 3 minutes as over
    private static let interval: TimeInterval = 60
    /// absorbs tick jitter
    private static let tolerance: TimeInterval = 1

    /// the last sample handed to WatchConnectivity
    private var last: WorkoutSample?

    /// - Parameters:
    ///   - makeSample: the session's sample now; nil once the session's values are gone
    ///   - makeActivity: the activity sample sent beside it; called only for a sample that is sent
    func update(
        _ phase: WorkoutSamplePhase,
        now: Date,
        makeSample: () -> WorkoutSample?,
        makeActivity: () -> WatchActivitySample
    ) {
        switch phase {
        case .ended:
            // nothing to end when no active phase was reported
            guard let last, last.phase != .ended else { return }
            var sample = makeSample() ?? last
            sample.timestamp = now
            sample.phase = .ended
            deliver(sample, activity: makeActivity().encoded(), phaseChanged: true)
        case .paused,
             .running:
            let phaseChanged = last?.phase != phase
            guard phaseChanged || isDue(now), let sample = makeSample() else { return }
            deliver(sample, activity: makeActivity().encoded(), phaseChanged: phaseChanged)
        }
    }

    private func isDue(_ now: Date) -> Bool {
        guard let last else { return true }
        let age = now.timeIntervalSince(last.timestamp)
        // a clock set back would otherwise hold the samples until it catches up
        return age >= Self.interval - Self.tolerance || age < 0
    }

    private func deliver(_ sample: WorkoutSample, activity: Data?, phaseChanged: Bool) {
        last = sample
        let session = WCSession.default
        guard session.activationState == .activated, let payload = Self.payload(sample, activity: activity) else { return }

        if phaseChanged {
            updateContext(payload, session: session)
        }
        guard session.isReachable else {
            if !phaseChanged { updateContext(payload, session: session) }
            return
        }
        session.sendMessage(payload, replyHandler: nil) { [weak self] _ in
            guard !phaseChanged else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.messageFailed(sample, activity: activity) }
            }
        }
    }

    /// The context still gets the sample unless a newer one has been handed over since.
    private func messageFailed(_ sample: WorkoutSample, activity: Data?) {
        guard last == sample, let payload = Self.payload(sample, activity: activity) else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        updateContext(payload, session: session)
    }

    /// an older phone app ignores the activity sample
    private static func payload(_ sample: WorkoutSample, activity: Data?) -> [String: Any]? {
        guard let data = sample.encoded() else { return nil }
        var payload: [String: Any] = [WorkoutSample.transferKey: data]
        if let activity {
            payload[WatchActivitySample.transferKey] = activity
        }
        return payload
    }

    private func updateContext(_ payload: [String: Any], session: WCSession) {
        do {
            try session.updateApplicationContext(payload)
        } catch {
            print("Workout sample not queued for the phone: " + error.localizedDescription)
        }
    }
}

enum WorkoutStartResult: Equatable {
    case started
    /// a session is already starting, running or paused; no second one starts
    case alreadyActive
    case failed(String)
}

/// Relaunch during an active workout.
@MainActor final class WatchAppDelegate: NSObject, WKApplicationDelegate {
    func handleActiveWorkoutRecovery() {
        WorkoutManager.shared.recoverActiveSession()
    }
}

private enum HealthTypes {
    static var heartRate: HKQuantityType { HKQuantityType(.heartRate) }
    static var activeEnergy: HKQuantityType { HKQuantityType(.activeEnergyBurned) }
    static var distanceWalkingRunning: HKQuantityType { HKQuantityType(.distanceWalkingRunning) }
    static var distanceCycling: HKQuantityType { HKQuantityType(.distanceCycling) }
    static var distanceSwimming: HKQuantityType { HKQuantityType(.distanceSwimming) }
    static var stepCount: HKQuantityType { HKQuantityType(.stepCount) }
    static var beatsPerMinute: HKUnit { HKUnit.count().unitDivided(by: .minute()) }

    /// required for any workout session; the same whether or not the workout is saved
    static var share: Set<HKSampleType> { [HKObjectType.workoutType()] }
    static func read(_ types: Set<WorkoutHealthRead>) -> Set<HKObjectType> {
        Set(types.map { type -> HKObjectType in
            switch type {
            case .heartRate: return heartRate
            case .activeEnergy: return activeEnergy
            case .distanceWalkingRunning: return distanceWalkingRunning
            case .distanceCycling: return distanceCycling
            case .distanceSwimming: return distanceSwimming
            case .stepCount: return stepCount
            }
        })
    }
}

private extension WorkoutActivity {
    init(configuration: HKWorkoutConfiguration) {
        let isIndoor = configuration.locationType == .indoor
        switch configuration.activityType {
        case .walking: self = .walk
        case .running: self = isIndoor ? .indoorRun : .run
        case .cycling: self = isIndoor ? .indoorCycle : .cycle
        case .hiking: self = .hike
        case .swimming: self = configuration.swimmingLocationType == .openWater ? .openWaterSwim : .poolSwim
        case .traditionalStrengthTraining: self = .strength
        default: self = .other
        }
    }

    var healthKitType: HKWorkoutActivityType {
        switch self {
        case .walk: return .walking
        case .indoorRun,
             .run: return .running
        case .cycle,
             .indoorCycle: return .cycling
        case .hike: return .hiking
        case .openWaterSwim,
             .poolSwim: return .swimming
        case .strength: return .traditionalStrengthTraining
        case .other: return .other
        }
    }

    var locationType: HKWorkoutSessionLocationType {
        switch isOutdoor {
        case .some(true): return .outdoor
        case .some(false): return .indoor
        case .none: return .unknown
        }
    }

    /// a pool swim needs its lap length
    func configuration(poolLength: WorkoutPoolLength) -> HKWorkoutConfiguration {
        let configuration = HKWorkoutConfiguration()
        configuration.activityType = healthKitType
        configuration.locationType = locationType
        switch swimmingLocation {
        case .pool:
            configuration.swimmingLocationType = .pool
            configuration.lapLength = HKQuantity(unit: poolLength.isYards ? .yard() : .meter(), doubleValue: poolLength.length)
        case .openWater:
            configuration.swimmingLocationType = .openWater
        case nil:
            break
        }
        return configuration
    }
}

extension WKWaterResistanceRating {
    /// Swim-proof watches have Water Lock: WR50 and the Ultra's WR100, and any later rating; IPX7 (Series 1) has not.
    var hasWaterLock: Bool {
        switch self {
        case .ipx7: return false
        case .wr50,
             .wr100: return true
        @unknown default: return true
        }
    }
}
