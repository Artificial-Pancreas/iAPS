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
        var source = try InsulinHistorySource(
            profile: profile, pumpHistory: pumpHistory, autosens: autosens, clock: clock, timeZone: timeZone
        )
        return try source.history(zeroTempDuration: zeroTempDuration)
    }
}

extension Oref0 {
    /// The size of a temp basal step, units.
    static let tempBasalStep = 0.05

    /// What `insulinHistory` works from, read once for any number of zero temps: the records of the pump
    /// history up to the clock, and the basal schedule.
    struct InsulinHistorySource {
        /// The clock, milliseconds since 1970.
        private let now: Double
        /// In the pump history's order.
        private let boluses: [InsulinDose]
        /// As recorded, in the pump history's order. A rate the record lacks is NaN.
        private let tempBasals: [TempBasalPiece]
        private let suspensions: PumpSuspensions
        private let suspendZerosIOB: Bool
        /// nil for an empty schedule: `currentBasal` stands in for it.
        private let schedule: ProfileLookup.BasalRates?
        private let currentBasal: Double
        /// The factor of the scheduled basal; nil for none.
        private let ratio: Double?
        private var wallClock: WallClockMinutes

        /// Throws `InsulinHistoryError.basalRateBelowMinimum`.
        init(profile: Profile, pumpHistory: [PumpHistoryEvent], autosens: Autosens?, clock: Date, timeZone: TimeZone) throws {
            if profile.basalProfile.isEmpty {
                schedule = nil
            } else {
                do {
                    schedule = try ProfileLookup.BasalRates(profile.basalProfile)
                } catch {
                    // the only way a schedule that is not empty is rejected
                    throw InsulinHistoryError.basalRateBelowMinimum
                }
            }
            currentBasal = profile.currentBasal
            suspendZerosIOB = profile.suspendZerosIOB
            ratio = scheduledBasalRatio(profile: profile, autosens: autosens)
            wallClock = WallClockMinutes(timeZone: timeZone)

            let now = clock.millisecondsAsEncoded
            self.now = now
            suspensions = PumpSuspensions(pumpHistory: pumpHistory, now: now)

            var boluses: [InsulinDose] = []
            var tempBasals: [TempBasalPiece] = []
            // only a bolus or a temp basal is read, so only these can be read twice
            var seenBoluses: Set<String> = []
            var seenTempBasals: Set<String> = []
            var durationRecords = TempBasalDurationRecords(pumpHistory: pumpHistory)
            for (index, event) in pumpHistory.enumerated() {
                let time = event.timestamp.millisecondsAsEncoded
                if time > now { continue }
                // oref0: the first of the records with one type and id is read, whatever else differs
                switch event.type {
                case .bolus:
                    guard seenBoluses.insert(event.id).inserted else { continue }
                    if let amount = event.amount {
                        boluses.append(InsulinDose(date: time, insulin: amount.double, kind: .bolus))
                    }
                case .tempBasal:
                    guard seenTempBasals.insert(event.id).inserted, event.temp != .percent else { continue }
                    // without a duration record: no duration, so no insulin, and the temp before it still ends here
                    let duration = durationRecords.record(ofTempBasalAt: index, time: time)?.durationMin?.double
                    tempBasals.append(TempBasalPiece(date: time, rate: event.rate?.double ?? .nan, duration: duration))
                default:
                    break
                }
            }
            self.boluses = boluses
            self.tempBasals = tempBasals
        }

        /// `insulinHistory` with a zero temp of `zeroTempDuration` minutes (nil: none).
        ///
        /// Throws `InsulinHistoryError.endlessTempBasalSteps`.
        mutating func history(zeroTempDuration: Double?) throws -> InsulinHistory {
            var tempBasals = tempBasals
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

            let boundaries = schedule?.minutes ?? []
            var pieces = tempBasals.flatMap { splitTimespan($0, atMinutes: boundaries, wallClock: &wallClock) }

            if suspendZerosIOB {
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
                    + suspended.flatMap { splitTimespan($0, atMinutes: boundaries, wallClock: &wallClock) }
            }
            pieces = pieces.stableSorted(by: \.date)

            var steps: [InsulinDose] = []
            for piece in pieces {
                guard let duration = piece.duration, duration > 0 else { continue }

                var scheduled = currentBasal
                if let schedule {
                    scheduled = schedule.rate(atMinutesOfDay: wallClock.minutesOfDay(atMilliseconds: piece.date))
                }
                if let ratio {
                    scheduled *= ratio
                }
                let netRate = piece.rate - scheduled
                let stepSize = netRate < 0 ? -tempBasalStep : tempBasalStep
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
    }
}

private extension Oref0 {
    /// The duration records of the temp basals of a pump history.
    private struct TempBasalDurationRecords {
        let pumpHistory: [PumpHistoryEvent]
        /// The first duration record of each instant; made when one is looked for.
        private var firstByTime: [Double: Int]?

        init(pumpHistory: [PumpHistoryEvent]) {
            self.pumpHistory = pumpHistory
        }

        /// The duration record of the temp basal at `index`, one of the same `time` (the temp basal's,
        /// milliseconds since 1970): the record right before it, else the first one anywhere in the history
        /// (after now or repeated as well).
        mutating func record(ofTempBasalAt index: Int, time: Double) -> PumpHistoryEvent? {
            if index > 0 {
                let previous = pumpHistory[index - 1]
                if previous.type == .tempBasalDuration, previous.timestamp.millisecondsAsEncoded == time {
                    return previous
                }
            }
            if firstByTime == nil {
                var first: [Double: Int] = [:]
                for (index, event) in pumpHistory.enumerated() where event.type == .tempBasalDuration {
                    let time = event.timestamp.millisecondsAsEncoded
                    if first[time] == nil { first[time] = index }
                }
                firstByTime = first
            }
            return firstByTime?[time].map { pumpHistory[$0] }
        }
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
}

private extension Array {
    /// Ascending; elements of the same key keep their order.
    func stableSorted(by key: (Element) -> Double) -> [Element] {
        enumerated()
            .sorted { key($0.element) != key($1.element) ? key($0.element) < key($1.element) : $0.offset < $1.offset }
            .map(\.element)
    }
}
