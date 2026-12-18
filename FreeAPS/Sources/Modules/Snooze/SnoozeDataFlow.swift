import Foundation

enum Snooze {
    enum Config {}

    /// The durations the Snooze screen offers, in minutes (0: not snoozing).
    static let minutes: [Int] = [0, 20, 40, 60, 80, 100, 120, 150, 180, 210, 240, 300, 360, 420, 480]

    /// The durations offered on a notification (long press, or on the Watch): some of the Snooze screen's, a
    /// notification has room for a few buttons only. The others are a tap on the notification away.
    static let notificationMinutes: [Int] = [20, 40, 60]

    /// The notification category of the alerts that snoozing silences; its actions are `notificationMinutes`.
    static let categoryIdentifier = "FreeAPS.snoozableAlert"
    private static let actionPrefix = "FreeAPS.snooze."

    static func actionIdentifier(minutes: Int) -> String {
        actionPrefix + String(minutes)
    }

    /// The minutes of a snooze action; nil for any other action (or a duration that isn't offered).
    static func minutes(ofActionIdentifier identifier: String) -> Int? {
        guard identifier.hasPrefix(actionPrefix),
              let minutes = Int(identifier.dropFirst(actionPrefix.count)),
              notificationMinutes.contains(minutes)
        else { return nil }
        return minutes
    }

    /// "20 minutes", "1 hour", "2 hours, 30 minutes"
    static func durationText(minutes: Int) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowsFractionalUnits = false
        formatter.unitsStyle = .full
        return formatter.string(from: .minutes(minutes)) ?? ""
    }

    static func actionTitle(minutes: Int) -> String {
        String(
            format: NSLocalizedString("Snooze for %@", comment: "Notification button: snooze the alerts for a duration"),
            durationText(minutes: minutes)
        )
    }
}

protocol SnoozeProvider: Provider {}
