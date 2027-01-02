import Algorithms
import AsyncAlgorithms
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

protocol DeviceDataManager: Sendable {
    /// the user answered a device alert, tell the device
    func acknowledgeDeviceAlert(_ identity: AlertIdentity, recordIdentifier: String?) async
    func acknowledgeAllDeviceAlerts() async

    var availableCGMManagers: [CGMManagerDescriptor] { get }
    var availablePumpManagers: [PumpManagerDescriptor] { get }
    /// What a pump of this kind can be given before one exists: its basal rates and how many a day
    func onboardingBasalLimits(forPumpIdentifier identifier: String) -> (supportedBasalRates: [Double], maximumEntryCount: Int)?

    func cgmInfo() -> GlucoseSourceInfo?

    func createBolusProgressReporter() -> DoseProgressReporter?

    func removePumpAsCGM() async

    func removePump() async

    @MainActor func setupCGMManager(
        withIdentifier identifier: String,
        prefersToSkipUserInteraction: Bool
    ) -> Swift.Result<SetupUIResult<CGMManagerViewController, CGMManager>, Error>

    @MainActor func setupPumpManager(
        withIdentifier identifier: String,
        initialSettings settings: PumpManagerSetupSettings,
        allowedInsulinTypes: [InsulinType],
        prefersToSkipUserInteraction: Bool
    ) -> Swift.Result<SetupUIResult<PumpManagerViewController, PumpManager>, Error>

    @MainActor func cgmManagerSettingsView() -> CGMManagerViewController?
    @MainActor func pumpManagerSettingsView() -> PumpManagerViewController?

    func enactTempBasal(unitsPerHour: Decimal, for duration: TimeInterval, concentration: Double) async throws

    func enactBolus(units: Decimal, automatic: Bool, concentration: Double) async throws -> Decimal

    func cancelBolus() async throws

    /// a bolus cancel (numbered by the caller, increasing) goes to the pump: earlier cancels' outcomes go away
    func bolusCancelStarted(_ cancel: Int)

    /// shows a failed / unconfirmed cancel on the bolus bar - only if it's the latest cancel's,
    /// and the bar still shows the bolus that was being canceled
    func showBolusCancelOutcome(_ kind: BolusCancelOutcome.Kind, cancel: Int, cancelStartedAt: Date)

    /// a cancel succeeded after all (after its timeout): its outcome, or an earlier cancel's, goes away
    func bolusCancelSucceeded(_ cancel: Int)

    func suspendDelivery() async throws

    func resumeDelivery() async throws

    // this information is available from app coordinator, but when verifying the pump status before executing pump commands it's better to ask the pump manager
    func currentPumpStatus() -> PumpDisplayStatus?

    func roundBolus(amount: Decimal, maxBolus: Decimal) -> Decimal

    func roundToSupportedBasalRate(unitsPerHour: Double) throws -> Double

    func currentTempBasal(concentration: Double) throws -> TempBasal

    func createBolusProgressReporter(reportingOn dispatchQueue: DispatchQueue) throws -> DoseProgressReporter?

    /// Sends the profile (real units) to the pump, with the rates moved to the nearest ones it can deliver at this
    /// concentration. Returns what the pump now runs, to be saved; nil without a pump. Throws when nothing was changed.
    func syncBasalRateSchedule(items basals: [BasalProfileEntry], concentration: Double) async throws -> [BasalProfileEntry]?

    func syncDeliveryLimits(pumpSettings: PumpSettings) async throws -> (maximumBolus: Double?, maximumBasalRate: Double?)?
}

private let accessLock = NSRecursiveLock(label: "BaseDeviceDataManager.accessLock")

private let staticCGMManagers: [CGMManagerDescriptor] = [
    CGMManagerDescriptor(
        identifier: MockCGMManager.managerIdentifier,
        localizedTitle: MockCGMManager.localizedTitle,
        manufacturer: nil,
        image: nil
    ),
    CGMManagerDescriptor(
        identifier: AppGroupCGM.managerIdentifier,
        localizedTitle: AppGroupCGM.localizedTitle,
        manufacturer: nil,
        image: nil
    )
]

private let staticCGMManagersByIdentifier: [String: CGMManager.Type] = [
    MockCGMManager.managerIdentifier: MockCGMManager.self,
    AppGroupCGM.managerIdentifier: AppGroupCGM.self
]

private let staticPumpManagersByIdentifier: [String: PumpManagerUI.Type] = [
    MockPumpManager.managerIdentifier: MockPumpManager.self
]

private let availableStaticPumpManagers: [PumpManagerDescriptor] = [
    PumpManagerDescriptor(
        identifier: MockPumpManager.managerIdentifier,
        localizedTitle: MockPumpManager.localizedTitle,
        manufacturer: nil,
        image: nil
    )
]

extension WeakSynchronizedSet: @retroactive @unchecked Sendable {}

private let lastEventDateKey = "BaseDeviceDataManager.lastEventDate"
/// No longer kept: the value an earlier version left is removed at launch.
private let staleLastKnownReservoirKey = "BaseDeviceDataManager.lastKnownReservoir"

/// A manager's raw state: in the app's documents, or in `directory` (tests).
private func rawStateStore(key: String, in directory: URL?) -> PersistedProperty<[String: Any]> {
    guard let directory else { return PersistedProperty(key: key) }
    return PersistedProperty(key: key, storageURL: directory.appendingPathComponent(key + ".plist"))
}

private let rawStateBackupDoneKey = "BaseDeviceDataManager.rawStateBackupDone"

/// Once, before LoopKit dev's first write: each raw-state file as the previous line left it, copied next to it
/// (`PumpManagerState.plist` to `PumpManagerState.before-loopkit-dev.plist`).
private func backUpRawStateOnce(_ files: [URL], defaults: UserDefaults) {
    guard !defaults.bool(forKey: rawStateBackupDoneKey) else { return }
    defaults.set(true, forKey: rawStateBackupDoneKey)

    for file in files where FileManager.default.fileExists(atPath: file.path) {
        let backup = file.deletingLastPathComponent()
            .appendingPathComponent(file.deletingPathExtension().lastPathComponent + ".before-loopkit-dev.plist")
        guard !FileManager.default.fileExists(atPath: backup.path) else { continue }
        do {
            try FileManager.default.copyItem(at: file, to: backup)
            debug(.deviceManager, "Raw state backed up to \(backup.lastPathComponent)")
        } catch {
            warning(.deviceManager, "Raw state backup of \(file.lastPathComponent) failed: \(error.localizedDescription)")
        }
    }
}

private enum ConfigOverrides {
    static let allowUploadsFromNightscoutCGM = {
        // can be overriden in ConfigOverride.xcconfig
        // while testing, it is important to be able to have nightscout as the cgm, AND to be able to upload glucose to another nightscout
        // nightscout cgm UI does not have a toggle for this and always disables uploads (as it should)
        (Bundle.main.object(forInfoDictionaryKey: "ALLOW_UPLOADS_FROM_NIGHTSCOUT_CGM") as? String)?.lowercased() == "yes"
    }()
}

/// Device state lives on `processQueue`, the actor's executor. The synchronous `DeviceDataManager` surface is
/// `nonisolated` and reads the lock boxes.
actor BaseDeviceDataManager: DeviceDataManager, AppService {
    // .userInitiated to match the QoS of the pump managers' session threads and avoid priority inversions.
    // (pump managers can block on the delegate, for example OmnipodKit's store(doses:) semaphore)
    private nonisolated let processQueue = DispatchSerialQueue(
        label: "BaseDeviceDataManager.processQueue",
        qos: .userInitiated,
        autoreleaseFrequency: .workItem
    )

    nonisolated var unownedExecutor: UnownedSerialExecutor {
        processQueue.asUnownedSerialExecutor()
    }

    /// Runs `body` on the actor, after everything queued before it. For synchronous entries from any thread.
    nonisolated func onQueue(_ body: @escaping @Sendable(isolated BaseDeviceDataManager) -> Void) {
        processQueue.async { self.assumeIsolated(body) }
    }

    private let pumpHistoryStorage: PumpHistoryStorage
    private let deviceAlertManager: DeviceAlertManager
    private let storage: FileStorage
    private let glucoseStorage: GlucoseStorage
    private let settingsManager: SettingsManager
    private let bloodGlucoseManager: BloodGlucoseManager
    private let bluetoothProvider: BluetoothStateManager
    private let calibrationService: CalibrationService
    private let router: Router
    private let appCoordinator: AppCoordinator
    private let loopEventsStorage: LoopEventsStorage
    private let cgmSessionStore: CGMSessionStore

    private let lifetime = Lifetime()

    private let pluginManager = PluginManager()

    /// What the device managers and their setup screens hold as their delegate.
    private nonisolated let deviceDelegate = DeviceDelegate()

    private let displayGlucoseUnitObservers = WeakSynchronizedSet<DisplayGlucoseUnitObserver>()

    @MainActor private let displayGlucosePreference = DisplayGlucosePreference(displayGlucoseUnit: .milligramsPerDeciliter)

    private let defaults: UserDefaults

    private let lastEventDateStore: Locked<Date?>

    private var lastEventDate: Date? {
        get {
            lastEventDateStore.value
        }
        set {
            let date = lastEventDateStore.mutate {
                $0 = newValue
            }
            if let date {
                defaults.set(date, forKey: lastEventDateKey)
            } else {
                defaults.removeObject(forKey: lastEventDateKey)
            }
        }
    }

    private let latestCgmReadingDate: Locked<Date?> = Locked(nil)

    // the Nightscout `device` of the newest reading batch, and the plugin that sent it: the CGM sessions' when the
    // manager's own status names no device (LibreTransmitter's)
    private let latestCgmDevice: Locked<(plugin: String, device: String)?> = Locked(nil)

    // the CGM the session store was last told about (`recordCGMSession`)
    private let lastRecordedCGM: Locked<CGMSnapshot?> = Locked(nil)

    // not using @PersistedProperty as an annotation directly because using a var breaks Sendable for DeviceDataManager
    private let rawCGMManagerStore: PersistedProperty<CGMManager.RawValue>
    private var rawCGMManager: CGMManager.RawValue? {
        get { rawCGMManagerStore.wrappedValue }
        set { rawCGMManagerStore.wrappedValue = newValue }
    }

    private let cgmManagerLocked: ManagerBox<CGMManager?> = ManagerBox(nil)

    private nonisolated var cgmManager: CGMManager? {
        cgmManagerLocked.value
    }

    // not using @PersistedProperty as an annotation directly because using a var breaks Sendable for DeviceDataManager
    private let rawPumpManagerStore: PersistedProperty<PumpManager.RawValue>
    private var rawPumpManager: PumpManager.RawValue? {
        get { rawPumpManagerStore.wrappedValue }
        set {
            rawPumpManagerStore.wrappedValue = newValue
            if newValue == nil {
                lastEventDate = nil
            }
        }
    }

    private let pumpManagerLocked: ManagerBox<PumpManagerUI?> = ManagerBox(nil)

    private nonisolated var pumpManager: PumpManagerUI? {
        pumpManagerLocked.value
    }

    private var bolusReporter: DoseProgressReporter?
    private var bolusBarDoseStart: Date? // the dose the bar shows (until its clear)
    private var bolusObserver: DoseProgressObserver?
    private var bolusProgressClear: DispatchWorkItem? // the bar's delayed (lingered) clear
    private var bolusCancelLatest = 0 // the latest cancel's number
    private var bolusCancelOutcomeOf: Int? // the cancel the shown outcome is for
    private var pumpEventsStoreFailing = false // a loop event was recorded for the current failure streak

    // This value is updated before each bolus is started.
    // It's only used to set appCoordinator.setBolusAmount in standard units instead of pump (adjusted) units (UI-only)
    // if there is ever a pump manager that provides live reporting for device-initiated boluses (which doesn't seem to be the case currently):
    // * if the user has a non-100 concentration;
    // * the user issues a bolus from the pump (device) BEFORE iAPS issues a bolus/SMB with current concentration setting
    // * the bolus progress bar will show the amount in adjusted units not in standard units
    private let lastBolusConcentration = Locked<Double>(1.0)

    // The amount (standard units) of the bolus iAPS is asking the pump for, shown while the pump reports .initiating
    // (there's no dose yet). Set only until the pump answers the enactBolus call: other .initiating states
    // (a DanaKit prime) show no "Starting bolus" label.
    private let lastRequestedBolusAmount = Locked<Decimal?>(nil)

    init(
        pumpHistoryStorage: PumpHistoryStorage,
        deviceAlertManager: DeviceAlertManager,
        storage: FileStorage,
        glucoseStorage: GlucoseStorage,
        settingsManager: SettingsManager,
        bloodGlucoseManager: BloodGlucoseManager,
        bluetoothProvider: BluetoothStateManager,
        calibrationService: CalibrationService,
        router: Router,
        appCoordinator: AppCoordinator,
        loopEventsStorage: LoopEventsStorage,
        cgmSessionStore: CGMSessionStore,
        stateDirectory: URL? = nil,
        defaults: UserDefaults = .standard
    ) {
        self.pumpHistoryStorage = pumpHistoryStorage
        self.deviceAlertManager = deviceAlertManager
        self.storage = storage
        self.glucoseStorage = glucoseStorage
        self.settingsManager = settingsManager
        self.bloodGlucoseManager = bloodGlucoseManager
        self.bluetoothProvider = bluetoothProvider
        self.calibrationService = calibrationService
        self.router = router
        self.appCoordinator = appCoordinator
        self.loopEventsStorage = loopEventsStorage
        self.cgmSessionStore = cgmSessionStore
        self.defaults = defaults

        lastEventDateStore = Locked(defaults.object(forKey: lastEventDateKey) as? Date)
        defaults.removeObject(forKey: staleLastKnownReservoirKey)
        let rawPumpManagerStore = rawStateStore(key: "PumpManagerState", in: stateDirectory)
        let rawCGMManagerStore = rawStateStore(key: "CGMManagerState", in: stateDirectory)
        backUpRawStateOnce([rawPumpManagerStore.storageURL, rawCGMManagerStore.storageURL], defaults: defaults)
        self.rawPumpManagerStore = rawPumpManagerStore
        self.rawCGMManagerStore = rawCGMManagerStore

        // initial managers restoration happens in start() which is called at the start of the app

        deviceDelegate.manager = self
    }

    private func setCgmManager(_ cgmManager: CGMManager?) {
        dispatchPrecondition(condition: .onQueue(processQueue))

        let oldValue = self.cgmManager
        // Read before the swap: afterwards there is no way back to the manager that is being replaced.
        let oldIdentifier = oldValue?.pluginIdentifier
        cgmManagerLocked.mutate { $0 = cgmManager }

        oldValue?.cgmManagerDelegate = nil

        setupCGM()
        recordCGMSession(.manager, lastReadingAt: latestCgmReadingDate.value)

        rawCGMManager = cgmManager?.rawValue
        UserDefaults.standard.clearLegacyCGMManagerRawValue()

        // A pump doubling as the CGM is the pump setter's business: either the pump is still there
        // (`removePumpAsCGM`) and its alerts must stay, or it is being removed too and
        // `setPumpManager` retracts them once it is fully gone.
        if !(oldValue is PumpManagerUI) {
            retractAlertsOfRemovedDevice(oldIdentifier)
        }
    }

    private func setPumpManager(_ pumpManager: PumpManagerUI?) {
        dispatchPrecondition(condition: .onQueue(processQueue))

        let oldValue = self.pumpManager
        // Read before the swap: afterwards there is no way back to the manager that is being replaced.
        let oldIdentifier = oldValue?.pluginIdentifier
        pumpManagerLocked.mutate { $0 = pumpManager }

        oldValue?.pumpManagerDelegate = nil

        // the reporter belongs to the old manager, and the new one could report .initiating/.canceling (kept as is)
        if oldValue !== pumpManager, bolusReporter != nil {
            finishBolusReporter()
        }

        // If the current CGMManager is a PumpManager, we clear it out.
        if cgmManager is PumpManagerUI {
            setCgmManager(nil)
        }

        setupPump()

        rawPumpManager = pumpManager?.rawValue
        UserDefaults.standard.clearLegacyPumpManagerRawValue()

        // After `setCgmManager(nil)` above, so a pump that was also the CGM is seen as fully gone.
        // `setCgmManager` leaves the retraction of a pump-as-CGM to us, so this runs exactly once.
        retractAlertsOfRemovedDevice(oldIdentifier)
    }

    /// A removed or replaced device will never retract its own alerts, so nothing else ever would: a
    /// pending record is kept forever, a fired repeating one is re-armed on every launch, and
    /// acknowledging it finds no responder. Takes them all down at the source - through the alert
    /// manager's queue, like every other mutation.
    ///
    /// Nothing happens while the identifier is still in use. A pump that doubles as the CGM goes
    /// through both setters; only `setPumpManager` calls this for it, so removing it as a CGM
    /// (`removePumpAsCGM`) never wipes the alerts of the pump that is still there.
    private func retractAlertsOfRemovedDevice(_ managerIdentifier: String?) {
        dispatchPrecondition(condition: .onQueue(processQueue))

        guard let managerIdentifier,
              managerIdentifier != pumpManager?.pluginIdentifier,
              managerIdentifier != cgmManager?.pluginIdentifier
        else {
            return
        }

        warning(.deviceManager, "Device '\(managerIdentifier)' is gone - retracting its outstanding alerts")
        deviceAlertManager.retractAllAlerts(managerIdentifier: managerIdentifier)
    }

    // this is called on app start
    func start() async {
        // TODO: does this belong here?
        await MainActor.run { UIDevice.current.isBatteryMonitoringEnabled = true }

        if let pumpManagerRawValue = rawPumpManager ?? UserDefaults.standard.legacyPumpManagerRawValue {
            pumpManagerLocked.mutate { $0 = pumpManagerFromRawValue(pumpManagerRawValue) }
        }

        if let cgmManagerRawValue = rawCGMManager ?? UserDefaults.standard.legacyCgmManagerRawValue {
            cgmManagerLocked.mutate { $0 = cgmManagerFromRawValue(cgmManagerRawValue) }

            // Handle case of PumpManager providing CGM
            if cgmManager == nil, pumpManagerTypeFromRawValue(cgmManagerRawValue) != nil {
                cgmManagerLocked.mutate { $0 = pumpManager as? CGMManager }
            }
        }

        setupPump()
        setupCGM()
        // the restored manager (or none)
        recordCGMSession(.manager, lastReadingAt: latestCgmReadingDate.value)

        appCoordinator.heartbeat
            .sink { [weak self] _ in
                self?.onQueue { $0.heartbeat(forceRecommendLoop: true) }
            }
            .store(in: lifetime)

        appCoordinator.appBecomeActiveEvents
            .sink { [weak self] _ in
                self?.onQueue {
                    $0.updatePumpManagerBLEHeartbeatPreference()
                    $0.refreshPumpStatusHighlight()
                }
            }
            .store(in: lifetime)

        appCoordinator.settings.map(\.units).removeDuplicates()
            .receive(on: DispatchQueue.main) // important to be on main because of MainActor.assumeIsolated below
            .sink { units in
                let loopkitUnit: LoopUnit = units == .mmolL ? .millimolesPerLiter : .milligramsPerDeciliter
                MainActor.assumeIsolated {
                    self.displayGlucosePreference.unitDidChange(to: loopkitUnit)
                    self.notifyObserversOfDisplayGlucoseUnitChange(to: loopkitUnit)
                }
            }
            .store(in: lifetime)
    }

    nonisolated var availablePumpManagers: [PumpManagerDescriptor] {
        let pumpManagers = pluginManager.availablePumpManagers + availableStaticPumpManagers
        return pumpManagers.sorted(by: { $0.localizedTitle < $1.localizedTitle })
    }

    @MainActor func setupPumpManager(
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
                viewController.pumpManagerOnboardingDelegate = deviceDelegate
                return .success(.userInteractionRequired(viewController))
            case let .createdAndOnboarded(pumpManagerUI):
                return .success(.createdAndOnboarded(pumpManagerUI))
            }
        }
    }

    struct UnknownPumpManagerIdentifierError: Error {}

    @MainActor func setupPumpManagerUI(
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

    nonisolated func onboardingBasalLimits(
        forPumpIdentifier identifier: String
    ) -> (supportedBasalRates: [Double], maximumEntryCount: Int)? {
        guard let type = pumpManagerTypeByIdentifier(identifier) else { return nil }
        return (type.onboardingSupportedBasalRates, type.onboardingMaximumBasalScheduleEntryCount)
    }

    public nonisolated func pumpManagerTypeByIdentifier(_ identifier: String) -> PumpManagerUI.Type? {
        pluginManager.getPumpManagerTypeByIdentifier(identifier) ?? staticPumpManagersByIdentifier[identifier]
    }

    private nonisolated func pumpManagerTypeFromRawValue(_ rawValue: [String: Any]) -> PumpManagerUI.Type? {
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

    nonisolated func pumpManagerFromRawValue(_ rawValue: [String: Any]) -> PumpManagerUI? {
        guard let rawState = rawValue["state"] as? PumpManager.RawStateValue,
              let Manager = pumpManagerTypeFromRawValue(rawValue)
        else {
            return nil
        }

        return Manager.init(rawState: rawState)
    }

    private func updatePumpData(completion: @escaping @Sendable() -> Void) {
        dispatchPrecondition(condition: .onQueue(processQueue))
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
        pumpManager.ensureCurrentPumpData { _ in
            debug(.deviceManager, "Pump data updated.")
            completion()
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

            let previousReadingDate = latestCgmReadingDate.value
            latestCgmReadingDate.mutate { $0 = values.map(\.date).max() }

            // the readings' Nightscout `device`: the open session's once it holds the sensor's id (one string for a
            // sensor), unless a reading's own HKDevice names another sensor; else the sample's, or the manager's
            let manager = cgmManager
            let managerDevice = manager?.cgmManagerStatus.device
            let pinned = manager.flatMap { cgmSessionStore.currentDevice(plugin: $0.pluginIdentifier) }
            let devices = values.map { sample in
                let computed = manager.flatMap {
                    KnownPlugins.nightscoutDevice(sample.device ?? managerDevice, cgmManager: $0)
                }
                return NightscoutCGMDevice.live(computed, ownDevice: sample.device != nil, session: pinned)
            }
            if let manager, let newest = values.indices.max(by: { values[$0].date < values[$1].date }),
               let device = devices[newest]
            {
                latestCgmDevice.mutate { $0 = (manager.pluginIdentifier, device) }
            }

            let bloodGlucose = zip(values, devices).map { newGlucoseSample, device -> BloodGlucose in
                let quantity = newGlucoseSample.quantity
                let mgdl = quantity.doubleValue(for: .milligramsPerDeciliter)
                let uncalibrated = Int(mgdl)

                let value = allowCalibrations ?
                    Int(calibrationService.calibrate(value: mgdl)) :
                    Int(mgdl)

                let dateRoundedTo1Second = newGlucoseSample.date.truncatedToSecond
                return BloodGlucose(
                    _id: UUID().uuidString,
                    glucose: value,
                    direction: .init(trendType: newGlucoseSample.trend),
                    date: Decimal(Int(dateRoundedTo1Second.timeIntervalSince1970 * 1000)),
                    dateString: dateRoundedTo1Second,
                    uncalibrated: Decimal(uncalibrated),
                    noise: nil,
                    type: "sgv",
                    sessionStartDate: sessionStart,
                    device: device
                )
            }

            completion(bloodGlucose)
            // a changed session start, source app or sensor; the new sensor's readings are in this batch
            recordCGMSession(.updated, lastReadingAt: previousReadingDate)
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
//            errorSubject.send(error)
            appCoordinator.sendDeviceError(error)
            recordLoopEvent(type: .cgmError, message: error.localizedDescription)
            completion([])
        }
        updatePumpManagerBLEHeartbeatPreference()
    }

    nonisolated var availableCGMManagers: [CGMManagerDescriptor] {
        var availableCGMManagers = pluginManager.availableCGMManagers + staticCGMManagers
        if let pumpManagerAsCGMManager = pumpManager as? CGMManager {
            availableCGMManagers.append(CGMManagerDescriptor(
                identifier: pumpManagerAsCGMManager.pluginIdentifier,
                localizedTitle: pumpManagerAsCGMManager.localizedTitle,
                manufacturer: nil,
                image: nil
            ))
        }
        return availableCGMManagers.sorted(by: { $0.localizedTitle < $1.localizedTitle })
    }

    @MainActor func setupCGMManager(withIdentifier identifier: String, prefersToSkipUserInteraction: Bool = false) -> Swift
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
                viewController.cgmManagerOnboardingDelegate = deviceDelegate
                return .success(.userInteractionRequired(viewController))
            case let .createdAndOnboarded(cgmManagerUI):
                return .success(.createdAndOnboarded(cgmManagerUI))
            }
        }
    }

    @MainActor func cgmManagerSettingsView() -> CGMManagerViewController? {
        guard let cgmManager = self.cgmManager as? CGMManagerUI else { return nil }
        var vc = cgmManager.settingsViewController(
            bluetoothProvider: bluetoothProvider,
            displayGlucosePreference: displayGlucosePreference,
            colorPalette: .default,
            allowDebugFeatures: true
        )
        vc.cgmManagerOnboardingDelegate = deviceDelegate
        return vc
    }

    @MainActor func pumpManagerSettingsView() -> PumpManagerViewController? {
        guard let pumpManager else { return nil }
        var vc = pumpManager.settingsViewController(
            bluetoothProvider: bluetoothProvider,
            colorPalette: .default,
            allowDebugFeatures: true,
            allowedInsulinTypes: [.apidra, .humalog, .novolog, .fiasp, .lyumjev]
        )
        vc.pumpManagerOnboardingDelegate = deviceDelegate
        return vc
    }

    func removePumpAsCGM() async {
        if let cgmManager, let pumpManager, cgmManager is PumpManagerUI,
           cgmManager.pluginIdentifier == pumpManager.pluginIdentifier
        {
            setCgmManager(nil)
        }
    }

    func removePump() async {
        if pumpManager != nil {
            setPumpManager(nil)
        }
    }

    struct UnknownCGMManagerIdentifierError: Error {}

    @MainActor fileprivate func setupCGMManagerUI(withIdentifier identifier: String, prefersToSkipUserInteraction: Bool) -> Swift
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

    nonisolated func cgmManagerTypeByIdentifier(_ identifier: String) -> CGMManagerUI.Type? {
        pluginManager.getCGMManagerTypeByIdentifier(identifier) ?? staticCGMManagersByIdentifier[identifier] as? CGMManagerUI.Type
    }

    public nonisolated func setupCGMManagerFromPumpManager(withIdentifier identifier: String) -> CGMManager? {
        guard identifier == pumpManager?.pluginIdentifier, let cgmManager = pumpManager as? CGMManager else {
            return nil
        }

        // We have a pump that is a CGM! Adopted on the actor; the setup UI does not wait for it.
        nonisolated(unsafe) let pumpAsCGM = cgmManager
        onQueue {
            guard $0.pumpManager === pumpAsCGM else { return }
            $0.setCgmManager(pumpAsCGM)
        }
        return cgmManager
    }

    private nonisolated func cgmManagerTypeFromRawValue(_ rawValue: [String: Any]) -> CGMManager.Type? {
        guard let managerIdentifier = rawValue["managerIdentifier"] as? String else {
            return nil
        }

        return cgmManagerTypeByIdentifier(managerIdentifier)
    }

    nonisolated func cgmManagerFromRawValue(_ rawValue: [String: Any]) -> CGMManagerUI? {
        guard let rawState = rawValue["state"] as? CGMManager.RawStateValue,
              let Manager = cgmManagerTypeFromRawValue(rawValue)
        else {
            return nil
        }

        return Manager.init(rawState: rawState) as? CGMManagerUI
    }

    nonisolated func createBolusProgressReporter() -> DoseProgressReporter? {
        pumpManager?.createBolusProgressReporter(reportingOn: processQueue)
    }

    // MARK: loop

    private func heartbeat(forceRecommendLoop: Bool) {
        dispatchPrecondition(condition: .onQueue(processQueue))
        fetchNewDataFromCgm { readingResult in
            self.processCGMReadingResultAndLoop(readingResult: readingResult, forceRecommendLoop: forceRecommendLoop)
        }
        refreshPumpStatusHighlight()
    }

    private nonisolated func processCGMReadingResultAndLoop(readingResult: CGMReadingResult, forceRecommendLoop: Bool) {
        // hop onto the process queue instead of blocking the calling thread
        nonisolated(unsafe) let readingResult = readingResult
        onQueue {
            $0.processCGMReadingResult(readingResult: readingResult) { bloodGlucose in
                self.processReceivedBloodGlucose(bloodGlucose: bloodGlucose, forceRecommendLoop: forceRecommendLoop)
            }
        }
    }

    private nonisolated func processReceivedBloodGlucose(bloodGlucose: [BloodGlucose], forceRecommendLoop: Bool) {
        Task {
            await withBackgroundTask("process received blood glucose") {
                let newGlucoseStored = await bloodGlucoseManager.storeNewBloodGlucose(bloodGlucose: bloodGlucose)
                guard newGlucoseStored || forceRecommendLoop else { return }
                guard !self.appCoordinator.isLooping.value else {
                    debug(
                        .deviceManager,
                        "new glucose saved, but the loop is already in progress - skipping pump sync and loop recommendation"
                    )
                    return
                }
                await appCoordinator.startLoopPendingBackgroundTask()

                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    self.onQueue {
                        $0.updatePumpData {
                            self.appCoordinator.sendRecommendsLoop()
                            continuation.resume()
                        }
                    }
                }
            }
        }
    }

    private nonisolated func recordLoopEvent(type: LoopEventType, message: String?) {
        Task { [loopEventsStorage] in
            await loopEventsStorage.storeEvent(LoopEvent(type: type, message: message))
        }
    }

    /// records a pump command that the pump refused or didn't answer.
    private nonisolated func recordCommandFailure(_ command: PumpCommand, error: Error) {
        recordLoopEvent(
            type: LoopEventType(pumpManagerError: error) ?? .pumpCommunication,
            message: command.description + ": " + error.localizedDescription
        )
    }

    private func fetchNewDataFromCgm(_ completion: @escaping (CGMReadingResult) -> Void) {
        guard let cgmManager = cgmManager else {
            completion(.noData)
            return
        }
        cgmManager.fetchNewDataIfNeeded(completion)
    }

    nonisolated func refreshDeviceData() {
        onQueue {
            guard let pumpManager = $0.pumpManager, pumpManager.isOnboarded else {
                return
            }
            $0.updatePumpData {}
        }
    }

    private func addDisplayGlucoseUnitObserver(_ observer: DisplayGlucoseUnitObserver) {
        displayGlucoseUnitObservers.insert(observer, queue: DispatchQueue.main)
        // observer is a non-Sendable CGM manager, but LoopKit synchronizes its state internally,
        // so handing it to the main actor for this one call is safe.
        nonisolated(unsafe) let observer = observer
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                observer.unitDidChange(to: self.displayGlucosePreference.unit)
            }
        }
    }

    private func removeDisplayGlucoseUnitObserver(_ observer: DisplayGlucoseUnitObserver) {
        displayGlucoseUnitObservers.removeElement(observer)
    }

    private nonisolated func notifyObserversOfDisplayGlucoseUnitChange(to displayGlucoseUnit: LoopUnit) {
        displayGlucoseUnitObservers.forEach {
            $0.unitDidChange(to: displayGlucoseUnit)
        }
    }
}

// MARK: bolus reporters

extension BaseDeviceDataManager {
    private func updateBolusReporter(_ bolusState: PumpManagerStatus.BolusState, pumpManager: PumpManager?) {
        dispatchPrecondition(condition: .onQueue(processQueue))
        switch bolusState {
        case let .inProgress(dose):
            // not (or no longer: a failed cancel) canceling
            appCoordinator.setBolusCanceling(false)
            if bolusReporter != nil {
                // already tracking this dose
                guard bolusBarDoseStart != dose.startDate else { return }
                // a different dose (the next bolus before the previous reporter completed, a pump switch)
                finishBolusReporter()
            }
            guard let pumpManager else { return }
            startBolusReporter(pumpManager, dose: dose)
        case .canceling:
            // still bolusing (a cancel can fail): keep the current reporter until the pump reports .noBolus,
            // but don't start one - there's no dose (and no amount) to report on.
            // The label goes only on a bar of the bolus being canceled, not on a previous bolus's lingering one
            if bolusReporter != nil {
                appCoordinator.setBolusCanceling(true)
            }
        case .initiating:
            // no dose yet ("Starting bolus" is published from dispatchPumpStatus): reporting starts on .inProgress,
            // where a different dose replaces a kept reporter.
            // A previous bolus's lingering bar goes now: "Starting bolus" takes its place, and a tap on it can't
            // cancel the new bolus
            if bolusReporter == nil, bolusProgressClear != nil {
                clearBolusBar()
            }
        case .noBolus:
            guard let reporter = bolusReporter else {
                // with a bar still lingering, its clear resets the label (a canceled bolus stays "Cancelling" until then)
                if bolusProgressClear == nil {
                    appCoordinator.setBolusCanceling(false)
                }
                return
            }
            // bolus ended / pump gone: the status can arrive before the reporter's final progress
            // (e.g. a reporter following pump-reported delivery), publish it before the lingered clear
            appCoordinator.setBolusProgress(Decimal(reporter.progress.percentComplete))
            // a cancel from iAPS whose .canceling never got here (DanaKit's connected path blocks processQueue for the
            // whole cancel, so the live status reads .noBolus by then): keep "Cancelling" through the linger
            if appCoordinator.bolusCancelInFlight.value {
                appCoordinator.setBolusCanceling(true)
            }
            finishBolusReporter()
        }
    }

    private func startBolusReporter(_ pumpManager: PumpManager, dose: DoseEntry) {
        dispatchPrecondition(condition: .onQueue(processQueue))
        // the pump can still report .inProgress after the reporter's progress is complete
        // (e.g. a time-based estimate running ahead of the actual delivery):
        // nothing to show then, and the pending clear of the previous reporter must be left alone
        guard let reporter = pumpManager.createBolusProgressReporter(reportingOn: processQueue),
              !reporter.progress.isComplete
        else { return }

        bolusProgressClear?.cancel()
        bolusProgressClear = nil
        if bolusBarDoseStart != dose.startDate {
            // a cancel outcome belongs to the bolus it was for, never to another bolus's bar
            setBolusCancelOutcome(nil)
        }

        let reporterID = ObjectIdentifier(reporter)
        let observer = BolusObserver { [weak self] in
            guard let self else { return }
            // not every reporter honours reportingOn (DanaKit notifies on main): always hop to processQueue
            self.onQueue { $0.handleBolusProgress(of: reporterID) }
        }
        bolusReporter = reporter
        bolusBarDoseStart = dose.startDate
        bolusObserver = observer

        let enactedAmount = DoseEntry.fromDeviceUnits(dose.programmedUnits, concentration: lastBolusConcentration.value)
        appCoordinator.setBolusAmount(enactedAmount)

        reporter.addObserver(observer)
        // progress may have completed since the guard above, and the reporter won't call us back
        // if the observer is added after the bolus is already done - publish (and finish) ourselves
        let progress = reporter.progress
        handleBolusProgress(percent: progress.percentComplete, isComplete: progress.isComplete)
    }

    private func handleBolusProgress(of reporterID: ObjectIdentifier) {
        dispatchPrecondition(condition: .onQueue(processQueue))
        // an update hopped before the reporter was finished or replaced must not republish after the clear;
        // the progress is read from the current reporter, so a reused address can't publish a stale value
        guard let reporter = bolusReporter, ObjectIdentifier(reporter) == reporterID else { return }
        let progress = reporter.progress
        handleBolusProgress(percent: progress.percentComplete, isComplete: progress.isComplete)
    }

    private func handleBolusProgress(percent: Double, isComplete: Bool) {
        dispatchPrecondition(condition: .onQueue(processQueue))
        appCoordinator.setBolusProgress(Decimal(percent))
        if isComplete { finishBolusReporter() }
    }

    // detach the reporter and schedule the lingered clear; idempotent
    private func finishBolusReporter() {
        dispatchPrecondition(condition: .onQueue(processQueue))
        if let bolusReporter = bolusReporter, let bolusObserver = bolusObserver {
            bolusReporter.removeObserver(bolusObserver)
        }
        bolusReporter = nil
        bolusObserver = nil

        if let outcome = appCoordinator.bolusCancelOutcome.value {
            // the bolus has ended: nothing to retry any more
            appCoordinator.setBolusCancelOutcome(BolusCancelOutcome(kind: outcome.kind, bolusEnded: true))
        }
        // a failed / unconfirmed cancel at the end of a bolus: long enough to be seen
        scheduleBolusBarClear(after: appCoordinator.bolusCancelOutcome.value != nil ? 3 : 0.5)
    }

    private func scheduleBolusBarClear(after delay: TimeInterval) {
        dispatchPrecondition(condition: .onQueue(processQueue))
        bolusProgressClear?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.assumeIsolated { $0.clearBolusBar() } }
        bolusProgressClear = work
        processQueue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func clearBolusBar() {
        dispatchPrecondition(condition: .onQueue(processQueue))
        // a new bolus reported was started, don't clear
        guard bolusReporter == nil else { return }
        bolusProgressClear?.cancel()
        bolusProgressClear = nil
        appCoordinator.setBolusProgress(nil)
        appCoordinator.setBolusAmount(nil)
        appCoordinator.setBolusCanceling(false)
        setBolusCancelOutcome(nil)
        bolusBarDoseStart = nil
    }

    private func setBolusCancelOutcome(_ outcome: BolusCancelOutcome?, of cancel: Int? = nil) {
        dispatchPrecondition(condition: .onQueue(processQueue))
        bolusCancelOutcomeOf = outcome == nil ? nil : cancel
        appCoordinator.setBolusCancelOutcome(outcome)
    }

    nonisolated func bolusCancelStarted(_ cancel: Int) {
        onQueue {
            $0.bolusCancelLatest = cancel
            $0.setBolusCancelOutcome(nil)
        }
    }

    nonisolated func showBolusCancelOutcome(_ kind: BolusCancelOutcome.Kind, cancel: Int, cancelStartedAt: Date) {
        onQueue { manager in
            // an earlier cancel's outcome, posted late: the newer cancel owns the bar
            guard cancel == manager.bolusCancelLatest else { return }
            // no bar, or the bar of a bolus started since the cancel: nothing to show it on
            guard let doseStart = manager.bolusBarDoseStart, doseStart <= cancelStartedAt else { return }
            let lingering = manager.bolusReporter == nil
            manager.setBolusCancelOutcome(BolusCancelOutcome(kind: kind, bolusEnded: lingering), of: cancel)
            if lingering, manager.bolusProgressClear != nil {
                // the bar is already lingering: let it linger long enough to be seen
                manager.scheduleBolusBarClear(after: 3)
            }
        }
    }

    nonisolated func bolusCancelSucceeded(_ cancel: Int) {
        onQueue {
            guard let shownFor = $0.bolusCancelOutcomeOf, shownFor <= cancel else { return }
            $0.setBolusCancelOutcome(nil)
        }
    }
}

private final class BolusObserver: DoseProgressObserver {
    let onUpdate: () -> Void

    init(onUpdate: @escaping () -> Void) { self.onUpdate = onUpdate }

    func doseProgressReporterDidUpdate(_: DoseProgressReporter) {
        onUpdate()
    }
}

// MARK: - PumpManagerDelegate (reached through DeviceDelegate)

extension BaseDeviceDataManager {
    /// UTC ISO-8601 for the "Pump lifecycle:" log line (pump-side event dates).
    nonisolated(unsafe) static let lifecycleDateFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    nonisolated func pumpManagerPumpWasReplaced(_: PumpManager) {
        debug(.deviceManager, "pumpManagerPumpWasReplaced")
    }

    nonisolated func pumpManager(_ pumpManager: PumpManager, didAdjustPumpClockBy adjustment: TimeInterval) {
        debug(.deviceManager, "PumpManager \(pumpManager.pluginIdentifier) didAdjustPumpClockBy \(adjustment)")
    }

    func pumpManagerDidUpdateState(_ pumpManager: PumpManager) {
        dispatchPrecondition(condition: .onQueue(processQueue))

        // a removed pump's late call must not save its state: it would be restored at the next launch
        guard pumpManager === self.pumpManager else {
            debug(
                .deviceManager,
                "State of pump manager '\(pumpManager.pluginIdentifier)', which is not the current one: ignored"
            )
            return
        }
        // read and saved in this one synchronous step
        rawPumpManager = pumpManager.rawValue

        dispatchPumpInfo()
        dispatchPumpStatus()
    }

    func pumpManagerBLEHeartbeatDidFire(_: PumpManager) {
        dispatchPrecondition(condition: .onQueue(processQueue))
        debug(.deviceManager, "PumpManager:\(String(describing: type(of: pumpManager))) did fire heartbeat")
        // only starts the work: the pump manager awaits this call before its next one
        heartbeat(forceRecommendLoop: false)
    }

    nonisolated func pumpManagerMustProvideBLEHeartbeat(_: PumpManager) -> Bool {
        pumpManagerMustProvideBLEHeartbeat
    }

    func pumpManager(_ pumpManager: PumpManager, didUpdate status: PumpManagerStatus, oldStatus: PumpManagerStatus) {
        dispatchPrecondition(condition: .onQueue(processQueue))
        guard pumpManager === self.pumpManager else { return }
        debug(.deviceManager, "New pump status Bolus: \(status.bolusState)")
        debug(.deviceManager, "New pump status Basal: \(String(describing: status.basalDeliveryState))")

        dispatchPumpStatus()

        if status.insulinType != oldStatus.insulinType {
            let newInsulinCurve = status.insulinType
            Task { [settingsManager] in
                await settingsManager.updateInsulinCurve(newInsulinCurve)
            }
        }

        if status.deliveryIsUncertain != oldStatus.deliveryIsUncertain {
            debug(.deviceManager, "delivery is uncertain: \(status)")
            if status.deliveryIsUncertain {
                appCoordinator.sendDeliveryUncertain()
                recordLoopEvent(
                    type: .deliveryUncertain,
                    message: NSLocalizedString(
                        "The pump did not confirm the last command",
                        comment: "Delivery uncertain loop event"
                    )
                )
            } else {
                recordLoopEvent(
                    type: .deliveryResolved,
                    message: NSLocalizedString(
                        "The pump state is known again",
                        comment: "Delivery uncertain resolved loop event"
                    )
                )
            }
        }
    }

    func pumpManagerWantsDeletion(_ pumpManager: PumpManager) {
        dispatchPrecondition(condition: .onQueue(processQueue))
        debug(.deviceManager, "Pump manager with identifier '\(pumpManager.pluginIdentifier)' wants deletion")

        guard pumpManager === self.pumpManager else {
            debug(.deviceManager, "Pump manager '\(pumpManager.pluginIdentifier)' is not the current one: nothing to delete")
            return
        }
        setPumpManager(nil)
    }

    nonisolated func pumpManager(
        _: PumpManager,
        didUpdatePumpRecordsBasalProfileStartEvents pumpRecordsBasalProfileStartEvents: Bool
    ) {
        debug(
            .deviceManager,
            "PumpManager:\(String(describing: type(of: pumpManager))) did update pumpRecordsBasalProfileStartEvents to \(String(describing: pumpRecordsBasalProfileStartEvents))"
        )
    }

    nonisolated func pumpManager(_: PumpManager, didError error: PumpManagerError) {
        debug(.deviceManager, "error: \(error.localizedDescription), reason: \(String(describing: error.failureReason))")
        appCoordinator.sendDeviceError(error)
        recordLoopEvent(
            type: LoopEventType(pumpManagerError: error) ?? .pumpError,
            message: error.localizedDescription
        )
    }

    /// Returns once the events are stored: the pump manager waits for this before its next call.
    func pumpManager(
        _ pumpManager: PumpManager,
        hasNewPumpEvents events: [NewPumpEvent],
        lastReconciliation _: Date?,
        replacePendingEvents: Bool
    ) async throws {
        dispatchPrecondition(condition: .onQueue(processQueue))
        debug(
            .deviceManager,
            "pumpManager hasNewPumpEvents, replacePendingEvents: \(replacePendingEvents):\n\(events.map(\.rawValue.description).joined(separator: "\n"))"
        )

        // Log the site / reservoir lifecycle events once more in a short, locale-free form with
        // the pump-side date (the dump above is verbose and its titles are localized), so the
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
        let lifecycle = events.compactMap { PumpLifecycleEvent($0, plugin: pumpManager.pluginIdentifier) }
        if lifecycle.isNotEmpty { appCoordinator.sendPumpLifecycleEvents(lifecycle) }

        do {
            try await withBackgroundTask("store pump events") {
                try await pumpHistoryStorage.storePumpEvents(events, replacePendingEvents: replacePendingEvents)
            }
        } catch {
            // The pump manager offers the events again on its next calls: one loop event per failure streak.
            let message = NSLocalizedString(
                "Pump history could not be saved",
                comment: "Loop event: storing the pump's events failed"
            )
                + ": " + error.localizedDescription
            warning(.deviceManager, message)
            if !pumpEventsStoreFailing {
                pumpEventsStoreFailing = true
                recordLoopEvent(type: .pumpError, message: message)
            }
            throw error
        }
        pumpEventsStoreFailing = false

        // A removed pump's events are stored all the same (the insulin was delivered), but its event dates
        // must not come back after the removal reset them.
        guard pumpManager === self.pumpManager else { return }
        lastEventDate = events.map(\.date).max() ?? lastEventDate
    }

    func pumpManager(
        _ pumpManager: PumpManager,
        didReadReservoirValue units: Double,
        at date: Date
    ) {
        dispatchPrecondition(condition: .onQueue(processQueue))
        debug(.deviceManager, "Reservoir Value \(units), at: \(date)")

        // the reading shown is the pump status' (`pumpStatus(for:status:)`)
        if pumpManager === self.pumpManager {
            dispatchPumpStatus()
        }
    }

    private nonisolated var pumpManagerMustProvideBLEHeartbeat: Bool {
        /// Controls the management of the RileyLink timer tick, which is a reliably-changing BLE
        /// characteristic which can cause the app to wake. For most users, the G5 Transmitter and
        /// G4 Receiver are reliable as hearbeats, but users who find their resources extremely constrained
        /// due to greedy apps or older devices may choose to always enable the timer by always setting `true`
        !(cgmManager?.providesBLEHeartbeat == true)
    }

    nonisolated func startDateToFilterNewPumpEvents(for _: PumpManager) -> Date {
        lastEventDateStore.value?.subtractingTimeInterval(.minutes(35)) ?? Date().subtractingTimeInterval(.hours(2))
    }
}

// MARK: - AlertIssuer, DeviceManagerDelegate (reached through DeviceDelegate)

extension BaseDeviceDataManager {
    /// Takes the alert without waiting (the alert manager queues it), so alerts keep the order the device sent them in.
    nonisolated func issueAlert(_ alert: Alert) {
        deviceAlertManager.issueAlert(alert)
    }

    nonisolated func retractAlert(identifier: Alert.Identifier) {
        deviceAlertManager.retractAlert(identifier: identifier)
    }

    nonisolated func deviceManager(_ manager: DeviceManager, recordAnalyticsEvent name: String, properties: [AnyHashable: Any]?) {
        // OmnipodKit reports "Pod Paired" and "Pod Ended" (lifetimeHours from the pod's own clock,
        // reason = fault / deactivated / discarded, faultCode) through this hook; LoopKit's default
        // implementation drops them. One line per event, keys sorted so the format is stable.
        let kv = (properties ?? [:])
            .map { "\($0.key)=\($0.value)" }
            .sorted()
            .joined(separator: " ")
        debug(.deviceManager, "Device analytics [\(manager.pluginIdentifier)] \(name): \(kv)")
    }

    nonisolated func deviceManager(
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

// MARK: - CGMManagerDelegate (reached through DeviceDelegate)

extension BaseDeviceDataManager {
    nonisolated func startDateToFilterNewData(for _: CGMManager) -> Date? {
        latestCgmReadingDate.value
//            .map { $0.addingTimeInterval(-10.minutes.timeInterval) } // additional time to calculate directions
    }

    func cgmManagerWantsDeletion(_ manager: CGMManager) {
        dispatchPrecondition(condition: .onQueue(processQueue))
        debug(.deviceManager, "CGM Manager with identifier \(manager.pluginIdentifier) wants deletion")

        guard manager === cgmManager else {
            debug(.deviceManager, "CGM manager '\(manager.pluginIdentifier)' is not the current one: nothing to delete")
            return
        }
        if let cgmManagerUI = cgmManager as? CGMManagerUI {
            removeDisplayGlucoseUnitObserver(cgmManagerUI)
        }
        setCgmManager(nil)
        displayGlucoseUnitObservers.cleanupDeallocatedElements()
    }

    /// Only starts the work: the CGM manager awaits this call before its next one.
    func cgmManager(_ manager: CGMManager, hasNew readingResult: CGMReadingResult) {
        dispatchPrecondition(condition: .onQueue(processQueue))
        debug(.deviceManager, "hasNew readingResult: \(readingResult)")
        guard manager === cgmManager else {
            debug(.deviceManager, "Reading from CGM manager '\(manager.pluginIdentifier)', which is not the current one: ignored")
            return
        }
        processCGMReadingResultAndLoop(readingResult: readingResult, forceRecommendLoop: false)
        // display only: a reading may come with a new session start (Dexcom) and no state update
        dispatchCgmStatus()
        refreshPumpStatusHighlight()
    }

    func cgmManager(_ manager: LoopKit.CGMManager, hasNew events: [PersistedCgmEvent]) {
        dispatchPrecondition(condition: .onQueue(processQueue))
        guard manager === cgmManager else { return }
        for event in events {
            if event.type == .sensorStart {
                // libre manager emits sensorStart when it detects a new sensor
                // the calibration service subscribes to this event to clear calibrations
                appCoordinator.sendNewSensorDetected()
                recordCGMSession(
                    .sensorStarted(.init(
                        date: event.date,
                        warmup: event.warmupPeriod,
                        sensorId: KnownPlugins.sensorId(of: event, cgmManager: cgmManager)
                    )),
                    lastReadingAt: latestCgmReadingDate.value
                )
            }
        }
        // display only: a sensor start/stop event changes the session Home shows
        dispatchCgmStatus()
    }

    func cgmManagerDidUpdateState(_ manager: CGMManager) {
        dispatchPrecondition(condition: .onQueue(processQueue))
        // a removed CGM's late call must not save its state: it would be restored at the next launch
        guard manager === cgmManager else {
            debug(.deviceManager, "State of CGM manager '\(manager.pluginIdentifier)', which is not the current one: ignored")
            return
        }
        rawCGMManager = manager.rawValue
        // display only: the name and the onboarded flag are part of the manager's state too
        dispatchCgmInfo()
        dispatchCgmStatus()
        // the session start may have moved
        recordCGMSession(.updated, lastReadingAt: latestCgmReadingDate.value)
    }

    nonisolated func credentialStoragePrefix(for _: CGMManager) -> String {
        // return string unique to this instance of the CGMManager
        UUID().uuidString
    }

    func cgmManager(_ manager: CGMManager, didUpdate _: CGMManagerStatus) {
        dispatchPrecondition(condition: .onQueue(processQueue))
        guard manager === cgmManager else { return }
        // display only
        dispatchCgmStatus()
    }
}

// MARK: - Device alert acknowledgement

extension BaseDeviceDataManager {
    /// Must only ever be reached from a real user gesture, never automatically when an alert arrives:
    /// on a pod this is what stops the physical beeping.
    nonisolated func acknowledgeDeviceAlert(_ identity: AlertIdentity, recordIdentifier: String? = nil) async {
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

    nonisolated func acknowledgeAllDeviceAlerts() async {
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

    private nonisolated func acknowledgeDeviceAlert(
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

    private nonisolated func tellDeviceAlertWasAcknowledged(_ identity: AlertIdentity) async -> Error? {
        var alertResponder: AlertResponder?
        if let pumpManager = pumpManager, identity.managerIdentifier == pumpManager.pluginIdentifier {
            alertResponder = pumpManager
        } else if let cgmManager = cgmManager, identity.managerIdentifier == cgmManager.pluginIdentifier {
            alertResponder = cgmManager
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

        do {
            try await alertResponder.acknowledgeAlert(alertIdentifier: identity.alertIdentifier)
            return nil
        } catch {
            return error
        }
    }
}

extension BaseDeviceDataManager {
    func updatePumpManagerBLEHeartbeatPreference() {
        pumpManager?.setMustProvideBLEHeartbeat(pumpManagerMustProvideBLEHeartbeat)
    }

    nonisolated func cgmInfo() -> GlucoseSourceInfo? {
        guard let cgmManager = self.cgmManager else { return nil }
        return KnownPlugins.cgmInfo(for: cgmManager)
    }
}

// MARK: - CGMManagerOnboardingDelegate (reached through DeviceDelegate)

extension BaseDeviceDataManager {
    nonisolated func cgmManagerOnboarding(didCreateCGMManager cgmManager: CGMManagerUI) {
        nonisolated(unsafe) let cgmManager = cgmManager
        onQueue {
            debug(.deviceManager, "CGM manager with identifier '\(cgmManager.pluginIdentifier)' created")
            $0.setCgmManager(cgmManager)
        }
    }

    nonisolated func cgmManagerOnboarding(didOnboardCGMManager cgmManager: CGMManagerUI) {
        precondition(cgmManager.isOnboarded)
        debug(.deviceManager, "CGM manager with identifier '\(cgmManager.pluginIdentifier)' onboarded")

        refreshDeviceData()
    }
}

// MARK: - PumpManagerOnboardingDelegate (reached through DeviceDelegate)

extension BaseDeviceDataManager {
    nonisolated func pumpManagerOnboarding(didCreatePumpManager pumpManager: PumpManagerUI) {
        nonisolated(unsafe) let pumpManager = pumpManager
        onQueue {
            debug(.deviceManager, "Pump manager with identifier '\(pumpManager.pluginIdentifier)' created")
            $0.setPumpManager(pumpManager)
            if let insulinType = pumpManager.status.insulinType {
                Task { [settingsManager = $0.settingsManager] in
                    await settingsManager.updateInsulinCurve(insulinType)
                }
            }
        }
    }

    nonisolated func pumpManagerOnboarding(didOnboardPumpManager pumpManager: PumpManagerUI) {
        precondition(pumpManager.isOnboarded)
        debug(.deviceManager, "Pump manager with identifier '\(pumpManager.pluginIdentifier)' onboarded")

        refreshDeviceData()
    }
}

private extension BaseDeviceDataManager {
    private func dispatchPumpInfo() {
        guard let pumpManager else {
            appCoordinator.setPumpInfo(nil)
            return
        }

        let info = PumpDisplayInfo(
            identifier: pumpManager.pluginIdentifier,
            kind: KnownPlugins.headerPump(for: pumpManager),
            name: pumpManager.localizedTitle,
            isOnboarded: pumpManager.isOnboarded,
            image: pumpManager.smallImage,
            expiresAt: KnownPlugins.pumpExpirationDate(pumpManager),
            podActivatedAt: KnownPlugins.pumpActivationDate(pumpManager),
            deliveryUnitActive: KnownPlugins.isDeliveryUnitActive(pumpManager)
        )

        appCoordinator.setPumpInfo(info)
    }

    private func dispatchPumpStatus() {
        guard let pumpManager = self.pumpManager else {
            appCoordinator.setPumpStatus(nil)
            appCoordinator.setBolusStarting(nil)
            updateBolusReporter(.noBolus, pumpManager: nil)
            appCoordinator.setManualTempBasal(false)
            return
        }

        // one read: the published isBolusing and the reporter must agree on the bolus state
        let pumpManagerStatus = pumpManager.status
        let status = pumpStatus(for: pumpManager, status: pumpManagerStatus)
        appCoordinator.setPumpStatus(status)

        let bolusState = pumpManagerStatus.bolusState
        updateBolusReporter(bolusState, pumpManager: pumpManager)
        // after the reporter's progress and amount: "Starting bolus" goes when the bar can take its place
        appCoordinator.setBolusStarting(bolusState == .initiating ? lastRequestedBolusAmount.value : nil)

        appCoordinator.setManualTempBasal(KnownPlugins.isManualTempBasalActive(pumpManager) ?? false)
    }

    private func dispatchCgmInfo() {
        guard let cgmManager = self.cgmManager else {
            appCoordinator.setCgmInfo(nil)
            appCoordinator.setCgmStatus(nil)
            return
        }

        let pumpIsCgm: Bool
        if let pump = pumpManager {
            pumpIsCgm = (cgmManager as AnyObject) === (pump as AnyObject)
        } else {
            pumpIsCgm = false
        }

        let info = CgmDisplayInfo(
            identifier: cgmManager.pluginIdentifier,
            identifierForStatistics: KnownPlugins.cgmIdForStatistics(for: cgmManager),
            name: cgmManager.localizedTitle,
            isOnboarded: cgmManager.isOnboarded,
            image: (cgmManager as? CGMManagerUI)?.smallImage,
            pumpIsCgm: pumpIsCgm,
            providesHeartbeat: cgmManager.providesBLEHeartbeat,
            allowCalibrations: KnownPlugins.allowCalibrations(for: cgmManager),
            appURL: cgmManager.appURL,
            glucoseUploadSupported: KnownPlugins.glucoseUploadingAvailable(for: cgmManager)
        )

        appCoordinator.setCgmInfo(info)
    }

    private func dispatchCgmStatus() {
        guard let cgmManager else {
            appCoordinator.setCgmStatus(nil)
            return
        }

        // one read: the message, the icon and the level are one highlight's
        let highlight = DeviceStatusHighlightDisplay((cgmManager as? CGMManagerUI)?.cgmStatusHighlight)
        let status = CgmDisplayStatus(
            statusHighlight: highlight?.message,
            highlight: highlight,
            sessionStartDate: KnownPlugins.sessionStart(cgmManager: cgmManager),
            shouldUploadGlucose: cgmManager.shouldSyncToRemoteService || ConfigOverrides.allowUploadsFromNightscoutCGM,
            oneMinuteReadings: KnownPlugins.isOneMinuteReadingsEnabled(for: cgmManager),
            // here, not in CgmDisplayInfo: the G7 lifetime (10 vs 15 days) is known only after the sensor connects
            sensorDays: KnownPlugins.cgmSensorLifetime(cgmManager)
        )

        appCoordinator.setCgmStatus(status)
    }

    /// The current CGM to the CGM session store (`CGMSessionStore.record`: queued, returns at once). An `.updated` one
    /// (it comes with every reading) only when it differs from the last one recorded (`CGMSnapshot.isSameState`): a few
    /// property reads and a compare.
    private func recordCGMSession(_ kind: CGMSessionEvent.Kind, lastReadingAt: Date?) {
        let cgm = cgmManager.map { manager in
            CGMSnapshot(
                plugin: manager.pluginIdentifier,
                cgmId: KnownPlugins.cgmIdForStatistics(for: manager),
                name: manager.localizedTitle,
                sensorStart: KnownPlugins.sessionStart(cgmManager: manager),
                expectedLife: KnownPlugins.cgmSensorLifetime(manager),
                oneMinute: KnownPlugins.isOneMinuteReadingsEnabled(for: manager),
                sensorId: KnownPlugins.sensorId(cgmManager: manager),
                device: cgmDevice(manager)
            )
        }
        var changed = true
        lastRecordedCGM.mutate { last in
            if kind == .updated {
                changed = !CGMSnapshot.isSameState(last, cgm)
            }
            if changed {
                last = cgm
            }
        }
        guard changed else { return }
        cgmSessionStore.record(CGMSessionEvent(kind: kind, cgm: cgm, at: Date(), lastReadingAt: lastReadingAt))
    }

    /// The CGM session's Nightscout `device`: the manager's status device's, else the newest readings' when this
    /// manager sent them, else as a reading without a device has it (the source app, the title).
    private func cgmDevice(_ manager: CGMManager) -> String? {
        if let device = manager.cgmManagerStatus.device {
            return KnownPlugins.nightscoutDevice(device, cgmManager: manager)
        }
        if let latest = latestCgmDevice.value, latest.plugin == manager.pluginIdentifier {
            return latest.device
        }
        return KnownPlugins.nightscoutDevice(nil, cgmManager: manager)
    }

    private func setupCGM() {
        dispatchPrecondition(condition: .onQueue(processQueue))

        updatePumpManagerBLEHeartbeatPreference()

        if let cgmManager {
            cgmManager.cgmManagerDelegate = deviceDelegate

            if let cgmManagerUI = cgmManager as? CGMManagerUI {
                addDisplayGlucoseUnitObserver(cgmManagerUI)
            }
        }

        dispatchCgmInfo()
        dispatchCgmStatus()
    }

    private func setupPump() {
        dispatchPrecondition(condition: .onQueue(processQueue))

        updatePumpManagerBLEHeartbeatPreference()

        if let pumpManager {
            pumpManager.pumpManagerDelegate = deviceDelegate
        }
        dispatchPumpInfo()
        dispatchPumpStatus()
    }
}

extension BaseDeviceDataManager {
    nonisolated func enactTempBasal(unitsPerHour: Decimal, for duration: TimeInterval, concentration: Double) async throws {
        guard let pump = pumpManager else {
            throw APSError.pumpNotConfigured
        }
        return try await withCheckedThrowingContinuation { continuation in
            let unitsPerHourAdjustedForConcentration = DoseEntry.toDeviceUnits(unitsPerHour, concentration: concentration)
            let unitsPerHourAdjustedForConcentrationAndRounded = pump
                .roundToSupportedBasalRate(unitsPerHour: unitsPerHourAdjustedForConcentration)

            let doseId = UUID()
            pump.enactTempBasal(
                doseId: doseId,
                unitsPerHour: unitsPerHourAdjustedForConcentrationAndRounded,
                for: duration
            ) { error in
                if let error = error {
                    debug(
                        .apsManager,
                        "Temp basal failed: \(unitsPerHour) (adjusted: \(unitsPerHourAdjustedForConcentrationAndRounded)) for: \(duration), dose \(doseId) - \(error.localizedDescription)"
                    )
                    self.recordCommandFailure(
                        .tempBasal(unitsPerHour: unitsPerHour, duration: duration),
                        error: error
                    )
                    continuation.resume(throwing: APSError.pumpError(error))
                } else {
                    debug(
                        .apsManager,
                        "Temp basal succeeded: \(unitsPerHour) (adjusted: \(unitsPerHourAdjustedForConcentrationAndRounded)) for: \(duration), dose \(doseId)"
                    )
                    continuation.resume()
                }
            }
        }
    }

    nonisolated func enactBolus(units: Decimal, automatic: Bool, concentration: Double) async throws -> Decimal {
        guard let pump = pumpManager else {
            throw APSError.pumpNotConfigured
        }

        lastBolusConcentration.value = concentration
        let unitsAdjustedForConcentration = DoseEntry.toDeviceUnits(units, concentration: concentration)
        let unitsAdjustedForConcentrationAndRounded = pump.roundToSupportedBolusVolume(units: unitsAdjustedForConcentration)
        guard unitsAdjustedForConcentrationAndRounded > 0 else {
            debug(.apsManager, "bolus \(units)U rounds to 0U device units at concentration \(concentration) - skipping")
            return 0
        }

        // convert automatic
        let automaticValue = automatic ? BolusActivationType.automatic : BolusActivationType.manualRecommendationAccepted

        lastRequestedBolusAmount.value = DoseEntry.fromDeviceUnits(
            unitsAdjustedForConcentrationAndRounded,
            concentration: concentration
        )

        let doseId = UUID()
        return try await withCheckedThrowingContinuation { continuation in
            pump.enactBolus(
                doseId: doseId,
                units: unitsAdjustedForConcentrationAndRounded,
                activationType: automaticValue
            ) { error in
                // the pump has answered: .initiating is over for this request
                self.lastRequestedBolusAmount.value = nil
                if let error = error {
                    debug(
                        .apsManager,
                        "bolus failed: \(units) (adjusted: \(unitsAdjustedForConcentrationAndRounded)), dose \(doseId) - \(error.localizedDescription)"
                    )
                    self.recordCommandFailure(.bolus(units: units, automatic: automatic), error: error)
                    continuation.resume(throwing: APSError.pumpError(error))
                } else {
                    debug(
                        .apsManager,
                        "bolus started: \(units) (adjusted: \(unitsAdjustedForConcentrationAndRounded)), dose \(doseId)"
                    )
                    let enactedAmount = DoseEntry.fromDeviceUnits(
                        unitsAdjustedForConcentrationAndRounded,
                        concentration: concentration
                    )
                    continuation.resume(returning: enactedAmount)
                }
            }
        }
    }

    nonisolated func cancelBolus() async throws {
        guard let pump = pumpManager else {
            throw APSError.pumpNotConfigured
        }
        return try await withCheckedThrowingContinuation { continuation in
            pump.cancelBolus { result in
                switch result {
                case .success:
                    debug(.apsManager, "Cancel Bolus succeeded")
                    continuation.resume()
                case let .failure(error):
                    debug(.apsManager, "Cancel Bolus failed")
                    self.recordCommandFailure(.cancelBolus, error: error)
                    continuation.resume(throwing: APSError.pumpError(error))
                }
            }
        }
    }

    nonisolated func suspendDelivery() async throws {
        guard let pump = pumpManager else {
            throw APSError.pumpNotConfigured
        }
        return try await withCheckedThrowingContinuation { continuation in
            pump.suspendDelivery { error in
                if let error = error {
                    self.recordCommandFailure(.suspendDelivery, error: error)
                    continuation.resume(throwing: APSError.pumpError(error))
                } else {
                    continuation.resume()
                }
            }
        }
    }

    nonisolated func resumeDelivery() async throws {
        guard let pump = pumpManager else {
            throw APSError.pumpNotConfigured
        }
        return try await withCheckedThrowingContinuation { continuation in
            pump.resumeDelivery { error in
                if let error = error {
                    self.recordCommandFailure(.resumeDelivery, error: error)
                    continuation.resume(throwing: APSError.pumpError(error))
                } else {
                    continuation.resume()
                }
            }
        }
    }

    nonisolated func roundBolus(amount: Decimal, maxBolus: Decimal) -> Decimal {
        guard let pump = pumpManager else { return amount }
        let rounded = Decimal(pump.roundToSupportedBolusVolume(units: Double(amount)))
        let maxBolus = Decimal(pump.roundToSupportedBolusVolume(units: Double(maxBolus)))
        return min(rounded, maxBolus)
    }

    nonisolated func roundToSupportedBasalRate(unitsPerHour: Double) throws -> Double {
        guard let pump = pumpManager else {
            throw APSError.pumpNotConfigured
        }
        return pump.roundToSupportedBasalRate(unitsPerHour: unitsPerHour)
    }

    nonisolated func currentTempBasal(concentration: Double) throws -> TempBasal {
        guard let pump = pumpManager else {
            throw APSError.pumpNotConfigured
        }
        guard let basalDeliveryState = pump.status.basalDeliveryState else {
            throw APSError.invalidPumpState(message: "Basal delivery state is unavailable")
        }

        let now = Date.now

        switch basalDeliveryState {
        case .active:
            return TempBasal(duration: 0, rate: 0, temp: .absolute, timestamp: now)
        case .suspended:
            return TempBasal(duration: 0, rate: 0, temp: .absolute, timestamp: now)
        case let .tempBasal(dose):
            let rate = dose.unitsPerHourAdjustedForConcentration(concentration)
            let durationMin = max(0, Int(dose.endDate.timeIntervalSince(now) / 60))
            return TempBasal(duration: durationMin, rate: rate, temp: .absolute, timestamp: now)
        default:
            throw APSError.invalidPumpState(message: "Invalid basal delivery state: \(String(describing: basalDeliveryState))")
        }
    }

    nonisolated func createBolusProgressReporter(reportingOn dispatchQueue: DispatchQueue) throws -> DoseProgressReporter? {
        guard let pump = pumpManager else {
            throw APSError.pumpNotConfigured
        }
        return pump.createBolusProgressReporter(reportingOn: dispatchQueue)
    }

    nonisolated func syncBasalRateSchedule(
        items basals: [BasalProfileEntry],
        concentration: Double
    ) async throws -> [BasalProfileEntry]? {
        guard let pump = pumpManager else { return nil }

        // Only rates the pump can deliver are sent: it would round the others down on its own, and the saved profile
        // would no longer be what runs.
        let supportedBasalRates = pump.supportedBasalRates
        let rounded = try basals.checkedForPump(
            supportedBasalRates: supportedBasalRates,
            concentration: concentration,
            minimumEntryDuration: pump.minimumBasalScheduleEntryDuration,
            maximumEntryCount: pump.maximumBasalScheduleEntryCount
        )
        let scheduleItems = rounded.pumpScheduleItems(supportedBasalRates: supportedBasalRates, concentration: concentration)

        return try await withCheckedThrowingContinuation { continuation in
            pump.syncBasalRateSchedule(items: scheduleItems) { result in
                switch result {
                case let .success(saved):
                    debug(.service, "Basals saved to pump!")
                    let adjustedBasals = saved.items
                        .map { BasalProfileEntry(startTime: $0.startTime, rate: $0.value * concentration) }
                        .map { BasalProfileEntry(start: $0.start, minutes: $0.minutes, rate: $0.rate.roundedBasalRate) }
                    continuation.resume(returning: adjustedBasals)
                case let .failure(error):
                    self.recordCommandFailure(.syncBasalSchedule, error: error)
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    nonisolated func syncDeliveryLimits(pumpSettings: PumpSettings) async throws
        -> (maximumBolus: Double?, maximumBasalRate: Double?)?
    {
        guard let pump = pumpManager else { return nil }
        let limits = DeliveryLimits(
            maximumBasalRate: LoopQuantity(unit: .internationalUnitsPerHour, doubleValue: Double(pumpSettings.maxBasal)),
            maximumBolus: LoopQuantity(unit: .internationalUnit, doubleValue: Double(pumpSettings.maxBolus))
        )
        return try await withCheckedThrowingContinuation { continuation in
            pump.syncDeliveryLimits(limits: limits) { result in
                switch result {
                case let .success(actual):
                    // Store the limits from the pumpManager to ensure the correct values
                    // Example: Dana pumps don't allow to set these limits, only to fetch them
                    // This will ensure we always have the correct values stored
                    let settings = (
                        maximumBolus: actual.maximumBolus?.doubleValue(for: .internationalUnit),
                        maximumBasalRate: actual.maximumBasalRate?.doubleValue(for: .internationalUnitsPerHour)
                    )

                    continuation.resume(returning: settings)
                case let .failure(error):
                    self.recordCommandFailure(.syncDeliveryLimits, error: error)
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private nonisolated func pumpStatus(
        for pumpManager: PumpManagerUI,
        status pumpManagerStatus: PumpManagerStatus
    ) -> PumpDisplayStatus? {
        let batteryPercent = Int((pumpManagerStatus.pumpBatteryChargeRemaining ?? 1) * 100)
        let battery = Battery(
            percent: batteryPercent,
            voltage: nil,
            string: batteryPercent >= 10 ? .normal : .low,
            display: pumpManagerStatus.pumpBatteryChargeRemaining != nil
        )

        let isBolusing = pumpManagerStatus.bolusState != .noBolus
        let isSuspended = pumpManagerStatus.basalDeliveryState?.isSuspended ?? true
        let statusType: PumpDisplayStatus.StatusType = isSuspended ? .suspended : (isBolusing ? .bolusing : .normal)
        // one read: the message, the icon and the level are one highlight's
        let highlight = DeviceStatusHighlightDisplay(pumpManager.pumpStatusHighlight)

        return PumpDisplayStatus(
            status: statusType,
            reservoir: KnownPlugins.pumpReservoir(pumpManagerStatus, of: pumpManager),
            statusHighlight: highlight?.message,
            highlight: highlight,
            timeZone: pumpManagerStatus.timeZone,
            battery: battery,
            deliveryIsUncertain: pumpManagerStatus.deliveryIsUncertain,
            isSuspended: isSuspended,
            isInoperable: pumpManagerStatus.basalDeliveryState == .pumpInoperable || pumpManager.isInoperable,
            inoperableDescription: pumpManager.localizedInoperableDescription,
            tempBasal: TempBasalDisplay(basalDeliveryState: pumpManagerStatus.basalDeliveryState),
            isBolusing: isBolusing,
            supportedBasalRates: pumpManager.supportedBasalRates,
            supportedBolusVolumes: pumpManager.supportedBolusVolumes,
            model: KnownPlugins.pumpModel(pumpManager),
            timestamp: Date.now
        )
    }

    /// Display only. A pump's status highlight may change with time alone (signal loss, an expired patch), with no
    /// delegate callback: the pump status is published again when the highlight is not the published one.
    private func refreshPumpStatusHighlight() {
        guard let pumpManager, let published = appCoordinator.pumpStatus.value else { return }
        guard published.highlight != DeviceStatusHighlightDisplay(pumpManager.pumpStatusHighlight) else { return }
        appCoordinator.setPumpStatus(pumpStatus(for: pumpManager, status: pumpManager.status))
    }

    nonisolated func currentPumpStatus() -> PumpDisplayStatus? {
        guard let pumpManager else { return nil }
        return pumpStatus(for: pumpManager, status: pumpManager.status)
    }
}

// MARK: - DeviceDelegate

/// The device managers' delegate. LoopKit's delegate protocols refine main-actor protocols (`PersistedAlertStore`,
/// the onboarding delegates) that an actor cannot adopt: this object adopts them and hands each call to the
/// device data manager. Awaited calls run there on the process queue; none of them awaits the main actor or the loop.
///
/// LoopKit's manager and value types are not Sendable. The drivers call their delegate from their own queues and
/// expect it to be callable from any thread, so the values are handed to the manager as `nonisolated(unsafe)`.
private final class DeviceDelegate: @unchecked Sendable {
    /// Set once, in the manager's init, before any device or screen holds this object.
    weak var manager: BaseDeviceDataManager?

    private struct ManagerGone: Error {}
}

extension DeviceDelegate: PumpManagerDelegate {
    func pumpManagerBLEHeartbeatDidFire(_ pumpManager: PumpManager) async {
        nonisolated(unsafe) let pumpManager = pumpManager
        await manager?.pumpManagerBLEHeartbeatDidFire(pumpManager)
    }

    func pumpManagerMustProvideBLEHeartbeat(_ pumpManager: PumpManager) async -> Bool {
        manager?.pumpManagerMustProvideBLEHeartbeat(pumpManager) ?? true
    }

    func pumpManagerWantsDeletion(_ pumpManager: PumpManager) async {
        nonisolated(unsafe) let pumpManager = pumpManager
        await manager?.pumpManagerWantsDeletion(pumpManager)
    }

    func pumpManagerPumpWasReplaced(_ pumpManager: PumpManager) async {
        manager?.pumpManagerPumpWasReplaced(pumpManager)
    }

    func pumpManager(
        _ pumpManager: PumpManager,
        didUpdatePumpRecordsBasalProfileStartEvents pumpRecordsBasalProfileStartEvents: Bool
    ) async {
        manager?.pumpManager(pumpManager, didUpdatePumpRecordsBasalProfileStartEvents: pumpRecordsBasalProfileStartEvents)
    }

    func pumpManager(_ pumpManager: PumpManager, didError error: PumpManagerError) async {
        manager?.pumpManager(pumpManager, didError: error)
    }

    func pumpManager(
        _ pumpManager: PumpManager,
        hasNewPumpEvents events: [NewPumpEvent],
        lastReconciliation: Date?,
        replacePendingEvents: Bool
    ) async throws {
        guard let manager else { throw ManagerGone() }
        nonisolated(unsafe) let pumpManager = pumpManager
        let started = ContinuousClock.now
        defer {
            let elapsed = ContinuousClock.now - started
            if elapsed > .seconds(1) {
                warning(.deviceManager, "Storing \(events.count) pump events held the pump manager for \(elapsed)")
            }
        }
        try await manager.pumpManager(
            pumpManager,
            hasNewPumpEvents: events,
            lastReconciliation: lastReconciliation,
            replacePendingEvents: replacePendingEvents
        )
    }

    func pumpManager(
        _ pumpManager: PumpManager,
        didReadReservoirValue units: Double,
        at date: Date
    ) async throws -> (newValue: ReservoirValue, lastValue: ReservoirValue?, areStoredValuesContinuous: Bool) {
        guard let manager else { throw ManagerGone() }
        nonisolated(unsafe) let pumpManager = pumpManager
        await manager.pumpManager(pumpManager, didReadReservoirValue: units, at: date)
        return (
            newValue: Reservoir(startDate: Date(), unitVolume: units),
            lastValue: nil,
            areStoredValuesContinuous: true
        )
    }

    func pumpManager(_ pumpManager: PumpManager, didAdjustPumpClockBy adjustment: TimeInterval) async {
        manager?.pumpManager(pumpManager, didAdjustPumpClockBy: adjustment)
    }

    func pumpManagerDidUpdateState(_ pumpManager: PumpManager) async {
        nonisolated(unsafe) let pumpManager = pumpManager
        await manager?.pumpManagerDidUpdateState(pumpManager)
    }

    func pumpManager(_: PumpManager, didRequestBasalRateScheduleChange _: BasalRateSchedule) async throws {
        // TODO: [loopkit] should we do anything here?
        // from loop:
        // saveUpdatedBasalRateSchedule(basalRateSchedule)
    }

    func startDateToFilterNewPumpEvents(for pumpManager: PumpManager) async -> Date {
        manager?.startDateToFilterNewPumpEvents(for: pumpManager) ?? Date().subtractingTimeInterval(.hours(2))
    }

    var detectedSystemTimeOffset: TimeInterval {
        // TODO: [loopkit] loop has this:
        // trustedTimeChecker.detectedSystemTimeOffset
        // but is it even used by any real device manager?
        0
    }

    nonisolated var automaticDosingEnabled: Bool {
        // none of the actual pump plugins seem to even read this var
        true
    }

    nonisolated var automatedTreatmentState: AutomatedTreatmentState? { nil }

    /// Synchronous, from any thread. The pump managers send it from inside their delegate chain, so it is queued
    /// in order with the awaited calls.
    func pumpManager(_ pumpManager: PumpManager, didUpdate status: PumpManagerStatus, oldStatus: PumpManagerStatus) {
        nonisolated(unsafe) let pumpManager = pumpManager
        nonisolated(unsafe) let status = status
        nonisolated(unsafe) let oldStatus = oldStatus
        manager?.onQueue { $0.pumpManager(pumpManager, didUpdate: status, oldStatus: oldStatus) }
    }
}

extension DeviceDelegate: CGMManagerDelegate {
    func startDateToFilterNewData(for cgmManager: CGMManager) async -> Date? {
        manager?.startDateToFilterNewData(for: cgmManager)
    }

    func cgmManager(_ cgmManager: CGMManager, hasNew readingResult: CGMReadingResult) async {
        nonisolated(unsafe) let cgmManager = cgmManager
        nonisolated(unsafe) let readingResult = readingResult
        await manager?.cgmManager(cgmManager, hasNew: readingResult)
    }

    func cgmManager(_ cgmManager: CGMManager, hasNew events: [PersistedCgmEvent]) async {
        nonisolated(unsafe) let cgmManager = cgmManager
        nonisolated(unsafe) let events = events
        await manager?.cgmManager(cgmManager, hasNew: events)
    }

    func cgmManagerWantsDeletion(_ cgmManager: CGMManager) async {
        nonisolated(unsafe) let cgmManager = cgmManager
        await manager?.cgmManagerWantsDeletion(cgmManager)
    }

    func cgmManagerDidUpdateState(_ cgmManager: CGMManager) async {
        nonisolated(unsafe) let cgmManager = cgmManager
        await manager?.cgmManagerDidUpdateState(cgmManager)
    }

    func credentialStoragePrefix(for cgmManager: CGMManager) -> String {
        manager?.credentialStoragePrefix(for: cgmManager) ?? UUID().uuidString
    }

    /// Display only: order does not matter.
    func cgmManager(_ cgmManager: CGMManager, didUpdate status: CGMManagerStatus) {
        nonisolated(unsafe) let cgmManager = cgmManager
        nonisolated(unsafe) let status = status
        manager?.onQueue { $0.cgmManager(cgmManager, didUpdate: status) }
    }
}

// shared by the pump and CGM delegate protocols
extension DeviceDelegate {
    nonisolated func issueAlert(_ alert: Alert) {
        manager?.issueAlert(alert)
    }

    nonisolated func retractAlert(identifier: Alert.Identifier) {
        manager?.retractAlert(identifier: identifier)
    }

    func deviceManager(_ deviceManager: DeviceManager, recordAnalyticsEvent name: String, properties: [AnyHashable: Any]?) {
        manager?.deviceManager(deviceManager, recordAnalyticsEvent: name, properties: properties)
    }

    func deviceManager(
        _ deviceManager: DeviceManager,
        logEventForDeviceIdentifier deviceIdentifier: String?,
        type: DeviceLogEntryType,
        message: String,
        completion: ((Error?) -> Void)?
    ) {
        guard let manager else {
            completion?(nil)
            return
        }
        manager.deviceManager(
            deviceManager,
            logEventForDeviceIdentifier: deviceIdentifier,
            type: type,
            message: message,
            completion: completion
        )
    }

    // PersistedAlertStore: none of the device managers ever calls any of these functions ¯\_(ツ)_/¯

    nonisolated func doesIssuedAlertExist(identifier _: Alert.Identifier) async throws -> Bool {
        false
    }

    nonisolated func lookupAllUnretracted(managerIdentifier _: String) async throws -> [PersistedAlert] {
        []
    }

    nonisolated func lookupAllUnacknowledgedUnretracted(managerIdentifier _: String) async throws -> [PersistedAlert] {
        []
    }

    nonisolated func recordRetractedAlert(_: Alert, at _: Date) async throws {}
}

extension DeviceDelegate: PumpManagerOnboardingDelegate {
    func pumpManagerOnboarding(didCreatePumpManager pumpManager: PumpManagerUI) {
        manager?.pumpManagerOnboarding(didCreatePumpManager: pumpManager)
    }

    func pumpManagerOnboarding(didOnboardPumpManager pumpManager: PumpManagerUI) {
        manager?.pumpManagerOnboarding(didOnboardPumpManager: pumpManager)
    }

    func pumpManagerOnboarding(didPauseOnboarding _: PumpManagerUI) {}
}

extension DeviceDelegate: CGMManagerOnboardingDelegate {
    func cgmManagerOnboarding(didCreateCGMManager cgmManager: CGMManagerUI) {
        manager?.cgmManagerOnboarding(didCreateCGMManager: cgmManager)
    }

    func cgmManagerOnboarding(didOnboardCGMManager cgmManager: CGMManagerUI) {
        manager?.cgmManagerOnboarding(didOnboardCGMManager: cgmManager)
    }
}

// A Sendable wrapper around LoopKit's Locked.
// BaseDeviceDataManager uses this class to hold and safely modify references to CGM/pump managers.
// * Locked is not declared Sendable
// * CGM/pump managers are not Sendable - so our `@retroactive @unchecked Sendable` from LoopKit+Extensions.swift does not apply
private final class ManagerBox<T>: @unchecked Sendable {
    private let locked: Locked<T>
    init(_ value: T) { locked = Locked(value) }
    var value: T { get { locked.value } set { locked.value = newValue } }
    @discardableResult func mutate(_ body: (inout T) -> Void) -> T { locked.mutate(body) }
}

/// used to describe what failed in a recorded `LoopEvent`
private enum PumpCommand {
    case bolus(units: Decimal, automatic: Bool)
    case tempBasal(unitsPerHour: Decimal, duration: TimeInterval)
    case cancelBolus
    case suspendDelivery
    case resumeDelivery
    case syncBasalSchedule
    case syncDeliveryLimits

    var description: String {
        switch self {
        case let .bolus(units, automatic):
            let kind = automatic ?
                NSLocalizedString("automatic", comment: "Automatic bolus") :
                NSLocalizedString("manual", comment: "Manual bolus")
            return NSLocalizedString("Bolus", comment: "Pump command") + " \(units) U (\(kind))"
        case let .tempBasal(unitsPerHour, duration):
            return NSLocalizedString("Temp basal", comment: "Pump command") +
                " \(unitsPerHour) U/hr " +
                String(
                    format: NSLocalizedString("for %d min", comment: "Temp basal duration"),
                    Int(duration / 60)
                )
        case .cancelBolus:
            return NSLocalizedString("Cancel bolus", comment: "Pump command")
        case .suspendDelivery:
            return NSLocalizedString("Suspend delivery", comment: "Pump command")
        case .resumeDelivery:
            return NSLocalizedString("Resume delivery", comment: "Pump command")
        case .syncBasalSchedule:
            return NSLocalizedString("Sync basal profile", comment: "Pump command")
        case .syncDeliveryLimits:
            return NSLocalizedString("Sync delivery limits", comment: "Pump command")
        }
    }
}
