import Foundation
import UIKit

class HeartBeatManager {
    private let keyForcgmTransmitterDeviceAddress = "cgmTransmitterDeviceAddress"

    private let keyForcgmTransmitter_CBUUID_Service = "cgmTransmitter_CBUUID_Service"

    private let keycgmTransmitter_CBUUID_Receive = "cgmTransmitter_CBUUID_Receive"

    /// to be used as singleton, no instanstation from outside allowed - class to be accessed via shared
    static let shared = HeartBeatManager()

    /// - instance of bluetoothTransmitter that will connect to the CGM, with goal to achieve heartbeat mechanism,  nothing else
    /// - if nil then there's no heartbeat generated
    private var bluetoothTransmitter: BluetoothTransmitter?

    /// the delegate the current bluetoothTransmitter reports to
    private weak var heartbeatDelegate: AppGroupCGMHeartBeatDelegate?

    private var initialSetupDone = false

    /// to be used as singleton, no instanstation from outside allowed
    private init() {}

    /// verifies if local copy of cgmTransmitterDeviceAddress  is different than the one stored in shared User Defaults
    /// - parameters:
    ///     - sharedData : shared User Defaults
    public func checkCGMBluetoothTransmitter(
        sharedUserDefaults: UserDefaults,
        heartbeat: AppGroupCGMHeartBeatDelegate?
    ) -> String? {
        if !initialSetupDone {
            initialSetupDone = true

            // set to nil, this will force recreation of bluetooth transmitter at app startup
            UserDefaults.standard.cgmTransmitterDeviceAddress = nil
        }

        // (re)create the transmitter when the address changed, or when it would report to another delegate
        // than the one asking now. Otherwise keep the one we have: it is the heartbeat.
        if UserDefaults.standard.cgmTransmitterDeviceAddress != sharedUserDefaults
            .string(forKey: keyForcgmTransmitterDeviceAddress) || heartbeatDelegate !== heartbeat
        {
            // assign local copy of cgmTransmitterDeviceAddress to the value stored in sharedUserDefaults (possibly nil value)
            UserDefaults.standard.cgmTransmitterDeviceAddress = sharedUserDefaults
                .string(forKey: keyForcgmTransmitterDeviceAddress)

            // assign new bluetoothTransmitter. If return value is nil, and if it was not nil before, and if it was currently connected then it will disconnect automatically, because there's no other reference to it, hence deinit will be called
            bluetoothTransmitter = setupBluetoothTransmitter(sharedData: sharedUserDefaults, heartbeat: heartbeat)
            heartbeatDelegate = heartbeat
        }
        return bluetoothTransmitter?.deviceAddress
    }

    public func disconnectBluetoothTransmitter() {
        bluetoothTransmitter?.disconnect()
        UserDefaults.standard.cgmTransmitterDeviceAddress = nil
        bluetoothTransmitter = nil
        heartbeatDelegate = nil
    }

    private func setupBluetoothTransmitter(
        sharedData: UserDefaults,
        heartbeat: AppGroupCGMHeartBeatDelegate?
    ) -> BluetoothTransmitter? {
        // if sharedUserDefaults.cgmTransmitterDeviceAddress is not nil then, create a new bluetoothTranmsitter instance
        if let cgmTransmitterDeviceAddress = sharedData.string(forKey: keyForcgmTransmitterDeviceAddress) {
            // unwrap cgmTransmitter_CBUUID_Service and cgmTransmitter_CBUUID_Receive
            if let cgmTransmitter_CBUUID_Service = sharedData.string(forKey: keyForcgmTransmitter_CBUUID_Service),
               let cgmTransmitter_CBUUID_Receive = sharedData.string(forKey: keycgmTransmitter_CBUUID_Receive)
            {
                // a new cgm transmitter has been setup in xDrip4iOS
                // we will connect to the same transmitter here so it can be used as heartbeat
                let newBluetoothTransmitter = BluetoothTransmitter(
                    deviceAddress: cgmTransmitterDeviceAddress,
                    servicesCBUUID: cgmTransmitter_CBUUID_Service,
                    CBUUID_Receive: cgmTransmitter_CBUUID_Receive,
                    heartbeat: {
                        if let heartbeatAvailable = heartbeat {
                            var backGroundFetchBGTaskID: UIBackgroundTaskIdentifier?
                            backGroundFetchBGTaskID = UIApplication.shared
                                .beginBackgroundTask(withName: "heartbeat-manager-delay") {
                                    guard let bg = backGroundFetchBGTaskID else { return }
                                    UIApplication.shared.endBackgroundTask(bg)
                                    backGroundFetchBGTaskID = nil
                                }

                            // give xdrip a few seconds to read from sensor and put into shared data
                            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                                heartbeatAvailable.heartbeat()
                                if let backgroundTask = backGroundFetchBGTaskID {
                                    UIApplication.shared.endBackgroundTask(backgroundTask)
                                    backGroundFetchBGTaskID = .invalid
                                }
                            }
                        }
                    }
                )

                return newBluetoothTransmitter

            } else {
                // looks like a coding error, xdrip4iOS did set a value for cgmTransmitterDeviceAddress in sharedUserDefaults but did not set a value for cgmTransmitter_CBUUID_Service or cgmTransmitter_CBUUID_Receive

                return nil
            }
        }

        return nil
    }
}
