import Foundation
import LoopKit
import Swinject

protocol BasalProfileStorage: AnyObject, Sendable {
    var basalProfile: [BasalProfileEntry] { get async }
    /// What the user saved; nil when nothing was (then `basalProfile` is a placeholder, not theirs)
    var savedBasalProfile: [BasalProfileEntry]? { get async }
    func updateBasalProfile(_ profile: [BasalProfileEntry]) async

    func saveRawJSON(_ raw: RawJSON) async throws
}

actor BaseBasalProfileStorage: BasalProfileStorage, AppService {
    private let storage: FileStorage
    private let appCoordinator: AppCoordinator

    init(
        storage: FileStorage,
        appCoordinator: AppCoordinator
    ) {
        self.storage = storage
        self.appCoordinator = appCoordinator
    }

    // this is called on app start, before anything is rendered
    func start() async {
        await resetCache()
    }

    private func resetCache() async {
        appCoordinator.setBasalProfile(await self.basalProfile)
    }

    var basalProfile: [BasalProfileEntry] {
        get async {
            await savedBasalProfile ?? [BasalProfileEntry].initial
        }
    }

    var savedBasalProfile: [BasalProfileEntry]? {
        get async {
            await storage.retrieve(OpenAPS.Settings.basalProfile, as: [BasalProfileEntry].self)
        }
    }

    func updateBasalProfile(_ schedule: [BasalProfileEntry]) async {
        await self.storage.save(schedule, as: OpenAPS.Settings.basalProfile)
        appCoordinator.setBasalProfile(schedule)
    }

    func saveRawJSON(_ raw: RawJSON) async throws {
        // the same rules as every other way to save it (when it doesn't decode, the save below says so)
        if let profile = try? JSONCoding.decoder.decode([BasalProfileEntry].self, from: Data(raw.utf8)) {
            try profile.checkSchedule()
        }
        try await storage.save(raw: raw, as: OpenAPS.Settings.basalProfile, decodingInto: [BasalProfileEntry].self)
        await resetCache()
    }
}
