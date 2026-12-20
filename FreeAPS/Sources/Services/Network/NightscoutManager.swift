import Combine
import Foundation
import LoopKitUI
import Swinject
import UIKit

protocol NightscoutManager {
    func fetchGlucose(since date: Date, progress: ((Double) -> Void)?) -> AnyPublisher<[BloodGlucose], Never>
    func fetchCarbs() -> AnyPublisher<[CarbsEntry], Never>
    func fetchTempTargets() -> AnyPublisher<[TempTarget], Never>
    func fetchAnnouncements() -> AnyPublisher<[Announcement], Never>
    func deleteCarbs(_ date: Date)
    func deleteInsulin(at date: Date)
    func deleteManualGlucose(at: Date)
    func uploadOldGlucose(bloodGlucose: [BloodGlucose], completion: @escaping () -> Void, progress: @escaping (Double) -> Void)
    func uploadStatus()
    func uploadStatistics(dailystat: Statistics)
    func uploadVersion(json: BareMinimum)
    func uploadPreferences(_ preferences: NightscoutPreferences)
    func uploadProfileAndSettings(_: Bool)
    func uploadPreviousDayLog()
    func uploadOverride(_ profile: String, _ duration: Double, _ date: Date, consecutive: OverridePresets?)
    func deleteAnnouncements()
    func deleteAllNSoverrrides()
    func deleteOverride()
    func editOverride(_ profile: String, _ duration_: Double, _ date: Date)
    func fetchVersion()
}

final class BaseNightscoutManager: NightscoutManager, Injectable {
    @Injected() private var keychain: Keychain!
    @Injected() private var appCoordinator: AppCoordinator!
    @Injected() private var glucoseStorage: GlucoseStorage!
    @Injected() private var tempTargetsStorage: TempTargetsStorage!
    @Injected() private var carbsStorage: CarbsStorage!
    @Injected() private var pumpHistoryStorage: PumpHistoryStorage!
    @Injected() private var storage: FileStorage!
    @Injected() private var announcementsStorage: AnnouncementsStorage!
    @Injected() private var settingsManager: SettingsManager!
    @Injected() private var broadcaster: Broadcaster!
    @Injected() private var reachabilityManager: ReachabilityManager!
    @Injected() var healthkitManager: HealthKitManager!

    let overrideStorage = OverrideStorage()

    private let processQueue = DispatchQueue(label: "BaseNetworkManager.processQueue")
    private var ping: TimeInterval?

    // Only touched on processQueue: Set<AnyCancellable> is not thread-safe.
    private var lifetime = Lifetime()

    // Pending log upload — set when upload fails or network is unavailable at rotation time.
    // Persisted to disk (log_pending.txt + UserDefaults) so the upload survives app restarts.
    // Cleared automatically on successful upload.
    private var pendingLogDate: String?
    private var pendingLogData: Data?
    private let pendingLogDateKey = "iAPS.pendingLogUploadDate"

    private var isNetworkReachable: Bool {
        reachabilityManager.isReachable
    }

    private var isUploadEnabled: Bool {
        settingsManager.settings.isUploadEnabled
    }

    private var isStatsUploadEnabled: Bool {
        settingsManager.settings.uploadStats
    }

    private var isLogUploadEnabled: Bool {
        // Logs are uninterpretable without the settings/profile they ran under,
        // so they only upload when full Backup is also enabled.
        settingsManager.settings.uploadStats && settingsManager.settings.uploadLogs
    }

    private var isUploadGlucoseEnabled: Bool {
        appCoordinator.shouldUploadGlucose
    }

    private var name: String {
        CoreDataStorage().fetchSettingProfileName()
    }

    private var nightscoutAPI: NightscoutAPI? {
        guard let urlString = keychain.getValue(String.self, forKey: NightscoutConfig.Config.urlKey),
              let url = URL(string: urlString),
              let secret = keychain.getValue(String.self, forKey: NightscoutConfig.Config.secretKey)
        else {
            return nil
        }
        return NightscoutAPI(url: url, secret: secret)
    }

    init(resolver: Resolver) {
        injectServices(resolver)
        subscribe()
        checkPendingUpload()
    }

    private func subscribe() {
        broadcaster.register(PumpHistoryObserver.self, observer: self)
        broadcaster.register(CarbsObserver.self, observer: self)
        broadcaster.register(TempTargetsObserver.self, observer: self)
        broadcaster.register(GlucoseObserver.self, observer: self)
        _ = reachabilityManager.startListening(onQueue: processQueue) { [weak self] status in
            debug(.nightscout, "Network status: \(status)")
            // Retry any queued log upload when connectivity is restored
            if self?.isNetworkReachable == true {
                self?.retryPendingLogUpload()
            }
        }
        Foundation.NotificationCenter.default.addObserver(
            forName: .logDidRotate,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            self?.handleLogRotation(notification)
        }
    }

    private func handleLogRotation(_ notification: Notification) {
        guard isLogUploadEnabled else { return }
        guard let logDate = notification.userInfo?["logDate"] as? Date else { return }

        let dateFmt = DateFormatter()
        dateFmt.dateFormat = "yyyy-MM-dd"
        dateFmt.locale = Locale(identifier: "en_US_POSIX")
        let dateString = dateFmt.string(from: logDate)
        let appId = keychain.getIdentifier()

        guard let logData = try? Data(contentsOf: URL(fileURLWithPath: SimpleLogReporter.logFilePrev)),
              !logData.isEmpty
        else {
            debug(.nightscout, "Log upload skipped — log_prev.txt missing or empty")
            return
        }

        guard isNetworkReachable else {
            debug(.nightscout, "Log upload queued for \(dateString) — no network at rotation time")
            savePendingUpload(date: dateString, data: logData)
            return
        }

        performLogUpload(logData: logData, dateString: dateString, appId: appId)
    }

    private func performLogUpload(logData: Data, dateString: String, appId: String) {
        processQueue.async {
            let nightscout = NightscoutAPI(url: IAPSconfig.statURL)
            nightscout.uploadLog(logData, logDate: dateString, appId: appId)
                .retry(2)
                .sink(
                    receiveCompletion: { [weak self] completion in
                        if case let .failure(error) = completion {
                            debug(
                                .nightscout,
                                "Log upload failed for \(dateString) (will retry on next network reconnect): \(error.localizedDescription)"
                            )
                            self?.savePendingUpload(date: dateString, data: logData)
                        }
                    },
                    receiveValue: { [weak self] _ in
                        debug(.nightscout, "Log upload succeeded for \(dateString)")
                        self?.clearPendingUpload()
                    }
                )
                .store(in: &self.lifetime)
        }
    }

    private func retryPendingLogUpload() {
        guard isLogUploadEnabled,
              let dateString = pendingLogDate,
              let logData = pendingLogData
        else { return }

        debug(.nightscout, "Retrying log upload for \(dateString)")
        performLogUpload(logData: logData, dateString: dateString, appId: keychain.getIdentifier())
    }

    // ── Pending-upload persistence ────────────────────────────────────────────

    /// Writes the failed log to disk and records its date in UserDefaults so the
    /// upload can be resumed after the app is killed and relaunched.
    private func savePendingUpload(date: String, data: Data) {
        try? data.write(to: URL(fileURLWithPath: SimpleLogReporter.logFilePending))
        UserDefaults.standard.set(date, forKey: pendingLogDateKey)
        pendingLogDate = date
        pendingLogData = data
    }

    /// Removes the pending log file and UserDefaults entry after a successful upload.
    private func clearPendingUpload() {
        try? FileManager.default.removeItem(atPath: SimpleLogReporter.logFilePending)
        UserDefaults.standard.removeObject(forKey: pendingLogDateKey)
        pendingLogDate = nil
        pendingLogData = nil
    }

    /// Called at app launch — restores pending state from disk and triggers an
    /// upload attempt if the network is already available.
    private func checkPendingUpload() {
        guard let date = UserDefaults.standard.string(forKey: pendingLogDateKey),
              let data = try? Data(contentsOf: URL(fileURLWithPath: SimpleLogReporter.logFilePending)),
              !data.isEmpty
        else {
            // No valid pending file — remove any orphaned UserDefaults key
            UserDefaults.standard.removeObject(forKey: pendingLogDateKey)
            return
        }

        pendingLogDate = date
        pendingLogData = data
        debug(.nightscout, "Found pending log upload for \(date) — will upload when network is available")

        if isNetworkReachable {
            retryPendingLogUpload()
        }
    }

    func uploadPreviousDayLog() {
        let dateFmt = DateFormatter()
        dateFmt.dateFormat = "yyyy-MM-dd"
        dateFmt.locale = Locale(identifier: "en_US_POSIX")
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date()
        let dateString = dateFmt.string(from: yesterday)
        let appId = keychain.getIdentifier()

        guard let logData = try? Data(contentsOf: URL(fileURLWithPath: SimpleLogReporter.logFilePrev)),
              !logData.isEmpty
        else {
            debug(.nightscout, "Manual log upload skipped — log_prev.txt missing or empty")
            return
        }

        processQueue.async {
            let nightscout = NightscoutAPI(url: IAPSconfig.statURL)
            nightscout.uploadLog(logData, logDate: dateString, appId: appId)
                .retry(2)
                .sink(
                    receiveCompletion: { completion in
                        if case let .failure(error) = completion {
                            debug(.nightscout, "Manual log upload failed: \(error.localizedDescription)")
                        }
                    },
                    receiveValue: { _ in
                        debug(.nightscout, "Manual log upload succeeded for \(dateString)")
                    }
                )
                .store(in: &self.lifetime)
        }
    }

    private func saveToCoreData(_ name: String) {
        CoreDataStorage().profileSettingUploaded(name: name)
    }

    func sourceInfo() -> [String: Any]? {
        if let ping = ping {
            return [GlucoseSourceKey.nightscoutPing.rawValue: ping]
        }
        return nil
    }

    func fetchGlucose(since date: Date, progress: ((Double) -> Void)?) -> AnyPublisher<[BloodGlucose], Never> {
        ping = nil

        guard isNetworkReachable else {
            return Just([]).eraseToAnyPublisher()
        }

        let maybeNightscout = nightscoutAPI

        guard let nightscout = maybeNightscout else {
            return Just([]).eraseToAnyPublisher()
        }

        let startDate = Date()
        let secondsToFetch = Double(startDate.timeIntervalSince1970 - date.timeIntervalSince1970)
        func paginate(until: Date?, acc: [BloodGlucose]) -> AnyPublisher<[BloodGlucose], Error> {
            debug(.nightscout, "requesting glucose records page from nightscout: \(date) .. \(String(describing: until))")
            return nightscout.fetchLastGlucose(sinceDate: date, untilDate: until)
                .flatMap { chunk -> AnyPublisher<[BloodGlucose], Error> in
                    guard let oldest = chunk.min(by: { $0.dateString < $1.dateString }) else {
                        // empty chunk, nothing more to request
                        progress?(100.0)
                        return Just(acc).setFailureType(to: Error.self).eraseToAnyPublisher()
                    }

                    let secondsFetched = Double(startDate.timeIntervalSince1970 - oldest.dateString.timeIntervalSince1970)
                    if secondsToFetch > 0 {
                        progress?((secondsFetched / secondsToFetch).clamped(0.0 ... 100.0))
                    }

                    return paginate(until: oldest.dateString, acc: acc + chunk)
                }
                .eraseToAnyPublisher()
        }

        return paginate(until: nil, acc: []) // start with no upper bound on date
            .tryCatch({ (error) -> AnyPublisher<[BloodGlucose], Error> in
                print(error.localizedDescription)
                return Just([]).setFailureType(to: Error.self).eraseToAnyPublisher()
            })
            .replaceError(with: [])
            .handleEvents(receiveOutput: { value in
                guard value.isNotEmpty else { return }
                self.ping = Date().timeIntervalSince(startDate)
            })
            .eraseToAnyPublisher()
    }

//    var glucoseManager: FetchGlucoseManager?
//    var cgmManager: CGMManagerUI?
//    var cgmType: CGMType = .nightscout

    func fetchCarbs() -> AnyPublisher<[CarbsEntry], Never> {
        guard let nightscout = nightscoutAPI, isNetworkReachable else {
            return Just([]).eraseToAnyPublisher()
        }

        let since = carbsStorage.syncDate()
        return nightscout.fetchCarbs(sinceDate: since)
            .replaceError(with: [])
            .eraseToAnyPublisher()
    }

    /// Asks open-iaps.app for the published versions, at most once an hour counted from the last
    /// attempt. A failed request stores nothing (the API maps errors to an empty Version, which
    /// saveVNr drops), so callers that fetch "while the stored check is stale" would otherwise
    /// repeat the request — with its retries — on every call while the server is unreachable.
    func fetchVersion() {
        guard isNetworkReachable else {
            return
        }
        let defaults = UserDefaults.standard
        let lastAttempt = defaults.object(forKey: IAPSconfig.versionCheckAttempted) as? Date ?? .distantPast
        guard lastAttempt < Date.now.addingTimeInterval(-1.hours.timeInterval) else { return }
        defaults.set(Date.now, forKey: IAPSconfig.versionCheckAttempted)
        let nightscout = NightscoutAPI(url: IAPSconfig.statURL)
        processQueue.async {
            nightscout.fetchVersion()
                .sink { completion in
                    switch completion {
                    case .finished:
                        debug(.nightscout, "Version fetched from " + IAPSconfig.statURL.absoluteString)
                    case let .failure(error):
                        debug(.nightscout, error.localizedDescription)
                    }
                }
            receiveValue: { a in
                CoreDataStorage().saveVNr(a)
            }
            .store(in: &self.lifetime)
        }
    }

    func fetchTempTargets() -> AnyPublisher<[TempTarget], Never> {
        guard let nightscout = nightscoutAPI, isNetworkReachable else {
            return Just([]).eraseToAnyPublisher()
        }

        let since = tempTargetsStorage.syncDate()
        return nightscout.fetchTempTargets(sinceDate: since)
            .replaceError(with: [])
            .eraseToAnyPublisher()
    }

    func fetchAnnouncements() -> AnyPublisher<[Announcement], Never> {
        guard let nightscout = nightscoutAPI, isNetworkReachable else {
            return Just([]).eraseToAnyPublisher()
        }
        let since = announcementsStorage.syncDate()
        return nightscout.fetchAnnouncement(sinceDate: since)
            .replaceError(with: [])
            .eraseToAnyPublisher()
    }

    func deleteCarbs(_ date: Date) {
        guard let nightscout = nightscoutAPI, isUploadEnabled else {
            carbsStorage.deleteCarbsAndFPUs(at: date)
            healthkitManager.deleteCarbs(date: date)
            return
        }

        healthkitManager.deleteCarbs(date: date)
        carbsStorage.deleteCarbsAndFPUs(at: date)

        processQueue.async {
            nightscout.deleteCarbs(date)
                .collect()
                .sink { completion in
                    switch completion {
                    case .finished:
                        debug(.nightscout, "Carbs with date \(date) deleted from NS.")
                    case let .failure(error):
                        info(
                            .nightscout,
                            "Deletion of carbs in NightScout not done \n \(error.localizedDescription)",
                            type: MessageType.warning
                        )
                    }
                } receiveValue: { _ in }
                .store(in: &self.lifetime)
        }
    }

    func deleteAnnouncements() {
        guard let nightscout = nightscoutAPI, isUploadEnabled else {
            return
        }
        processQueue.async {
            nightscout.deleteAnnouncements()
                .collect()
                .sink { completion in
                    switch completion {
                    case .finished:
                        debug(.nightscout, "Annuncement(s) deleted from NS.")

                    case let .failure(error):
                        info(
                            .nightscout,
                            "Deletion of Announcements not possible \(error.localizedDescription)",
                            type: MessageType.warning
                        )
                    }
                } receiveValue: { _ in }
                .store(in: &self.lifetime)
        }
    }

    func deleteInsulin(at date: Date) {
        guard let nightscout = nightscoutAPI, isUploadEnabled else {
            pumpHistoryStorage.deleteInsulin(at: date)
            return
        }

        processQueue.async {
            nightscout.deleteInsulin(at: date)
                .sink { completion in
                    switch completion {
                    case .finished:
                        self.pumpHistoryStorage.deleteInsulin(at: date)
                        debug(.nightscout, "Insulin deleted from NS")
                    case let .failure(error):
                        debug(.nightscout, error.localizedDescription)
                    }
                } receiveValue: {}
                .store(in: &self.lifetime)
        }
    }

    func deleteManualGlucose(at date: Date) {
        guard let nightscout = nightscoutAPI, isUploadEnabled else {
            return
        }
        processQueue.async {
            nightscout.deleteManualGlucose(at: date)
                .sink { completion in
                    switch completion {
                    case .finished:
                        debug(.nightscout, "Manual Glucose entry deleted")
                    case let .failure(error):
                        debug(.nightscout, error.localizedDescription)
                    }
                } receiveValue: {}
                .store(in: &self.lifetime)
        }
    }

    func uploadStatistics(dailystat: Statistics) {
        let stats = NightscoutStatistics(
            dailystats: dailystat, justVersion: nil
        )

        let nightscout = NightscoutAPI(url: IAPSconfig.statURL)

        processQueue.async {
            nightscout.uploadStats(stats)
                .sink { completion in
                    switch completion {
                    case .finished:
                        debug(.nightscout, "Statistics uploaded")
                        CoreDataStorage().saveStatUploadCount()
                        UserDefaults.standard.set(false, forKey: IAPSconfig.newVersion)
                        self.uploadProfileAndSettings(true)
                    case let .failure(error):
                        debug(.nightscout, "Statistics upload failed" + error.localizedDescription)
                    }
                } receiveValue: {}
                .store(in: &self.lifetime)
        }
    }

    func uploadVersion(json: BareMinimum) {
        let stats = NightscoutStatistics(
            dailystats: nil, justVersion: json
        )

        // The statistics server, as for uploadStatistics. The user's Nightscout plays no part: uploadStats
        // always posts to IAPSconfig.statURL, and requiring a Nightscout connection here meant a device
        // with Online Backup off and no Nightscout never sent this at all.
        let nightscout = NightscoutAPI(url: IAPSconfig.statURL)

        processQueue.async {
            nightscout.uploadStats(stats)
                .sink { completion in
                    switch completion {
                    case .finished:
                        debug(.nightscout, "Version uploaded")
                        CoreDataStorage().saveStatUploadCount()
                        UserDefaults.standard.set(false, forKey: IAPSconfig.newVersion)
                    case let .failure(error):
                        debug(.nightscout, "Version upload failed" + error.localizedDescription)
                    }
                } receiveValue: {}
                .store(in: &self.lifetime)
        }
    }

    func uploadPreferences(_ preferences: NightscoutPreferences) {
        let db = Database(token: preferences.enteredBy)
        processQueue.async {
            db.uploadPrefs(preferences)
                .sink { completion in
                    switch completion {
                    case .finished:
                        debug(.nightscout, "Preferences uploaded to database. Profile: \(preferences.profile ?? "")")
                        self.storage.save(preferences, as: OpenAPS.Nightscout.uploadedPreferences)
                        self.saveToCoreData(preferences.profile ?? "default")
                    case let .failure(error):
                        debug(.nightscout, "Preferences failed to upload to database " + error.localizedDescription)
                    }
                } receiveValue: {}
                .store(in: &self.lifetime)
        }
    }

    func uploadSettings(_ settings: NightscoutSettings) {
        let db = Database(token: settings.enteredBy)
        processQueue.async {
            db.uploadSettings(settings)
                .sink { completion in
                    switch completion {
                    case .finished:
                        debug(.nightscout, "Settings uploaded to database. Profile: \(settings.profile ?? "")")
                        self.storage.save(settings, as: OpenAPS.Nightscout.uploadedSettings)
                        self.saveToCoreData(settings.profile ?? "default")
                    case let .failure(error):
                        debug(.nightscout, error.localizedDescription)
                    }
                } receiveValue: {}
                .store(in: &self.lifetime)
        }
    }

    private func uploadPumpSettingsToDatabase(_ settings: PumpSettings, token: String, name: String?) {
        let concentration = CoreDataStorage().insulinConcentration().concentration
        let upload = DatabasePumpSettings(
            settings: settings,
            enteredBy: token,
            profile: name,
            insulinConcentration: concentration
        )
        processQueue.async {
            Database(token: token).uploadPumpSettings(upload)
                .sink { completion in
                    switch completion {
                    case .finished:
                        debug(.nightscout, "Pump settings uploaded to database. Profile: \(upload.profile ?? "")")
                        self.storage.save(settings, as: OpenAPS.Nightscout.uploadedPumpSettings)
                        self.saveToCoreData(name ?? "default")
                    case let .failure(error):
                        debug(.nightscout, "Pump settings failed to upload to database " + error.localizedDescription)
                    }
                } receiveValue: {}
                .store(in: &self.lifetime)
        }
    }

    private func uploadTempTargetsToDatabase(_ targets: [TempTarget], token: String, name: String?) {
        let upload = DatabaseTempTargets(tempTargets: targets, enteredBy: token, profile: name ?? "default")
        processQueue.async {
            Database(token: token).uploadTempTargets(upload)
                .sink { completion in
                    switch completion {
                    case .finished:
                        debug(.nightscout, "Temp targets uploaded to database. Profile: \(upload.profile ?? "")")
                        self.storage.save(targets, as: OpenAPS.Nightscout.uploadedTempTargetsDatabase)
                        self.saveToCoreData(name ?? "default")
                    case let .failure(error):
                        debug(.nightscout, "Temp targets failed to upload to database " + error.localizedDescription)
                    }
                } receiveValue: {}
                .store(in: &self.lifetime)
        }
    }

    private func uploadMealPresetsToDatabase(_ presets: MealDatabase, token: String) {
        processQueue.async {
            Database(token: token).uploadMealPresets(presets)
                .sink { completion in
                    switch completion {
                    case .finished:
                        debug(.nightscout, "Meal presets uploaded to database. Profile: \(presets.profile)")
                        self.storage.save(presets, as: OpenAPS.Nightscout.uploadedMealPresets)
                        self.saveToCoreData(presets.profile)
                    case let .failure(error):
                        debug(.nightscout, "Meal presets failed to upload to database " + error.localizedDescription)
                    }
                } receiveValue: {}
                .store(in: &self.lifetime)
        }
    }

    private func uploadOverridePresetsToDatabase(_ presets: OverrideDatabase, token: String) {
        processQueue.async {
            Database(token: token).uploaOverrridePresets(presets)
                .sink { completion in
                    switch completion {
                    case .finished:
                        debug(.nightscout, "Override presets uploaded to database. Profile: \(presets.profile)")
                        self.storage.save(presets, as: OpenAPS.Nightscout.uploadedOverridePresets)
                        self.saveToCoreData(presets.profile)
                    case let .failure(error):
                        debug(.nightscout, "Override presets failed to upload to database " + error.localizedDescription)
                    }
                } receiveValue: {}
                .store(in: &self.lifetime)
        }
    }

    private func uploadContactTrickToDatabase(_ contacts: [ContactTrickEntry], token: String, name: String?) {
        let upload = DatabaseContactTrick(contacts: contacts, enteredBy: token, profile: name ?? "default")
        processQueue.async {
            Database(token: token).uploadContactTrick(upload)
                .sink { completion in
                    switch completion {
                    case .finished:
                        debug(.nightscout, "Contact Trick uploaded to database.")
                        self.storage.save(upload, as: OpenAPS.Nightscout.uploadedContactTrick)
                    case let .failure(error):
                        debug(.nightscout, "Contact Trick failed to upload to database " + error.localizedDescription)
                    }
                } receiveValue: {}
                .store(in: &self.lifetime)
        }
    }

    private func uploadAISettingsToDatabase(_ upload: AISettingsDatabase, token: String) {
        processQueue.async {
            Database(token: token).uploadAISettings(upload)
                .sink { completion in
                    switch completion {
                    case .finished:
                        debug(.nightscout, "AI settings uploaded to database.")
                        self.storage.save(upload, as: OpenAPS.Nightscout.uploadedAISettings)
                    case let .failure(error):
                        debug(.nightscout, "AI settings failed to upload to database " + error.localizedDescription)
                    }
                } receiveValue: {}
                .store(in: &self.lifetime)
        }
    }

    func uploadStatus() {
        let iob = storage.retrieve(OpenAPS.Monitor.iob, as: [IOBEntry].self)
        var suggested = storage.retrieve(OpenAPS.Enact.suggested, as: Suggestion.self)
        var enacted = storage.retrieve(OpenAPS.Enact.enacted, as: Suggestion.self)

        if (suggested?.timestamp ?? .distantPast) > (enacted?.timestamp ?? .distantPast) {
            enacted?.predictions = nil
        } else {
            suggested?.predictions = nil
        }

        let loopIsClosed = settingsManager.settings.closedLoop

        var openapsStatus: OpenAPSStatus

        // Nightscout requires both enacted and suggested fields to show popup on graph
        // When we have enacted, also send suggested with same content
        if loopIsClosed {
            openapsStatus = OpenAPSStatus(
                iob: iob?.first,
                suggested: enacted,
                enacted: enacted,
                version: "0.7.1"
            )
        } else {
            openapsStatus = OpenAPSStatus(
                iob: iob?.first,
                suggested: suggested,
                enacted: nil,
                version: "0.7.1"
            )
        }

        let battery = storage.retrieve(OpenAPS.Monitor.battery, as: Battery.self)

        var reservoir = Decimal(from: storage.retrieveRaw(OpenAPS.Monitor.reservoir) ?? "0")
        if reservoir == 0xDEAD_BEEF {
            reservoir = nil
        }
        let pumpStatus = storage.retrieve(OpenAPS.Monitor.status, as: PumpStatus.self)

        let pump = NSPumpStatus(clock: Date(), battery: battery, reservoir: reservoir, status: pumpStatus)

        let device = UIDevice.current

        let uploader = Uploader(batteryVoltage: nil, battery: Int(device.batteryLevel * 100))

        // Use latest SGV timestamp to match devicestatus with SGV entries
        let latestGlucoseDate = glucoseStorage.latestDate() ?? Date()

        var status: NightscoutStatus

        status = NightscoutStatus(
            device: NigtscoutTreatment.local,
            openaps: openapsStatus,
            pump: pump,
            uploader: uploader,
            createdAt: latestGlucoseDate
        )

        storage.save(status, as: OpenAPS.Upload.nsStatus)

        guard let nightscout = nightscoutAPI, isUploadEnabled else {
            return
        }

        processQueue.async {
            nightscout.uploadStatus(status)
                .sink { completion in
                    switch completion {
                    case .finished:
                        debug(.nightscout, "Status uploaded")
                    case let .failure(error):
                        debug(.nightscout, error.localizedDescription)
                    }
                } receiveValue: {}
                .store(in: &self.lifetime)
        }

        uploadPodAge()
    }

    func uploadPodAge() {
        let uploadedPodAge = storage.retrieve(OpenAPS.Nightscout.uploadedPodAge, as: [NigtscoutTreatment].self) ?? []
        if let podAge = storage.retrieve(OpenAPS.Monitor.podAge, as: Date.self),
           uploadedPodAge.last?.createdAt == nil || podAge != uploadedPodAge.last!.createdAt!
        {
            let siteTreatment = NigtscoutTreatment(
                duration: nil,
                rawDuration: nil,
                rawRate: nil,
                absolute: nil,
                rate: nil,
                eventType: .nsSiteChange,
                createdAt: podAge,
                enteredBy: NigtscoutTreatment.local,
                bolus: nil,
                insulin: nil,
                notes: nil,
                carbs: nil,
                fat: nil,
                protein: nil,
                targetTop: nil,
                targetBottom: nil
            )
            uploadTreatments([siteTreatment], fileToSave: OpenAPS.Nightscout.uploadedPodAge)
        }
    }

    func uploadProfileAndSettings(_ force: Bool) {
        var loaded = Loaded()

        // Start trying retrieving files
        let sensitivities = storage.retrieveFile(OpenAPS.Settings.insulinSensitivities, as: InsulinSensitivities.self)
        if sensitivities != nil {
            loaded.sens = true
            debug(.nightscout, "NightscoutManager uploadProfile: file insulinSensitivities loaded")
        } else {
            debug(.nightscout, "NightscoutManager uploadProfile: error loading insulinSensitivities")
        }

        let settings = storage.retrieveFile(OpenAPS.FreeAPS.settings, as: FreeAPSSettings.self)
        if settings != nil {
            loaded.settings = true
        } else {
            debug(.nightscout, "NightscoutManager uploadProfile: error loading settings")
        }

        let preferences = storage.retrieveFile(OpenAPS.Settings.preferences, as: Preferences.self)
        if preferences != nil {
            loaded.preferences = true
        } else {
            debug(.nightscout, "NightscoutManager uploadProfile: error loading preferences")
        }

        let targets = storage.retrieveFile(OpenAPS.Settings.bgTargets, as: BGTargets.self)
        if targets != nil {
            loaded.targets = true
        } else {
            debug(.nightscout, "NightscoutManager uploadProfile: error loading bgTargets")
        }

        let carbRatios = storage.retrieveFile(OpenAPS.Settings.carbRatios, as: CarbRatios.self)
        if carbRatios != nil {
            loaded.carbratios = true
        } else {
            debug(.nightscout, "NightscoutManager uploadProfile: error loading carbRatios")
        }

        let basalProfile = storage.retrieveFile(OpenAPS.Settings.basalProfile, as: [BasalProfileEntry].self)
        if basalProfile != nil {
            loaded.basalProfiles = true
        } else {
            debug(.nightscout, "NightscoutManager uploadProfile: error loading basalProfile")
        }

        let token = getIdentifier()

        let sens = sensitivities?.sensitivities.map { item -> NightscoutTimevalue in
            NightscoutTimevalue(
                time: String(item.start.prefix(5)),
                value: item.sensitivity,
                timeAsSeconds: item.offset * 60
            )
        }

        let target_low = targets?.targets.map { item -> NightscoutTimevalue in
            NightscoutTimevalue(
                time: String(item.start.prefix(5)),
                value: item.low,
                timeAsSeconds: item.offset * 60
            )
        }
        let target_high = targets?.targets.map { item -> NightscoutTimevalue in
            NightscoutTimevalue(
                time: String(item.start.prefix(5)),
                value: item.high,
                timeAsSeconds: item.offset * 60
            )
        }
        let cr = carbRatios?.schedule.map { item -> NightscoutTimevalue in
            NightscoutTimevalue(
                time: String(item.start.prefix(5)),
                value: item.ratio,
                timeAsSeconds: item.offset * 60
            )
        }
        let basal = basalProfile?.map { item -> NightscoutTimevalue in
            NightscoutTimevalue(
                time: String(item.start.prefix(5)),
                value: item.rate,
                timeAsSeconds: item.minutes * 60
            )
        }

        var nsUnits = ""
        switch settingsManager.settings.units {
        case .mgdL:
            nsUnits = "mg/dl"
        case .mmolL:
            nsUnits = "mmol"
        }

        var carbs_hr: Decimal = 0
        if let isf = sensitivities?.sensitivities.map(\.sensitivity).first,
           let cr = carbRatios?.schedule.map(\.ratio).first,
           isf > 0, cr > 0
        {
            // CarbImpact -> Carbs/hr = CI [mg/dl/5min] * 12 / ISF [mg/dl/U] * CR [g/U]
            carbs_hr = settingsManager.preferences.min5mCarbimpact * 12 / isf * cr
            if settingsManager.settings.units == .mmolL {
                carbs_hr = carbs_hr * GlucoseUnits.exchangeRate
            }
            // No, Decimal has no rounding function.
            carbs_hr = Decimal(round(Double(carbs_hr) * 10.0)) / 10
        }

        if loaded.basalProfiles, loaded.carbratios, loaded.carbratios, loaded.sens, loaded.targets {
            // Unknown errors, as it shouldn't happen here
            guard let glucosetarget_low = target_low else { return }
            guard let glucosetarget_high = target_high else { return }
            guard let unwrappedSens = sens else { return }
            guard let unwrappedBasal = basal else { return }
            guard let unwrappedCR = cr else { return }

            let ps = ScheduledNightscoutProfile(
                dia: settingsManager.pumpSettings.insulinActionCurve,
                carbs_hr: Int(carbs_hr),
                delay: 0,
                timezone: TimeZone.current.identifier,
                target_low: glucosetarget_low,
                target_high: glucosetarget_high,
                sens: unwrappedSens,
                basal: unwrappedBasal,
                carbratio: unwrappedCR,
                units: nsUnits
            )
            let defaultProfile = "default"

            let now = Date()
            var p = NightscoutProfileStore(
                defaultProfile: "default",
                startDate: now,
                mills: Int(now.timeIntervalSince1970) * 1000,
                units: nsUnits,
                enteredBy: NigtscoutTreatment.local,
                store: [defaultProfile: ps],
                profile: name
            )

            let q = NightscoutProfileStore(
                defaultProfile: "default",
                startDate: now,
                mills: Int(now.timeIntervalSince1970) * 1000,
                units: nsUnits,
                enteredBy: NigtscoutTreatment.local,
                store: [defaultProfile: ps],
                profile: name
            )

            // UPLOAD Profiles WHEN CHANGED
            if let uploadedProfile = storage.retrieveFile(OpenAPS.Nightscout.uploadedProfile, as: NightscoutProfileStore.self),
               (uploadedProfile.store["default"]?.rawJSON ?? "").sorted() == ps.rawJSON.sorted(), !force
            {
                NSLog("NightscoutManager uploadProfile, no profile change")
            } else {
                if let ns = nightscoutAPI, isUploadEnabled {
                    processQueue.async {
                        ns.uploadProfile(q)
                            .sink { completion in
                                switch completion {
                                case .finished:
                                    self.storage.save(p, as: OpenAPS.Nightscout.uploadedProfile)
                                    debug(.nightscout, "Profile uploaded")
                                case let .failure(error):
                                    debug(.nightscout, error.localizedDescription)
                                }
                            } receiveValue: {}
                            .store(in: &self.lifetime)
                    }
                }
            }

            // UPLOAD Profiles to database WHEN CHANGED
            if let uploadedProfile = storage.retrieveFile(
                OpenAPS.Nightscout.uploadedProfileToDatabase,
                as: DatabaseProfileStore.self
            ),
                (uploadedProfile.store["default"]?.rawJSON ?? "").sorted() == ps.rawJSON.sorted(), !force
            {
                NSLog("NightscoutManager uploadProfile to database, no profile change")
            } else {
                if isStatsUploadEnabled {
                    p.enteredBy = getIdentifier()
                    processQueue.async {
                        Database(token: token).uploadSettingsToDatabase(p)
                            .sink { completion in
                                switch completion {
                                case .finished:
                                    debug(.nightscout, "Profiles uploaded to database. Profile: \(p.profile ?? "")")
                                    self.storage.save(p, as: OpenAPS.Nightscout.uploadedProfileToDatabase)
                                case let .failure(error):
                                    debug(.nightscout, error.localizedDescription)
                                }
                            } receiveValue: {}
                            .store(in: &self.lifetime)
                    }
                }
            }
        }

        // UPLOAD PREFERNCES WHEN CHANGED
        if isStatsUploadEnabled || force {
            if let uploadedPreferences = storage.retrieveFile(OpenAPS.Nightscout.uploadedPreferences, as: Preferences.self),
               let unWrappedPreferences = preferences
            {
                if uploadedPreferences.rawJSON.sorted() != unWrappedPreferences.rawJSON.sorted() ||
                    force
                {
                    let prefs = NightscoutPreferences(preferences: unWrappedPreferences, enteredBy: token, profile: name)
                    uploadPreferences(prefs)
                } else {
                    NSLog("NightscoutManager Preferences, preferences unchanged")
                }
            } else if loaded.preferences {
                let prefs = NightscoutPreferences(preferences: preferences, enteredBy: token, profile: name)
                uploadPreferences(prefs)
            }
        }

        // UPLOAD FreeAPS Settings WHEN CHANGED
        if isStatsUploadEnabled || force {
            if let uploadedSettings = storage.retrieve(OpenAPS.Nightscout.uploadedSettings, as: FreeAPSSettings.self),
               let unwrappedSettings = settings, uploadedSettings.rawJSON.sorted() == unwrappedSettings.rawJSON.sorted(), !force
            {
                NSLog("NightscoutManager Settings, settings unchanged")
            } else {
                let sets = NightscoutSettings(
                    settings: settingsManager.settings, enteredBy: getIdentifier(), profile: name
                )
                uploadSettings(sets)
            }
        }

        // UPLOAD PumpSettings WHEN CHANGED
        if isStatsUploadEnabled || force {
            if let pumpSettings = storage.retrieveFile(OpenAPS.Settings.settings, as: PumpSettings.self) {
                if let uploadedSettings = storage.retrieve(OpenAPS.Nightscout.uploadedPumpSettings, as: PumpSettings.self),
                   uploadedSettings.rawJSON.sorted() == pumpSettings.rawJSON.sorted(), !force
                {
                    NSLog("PumpSettings unchanged")
                } else { uploadPumpSettingsToDatabase(pumpSettings, token: token, name: name) }

            } else {
                debug(.nightscout, "UploadPumpSettings: error opening pump settings")
            }
        }

        // UPLOAD Temp Targets WHEN CHANGED
        if isStatsUploadEnabled || force {
            if let tempTargets = storage.retrieveFile(OpenAPS.FreeAPS.tempTargetsPresets, as: [TempTarget].self) {
                if let uploadedTempTargets = storage.retrieve(
                    OpenAPS.Nightscout.uploadedTempTargetsDatabase,
                    as: [TempTarget].self
                ),
                    uploadedTempTargets.rawJSON.sorted() == tempTargets.rawJSON.sorted(), !force
                {
                    NSLog("Temp targets unchanged")
                } else { uploadTempTargetsToDatabase(tempTargets, token: token, name: name) }

            } else {
                debug(.nightscout, "UploadPumpSettings: error opening pump settings")
            }
        }

        // Upload Meal Presets when needed
        if isStatsUploadEnabled || force {
            let mealPresets = Database(token: token).mealPresetDatabaseUpload(profile: name, token: token)
            if !mealPresets.presets.isEmpty {
                if let uploadedMealPresets = storage.retrieveFile(OpenAPS.Nightscout.uploadedMealPresets, as: MealDatabase.self),
                   mealPresets.rawJSON.sorted() == uploadedMealPresets.rawJSON.sorted(), !force
                {
                    NSLog("Meal Presets unchanged")
                } else {
                    uploadMealPresetsToDatabase(mealPresets, token: token)
                }
            }
        }

        // Upload Override Presets when needed
        if isStatsUploadEnabled || force {
            let overridePresets = Database(token: token).overridePresetDatabaseUpload(profile: name, token: token)
            if !overridePresets.presets.isEmpty {
                if let uploadedOverridePresets = storage.retrieveFile(
                    OpenAPS.Nightscout.uploadedOverridePresets,
                    as: OverrideDatabase.self
                ),
                    overridePresets.rawJSON.sorted() == uploadedOverridePresets.rawJSON.sorted(), !force
                {
                    NSLog("Override Presets unchanged")
                } else {
                    uploadOverridePresetsToDatabase(overridePresets, token: token)
                }
            }
        }

        // Upload Contact Trick (display config) when needed
        if isStatsUploadEnabled || force {
            if let contacts = storage.retrieveFile(OpenAPS.Settings.contactTrick, as: [ContactTrickEntry].self),
               !contacts.isEmpty
            {
                let payload = DatabaseContactTrick(contacts: contacts, enteredBy: token, profile: name)
                if let uploaded = storage.retrieveFile(
                    OpenAPS.Nightscout.uploadedContactTrick,
                    as: DatabaseContactTrick.self
                ),
                    payload.rawJSON.sorted() == uploaded.rawJSON.sorted(), !force
                {
                    NSLog("Contact Trick unchanged")
                } else {
                    uploadContactTrickToDatabase(contacts, token: token, name: name)
                }
            }
        }

        // Upload AI settings when needed. Unlike the sections above there's no "is it empty"
        // guard: these are plain UserDefaults values that always read back as something (a
        // provider choice, a toggle), so the unchanged-check is the only thing that needs to
        // suppress a repeat upload.
        if isStatsUploadEnabled || force {
            let aiSettings = Database(token: token).aiSettingsDatabaseUpload(profile: name, token: token)
            if let uploaded = storage.retrieveFile(
                OpenAPS.Nightscout.uploadedAISettings,
                as: AISettingsDatabase.self
            ),
                aiSettings.rawJSON.sorted() == uploaded.rawJSON.sorted(), !force
            {
                NSLog("AI settings unchanged")
            } else {
                uploadAISettingsToDatabase(aiSettings, token: token)
            }
        }
    }

    private func getIdentifier() -> String {
        keychain.getIdentifier()
    }

    private var glucoseFormatter: NumberFormatter {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 0
        if settingsManager.settings.units == .mmolL {
            formatter.maximumFractionDigits = 1
        }
        formatter.decimalSeparator = "."
        return formatter
    }

    private func nightscoutGlucoseNotUploaded(bloodGlucose: [BloodGlucose]) -> [BloodGlucose] {
        let uploaded = storage.retrieve(OpenAPS.Nightscout.uploadedGlucose, as: [BloodGlucose].self) ?? []
        let recentGlucose = bloodGlucose.filter({ $0.type != GlucoseType.manual.rawValue })

        let glucoseToUpload = Array(Set(recentGlucose).subtracting(Set(uploaded)))

        return glucoseToUpload
    }

    private func nightscoutCGMStateNotUploaded() -> [NigtscoutTreatment] {
        let uploaded = storage.retrieve(OpenAPS.Nightscout.uploadedCGMState, as: [NigtscoutTreatment].self) ?? []
        let recent = storage.retrieve(OpenAPS.Monitor.cgmState, as: [NigtscoutTreatment].self) ?? []
        return Array(Set(recent).subtracting(Set(uploaded)))
    }

    private func nightscoutManualGlucoseNotUploaded(bloodGlucose: [BloodGlucose]) -> [NigtscoutTreatment] {
        let uploaded = (storage.retrieve(OpenAPS.Nightscout.uploadedGlucose, as: [BloodGlucose].self) ?? [])
            .filter({ $0.type == GlucoseType.manual.rawValue })
        let recent = bloodGlucose.filter({ $0.type == GlucoseType.manual.rawValue })
        let filtered = Array(Set(recent).subtracting(Set(uploaded)))
        let manualReadings = filtered.map { item -> NigtscoutTreatment in
            NigtscoutTreatment(
                duration: nil, rawDuration: nil, rawRate: nil, absolute: nil, rate: nil, eventType: .capillaryGlucose,
                createdAt: item.dateString, enteredBy: "iAPS", bolus: nil, insulin: nil, notes: "iAPS User", carbs: nil,
                fat: nil,
                protein: nil, foodType: nil, targetTop: nil, targetBottom: nil, glucoseType: "Manual",
                glucose: settingsManager.settings
                    .units == .mgdL ? (glucoseFormatter.string(from: Int(item.glucose ?? 100) as NSNumber) ?? "")
                    : (glucoseFormatter.string(from: Decimal(item.glucose ?? 100).asMmolL as NSNumber) ?? ""),
                units: settingsManager.settings.units == .mmolL ? "mmol" : "mg/dl"
            )
        }
        return manualReadings
    }

    func uploadOldGlucose(bloodGlucose: [BloodGlucose], completion: @escaping () -> Void, progress: @escaping (Double) -> Void) {
        guard !bloodGlucose.isEmpty, nightscoutAPI != nil, isUploadEnabled else {
            completion()
            return
        }
        processQueue.async {
            self.uploadGlucose(
                upload: bloodGlucose,
                allGlucose: nil, // do not update the "already uploaded glucose" file
                fileToSave: OpenAPS.Nightscout.uploadedGlucose,
                completionCB: completion,
                progress: progress
            )
        }
    }

    private func uploadGlucose(bloodGlucose: [BloodGlucose]) {
        guard !bloodGlucose.isEmpty, nightscoutAPI != nil, isUploadEnabled else {
            return
        }

        processQueue.async {
            let glucoseNotYetUploaded = self.nightscoutGlucoseNotUploaded(bloodGlucose: bloodGlucose)
            self.uploadGlucose(
                upload: glucoseNotYetUploaded,
                allGlucose: bloodGlucose,
                fileToSave: OpenAPS.Nightscout.uploadedGlucose
            )

            let cgmStateNotUploaded = self.nightscoutCGMStateNotUploaded()
            self.uploadTreatments(cgmStateNotUploaded, fileToSave: OpenAPS.Nightscout.uploadedCGMState)

            let manualGlucoseNotYetUploaded = self.nightscoutManualGlucoseNotUploaded(bloodGlucose: bloodGlucose)
            self.uploadTreatments(manualGlucoseNotYetUploaded, fileToSave: OpenAPS.Nightscout.uploadedManualGlucose)
        }
    }

    func editOverride(_ profile: String, _ duration_: Double, _ date: Date) {
        let duration = editedOverrideDuration(duration_)
        let consecutiveDate = consecutiveOverrideDate(for: date)
        let deleteTolerance: TimeInterval = 5 * 60
        let exercise =
            [NigtscoutExercise(
                duration: duration,
                eventType: EventType.nsExercise,
                createdAt: date,
                enteredBy: NigtscoutTreatment.local,
                notes: profile
            )]

        guard let nightscout = nightscoutAPI, isUploadEnabled else {
            return
        }

        processQueue.async {
            nightscout.deleteOverride(around: date, tolerance: deleteTolerance)
                .flatMap { _ -> AnyPublisher<Void, Swift.Error> in
                    guard let consecutiveDate else {
                        return Just(())
                            .setFailureType(to: Swift.Error.self)
                            .eraseToAnyPublisher()
                    }

                    return nightscout.deleteOverride(around: consecutiveDate, tolerance: deleteTolerance)
                }
                .sink { completion in
                    switch completion {
                    case .finished:
                        if let consecutiveDate {
                            debug(
                                .nightscout,
                                "Old Override and consecutive Override deleted in NS, dates: \(date), \(consecutiveDate)"
                            )
                        } else {
                            debug(.nightscout, "Old Override deleted in NS, date: \(date)")
                        }
                        self.processQueue.async {
                            nightscout.uploadEcercises(exercise)
                                .sink { completion in
                                    switch completion {
                                    case .finished:
                                        debug(.nightscout, "Override Uploaded to NS, date: \(date)")
                                    case let .failure(error):
                                        self.overrideStorage.addToNotUploaded(1)
                                        self.notUploaded(overrides: exercise)
                                        debug(.nightscout, "Upload of Override failed: " + error.localizedDescription)
                                    }
                                } receiveValue: {}
                                .store(in: &self.lifetime)
                        }
                    case let .failure(error):
                        debug(.nightscout, "Deletion of Old Override failed: " + error.localizedDescription)
                        self.overrideStorage.addToNotUploaded(1)
                        self.notUploaded(overrides: exercise)
                    }
                } receiveValue: {}
                .store(in: &self.lifetime)
        }
    }

    private func consecutiveOverrideDate(for date: Date) -> Date? {
        // Override objects belong to the view context; editOverride is also called off the main thread.
        CoreDataStack.shared.onViewContext { () -> Date? in
            guard let override = overrideStorage.fetchNumberOfOverrides(numbers: 10)
                .first(where: { override in
                    guard let overrideDate = override.date else { return false }
                    return override.succeeding != nil && abs(overrideDate.timeIntervalSince(date)) < 1
                }),
                override.succeeding != nil
            else {
                return nil
            }

            let duration = Int(truncating: override.duration ?? 0)
            let normalizedDuration = (duration == 0 || override.indefinite) ? 2880 : duration
            return date.addingTimeInterval(TimeInterval(normalizedDuration * 60))
        }
    }

    func uploadOverride(_ profile: String, _ duration_: Double, _ date: Date, consecutive: OverridePresets?) {
        guard let nightscout = nightscoutAPI, isUploadEnabled else {
            return
        }
        let duration = Int(duration_ == 0 ? 2880 : duration_)

        var exercise = [
            overrideExercise(profile: profile, duration: duration, createdAt: date)
        ]

        if let consecutivePreset = consecutive {
            let consecutiveDuration = overrideDuration(consecutivePreset.duration)
            exercise.append(
                overrideExercise(
                    profile: consecutivePreset.name,
                    duration: consecutiveDuration,
                    createdAt: date.addingTimeInterval(TimeInterval(duration * 60))
                )
            )
        }

        processQueue.async {
            nightscout.uploadEcercises(exercise)
                // nightscout.uploadTreatments(override)
                .sink { completion in
                    switch completion {
                    case .finished:
                        debug(.nightscout, "Override Uploaded to NS, date: \(date), override: \(exercise)")
                    case let .failure(error):
                        debug(.nightscout, "Upload of Override failed: " + error.localizedDescription)
                    }
                } receiveValue: {}
                .store(in: &self.lifetime)
        }
    }

    private func overrideDuration(_ duration: NSDecimalNumber?) -> Int {
        Int(truncating: duration ?? 0) == 0 ? 2880 : Int(truncating: duration ?? 0)
    }

    private func editedOverrideDuration(_ duration: Double) -> Int {
        max(1, Int(duration.rounded(.up)))
    }

    private func overrideExercise(profile: String?, duration: Int, createdAt: Date) -> NigtscoutExercise {
        NigtscoutExercise(
            duration: duration,
            eventType: EventType.nsExercise,
            createdAt: createdAt,
            enteredBy: NigtscoutTreatment.local,
            notes: profile
        )
    }

    func deleteOverride() {
        guard let nightscout = nightscoutAPI, isUploadEnabled else {
            return
        }
        processQueue.async {
            nightscout.deleteNSoverride()
                .sink { completion in
                    switch completion {
                    case .finished:
                        debug(.nightscout, "Override deleted in NS")
                    case let .failure(error):
                        debug(.nightscout, "Override deletion in NS failed: " + error.localizedDescription)
                    }
                } receiveValue: {}
                .store(in: &self.lifetime)
        }
    }

    func deleteAllNSoverrrides() {
        guard let nightscout = nightscoutAPI, isUploadEnabled else {
            return
        }
        processQueue.async {
            nightscout.deleteAllNSoverrrides()
                .sink { completion in
                    switch completion {
                    case .finished:
                        debug(.nightscout, "All Overrides deleted in NS")
                    case let .failure(error):
                        debug(.nightscout, "Deletion of all overrides in NS failed: " + error.localizedDescription)
                    }
                } receiveValue: {}
                .store(in: &self.lifetime)
        }
    }

    private func notUploaded(overrides: [NigtscoutExercise]) {
        let file = OpenAPS.Nightscout.notUploadedOverrides
        var uniqEvents: [NigtscoutExercise] = []

        storage.transaction { storage in
            storage.append(overrides, to: file, uniqBy: \.createdAt)
            uniqEvents = storage.retrieve(file, as: [NigtscoutExercise].self)?
                .filter { $0.createdAt.addingTimeInterval(2.days.timeInterval) > Date() }
                .sorted { $0.createdAt > $1.createdAt } ?? []
            storage.save(Array(uniqEvents), as: file)
            debug(.nightscout, "\(uniqEvents.count) Overide added to list ot not uploaded Overrides.")
        }
    }

    private func removeFromNotUploaded() {
        let file = OpenAPS.Nightscout.notUploadedOverrides
        storage.transaction { storage in
            let newFile: [NigtscoutExercise] = []
            storage.save(newFile, as: file)
            debug(.nightscout, "Override(s) deleted from list of not uploaded Overrides.")
        }
    }

    private func uploadPumpHistory() {
        uploadTreatments(pumpHistoryStorage.nightscoutTretmentsNotUploaded(), fileToSave: OpenAPS.Nightscout.uploadedPumphistory)
    }

    private func uploadCarbs() {
        uploadTreatments(carbsStorage.nightscoutTretmentsNotUploaded(), fileToSave: OpenAPS.Nightscout.uploadedCarbs)
    }

    private func loadFileFromStorage(name: String) -> RawJSON {
        storage.retrieveRaw(name) ?? OpenAPS.defaults(for: name)
    }

    private func uploadTempTargets() {
        uploadTreatments(tempTargetsStorage.nightscoutTretmentsNotUploaded(), fileToSave: OpenAPS.Nightscout.uploadedTempTargets)
    }

    /// upload `glucose` to nightscout, upon success - if provided, save `allGlucose` to storage so we don't upload any of it next time
    private func uploadGlucose(
        upload glucose: [BloodGlucose],
        allGlucose: [BloodGlucose]?,
        fileToSave: String,
        completionCB: (() -> Void)? = nil,
        progress: ((Double) -> Void)? = nil
    ) {
        guard !glucose.isEmpty, let nightscout = nightscoutAPI, isUploadEnabled, isUploadGlucoseEnabled else {
            completionCB?()
            return
        }
        // check if unique code
        // var uuid = UUID(uuidString: yourString) This will return nil if yourString is not a valid UUID
        let glucoseWithoutCorrectID = glucose.filter { UUID(uuidString: $0._id) != nil }

        processQueue.async {
            let total = glucose.count
            var uploaded = 0
            progress?(0.0)

            let chunks = glucoseWithoutCorrectID.chunks(ofCount: 100)

            chunks.publisher
                .flatMap(maxPublishers: .max(1)) { chunk -> AnyPublisher<Void, Error> in
                    Deferred {
                        nightscout.uploadGlucose(Array(chunk))
                    }
                    .handleEvents(receiveCompletion: { completion in
                        if case .finished = completion {
                            uploaded += chunk.count
                            if total != 0 {
                                progress?(Double(uploaded) / Double(total))
                            } else {
                                progress?(1.0)
                            }
                        }
                    })
                    .eraseToAnyPublisher()
                }
                .collect()
                .sink { completion in
                    switch completion {
                    case .finished:
                        if let allGlucose {
                            self.storage.save(allGlucose, as: fileToSave)
                        }
                        debug(.nightscout, "Glucose uploaded")
                    case let .failure(error):
                        debug(.nightscout, "Upload of glucose failed: " + error.localizedDescription)
                    }
                    completionCB?()
                } receiveValue: { _ in }
                .store(in: &self.lifetime)
        }
    }

    private func checkForNoneUploadedOverides() {
        guard let nightscout = nightscoutAPI, isUploadEnabled else { return }
        guard let count = overrideStorage.countNotUploaded() else { return }

        let file = storage.retrieve(OpenAPS.Nightscout.notUploadedOverrides, as: [NigtscoutExercise].self) ?? []
        guard file.isNotEmpty else { return }

        let deleteLast = file[0] // To do: Not always needed, but try everytime for now...
        processQueue.async {
            nightscout.deleteOverride(at: deleteLast.createdAt)
                .sink { completion in
                    switch completion {
                    case .finished:
                        self.removeFromNotUploaded()
                        self.overrideStorage.addToNotUploaded(0)
                        debug(.nightscout, "Last Override deleted from NS")
                    case let .failure(error):
                        debug(.nightscout, "Last Override deleteion from NS failed! " + error.localizedDescription)
                    }
                } receiveValue: {}
                .store(in: &self.lifetime)
        }

        processQueue.async {
            nightscout.uploadEcercises(file)
                .sink { completion in
                    switch completion {
                    case .finished:
                        self.removeFromNotUploaded()
                        self.overrideStorage.addToNotUploaded(0)
                        debug(.nightscout, "\(count) Override(s) from list of not uploaded now uploaded!")
                    case let .failure(error):
                        debug(.nightscout, "Upload of Override from list of not uploaded failed: " + error.localizedDescription)
                    }
                } receiveValue: {}
                .store(in: &self.lifetime)
        }
    }

    private func uploadTreatments(_ treatments: [NigtscoutTreatment], fileToSave: String) {
        guard let nightscout = nightscoutAPI, isUploadEnabled else { return }

        checkForNoneUploadedOverides()

        guard !treatments.isEmpty else { return }

        processQueue.async {
            treatments.chunks(ofCount: 100)
                .map { chunk -> AnyPublisher<Void, Error> in
                    nightscout.uploadTreatments(Array(chunk))
                }
                .reduce(
                    Just(()).setFailureType(to: Error.self)
                        .eraseToAnyPublisher()
                ) { (result, next) -> AnyPublisher<Void, Error> in
                    Publishers.Concatenate(prefix: result, suffix: next).eraseToAnyPublisher()
                }
                .dropFirst()
                .sink { completion in
                    switch completion {
                    case .finished:
                        let oldUploaded = self.storage.retrieve(fileToSave, as: [NigtscoutTreatment].self) ?? []
                        let cutoff = Date().addingTimeInterval(-TimeInterval(hours: 30))
                        let oldAndNewUploaded = (oldUploaded + treatments).filter { treatment in
                            guard let createdAt = treatment.createdAt else { return false }
                            return createdAt >= cutoff
                        }
                        self.storage.save(oldAndNewUploaded, as: fileToSave)
                        debug(.nightscout, "Treatments uploaded")
                    case let .failure(error):
                        debug(.nightscout, error.localizedDescription)
                    }
                } receiveValue: {}
                .store(in: &self.lifetime)
        }
    }
}

extension BaseNightscoutManager: PumpHistoryObserver {
    func pumpHistoryDidUpdate(_: [PumpHistoryEvent]) {
        uploadPumpHistory()
    }
}

extension BaseNightscoutManager: CarbsObserver {
    func carbsDidUpdate(_: [CarbsEntry]) {
        uploadCarbs()
    }
}

extension BaseNightscoutManager: TempTargetsObserver {
    func tempTargetsDidUpdate(_: [TempTarget]) {
        uploadTempTargets()
    }
}

extension BaseNightscoutManager: GlucoseObserver {
    func glucoseDidUpdate(_ bloodGlucose: [BloodGlucose]) {
        uploadGlucose(bloodGlucose: bloodGlucose)
    }
}
