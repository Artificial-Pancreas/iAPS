import Foundation

public extension Oref0 {
    /// Carbs on board (oref0 `lib/meal/index.js`, `total.js`): the carbs of the maximum absorption time (6 h
    /// unless set), how much of them is still to absorb, and the deviations of the last 45 minutes.
    ///
    /// The meals are those of `mealTreatments`; `carbs` are read in their order, which decides only which
    /// of two entries under 2 s apart counts. Each meal of that time up to the clock (the clock included), at
    /// least 1 g, newest first, adds its carbs and is absorbed from its time on, through the glucose readings
    /// (`CarbAbsorption`). The oldest meals that do not raise the carbs on board are left out of the carbs
    /// counted. The carbs on board are held at `maxCOB`, and are 0 without a current deviation.
    ///
    /// The insulin is that of `insulinHistory` up to the clock, without a zero temp ahead. `glucose` newest
    /// first; `clock` counts in the whole milliseconds of its JSON text (`Date.millisecondsAsEncoded`).
    ///
    /// Throws `InsulinHistoryError`, `MealError`, and `ProfileLookupError.emptyISFSchedule` when the
    /// deviations need it.
    static func meal(
        settings: MealSettings,
        pumpHistory: [PumpHistoryRecord],
        carbs: [CarbRecord],
        glucose: [GlucoseReading],
        clock: Date,
        timeZone: TimeZone
    ) throws -> MealResult {
        let now = clock.millisecondsAsEncoded
        let history = try insulinHistory(
            settings: settings.insulin, pumpHistory: pumpHistory, clock: clock, zeroTempDuration: nil, timeZone: timeZone
        )
        var absorption = CarbAbsorption(settings: settings, readings: glucose, history: history, timeZone: timeZone)

        // newest first; those of one instant in the order found
        let treatments = mealTreatments(carbs: carbs, pumpHistory: pumpHistory).enumerated()
            .sorted { $0.element.time != $1.element.time ? $0.element.time > $1.element.time : $0.offset < $1.offset }
            .map(\.element)

        var total = 0.0
        var entered = 0.0
        var bolusWizard = 0.0
        var journal = 0.0
        var bwFound = false
        var lastCarbTime = 0.0
        var mealCOB = 0.0
        var toRemove = 0.0
        var enteredToRemove = 0.0
        var bolusWizardToRemove = 0.0
        var journalToRemove = 0.0
        let windowStart = now - settings.maxMealAbsorptionMilliseconds
        for treatment in treatments where treatment.time > windowStart && treatment.time <= now {
            guard let carbs = treatment.carbs, carbs >= 1 else { continue }
            switch treatment.source {
            case .entered: entered += carbs
            case .bolusWizard:
                bolusWizard += carbs
                bwFound = true
            case .journal: journal += carbs
            case nil: break
            }
            total += carbs
            lastCarbTime = Double.propagatingMax(lastCarbTime, treatment.time)

            let absorbed = try absorption.pass(mealTime: treatment.time, ciTime: .nan).carbsAbsorbed
            let treatmentCOB = Double.propagatingMax(0, total - absorbed)
            if !treatmentCOB.isNaN {
                mealCOB = Double.propagatingMax(mealCOB, treatmentCOB)
            }
            if treatmentCOB < mealCOB {
                toRemove += carbs
                switch treatment.source {
                case .entered: enteredToRemove += carbs
                case .bolusWizard: bolusWizardToRemove += carbs
                case .journal: journalToRemove += carbs
                case nil: break
                }
            } else {
                // oref0: the journal's carbs to remove are kept
                toRemove = 0
                enteredToRemove = 0
                bolusWizardToRemove = 0
            }
        }
        total -= toRemove
        entered -= enteredToRemove
        bolusWizard -= bolusWizardToRemove
        journal -= journalToRemove

        let current = try absorption.pass(mealTime: windowStart, ciTime: now)
        if !settings.maxCOB.isNaN {
            mealCOB = Double.propagatingMin(settings.maxCOB, mealCOB)
        }
        if current.currentDeviation == nil {
            mealCOB = 0
        }

        return MealResult(
            carbs: total.roundedToThousandths,
            nsCarbs: entered.roundedToThousandths,
            bwCarbs: bolusWizard.roundedToThousandths,
            journalCarbs: journal.roundedToThousandths,
            mealCOB: mealCOB.roundHalfUpSigned,
            currentDeviation: current.currentDeviation.map { ($0 * 100).roundHalfUpSigned / 100 },
            maxDeviation: (current.maxDeviation * 100).roundHalfUpSigned / 100,
            minDeviation: (current.minDeviation * 100).roundHalfUpSigned / 100,
            slopeFromMaxDeviation: current.slopeFromMaxDeviation.roundedToThousandths,
            slopeFromMinDeviation: current.slopeFromMinDeviation.roundedToThousandths,
            allDeviations: current.allDeviations,
            lastCarbTime: lastCarbTime,
            bwFound: bwFound
        )
    }
}

private extension Double {
    var roundedToThousandths: Double {
        (self * 1000).roundHalfUpSigned / 1000
    }
}
