import Combine
import CoreData
import Foundation
import SwiftDate

final class OverrideStorage {
    enum OverrideCancellationName {
        case percentage
        case custom
    }

    let coredataContext = CoreDataStack.shared.persistentContainer.viewContext

    func fetchOverrides(interval: NSDate) -> [Override] {
        var overrideArray = [Override]()
        coredataContext.performAndWait {
            let requestOverrides = Override.eventFetchRequest()
            let sortOverride = NSSortDescriptor(key: "date", ascending: false)
            requestOverrides.sortDescriptors = [sortOverride]
            requestOverrides.predicate = NSPredicate(
                format: "isTemplate == NO AND date > %@", interval
            )
            try? overrideArray = self.coredataContext.fetch(requestOverrides)
        }
        return overrideArray
    }

    func fetchLatestOverride() -> [Override] {
        var overrideArray = [Override]()
        coredataContext.performAndWait {
            let requestOverrides = Override.eventFetchRequest()
            let sortOverride = NSSortDescriptor(key: "date", ascending: false)
            requestOverrides.sortDescriptors = [sortOverride]
            requestOverrides.fetchLimit = 1
            try? overrideArray = self.coredataContext.fetch(requestOverrides)
        }
        return overrideArray
    }

    func fetchPreset(id: String) -> OverridePresets? {
        var overrideArray = [OverridePresets]()
        coredataContext.performAndWait {
            let requestOverrides = OverridePresets.fetchRequest() as NSFetchRequest<OverridePresets>
            let sortOverride = NSSortDescriptor(key: "date", ascending: false)
            requestOverrides.sortDescriptors = [sortOverride]
            requestOverrides.predicate = NSPredicate(
                format: "id == %@", id as String
            )
            try? overrideArray = self.coredataContext.fetch(requestOverrides)
        }
        return overrideArray.first
    }

    func fetchLatestAutoISFsettings() -> [Auto_ISF] {
        var array = [Auto_ISF]()
        coredataContext.performAndWait {
            let request = Auto_ISF.fetchRequest() as NSFetchRequest<Auto_ISF>
            let sort = NSSortDescriptor(key: "date", ascending: false)
            request.sortDescriptors = [sort]
            request.fetchLimit = 1
            try? array = self.coredataContext.fetch(request)
        }
        return array
    }

    func fetchAutoISFsetting(id: String) -> Auto_ISF? {
        var array = [Auto_ISF]()
        coredataContext.performAndWait {
            let request = Auto_ISF.fetchRequest() as NSFetchRequest<Auto_ISF>
            request.predicate = NSPredicate(
                format: "id == %@", id as String
            )
            try? array = self.coredataContext.fetch(request)
        }
        return array.first
    }

    func fetchNumberOfOverrides(numbers: Int) -> [Override] {
        var overrideArray = [Override]()
        coredataContext.performAndWait {
            let requestOverrides = Override.eventFetchRequest()
            let sortOverride = NSSortDescriptor(key: "date", ascending: false)
            requestOverrides.sortDescriptors = [sortOverride]
            requestOverrides.fetchLimit = numbers
            try? overrideArray = self.coredataContext.fetch(requestOverrides)
        }
        return overrideArray
    }

    func fetchOverrideHistory(interval: NSDate) -> [OverrideHistory] {
        var overrideArray = [OverrideHistory]()
        coredataContext.performAndWait {
            let requestOverrides = OverrideHistory.fetchRequest() as NSFetchRequest<OverrideHistory>
            let sortOverride = NSSortDescriptor(key: "date", ascending: false)
            requestOverrides.sortDescriptors = [sortOverride]
            requestOverrides.predicate = NSPredicate(
                format: "date > %@", interval
            )
            try? overrideArray = self.coredataContext.fetch(requestOverrides)
        }
        return overrideArray
    }

    func cancelProfile() -> (duration: Double?, succeedingPreset: OverridePresets?) {
        let scheduled = fetchLatestOverride().first
        var duration: Double?
        var succeeding: OverridePresets?
        coredataContext.performAndWait { [self] in
            let profiles = Override(context: self.coredataContext)
            let history = OverrideHistory(context: self.coredataContext)
            if let latest = scheduled {
                history.duration = -1 * (latest.date ?? Date()).timeIntervalSinceNow.minutes
                history.date = latest.date ?? Date()
                // Looks better in Home View Main Chart when target isn't == 0.
                if Double(latest.target ?? 100) < 6 {
                    history.target = 6
                } else { history.target = Double(latest.target ?? 100) }
                duration = history.duration
                succeeding = latest.succeedingPreset
            }
            profiles.enabled = false
            profiles.date = Date()
            try? self.coredataContext.save()
        }
        return (duration, succeeding)
    }

    @discardableResult func activatePresetAndUpload(
        _ preset: OverridePresets,
        nightscout: NightscoutManager,
        uploadName: String? = nil,
        cancellationName: OverrideCancellationName = .percentage
    ) -> Override {
        cancelActiveOverrideInNightscout(nightscout, name: cancellationName)

        let activeOverride = overrideFromPreset(preset)
        let duration = (activeOverride.indefinite || (activeOverride.duration ?? 0) == 0) ? 2880 : activeOverride.duration ?? 0

        nightscout.uploadOverride(
            uploadName ?? preset.name ?? "",
            Double(truncating: duration),
            activeOverride.date ?? Date.now,
            consecutive: succeedingPreset(for: activeOverride)
        )
        return activeOverride
    }

    @discardableResult func activatePresetAndUpload(
        named name: String,
        nightscout: NightscoutManager,
        uploadName: String? = nil,
        cancellationName: OverrideCancellationName = .percentage
    ) -> Override? {
        let preset = fetchPreset(name)
        guard let overridePreset = preset.preset else { return nil }

        return activatePresetAndUpload(
            overridePreset,
            nightscout: nightscout,
            uploadName: uploadName ?? name,
            cancellationName: cancellationName
        )
    }

    func cancelActiveOverrideInNightscout(
        _ nightscout: NightscoutManager,
        name cancellationName: OverrideCancellationName = .percentage
    ) {
        guard let activeOverride = fetchLatestOverride().first, activeOverride.enabled else {
            return
        }

        let presetName = activeOverride.preset?.name
        let nsString: String
        switch cancellationName {
        case .percentage:
            nsString = presetName ?? activeOverride.percentage.formatted()
        case .custom:
            nsString = activeOverride.isPreset ? (presetName ?? "📉") : "Custom"
        }
        if let duration = cancelProfile().duration {
            nightscout.editOverride(nsString, duration, activeOverride.date ?? Date())
        }
    }

    func succeedingPreset(for override: Override?) -> OverridePresets? {
        override?.succeedingPreset
    }

    func succeedingPreset(for preset: OverridePresets?) -> OverridePresets? {
        preset?.succeedingPreset
    }

    func overrideFromPreset(_ preset: OverridePresets) -> Override {
        coredataContext.performAndWait {
            let save = preset.configuration.makeSnapshot(in: coredataContext)
            save.preset = preset
            save.id = preset.id
            save.isPreset = true
            save.enabled = true
            if (save.target ?? 0).decimalValue <= 6 { save.target = 6 }
            try? coredataContext.save()
            return save
        }
    }

    func activatePreset(_ id: String) -> (override: Override?, name: String?) {
        var override: Override?
        var name: String?
        coredataContext.performAndWait {
            var presetsArray = [OverridePresets]()
            coredataContext.performAndWait {
                let requestPresets = OverridePresets.fetchRequest() as NSFetchRequest<OverridePresets>
                requestPresets.predicate = NSPredicate(
                    format: "id == %@", id
                )
                try? presetsArray = self.coredataContext.fetch(requestPresets)

                guard let overidePreset = presetsArray.first else {
                    return
                }
                override = overrideFromPreset(overidePreset)
                name = overidePreset.name
            }
        }
        return (override, name)
    }

    func fetchProfilePreset(_ name: String) -> OverridePresets? {
        var presetsArray = [OverridePresets]()
        var preset: OverridePresets?
        coredataContext.performAndWait {
            let requestPresets = OverridePresets.fetchRequest() as NSFetchRequest<OverridePresets>
            requestPresets.predicate = NSPredicate(
                format: "name == %@", name
            )
            try? presetsArray = self.coredataContext.fetch(requestPresets)

            guard let overidePreset = presetsArray.first else {
                return
            }
            preset = overidePreset
        }
        return preset
    }

    func fetchProfile() -> OverridePresets? {
        var presetsArray = [OverridePresets]()
        coredataContext.performAndWait {
            let requestPresets = OverridePresets.fetchRequest() as NSFetchRequest<OverridePresets>
            requestPresets.predicate = NSPredicate(
                format: "name != %@", "" as String
            )
            try? presetsArray = self.coredataContext.fetch(requestPresets)
        }

        guard let last = presetsArray.first else {
            return nil
        }

        guard (last.date ?? Date.now).addingTimeInterval(Int(truncating: last.duration ?? 0).minutes.timeInterval) > Date(),
              (last.date ?? Date.now) <= Date.now,
              last.duration != 0
        else {
            return nil
        }
        return last
    }

    func fetchProfiles() -> [OverridePresets] {
        var presetsArray = [OverridePresets]()
        coredataContext.performAndWait {
            let requestPresets = OverridePresets.fetchRequest() as NSFetchRequest<OverridePresets>
            requestPresets.predicate = NSPredicate(
                format: "name != %@", "" as String
            )
            try? presetsArray = self.coredataContext.fetch(requestPresets)
        }
        return presetsArray
    }

    func activateOverride(_ override: Override) {
        coredataContext.performAndWait {
            _ = override.makeSnapshot(in: coredataContext)
            try? coredataContext.save()
        }
    }

    func isActive() -> Bool {
        var overrideArray = [Override]()
        coredataContext.performAndWait {
            let requestOverrides = Override.eventFetchRequest()
            let sortOverride = NSSortDescriptor(key: "date", ascending: false)
            requestOverrides.sortDescriptors = [sortOverride]
            requestOverrides.fetchLimit = 1
            try? overrideArray = self.coredataContext.fetch(requestOverrides)
            active = overrideArray.first?.enabled ?? false
        }
        guard let lastOverride = overrideArray.first else {
            return false
        }
        return lastOverride.enabled
    }

    func fetchPreset(_ name: String) -> (id: String?, preset: OverridePresets?) {
        var presetsArray = [OverridePresets]()
        var id: String?
        var overridePreset: OverridePresets?
        coredataContext.performAndWait {
            let requestPresets = OverridePresets.fetchRequest() as NSFetchRequest<OverridePresets>
            requestPresets.predicate = NSPredicate(
                format: "name == %@", name
            )
            try? presetsArray = self.coredataContext.fetch(requestPresets)

            guard let preset = presetsArray.first else {
                return
            }
            guard let id_ = preset.id else {
                return
            }
            id = id_
            overridePreset = preset
        }
        return (id, overridePreset)
    }

    @discardableResult func overrideFromPreset(_ preset: OverridePresets, _ id: String) -> Override {
        let save = overrideFromPreset(preset)
        coredataContext.performAndWait {
            save.id = id
            try? coredataContext.save()
        }
        return save
    }

    func addToNotUploaded(_ add: Int16) {
        var currentCount = [NotUploaded]()
        coredataContext.performAndWait {
            let requestCount = NotUploaded.fetchRequest() as NSFetchRequest<NotUploaded>
            let sortOverride = NSSortDescriptor(key: "date", ascending: false)
            requestCount.sortDescriptors = [sortOverride]
            requestCount.fetchLimit = 1
            try? currentCount = self.coredataContext.fetch(requestCount)

            var log: Int16 = currentCount.first?.number ?? 0

            let save = NotUploaded(context: coredataContext)
            if currentCount.first != nil, log != 0 {
                save.number += add
                save.date = Date.now
                try? coredataContext.save()
                log = save.number
            } else if add > 0 {
                save.number = add
                save.date = Date.now
                try? coredataContext.save()
                log = save.number
            } else if add < 0 {
                if (currentCount.first?.number ?? 0) + add >= 0 {
                    save.number = add
                    save.date = Date.now
                    try? coredataContext.save()
                    log = save.number
                } else {
                    save.number = 0
                    save.date = Date.now
                    try? coredataContext.save()
                    log = save.number
                }
            }
            debug(.service, "CoreData. addToNotUploaded Overides incremented. Current amount: \(log)")
        }
    }

    func countNotUploaded() -> Int? {
        var currentCount = [NotUploaded]()
        var count: Int?
        coredataContext.performAndWait {
            let requestCount = NotUploaded.fetchRequest() as NSFetchRequest<NotUploaded>
            let sortOverride = NSSortDescriptor(key: "date", ascending: false)
            requestCount.predicate = NSPredicate(
                format: "date > %@", Date().addingTimeInterval(-2.days.timeInterval) as NSDate
            )
            requestCount.sortDescriptors = [sortOverride]
            requestCount.fetchLimit = 1
            try? currentCount = self.coredataContext.fetch(requestCount)
            if let latest = currentCount.first, latest.number > 0 {
                count = Int(latest.number)
            }
        }
        return count
    }

    /// Helper function
    func otherEndTogglesOff(override: Override?) -> Bool {
        guard let or = override else { return false }

        return (
            !or.endWIthNewCarbs && !or.glucoseOverrideThresholdActive &&
                !or.glucoseOverrideThresholdActiveDown
        )
    }

    // Currently not used.
    func DeleteBatch(identifier: String?, entity: String) {
        guard let id = identifier else { return }
        coredataContext.performAndWait {
            let fetchRequest: NSFetchRequest<NSFetchRequestResult>
            fetchRequest = NSFetchRequest(entityName: entity)
            fetchRequest.predicate = NSPredicate(format: "id == %@", id)
            let deleteRequest = NSBatchDeleteRequest(
                fetchRequest: fetchRequest
            )
            deleteRequest.resultType = .resultTypeObjectIDs
            do {
                let deleteResult = try coredataContext.execute(deleteRequest) as? NSBatchDeleteResult
                if let objectIDs = deleteResult?.result as? [NSManagedObjectID] {
                    NSManagedObjectContext.mergeChanges(
                        fromRemoteContextSave: [NSDeletedObjectsKey: objectIDs],
                        into: [coredataContext]
                    )
                }
            } catch { debug(.apsManager, entity + "records failed to delete in batch.") }
        }
    }
}
