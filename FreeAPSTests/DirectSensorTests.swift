@testable import FreeAPS
import LoopKit
import XCTest

private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

private func atMinute(_ minutes: Double) -> Date { at(minutes * 60) }

private let secretName = "DX02qz"
private let secretCode = "7391"
private let sensor = DirectSensorConfiguration(sensorName: secretName, code: secretCode, activatedAt: at(-86400))

private func assertNoSecret(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertFalse(text.contains(secretName), "the name is printed", file: file, line: line)
    XCTAssertFalse(text.contains(secretCode), "the code is printed", file: file, line: line)
}

// MARK: - The watch's decisions

final class DirectSensorWatchMachineTests: XCTestCase {
    private typealias Machine = DirectSensorWatchMachine

    private static let usable = DirectSensorSavedState(
        read: .present,
        watchSlot: true,
        hasSensorName: true,
        hasSharedKey: true,
        hasAuthFailure: false
    )

    private var state = DirectSensorWatchState()

    override func setUp() {
        super.setUp()
        state = DirectSensorWatchState()
    }

    private func send(_ event: DirectSensorWatchEvent) -> [DirectSensorWatchEffect] {
        Machine.reduce(&state, event)
    }

    @discardableResult private func on(
        _ seq: Int,
        switchedOn: Bool = false,
        sameAsStored: Bool = false,
        sameAsRefused: Bool = false,
        built: Bool = false,
        front: Bool = true
    ) -> [DirectSensorWatchEffect] {
        send(.command(
            seq: seq,
            enabled: true,
            switchedOn: switchedOn,
            sameAsStored: sameAsStored,
            sameAsRefused: sameAsRefused,
            built: built,
            front: front
        ))
    }

    @discardableResult private func off(_ seq: Int, built: Bool = true) -> [DirectSensorWatchEffect] {
        send(.command(
            seq: seq,
            enabled: false,
            switchedOn: false,
            sameAsStored: false,
            sameAsRefused: false,
            built: built,
            front: true
        ))
    }

    private func tryAgain(
        hasConfiguration: Bool = true,
        built: Bool = true,
        front: Bool = true
    ) -> [DirectSensorWatchEffect] {
        send(.tryAgain(hasConfiguration: hasConfiguration, built: built, front: front))
    }

    /// the sensor's own refusal
    @discardableResult private func refuse(code: Int = 2) -> [DirectSensorWatchEffect] {
        send(.kit(.verdict(auth: 2, bond: code), at: at(1)))
    }

    private func cameToFront(
        _ saved: DirectSensorSavedState = .absent,
        hasConfiguration: Bool = true,
        built: Bool = false,
        parked: Bool = false
    ) -> [DirectSensorWatchEffect] {
        send(.cameToFront(saved: saved, hasConfiguration: hasConfiguration, built: built, parked: parked, at: at(60)))
    }

    private func status(searching: Bool = true, now: Date = start) -> DirectSensorStatus {
        Machine.status(state, searching: searching, events: [], now: now)
    }

    func testStaleCommandIsIgnored() {
        on(10)
        let before = state
        XCTAssertEqual(off(9), [])
        XCTAssertEqual(state, before)
    }

    func testResendOfTheSameSeqDoesNothing() {
        on(10)
        let before = state
        XCTAssertEqual(on(10), [])
        XCTAssertEqual(state, before)
    }

    func testFirstOnInFrontBuilds() {
        XCTAssertEqual(
            on(10),
            [.clearRefusedSensor, .storeConfiguration, .deleteManagerState, .clearReadings, .build, .tellPhone]
        )
        XCTAssertEqual(state.mode, .on)
        XCTAssertEqual(state.seq, 10)
    }

    func testFirstOnInBackgroundWaitsForTheFront() {
        let effects = on(10, front: false)
        XCTAssertFalse(effects.contains(.build))
        XCTAssertTrue(effects.contains(.storeConfiguration))
        XCTAssertEqual(status(searching: false).state, .waitingToPair)
        XCTAssertEqual(cameToFront(), [.deleteManagerState, .build])
    }

    func testSameConfigurationWhileOnDoesNotAdopt() {
        on(10)
        XCTAssertEqual(on(11, sameAsStored: true, built: true), [.tellPhone])
        XCTAssertEqual(state.seq, 11)
        XCTAssertEqual(state.mode, .on)
    }

    func testAnotherSensorAdoptsInPlace() {
        on(10)
        _ = send(.live(sensorTime: at(1), at: at(2)))
        let effects = on(11, built: true)
        XCTAssertTrue(effects.contains(.adopt))
        XCTAssertFalse(effects.contains(.build))
        XCTAssertTrue(effects.contains(.clearReadings))
        // the reading was the other sensor's
        XCTAssertEqual(status(now: at(3)).state, .searching)
    }

    func testOffParksAndDeletesSecrets() {
        on(10)
        XCTAssertEqual(off(11), [.park, .deleteConfiguration, .deleteManagerState, .clearReadings, .tellPhone])
        XCTAssertEqual(state.mode, .off)
    }

    func testOffDoesNotForgetRefusals() {
        on(10)
        refuse()
        let effects = off(11)
        XCTAssertEqual(state.rejections, 1)
        XCTAssertFalse(effects.contains(.clearRefusedSensor))
        XCTAssertNil(state.stop)
    }

    func testVerdictRefusalStopsWithItsCode() {
        on(10)
        XCTAssertEqual(
            send(.kit(.verdict(auth: 2, bond: 2), at: at(5))),
            [.park, .deleteManagerState, .markRefusedSensor, .tellPhone]
        )
        XCTAssertEqual(state.rejections, 1)
        XCTAssertEqual(state.mode, .stopped)
        XCTAssertEqual(state.stop, .refused)
        XCTAssertEqual(state.refusalCode, 2)
        XCTAssertEqual(state.stoppedAt, at(5))
    }

    func testAnAcceptingVerdictIsNoStop() {
        on(10)
        XCTAssertEqual(send(.kit(.verdict(auth: 1, bond: 1), at: at(5))), [])
        XCTAssertEqual(state.mode, .on)
    }

    /// Only the sensor's verdict is a refusal it counts itself.
    func testTheOtherSignalsStopWithoutCounting() {
        let signals: [(DirectSensorWatchEvent, DirectSensorStatus.Stop)] = [
            (.authFailureInState(at: at(1)), .refused),
            (.refusalAlert(pairingUnfinished: false, at: at(1)), .refused),
            (.refusalAlert(pairingUnfinished: true, at: at(1)), .pairingUnfinished),
            (.kit(.pairingUnfinished, at: at(1)), .pairingUnfinished),
            (.kit(.keyDropped, at: at(1)), .keyNotAccepted)
        ]
        for (signal, stop) in signals {
            state = DirectSensorWatchState()
            on(10)
            XCTAssertEqual(send(signal), [.park, .deleteManagerState, .tellPhone])
            XCTAssertEqual(state.mode, .stopped)
            XCTAssertEqual(state.stop, stop)
            XCTAssertEqual(state.rejections, 0)
        }
    }

    func testSystemDeclineIsNotARefusal() {
        on(10)
        XCTAssertEqual(send(.kit(.systemDeclined, at: at(1))), [])
        XCTAssertEqual(state.mode, .on)
    }

    func testThreeLinksWithoutAnswerStopBeforePairing() {
        on(10)
        XCTAssertEqual(send(.kit(.lodged, at: at(0))), [])
        for link in [1.0, 300] {
            XCTAssertEqual(send(.kit(.linkUp, at: at(link))), [])
            XCTAssertEqual(send(.kit(.lodged, at: at(link + 35))), [])
        }
        // the third has its chance: the stop comes once it is over
        XCTAssertEqual(send(.kit(.linkUp, at: at(600))), [])
        XCTAssertEqual(state.mode, .on)
        XCTAssertTrue(send(.kit(.lodged, at: at(635))).contains(.park))
        XCTAssertEqual(state.stop, .noAnswer)
        XCTAssertEqual(state.rejections, 0)
    }

    func testAnAnswerOnTheThirdLinkIsNoStop() {
        on(10)
        for link in [1.0, 300, 600] { _ = send(.kit(.linkUp, at: at(link))) }
        XCTAssertEqual(state.linkUpsWithoutAnswer, 2)
        XCTAssertEqual(send(.kit(.authenticated, at: at(601))), [.tellPhone])
        XCTAssertEqual(send(.kit(.lodged, at: at(635))), [])
        XCTAssertEqual(state.mode, .on)
        XCTAssertEqual(state.linkUpsWithoutAnswer, 0)
    }

    func testLeavingTheFrontParksAnUnfinishedPairing() {
        on(10)
        _ = send(.kit(.linkUp, at: at(1)))
        XCTAssertEqual(send(.leftFront(hasKey: false)), [.park, .tellPhone])
        XCTAssertEqual(state.mode, .on)
        XCTAssertEqual(status(searching: false).state, .waitingToPair)
        XCTAssertEqual(Machine.kick(mode: state.mode, built: true, parked: true), .stopScan)
        XCTAssertEqual(cameToFront(built: true, parked: true), [.adopt])
        // the link was cut here, not left without an answer
        XCTAssertEqual(send(.kit(.lodged, at: at(90))), [])
        XCTAssertEqual(state.linkUpsWithoutAnswer, 0)
    }

    func testLeavingTheFrontKeepsAFinishedPairing() {
        XCTAssertEqual(send(.leftFront(hasKey: false)), [])
        on(10)
        XCTAssertEqual(send(.leftFront(hasKey: true)), [])
        _ = send(.kit(.authenticated, at: at(1)))
        XCTAssertEqual(send(.leftFront(hasKey: false)), [])
        XCTAssertEqual(state.mode, .on)
    }

    /// the driver drops the key first and says why right after
    func testAnUnfinishedPairingNamesTheKeyDropBeforeIt() {
        on(10)
        _ = send(.kit(.keyDropped, at: at(1)))
        XCTAssertEqual(send(.kit(.pairingUnfinished, at: at(1))), [.tellPhone])
        XCTAssertEqual(state.stop, .pairingUnfinished)

        state = DirectSensorWatchState()
        on(10)
        _ = send(.kit(.verdict(auth: 2, bond: 2), at: at(1)))
        XCTAssertEqual(send(.kit(.pairingUnfinished, at: at(1))), [])
        XCTAssertEqual(state.stop, .refused)
    }

    func testOnlyAReadingOfTheSensorOfNowCounts() {
        XCTAssertTrue(Machine.isCurrent(readingOf: "DX02aa", reading: "DX02aa"))
        XCTAssertFalse(Machine.isCurrent(readingOf: "DX02aa", reading: "DX02bb"))
        XCTAssertFalse(Machine.isCurrent(readingOf: "DX02aa", reading: nil))
        XCTAssertFalse(Machine.isCurrent(readingOf: nil, reading: nil))
    }

    func testEveryLiveReadingIsNewsForThePhone() {
        on(10)
        _ = send(.live(sensorTime: at(1), at: at(2)))
        let told = status(now: at(2))
        XCTAssertTrue(told.isNews(after: nil))
        XCTAssertFalse(status(now: at(200)).isNews(after: told))
        _ = send(.live(sensorTime: at(301), at: at(302)))
        XCTAssertEqual(status(now: at(302)).state, told.state)
        XCTAssertTrue(status(now: at(302)).isNews(after: told))
    }

    /// A value at the sensor's limit, or one only to be shown, is a live reading but not a usable one.
    func testOnlyAUsableReadingMovesTheUsableTime() {
        on(10)
        _ = send(.live(sensorTime: at(1), at: at(2)))
        _ = send(.live(sensorTime: at(301), isUsable: false, at: at(302)))
        XCTAssertEqual(status(now: at(302)).lastLiveAt, at(301))
        XCTAssertEqual(status(now: at(302)).lastUsableAt, at(1))
        XCTAssertEqual(status(now: at(302)).state, .connected)

        func reading(_ range: DirectSensorReading.Range, displayOnly: Bool = false) -> DirectSensorReading {
            DirectSensorReading(date: at(1), mgdl: 100, trend: nil, range: range, displayOnly: displayOnly)
        }
        XCTAssertTrue(reading(.inRange).isUsable)
        XCTAssertFalse(reading(.inRange, displayOnly: true).isUsable)
        XCTAssertFalse(reading(.belowRange).isUsable)
        XCTAssertFalse(reading(.aboveRange).isUsable)
    }

    func testLinkUpsAfterPairingNeverStop() {
        on(10)
        XCTAssertEqual(send(.kit(.authenticated, at: at(1))), [.tellPhone])
        for _ in 0 ..< 10 {
            XCTAssertEqual(send(.kit(.linkUp, at: at(300))), [])
        }
        XCTAssertEqual(state.mode, .on)
    }

    func testOnWithTheSameConfigurationStaysStopped() {
        on(10)
        _ = send(.kit(.keyDropped, at: at(1)))
        XCTAssertEqual(on(11, sameAsStored: true, sameAsRefused: true, built: true), [.tellPhone])
        XCTAssertEqual(state.mode, .stopped)
        XCTAssertEqual(state.stop, .keyNotAccepted)
        XCTAssertEqual(state.seq, 11)
    }

    func testOffThenOnStartsAgain() {
        on(10)
        for seq in stride(from: 11, to: 21, by: 2) {
            refuse()
            off(seq)
            XCTAssertTrue(on(seq + 1, sameAsRefused: true, built: true).contains(.adopt))
            XCTAssertEqual(state.mode, .on)
            XCTAssertNil(state.stop)
        }
        XCTAssertEqual(state.rejections, 5)
    }

    /// The "off" before it can come late or never.
    func testAnOnByTheUserStartsAStoppedReaderAgain() {
        on(10)
        refuse()
        let effects = on(11, switchedOn: true, sameAsStored: true, sameAsRefused: true, built: true)
        XCTAssertEqual(effects, [.storeConfiguration, .deleteManagerState, .adopt, .tellPhone])
        XCTAssertEqual(state.mode, .on)
        XCTAssertEqual(state.rejections, 1)
        // a reading one keeps its key
        XCTAssertEqual(on(12, switchedOn: true, sameAsStored: true, built: true), [.tellPhone])
    }

    func testNothingButTheUserStartsARefusedReaderAgain() {
        on(10)
        refuse()
        let stopped = state
        XCTAssertEqual(on(10, sameAsStored: true, sameAsRefused: true, built: true), [])
        for seq in 11 ... 14 {
            XCTAssertEqual(on(seq, sameAsStored: true, sameAsRefused: true, built: true), [.tellPhone])
        }
        for saved in [DirectSensorSavedState.absent, .unreadable, Self.usable] {
            XCTAssertEqual(launched(saved), [])
            XCTAssertEqual(cameToFront(saved), [])
        }
        XCTAssertEqual(cameToFront(built: true, parked: true), [])
        XCTAssertEqual(Machine.kick(mode: state.mode, built: true, parked: true), .stopScan)
        state.seq = stopped.seq
        XCTAssertEqual(state, stopped)
    }

    func testTryAgainStartsTheStoredConfiguration() {
        let stops: [DirectSensorWatchEvent] = [
            .kit(.verdict(auth: 2, bond: 2), at: at(1)),
            .authFailureInState(at: at(1)),
            .refusalAlert(pairingUnfinished: true, at: at(1)),
            .kit(.keyDropped, at: at(1))
        ]
        for stop in stops {
            state = DirectSensorWatchState()
            on(10)
            _ = send(.live(sensorTime: at(0), at: at(0)))
            _ = send(stop)
            XCTAssertTrue(status(searching: false).canTryAgain)
            XCTAssertEqual(tryAgain(), [.deleteManagerState, .adopt, .tellPhone])
            XCTAssertEqual(state.mode, .on)
            XCTAssertNil(state.stop)
            XCTAssertNil(state.refusalCode)
            XCTAssertNil(state.stoppedAt)
            XCTAssertEqual(status().state, .searching)
            // the sensor's last reading is still its last
            XCTAssertEqual(state.lastUsableAt, at(0))
        }
    }

    func testTryAgainBuildsWithoutAManagerAndWaitsForTheFront() {
        on(10)
        refuse()
        let stopped = state
        XCTAssertEqual(tryAgain(built: false), [.deleteManagerState, .build, .tellPhone])
        state = stopped
        XCTAssertEqual(tryAgain(front: false), [.deleteManagerState, .park, .tellPhone])
        XCTAssertEqual(cameToFront(built: true, parked: true), [.adopt])
    }

    func testTryAgainNeedsAStopItCanUndo() {
        XCTAssertEqual(tryAgain(), [])
        on(10)
        XCTAssertEqual(tryAgain(), [])
        XCTAssertFalse(status().canTryAgain)
        _ = send(.sensorForgotten(at: at(1)))
        XCTAssertEqual(tryAgain(), [])
        XCTAssertFalse(status().canTryAgain)

        state = DirectSensorWatchState()
        on(10)
        refuse()
        XCTAssertEqual(tryAgain(hasConfiguration: false), [])
        XCTAssertEqual(state.mode, .stopped)

        state = DirectSensorWatchState()
        on(10)
        var phones = Self.usable
        phones.watchSlot = false
        _ = launched(phones)
        XCTAssertEqual(tryAgain(), [])
        XCTAssertFalse(status().canTryAgain)
    }

    func testTheFrontStartsAgainWhatIsNoRefusal() {
        let links: [DirectSensorWatchEvent] = [.kit(.linkUp, at: at(1)), .kit(.lodged, at: at(36))]
        let stops: [[DirectSensorWatchEvent]] = [
            [.refusalAlert(pairingUnfinished: true, at: at(1))],
            [.kit(.authenticated, at: at(1)), .kit(.keyDropped, at: at(2))],
            links + links + links
        ]
        for stop in stops {
            state = DirectSensorWatchState()
            on(10)
            stop.forEach { _ = send($0) }
            XCTAssertEqual(state.mode, .stopped)
            // not at a launch, which can be in the background
            XCTAssertEqual(launched(.absent), [])
            XCTAssertEqual(cameToFront(hasConfiguration: false, built: true, parked: true), [])
            XCTAssertEqual(state.mode, .stopped)
            XCTAssertEqual(cameToFront(built: true, parked: true), [.deleteManagerState, .adopt, .tellPhone])
            XCTAssertEqual(state.mode, .on)
            XCTAssertEqual(state.linkUpsWithoutAnswer, 0)
        }
    }

    func testAKeyDropWithoutAPairingBeforeItWaitsForTheUser() {
        on(10)
        _ = send(.kit(.keyDropped, at: at(1)))
        XCTAssertEqual(cameToFront(built: true, parked: true), [])
        XCTAssertEqual(state.stop, .keyNotAccepted)
        XCTAssertTrue(tryAgain().contains(.adopt))
    }

    func testTheThirdRefusalInARowIsExplained() {
        on(10)
        for refusal in 1 ... 5 {
            refuse()
            XCTAssertEqual(status().refusals, refusal)
            XCTAssertEqual(status().advice != nil, refusal >= 3)
            XCTAssertEqual(status().advice?.contains("One more refusal"), refusal < 3 ? nil : refusal == 3)
            // still no ban
            XCTAssertTrue(tryAgain().contains(.adopt))
            XCTAssertNil(status().advice)
        }
        _ = send(.live(sensorTime: at(2), at: at(3)))
        refuse()
        XCTAssertEqual(status().refusals, 1)
        XCTAssertNil(status().advice)
    }

    func testANewActivationDateIsTheSameSensor() {
        var moved = sensor
        moved.activatedAt = sensor.activatedAt?.addingTimeInterval(2)
        XCTAssertTrue(moved.isSameSensor(as: sensor))
    }

    func testTwoSignalsOfOneRefusalCountOnce() {
        on(10)
        _ = send(.kit(.verdict(auth: 2, bond: 1), at: at(1)))
        XCTAssertEqual(send(.authFailureInState(at: at(2))), [])
        XCTAssertEqual(state.rejections, 1)
        XCTAssertEqual(state.refusalCode, 1)

        state = DirectSensorWatchState()
        on(10)
        _ = send(.authFailureInState(at: at(1)))
        XCTAssertNil(state.refusalCode)
        XCTAssertEqual(state.rejections, 0)
        XCTAssertEqual(send(.kit(.verdict(auth: 2, bond: 1), at: at(2))), [.markRefusedSensor, .tellPhone])
        XCTAssertEqual(send(.kit(.verdict(auth: 2, bond: 1), at: at(2))), [])
        XCTAssertEqual(state.rejections, 1)
        XCTAssertEqual(state.refusalCode, 1)
        XCTAssertEqual(state.stoppedAt, at(1))
    }

    func testNoAppKeyVerdictIsAKeyDrop() {
        XCTAssertEqual(DirectSensorKitLog.classify("Challenge: verdict auth=2 bond=3"), .keyDropped)
        on(10)
        _ = send(.kit(.keyDropped, at: at(1)))
        XCTAssertEqual(state.stop, .keyNotAccepted)
        XCTAssertNil(state.refusalCode)
    }

    func testALiveReadingClearsTheRefusalCount() {
        on(10)
        refuse()
        off(11)
        on(12, sameAsRefused: true)
        XCTAssertEqual(send(.live(sensorTime: at(2), at: at(3))), [.clearRefusedSensor])
        XCTAssertEqual(state.rejections, 0)
        refuse()
        XCTAssertEqual(state.rejections, 1)
    }

    func testALateReadingDoesNotReopenAStop() {
        on(10)
        _ = send(.kit(.keyDropped, at: at(1)))
        XCTAssertEqual(send(.live(sensorTime: at(0), at: at(2))), [])
        XCTAssertEqual(state.mode, .stopped)
        XCTAssertNil(state.lastLiveAt)
    }

    func testAnotherSensorClearsTheRefusalCount() {
        on(10)
        refuse()
        let effects = on(11, built: true)
        XCTAssertTrue(effects.contains(.clearRefusedSensor))
        XCTAssertTrue(effects.contains(.adopt))
        XCTAssertEqual(state.rejections, 0)
        XCTAssertEqual(state.mode, .on)
    }

    // MARK: Launch and front

    private func launched(_ saved: DirectSensorSavedState) -> [DirectSensorWatchEffect] {
        send(.launched(saved: saved, hasConfiguration: true, at: at(30)))
    }

    func testLaunchRestoresOnlyAWatchSlotState() {
        on(10)
        XCTAssertEqual(launched(Self.usable), [.restore])
        XCTAssertEqual(state.mode, .on)

        var phones = Self.usable
        phones.watchSlot = false
        XCTAssertEqual(launched(phones), [.deleteManagerState, .tellPhone])
        XCTAssertEqual(state.stop, .stateInvalid)
        XCTAssertEqual(state.rejections, 0)
    }

    func testLaunchWithoutAKeyWaitsForTheFront() {
        on(10)
        var keyless = Self.usable
        keyless.hasSharedKey = false
        XCTAssertEqual(launched(keyless), [])
        XCTAssertEqual(cameToFront(keyless), [.restore])
    }

    func testARecordedFailureStops() {
        var failed = Self.usable
        failed.hasAuthFailure = true
        for front in [false, true] {
            state = DirectSensorWatchState()
            on(10)
            let effects = front ? cameToFront(failed) : launched(failed)
            XCTAssertTrue(effects.contains(.deleteManagerState))
            XCTAssertFalse(effects.contains(.restore))
            XCTAssertEqual(state.stop, .refused)
            // no verdict was seen
            XCTAssertEqual(state.rejections, 0)
        }
    }

    func testLaunchWithANamelessStateBuildsNothing() {
        on(10)
        var nameless = Self.usable
        nameless.hasSensorName = false
        XCTAssertEqual(launched(nameless), [.deleteManagerState])
        XCTAssertEqual(state.mode, .on)
    }

    func testUnreadableKeychainChangesNothing() {
        on(10)
        let before = state
        XCTAssertEqual(launched(.unreadable), [])
        XCTAssertEqual(cameToFront(.unreadable), [])
        XCTAssertEqual(state, before)
    }

    func testFrontPrefersTheSavedState() {
        on(10)
        XCTAssertEqual(cameToFront(Self.usable), [.restore])
        XCTAssertEqual(cameToFront(.absent), [.deleteManagerState, .build])
        XCTAssertEqual(cameToFront(.absent, hasConfiguration: false), [])
        XCTAssertEqual(cameToFront(built: true), [])
    }

    func testSensorChangeInTheBackgroundParksThenAdoptsInFront() {
        on(10)
        let effects = on(11, built: true, front: false)
        XCTAssertTrue(effects.contains(.park))
        XCTAssertFalse(effects.contains(.adopt))
        XCTAssertEqual(cameToFront(built: true, parked: true), [.adopt])
    }

    func testSavedStateFacts() {
        let full: [String: Any] = [
            "configuredByAnotherController": true,
            "displayType": 3,
            "sensorID": secretName,
            "sharedKey": Data([1, 2])
        ]
        XCTAssertEqual(DirectSensorSavedState.facts(of: full), Self.usable)

        var expected = Self.usable
        expected.hasSharedKey = false
        XCTAssertEqual(DirectSensorSavedState.facts(of: full.filter { $0.key != "sharedKey" }), expected)

        expected = Self.usable
        expected.hasSensorName = false
        XCTAssertEqual(DirectSensorSavedState.facts(of: full.filter { $0.key != "sensorID" }), expected)

        expected = Self.usable
        expected.hasAuthFailure = true
        XCTAssertEqual(
            DirectSensorSavedState.facts(of: full.merging(["lastAuthenticationFailure": "x"]) { $1 }),
            expected
        )

        expected = Self.usable
        expected.watchSlot = false
        XCTAssertEqual(DirectSensorSavedState.facts(of: full.merging(["displayType": 2]) { $1 }), expected)
        XCTAssertEqual(
            DirectSensorSavedState.facts(of: full.filter { $0.key != "configuredByAnotherController" }),
            expected
        )
    }

    func testLaunchBuildsNothingWhenOffOrStopped() {
        XCTAssertEqual(launched(Self.usable), [])
        on(10)
        _ = send(.kit(.keyDropped, at: at(1)))
        XCTAssertEqual(launched(Self.usable), [])
        XCTAssertEqual(cameToFront(Self.usable), [])
    }

    func testForgottenSensorParksAndWaits() {
        on(10)
        XCTAssertEqual(
            send(.sensorForgotten(at: at(5))),
            [.park, .deleteManagerState, .tellPhone]
        )
        XCTAssertEqual(status(searching: false).state, .sensorEnded)
        XCTAssertEqual(launched(Self.usable), [])
        XCTAssertEqual(cameToFront(built: true, parked: true), [])
        // the phone still has the ended one
        XCTAssertEqual(on(11, sameAsStored: true, built: true), [.tellPhone])
        XCTAssertEqual(status(searching: false).state, .sensorEnded)
        // the phone's next sensor
        XCTAssertTrue(on(12, built: true).contains(.adopt))
        XCTAssertNil(state.sensorEndedAt)
    }

    func testKitEventsWhileOffChangeNothing() {
        let before = state
        let events: [DirectSensorWatchEvent] = [
            .kit(.linkUp, at: at(1)),
            .kit(.lodged, at: at(1)),
            .kit(.keyDropped, at: at(1)),
            .kit(.pairingUnfinished, at: at(1)),
            .leftFront(hasKey: false),
            .kit(.verdict(auth: 2, bond: 2), at: at(1)),
            .kit(.authenticated, at: at(1)),
            .authFailureInState(at: at(1)),
            .refusalAlert(pairingUnfinished: true, at: at(1)),
            .live(sensorTime: at(1), at: at(1)),
            .sensorForgotten(at: at(1))
        ]
        for event in events {
            XCTAssertEqual(send(event), [])
        }
        XCTAssertEqual(state, before)
    }

    func testStatusStates() {
        XCTAssertEqual(status(searching: false).state, .off)
        on(10)
        XCTAssertEqual(status(searching: false).state, .waitingToPair)
        XCTAssertEqual(status().state, .searching)
        _ = send(.kit(.authenticated, at: at(1)))
        XCTAssertEqual(status(now: at(2)).state, .searching)
        _ = send(.live(sensorTime: at(1), at: at(2)))
        XCTAssertEqual(status(now: atMinute(11)).state, .connected)
        XCTAssertEqual(status(now: atMinute(12)).state, .signalLoss)
        XCTAssertEqual(status(now: at(3)).aged(now: atMinute(12)).state, .signalLoss)
        XCTAssertEqual(status(now: at(3)).aged(now: atMinute(5)).state, .connected)
        _ = send(.kit(.keyDropped, at: at(4)))
        XCTAssertEqual(status(searching: false).state, .stopped)
    }

    func testKickDoesNothingUnlessReading() {
        XCTAssertEqual(Machine.kick(mode: .on, built: false, parked: false), .nothing)
        XCTAssertEqual(Machine.kick(mode: .on, built: true, parked: true), .stopScan)
        XCTAssertEqual(Machine.kick(mode: .off, built: true, parked: true), .stopScan)
        XCTAssertEqual(Machine.kick(mode: .stopped, built: true, parked: false), .stopScan)
        XCTAssertEqual(Machine.kick(mode: .on, built: true, parked: false), .fetch)
    }

    func testAnEmptyDeliveryIsBackfill() {
        XCTAssertFalse(Machine.isLive(firstIsBackfill: nil))
        XCTAssertTrue(Machine.isLive(firstIsBackfill: false))
        XCTAssertFalse(Machine.isLive(firstIsBackfill: true))
    }

    func testTheWatchStateRoundTrips() throws {
        on(10)
        _ = send(.kit(.verdict(auth: 2, bond: 2), at: at(5)))
        let decoded = try JSONDecoder().decode(DirectSensorWatchState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(decoded, state)
        XCTAssertEqual(decoded.rejections, 1)
    }

    /// The state of a build that gave a sensor up after two stops.
    func testAnOldGivenUpSensorCanBeTriedAgain() throws {
        let json = #"{"seq":14,"mode":"stopped","stop":"refusedRepeatedly","stoppedAt":800000000,"# +
            #""linkUpsWithoutAnswer":0,"refusals":2}"#
        state = try JSONDecoder().decode(DirectSensorWatchState.self, from: Data(json.utf8))
        XCTAssertEqual(state.seq, 14)
        XCTAssertEqual(state.mode, .stopped)
        XCTAssertEqual(state.stop, .refused)
        XCTAssertEqual(state.stoppedAt, start)
        XCTAssertEqual(state.rejections, 0)
        XCTAssertNil(status().advice)
        XCTAssertEqual(cameToFront(), [])
        XCTAssertEqual(tryAgain(built: false), [.deleteManagerState, .build, .tellPhone])
    }

    func testAnUnknownStopKeepsTheRestOfTheState() throws {
        let json = #"{"seq":14,"mode":"stopped","stop":"somethingNew"}"#
        state = try JSONDecoder().decode(DirectSensorWatchState.self, from: Data(json.utf8))
        XCTAssertEqual(state.seq, 14)
        XCTAssertEqual(state.mode, .stopped)
        XCTAssertNil(state.stop)
        XCTAssertEqual(cameToFront(), [])
        XCTAssertTrue(status().canTryAgain)
        XCTAssertTrue(tryAgain().contains(.adopt))
    }
}

// MARK: - Log lines and messages

final class DirectSensorMessageTests: XCTestCase {
    func testClassifiesTheVerdictLine() {
        let classify = DirectSensorKitLog.classify
        XCTAssertEqual(classify("Challenge: verdict auth=2 bond=2"), .verdict(auth: 2, bond: 2))
        XCTAssertEqual(
            classify("Challenge: verdict auth=2 bond=1 [queued 2026-12-24 10:00:00 +0000, 3.0 s earlier]"),
            .verdict(auth: 2, bond: 1)
        )
        XCTAssertEqual(classify("Challenge: verdict auth=1 bond=1"), .verdict(auth: 1, bond: 1))
        XCTAssertEqual(classify("Challenge: verdict auth=2 bond=3"), .keyDropped)
        XCTAssertNil(classify("Challenge: the sensor's answer verified"))
    }

    func testClassifiesTheArmLines() {
        let classify = DirectSensorKitLog.classify
        XCTAssertEqual(classify("[g7-watch] link up DX02ab 12 s after the lodge · pid 1"), .linkUp)
        XCTAssertEqual(classify("[g7-watch] lodged — hold over · the app may suspend"), .lodged)
        XCTAssertEqual(
            classify("[g7-watch] REFUSED 0.10 s after the lodge (CBErrorDomain#1) — lodging again in 30 s"),
            .systemDeclined
        )
        XCTAssertEqual(
            classify("RESTORED by the system — relaunched for Bluetooth with 1 peripheral(s): DX02ab state=2"),
            .restoredBySystem
        )
        XCTAssertEqual(
            classify("The saved sensor key is no longer accepted; the next connection will pair again."),
            .keyDropped
        )
        XCTAssertEqual(
            classify(
                "The last pairing did not finish (its Bluetooth bond was never confirmed); " +
                    "the next connection pairs again, with the app open"
            ),
            .pairingUnfinished
        )
        XCTAssertEqual(classify("Authenticated with the sensor directly (authenticity: genuine)."), .authenticated)
        XCTAssertEqual(classify("Already authenticated and bonded"), .authenticated)
    }

    func testUnknownLinesAreDropped() {
        XCTAssertNil(DirectSensorKitLog.classify("Sensor didRead G7GlucoseMessage(glucose: 123)"))
        XCTAssertNil(DirectSensorKitLog.classify("control 4e00d5070000"))
        XCTAssertNil(DirectSensorKitLog.classify("Authenticating with the saved key"))
        XCTAssertNil(DirectSensorKitLog.classify("[g7-watch] no pairing code for DX02ab — not lodging"))
    }

    private func roundTrip(_ command: DirectSensorCommand) throws -> DirectSensorCommand? {
        DirectSensorCommand.decoded(fromMessage: try XCTUnwrap(command.message()))
    }

    private func json(_ message: [String: Any]?, _ key: String) throws -> [String: Any] {
        let data = try XCTUnwrap(message?[key] as? Data)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testCommandRoundTrip() throws {
        let on = DirectSensorCommand.on(seq: 12, sensor)
        XCTAssertEqual(try roundTrip(on), on)
        let off = DirectSensorCommand.off(seq: 13)
        XCTAssertEqual(try roundTrip(off), off)
        XCTAssertNil(DirectSensorCommand.decoded(fromMessage: ["directSensor": "x"]))
    }

    func testOffCarriesNoConfiguration() throws {
        var off = DirectSensorCommand.off(seq: 13)
        off.configuration = sensor
        XCTAssertNil(try roundTrip(off)?.configuration)
        XCTAssertEqual(try Set(json(off.message(), DirectSensorCommand.transferKey).keys), ["version", "seq", "enabled"])
    }

    func testACommandIsNeverInferred() {
        func decoded(_ json: String) -> DirectSensorCommand? {
            DirectSensorCommand.decoded(fromMessage: [DirectSensorCommand.transferKey: Data(json.utf8)])
        }
        XCTAssertNil(decoded(#"{"seq":5}"#))
        XCTAssertNil(decoded(#"{"seq":5,"enabled":true}"#))
        XCTAssertEqual(decoded(#"{"seq":5,"enabled":false,"later":1}"#), .off(seq: 5))
    }

    func testStatusQueryCarriesNoSecret() throws {
        let query = DirectSensorCommand.statusQuery(seq: 5)
        XCTAssertEqual(
            try Set(json(query.message(), DirectSensorCommand.transferKey).keys),
            ["version", "seq", "query", "enabled"]
        )
        XCTAssertEqual(try roundTrip(query), query)
    }

    func testSecretsAreRedacted() {
        func check<T>(_ value: T, line: UInt = #line) {
            var dumped = ""
            dump(value, to: &dumped)
            assertNoSecret("\(value)", line: line)
            assertNoSecret(String(reflecting: value), line: line)
            assertNoSecret(dumped, line: line)
        }
        check(sensor)
        check(DirectSensorCommand.on(seq: 1, sensor))
        check(DirectSensorExport(sensorName: secretName, code: secretCode, activatedAt: start))
        check(DirectSensorPhoneRules.decision(
            enabled: true,
            isSupported: true,
            sensorName: secretName,
            code: secretCode,
            activatedAt: nil
        ))
        check(Optional(sensor))
        check([sensor])
    }

    private let fullStatus = DirectSensorStatus(
        seq: 7,
        state: .stopped,
        stop: .refused,
        refusalCode: 2,
        stoppedAt: at(1),
        pairedAt: at(2),
        lastLiveAt: at(3),
        lastUsableAt: at(3),
        events: [DirectSensorEventLine(.verdictRefused, detail: 2, at: at(1))]
    )

    func testStatusRoundTrip() throws {
        XCTAssertEqual(DirectSensorStatus.decoded(fromMessage: try XCTUnwrap(fullStatus.message())), fullStatus)
        XCTAssertEqual(fullStatus.events?.first?.code, "verdictRefused:2")
        XCTAssertTrue(fullStatus.text.contains("code 2"))
    }

    func testStatusToleratesUnknownFields() {
        let json = #"{"seq":4,"state":"stopped","stop":"somethingNew","later":true}"#
        let status = DirectSensorStatus.decoded(fromMessage: [DirectSensorStatus.transferKey: Data(json.utf8)])
        XCTAssertEqual(status?.version, 1)
        XCTAssertEqual(status?.state, .stopped)
        XCTAssertNil(status?.stop)
    }

    func testAnOldBuildsGivenUpSensorIsARefusal() {
        let json = #"{"seq":4,"state":"stopped","stop":"refusedRepeatedly"}"#
        let status = DirectSensorStatus.decoded(fromMessage: [DirectSensorStatus.transferKey: Data(json.utf8)])
        XCTAssertEqual(status?.stop, .refused)
        XCTAssertEqual(status?.text, "Stopped: the sensor refused the watch")
    }

    func testTheRefusalCountTravels() throws {
        var status = fullStatus
        status.refusals = 3
        let decoded = DirectSensorStatus.decoded(fromMessage: try XCTUnwrap(status.message()))
        XCTAssertEqual(decoded, status)
        XCTAssertNotNil(decoded?.advice)
    }

    func testAnOnSaysThatTheUserSwitchedIt() throws {
        let on = DirectSensorCommand.on(seq: 12, sensor, switchedOn: true)
        XCTAssertEqual(try roundTrip(on)?.switchedOn, true)
        XCTAssertNil(try roundTrip(.on(seq: 12, sensor))?.switchedOn)
    }

    func testEmptyReplyIsAnOldWatchApp() {
        XCTAssertNil(DirectSensorStatus.decoded(fromMessage: [:]))
    }

    func testStatusCarriesNoGlucoseOrSecretKeys() throws {
        let keys = try Set(json(fullStatus.message(), DirectSensorStatus.transferKey).keys)
        XCTAssertEqual(
            keys,
            ["version", "seq", "state", "stop", "refusalCode", "stoppedAt", "pairedAt", "lastLiveAt", "lastUsableAt", "events"]
        )
    }

    // MARK: The phone's rules

    private func decision(
        enabled: Bool = true,
        isSupported: Bool = true,
        name: String? = secretName,
        code: String? = secretCode,
        activatedAt: Date? = start
    ) -> DirectSensorPhoneRules.Decision {
        DirectSensorPhoneRules.decision(
            enabled: enabled,
            isSupported: isSupported,
            sensorName: name,
            code: code,
            activatedAt: activatedAt
        )
    }

    func testDesiredNeedsSwitchNameAndCode() {
        XCTAssertEqual(decision().desired, .on)
        XCTAssertNotNil(decision().configuration)
        XCTAssertEqual(decision(enabled: false), .off(.settingOff))
        XCTAssertEqual(decision(isSupported: false), .off(.notSupported))
        XCTAssertEqual(decision(name: nil), .off(.waitingForSensor))
        XCTAssertEqual(decision(code: nil), .off(.needsCode))
    }

    func testEverySensorOfTheDriverIsOffered() {
        for name in ["DXCMab", "DX01ab", "DX02ab", "Dexcomab"] {
            XCTAssertEqual(decision(name: name).desired, .on)
            XCTAssertEqual(decision(name: name).configuration?.sensorName, name)
        }
    }

    func testSeqGrowsAndSurvivesReinstall() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(DirectSensorPhoneRules.nextSeq(last: 0, now: now), 1_800_000_000)
        XCTAssertEqual(DirectSensorPhoneRules.nextSeq(last: 1_900_000_000, now: now), 1_900_000_001)
    }

    func testUnchangedContentKeepsItsSeq() {
        let changes = DirectSensorPhoneRules.changes
        XCTAssertFalse(changes(decision(), decision()))
        XCTAssertFalse(changes(.off(.needsCode), .off(.settingOff)))
        XCTAssertFalse(changes(.off(.settingOff), nil))
        XCTAssertTrue(changes(decision(), nil))
        XCTAssertTrue(changes(decision(), .off(.settingOff)))
        XCTAssertTrue(changes(.off(.settingOff), decision()))
        XCTAssertTrue(changes(decision(code: "1111"), decision()))
    }

    func testANewActivationDateAloneKeepsTheSeq() {
        XCTAssertFalse(DirectSensorPhoneRules.changes(decision(activatedAt: at(2)), from: decision()))
    }
}

// MARK: - Readings and display

final class DirectSensorReadingsTests: XCTestCase {
    private func reading(_ date: Date, _ mgdl: Int, trend: Int? = 0) -> DirectSensorReading {
        DirectSensorReading(date: date, mgdl: mgdl, trend: trend, range: .inRange, displayOnly: false)
    }

    private func series(_ readings: [DirectSensorReading], now: Date) -> DirectSensorSeries {
        var series = DirectSensorSeries()
        series.add(backfill: readings, now: now)
        return series
    }

    /// the phone's last reading at minute 0
    private func snapshot(mmol: Bool = false) -> ComplicationSnapshot {
        ComplicationSnapshot(
            bg: "100",
            direction: "→",
            change: "+1",
            iob: "1.5",
            cob: "20",
            eventual: "110",
            glucose: 100,
            glucoseDate: atMinute(0),
            loopDate: atMinute(1),
            mmol: mmol,
            readings: .init(dates: [atMinute(0), atMinute(-5)], values: [100, 99]),
            predictions: nil,
            lowThreshold: 70,
            highThreshold: 180,
            sentAt: atMinute(2),
            nextPlannedPush: nil
        )
    }

    func testLiveAndBackfillWithin45sAreOne() {
        var series = DirectSensorSeries()
        XCTAssertTrue(series.add(live: reading(at(0), 100), now: at(5)))
        XCTAssertEqual(series.add(backfill: [reading(at(44), 101), reading(at(-300), 99)], now: at(60)).map(\.mgdl), [99])
        XCTAssertFalse(series.add(live: reading(at(-45), 100), now: at(60)))
        XCTAssertEqual(series.readings.map(\.mgdl), [100, 99])
    }

    func testBackfillNeverMovesLastLive() {
        var series = DirectSensorSeries()
        series.add(live: reading(at(0), 100), now: at(5))
        series.add(backfill: [reading(at(300), 105)], now: at(400))
        XCTAssertEqual(series.lastLiveDate, at(0))
        XCTAssertEqual(series.newest?.date, at(300))
    }

    func testSeriesKeepsThreeHours() {
        var series = series((0 ..< 36).map { reading(atMinute(Double(-5 * $0)), 100 + $0) }, now: atMinute(0))
        XCTAssertEqual(series.readings.count, 36)
        XCTAssertEqual(series.newest?.mgdl, 100)
        series.add(live: reading(atMinute(10), 90), now: atMinute(10))
        XCTAssertTrue(series.readings.allSatisfy { atMinute(10).timeIntervalSince($0.date) < DirectSensorSeries.kept })
        XCTAssertEqual(series.newest?.mgdl, 90)
    }

    func testOverlayPrefersTheFresherDirectReading() {
        let phone = snapshot()
        let direct = series(
            [reading(atMinute(10), 120, trend: 1), reading(atMinute(5), 112), reading(at(20), 101), reading(atMinute(-5), 99)],
            now: atMinute(11)
        )
        let merged = phone.withDirect(direct, now: atMinute(11))
        XCTAssertEqual(merged.bg, "120")
        XCTAssertEqual(merged.glucose, 120)
        XCTAssertEqual(merged.direction, "↗︎")
        XCTAssertEqual(merged.change, "+8")
        XCTAssertEqual(merged.glucoseDate, atMinute(10))
        XCTAssertEqual(merged.readings?.dates, [atMinute(10), atMinute(5), atMinute(0), atMinute(-5)])
        XCTAssertEqual(merged.readings?.values, [120, 112, 100, 99])
        XCTAssertEqual(merged.iob, phone.iob)
        XCTAssertEqual(merged.cob, phone.cob)
        XCTAssertEqual(merged.loopDate, phone.loopDate)
        XCTAssertEqual(merged.sentAt, phone.sentAt)
        XCTAssertEqual(merged.glucoseSource, .watch)
    }

    /// an hour away from the phone: the glucose is fresh, the phone's IOB and COB are not
    func testIOBAndCOBAgeWithThePhonesReading() {
        let direct = series([reading(atMinute(10), 120), reading(atMinute(60), 130)], now: atMinute(61))
        let away = snapshot().withDirect(direct, now: atMinute(61))
        XCTAssertEqual(away.readingAge(at: atMinute(61)), .fresh)
        XCTAssertEqual(away.dosingAge(at: atMinute(61)), .old)
        XCTAssertEqual(away.keepingReadings(from: atMinute(30)).dosingAge(at: atMinute(61)), .old)
        // from three cycles after the phone's reading, at minute 0
        XCTAssertNotEqual(away.dosingAge(at: atMinute(14)), .old)
        XCTAssertEqual(away.dosingAge(at: atMinute(15)), .old)
        // without a direct reading on top both are the phone's
        for shown in [snapshot(), snapshot().withDirect(DirectSensorSeries(), now: atMinute(1))] {
            for minute in 0 ... 20 {
                XCTAssertEqual(shown.dosingAge(at: atMinute(Double(minute))), shown.readingAge(at: atMinute(Double(minute))))
            }
        }
    }

    func testAWorkoutTakesTheWatchsOwnReading() {
        let direct = WatchGlucoseGlance(direct: series([reading(atMinute(5), 120, trend: 1)], now: atMinute(6)), mmol: false)
        let phone = WatchGlucoseGlance(glucose: "100", trend: "→", delta: "+1", date: atMinute(0))
        func taken(_ glance: WatchGlucoseGlance, atMinute minute: Double, isReceived: Bool) -> WorkoutGlucoseReading? {
            WorkoutGlucoseReading(direct: glance, now: atMinute(minute), isReceived: isReceived)
        }
        let shown = WatchGlucoseGlance.newest(phone: phone ?? .none, direct: direct, isReaderOn: true)
        XCTAssertEqual(taken(shown, atMinute: 6, isReceived: true), WorkoutGlucoseReading(glucose: "120", trend: "↗︎"))
        XCTAssertEqual(taken(shown, atMinute: 6, isReceived: false)?.glucose, "120")
        // an old one waits for the phone's first state
        XCTAssertNil(taken(shown, atMinute: 30, isReceived: false))
        XCTAssertEqual(taken(shown, atMinute: 30, isReceived: true)?.glucose, "120")
        // the phone's reading, and none
        XCTAssertNil(taken(.newest(phone: phone ?? .none, direct: nil, isReaderOn: true), atMinute: 1, isReceived: true))
        XCTAssertNil(taken(.none, atMinute: 1, isReceived: true))
    }

    func testTheSourceShowsOnlyWhileTheReaderIsOn() {
        XCTAssertNil(snapshot().glucoseSource)
        XCTAssertNil(snapshot().withDirect(nil, now: atMinute(1)).glucoseSource)
        XCTAssertEqual(snapshot().withDirect(DirectSensorSeries(), now: atMinute(1)).glucoseSource, .phone)
        let old = series([reading(atMinute(-5), 99)], now: atMinute(1))
        XCTAssertEqual(snapshot().withDirect(old, now: atMinute(1)).glucoseSource, .phone)
        // the phone's copy of a reading the watch read itself
        let same = series([reading(at(45), 101)], now: at(50))
        XCTAssertEqual(snapshot().withDirect(same, now: at(50)).glucoseSource, .watch)
        XCTAssertEqual(GlucoseSource.watch.symbolName, "applewatch")
        XCTAssertEqual(GlucoseSource.phone.symbolName, "iphone")
    }

    /// The complication is reloaded when what it draws differs: a source alone does, another old reading does not.
    func testASourceAloneIsADifferenceToDraw() {
        let now = atMinute(1)
        XCTAssertNotEqual(snapshot().withDirect(nil, now: now), snapshot().withDirect(DirectSensorSeries(), now: now))
        let old = series([reading(atMinute(-5), 99)], now: now)
        XCTAssertEqual(snapshot().withDirect(old, now: now), snapshot().withDirect(DirectSensorSeries(), now: now))
    }

    /// the corner has no room for the source
    func testASourceChangeReloadsTheFamiliesThatShowIt() {
        let now = atMinute(1)
        let drawn = snapshot().withDirect(nil, now: now)
        let next = snapshot().withDirect(DirectSensorSeries(), now: now)
        for family in ComplicationSnapshot.Family.allCases {
            XCTAssertEqual(next.changesComplication(drawn: drawn, installed: [family]), family != .corner)
        }
    }

    /// the watch's own reading, then the phone's snapshot of the same reading with the loop's result
    func testThePhonesSnapshotOfADrawnDirectReading() {
        let direct = series([reading(atMinute(5), 101), reading(atMinute(0), 100)], now: atMinute(5))
        let drawn = snapshot().withDirect(direct, now: atMinute(5))
        let phones = ComplicationSnapshot(
            bg: "101",
            direction: "→",
            change: "+1",
            iob: "1.9",
            cob: "18",
            eventual: "120",
            glucose: 101,
            glucoseDate: atMinute(5).addingTimeInterval(2),
            loopDate: atMinute(5).addingTimeInterval(10),
            mmol: false,
            readings: nil,
            predictions: nil,
            lowThreshold: 70,
            highThreshold: 180,
            sentAt: atMinute(5).addingTimeInterval(12),
            nextPlannedPush: nil
        ).withDirect(direct, now: atMinute(6))
        XCTAssertEqual(drawn.glucoseSource, .watch)
        // the watch read that reading itself: the phone's copy changes nothing the small families draw
        XCTAssertEqual(phones.glucoseSource, .watch)
        for family in ComplicationSnapshot.Family.allCases {
            XCTAssertEqual(phones.changesComplication(drawn: drawn, installed: [family]), family == .rectangular)
        }
    }

    func testAReadingOnlyThePhoneHasShowsThePhone() {
        // the watch missed the phone's newest reading
        let missed = series([reading(atMinute(-5), 99)], now: atMinute(1))
        XCTAssertEqual(snapshot().withDirect(missed, now: atMinute(1)).glucoseSource, .phone)
        let read = series([reading(at(-3), 100), reading(atMinute(-5), 99)], now: atMinute(1))
        XCTAssertEqual(snapshot().withDirect(read, now: atMinute(1)).glucoseSource, .watch)
    }

    func testTheSourceNeverTravelsAndIsNotNeeded() throws {
        let data = try JSONEncoder().encode(snapshot())
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("glucoseSource"))
        let decoded = try JSONDecoder().decode(ComplicationSnapshot.self, from: data)
        XCTAssertEqual(decoded, snapshot())
        XCTAssertNil(decoded.glucoseSource)
    }

    func testTheSmallFamiliesShowTheSourceUntilTheAgeShows() {
        typealias Text = ComplicationSnapshot.SmallFamilyText
        let shown = snapshot().withDirect(DirectSensorSeries(), now: atMinute(1))
        XCTAssertEqual(Text(shown, at: atMinute(1)).source, .phone)
        XCTAssertNil(Text(shown, at: atMinute(7)).source)
        XCTAssertNotNil(Text(shown, at: atMinute(7)).age)
        XCTAssertNil(Text(snapshot(), at: atMinute(1)).source)
        XCTAssertNil(Text(nil, at: atMinute(1)).source)
        XCTAssertEqual(Text(shown, at: atMinute(1)).inlineText, Text(snapshot(), at: atMinute(1)).inlineText)
    }

    func testTheFirstDirectReadingTakesItsDeltaFromThePhones() {
        let next = series([reading(atMinute(5), 97)], now: atMinute(6))
        XCTAssertEqual(snapshot().withDirect(next, now: atMinute(6)).change, "-3")
        let late = series([reading(atMinute(20), 97)], now: atMinute(21))
        XCTAssertEqual(snapshot().withDirect(late, now: atMinute(21)).change, "")
    }

    func testOverlayLeavesAFresherPhoneSnapshotAlone() {
        let direct = series([reading(atMinute(-5), 99)], now: atMinute(1))
        XCTAssertEqual(snapshot().withDirect(nil, now: atMinute(1)), snapshot())
        for series in [direct, DirectSensorSeries()] {
            var shown = snapshot().withDirect(series, now: atMinute(1))
            shown.glucoseSource = nil
            XCTAssertEqual(shown, snapshot())
        }
    }

    func testOverlayWithin45sKeepsThePhones() {
        XCTAssertEqual(snapshot().withDirect(series([reading(at(45), 101)], now: at(50)), now: at(50)).bg, "100")
        XCTAssertEqual(snapshot().withDirect(series([reading(at(46), 101)], now: at(50)), now: at(50)).bg, "101")
    }

    func testDirectTextMatchesThePhonesFormat() {
        for mmol in [false, true] {
            for value in 40 ... 400 {
                XCTAssertEqual(
                    ComplicationSnapshot.directText(mgdl: value, mmol: mmol, forceSign: false),
                    LiveActivityAttributes.ContentState.formatGlucose(value, mmol: mmol, forceSign: false)
                )
            }
            for delta in -40 ... 40 {
                XCTAssertEqual(
                    ComplicationSnapshot.directText(mgdl: delta, mmol: mmol, forceSign: true),
                    LiveActivityAttributes.ContentState.formatGlucose(delta, mmol: mmol, forceSign: true)
                )
            }
        }
    }

    func testDirectArrowsAreThePhones() {
        let directions: [Int: BloodGlucose.Direction] = [
            3: .doubleUp, 2: .singleUp, 1: .fortyFiveUp, 0: .flat, -1: .fortyFiveDown, -2: .singleDown, -3: .doubleDown
        ]
        for (trend, direction) in directions {
            XCTAssertEqual(ComplicationSnapshot.directArrow(trend), direction.symbol)
        }
        XCTAssertNil(ComplicationSnapshot.directArrow(nil))
    }

    func testTheDriversTrendsHaveThePhonesArrows() {
        for trend in LoopKit.GlucoseTrend.allCases {
            let arrow = ComplicationSnapshot.directArrow(DirectSensorReading.level(trend))
            XCTAssertNotNil(arrow)
            XCTAssertEqual(arrow, BloodGlucose.Direction(trendType: trend).symbol)
        }
    }

    func testGlanceTakesTheNewestOfThree() {
        func phone(_ date: Date) -> WatchGlucoseGlance {
            .newest(
                WatchGlucoseGlance(glucose: "100", trend: "→", delta: "+1", date: date),
                WatchGlucoseGlance(glucose: "99", trend: "→", delta: "+1", date: date.addingTimeInterval(-300))
            )
        }
        let direct = WatchGlucoseGlance(
            direct: series([reading(atMinute(5), 120, trend: 2), reading(atMinute(0), 110)], now: atMinute(6)),
            mmol: false
        )
        func newest(_ phone: WatchGlucoseGlance, _ direct: WatchGlucoseGlance?, on: Bool = true) -> WatchGlucoseGlance {
            .newest(phone: phone, direct: direct, isReaderOn: on)
        }
        let watchs = newest(phone(atMinute(0)), direct)
        XCTAssertEqual(watchs.value, "120")
        XCTAssertEqual(watchs.trend, "↑")
        XCTAssertEqual(watchs.delta, "+10")
        XCTAssertEqual(watchs.date, atMinute(5))
        XCTAssertEqual(watchs.source, .watch)

        // the same reading, once the phone has it
        let same = newest(phone(atMinute(5).addingTimeInterval(-10)), direct)
        XCTAssertEqual(same.value, "100")
        XCTAssertEqual(same.source, .watch)
        XCTAssertEqual(newest(phone(atMinute(10)), direct).value, "100")
        XCTAssertEqual(newest(phone(atMinute(10)), direct).source, .phone)
        XCTAssertEqual(newest(.none, direct).value, "120")
        XCTAssertEqual(newest(phone(atMinute(0)), nil).value, "100")
        XCTAssertEqual(newest(phone(atMinute(0)), nil).source, .phone)
        // nothing changes on screen while the reader is off, nor for the placeholder
        XCTAssertEqual(newest(phone(atMinute(0)), nil, on: false), phone(atMinute(0)))
        XCTAssertNil(phone(atMinute(0)).source)
        XCTAssertEqual(newest(.none, nil), .none)
        XCTAssertNil(WatchGlucoseGlance(direct: DirectSensorSeries(), mmol: false))
    }
}

// MARK: - The phone's sharing

@MainActor final class DirectSensorSharingTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite = ""
    private var source: FakeDirectSensorSource!
    private var link: FakeDirectSensorLink!
    private var now = start

    override func setUp() async throws {
        suite = "DirectSensorSharingTests." + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)
        source = FakeDirectSensorSource()
        link = FakeDirectSensorLink()
        now = start
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    private func makeSharing() -> DirectSensorSharing {
        DirectSensorSharing(defaults: defaults, source: source, link: link, now: { [weak self] in self?.now ?? start })
    }

    /// lets the sends and their answers run
    private func settle() async {
        for _ in 0 ..< 50 { await Task.yield() }
    }

    private var ons: [DirectSensorCommand] { link.sent.filter(\.enabled) }

    func testNothingIsSentWhileNeverUsed() async {
        let sharing = makeSharing()
        sharing.sessionActivated()
        sharing.reachabilityChanged(true)
        await settle()
        XCTAssertTrue(link.sent.isEmpty)
        XCTAssertTrue(link.queued.isEmpty)
        XCTAssertEqual(sharing.delivery, .notNeeded)
        XCTAssertTrue(sharing.isOffered)
    }

    func testTheWatchsAnswerAcknowledges() async {
        let sharing = makeSharing()
        sharing.setEnabled(true)
        await settle()
        XCTAssertEqual(ons.count, 1)
        XCTAssertEqual(ons.first?.configuration, DirectSensorConfiguration(
            sensorName: secretName, code: secretCode, activatedAt: start
        ))
        XCTAssertEqual(sharing.delivery, .acknowledged(start))
        XCTAssertTrue(sharing.isActiveOnWatch)
        XCTAssertEqual(source.sharing, true)
        now = atMinute(10)
        sharing.reachabilityChanged(true)
        await settle()
        XCTAssertEqual(ons.count, 1)
    }

    func testOnIsNeverQueued() async {
        link.isReachable = false
        let sharing = makeSharing()
        sharing.setEnabled(true)
        await settle()
        XCTAssertTrue(link.sent.isEmpty)
        XCTAssertTrue(link.queued.isEmpty)
        XCTAssertEqual(sharing.delivery, .pending)
    }

    func testOffIsQueuedAndSent() async {
        let sharing = makeSharing()
        sharing.setEnabled(true)
        await settle()
        sharing.setEnabled(false)
        await settle()
        XCTAssertEqual(link.queued.count, 1)
        XCTAssertEqual(link.sent.last?.enabled, false)
        XCTAssertEqual(link.sent.last?.seq, link.queued.first?.seq)
        XCTAssertNil(link.queued.first?.configuration)
        XCTAssertEqual(sharing.delivery, .acknowledged(start))
        XCTAssertEqual(source.sharing, false)
    }

    func testAnOffIsQueuedOnceTheSessionIsUp() async {
        let sharing = makeSharing()
        sharing.setEnabled(true)
        await settle()
        link.isReachable = false
        link.canQueue = false
        sharing.setEnabled(false)
        XCTAssertTrue(link.queued.isEmpty)
        link.canQueue = true
        sharing.sessionActivated()
        sharing.sessionActivated()
        XCTAssertEqual(link.queued.count, 1)
    }

    func testReachabilityResendsThePendingOn() async {
        link.answer = .failure(.timedOut)
        let sharing = makeSharing()
        sharing.setEnabled(true)
        await settle()
        link.answer = nil
        now = atMinute(2)
        sharing.reachabilityChanged(true)
        await settle()
        XCTAssertEqual(ons.count, 2)
        XCTAssertEqual(Set(ons.map(\.seq)).count, 1)
        XCTAssertEqual(sharing.delivery, .acknowledged(atMinute(2)))
    }

    func testSensorChangeSendsOffThenTheNewOn() async {
        let sharing = makeSharing()
        sharing.setEnabled(true)
        await settle()
        source.change { $0.sensorName = nil }
        await settle()
        XCTAssertEqual(sharing.desired, .off(.waitingForSensor))
        XCTAssertEqual(link.sent.last?.enabled, false)
        source.change {
            $0.sensorName = "DX02zz"
            $0.code = "2222"
        }
        await settle()
        XCTAssertEqual(link.sent.last?.configuration?.sensorName, "DX02zz")
        XCTAssertEqual(link.sent.map(\.seq), link.sent.map(\.seq).sorted())
        XCTAssertEqual(Set(link.sent.map(\.seq)).count, 3)
    }

    func testARemovedSensorSwitchesTheWatchOff() async {
        let sharing = makeSharing()
        sharing.setEnabled(true)
        await settle()
        source.export = nil
        source.onChange?()
        await settle()
        XCTAssertEqual(sharing.desired, .off(.notSupported))
        XCTAssertFalse(sharing.isOffered)
        XCTAssertEqual(link.sent.last?.enabled, false)
    }

    /// another manager says nothing by itself: the next look finds it
    func testAReplacedManagerIsNoticed() async {
        let sharing = makeSharing()
        sharing.setEnabled(true)
        await settle()
        source.export = DirectSensorExport(sensorName: "DX02yy", code: "3333", activatedAt: nil)
        sharing.reachabilityChanged(true)
        await settle()
        XCTAssertEqual(link.sent.last?.configuration?.sensorName, "DX02yy")
    }

    func testNothingPersistedHoldsTheCode() async throws {
        let sharing = makeSharing()
        sharing.setEnabled(true)
        await settle()
        await sharing.requestStatus()
        source.change { $0.activatedAt = at(5) }
        sharing.setEnabled(false)
        await settle()
        let stored = try XCTUnwrap(defaults.persistentDomain(forName: suite))
        XCTAssertFalse(stored.isEmpty)
        for value in stored.values {
            assertNoSecret((value as? Data).map { String(decoding: $0, as: UTF8.self) } ?? "\(value)")
        }
    }

    /// The watch starts a stopped reader again only for an "on" of the user's.
    func testOnlyTheUsersOnSaysSo() async {
        link.answer = .failure(.timedOut)
        var sharing = makeSharing()
        sharing.setEnabled(true)
        await settle()
        now = atMinute(2)
        sharing.evaluate()
        await settle()
        XCTAssertEqual(ons.map(\.switchedOn), [true, true])
        link.answer = nil
        now = atMinute(4)
        sharing.evaluate()
        await settle()
        // confirmed: what follows is the phone's own
        sharing.handle(DirectSensorStatus(seq: 0, state: .off))
        now = atMinute(6)
        sharing.evaluate()
        await settle()
        XCTAssertEqual(ons.count, 4)
        XCTAssertNil(ons.last?.switchedOn)

        link.answer = .failure(.timedOut)
        source.change { $0.code = "2222" }
        await settle()
        XCTAssertNil(ons.last?.switchedOn)
        // another launch makes the unconfirmed "on" anew
        link.sent = []
        sharing = makeSharing()
        await settle()
        XCTAssertEqual(ons.count, 1)
        XCTAssertNil(ons.last?.switchedOn)
    }

    func testAStopIsShownOnceTheCommandIsConfirmed() async throws {
        let sharing = makeSharing()
        sharing.setEnabled(true)
        await settle()
        XCTAssertFalse(sharing.isStopShown)
        sharing.handle(DirectSensorStatus(seq: try XCTUnwrap(ons.last?.seq), state: .stopped, stop: .refused, refusals: 3))
        XCTAssertTrue(sharing.isStopShown)
        sharing.setEnabled(false)
        XCTAssertFalse(sharing.isStopShown)
    }

    func testRequestStatusNeverSendsTheConfiguration() async {
        let sharing = makeSharing()
        sharing.setEnabled(true)
        await settle()
        let before = link.sent.count
        for _ in 0 ..< 60 {
            let status = await sharing.requestStatus()
            XCTAssertNotNil(status)
        }
        let queries = link.sent.dropFirst(before)
        XCTAssertEqual(queries.count, 60)
        XCTAssertTrue(queries.allSatisfy { $0.isQuery && $0.configuration == nil })
    }

    func testAPendingOnIsSentAtMostOncePerMinute() async {
        link.answer = .failure(.timedOut)
        let sharing = makeSharing()
        sharing.setEnabled(true)
        for second in 0 ..< 180 {
            now = at(Double(second))
            sharing.evaluate()
            await settle()
        }
        XCTAssertEqual(ons.count, 3)
    }

    func testAnAnswerWithAnOlderSeqMakesTheOnPending() async {
        let sharing = makeSharing()
        sharing.setEnabled(true)
        await settle()
        XCTAssertEqual(ons.count, 1)
        // a reinstalled watch app
        link.appliedSeq = 0
        link.answer = nil
        now = atMinute(5)
        sharing.handle(DirectSensorStatus(seq: 0, state: .off))
        XCTAssertEqual(sharing.delivery, .pending)
        await settle()
        XCTAssertEqual(ons.count, 2)
        XCTAssertEqual(sharing.delivery, .acknowledged(atMinute(5)))
    }

    func testAWatchAheadOfThePhoneIsOvertaken() async {
        let ahead = Int(start.timeIntervalSince1970) + 1000
        let sharing = makeSharing()
        // reading for an installation this one knows nothing of
        sharing.handle(DirectSensorStatus(seq: ahead, state: .connected))
        await settle()
        XCTAssertEqual(link.sent.last?.enabled, false)
        XCTAssertEqual(link.sent.last?.seq, ahead + 1)
    }

    func testAQueuedOlderStatusIsIgnored() async {
        let sharing = makeSharing()
        sharing.setEnabled(true)
        await settle()
        let last = sharing.watchStatus
        sharing.handle(DirectSensorStatus(seq: 1, state: .stopped, stop: .refused), queued: true)
        XCTAssertEqual(sharing.watchStatus, last)
    }

    func testAnOldWatchAppIsAskedWithoutTheCode() async {
        link.answer = .failure(.unreadableReply)
        let sharing = makeSharing()
        sharing.setEnabled(true)
        await settle()
        XCTAssertEqual(sharing.delivery, .watchAppTooOld)
        now = atMinute(5)
        sharing.reachabilityChanged(true)
        await settle()
        XCTAssertEqual(ons.count, 1)
        XCTAssertEqual(link.sent.last?.isQuery, true)
        // updated
        link.answer = nil
        now = atMinute(10)
        sharing.reachabilityChanged(true)
        await settle()
        XCTAssertEqual(ons.count, 2)
        XCTAssertEqual(sharing.delivery, .acknowledged(atMinute(10)))
    }

    func testAnOnFromBeforeTheLaunchIsTakenBack() async {
        var sharing = makeSharing()
        sharing.setEnabled(true)
        await settle()
        source.export = nil
        link.sent = []
        sharing = makeSharing()
        await settle()
        XCTAssertEqual(link.sent.map(\.enabled), [false])
        XCTAssertEqual(link.queued.count, 1)
        XCTAssertEqual(sharing.desired, .off(.notSupported))
    }

    /// "on" and confirmed, then another launch of the phone app
    private func relaunchedAfterAnAcknowledgedOn() async -> DirectSensorSharing {
        makeSharing().setEnabled(true)
        await settle()
        XCTAssertEqual(ons.count, 1)
        link.sent = []
        now = atMinute(5)
        return makeSharing()
    }

    func testAConfirmedOnStandsAfterARelaunch() async {
        link.isReachable = true
        let sharing = await relaunchedAfterAnAcknowledgedOn()
        XCTAssertEqual(sharing.delivery, .acknowledged(start))
        XCTAssertTrue(sharing.isActiveOnWatch)
        await settle()
        // asked once, without the code
        XCTAssertEqual(link.sent.map(\.isQuery), [true])
        XCTAssertEqual(link.sent.first?.seq, link.appliedSeq)
        now = atMinute(10)
        sharing.evaluate()
        await settle()
        XCTAssertEqual(link.sent.count, 1)
        // a change after it still goes
        source.change { $0.code = "2222" }
        await settle()
        XCTAssertEqual(ons.last?.configuration?.code, "2222")
        XCTAssertEqual(sharing.delivery, .acknowledged(atMinute(10)))
    }

    func testAWatchThatLostTheOnGetsItAfterARelaunch() async {
        makeSharing().setEnabled(true)
        await settle()
        link.sent = []
        link.appliedSeq = 0
        now = atMinute(5)
        let sharing = makeSharing()
        await settle()
        XCTAssertEqual(link.sent.map(\.isQuery), [true, false])
        XCTAssertEqual(ons.first?.configuration?.code, secretCode)
        XCTAssertEqual(sharing.delivery, .acknowledged(atMinute(5)))
    }

    func testAnUnconfirmedOnIsSentAfterARelaunch() async {
        link.isReachable = false
        makeSharing().setEnabled(true)
        let sharing = makeSharing()
        XCTAssertEqual(sharing.delivery, .pending)
        link.isReachable = true
        sharing.reachabilityChanged(true)
        await settle()
        XCTAssertEqual(ons.count, 1)
        XCTAssertEqual(sharing.delivery, .acknowledged(start))
    }

    func testAQueuedOffGoesDirectlyOnceTheWatchIsThere() async {
        let sharing = makeSharing()
        sharing.setEnabled(true)
        await settle()
        link.isReachable = false
        sharing.setEnabled(false)
        XCTAssertEqual(link.queued.count, 1)
        XCTAssertEqual(link.sent.count, 1)
        link.isReachable = true
        sharing.reachabilityChanged(true)
        await settle()
        XCTAssertEqual(link.queued.count, 1)
        XCTAssertEqual(link.sent.last, link.queued.first)
        XCTAssertEqual(sharing.delivery, .acknowledged(start))
    }

    func testAPendingOffIsSentAtMostOncePerMinute() async {
        let sharing = makeSharing()
        sharing.setEnabled(true)
        await settle()
        link.sent = []
        link.answer = .failure(.timedOut)
        sharing.setEnabled(false)
        for second in 0 ..< 120 {
            now = at(Double(second))
            sharing.evaluate()
            await settle()
        }
        XCTAssertEqual(link.sent.count, 2)
        XCTAssertEqual(link.queued.count, 1)
    }

    func testIsActiveNeedsTheWatchsAcknowledgement() {
        func isActive(_ desired: DirectSensorPhoneRules.Desired, _ status: DirectSensorStatus?) -> Bool {
            DirectSensorSharing.isActive(desired: desired, seq: 5, status: status)
        }
        XCTAssertTrue(isActive(.on, DirectSensorStatus(seq: 5, state: .connected)))
        XCTAssertTrue(isActive(.on, DirectSensorStatus(seq: 5, state: .signalLoss)))
        XCTAssertFalse(isActive(.on, DirectSensorStatus(seq: 4, state: .connected)))
        XCTAssertFalse(isActive(.on, DirectSensorStatus(seq: 5, state: .stopped)))
        XCTAssertFalse(isActive(.on, DirectSensorStatus(seq: 5, state: .off)))
        XCTAssertFalse(isActive(.on, nil))
        XCTAssertFalse(isActive(.off(.settingOff), DirectSensorStatus(seq: 5, state: .connected)))
    }
}

@MainActor private final class FakeDirectSensorSource: DirectSensorSource {
    var export: DirectSensorExport? = DirectSensorExport(sensorName: secretName, code: secretCode, activatedAt: start)
    private(set) var sharing: Bool?
    var onChange: (@MainActor() -> Void)?

    func setSharing(_ enabled: Bool) {
        sharing = enabled
    }

    func change(_ change: (inout DirectSensorExport) -> Void) {
        guard var changed = export else { return }
        change(&changed)
        export = changed
        onChange?()
    }
}

/// A watch that applies the newest command, unless `answer` fails it.
@MainActor private final class FakeDirectSensorLink: DirectSensorLink {
    var isReachable = true
    var canQueue = true
    var answer: Result<DirectSensorStatus, DirectSensorLinkError>?
    var appliedSeq = 0
    private var isOn = false
    var sent: [DirectSensorCommand] = []
    private(set) var queued: [DirectSensorCommand] = []

    func send(_ command: DirectSensorCommand, timeout _: TimeInterval) async throws -> DirectSensorStatus {
        sent.append(command)
        if let answer { return try answer.get() }
        if !command.isQuery, command.seq > appliedSeq {
            appliedSeq = command.seq
            isOn = command.enabled
        }
        return DirectSensorStatus(seq: appliedSeq, state: isOn ? .searching : .off)
    }

    func queue(_ command: DirectSensorCommand) -> Bool {
        guard canQueue, command.configuration == nil else { return false }
        queued.append(command)
        return true
    }
}
