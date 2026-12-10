import Foundation
import OrefCore
import OrefModels

public extension IAPSAlgorithm {
    /// One IOB calculation.
    typealias IOBCalculator = (
        _ settings: Oref0.IOBSettings,
        _ pumpHistory: [Oref0.PumpHistoryRecord],
        _ clock: Date,
        _ timeZone: TimeZone
    ) throws -> Oref0.IOBResult

    /// IOB as iAPS runs it (iAPS `prepare/iob.js`): against the basal schedule an override has scaled.
    ///
    /// With an override in use that scales basal by a percentage other than 100, every rate of
    /// `profile.basalProfile` is multiplied by percentage / 100 for this calculation (`overrideScaled`); nothing
    /// else in the profile changes (`currentBasal` neither). The product is taken in `Double` and not rounded.
    ///
    /// Every number goes from `Decimal` to `Double` and back here (`iobSettings`, `iobRecord`, `iobEntries`):
    /// `calculate` works in `Double` only.
    static func iob(
        profile: Profile,
        pumpHistory: [PumpHistoryEvent],
        autosens: Autosens?,
        clock: Date,
        timeZone: TimeZone,
        calculate: IOBCalculator = Oref0.iob
    ) throws -> [IOBEntry] {
        let settings = iobSettings(profile: profile, autosens: autosens)
        let result = try calculate(settings, pumpHistory.map(iobRecord), clock, timeZone)
        return iobEntries(result)
    }
}

extension IAPSAlgorithm {
    /// What the calculation reads of the profile and of autosens, the basal schedule scaled by the override.
    static func iobSettings(profile: Profile, autosens: Autosens?) -> Oref0.IOBSettings {
        let override = profile.dynamicVariables
        let percentage = override.overridePercentage.double
        let factor = override.useOverride && percentage != 100 && override.basal ? percentage / 100 : nil
        return insulinSettings(profile: profile, overrideFactor: factor, autosensRatio: autosens?.ratio.double)
    }

    /// What the insulin calculation reads of the profile, every rate of the basal schedule scaled by
    /// `overrideFactor` (`overrideScaled`; nil: as set).
    static func insulinSettings(profile: Profile, overrideFactor factor: Double?, autosensRatio: Double?) -> Oref0.IOBSettings {
        Oref0.IOBSettings(
            dia: profile.dia,
            curve: profile.curve,
            useCustomPeakTime: profile.useCustomPeakTime,
            insulinPeakTime: profile.insulinPeakTime,
            currentBasal: profile.currentBasal,
            basalSchedule: profile.basalProfile.map {
                var rate = $0.rate.double
                if let factor {
                    // as a `Decimal` holds the product: 0 for one that is not finite or is 1e128 or more
                    rate = overrideScaled(rate, by: factor).decimal.double
                }
                return Oref0.BasalScheduleEntry(minutes: $0.minutes, rate: rate)
            },
            suspendZerosIOB: profile.suspendZerosIOB,
            exerciseMode: profile.exerciseMode,
            temptargetSet: profile.temptargetSet == true,
            minBG: profile.minBG,
            maxBG: profile.maxBG,
            halfBasalExerciseTarget: profile.halfBasalExerciseTarget,
            autosensMax: profile.autosensMax,
            autosensRatio: autosensRatio
        )
    }

    /// What the calculations read of a pump history record: of the numbers, the one its type has.
    /// A number the record lacks stays missing; one that is not a number is NaN.
    static func iobRecord(_ event: PumpHistoryEvent) -> Oref0.PumpHistoryRecord {
        switch event.type {
        case .bolus:
            Oref0.PumpHistoryRecord(kind: .bolus, id: event.id, timestamp: event.timestamp, amount: event.amount?.double)
        case .tempBasal:
            Oref0.PumpHistoryRecord(
                kind: .tempBasal, id: event.id, timestamp: event.timestamp, rate: event.rate?.double,
                isPercentTemp: event.temp == .percent
            )
        case .tempBasalDuration:
            Oref0.PumpHistoryRecord(
                kind: .tempBasalDuration, id: event.id, timestamp: event.timestamp, duration: event.durationMin?.double
            )
        case .pumpSuspend:
            Oref0.PumpHistoryRecord(kind: .pumpSuspend, id: event.id, timestamp: event.timestamp)
        case .pumpResume:
            Oref0.PumpHistoryRecord(kind: .pumpResume, id: event.id, timestamp: event.timestamp)
        case .bolusWizard:
            Oref0.PumpHistoryRecord(
                kind: .bolusWizard, id: event.id, timestamp: event.timestamp, carbInput: event.carbInput.map(Double.init)
            )
        case .journalCarbs:
            Oref0.PumpHistoryRecord(
                kind: .journalCarbs, id: event.id, timestamp: event.timestamp, carbInput: event.carbInput.map(Double.init)
            )
        case .rewind:
            Oref0.PumpHistoryRecord(kind: .rewind, id: event.id, timestamp: event.timestamp)
        default:
            Oref0.PumpHistoryRecord(kind: .other, id: event.id, timestamp: event.timestamp)
        }
    }

    /// The entries of a result, one per tick. The first also has the time of the last bolus and the last temp
    /// basal; without a last temp only its `date` is set, to 0.
    /// A number a `Decimal` cannot hold (`Double.decimal`) is 0.
    static func iobEntries(_ result: Oref0.IOBResult) -> [IOBEntry] {
        result.ticks.enumerated().map { index, tick in
            let date = Date(millisecondsAsEncoded: tick.time)
            let first = index == 0
            return IOBEntry(
                iob: tick.total.iob.decimal,
                activity: tick.total.activity.decimal,
                basaliob: tick.total.basaliob.decimal,
                bolusiob: tick.total.bolusiob.decimal,
                netbasalinsulin: tick.total.netbasalinsulin.decimal,
                bolusinsulin: tick.total.bolusinsulin.decimal,
                iobWithZeroTemp: IOBEntry.WithZeroTemp(
                    iob: tick.withZeroTemp.iob.decimal,
                    activity: tick.withZeroTemp.activity.decimal,
                    basaliob: tick.withZeroTemp.basaliob.decimal,
                    bolusiob: tick.withZeroTemp.bolusiob.decimal,
                    netbasalinsulin: tick.withZeroTemp.netbasalinsulin.decimal,
                    bolusinsulin: tick.withZeroTemp.bolusinsulin.decimal,
                    time: date
                ),
                lastBolusTime: first ? UInt64(result.lastBolusTime) : nil,
                lastTemp: first ? lastTempEntry(result.lastTemp) : nil,
                time: date
            )
        }
    }

    private static func lastTempEntry(_ lastTemp: Oref0.IOBResult.LastTemp?) -> IOBEntry.LastTemp {
        guard let lastTemp else {
            return IOBEntry.LastTemp(rate: nil, timestamp: nil, started_at: nil, date: 0, duration: nil)
        }
        let start = Date(millisecondsAsEncoded: lastTemp.date)
        return IOBEntry.LastTemp(
            rate: lastTemp.rate.decimal,
            timestamp: start,
            started_at: start,
            date: lastTemp.date.decimal,
            duration: lastTemp.duration.decimal
        )
    }

    /// A basal rate scaled by an override: `rate * factor` (iAPS `common/utils.js`, `scaleBasalRate`).
    ///
    /// A rate the lookup accepts (at least `ProfileLookup.minimumBasalRate`) is not taken under that minimum by
    /// the override: a schedule with one rate under it is rejected whole, and the calculation throws.
    /// A rate that is already under the minimum, or not a number, is scaled as it is.
    static func overrideScaled(_ rate: Double, by factor: Double) -> Double {
        let scaled = rate * factor
        let minimum = ProfileLookup.minimumBasalRate
        return rate >= minimum && scaled < minimum ? minimum : scaled
    }
}
