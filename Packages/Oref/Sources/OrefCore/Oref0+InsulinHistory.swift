import Foundation
import OrefModels

/// Why the insulin of a pump history could not be worked out.
public enum InsulinHistoryError: Error, Equatable, Sendable {
    /// A temp basal comes out as an endless number of 0.05 U steps: its amount is beyond what a `Double`
    /// holds (a scheduled basal, ratio, rate or duration near the largest number there is).
    /// oref0 would not return.
    case endlessTempBasalSteps
    /// A rate of the basal schedule is below `ProfileLookup.minimumBasalRate`, wherever it is and whatever
    /// the pump history: there is no scheduled basal to count a temp basal against.
    case basalRateBelowMinimum
}

package extension Oref0 {
    /// The insulin of a pump history: what was given, and the temp basals it was given by.
    struct InsulinHistory: Equatable, Sendable {
        /// Boluses and temp basal steps, oldest first; those of one instant boluses first, each group in the
        /// order it was made in (boluses: the pump history's).
        package var doses: [InsulinDose]
        /// The temp basals as recorded, oldest first (those of one instant in the pump history's order), each
        /// ending where the next starts at the latest, the zero temp at a minute past now among them.
        /// Not split, and not changed by suspensions. A rate the record lacks is NaN.
        package var tempBasals: [TempBasalPiece]

        package init(doses: [InsulinDose], tempBasals: [TempBasalPiece]) {
            self.doses = doses
            self.tempBasals = tempBasals
        }
    }

    /// The insulin given up to `clock`, from the pump history (oref0 `lib/iob/history.js`).
    ///
    /// Boluses count whole. A temp basal counts as its difference from the scheduled basal, in steps of
    /// 0.05 U (negative below the schedule) spread evenly over it. For that it is cut where a later temp
    /// starts, split at the boundaries of the basal schedule in `timeZone` and, with `suspendZerosIOB`,
    /// around the pump's suspensions, which then count as temp basals of 0 U/h themselves.
    ///
    /// A zero temp starts a minute past the clock, so that a running temp ends there; it lasts
    /// `zeroTempDuration` minutes (nil: none).
    ///
    /// The scheduled basal is scaled by the exercise-mode ratio of a high temp target, otherwise by the
    /// `autosens` ratio. Every rate of a schedule that is not empty must be at least
    /// `ProfileLookup.minimumBasalRate`; an empty one is not checked (`currentBasal` stands in for it).
    ///
    /// `pumpHistory` is read in any order. A record later than the clock is left out, a suspend or resume
    /// as well, and a record repeated (same type and id) is read once. `clock` counts in the whole
    /// milliseconds of its JSON text.
    ///
    /// Throws `InsulinHistoryError`.
    static func insulinHistory(
        profile: Profile,
        pumpHistory: [PumpHistoryEvent],
        autosens: Autosens?,
        clock: Date,
        zeroTempDuration: Double? = nil,
        timeZone: TimeZone
    ) throws -> InsulinHistory {
        guard !ProfileLookup.hasBasalRateBelowMinimum(profile.basalProfile) else {
            throw InsulinHistoryError.basalRateBelowMinimum
        }

        let now = clock.millisecondsAsEncoded
        let suspensions = PumpSuspensions(pumpHistory: pumpHistory, now: now)

        var boluses: [InsulinDose] = []
        var tempBasals: [TempBasalPiece] = []
        var seenRecords: Set<RecordKey> = []
        for (index, event) in pumpHistory.enumerated() {
            let time = event.timestamp.millisecondsAsEncoded
            if time > now { continue }
            // oref0: the first of the records with one type and id is read, whatever else differs
            guard seenRecords.insert(RecordKey(type: event.type, id: event.id)).inserted else { continue }

            switch event.type {
            case .bolus:
                if let amount = event.amount {
                    boluses.append(InsulinDose(date: time, insulin: amount.double, kind: .bolus))
                }
            case .tempBasal where event.temp != .percent:
                // without a duration record: no duration, so no insulin, and the temp before it still ends here
                let duration = tempBasalDurationRecord(in: pumpHistory, at: index)?.durationMin?.double
                tempBasals.append(TempBasalPiece(date: time, rate: event.rate?.double ?? .nan, duration: duration))
            default:
                break
            }
        }
        // a running temp ends here; a minute ahead for clock skew
        tempBasals.append(TempBasalPiece(date: now + 60 * 1000, rate: 0, duration: zeroTempDuration ?? 0))

        tempBasals = tempBasals.stableSorted(by: \.date)
        for index in tempBasals.indices.dropLast() {
            let next = tempBasals[index + 1].date
            // a temp of the same instant as the next is left with no time
            if tempBasals[index].date + (tempBasals[index].duration ?? .nan) * 60 * 1000 > next {
                tempBasals[index].duration = (next - tempBasals[index].date) / 60 / 1000
            }
        }

        let boundaries = profile.basalProfile.map(\.minutes)
        var pieces = tempBasals.flatMap { splitTimespan($0, atMinutes: boundaries, timeZone: timeZone) }

        if profile.suspendZerosIOB {
            // nothing but the schedule's basal is taken away while suspended: a temp of 0 U/h
            var suspended = suspensions.suspensions
                .filter { $0.duration != nil }
                .map { TempBasalPiece(date: $0.date, rate: 0, duration: $0.duration) }
            // oref0: 8 h back, whatever the duration of insulin action
            let longestActionAgo = now - 8 * 60 * 60 * 1000
            if let resume = suspensions.priorSuspensionEnd, longestActionAgo < resume {
                suspended.append(
                    TempBasalPiece(date: longestActionAgo, rate: 0, duration: (resume - longestActionAgo) / 60 / 1000)
                )
            }
            if let suspend = suspensions.currentSuspensionStart {
                suspended.append(TempBasalPiece(date: suspend, rate: 0, duration: (now - suspend) / 60 / 1000))
            }
            pieces = pieces.flatMap { splitAroundSuspends($0, suspensions, now: now) }
                + suspended.flatMap { splitTimespan($0, atMinutes: boundaries, timeZone: timeZone) }
        }
        pieces = pieces.stableSorted(by: \.date)

        let ratio = scheduledBasalRatio(profile: profile, autosens: autosens)
        var steps: [InsulinDose] = []
        for piece in pieces {
            guard let duration = piece.duration, duration > 0 else { continue }

            var scheduled = try scheduledBasal(profile: profile, at: LocalClock(milliseconds: piece.date, timeZone: timeZone))
            if let ratio {
                scheduled *= ratio
            }
            let netRate = piece.rate - scheduled
            let stepSize = netRate < 0 ? -0.05 : 0.05
            let netAmount = (netRate * duration * 10 / 6).roundHalfUp / 100
            let count = (netAmount / stepSize).roundHalfUp
            if count == .infinity { throw InsulinHistoryError.endlessTempBasalSteps }
            let spacing = duration / count

            // NaN (a rate missing): no steps
            var step = 0.0
            while step < count {
                steps.append(InsulinDose(date: piece.date + step * spacing * 60 * 1000, insulin: stepSize, kind: .basal))
                step += 1
            }
        }

        return InsulinHistory(doses: (boluses + steps).stableSorted(by: \.date), tempBasals: tempBasals)
    }

    /// What makes a pump history record the same one wherever it is repeated.
    private struct RecordKey: Hashable {
        let type: EventType
        let id: String
    }

    /// The duration record of the temp basal at `index`, one of the same time: the record right before it,
    /// else the first one anywhere in the history (after now or repeated as well).
    private static func tempBasalDurationRecord(in pumpHistory: [PumpHistoryEvent], at index: Int) -> PumpHistoryEvent? {
        let time = pumpHistory[index].timestamp.millisecondsAsEncoded
        func isItsDuration(_ event: PumpHistoryEvent) -> Bool {
            event.type == .tempBasalDuration && event.timestamp.millisecondsAsEncoded == time
        }
        if index > 0, isItsDuration(pumpHistory[index - 1]) {
            return pumpHistory[index - 1]
        }
        return pumpHistory.first(where: isItsDuration)
    }

    /// What the scheduled basal is multiplied by; nil for nothing.
    ///
    /// In exercise mode with a temp target of 105 mg/dL or more: `c / (c + target − 100)`, where `c` is
    /// the half-basal exercise target (160 when 0) − 100, and `autosensMax` when that division has no
    /// meaning (`c * (c + target − 100)` is 0 or less); `autosensMax` at the most. Otherwise the autosens ratio.
    /// oref0: a ratio of 0 scales nothing, the exercise-mode one as well (autosens is not used instead).
    private static func scheduledBasalRatio(profile: Profile, autosens: Autosens?) -> Double? {
        let normalTarget = 100.0
        let target = (profile.minBG + profile.maxBG) / 2
        var halfBasalTarget = profile.halfBasalExerciseTarget
        if halfBasalTarget == 0 || halfBasalTarget.isNaN { halfBasalTarget = 160 }

        let ratio: Double
        if profile.exerciseMode, profile.temptargetSet == true, target >= normalTarget + 5 {
            let c = halfBasalTarget - normalTarget
            let divisor = c + target - normalTarget
            ratio = min(c * divisor <= 0 ? profile.autosensMax : c / divisor, profile.autosensMax)
        } else if let autosens {
            ratio = autosens.ratio.double
        } else {
            return nil
        }
        return ratio == 0 || ratio.isNaN ? nil : ratio
    }

    /// The schedule's rate at the wall-clock time; `currentBasal` when the schedule is empty.
    private static func scheduledBasal(profile: Profile, at clock: LocalClock) throws -> Double {
        if profile.basalProfile.isEmpty { return profile.currentBasal }
        do {
            return try ProfileLookup.basalRate(in: profile.basalProfile, at: clock)
        } catch {
            // the only way the lookup rejects a schedule that is not empty
            throw InsulinHistoryError.basalRateBelowMinimum
        }
    }
}

private extension Array {
    /// Ascending; elements of the same key keep their order.
    func stableSorted(by key: (Element) -> Double) -> [Element] {
        enumerated()
            .sorted { key($0.element) != key($1.element) ? key($0.element) < key($1.element) : $0.offset < $1.offset }
            .map(\.element)
    }
}
