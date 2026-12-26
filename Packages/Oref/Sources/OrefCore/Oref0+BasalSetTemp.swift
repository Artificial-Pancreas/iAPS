import Foundation

extension DetermineBasalRun {
    /// A rate as the pump can deliver it (oref0 `round-basal`): under 1 U/h to 0.05 U/h (0.025 U/h on a model
    /// ending in 54 or 23), under 10 U/h to 0.05 U/h, else to 0.1 U/h; halves up.
    func roundBasal(_ basal: Double) -> Double {
        Self.roundBasal(basal, model: profile.model)
    }

    static func roundBasal(_ basal: Double, model: String?) -> Double {
        let lowestRateScale: Double = model.map { $0.hasSuffix("54") || $0.hasSuffix("23") } == true ? 40 : 20
        if basal < 1 {
            return (basal * lowestRateScale).roundHalfUpSigned / lowestRateScale
        }
        if basal < 10 {
            return (20 * basal).roundHalfUpSigned / 20
        }
        return (10 * basal).roundHalfUpSigned / 10
    }

    /// The highest temp basal: the least of max basal, the daily maximum's multiple and the current basal's.
    var maxSafeBasal: Double {
        let maxDailySafetyMultiplier = profile.maxDailySafetyMultiplier.isNaN ? 3 : profile.maxDailySafetyMultiplier
        let currentBasalSafetyMultiplier = profile.currentBasalSafetyMultiplier.isNaN ? 4 : profile.currentBasalSafetyMultiplier
        return Self.min(
            Self.min(profile.maxBasal, maxDailySafetyMultiplier * profile.maxDailyBasal),
            currentBasalSafetyMultiplier * profile.currentBasal
        )
    }

    /// Sets a temp basal into the answer (oref0 `basal-set-temp`): a rate that is not finite becomes the
    /// profile's basal; the rate is held within 0 and the max safe basal, and rounded. A running temp within
    /// 20 % of it, with at least `duration` − 10 minutes and at most 120 left, is kept. The profile's own rate
    /// sets a neutral temp, or with `skipNeutralTemps` cancels a running temp or does nothing.
    mutating func setTempBasal(_ rate: Double, _ duration: Double) -> Oref0.DetermineBasalResult {
        let maxSafeBasal = maxSafeBasal
        var rate = rate
        if !rate.isFinite {
            setTempReason("setTempBasal: rate \(text(rate)) is not finite, using profile basal instead")
            rate = profile.currentBasal
        }
        if rate < 0 {
            rate = 0
        } else if rate > maxSafeBasal {
            rate = maxSafeBasal
        }
        let suggestedRate = roundBasal(rate)
        let runningTempClose = currentTemp.duration > duration - 10 && currentTemp.duration <= 120
            && suggestedRate <= currentTemp.rate * 1.2 && suggestedRate >= currentTemp.rate * 0.8 && duration > 0
        if runningTempClose {
            appendReason(
                " \(text(currentTemp.duration))m left and \(text(currentTemp.rate)) ~ req \(text(suggestedRate))U/hr: no temp required"
            )
            return rT
        }
        // oref0: compared with the unrounded profile basal
        guard suggestedRate == profile.currentBasal else {
            rT.duration = duration
            rT.rate = suggestedRate
            return rT
        }
        guard profile.skipNeutralTemps else {
            setTempReason("Setting neutral temp basal of \(text(profile.currentBasal))U/hr")
            rT.duration = duration
            rT.rate = suggestedRate
            return rT
        }
        if currentTemp.duration > 0 {
            setTempReason("Suggested rate is same as profile rate, a temp basal is active, canceling current temp")
            rT.duration = 0
            rT.rate = 0
        } else {
            setTempReason("Suggested rate is same as profile rate, no temp basal is active, doing nothing")
        }
        return rT
    }

    /// Adds to the reason after ". " (none when the reason is empty), and to the log.
    mutating func setTempReason(_ message: String) {
        // oref0: after a reason ending in ". " this gives ". . "
        if let reason = rT.reason, !reason.isEmpty {
            rT.reason = reason + ". " + message
        } else {
            rT.reason = message
        }
        write(message)
    }
}
