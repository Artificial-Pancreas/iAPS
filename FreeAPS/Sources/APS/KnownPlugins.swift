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

enum KnownPlugins {
    static func allowCalibrations(for cgmManager: CGMManager) -> Bool {
        switch cgmManager {
        case is EversenseCGMManager,
             is G6CGMManager,
             is G7CGMManager,
             is LibreLoopCGMManager,
             is LibreTransmitterManagerV3: true
        default: false
        }
    }

    static func glucoseUploadingAvailable(for cgmManager: CGMManager) -> Bool {
        switch cgmManager {
        case is MockCGMManager: return false
        case is NightscoutRemoteCGM: return false
        default: return true
        }
    }

    private static let secondsOfDay = 8.64E4

    static func cgmExpirationByPluginIdentifier(_ cgmManager: CGMManager?) -> TimeInterval? {
        guard let cgmManager else { return nil }

        return switch cgmManager {
        case is G6CGMManager: 10 * secondsOfDay
        case let cgmManager as G7CGMManager: g7SessionSpan(cgmManager)
        case is LibreTransmitterManagerV3: libreExpirationSeconds
        case let cgmManager as LibreLoopCGMManager:
            cgmManager.state.wearDurationMinutes.map { TimeInterval($0) * 60 }
                ?? LibreLoopSensorLifecycle.activeDuration
        case is MinimedPumpManager: 6 * secondsOfDay
        case let cgmManager as EversenseCGMManager: (cgmManager.state.is365 ? 365 : 180) * secondsOfDay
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
        switch cgmManager {
        case let cgmManager as G5CGMManager:
            return cgmManager.latestReading?.sessionStartDate
        case let cgmManager as G6CGMManager:
            return cgmManager.latestReading?.sessionStartDate
        case let cgmManager as G7CGMManager:
            return cgmManager.sensorFinishesWarmupAt
        case let cgmManager as LibreTransmitterManagerV3:
            return cgmManager.sensorInfoObservable.activatedAt
        case let cgmManager as LibreLoopCGMManager:
            return cgmManager.state.activatedAt
        case let cgmManager as EversenseCGMManager:
            return cgmManager.state.activatedAt
        default:
            return nil
        }
    }

    static func appURLByPluginIdentifier(cgmManager: CGMManager) -> URL? {
        switch cgmManager {
        case is G5CGMManager:
            URL(string: "dexcomgcgm://")!
        case is G6CGMManager:
            URL(string: "dexcomg6://")!
        case is G7CGMManager:
            URL(string: "dexcomg7://")!
        default: nil
        }
    }

    static func cgmIdForStatistics(for cgmManager: CGMManager?) -> String? {
        guard let cgmManager else { return nil }

        switch cgmManager {
        case is G5CGMManager: return "dexcomG5"
        case is G6CGMManager: return "dexcomG6"
        case is G7CGMManager: return "dexcomG7"
        case is EversenseCGMManager: return "eversense"
        case is LibreTransmitterManagerV3: return "libreTransmitter"
        case is LibreLoopCGMManager: return "libre3"
        case is NightscoutRemoteCGM: return "nightscout"
        case is MockCGMManager: return "simulator"
        case is MinimedPumpManager: return "enlite"
        case let cgmManager as AppGroupCGM:
            return cgmManager.appGroupSource.latestReadingFrom?.rawValue ??
                cgmManager.appGroupSource.latestReadingFromOther
        default: return cgmManager.pluginIdentifier
        }
    }

    /// The kind of pump the Home header draws (`PumpDisplayInfo.kind`).
    static func headerPump(for pumpManager: PumpManager) -> HeaderPump {
        switch pumpManager {
        case is OmniPumpManager: .pod
        case is MedtrumPumpManager: .medtrum
        case is DanaKitPumpManager: .dana
        case is MinimedPumpManager: .medtronic
        default: .other
        }
    }

    static func isManualTempBasalActive(_ pumpManager: PumpManager) -> Bool? {
        guard case let .tempBasal(dose) = pumpManager.status.basalDeliveryState else { return false }
        return !(dose.automatic ?? true)
    }

    static func pumpActivationDate(_ pumpManager: PumpManager) -> Date? {
        switch pumpManager {
        case let pumpManager as MedtrumPumpManager:
            return pumpManager.state.patchActivatedAt
        case let pumpManager as OmniPumpManager:
            return pumpManager.state.podState?.activatedAt
        default: return nil
        }
    }

    static func pumpExpirationDate(_ pumpManager: PumpManager) -> Date? {
        switch pumpManager {
        case let pumpManager as MedtrumPumpManager:
            return pumpManager.state.patchExpiresAt
        case let pumpManager as OmniPumpManager:
            return pumpManager.state.podState?.expiresAt
        default: return nil
        }
    }

    /// The pump status' reservoir level; the driver's own state when the status carries none.
    static func pumpReservoir(_ pumpManager: PumpManager) -> ReservoirReading? {
        switch pumpManager.status.reservoirLevel {
        case let .measured(units): return .units(Decimal(units))
        case .aboveThreshold: return .aboveThreshold
        case nil: break
        }

        switch pumpManager {
        case let pumpManager as OmniPumpManager:
            return podReservoir(lastMeasured: pumpManager.state.podState?.lastInsulinMeasurements?.reservoirLevel)
        case let pumpManager as MedtrumPumpManager:
            return .units(Decimal(pumpManager.state.reservoir))
        case let pumpManager as DanaKitPumpManager:
            return .units(Decimal(pumpManager.state.reservoirLevel))
        case let pumpManager as MockPumpManager:
            return .units(Decimal(pumpManager.state.reservoirUnitsRemaining))
        default: return nil
        }
    }

    /// A pod measures its reservoir only at 50 U and below: above, or with no measurement yet, it is above threshold.
    static func podReservoir(lastMeasured: Double?) -> ReservoirReading {
        if let lastMeasured, lastMeasured <= 50 {
            .units(Decimal(lastMeasured))
        } else {
            .aboveThreshold
        }
    }

    static func cgmInfo(for cgmManager: CGMManager) -> GlucoseSourceInfo? {
        switch cgmManager {
        case let cgmManager as G5CGMManager:
            let description = "Dexcom tramsmitter ID: \(cgmManager.transmitter.ID)"
            return GlucoseSourceInfo(description: description, transmitterBattery: nil)

        case let cgmManager as G6CGMManager:
            let description = "Dexcom tramsmitter ID: \(cgmManager.transmitter.ID)"
            return GlucoseSourceInfo(description: description, transmitterBattery: nil)

        case let cgmManager as LibreTransmitterManagerV3:
            guard let batteryLevel = cgmManager.batteryLevel else { return nil }
            return GlucoseSourceInfo(description: nil, transmitterBattery: batteryLevel)

        case let cgmManager as AppGroupCGM:
            var description = "Group ID: \(Bundle.main.appGroupSuiteName ?? "Not set")"
            if let app = cgmManager.appGroupSource.latestReadingFrom?.displayName ?? cgmManager.appGroupSource
                .latestReadingFromOther
            {
                description = "\(description), app: \(app)"
            }
            return GlucoseSourceInfo(description: description, transmitterBattery: nil)

        default: return nil
        }
    }

    static func isOneMinuteReadingsEnabled(for cgmManager: CGMManager) -> Bool {
        switch cgmManager {
        case is LibreTransmitterManagerV3:
            return Features.allowOneMinuteReadings
        case let cgmManager as LibreLoopCGMManager:
            return cgmManager.state.experimentalMinuteByMinuteForwarding
        default: return false
        }
    }

    static func pumpModel(_ pumpManager: PumpManager) -> String? {
        switch pumpManager {
        case let pumpManager as MinimedPumpManager:
            return pumpManager.state.pumpModel.rawValue
        default: return nil
        }
    }
}

struct GlucoseSourceInfo {
    let description: String?
    let transmitterBattery: Double?
}
