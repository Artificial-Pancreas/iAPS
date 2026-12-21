import Foundation
import SwiftUI

enum DataTable {
    enum Config {}

    enum Mode: String, Hashable, Identifiable, CaseIterable {
        case treatments
        case glucose
        case events

        var id: String { rawValue }

        var name: String {
            switch self {
            case .treatments:
                return NSLocalizedString("Treatments", comment: "History Mode")
            case .glucose:
                return NSLocalizedString("Glucose", comment: "History Mode")
            case .events:
                return NSLocalizedString("Events", comment: "History Mode")
            }
        }
    }

    enum DataType: String, Equatable {
        case carbs
        case bolus
        case tempBasal
        case tempTarget
        case overrideStarted
        case overrideEnded
        case suspend
        case resume

        var isOverride: Bool { self == .overrideStarted || self == .overrideEnded }

        var symbolName: String {
            switch self {
            case .overrideStarted, .overrideEnded:
                return "person.fill"
            case .tempTarget:
                return "target"
            default:
                return "circle.fill"
            }
        }

        var name: String {
            switch self {
            case .carbs:
                return NSLocalizedString("Carbs", comment: "Treatment type")
            case .bolus:
                return NSLocalizedString("Bolus", comment: "Treatment type")
            case .tempBasal:
                return NSLocalizedString("Temp Basal", comment: "Treatment type")
            case .tempTarget:
                return NSLocalizedString("Temp Target", comment: "Treatment type")
            case .overrideStarted:
                return NSLocalizedString("Override", comment: "Treatment type; override activation")
            case .overrideEnded:
                return NSLocalizedString("Override Ended", comment: "Treatment type; recorded end of an override")
            case .suspend:
                return NSLocalizedString("Suspend", comment: "Treatment type")
            case .resume:
                return NSLocalizedString("Resume", comment: "Treatment type")
            }
        }
    }

    /// One History row per override. A recorded stop updates the row's sort date.
    /// No managed objects cross the background Core Data context's queue.
    struct OverrideEvent: Sendable {
        let id: String
        let date: Date
        let startDate: Date?
        let enabled: Bool
        let presetName: String?
        let percentage: Decimal?
        let duration: Decimal?
        let indefinite: Bool

        func treatment(units: GlucoseUnits) -> Treatment {
            Treatment(
                units: units,
                type: enabled ? .overrideStarted : .overrideEnded,
                date: date,
                creationDate: startDate ?? date,
                amount: percentage,
                duration: duration,
                id: id,
                note: presetName,
                overrideIndefinite: indefinite
            )
        }
    }

    class Treatment: Identifiable, Hashable, Equatable {
        let id: String
        let idPumpEvent: String?
        let units: GlucoseUnits
        let type: DataType
        let date: Date
        let creationDate: Date
        let amount: Decimal?
        let secondAmount: Decimal?
        let duration: Decimal?
        let isFPU: Bool?
        let fpuID: String?
        let note: String?
        let isSMB: Bool?
        let isExternal: Bool?
        let overrideIndefinite: Bool

        private var numberFormatter: NumberFormatter {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.maximumFractionDigits = 2
            return formatter
        }

        private var mealFormatter: NumberFormatter {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.maximumFractionDigits = 1
            return formatter
        }

        private var tempTargetFormater: NumberFormatter {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.maximumFractionDigits = 1
            return formatter
        }

        init(
            units: GlucoseUnits,
            type: DataType,
            date: Date,
            creationDate: Date,
            amount: Decimal? = nil,
            secondAmount: Decimal? = nil,
            duration: Decimal? = nil,
            id: String? = nil,
            idPumpEvent: String? = nil,
            isFPU: Bool? = nil,
            fpuID: String? = nil,
            note: String? = nil,
            isSMB: Bool? = nil,
            isExternal: Bool? = nil,
            overrideIndefinite: Bool = false
        ) {
            self.units = units
            self.type = type
            self.date = date
            self.creationDate = creationDate
            self.amount = amount
            self.secondAmount = secondAmount
            self.duration = duration
            self.id = id ?? UUID().uuidString
            self.idPumpEvent = idPumpEvent
            self.isFPU = isFPU
            self.fpuID = fpuID
            self.note = note
            self.isSMB = isSMB
            self.isExternal = isExternal
            self.overrideIndefinite = overrideIndefinite
        }

        static func == (lhs: Treatment, rhs: Treatment) -> Bool {
            lhs.id == rhs.id
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(id)
        }

        var amountText: String {
            guard let amount = amount else {
                return type.isOverride ? (note ?? "") : ""
            }

            if !type.isOverride, amount == 0, duration == 0 {
                return NSLocalizedString("Cancel temp", comment: "Cancel temp basal")
            }

            switch type {
            case .carbs:
                return mealFormatter
                    .string(from: amount as NSNumber) ?? "" + NSLocalizedString(" g", comment: "gram of carbs")
            case .bolus:
                var bolusText = " "
                if isSMB ?? false {}
                else if isExternal ?? false {
                    bolusText += NSLocalizedString("External", comment: "External Insulin")
                } else {
                    bolusText += NSLocalizedString("Manual", comment: "Manual Bolus")
                }

                return numberFormatter
                    .string(from: amount as NSNumber) ?? "" + NSLocalizedString(" U", comment: "Insulin unit") + bolusText
            case .tempBasal:
                return numberFormatter
                    .string(from: amount as NSNumber) ?? "" + NSLocalizedString(" U/hr", comment: "Unit insulin per hour")
            case .tempTarget:
                var converted = amount
                if units == .mmolL {
                    converted = converted.asMmolL
                }

                guard var secondAmount = secondAmount else {
                    return numberFormatter
                        .string(from: converted as NSNumber)! + " " + NSLocalizedString(units.rawValue, comment: "Glucose unit")
                }
                if units == .mmolL {
                    secondAmount = secondAmount.asMmolL
                }

                return tempTargetFormater.string(from: converted as NSNumber)! + " - " + tempTargetFormater
                    .string(from: secondAmount as NSNumber)! + " " + NSLocalizedString(units.rawValue, comment: "Glucose unit")
            case .overrideStarted, .overrideEnded:
                let percent = numberFormatter.string(from: amount as NSNumber).map { $0 + "%" }
                return [note, percent].compactMap { $0 }.joined(separator: " · ")
            case .resume,
                 .suspend:
                return type.name
            }
        }

        var color: Color {
            switch type {
            case .carbs:
                return .loopYellow
            case .bolus:
                return Color.insulin
            case .tempBasal:
                return Color.insulin.opacity(0.4)
            case .tempTarget:
                return .loopGreen
            case .overrideStarted, .overrideEnded:
                return .purple
            case .resume, .suspend:
                return .loopGray
            }
        }

        var durationText: String? {
            if type == .overrideStarted, overrideIndefinite {
                return NSLocalizedString("Indefinite", comment: "Override with no planned end")
            }
            if type.isOverride {
                guard let duration, duration >= 0,
                      let formatted = numberFormatter.string(from: duration as NSNumber)
                else { return nil }
                let minutes = formatted + NSLocalizedString(" min", comment: "Minutes abbreviation")
                if type == .overrideStarted {
                    return String(format: NSLocalizedString("%@ planned", comment: "Planned override duration"), minutes)
                }
                return String(format: NSLocalizedString("%@ elapsed", comment: "Recorded override duration"), minutes)
            }
            guard let duration = duration, duration > 0 else {
                return nil
            }
            return numberFormatter
                .string(from: duration as NSNumber)! + NSLocalizedString(" min", comment: "Minutes abbreviation")
        }
    }

    /// newest -> oldest, the glucose list with the periods of missed readings
    enum GlucoseRow: Identifiable {
        case reading(Glucose)
        case gap(GlucoseGap)

        var id: String {
            switch self {
            case let .reading(glucose):
                return glucose.id
            case let .gap(gap):
                return "gap-\(gap.start.timeIntervalSince1970)"
            }
        }
    }

    class Glucose: Identifiable, Hashable, Equatable {
        static func == (lhs: DataTable.Glucose, rhs: DataTable.Glucose) -> Bool {
            lhs.glucose == rhs.glucose
        }

        let glucose: BloodGlucose

        init(glucose: BloodGlucose) {
            self.glucose = glucose
        }

        var id: String { glucose.id }
    }
}

protocol DataTableProvider: Provider {}
