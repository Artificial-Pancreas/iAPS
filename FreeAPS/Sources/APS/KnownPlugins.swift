import CGMBLEKit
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
        cgmManager.pluginIdentifier == LibreTransmitterManagerV3.pluginIdentifier ||
            cgmManager.pluginIdentifier == LibreLoopCGMManager.pluginIdentifier
    }

    static func glucoseUploadingAvailable(for cgmManager: CGMManager) -> Bool {
        switch cgmManager.pluginIdentifier {
        case MockCGMManager.pluginIdentifier: return false
        case NightscoutRemoteCGM.pluginIdentifier: return false
        default: return true
        }
    }

    private static let secondsOfDay = 8.64E4

    static func cgmExpirationByPluginIdentifier(_ cgmManager: CGMManager?) -> TimeInterval? {
        guard let cgmManager else { return nil }

        return switch cgmManager.pluginIdentifier {
        case G6CGMManager.pluginIdentifier: 10 * secondsOfDay
        case G7CGMManager.pluginIdentifier: g7SessionSpan(cgmManager as? G7CGMManager)
        case LibreTransmitterManagerV3.pluginIdentifier: libreExpirationSeconds
        case LibreLoopCGMManager.pluginIdentifier:
            (cgmManager as? LibreLoopCGMManager)?.state.wearDurationMinutes.map { TimeInterval($0) * 60 }
                ?? LibreLoopSensorLifecycle.activeDuration
        case MinimedPumpManager.pluginIdentifier: 6 * secondsOfDay
        case EversenseCGMManager
            .pluginIdentifier: (((cgmManager as? EversenseCGMManager)?.state.is365 ?? false) ? 365 : 180) * secondsOfDay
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
        case G5CGMManager.pluginIdentifier:
            return (cgmManager as? G5CGMManager)?.latestReading?.sessionStartDate
        case G6CGMManager.pluginIdentifier:
            return (cgmManager as? G6CGMManager)?.latestReading?.sessionStartDate
        case G7CGMManager.pluginIdentifier:
            return (cgmManager as? G7CGMManager)?.sensorFinishesWarmupAt
        case LibreTransmitterManagerV3.pluginIdentifier:
            return (cgmManager as? LibreTransmitterManagerV3)?.sensorInfoObservable.activatedAt
        case LibreLoopCGMManager.pluginIdentifier:
            return (cgmManager as? LibreLoopCGMManager)?.state.activatedAt
        case EversenseCGMManager.pluginIdentifier:
            return (cgmManager as? EversenseCGMManager)?.state.activatedAt
        default:
            return nil
        }
    }

    static func appURLByPluginIdentifier(pluginIdentifier: String) -> URL? {
        switch pluginIdentifier {
        case G5CGMManager.pluginIdentifier:
            URL(string: "dexcomgcgm://")!
        case G6CGMManager.pluginIdentifier:
            URL(string: "dexcomg6://")!
        case G7CGMManager.pluginIdentifier:
            URL(string: "dexcomg7://")!
        default: nil
        }
    }

    static func cgmIdForStatistics(for cgmManager: CGMManager?) -> String? {
        guard let cgmManager else { return nil }

        switch cgmManager.pluginIdentifier {
        case G5CGMManager.pluginIdentifier: return "dexcomG5"
        case G6CGMManager.pluginIdentifier: return "dexcomG6"
        case G7CGMManager.pluginIdentifier: return "dexcomG7"
        case EversenseCGMManager.pluginIdentifier: return "eversense"
        case LibreTransmitterManagerV3.pluginIdentifier: return "libreTransmitter"
        case LibreLoopCGMManager.pluginIdentifier: return "libre3"
        case NightscoutRemoteCGM.pluginIdentifier: return "nightscout"
        case MockCGMManager.pluginIdentifier: return "simulator"
        case MinimedPumpManager.pluginIdentifier: return "enlite"
        case AppGroupCGM.pluginIdentifier:
            guard let cgmManager = cgmManager as? AppGroupCGM else {
                return nil
            }
            return cgmManager.appGroupSource.latestReadingFrom?.rawValue ??
                cgmManager.appGroupSource.latestReadingFromOther
        default: return cgmManager.pluginIdentifier
        }
    }

    static func isManualTempBasalActive(_ pumpManager: PumpManager) -> Bool? {
        guard case let .tempBasal(dose) = pumpManager.status.basalDeliveryState else { return false }
        return !(dose.automatic ?? true)
    }

    static func pumpActivationDate(_ pumpManager: PumpManager) -> Date? {
        switch pumpManager.pluginIdentifier {
        case MedtrumPumpManager.pluginIdentifier:
            return (pumpManager as? MedtrumPumpManager)?.state.patchActivatedAt
        case OmniPumpManager.pluginIdentifier:
            return (pumpManager as? OmniPumpManager)?.state.podState?.activatedAt
        default: return nil
        }
    }

    static func pumpExpirationDate(_ pumpManager: PumpManager) -> Date? {
        switch pumpManager.pluginIdentifier {
        case MedtrumPumpManager.pluginIdentifier:
            return (pumpManager as? MedtrumPumpManager)?.state.patchExpiresAt
        case OmniPumpManager.pluginIdentifier:
            return (pumpManager as? OmniPumpManager)?.state.podState?.expiresAt
        default: return nil
        }
    }

    static func pumpReservoir(_ pumpManager: PumpManager) -> Decimal? {
        switch pumpManager.pluginIdentifier {
        case OmniPumpManager.pluginIdentifier:
            let reservoirVal = (pumpManager as? OmniPumpManager)?.state.podState?.lastInsulinMeasurements?
                .reservoirLevel ?? 0xDEAD_BEEF
            let reservoir = Decimal(reservoirVal) > 50.0 ? 0xDEAD_BEEF : reservoirVal
            return Decimal(reservoir)
        case MedtrumPumpManager.pluginIdentifier:
            guard let reservoir = (pumpManager as? MedtrumPumpManager)?.state.reservoir else { return nil }
            return Decimal(reservoir)
        default: return nil
        }
    }

    static func cgmInfo(for cgmManager: CGMManager) -> GlucoseSourceInfo? {
        switch cgmManager.pluginIdentifier {
        case G5CGMManager.pluginIdentifier:
            guard let cgmManager = cgmManager as? G5CGMManager else { return nil }
            let description = "Dexcom tramsmitter ID: \(cgmManager.transmitter.ID)"
            return GlucoseSourceInfo(description: description, transmitterBattery: nil)

        case G6CGMManager.pluginIdentifier:
            guard let cgmManager = cgmManager as? G6CGMManager else { return nil }
            let description = "Dexcom tramsmitter ID: \(cgmManager.transmitter.ID)"
            return GlucoseSourceInfo(description: description, transmitterBattery: nil)

        case LibreTransmitterManagerV3.pluginIdentifier:
            guard let cgmManager = cgmManager as? LibreTransmitterManagerV3,
                  let batteryLevel = cgmManager.batteryLevel else { return nil }
            return GlucoseSourceInfo(description: nil, transmitterBattery: batteryLevel)

        case AppGroupCGM.pluginIdentifier:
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
}

struct GlucoseSourceInfo {
    let description: String?
    let transmitterBattery: Double?
}

// MARK: - CGM sensor state for the "CGM sensor state:" log line

/// What the last reading result said about the sensor. `nil` (no reading yet, `.noData`, or an error
/// that says nothing about the sensor, such as a network failure) leaves the previous value in place.
enum CGMSensorReading: Equatable {
    case ok
    case unreliable(String)
    case ended(String)
}

/// One sensor state as logged: a fixed lower_snake token, the driver's own name for the state
/// (lower_snake, "none" when the driver has none) and the sensor's start date when known.
struct CGMSensorState: Equatable {
    let token: String
    let detail: String
    let startedAt: Date?
}

extension KnownPlugins {
    /// Sources that expose no sensor state at all: no line is written for them.
    private static let cgmSourcesWithoutSensorState: Set<String> = [
        NightscoutRemoteCGM.pluginIdentifier,
        AppGroupCGM.pluginIdentifier,
        MockCGMManager.pluginIdentifier,
        MinimedPumpManager.pluginIdentifier,
        "DexShareClient" // ShareClientManager.pluginIdentifier; ShareClient is not imported here
    ]

    static func cgmSensorReading(from result: CGMReadingResult) -> CGMSensorReading? {
        switch result {
        case let .newData(samples):
            return samples.isEmpty ? nil : .ok
        case .unreliableData:
            return .unreliable("unreliable_data")
        case .noData:
            return nil
        case let .error(error):
            // Dexcom G5/G6/G7 report their sensor state through `latestReading`, read directly below.
            // Libre (LibreTransmitter) reports it only through these errors.
            guard let libreError = error as? LibreError else { return nil }
            switch libreError {
            case .expiredSensor:
                // The driver uses this for every state but ready/starting: expired, shut down, failed, not started.
                return .ended("expired_sensor")
            case .noValidSensorData:
                return .unreliable("no_valid_sensor_data")
            case .noCalibrationData:
                return .unreliable("no_calibration_data")
            case .invalidCalibrationData:
                return .unreliable("invalid_calibration_data")
            case .encryptedSensor:
                return .unreliable("encrypted_sensor")
            case .invalidAutoCalibrationCredentials:
                return .unreliable("invalid_auto_calibration_credentials")
            default:
                // checksumValidationError, noSensorData: a bad read, not a sensor state
                return nil
            }
        }
    }

    /// The current sensor state of `cgmManager`, or nil for a source that exposes none.
    /// Token set: no_sensor, connecting, warmup, ok, unreliable, signal_loss, grace_period, stopped,
    /// expired, failed, ended (expired or failed, the driver does not say which), unknown.
    static func cgmSensorState(_ cgmManager: CGMManager, lastReading: CGMSensorReading?) -> CGMSensorState? {
        if cgmSourcesWithoutSensorState.contains(cgmManager.pluginIdentifier) {
            return nil
        }

        // Dexcom G7 (and Stelo, ONE+): the driver's own lifecycle
        if let g7 = cgmManager as? G7CGMManager {
            let algorithmState = g7.latestReading?.algorithmState
            let reliable = algorithmState?.hasReliableGlucose ?? true
            let token: String
            switch g7.lifecycleState {
            case .searching,
                 .unpaired: token = "no_sensor"
            case .connecting: token = "connecting"
            case .warmup: token = "warmup"
            case .ok: token = reliable ? "ok" : "unreliable"
            case .gracePeriod: token = reliable ? "grace_period" : "unreliable"
            case .expired: token = "expired"
            case .failed: token = "failed"
            }
            return CGMSensorState(
                token: token,
                detail: algorithmState.map { logToken($0.description) } ?? "none",
                startedAt: g7.sensorActivatedAt
            )
        }

        // Dexcom G5/G6: the calibration state of the latest reading
        if let transmitterManager = cgmManager as? TransmitterManager {
            guard let reading = transmitterManager.latestReading else {
                return CGMSensorState(
                    token: transmitterManager.hasValidSensorSession ? "unknown" : "no_sensor",
                    detail: "none",
                    startedAt: nil
                )
            }
            let token: String
            if !reading.hasValidSensorSession {
                token = "no_sensor"
            } else {
                switch reading.state {
                case let .known(state):
                    switch state {
                    case .warmup: token = "warmup"
                    case .ok,
                         .needCalibration7,
                         .needCalibration14: token = "ok"
                    case .stopped: token = "stopped"
                    case .sensorFailure11,
                         .sensorFailure12,
                         .sessionFailure15,
                         .sessionFailure16,
                         .sessionFailure17: token = "failed"
                    default: token = "unreliable" // initial calibrations, calibration errors, questionMarks
                    }
                case .unknown:
                    token = "unknown"
                }
            }
            return CGMSensorState(
                token: token,
                detail: logToken(String(describing: reading.state)),
                startedAt: reading.sessionStartDate
            )
        }

        // Libre 3 (LibreLoop): the driver's own lifecycle
        if let libre3 = cgmManager as? LibreLoopCGMManager {
            let token: String
            var detail = "none"
            switch libre3.sensorLifecycle {
            case .noSensor: token = "no_sensor"
            case .initializing: token = "connecting"
            case .warmup: token = "warmup"
            case .pairingWarmup:
                token = "warmup"
                detail = "pairing_warmup"
            case .active:
                if case let .unreliable(reason) = lastReading {
                    token = "unreliable"
                    detail = reason
                } else {
                    token = "ok"
                }
            case .expired: token = "expired"
            case .signalLost: token = "signal_loss"
            case .failed: token = "failed"
            }
            return CGMSensorState(token: token, detail: detail, startedAt: libre3.state.activatedAt)
        }

        // Libre 1/2 (LibreTransmitter, direct or through a MiaoMiao/Bubble-type transmitter): no state is
        // published; the reading errors carry it, and warm-up is the driver's declared first hour.
        if let libre = cgmManager as? LibreTransmitterManagerV3 {
            let startedAt = libre.sensorInfoObservable.activatedAt
            let ageMinutes = startedAt.map { Date().timeIntervalSince($0) / 60 }
            let maxWearMinutes = Double(libre.sensorInfoObservable.sensorMaxMinutesWearTime)
            guard libre.hasValidSensorSession else {
                return CGMSensorState(token: "no_sensor", detail: "none", startedAt: startedAt)
            }
            switch lastReading {
            case let .ended(reason):
                let expired = maxWearMinutes > 0 && (ageMinutes ?? 0) >= maxWearMinutes
                return CGMSensorState(token: expired ? "expired" : "ended", detail: reason, startedAt: startedAt)
            case let .unreliable(reason):
                return CGMSensorState(token: "unreliable", detail: reason, startedAt: startedAt)
            case .ok:
                if let ageMinutes, ageMinutes < 60 {
                    return CGMSensorState(token: "warmup", detail: "first_hour", startedAt: startedAt)
                }
                return CGMSensorState(token: "ok", detail: "none", startedAt: startedAt)
            case nil:
                return CGMSensorState(token: "unknown", detail: "none", startedAt: startedAt)
            }
        }

        // Eversense: the transmitter's calibration phase
        if let eversense = cgmManager as? EversenseCGMManager {
            let phase = eversense.state.calibrationPhase
            let token: String
            switch phase {
            case .WARM_UP,
                 .INITIALIZATION: token = "warmup"
            case .DAILY_CALIBRATION: token = "ok"
            case .SUSPICIOUS,
                 .DROPOUT: token = "unreliable"
            case .UNKNOWN,
                 .DEBUG: token = "unknown"
            }
            return CGMSensorState(
                token: token,
                detail: logToken(String(describing: phase)),
                startedAt: eversense.state.activatedAt
            )
        }

        // Any other CGM plugin: LoopKit's generic status, plus the last reading
        let status = cgmManager.cgmManagerStatus
        let token: String
        var detail = "none"
        if !status.hasValidSensorSession {
            token = status.isInoperable ? "ended" : "no_sensor"
        } else if status.inSensorWarmup {
            token = "warmup"
        } else if status.isInoperable {
            token = "ended"
        } else {
            switch lastReading {
            case .ok: token = "ok"
            case let .unreliable(reason):
                token = "unreliable"
                detail = reason
            case let .ended(reason):
                token = "ended"
                detail = reason
            case nil: token = "unknown"
            }
        }
        return CGMSensorState(token: token, detail: detail, startedAt: sessionStart(cgmManager: cgmManager))
    }

    /// "temporarySensorIssue" -> "temporary_sensor_issue", "WARM_UP" -> "warm_up", ".unknown(19)" -> "unknown_19"
    static func logToken(_ raw: String) -> String {
        let hasLowercase = raw.contains { $0.isLowercase }
        var out = ""
        for character in raw {
            if character.isLetter || character.isNumber {
                if hasLowercase, character.isUppercase, !out.isEmpty, out.last != "_" {
                    out.append("_")
                }
                out.append(contentsOf: character.lowercased())
            } else if !out.isEmpty, out.last != "_" {
                out.append("_")
            }
        }
        while out.hasSuffix("_") {
            out.removeLast()
        }
        return out.isEmpty ? "none" : out
    }
}
