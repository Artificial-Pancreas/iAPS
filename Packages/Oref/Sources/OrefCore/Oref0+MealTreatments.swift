import Foundation

package extension Oref0 {
    /// A carb entry or a pump record, as the carbs on board read it.
    struct MealTreatment: Equatable, Sendable {
        package enum Source: Equatable, Sendable {
            /// A carb entry.
            case entered
            case bolusWizard
            case journal
        }

        /// Milliseconds since 1970.
        package var time: Double
        /// Grams; nil for a record without them.
        package var carbs: Double?
        /// Where `carbs` come from; nil for a bolus.
        package var source: Source?
        /// Whether a bolus with an amount: a bolus wizard's carbs count only next to one.
        package var hasBolus: Bool

        package init(time: Double, carbs: Double?, source: Source?, hasBolus: Bool = false) {
            self.time = time
            self.carbs = carbs
            self.source = source
            self.hasBolus = hasBolus
        }
    }

    /// The meals of the carb entries and the pump history (oref0 `lib/meal/history.js`), in the order found:
    /// the carb entries in their order, the boluses and journal carbs in the pump history's, then the bolus
    /// wizards'.
    ///
    /// A record under 2 s from one found before it with carbs (with a bolus, for a bolus) is left out: of carb
    /// entries under 2 s apart the first in `carbs` counts. A bolus wizard's carbs count only with a bolus
    /// under 2 s from them. Every bolus is read, those after the clock as well.
    static func mealTreatments(carbs: [CarbRecord], pumpHistory: [PumpHistoryRecord]) -> [MealTreatment] {
        var treatments: [MealTreatment] = []
        func isNear(_ time: Double, where matches: (MealTreatment) -> Bool) -> Bool {
            treatments.contains { matches($0) && $0.time > time - 2000 && $0.time < time + 2000 }
        }
        func hasCarbs(_ treatment: MealTreatment) -> Bool {
            treatment.carbs != nil
        }

        for entry in carbs where entry.carbs != 0 && !entry.carbs.isNaN {
            let time = entry.date.millisecondsAsEncoded
            if !isNear(time, where: hasCarbs) {
                treatments.append(MealTreatment(time: time, carbs: entry.carbs, source: .entered))
            }
        }

        var bolusWizards: [PumpHistoryRecord] = []
        for record in pumpHistory {
            let time = record.timestamp.millisecondsAsEncoded
            switch record.kind {
            case .bolus:
                if !isNear(time, where: \.hasBolus) {
                    treatments.append(MealTreatment(time: time, carbs: nil, source: nil, hasBolus: record.amount != nil))
                }
            case .bolusWizard:
                // after the boluses: its carbs count only next to one
                bolusWizards.append(record)
            case .journalCarbs:
                guard let carbInput = record.carbInput, carbInput > 0 else { continue }
                if !isNear(time, where: hasCarbs) {
                    treatments.append(MealTreatment(time: time, carbs: carbInput, source: .journal))
                }
            default:
                break
            }
        }

        for record in bolusWizards {
            let time = record.timestamp.millisecondsAsEncoded
            if !isNear(time, where: hasCarbs), isNear(time, where: \.hasBolus) {
                // oref0: carbs of 0 g still keep a later bolus wizard's out
                treatments.append(MealTreatment(time: time, carbs: record.carbInput, source: .bolusWizard))
            }
        }
        return treatments
    }
}
