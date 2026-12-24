import Foundation

struct WatchMessage: Sendable {
    let carbs: Double?
    let fat: Double?
    let protein: Double?
    let tempTarget: String?
    let override: String?
    let bolus: Double?
    /// a temp target entered on the watch, still to be checked
    let customTempTarget: WatchCustomTempTarget?
    /// an override entered on the watch, still to be checked
    let customOverride: WatchCustomOverride?

    init(_ dict: [String: Any]) {
        carbs = dict["carbs"] as? Double
        fat = dict["fat"] as? Double
        protein = dict["protein"] as? Double
        tempTarget = dict["tempTarget"] as? String
        override = dict["override"] as? String
        bolus = dict["bolus"] as? Double
        customTempTarget = WatchCustomTempTarget(message: dict)
        customOverride = WatchCustomOverride(message: dict)
    }
}

struct WatchReply: Sendable {
    let confirmation: Bool
    /// the answer to a custom temp target: tells the watch this phone knows the entry
    var customTempTarget = false
    /// the same for a custom override
    var customOverride = false

    var dict: [String: Any] {
        var dict: [String: Any] = ["confirmation": confirmation]
        if customTempTarget {
            dict[WatchCustomTempTarget.messageKey] = true
        }
        if customOverride {
            dict[WatchCustomOverride.messageKey] = true
        }
        return dict
    }

    static let confirmed = WatchReply(confirmation: true)
    static let denied = WatchReply(confirmation: false)
}

extension WatchCustomOverride {
    /// What the phone's override form starts for these values, the rest at its defaults; nil when the form would not
    /// start it. "Disable SMBs" is one of the form's "More options", which it turns on with it.
    func preset(id: String, context: OverrideProfilesConfig.OverrideForm.Context) -> OverridePresetsSnapshot? {
        guard isValid(extended: context.extendedOverrides) else { return nil }
        var form = OverrideProfilesConfig.OverrideForm.defaults(context: context)
        form.percentage = percentage
        form._indefinite = minutes == nil
        form.duration = minutes.map { Decimal($0) } ?? 0
        form.advancedSettings = smbIsOff
        form.smbIsOff = smbIsOff
        guard form.hasValidDuration else { return nil }
        return form.snapshot(id: id, name: nil, emoji: nil, context: context)
    }
}
