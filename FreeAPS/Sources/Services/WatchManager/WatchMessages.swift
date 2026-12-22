struct WatchMessage: Sendable {
    let carbs: Double?
    let fat: Double?
    let protein: Double?
    let tempTarget: String?
    let override: String?
    let bolus: Double?
    /// a temp target entered on the watch, still to be checked
    let customTempTarget: WatchCustomTempTarget?

    init(_ dict: [String: Any]) {
        carbs = dict["carbs"] as? Double
        fat = dict["fat"] as? Double
        protein = dict["protein"] as? Double
        tempTarget = dict["tempTarget"] as? String
        override = dict["override"] as? String
        bolus = dict["bolus"] as? Double
        customTempTarget = WatchCustomTempTarget(message: dict)
    }
}

struct WatchReply: Sendable {
    let confirmation: Bool
    /// the answer to a custom temp target: tells the watch this phone knows the entry
    var customTempTarget = false

    var dict: [String: Any] {
        var dict: [String: Any] = ["confirmation": confirmation]
        if customTempTarget {
            dict[WatchCustomTempTarget.messageKey] = true
        }
        return dict
    }

    static let confirmed = WatchReply(confirmation: true)
    static let denied = WatchReply(confirmation: false)
}
