import BoostCore
import Foundation
import OrefModels

/// What the app adds to Boost's decision for its suggestion.
public struct BoostSuggestionContext: Sendable {
    public struct Override: Sendable {
        public var percentage: Double
        public var smbIsOff: Bool

        public init(percentage: Double, smbIsOff: Bool) {
            self.percentage = percentage
            self.smbIsOff = smbIsOff
        }
    }

    public var reservoir: Decimal
    public var totalDailyDose: Decimal?
    /// The override in use, nil without one.
    public var override: Override?

    public init(reservoir: Decimal, totalDailyDose: Decimal?, override: Override?) {
        self.reservoir = reservoir
        self.totalDailyDose = totalDailyDose
        self.override = override
    }
}

public extension BoostCycle {
    /// One dosing run: Boost's suggestion, its decision, and the state to keep. Only `advancesState` (the
    /// loop's own cycle) moves the state on; any other run keeps `state` as it was. Throws, with no suggestion,
    /// where `run` throws.
    static func dose(
        _ inputs: BoostCycleInputs,
        settings: BoostSettings,
        state: BoostCycleState,
        context: BoostSuggestionContext,
        advancesState: Bool = false
    ) throws -> (suggestion: Suggestion, decision: BoostDecision, state: BoostCycleState) {
        let (decision, newState) = try run(inputs, settings: settings, state: state)
        return (try decision.suggestion(inputs: inputs, context: context), decision, advancesState ? newState : state)
    }
}

public extension BoostDecision {
    /// The decision as the app's suggestion, in the units and shape oref0's answer has after iAPS's additions.
    ///
    /// Glucose fields as oref0 gives them: `bg`, `eventualBG` and the predictions in mg/dL; `targetBG`, `isf`
    /// and the reason's glucose in the profile's output units. `targetBG` is iAPS's target, not V1's
    /// adjustment of it (the reason has that as "Dosing target"), so the bolus calculator reads iAPS's. The rate is rounded as oref0 rounds a temp,
    /// never above the max safe basal; a missing rate leaves the running temp. The reason starts with the
    /// fields the app reads (`ISF:`, `CR:`, `minPredBG:`, `Target:`) before the first `"; "`, then Boost's own
    /// text without V1's header. Throws `nonFinite` for a non-finite SMB or rate rather than leaving either out.
    func suggestion(inputs: BoostCycleInputs, context: BoostSuggestionContext) throws -> Suggestion {
        try BoostCycle.requireFinite(("units", units), ("rate", rate))
        let mmol = inputs.profile.outUnits == .mmolL
        func glucose(_ mgdl: Double) -> Double {
            mmol ? BoostInputAssembly.roundHalfUp(mgdl / 18, 1) : BoostInputAssembly.roundHalfUp(mgdl, 0)
        }

        let deliverAtMs = v1.deliverAt ?? (inputs.clock.timeIntervalSince1970 * 1000).rounded(.down)
        let deliverAt = Date(timeIntervalSince1970: deliverAtMs / 1000)
        let isf = glucose(effectiveISF)
        let cr = BoostInputAssembly.roundHalfUp(carbRatio, 2)
        let target = glucose(targetBG)
        let minPredBG = v1.minPredBG.flatMap { $0.isFinite ? glucose($0) : nil }

        var tempRate: Double?
        var tempDuration: Int?
        if let requested = deliverableRate(model: inputs.profile.model), let minutes = duration {
            tempRate = requested
            tempDuration = minutes
        }

        let predictions = [v1.predIOB, v1.predZT, v1.predCOB, v1.predUAM].contains { $0 != nil }
            ? Predictions(iob: v1.predIOB, zt: v1.predZT, cob: v1.predCOB, uam: v1.predUAM)
            : nil

        return Suggestion(
            reason: suggestionReason(glucose: glucose, isf: isf, cr: cr, target: target, minPredBG: minPredBG, context: context),
            units: units.flatMap { $0 > 0 ? Self.decimal($0, 3) : nil },
            insulinReq: v1.insulinReq.flatMap { Self.decimal($0, 2) },
            eventualBG: v1.eventualBG.flatMap { $0.isFinite ? Int(BoostInputAssembly.roundHalfUp($0, 0)) : nil },
            sensitivityRatio: sensitivityRatio.flatMap { Self.decimal($0, 2) },
            rate: tempRate.flatMap { Self.decimal($0, 3) },
            duration: tempDuration,
            iob: inputs.iob.first?.iob,
            cob: Self.decimal(inputs.meal.mealCOB, 2),
            predictions: predictions,
            deliverAt: deliverAt,
            carbsReq: v1.carbsReq.map { Decimal($0) },
            temp: .absolute,
            bg: (v1.bg ?? glucoseFallback(inputs)).flatMap { Self.decimal($0, 1) },
            reservoir: context.reservoir,
            timestamp: deliverAt,
            targetBG: Self.decimal(target, 1),
            isf: Self.decimal(isf, 1),
            cr: Self.decimal(cr, 2),
            iaps: SuggestionExtraFields(
                aisfReasons: nil,
                // as iAPS's own reason parsing gives it: no "maxSafeBasal:" key in oref0's reason
                maxSafeBasal: nil,
                units: inputs.profile.outUnits,
                overrideActive: context.override != nil,
                totalDailyDose: context.totalDailyDose,
                isf: Self.decimal(isf, 1),
                cr: Self.decimal(cr, 2),
                minPredBG: minPredBG.flatMap { Self.decimal($0, 1) }
            )
        )
    }
}

extension BoostDecision {
    /// The temp basal rounded as oref0 rounds a rate, down a step where rounding would pass the max safe basal.
    func deliverableRate(model: String?) -> Double? {
        guard let rate, rate.isFinite else { return nil }
        let clamped = max(0, rate)
        let rounded = Self.roundBasal(clamped, model: model, rule: .toNearestOrAwayFromZero)
        guard rounded > maxSafeBasal + 1E-9 else { return rounded }
        return Self.roundBasal(min(clamped, maxSafeBasal), model: model, rule: .down)
    }

    /// oref0 `round-basal`: under 1 U/h to 0.05 U/h (0.025 U/h on a model ending in 54 or 23), under 10 U/h to
    /// 0.05 U/h, else to 0.1 U/h.
    static func roundBasal(_ basal: Double, model: String?, rule: FloatingPointRoundingRule) -> Double {
        let lowestRateScale: Double = model.map { $0.hasSuffix("54") || $0.hasSuffix("23") } == true ? 40 : 20
        let scale: Double = basal < 1 ? lowestRateScale : (basal < 10 ? 20 : 10)
        return (basal * scale + (rule == .down ? 1E-9 : 0)).rounded(rule) / scale
    }

    private func glucoseFallback(_ inputs: BoostCycleInputs) -> Double? {
        inputs.glucose.first.flatMap { $0.glucose ?? $0.sgv }.map(Double.init)
    }

    private func suggestionReason(
        glucose: (Double) -> Double,
        isf: Double,
        cr: Double,
        target: Double,
        minPredBG: Double?,
        context: BoostSuggestionContext
    ) -> String {
        let text = BoostCycle.fmt
        var parts = ["Boost", "Tier: \(tier)", "V6: \(v6State.rawValue)"]
        if let sensitivityRatio { parts.append("Ratio: \(text(BoostInputAssembly.roundHalfUp(sensitivityRatio, 2)))") }
        if profilePercent != 100 {
            // one tag: no ", " or "; " inside
            parts
                .append(
                    "Profile: \(text(BoostInputAssembly.roundHalfUp(profilePercent, 0)))% (\(Self.activityWord(profileCause)))"
                )
        }
        parts.append("COB: \(text(BoostInputAssembly.roundHalfUp(v1.cob ?? 0, 1)))")
        parts.append("ISF: \(text(isf))")
        parts.append("CR: \(text(cr))")
        if let minPredBG { parts.append("minPredBG: \(text(minPredBG))") }
        if let minGuard = v1.minGuardBG, minGuard.isFinite { parts.append("minGuardBG: \(text(glucose(minGuard)))") }
        if let last = v1.predIOB?.last { parts.append("IOBpredBG: \(text(glucose(Double(last))))") }
        if let last = v1.predCOB?.last, last > 0 { parts.append("COBpredBG: \(text(glucose(Double(last))))") }
        if let last = v1.predUAM?.last, last > 0 { parts.append("UAMpredBG: \(text(glucose(Double(last))))") }
        if let override = context.override {
            var overrideText = "Override: "
            if override.percentage != 100 {
                overrideText += text(BoostInputAssembly.roundHalfUp(override.percentage, 0))
            }
            if override.smbIsOff { overrideText += ". SMBs off" }
            parts.append(overrideText + ". Target \(text(target))")
        } else {
            parts.append("Target: \(text(target))")
        }
        if let dosing = v1.targetBG, dosing.isFinite, glucose(dosing) != target {
            parts.append("Dosing target: \(text(glucose(dosing)))")
        }
        return parts.joined(separator: ", ") + "; " + Self.suggestionBody(reason: reason, v1Reason: v1.reason)
    }

    /// Boost's text after the header. The Home popup shows the text after the last "; " as the conclusion, so
    /// V1's last part and the cycle's own parts after it are joined into that one part ("…Microbolusing 0.7U.
    /// V6-ACTIVE drove SMB 0.7U (…). lowGate=closed: …"); V1's earlier parts stay as the cycle wrote them. `v1Reason`
    /// is V1's own text; the cycle's reason starts with its readable form.
    static func suggestionBody(reason: String, v1Reason rawV1Reason: String) -> String {
        let v1Reason = BoostReasonText.readableEngineReason(rawV1Reason)
        guard reason.hasPrefix(v1Reason) else { return trimmed(withoutV1Header(reason)) }
        var v1Parts = trimmed(withoutV1Header(v1Reason)).components(separatedBy: "; ")
        let v1Last = v1Parts.popLast() ?? ""
        let cycleParts = reason.dropFirst(v1Reason.count).components(separatedBy: "; ")
        let conclusion = ([v1Last] + cycleParts).map(trimmed).filter { !$0.isEmpty }
            .reduce("") { text, part in
                guard let last = text.last else { return part }
                return text + (last == "." ? " " : ". ") + part
            }
        return (conclusion.isEmpty ? v1Parts : v1Parts + [conclusion]).joined(separator: "; ")
    }

    /// Without the leading spaces and the trailing spaces and ";".
    private static func trimmed(_ text: some StringProtocol) -> String {
        var text = String(text.drop { $0 == " " })
        while text.last == " " || text.last == ";" {
            text.removeLast()
        }
        return text
    }

    /// The activity state behind a profile %, as a word: "inactive", "active" for any exercise.
    public static func activityWord(_ cause: String?) -> String {
        switch cause {
        case "inactive": return "inactive"
        case "active",
             "lightAerobic",
             "moderateAerobic",
             "resistance",
             "vigorousAerobic": return "active"
        case let cause?: return cause
        case nil: return "activity"
        }
    }

    /// Boost's text without V1's "COB: …, ISF: …; " header, which the suggestion's own header replaces.
    static func withoutV1Header(_ reason: String) -> String {
        guard let start = reason.range(of: "COB: "),
              let end = reason.range(of: "; ", range: start.upperBound ..< reason.endIndex)
        else { return reason }
        return String(reason[..<start.lowerBound] + reason[end.upperBound...])
    }

    /// Rounded half up to `places` decimals; nil when not finite.
    static func decimal(_ value: Double, _ places: Int) -> Decimal? {
        guard value.isFinite else { return nil }
        let rounded = BoostInputAssembly.roundHalfUp(value, places)
        return Decimal(string: String(format: "%.\(places)f", rounded))
    }
}
