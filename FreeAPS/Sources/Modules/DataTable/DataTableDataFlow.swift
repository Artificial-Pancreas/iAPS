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
                return NSLocalizedString("Override (ended)", comment: "Treatment type; recorded end of an override")
            case .suspend:
                return NSLocalizedString("Suspend", comment: "Treatment type")
            case .resume:
                return NSLocalizedString("Resume", comment: "Treatment type")
            }
        }
    }

    /// A value snapshot in chronological order. Neither boundary is invented
    /// when only one record is available.
    struct OverrideEvent: Sendable {
        let id: String
        let startDate: Date?
        var recordedEnd: Date?
        let presetName: String?
        let percentage: Decimal?
        let plannedMinutes: Decimal?
        let indefinite: Bool

        /// Use one endpoint for ordering, the guide, the clock and elapsed time.
        /// Only cap a confirmed stop. Keep the actual recording time for display.
        var endDate: Date? {
            guard let recordedEnd, let startDate, !indefinite, let plannedMinutes,
                  plannedMinutes >= 0 else { return recordedEnd }
            let seconds = NSDecimalNumber(decimal: plannedMinutes).doubleValue * 60
            guard seconds.isFinite else { return recordedEnd }
            return min(recordedEnd, startDate.addingTimeInterval(seconds))
        }

        func treatment(units: GlucoseUnits) -> Treatment? {
            let end = endDate
            guard let date = end ?? startDate else { return nil }
            var duration = indefinite ? nil : plannedMinutes
            if let end {
                duration = startDate.map { Decimal(max(0, end.timeIntervalSince($0) / 60).rounded()) }
            }
            return Treatment(
                units: units,
                type: end == nil ? .overrideStarted : .overrideEnded,
                date: date,
                creationDate: startDate ?? date,
                amount: percentage,
                duration: duration,
                id: id,
                note: presetName,
                overrideIndefinite: end == nil && indefinite
            )
        }
    }

    struct TreatmentRow: Identifiable {
        enum Guide: Equatable {
            case none, heading
            case child(name: String?, last: Bool)
        }

        let item: Treatment
        var guide: Guide = .none
        var active = false
        var recordedEnd: Date?
        var id: String { item.id }

        var isChild: Bool {
            if case .child = guide { return true }
            return false
        }

        var title: String {
            active ? NSLocalizedString("Override (active)", comment: "History heading for an ongoing override") : item.type.name
        }

        /// OverrideStorage ends the previous override before starting another.
        /// Walk newest-first, keeping each treatment in its own original list row.
        static func timeline(
            _ treatments: [Treatment],
            overrides: [OverrideEvent],
            units: GlucoseUnits,
            since cutoff: Date,
            now: Date = Date()
        ) -> [TreatmentRow] {
            var remaining = treatments.sorted { $0.date > $1.date }[...]
            var rows: [TreatmentRow] = []

            for (index, event) in overrides.enumerated().reversed() {
                guard let item = event.treatment(units: units) else { continue }
                let active = event.recordedEnd == nil && index == overrides.count - 1
                guard active || item.date >= cutoff else { continue }

                // A treatment exactly at the stop is outside. Future entries are
                // also outside the open interval of a still-active override.
                while let next = remaining.first, active ? next.date > now : next.date >= item.date {
                    rows.append(TreatmentRow(item: remaining.removeFirst()))
                }
                let heading = rows.count
                rows.append(TreatmentRow(item: item, active: active, recordedEnd: event.recordedEnd))

                // An unmatched stop or older orphaned start cannot define a span.
                guard let start = event.startDate, active || event.recordedEnd != nil else { continue }
                while let next = remaining.first, next.date >= start {
                    let child = remaining.removeFirst()
                    let last = remaining.first.map { $0.date < start } ?? true
                    rows.append(TreatmentRow(item: child, guide: .child(name: event.presetName, last: last)))
                }
                if rows.count > heading + 1 {
                    rows[heading].guide = .heading
                }
            }
            rows.append(contentsOf: remaining.map { TreatmentRow(item: $0) })
            return rows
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
