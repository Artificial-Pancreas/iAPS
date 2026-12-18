@testable import FreeAPS
import XCTest

final class SnoozeOptionsTests: XCTestCase {
    func testNotificationDurationsAreSomeOfTheScreens() {
        XCTAssertFalse(Snooze.notificationMinutes.isEmpty)
        for minutes in Snooze.notificationMinutes {
            XCTAssertTrue(Snooze.minutes.contains(minutes), "\(minutes)")
            XCTAssertGreaterThan(minutes, 0)
        }
        XCTAssertEqual(Snooze.notificationMinutes, Snooze.notificationMinutes.sorted())
    }

    func testTheScreensDurationsAreUnchanged() {
        // 20-minute steps to 2 h, half hours to 4 h, hours to 8 h
        XCTAssertEqual(Snooze.minutes, [0, 20, 40, 60, 80, 100, 120, 150, 180, 210, 240, 300, 360, 420, 480])
    }

    func testActionIdentifiersRoundTrip() {
        for minutes in Snooze.notificationMinutes {
            XCTAssertEqual(Snooze.minutes(ofActionIdentifier: Snooze.actionIdentifier(minutes: minutes)), minutes)
        }
        let identifiers = Set(Snooze.notificationMinutes.map(Snooze.actionIdentifier))
        XCTAssertEqual(identifiers.count, Snooze.notificationMinutes.count)
    }

    func testOtherActionsAreNotSnoozeActions() {
        XCTAssertNil(Snooze.minutes(ofActionIdentifier: "com.apple.UNNotificationDefaultActionIdentifier"))
        XCTAssertNil(Snooze.minutes(ofActionIdentifier: "com.apple.UNNotificationDismissActionIdentifier"))
        XCTAssertNil(Snooze.minutes(ofActionIdentifier: DeviceAlertNotification.acknowledgeActionIdentifier))
        XCTAssertNil(Snooze.minutes(ofActionIdentifier: "FreeAPS.snooze."))
        XCTAssertNil(Snooze.minutes(ofActionIdentifier: "FreeAPS.snooze.abc"))
        // a duration that isn't offered
        XCTAssertNil(Snooze.minutes(ofActionIdentifier: "FreeAPS.snooze.100000"))
        XCTAssertNil(Snooze.minutes(ofActionIdentifier: "FreeAPS.snooze.-20"))
    }

    func testActionTitlesNameTheDuration() {
        let titles = Snooze.notificationMinutes.map(Snooze.actionTitle)
        XCTAssertEqual(Set(titles).count, titles.count)
        for (minutes, title) in zip(Snooze.notificationMinutes, titles) {
            XCTAssertTrue(title.contains(Snooze.durationText(minutes: minutes)), title)
            XCTAssertFalse(Snooze.durationText(minutes: minutes).isEmpty)
        }
    }
}
