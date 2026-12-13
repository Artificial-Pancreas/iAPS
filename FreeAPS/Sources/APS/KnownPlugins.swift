import CGMBLEKit
import DanaKit
import EversenseKit
import Foundation
import G7SensorKit
import LibreLoop
import LibreTransmitter
import LoopKit
import MedtrumKit
import MinimedKit
import MockKit
import NightscoutRemoteCGM
import OmnipodKit

/// The device managers' plugin identifiers. Literals, not read from the kits: they key the saved manager state,
/// so a kit renaming its identifier must not change them silently.
enum PluginID {
    static let omnipod = "Omni"
    static let medtrum = "Medtrum"
    static let dana = "Dana"
    static let minimed = "Minimed500"
    static let mockPump = "MockPumpManager"
    static let mockCGM = "MockCGMManager"
    static let dexcomG5 = "DexG5Transmitter"
    static let dexcomG6 = "DexG6Transmitter"
    static let dexcomG7 = "G7CGMManager"
    static let libreTransmitter = "LibreTransmitterManagerV3"
    static let libreLoop = "LibreLoopCGMManager"
    static let eversense = "EversenseKit"
    static let nightscout = "NightscoutRemoteCGM"
    static let dexcomShare = "DexShareClient"
    static let appGroupCGM = "AppGroupCGM"
}

enum KnownPlugins {
    static func allowCalibrations(for cgmManager: CGMManager) -> Bool {
        cgmManager.pluginIdentifier == PluginID.libreTransmitter ||
            cgmManager.pluginIdentifier == PluginID.libreLoop ||
            cgmManager.pluginIdentifier == PluginID.dexcomG6 ||
            cgmManager.pluginIdentifier == PluginID.dexcomG7 ||
            cgmManager.pluginIdentifier == PluginID.eversense
    }

    static func glucoseUploadingAvailable(for cgmManager: CGMManager) -> Bool {
        switch cgmManager.pluginIdentifier {
        case PluginID.mockCGM: return false
        case PluginID.nightscout: return false
        default: return true
        }
    }

    private static let secondsOfDay = 8.64E4

    static func cgmExpirationByPluginIdentifier(_ cgmManager: CGMManager?) -> TimeInterval? {
        guard let cgmManager else { return nil }

        return switch cgmManager.pluginIdentifier {
        case PluginID.dexcomG6: 10 * secondsOfDay
        case PluginID.dexcomG7: g7SessionSpan(cgmManager as? G7CGMManager)
        case PluginID.libreTransmitter: libreExpirationSeconds
        case PluginID.libreLoop:
            (cgmManager as? LibreLoopCGMManager)?.state.wearDurationMinutes.map { TimeInterval($0) * 60 }
                ?? LibreLoopSensorLifecycle.activeDuration
        case PluginID.minimed: 6 * secondsOfDay
        case PluginID.eversense: (((cgmManager as? EversenseCGMManager)?.state.is365 ?? false) ? 365 : 180) * secondsOfDay
        default: nil
        }
    }

    static var libreExpirationSeconds: TimeInterval? {
        guard let maxAge = UserDefaults.standard.preSelectedSensor?.maxAge, maxAge > 0 else {
            return nil
        }
        return TimeInterval(maxAge * 60) // Convert minutes to seconds
    }

    /// Time from `sessionStart` (end of warm-up for the G7) to the driver's `sensorEndsAt`, so the Home
    /// countdown reaches zero when the sensor stops. The session length (10 or 15 days, 12 h grace
    /// included) is only known once the sensor has connected; the G7 defaults apply until then.
    private static func g7SessionSpan(_ manager: G7CGMManager?) -> TimeInterval {
        let lifetime = manager?.lifetime ?? G7Sensor.defaultLifetime
        let warmup = manager?.warmupDuration ?? G7Sensor.defaultWarmupDuration
        return lifetime + G7Sensor.gracePeriod - warmup
    }

    static func sessionStart(cgmManager: CGMManager) -> Date? {
        switch cgmManager.pluginIdentifier {
        case PluginID.dexcomG5:
            return (cgmManager as? G5CGMManager)?.latestReading?.sessionStartDate
        case PluginID.dexcomG6:
            return (cgmManager as? G6CGMManager)?.latestReading?.sessionStartDate
        case PluginID.dexcomG7:
            return (cgmManager as? G7CGMManager)?.sensorFinishesWarmupAt
        case PluginID.libreTransmitter:
            return (cgmManager as? LibreTransmitterManagerV3)?.sensorInfoObservable.activatedAt
        case PluginID.libreLoop:
            return (cgmManager as? LibreLoopCGMManager)?.state.activatedAt
        case PluginID.eversense:
            return (cgmManager as? EversenseCGMManager)?.state.activatedAt
        default:
            return nil
        }
    }

    static func appURLByPluginIdentifier(pluginIdentifier: String) -> URL? {
        switch pluginIdentifier {
        case PluginID.dexcomG5:
            URL(string: "dexcomgcgm://")!
        case PluginID.dexcomG6:
            URL(string: "dexcomg6://")!
        case PluginID.dexcomG7:
            URL(string: "dexcomg7://")!
        default: nil
        }
    }

    static func cgmIdForStatistics(for cgmManager: CGMManager?) -> String? {
        guard let cgmManager else { return nil }

        switch cgmManager.pluginIdentifier {
        case PluginID.dexcomG5: return "dexcomG5"
        case PluginID.dexcomG6: return "dexcomG6"
        case PluginID.dexcomG7: return "dexcomG7"
        case PluginID.eversense: return "eversense"
        case PluginID.libreTransmitter: return "libreTransmitter"
        case PluginID.libreLoop: return "libre3"
        case PluginID.nightscout: return "nightscout"
        case PluginID.mockCGM: return "simulator"
        case PluginID.minimed: return "enlite"
        case PluginID.appGroupCGM:
            guard let cgmManager = cgmManager as? AppGroupCGM else {
                return nil
            }
            return cgmManager.appGroupSource.latestReadingFrom?.rawValue ??
                cgmManager.appGroupSource.latestReadingFromOther
        default: return cgmManager.pluginIdentifier
        }
    }

    /// The kind of pump the Home header draws, by the pump manager's plugin identifier (`PumpDisplayInfo.identifier`).
    static func headerPump(pluginIdentifier: String) -> HeaderPump {
        switch pluginIdentifier {
        case PluginID.omnipod: .pod
        case PluginID.medtrum: .medtrum
        case PluginID.dana: .dana
        case PluginID.minimed: .medtronic
        default: .other
        }
    }

    static func isManualTempBasalActive(_ pumpManager: PumpManager) -> Bool? {
        guard case let .tempBasal(dose) = pumpManager.status.basalDeliveryState else { return false }
        return !(dose.automatic ?? true)
    }

    static func pumpActivationDate(_ pumpManager: PumpManager) -> Date? {
        switch pumpManager.pluginIdentifier {
        case PluginID.medtrum:
            return (pumpManager as? MedtrumPumpManager)?.state.patchActivatedAt
        case PluginID.omnipod:
            return (pumpManager as? OmniPumpManager)?.state.podState?.activatedAt
        default: return nil
        }
    }

    static func pumpExpirationDate(_ pumpManager: PumpManager) -> Date? {
        switch pumpManager.pluginIdentifier {
        case PluginID.medtrum:
            return (pumpManager as? MedtrumPumpManager)?.state.patchExpiresAt
        case PluginID.omnipod:
            return (pumpManager as? OmniPumpManager)?.state.podState?.expiresAt
        default: return nil
        }
    }

    /// Medtrum's status reports 0 for a reservoir flagged empty, the mock pump's reports 50 U and above as above the
    /// threshold: both keep their own reading.
    private static let ownReservoirReading: Set<String> = [PluginID.medtrum, PluginID.mockPump]

    /// The pump status' reservoir level; the driver's own state when the status carries none.
    static func pumpReservoir(_ pumpManager: PumpManager) -> ReservoirReading? {
        if !ownReservoirReading.contains(pumpManager.pluginIdentifier) {
            switch pumpManager.status.reservoirLevel {
            case let .measured(units): return .units(Decimal(units))
            case .aboveThreshold: return .aboveThreshold
            case nil: break
            }
        }

        switch pumpManager.pluginIdentifier {
        case PluginID.omnipod:
            if let reservoirVal = (pumpManager as? OmniPumpManager)?.state.podState?.lastInsulinMeasurements?.reservoirLevel,
               reservoirVal <= 50
            {
                return .units(Decimal(reservoirVal))
            } else {
                return .aboveThreshold
            }
        case PluginID.medtrum:
            guard let reservoir = (pumpManager as? MedtrumPumpManager)?.state.reservoir else { return nil }
            return .units(Decimal(reservoir))
        case PluginID.dana:
            guard let reservoir = (pumpManager as? DanaKitPumpManager)?.state.reservoirLevel else { return nil }
            return .units(Decimal(reservoir))
        case PluginID.mockPump:
            guard let reservoir = (pumpManager as? MockPumpManager)?.state.reservoirUnitsRemaining else { return nil }
            return .units(Decimal(reservoir))
        default: return nil
        }
    }

    static func cgmInfo(for cgmManager: CGMManager) -> GlucoseSourceInfo? {
        switch cgmManager.pluginIdentifier {
        case PluginID.dexcomG5:
            guard let cgmManager = cgmManager as? G5CGMManager else { return nil }
            let description = "Dexcom tramsmitter ID: \(cgmManager.transmitter.ID)"
            return GlucoseSourceInfo(description: description, transmitterBattery: nil)

        case PluginID.dexcomG6:
            guard let cgmManager = cgmManager as? G6CGMManager else { return nil }
            let description = "Dexcom tramsmitter ID: \(cgmManager.transmitter.ID)"
            return GlucoseSourceInfo(description: description, transmitterBattery: nil)

        case PluginID.libreTransmitter:
            guard let cgmManager = cgmManager as? LibreTransmitterManagerV3,
                  let batteryLevel = cgmManager.batteryLevel else { return nil }
            return GlucoseSourceInfo(description: nil, transmitterBattery: batteryLevel)

        case PluginID.appGroupCGM:
            var description = "Group ID: \(Bundle.main.appGroupSuiteName ?? "Not set")"
            if let cgmManager = cgmManager as? AppGroupCGM,
               let app = cgmManager.appGroupSource.latestReadingFrom?.displayName ?? cgmManager.appGroupSource
               .latestReadingFromOther
            {
                description = "\(description), app: \(app)"
            }
            return GlucoseSourceInfo(description: description, transmitterBattery: nil)

        default: return nil
        }
    }

    static func isOneMinuteReadingsEnabled(for cgmManager: CGMManager) -> Bool {
        switch cgmManager.pluginIdentifier {
        case PluginID.libreTransmitter:
            return cgmManager is LibreTransmitterManagerV3 && Features.allowOneMinuteReadings
        case PluginID.libreLoop:
            return (cgmManager as? LibreLoopCGMManager)?.state.experimentalMinuteByMinuteForwarding ?? false
        default: return false
        }
    }

    /// A Dana pump keeps its max basal and max bolus in its own (doctor's) settings: they can be read, not set.
    /// `pluginIdentifier` is the pump manager's (`PumpDisplayInfo.identifier`), `nil` with no pump.
    static func isDanaPump(pluginIdentifier: String?) -> Bool {
        pluginIdentifier == PluginID.dana
    }

    static func pumpModel(_ pumpManager: PumpManager) -> String? {
        switch pumpManager.pluginIdentifier {
        case PluginID.minimed:
            return (pumpManager as? MinimedPumpManager)?.state.pumpModel.rawValue
        default: return nil
        }
    }
}

struct GlucoseSourceInfo {
    let description: String?
    let transmitterBattery: Double?
}
