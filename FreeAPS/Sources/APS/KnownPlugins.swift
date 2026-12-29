import CGMBLEKit
import DanaKit
import EversenseKit
import Foundation
import G7SensorKit
import HealthKit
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

    static func cgmSensorLifetime(_ cgmManager: CGMManager?) -> TimeInterval? {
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

    /// The sensor's serial where the manager holds it; nil otherwise (and while unknown). Not the Dexcom G5/G6
    /// transmitter's id: a transmitter outlives sensors. The CGM sessions only (`CGMSessionStore`).
    static func sensorId(cgmManager: CGMManager) -> String? {
        let id: String? = switch cgmManager {
        case let cgmManager as G7CGMManager: cgmManager.sensorName
        case let cgmManager as LibreTransmitterManagerV3: cgmManager.sensorInfoObservable.sensorSerial
        case let cgmManager as LibreLoopCGMManager: cgmManager.state.sensorSerial
        default: nil
        }
        // LibreTransmitter's placeholders before a sensor reads
        guard let id, !id.isEmpty, id != "-" else { return nil }
        return id
    }

    /// The `device` of the readings iAPS uploads to Nightscout (`nightscoutDevice(_:format:sensorId:title:)`) for this
    /// manager: its sensor's serial (`sensorId`), and as the title an AppGroup CGM's source app, else the manager's.
    static func nightscoutDevice(_ device: HKDevice?, cgmManager: CGMManager) -> String? {
        var title = cgmManager.localizedTitle
        if let source = (cgmManager as? AppGroupCGM)?.appGroupSource,
           let app = source.latestReadingFrom?.displayName ?? source.latestReadingFromOther
        {
            title = app
        }
        return nightscoutDevice(
            device,
            format: nightscoutDeviceFormat(for: cgmManager),
            sensorId: sensorId(cgmManager: cgmManager),
            title: title
        )
    }

    /// How a manager's readings' `HKDevice` becomes their Nightscout `device`.
    enum NightscoutDeviceFormat {
        case g7
        case libreLoop
        case libreTransmitter
        case asIs
    }

    static func nightscoutDeviceFormat(for cgmManager: CGMManager) -> NightscoutDeviceFormat {
        switch cgmManager {
        case is G7CGMManager: .g7
        case is LibreLoopCGMManager: .libreLoop
        case is LibreTransmitterManagerV3: .libreTransmitter
        default: .asIs
        }
    }

    /// The `device` of the readings iAPS uploads to Nightscout (`NightscoutCGMDevice.format`): Loop's
    /// "<manufacturer> <model> <id>" from a reading's (or the manager's) `HKDevice`. Firmware and battery stay out, and
    /// so does anything that changes within a sensor, so Nightscout's delta doesn't split by device:
    /// - the G7: the reading's own sensor name (a batch can carry the previous sensor's readings), else the manager's;
    /// - LibreLoop: "Abbott Libre 3 <the reading's serial>", always: its model and name say "Libre 3 Plus" only once
    ///   the sensor's generation is known;
    /// - LibreTransmitter: "Abbott LibreTransmitter <the sensor's serial>", always: its `HKDevice` names the bridge
    ///   ("MiaomiaoClient", the bridge's maker once it connects) and no sensor;
    /// - the others (the G5/G6: the transmitter's id is the name): the device as it is, with `sensorId`.
    /// Without an `HKDevice`: `title`.
    static func nightscoutDevice(
        _ device: HKDevice?,
        format: NightscoutDeviceFormat,
        sensorId: String?,
        title: String?
    ) -> String? {
        switch format {
        case .g7:
            return NightscoutCGMDevice.format(
                device,
                sensorId: NightscoutCGMDevice.clean(device?.name) ?? sensorId,
                title: title
            )
        case .libreLoop:
            return NightscoutCGMDevice.format(
                Self.stableDevice(product: "Libre 3"),
                sensorId: NightscoutCGMDevice.clean(device?.localIdentifier) ?? sensorId,
                title: title
            )
        case .libreTransmitter:
            return NightscoutCGMDevice.format(
                Self.stableDevice(product: "LibreTransmitter"),
                sensorId: sensorId,
                title: title
            )
        case .asIs:
            return NightscoutCGMDevice.format(device, sensorId: sensorId, title: title)
        }
    }

    /// An Abbott sensor's device with only a fixed product: the same string for every reading of a sensor.
    private static func stableDevice(product: String) -> HKDevice {
        HKDevice(
            name: product,
            manufacturer: "Abbott",
            model: nil,
            hardwareVersion: nil,
            firmwareVersion: nil,
            softwareVersion: nil,
            localIdentifier: nil,
            udiDeviceIdentifier: nil
        )
    }

    /// A `.sensorStart` event's sensor id: its device identifier, but nil for the Dexcom G5/G6 (the transmitter's).
    static func sensorId(of event: PersistedCgmEvent, cgmManager: CGMManager?) -> String? {
        guard !(cgmManager is G5CGMManager), !(cgmManager is G6CGMManager), !event.deviceIdentifier.isEmpty
        else { return nil }
        return event.deviceIdentifier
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

    /// The pump delivers: onboarded, with an active delivery unit (`isDeliveryUnitActive`, published as
    /// `deliveryUnitActive`).
    static func hasActiveDeliveryUnit(_ info: PumpDisplayInfo) -> Bool {
        info.isOnboarded && info.deliveryUnitActive
    }

    /// The pod or patch can deliver: activated and not faulted, expired or stopped. True for the pumps without the
    /// concept. Only public state of the pump managers.
    static func isDeliveryUnitActive(_ pumpManager: PumpManager) -> Bool {
        switch pumpManager {
        case let pumpManager as MedtrumPumpManager:
            let state = pumpManager.state
            guard state.patchActivatedAt != nil else { return false }
            return isDelivering(patchState: state.pumpState.rawValue)
        case let pumpManager as OmniPumpManager:
            return isDelivering(
                podActivatedAt: pumpManager.state.podState?.activatedAt,
                basalDeliveryState: pumpManager.status.basalDeliveryState
            )
        default:
            return true
        }
    }

    /// A Medtrum patch state that delivers, or is suspended (MedtrumKit reports those suspensions as events). Not: the
    /// setup states, the faults (occlusion, reservoir empty, patch/base fault, battery out, no calibration), expired,
    /// stopped.
    static func isDelivering(patchState rawValue: UInt8) -> Bool {
        switch PatchState(rawValue: rawValue) {
        case .active,
             .active_alt,
             .autoSuspended,
             .dailyMaxSuspended,
             .hourlyMaxSuspended,
             .lowBgSuspended,
             .lowBgSuspended2,
             .paused,
             .suspended:
            return true
        default:
            return false
        }
    }

    /// An Omnipod pod that delivers: activated, and not faulted. OmniPumpManager reports a faulted pod (or one not set
    /// up) "just like no pod", as `.active(.distantPast)`; its `activatedAt` survives a fault, and no suspend is
    /// reported for it. (`PodState.fault` / `isFaulted` are internal to OmnipodKit.)
    static func isDelivering(
        podActivatedAt: Date?,
        basalDeliveryState: PumpManagerStatus.BasalDeliveryState?
    ) -> Bool {
        guard podActivatedAt != nil else { return false }
        if case let .active(since) = basalDeliveryState, since == .distantPast {
            return false
        }
        return true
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

    /// The reservoir level `status` carries; none when it carries none.
    static func pumpReservoir(_ status: PumpManagerStatus, of pumpManager: PumpManager) -> ReservoirReading? {
        switch status.reservoirLevel {
        case let .measured(units): return .units(Decimal(units))
        case .aboveThreshold: return .aboveThreshold
        case nil: break
        }

        // goes when DanaKit fills the status' reservoir level
        if let pumpManager = pumpManager as? DanaKitPumpManager {
            return danaReservoir(level: pumpManager.state.reservoirLevel, pumpTime: pumpManager.state.pumpTime)
        }
        return nil
    }

    /// None before the reservoir is first read: `pumpTime` is set on the first sync, after the same connection has
    /// read the reservoir.
    static func danaReservoir(level: Double, pumpTime: Date?) -> ReservoirReading? {
        pumpTime == nil ? nil : .units(Decimal(level))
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
        case let cgmManager as LibreTransmitterManagerV3:
            // read on the concrete type: the protocol's default is always 5 minutes
            return isOneMinute(sampleInterval: cgmManager.expectedGlucoseSampleInterval)
        case let cgmManager as LibreLoopCGMManager:
            return cgmManager.state.experimentalMinuteByMinuteForwarding
        default: return false
        }
    }

    static func isOneMinute(sampleInterval: TimeInterval) -> Bool {
        sampleInterval <= .minutes(1)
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
