import Algorithms
import Combine
import Foundation
import HealthKit
import LoopKit
import LoopKitUI
import MockKit
import MockKitUI
import os.log
import SwiftDate
import Swinject
import UserNotifications

protocol DeviceDataManager {
    var availableCGMManagers: [CGMManagerDescriptor] { get }
    var pumpManager: PumpManagerUI? { get }
    var pumpDisplayState: CurrentValueSubject<PumpDisplayState?, Never> { get }
    var pumpManagerStatus: CurrentValueSubject<PumpManagerStatus?, Never> { get }
    var bolusTrigger: PassthroughSubject<Bool, Never> { get }
    var manualTempBasal: PassthroughSubject<Bool, Never> { get }
    var errorSubject: PassthroughSubject<Error, Never> { get }
    var pumpName: CurrentValueSubject<String, Never> { get }
    var pumpExpiresAtDate: CurrentValueSubject<Date?, Never> { get }
    var recommendsLoop: AnyPublisher<Void, Never> { get }

    /// A pod change waiting for the user to name the new site (and, if the old pod came off early, why).
    /// Set on the device manager's queue when a pod is paired; cleared by `resolvePodChangeRequest`.
    var podChangeRequest: CurrentValueSubject<PodChangeRequest?, Never> { get }
    /// The site picked for the previous pod, to preselect the other side next time.
    var lastPodSite: PodSite? { get }
    /// Logs the answers (nil = not answered) and clears the request. Call on the main thread.
    func resolvePodChangeRequest(site: PodSite?, reason: PodEarlyRemovalReason?)

    // notify device manager when the app becomes active
    func didBecomeActive()

    func cgmInfo() -> GlucoseSourceInfo?

    func createBolusProgressReporter() -> DoseProgressReporter?

    func removePumpAsCGM()

    func removePump()

    var alertHistoryStorage: AlertHistoryStorage! { get }

    /// the user answered a device alert, tell the device
    func acknowledgeDeviceAlert(_ identity: AlertIdentity, recordIdentifier: String?) async
    func acknowledgeAllDeviceAlerts() async

    var cgmManager: CGMManager? { get }

    var availablePumpManagers: [PumpManagerDescriptor] { get }

    func setupCGMManager(
        withIdentifier identifier: String,
        prefersToSkipUserInteraction: Bool
    ) -> Swift.Result<SetupUIResult<CGMManagerViewController, CGMManager>, Error>

    func cgmManagerSettingsView(cgmManager: CGMManagerUI) -> CGMManagerViewController
    func pumpManagerSettingsView(pumpManager: PumpManagerUI) -> PumpManagerViewController

    func setupPumpManager(
        withIdentifier identifier: String,
        initialSettings settings: PumpManagerSetupSettings,
        allowedInsulinTypes: [InsulinType],
        prefersToSkipUserInteraction: Bool
    ) -> Swift.Result<SetupUIResult<PumpManagerViewController, PumpManager>, Error>
}

private let accessLock = NSRecursiveLock(label: "BaseDeviceDataManager.accessLock")

private let staticCGMManagers: [CGMManagerDescriptor] = [
    CGMManagerDescriptor(identifier: MockCGMManager.pluginIdentifier, localizedTitle: MockCGMManager.localizedTitle),
    CGMManagerDescriptor(identifier: AppGroupCGM.pluginIdentifier, localizedTitle: AppGroupCGM.localizedTitle)
]

private let staticCGMManagersByIdentifier: [String: CGMManager.Type] = [
    MockCGMManager.pluginIdentifier: MockCGMManager.self,
    AppGroupCGM.pluginIdentifier: AppGroupCGM.self
]

private let staticPumpManagersByIdentifier: [String: PumpManagerUI.Type] = [
    MockPumpManager.pluginIdentifier: MockPumpManager.self
]

private let availableStaticPumpManagers: [PumpManagerDescriptor] = [
    PumpManagerDescriptor(identifier: MockPumpManager.pluginIdentifier, localizedTitle: MockPumpManager.localizedTitle)
]

final class BaseDeviceDataManager: Injectable, DeviceDataManager {
    private let processQueue = DispatchQueue.markedQueue(label: "BaseDeviceDataManager.processQueue")
    @Injected() private var pumpHistoryStorage: PumpHistoryStorage!
    @Injected() var alertHistoryStorage: AlertHistoryStorage!
    @Injected() private var deviceAlertManager: DeviceAlertManager!
    @Injected() private var storage: FileStorage!
    @Injected() private var broadcaster: Broadcaster!
    @Injected() private var glucoseStorage: GlucoseStorage!
    @Injected() private var settingsManager: SettingsManager!
    @Injected() private var bloodGlucoseManager: BloodGlucoseManager!
    @Injected() private var bluetoothProvider: BluetoothStateManager!
    @Injected() private var calibrationService: CalibrationService!
    @Injected() private var router: Router!

    @Injected() private var appCoordinator: AppCoordinator!

    private let _recommendsLoop = PassthroughSubject<Void, Never>()

    var recommendsLoop: AnyPublisher<Void, Never> {
        _recommendsLoop.eraseToAnyPublisher()
    }

    private var lifetime = Lifetime()

    private let pluginManager = PluginManager()

    private var displayGlucoseUnitObservers = WeakSynchronizedSet<DisplayGlucoseUnitObserver>()

    @Injected() private var displayGlucosePreference: DisplayGlucosePreference!

    @Persisted(key: "BaseDeviceDataManager.lastEventDate") var lastEventDate: Date? = nil

    let bolusTrigger = PassthroughSubject<Bool, Never>()
    let errorSubject = PassthroughSubject<Error, Never>()
    let manualTempBasal = PassthroughSubject<Bool, Never>()

    @Published var cgmHasValidSensorSession: Bool = false

    var hasBLEHeartbeat: Bool {
        (pumpManager as? MockPumpManager) == nil
    }

    let pumpDisplayState = CurrentValueSubject<PumpDisplayState?, Never>(nil)
    let pumpManagerStatus = CurrentValueSubject<PumpManagerStatus?, Never>(nil)
    let pumpExpiresAtDate = CurrentValueSubject<Date?, Never>(nil)
    let pumpName = CurrentValueSubject<String, Never>("Pump")

    @Protected private var lastSavedPumpActivationDate: Date? = nil

    // MARK: - Pod change sheet

    let podChangeRequest = CurrentValueSubject<PodChangeRequest?, Never>(nil)
    @Persisted(key: "BaseDeviceDataManager.podChangeRequest") private var persistedPodChangeRequest: PodChangeRequest? = nil
    @Persisted(key: "BaseDeviceDataManager.lastPodSite") private(set) var lastPodSite: PodSite? = nil
    /// The pod we last saw (in memory, updated on every pump state update) and the copy in UserDefaults.
    @Protected private var podSnapshot: PodSnapshot? = nil
    @Protected private var storedPodSnapshot: PodSnapshot? = nil
    @Persisted(key: "BaseDeviceDataManager.podSnapshot") private var persistedPodSnapshot: PodSnapshot? = nil
    /// The pod tracked before `podSnapshot`, kept in case the new pod is seen with an activation date
    /// before the driver reports the replacement.
    @Persisted(key: "BaseDeviceDataManager.retiredPodSnapshot") private var retiredPodSnapshot: PodSnapshot? = nil

    // MARK: - CGM

    @PersistedProperty(key: "CGMManagerState") var rawCGMManager: CGMManager.RawValue?

    private(set) var cgmManager: CGMManager? {
        didSet {
            dispatchPrecondition(condition: .onQueue(.main))
            oldValue?.cgmManagerDelegate = nil
            oldValue?.delegateQueue = nil
            setupCGM()
            rawCGMManager = cgmManager?.rawValue
            UserDefaults.standard.clearLegacyCGMManagerRawValue()

            // A pump doubling as the CGM is the pump setter's business: either the pump is still there
            // (`removePumpAsCGM`) and its alerts must stay, or it is being removed too and the pump
            // setter retracts them once it is fully gone.
            if !(oldValue is PumpManagerUI) {
                retractAlertsOfRemovedDevice(oldValue?.pluginIdentifier)
            }
        }
    }

    // MARK: - Pump

    @PersistedProperty(key: "PumpManagerState") var rawPumpManager: PumpManager.RawValue?

    private(set) var pumpManager: PumpManagerUI? {
        didSet {
            dispatchPrecondition(condition: .onQueue(.main))
            oldValue?.pumpManagerDelegate = nil
            oldValue?.delegateQueue = nil

            // If the current CGMManager is a PumpManager, we clear it out.
            if cgmManager is PumpManagerUI {
                cgmManager = nil
            }

            setupPump()
            rawPumpManager = pumpManager?.rawValue
            UserDefaults.standard.clearLegacyPumpManagerRawValue()

            // After `cgmManager = nil` above, so a pump that was also the CGM is seen as fully gone.
            // The CGM setter leaves the retraction of a pump-as-CGM to us, so this runs exactly once.
            retractAlertsOfRemovedDevice(oldValue?.pluginIdentifier)
        }
    }

    /// A removed or replaced device will never retract its own alerts, so nothing else ever would: a
    /// pending record is kept forever, a fired repeating one is re-armed on every launch, and
    /// acknowledging it finds no responder. Takes them all down at the source - through the alert
    /// manager's queue, like every other mutation.
    ///
    /// Nothing happens while the identifier is still in use. A pump that doubles as the CGM goes
    /// through both setters; only the pump setter calls this for it, so removing it as a CGM
    /// (`removePumpAsCGM`) never wipes the alerts of the pump that is still there.
    private func retractAlertsOfRemovedDevice(_ managerIdentifier: String?) {
        guard let managerIdentifier,
              managerIdentifier != pumpManager?.pluginIdentifier,
              managerIdentifier != cgmManager?.pluginIdentifier
        else {
            return
        }

        warning(.deviceManager, "Device '\(managerIdentifier)' is gone - retracting its outstanding alerts")
        deviceAlertManager.retractAllAlerts(managerIdentifier: managerIdentifier)
    }

    init(resolver: Resolver) {
        injectServices(resolver)

        // Before the pump manager is restored: its first state update compares against these.
        podSnapshot = persistedPodSnapshot
        storedPodSnapshot = podSnapshot
        podChangeRequest.send(persistedPodChangeRequest)

        if let pumpManagerRawValue = rawPumpManager ?? UserDefaults.standard.legacyPumpManagerRawValue {
            pumpManager = pumpManagerFromRawValue(pumpManagerRawValue)
        } else {
            pumpManager = nil
        }

        if let cgmManagerRawValue = rawCGMManager ?? UserDefaults.standard.legacyCgmManagerRawValue {
            cgmManager = cgmManagerFromRawValue(cgmManagerRawValue)

            // Handle case of PumpManager providing CGM
            if cgmManager == nil, pumpManagerTypeFromRawValue(cgmManagerRawValue) != nil {
                cgmManager = pumpManager as? CGMManager
            }
        } else {
            cgmManager = nil
        }

        UIDevice.current.isBatteryMonitoringEnabled = true

        setupPump()
        setupCGM()

        appCoordinator.heartbeat
            .receive(on: processQueue)
            .sink { [weak self] _ in
                self?.heartbeat(forceRecommendLoop: true)
            }
            .store(in: &lifetime)

        displayGlucosePreference.$unit
            .receive(on: DispatchQueue.main)
            .sink { unit in
                self.notifyObserversOfDisplayGlucoseUnitChange(to: unit)
            }
            .store(in: &lifetime)
    }

    var availablePumpManagers: [PumpManagerDescriptor] {
        let pumpManagers = pluginManager.availablePumpManagers + availableStaticPumpManagers
        return pumpManagers.sorted(by: { $0.localizedTitle < $1.localizedTitle })
    }

    func setupPumpManager(
        withIdentifier identifier: String,
        initialSettings settings: PumpManagerSetupSettings,
        allowedInsulinTypes: [InsulinType],
        prefersToSkipUserInteraction: Bool
    ) -> Swift.Result<SetupUIResult<PumpManagerViewController, PumpManager>, Error> {
        switch setupPumpManagerUI(
            withIdentifier: identifier,
            initialSettings: settings,
            allowedInsulinTypes: allowedInsulinTypes,
            prefersToSkipUserInteraction: prefersToSkipUserInteraction
        ) {
        case let .failure(error):
            return .failure(error)
        case let .success(success):
            switch success {
            case var .userInteractionRequired(viewController):
                viewController.pumpManagerOnboardingDelegate = self
                return .success(.userInteractionRequired(viewController))
            case let .createdAndOnboarded(pumpManagerUI):
                return .success(.createdAndOnboarded(pumpManagerUI))
            }
        }
    }

    struct UnknownPumpManagerIdentifierError: Error {}

    func setupPumpManagerUI(
        withIdentifier identifier: String,
        initialSettings settings: PumpManagerSetupSettings,
        allowedInsulinTypes: [InsulinType],
        prefersToSkipUserInteraction: Bool = false
    ) -> Swift.Result<SetupUIResult<PumpManagerViewController, PumpManagerUI>, Error> {
        guard let pumpManagerUIType = pumpManagerTypeByIdentifier(identifier) else {
            return .failure(UnknownPumpManagerIdentifierError())
        }

        let result = pumpManagerUIType.setupViewController(
            initialSettings: settings,
            bluetoothProvider: bluetoothProvider,
            colorPalette: .default,
            allowDebugFeatures: true,
            prefersToSkipUserInteraction: prefersToSkipUserInteraction,
            allowedInsulinTypes: allowedInsulinTypes
        )

        if case let .createdAndOnboarded(pumpManagerUI) = result {
            pumpManagerOnboarding(didCreatePumpManager: pumpManagerUI)
            pumpManagerOnboarding(didOnboardPumpManager: pumpManagerUI)
        }

        return .success(result)
    }

    public func pumpManagerTypeByIdentifier(_ identifier: String) -> PumpManagerUI.Type? {
        pluginManager.getPumpManagerTypeByIdentifier(identifier) ?? staticPumpManagersByIdentifier[identifier]
    }

    private func pumpManagerTypeFromRawValue(_ rawValue: [String: Any]) -> PumpManagerUI.Type? {
        guard let managerIdentifier = rawValue["managerIdentifier"] as? String else {
            return nil
        }

        if let pumpManager = pumpManagerTypeByIdentifier(managerIdentifier) {
            return pumpManager
        }

        // see: https://github.com/LoopKit/Loop/pull/2426/changes

        /// The pumpManager was not found for managerIdentifier. If this was for an "Omnipod" (OmniKit) or
        /// "Omnipod-DASH" (OmniBLE), have the universal "Omni" pumpManager (OmnipodKit) handle instead.
        let OmniStr = "Omni"
        if managerIdentifier.hasPrefix(OmniStr) {
            return pumpManagerTypeByIdentifier(OmniStr)
        }

        return nil
    }

    func pumpManagerFromRawValue(_ rawValue: [String: Any]) -> PumpManagerUI? {
        guard let rawState = rawValue["state"] as? PumpManager.RawStateValue,
              let Manager = pumpManagerTypeFromRawValue(rawValue)
        else {
            return nil
        }

        return Manager.init(rawState: rawState) as? PumpManagerUI
    }

    private func updatePumpData(completion: @escaping () -> Void) {
        guard let pumpManager = pumpManager else {
            debug(.deviceManager, "Pump is not set, skip updating")
            completion()
            return
        }
        guard pumpManager.isOnboarded else {
            debug(.deviceManager, "Pump is not onboarded, skip updating")
            completion()
            return
        }

        debug(.deviceManager, "Start updating the pump data")
        processQueue.safeSync {
            pumpManager.ensureCurrentPumpData { _ in
                debug(.deviceManager, "Pump data updated.")
                // directly in loop() function
                //        guard !loopInProgress else {
                //            warning(.deviceManager, "Loop already in progress. Skip recommendation.")
                //            return
                //        }

                completion()
            }
        }
    }

    private func processCGMReadingResult(
        readingResult: CGMReadingResult,
        completion: @escaping ([BloodGlucose]) -> Void
    ) {
//        debug(.deviceManager, "Process CGM Reading Result launched")
        switch readingResult {
        case let .newData(values):
            var sessionStart: Date?
            var allowCalibrations: Bool
            if let cgmManager = cgmManager {
                sessionStart = KnownPlugins.sessionStart(cgmManager: cgmManager)
                allowCalibrations = KnownPlugins.allowCalibrations(for: cgmManager) && !calibrationService.calibrations.isEmpty
            } else {
                allowCalibrations = false
            }

            let bloodGlucose = values.map { newGlucoseSample -> BloodGlucose in
                let quantity = newGlucoseSample.quantity
                let mgdl = quantity.doubleValue(for: .milligramsPerDeciliter)
                let uncalibrated = Int(mgdl)

                let value = allowCalibrations ?
                    Int(calibrationService.calibrate(value: mgdl)) :
                    Int(mgdl)

                let dateRoundedTo1Second = newGlucoseSample.date.roundedTo1Second
                return BloodGlucose(
                    _id: UUID().uuidString,
                    sgv: value,
                    direction: .init(trendType: newGlucoseSample.trend),
                    date: Decimal(Int(dateRoundedTo1Second.timeIntervalSince1970 * 1000)),
                    dateString: dateRoundedTo1Second,
                    unfiltered: Decimal(value),
                    uncalibrated: Decimal(uncalibrated),
                    filtered: nil,
                    noise: nil,
                    glucose: value,
                    type: "sgv",
                    sessionStartDate: sessionStart,
                )
            }

            completion(bloodGlucose)
        case .unreliableData:
            warning(.deviceManager, "CGM Manager - unreliable data")
            completion([])
        case .noData:
            completion([])
        case let .error(error):
            warning(
                .deviceManager,
                "CGM Manager - reading error: \(String(describing: error))"
            )
            errorSubject.send(error)
            completion([])
        }
        updatePumpManagerBLEHeartbeatPreference()
    }

    var availableCGMManagers: [CGMManagerDescriptor] {
        var availableCGMManagers = pluginManager.availableCGMManagers + staticCGMManagers
        if let pumpManagerAsCGMManager = pumpManager as? CGMManager {
            availableCGMManagers.append(CGMManagerDescriptor(
                identifier: pumpManagerAsCGMManager.pluginIdentifier,
                localizedTitle: pumpManagerAsCGMManager.localizedTitle
            ))
        }
        return availableCGMManagers.sorted(by: { $0.localizedTitle < $1.localizedTitle })
    }

    func setupCGMManager(withIdentifier identifier: String, prefersToSkipUserInteraction: Bool = false) -> Swift
        .Result<SetupUIResult<CGMManagerViewController, CGMManager>, Error>
    {
        if let cgmManager = setupCGMManagerFromPumpManager(withIdentifier: identifier) {
            return .success(.createdAndOnboarded(cgmManager))
        }

        switch setupCGMManagerUI(withIdentifier: identifier, prefersToSkipUserInteraction: prefersToSkipUserInteraction) {
        case let .failure(error):
            return .failure(error)
        case let .success(success):
            switch success {
            case var .userInteractionRequired(viewController):
                viewController.cgmManagerOnboardingDelegate = self
                return .success(.userInteractionRequired(viewController))
            case let .createdAndOnboarded(cgmManagerUI):
                return .success(.createdAndOnboarded(cgmManagerUI))
            }
        }
    }

    func cgmManagerSettingsView(cgmManager: CGMManagerUI) -> CGMManagerViewController {
        var vc = cgmManager.settingsViewController(
            bluetoothProvider: bluetoothProvider,
            displayGlucosePreference: displayGlucosePreference,
            colorPalette: .default,
            allowDebugFeatures: true
        )
        vc.cgmManagerOnboardingDelegate = self
        return vc
    }

    func pumpManagerSettingsView(pumpManager: PumpManagerUI) -> PumpManagerViewController {
        var vc = pumpManager.settingsViewController(
            bluetoothProvider: bluetoothProvider,
            colorPalette: .default,
            allowDebugFeatures: true,
            allowedInsulinTypes: [.apidra, .humalog, .novolog, .fiasp, .lyumjev]
        )
        vc.pumpManagerOnboardingDelegate = self
        return vc
    }

    func removePumpAsCGM() {
        if cgmManager is PumpManagerUI, cgmManager?.pluginIdentifier == pumpManager?.pluginIdentifier {
            cgmManager = nil
        }
    }

    func removePump() {
        DispatchQueue.main.async {
            self.pumpManager = nil
        }
    }

    struct UnknownCGMManagerIdentifierError: Error {}

    fileprivate func setupCGMManagerUI(withIdentifier identifier: String, prefersToSkipUserInteraction: Bool) -> Swift
        .Result<SetupUIResult<CGMManagerViewController, CGMManagerUI>, Error>
    {
        guard let cgmManagerUIType = cgmManagerTypeByIdentifier(identifier) else {
            return .failure(UnknownCGMManagerIdentifierError())
        }

        let result = cgmManagerUIType.setupViewController(
            bluetoothProvider: bluetoothProvider,
            displayGlucosePreference: displayGlucosePreference,
            colorPalette: .default,
            allowDebugFeatures: true,
            prefersToSkipUserInteraction: prefersToSkipUserInteraction
        )

        if case let .createdAndOnboarded(cgmManagerUI) = result {
            cgmManagerOnboarding(didCreateCGMManager: cgmManagerUI)
            cgmManagerOnboarding(didOnboardCGMManager: cgmManagerUI)
        }

        return .success(result)
    }

    func cgmManagerTypeByIdentifier(_ identifier: String) -> CGMManagerUI.Type? {
        pluginManager.getCGMManagerTypeByIdentifier(identifier) ?? staticCGMManagersByIdentifier[identifier] as? CGMManagerUI.Type
    }

    public func setupCGMManagerFromPumpManager(withIdentifier identifier: String) -> CGMManager? {
        guard identifier == pumpManager?.pluginIdentifier, let cgmManager = pumpManager as? CGMManager else {
            return nil
        }

        // We have a pump that is a CGM!
        self.cgmManager = cgmManager
        return cgmManager
    }

    private func cgmManagerTypeFromRawValue(_ rawValue: [String: Any]) -> CGMManager.Type? {
        guard let managerIdentifier = rawValue["managerIdentifier"] as? String else {
            return nil
        }

        return cgmManagerTypeByIdentifier(managerIdentifier)
    }

    func cgmManagerFromRawValue(_ rawValue: [String: Any]) -> CGMManagerUI? {
        guard let rawState = rawValue["state"] as? CGMManager.RawStateValue,
              let Manager = cgmManagerTypeFromRawValue(rawValue)
        else {
            return nil
        }

        return Manager.init(rawState: rawState) as? CGMManagerUI
    }

    func createBolusProgressReporter() -> DoseProgressReporter? {
        pumpManager?.createBolusProgressReporter(reportingOn: processQueue)
    }

    // MARK: loop

    private func heartbeat(forceRecommendLoop: Bool) {
        processQueue.safeSync {
            fetchNewDataFromCgm { readingResult in
                self.processCGMReadingResultAndLoop(readingResult: readingResult, forceRecommendLoop: forceRecommendLoop)
            }
        }
    }

    private func processCGMReadingResultAndLoop(readingResult: CGMReadingResult, forceRecommendLoop: Bool) {
        processQueue.safeSync {
            self.processCGMReadingResult(readingResult: readingResult) { bloodGlucose in
                self.processReceivedBloodGlucose(bloodGlucose: bloodGlucose, forceRecommendLoop: forceRecommendLoop)
            }
        }
    }

    private func processReceivedBloodGlucose(bloodGlucose: [BloodGlucose], forceRecommendLoop: Bool) {
        // storeNewBloodGlucose runs in queue.async with callback so that we don't block the CGM manager
        bloodGlucoseManager.storeNewBloodGlucose(bloodGlucose: bloodGlucose) { newGlucoseStored in
            if newGlucoseStored || forceRecommendLoop {
                guard !self.appCoordinator.isLooping.value else {
                    debug(
                        .deviceManager,
                        "new glucose saved, but the loop is already in progress - skipping pump sync and loop recommendation"
                    )
                    return
                }
                self.processQueue.safeSync {
                    self.updatePumpData {
                        self._recommendsLoop.send(())
                    }
                }
            }
        }
    }

    private func fetchNewDataFromCgm(_ completion: @escaping (CGMReadingResult) -> Void) {
        guard let cgmManager = cgmManager else {
            completion(.noData)
            return
        }
        cgmManager.fetchNewDataIfNeeded(completion)
    }

    func refreshDeviceData() {
        processQueue.async {
            guard let pumpManager = self.pumpManager, pumpManager.isOnboarded else {
                return
            }
            self.updatePumpData {}
        }
    }
}

// MARK: - PumpManagerDelegate

extension BaseDeviceDataManager: PumpManagerDelegate {
    /// UTC ISO-8601 for the "Pump lifecycle:" log line (pump-side event dates).
    static let lifecycleDateFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    func pumpManagerPumpWasReplaced(_ pumpManager: PumpManager) {
        debug(.deviceManager, "pumpManagerPumpWasReplaced")
        preparePodChangeRequest(for: pumpManager)
    }

    var detectedSystemTimeOffset: TimeInterval {
        // TODO: [loopkit] loop has this:
        // trustedTimeChecker.detectedSystemTimeOffset
        // but is it even used by any real device manager?
        0
    }

    func pumpManager(_ pumpManager: PumpManager, didAdjustPumpClockBy adjustment: TimeInterval) {
        debug(.deviceManager, "PumpManager \(pumpManager.pluginIdentifier) didAdjustPumpClockBy \(adjustment)")
    }

    func pumpManagerDidUpdateState(_ pumpManager: PumpManager) {
        let raw = pumpManager.rawValue
        rawPumpManager = raw
        if self.pumpManager == nil, let newPumpManager = pumpManager as? PumpManagerUI {
            self.pumpManager = newPumpManager
        }
        pumpName.send(pumpManager.localizedTitle)
        refreshPumpExpirationInfo(from: pumpManager)
        // The pod's state was serialised just above; hand that copy on rather than building it again.
        trackPodSnapshot(from: pumpManager, podRaw: (raw["state"] as? [String: Any])?["podState"] as? [String: Any])
    }

    func pumpManagerBLEHeartbeatDidFire(_: PumpManager) {
        dispatchPrecondition(condition: .onQueue(processQueue))
        debug(.deviceManager, "PumpManager:\(String(describing: type(of: pumpManager))) did fire heartbeat")
        heartbeat(forceRecommendLoop: false)
    }

    func pumpManagerMustProvideBLEHeartbeat(_: PumpManager) -> Bool {
        dispatchPrecondition(condition: .onQueue(processQueue))
        return pumpManagerMustProvideBLEHeartbeat
    }

    func pumpManager(_ pumpManager: PumpManager, didUpdate status: PumpManagerStatus, oldStatus: PumpManagerStatus) {
        dispatchPrecondition(condition: .onQueue(processQueue))
        debug(.deviceManager, "New pump status Bolus: \(status.bolusState)")
        debug(.deviceManager, "New pump status Basal: \(String(describing: status.basalDeliveryState))")

        if case .inProgress = status.bolusState {
            bolusTrigger.send(true)
        } else {
            bolusTrigger.send(false)
        }

        if status.insulinType != oldStatus.insulinType {
            settingsManager.updateInsulinCurve(status.insulinType)
        }

        let batteryPercent = Int((status.pumpBatteryChargeRemaining ?? 1) * 100)
        let battery = Battery(
            percent: batteryPercent,
            voltage: nil,
            string: batteryPercent >= 10 ? .normal : .low,
            display: pumpManager.status.pumpBatteryChargeRemaining != nil
        )
        storage.save(battery, as: OpenAPS.Monitor.battery)
        broadcaster.notify(PumpBatteryObserver.self, on: processQueue) {
            $0.pumpBatteryDidChange(battery)
        }
        broadcaster.notify(PumpTimeZoneObserver.self, on: processQueue) {
            $0.pumpTimeZoneDidChange(status.timeZone)
        }

        if let reservoir = KnownPlugins.pumpReservoir(pumpManager) {
            storage.save(reservoir, as: OpenAPS.Monitor.reservoir)
            broadcaster.notify(PumpReservoirObserver.self, on: processQueue) {
                $0.pumpReservoirDidChange(reservoir)
            }
        }

        if KnownPlugins.isManualTempBasalActive(pumpManager) ?? false {
            debug(.deviceManager, "manual temp basal")
            manualTempBasal.send(true)
        } else {
            manualTempBasal.send(false)
        }

        refreshPumpExpirationInfo(from: pumpManager)

        pumpManagerStatus.value = status
        if status.deliveryIsUncertain != oldStatus.deliveryIsUncertain {
            debug(.deviceManager, "delivery is uncertain: \(status)")
        }
    }

    func pumpManagerWillDeactivate(_ pumpManager: PumpManager) {
        dispatchPrecondition(condition: .onQueue(processQueue))
        debug(.deviceManager, "Pump manager with identifier '\(pumpManager.pluginIdentifier)' will deactivate")

        DispatchQueue.main.async {
            self.pumpManager = nil
        }
    }

    func pumpManager(_: PumpManager, didUpdatePumpRecordsBasalProfileStartEvents pumpRecordsBasalProfileStartEvents: Bool) {
        debug(
            .deviceManager,
            "PumpManager:\(String(describing: type(of: pumpManager))) did update pumpRecordsBasalProfileStartEvents to \(String(describing: pumpRecordsBasalProfileStartEvents))"
        )
    }

    func pumpManager(_: PumpManager, didError error: PumpManagerError) {
        dispatchPrecondition(condition: .onQueue(processQueue))
        debug(.deviceManager, "error: \(error.localizedDescription), reason: \(String(describing: error.failureReason))")
        errorSubject.send(error)
    }

    func pumpManager(
        _: any LoopKit.PumpManager,
        hasNewPumpEvents events: [LoopKit.NewPumpEvent],
        lastReconciliation _: Date?,
        replacePendingEvents _: Bool,
        completion: @escaping ((any Error)?) -> Void
    ) {
        dispatchPrecondition(condition: .onQueue(processQueue))
        debug(.deviceManager, "New pump events:\n\(events.map(\.title).joined(separator: "\n"))")

        // The titles above are localized and carry no event date. Log the site / reservoir
        // lifecycle events once more in a locale-free form with the pump-side date, so the
        // uploaded logs can place pod changes, set changes and refills on every pump type.
        for event in events {
            switch event.type {
            case .prime,
                 .replaceComponent,
                 .rewind:
                debug(
                    .deviceManager,
                    "Pump lifecycle: \(event.type!.rawValue) at \(Self.lifecycleDateFormatter.string(from: event.date)) title=\(event.title)"
                )
            default:
                break
            }
        }

        pumpHistoryStorage.storePumpEvents(events)
        lastEventDate = events.last?.date
        completion(nil)
    }

    func pumpManager(
        _: PumpManager,
        didReadReservoirValue units: Double,
        at date: Date,
        completion: @escaping (Result<
            (newValue: ReservoirValue, lastValue: ReservoirValue?, areStoredValuesContinuous: Bool),
            Error
        >) -> Void
    ) {
        dispatchPrecondition(condition: .onQueue(processQueue))
        debug(.deviceManager, "Reservoir Value \(units), at: \(date)")
        storage.save(Decimal(units), as: OpenAPS.Monitor.reservoir)
        broadcaster.notify(PumpReservoirObserver.self, on: processQueue) {
            $0.pumpReservoirDidChange(Decimal(units))
        }

        completion(.success((
            newValue: Reservoir(startDate: Date(), unitVolume: units),
            lastValue: nil,
            areStoredValuesContinuous: true
        )))
    }

    func pumpManager(
        _: any LoopKit.PumpManager,
        didRequestBasalRateScheduleChange _: LoopKit.BasalRateSchedule,
        completion: @escaping ((any Error)?) -> Void
    ) {
        // TODO: [loopkit] should we do anything here?
        // from loop:
        // saveUpdatedBasalRateSchedule(basalRateSchedule)
        completion(nil)
    }

    private var pumpManagerMustProvideBLEHeartbeat: Bool {
        /// Controls the management of the RileyLink timer tick, which is a reliably-changing BLE
        /// characteristic which can cause the app to wake. For most users, the G5 Transmitter and
        /// G4 Receiver are reliable as hearbeats, but users who find their resources extremely constrained
        /// due to greedy apps or older devices may choose to always enable the timer by always setting `true`
        !(cgmManager?.providesBLEHeartbeat == true)
    }

    func startDateToFilterNewPumpEvents(for _: PumpManager) -> Date {
        lastEventDate?.addingTimeInterval(-15.minutes.timeInterval) ?? Date().addingTimeInterval(-2.hours.timeInterval)
    }

    var automaticDosingEnabled: Bool {
        // none of the actual pump plugins seem to even read this var
        true
    }
}

// MARK: - DeviceManagerDelegate

extension BaseDeviceDataManager: DeviceManagerDelegate {
    func issueAlert(_ alert: Alert) {
        deviceAlertManager.issueAlert(alert)
    }

    func retractAlert(identifier: Alert.Identifier) {
        deviceAlertManager.retractAlert(identifier: identifier)
    }

    func deviceManager(_ manager: DeviceManager, recordAnalyticsEvent name: String, properties: [AnyHashable: Any]?) {
        // OmnipodKit reports "Pod Paired" and "Pod Ended" (lifetimeHours from the pod's own clock,
        // reason = fault / deactivated / discarded, faultCode) through this hook; LoopKit's default
        // implementation drops them. One line per event, keys sorted so the format is stable.
        let kv = (properties ?? [:])
            .map { "\($0.key)=\($0.value)" }
            .sorted()
            .joined(separator: " ")
        debug(.deviceManager, "Device analytics [\(manager.pluginIdentifier)] \(name): \(kv)")
    }

    func deviceManager(
        _: LoopKit.DeviceManager,
        logEventForDeviceIdentifier deviceIdentifier: String?,
        type: LoopKit.DeviceLogEntryType,
        message: String,
        completion: ((Error?) -> Void)?
    ) {
        debug(.deviceManager, "Device \(deviceIdentifier ?? "?") [\(type.rawValue)]: \(message)")
        completion?(nil)
    }
}

// MARK: - CGMManagerDelegate

extension BaseDeviceDataManager: CGMManagerDelegate {
    func startDateToFilterNewData(for _: CGMManager) -> Date? {
        dispatchPrecondition(condition: .onQueue(processQueue))

        return glucoseStorage.latestDate()
//            .map { $0.addingTimeInterval(-10.minutes.timeInterval) } // additional time to calculate directions
    }

    func cgmManagerWantsDeletion(_ manager: CGMManager) {
        dispatchPrecondition(condition: .onQueue(processQueue))
        debug(.deviceManager, "CGM Manager with identifier \(manager.pluginIdentifier) wants deletion")
        DispatchQueue.main.async {
            if let cgmManagerUI = self.cgmManager as? CGMManagerUI {
                self.removeDisplayGlucoseUnitObserver(cgmManagerUI)
            }
            self.cgmManager = nil
            self.displayGlucoseUnitObservers.cleanupDeallocatedElements()
        }
    }

    func cgmManager(_: CGMManager, hasNew readingResult: CGMReadingResult) {
        dispatchPrecondition(condition: .onQueue(processQueue))
        // TODO: [loopkit] remove this debug log?
        debug(.deviceManager, "hasNew readingResult: \(readingResult)")
        processCGMReadingResultAndLoop(readingResult: readingResult, forceRecommendLoop: false)
    }

    func cgmManager(_: LoopKit.CGMManager, hasNew events: [PersistedCgmEvent]) {
        for event in events {
            if event.type == .sensorStart {
                // libre manager emits sensorStart when it detects a new sensor
                // the calibration service subscribes to this event to clear calibrations
                UserNotifications.NotificationCenter.default.post(name: .newSensorDetected, object: nil)
            }
        }
    }

    func cgmManagerDidUpdateState(_ manager: CGMManager) {
        dispatchPrecondition(condition: .onQueue(processQueue))
        rawCGMManager = manager.rawValue
        appCoordinator.setShouldUploadGlucose(manager.shouldSyncToRemoteService)
        // The G7 session length (10 vs 15 days) is only known after the sensor has connected.
        appCoordinator.setSensorDays(KnownPlugins.cgmExpirationByPluginIdentifier(manager))
    }

    func credentialStoragePrefix(for _: CGMManager) -> String {
        // return string unique to this instance of the CGMManager
        UUID().uuidString
    }

    func cgmManager(_: CGMManager, didUpdate status: CGMManagerStatus) {
        DispatchQueue.main.async {
            if self.cgmHasValidSensorSession != status.hasValidSensorSession {
                self.cgmHasValidSensorSession = status.hasValidSensorSession
            }
        }
    }
}

// MARK: - Device alert acknowledgement

extension BaseDeviceDataManager {
    /// Must only ever be reached from a real user gesture, never automatically when an alert arrives:
    /// on a pod this is what stops the physical beeping.
    func acknowledgeDeviceAlert(_ identity: AlertIdentity, recordIdentifier: String? = nil) async {
        // Captured before the device is told, and never re-read afterwards: an Omnipod round trip takes
        // seconds, and the device may re-issue the same alert while it is in flight. Only what the user
        // could have seen when they answered is acknowledged - a record issued after this point keeps
        // its badge, its notification and its card.
        var recordIdentifiers = await deviceAlertManager.outstandingAlerts()
            .filter { $0.identity == identity }
            .map(\.storageIdentifier)
        if let recordIdentifier, !recordIdentifiers.contains(recordIdentifier) {
            // A notification delivered while the app was down has no `firedDate` yet, so it is not
            // outstanding at this point - `alertWasAcknowledged` stamps it due first.
            recordIdentifiers.append(recordIdentifier)
        }
        await acknowledgeDeviceAlert(
            identity,
            recordIdentifiers: recordIdentifiers,
            recordIdentifier: recordIdentifier
        )
    }

    func acknowledgeAllDeviceAlerts() async {
        // `outstandingAlerts()` also returns already-acknowledged repeating alerts; skip those so we
        // don't re-send acknowledgements the device has already received (same gate as the badge).
        let unacknowledged = await deviceAlertManager.outstandingAlerts().filter { $0.acknowledgedDate == nil }
        // One device call per alert, carrying that alert's records: the same alert may have several
        // outstanding issues, and each has to be stamped.
        let byIdentity = Dictionary(grouping: unacknowledged, by: \.identity)
        for (identity, alerts) in byIdentity {
            await acknowledgeDeviceAlert(
                identity,
                recordIdentifiers: alerts.map(\.storageIdentifier),
                recordIdentifier: nil
            )
        }
    }

    private func acknowledgeDeviceAlert(
        _ identity: AlertIdentity,
        recordIdentifiers: [String],
        recordIdentifier: String?
    ) async {
        let error = await tellDeviceAlertWasAcknowledged(identity)
        await deviceAlertManager.alertWasAcknowledged(
            identity,
            recordIdentifiers: recordIdentifiers,
            recordIdentifier: recordIdentifier,
            failure: error?.localizedDescription
        )
    }

    private func tellDeviceAlertWasAcknowledged(_ identity: AlertIdentity) async -> Error? {
        // `pumpManager` / `cgmManager` are only ever written on the main thread, so that is where the
        // responder is picked.
        let alertResponder: AlertResponder? = await MainActor.run {
            if let pumpManager = self.pumpManager, identity.managerIdentifier == pumpManager.pluginIdentifier {
                return pumpManager
            } else if let cgmManager = self.cgmManager, identity.managerIdentifier == cgmManager.pluginIdentifier {
                return cgmManager
            }
            return nil
        }

        guard let alertResponder else {
            // The device is gone or replaced, so nothing can be told. Returning no error acknowledges
            // the alert locally - the user has seen it, and there is nothing to come back to.
            warning(
                .deviceManager,
                "No responder for alert [\(identity.managerIdentifier)/\(identity.alertIdentifier)], acknowledged locally"
            )
            return nil
        }

        // protect against the completion being called more than once
        let once = AcknowledgementOnce()
        return await withCheckedContinuation { continuation in
            once.arm(continuation)
            alertResponder.acknowledgeAlert(alertIdentifier: identity.alertIdentifier) { error in
                guard once.finish(error) else {
                    warning(
                        .deviceManager,
                        "Duplicate acknowledgement completion for alert [\(identity.managerIdentifier)/\(identity.alertIdentifier)], ignored (error: \(error?.localizedDescription ?? "none"))"
                    )
                    return
                }
            }
        }
    }
}

/// Resumes an acknowledgement continuation exactly once, whichever thread gets there first.
private final class AcknowledgementOnce: @unchecked Sendable {
    private let lock = NSLock(label: "acknowledgeDeviceAlert")
    private var continuation: CheckedContinuation<Error?, Never>?

    func arm(_ continuation: CheckedContinuation<Error?, Never>) {
        lock.perform { self.continuation = continuation }
    }

    /// Returns `true` if this call resumed the continuation, `false` if a previous call already did.
    func finish(_ error: Error?) -> Bool {
        let continuation: CheckedContinuation<Error?, Never>? = lock.perform {
            defer { self.continuation = nil }
            return self.continuation
        }
        guard let continuation else { return false }
        continuation.resume(returning: error)
        return true
    }
}

// MARK: Others

protocol PumpReservoirObserver {
    func pumpReservoirDidChange(_ reservoir: Decimal)
}

protocol PumpBatteryObserver {
    func pumpBatteryDidChange(_ battery: Battery)
}

protocol PumpTimeZoneObserver {
    func pumpTimeZoneDidChange(_ timezone: TimeZone)
}

extension BaseDeviceDataManager {
    func didBecomeActive() {
        updatePumpManagerBLEHeartbeatPreference()
    }

    func updatePumpManagerBLEHeartbeatPreference() {
        pumpManager?.setMustProvideBLEHeartbeat(pumpManagerMustProvideBLEHeartbeat)
    }

    func cgmInfo() -> GlucoseSourceInfo? {
        guard let cgmManager = self.cgmManager else { return nil }
        return KnownPlugins.cgmInfo(for: cgmManager)
    }
}

// MARK: - CGMManagerOnboardingDelegate

extension BaseDeviceDataManager: CGMManagerOnboardingDelegate {
    func cgmManagerOnboarding(didCreateCGMManager cgmManager: CGMManagerUI) {
        debug(.deviceManager, "CGM manager with identifier '\(cgmManager.pluginIdentifier)' created")
        self.cgmManager = cgmManager
    }

    func cgmManagerOnboarding(didOnboardCGMManager cgmManager: CGMManagerUI) {
        precondition(cgmManager.isOnboarded)
        debug(.deviceManager, "CGM manager with identifier '\(cgmManager.pluginIdentifier)' onboarded")

        // TODO: [loopkit] is this correct?
        DispatchQueue.main.async {
            self.refreshDeviceData()
        }
    }
}

// MARK: - PumpManagerOnboardingDelegate

extension BaseDeviceDataManager: PumpManagerOnboardingDelegate {
    func pumpManagerOnboarding(didCreatePumpManager pumpManager: PumpManagerUI) {
        debug(.deviceManager, "Pump manager with identifier '\(pumpManager.pluginIdentifier)' created")
        self.pumpManager = pumpManager
        if let insulinType = pumpManager.status.insulinType {
            settingsManager.updateInsulinCurve(insulinType)
        }
    }

    func pumpManagerOnboarding(didOnboardPumpManager pumpManager: PumpManagerUI) {
        precondition(pumpManager.isOnboarded)
        debug(.deviceManager, "Pump manager with identifier '\(pumpManager.pluginIdentifier)' onboarded")

        DispatchQueue.main.async {
            self.refreshDeviceData()
        }
    }

    func pumpManagerOnboarding(didPauseOnboarding _: PumpManagerUI) {}
}

// MARK: - PersistedAlertStore

extension BaseDeviceDataManager: PersistedAlertStore {
    // none of the device managers ever calls any of these functions ¯\_(ツ)_/¯

    func doesIssuedAlertExist(identifier _: Alert.Identifier, completion: @escaping (Result<Bool, Error>) -> Void) {
        completion(.success(false))
    }

    func lookupAllUnretracted(managerIdentifier _: String, completion: @escaping (Result<[PersistedAlert], Error>) -> Void) {
        completion(.success([]))
    }

    func lookupAllUnacknowledgedUnretracted(
        managerIdentifier _: String,
        completion: @escaping (Result<[PersistedAlert], Error>) -> Void
    ) {
        completion(.success([]))
    }

    func recordRetractedAlert(_: Alert, at _: Date) {}
}

private extension BaseDeviceDataManager {
    func setupCGM() {
        dispatchPrecondition(condition: .onQueue(.main))

        // Queue first: a driver that notifies between the two assignments would otherwise deliver
        // the callback on its default (main) queue, and the delegate methods trap off processQueue.
        cgmManager?.delegateQueue = processQueue
        cgmManager?.cgmManagerDelegate = self

        updatePumpManagerBLEHeartbeatPreference()
        if let cgmManager = cgmManager {
            cgmHasValidSensorSession = cgmManager.cgmManagerStatus.hasValidSensorSession
        } else {
            cgmHasValidSensorSession = false
        }

        appCoordinator.setShouldUploadGlucose(cgmManager?.shouldSyncToRemoteService ?? false)
        appCoordinator.setSensorDays(KnownPlugins.cgmExpirationByPluginIdentifier(cgmManager))

        if let cgmManagerUI = cgmManager as? CGMManagerUI {
            addDisplayGlucoseUnitObserver(cgmManagerUI)
        }
    }

    func setupPump() {
        dispatchPrecondition(condition: .onQueue(.main))

        // Queue first, for the same reason as in setupCGM().
        pumpManager?.delegateQueue = processQueue
        pumpManager?.pumpManagerDelegate = self

        if let pumpManager = pumpManager {
            updatePumpManagerBLEHeartbeatPreference()

            pumpDisplayState.value = PumpDisplayState(name: pumpManager.localizedTitle, image: pumpManager.smallImage)
            pumpManagerStatus.value = pumpManager.status
            pumpName.send(pumpManager.localizedTitle)
            pumpExpiresAtDate.send(KnownPlugins.pumpExpirationDate(pumpManager))
        } else {
            pumpDisplayState.value = nil
            pumpManagerStatus.value = nil
            pumpExpiresAtDate.send(nil)
            pumpName.send("")
        }
    }

    // Not guaranteed to be on `processQueue` - some pump managers call `pumpManagerDidUpdateState`
    // directly - so this must not touch anything that requires it (e.g. `broadcaster`).
    private func refreshPumpExpirationInfo(from pumpManager: PumpManager) {
        let expiresAt = KnownPlugins.pumpExpirationDate(pumpManager)
        if pumpExpiresAtDate.value != expiresAt {
            pumpExpiresAtDate.send(expiresAt)
        }

        if let activatedAt = KnownPlugins.pumpActivationDate(pumpManager), lastSavedPumpActivationDate != activatedAt {
            lastSavedPumpActivationDate = activatedAt
            storage.save(activatedAt, as: OpenAPS.Monitor.podAge)
        }
    }

    // MARK: - Pod change sheet

    /// Remembers the pod in place so the next pod change can tell whether it came off early. The in-memory
    /// copy follows every state update; UserDefaults is written only when something other than the
    /// last-seen time changed, when the stored last-seen time is over 30 min old, or when the pod goes away.
    /// Omnipod only - other pumps return at the first guard. Not guaranteed to be on `processQueue`.
    private func trackPodSnapshot(from pumpManager: PumpManager, podRaw: [String: Any]? = nil) {
        guard KnownPlugins.isOmnipod(pumpManager) else { return }

        let tracked = podSnapshot
        guard let current = KnownPlugins.omnipodSnapshot(
            pumpManager,
            seenAt: Date(),
            knownFaulted: tracked?.faulted == true,
            podRaw: podRaw
        ) else {
            // No pod (deactivated, discarded, or the new one is still pairing): store the last sighting
            // of the old pod so a restart before the replacement does not lose it.
            if let tracked, tracked != storedPodSnapshot {
                persistedPodSnapshot = tracked
                storedPodSnapshot = tracked
            }
            return
        }

        if let tracked, tracked.activatedAt != current.activatedAt {
            // A different pod is in place before the replacement was handled: keep the old one for it.
            retiredPodSnapshot = tracked
        }
        podSnapshot = current

        let stored = storedPodSnapshot
        let needsWrite: Bool
        if let stored {
            needsWrite = !stored.sameState(as: current) || current.lastSeen.timeIntervalSince(stored.lastSeen) > 30 * 60
        } else {
            needsWrite = true
        }
        if needsWrite {
            persistedPodSnapshot = current
            storedPodSnapshot = current
        }
    }

    /// A new pod was paired: decide whether to ask why the previous one came off, then raise the sheet.
    /// Called on `processQueue`. Never touches dosing.
    private func preparePodChangeRequest(for pumpManager: PumpManager) {
        guard KnownPlugins.isOmnipod(pumpManager) else { return }

        let now = Date()
        let newActivatedAt = KnownPlugins.pumpActivationDate(pumpManager)
        let tracked = podSnapshot
        let retired = retiredPodSnapshot
        let previous: PodSnapshot?
        if let tracked, tracked.activatedAt != newActivatedAt {
            previous = tracked
        } else if let retired, retired.activatedAt != newActivatedAt {
            previous = retired
        } else {
            previous = nil
        }

        var earlyRemoval: PodEarlyRemoval?
        if let previous, previous.wasRemovedEarly(asOf: now) {
            earlyRemoval = PodEarlyRemoval(
                activatedAt: previous.activatedAt,
                ageHours: max(0, Int(previous.lastSeen.timeIntervalSince(previous.activatedAt) / 3600))
            )
        }
        // A pairing retried after a failure reports the replacement again; keep the first answer's question.
        if earlyRemoval == nil, let pending = podChangeRequest.value, !pending.isExpired(at: now) {
            earlyRemoval = pending.earlyRemoval
        }

        // From here on the snapshot follows the new pod.
        podSnapshot = nil
        storedPodSnapshot = nil
        persistedPodSnapshot = nil
        retiredPodSnapshot = nil

        guard settingsManager.settings.askPodSite else {
            persistedPodChangeRequest = nil
            podChangeRequest.send(nil)
            return
        }

        let request = PodChangeRequest(requestedAt: now, earlyRemoval: earlyRemoval)
        persistedPodChangeRequest = request
        podChangeRequest.send(request)
        debug(.deviceManager, "Pod change sheet requested, early removal question: \(earlyRemoval != nil)")
    }
}

extension BaseDeviceDataManager {
    func resolvePodChangeRequest(site: PodSite?, reason: PodEarlyRemovalReason?) {
        let request = podChangeRequest.value

        if let site {
            let activatedAt = pumpManager.flatMap { KnownPlugins.pumpActivationDate($0) }
            let activated = activatedAt.map { Self.lifecycleDateFormatter.string(from: $0) } ?? "unknown"
            debug(.deviceManager, "Pod site: \(site.rawValue) for pod activated \(activated)")
            lastPodSite = site
        }

        if let reason, let early = request?.earlyRemoval {
            debug(
                .deviceManager,
                "Pod early removal: \(reason.rawValue), pod activated \(Self.lifecycleDateFormatter.string(from: early.activatedAt)), age \(early.ageHours) h"
            )
        }

        persistedPodChangeRequest = nil
        podChangeRequest.send(nil)
    }
}

/// The pod the pod-change sheet last saw (Omnipod only).
struct PodSnapshot: Codable, Equatable {
    var activatedAt: Date
    var expiresAt: Date?
    var faulted: Bool
    /// Units, only when the pod reports a level (at or below 50 U).
    var reservoir: Double?
    var lastSeen: Date

    /// Same pod state apart from when it was seen.
    func sameState(as other: PodSnapshot) -> Bool {
        activatedAt == other.activatedAt && expiresAt == other.expiresAt && faulted == other.faulted &&
            reservoir == other.reservoir
    }

    /// Came off early without a known cause: not faulted, last seen more than 8 h before its nominal end,
    /// not (nearly) empty, and seen within the last 24 h (older sightings are too stale to ask about).
    func wasRemovedEarly(asOf now: Date) -> Bool {
        guard !faulted,
              let expiresAt,
              now.timeIntervalSince(lastSeen) <= 24 * 3600,
              lastSeen < expiresAt.addingTimeInterval(-8 * 3600)
        else { return false }
        if let reservoir, reservoir <= 5 {
            return false
        }
        return true
    }
}

struct PodEarlyRemoval: Codable, Equatable {
    let activatedAt: Date
    let ageHours: Int
}

struct PodChangeRequest: Codable, Equatable {
    let requestedAt: Date
    /// Set when the previous pod came off early without a known cause: ask why.
    let earlyRemoval: PodEarlyRemoval?

    /// Not shown within 12 h: the moment has passed.
    func isExpired(at date: Date) -> Bool {
        date.timeIntervalSince(requestedAt) > 12 * 3600
    }
}

extension BaseDeviceDataManager {
    func addDisplayGlucoseUnitObserver(_ observer: DisplayGlucoseUnitObserver) {
        let queue = DispatchQueue.main
        displayGlucoseUnitObservers.insert(observer, queue: queue)
        queue.async {
            observer.unitDidChange(to: self.displayGlucosePreference.unit)
        }
    }

    func removeDisplayGlucoseUnitObserver(_ observer: DisplayGlucoseUnitObserver) {
        displayGlucoseUnitObservers.removeElement(observer)
    }

    func notifyObserversOfDisplayGlucoseUnitChange(to displayGlucoseUnit: HKUnit) {
        displayGlucoseUnitObservers.forEach {
            $0.unitDidChange(to: displayGlucoseUnit)
        }
    }
}
