import Foundation
import OrefModels

typealias CarbRatios = OrefModels.CarbRatios
typealias CarbRatioEntry = OrefModels.CarbRatioEntry
typealias CarbUnit = OrefModels.CarbUnit

extension CarbRatios: JSON {}
extension CarbRatioEntry: JSON {}
extension CarbUnit: JSON {}

extension CarbRatios {
    static let initial = CarbRatios(units: .grams, schedule: [CarbRatioEntry(start: "00:00:00", offset: 0, ratio: 10)])
}

extension CarbRatios {
    /// The schedule in grams: each ratio becomes `12 / ratio` (as oref0 computes it), rounded half-up to 0.1 g/U
    /// (the editor's step), not clamped to the editor's range.
    /// nil if already in grams, or if a ratio is zero, negative or NaN.
    func convertedFromExchangesToGrams() -> CarbRatios? {
        guard units == .exchanges else { return nil }
        guard schedule.allSatisfy({ !$0.ratio.isNaN && $0.ratio > 0 }) else { return nil }
        return CarbRatios(
            units: .grams,
            schedule: schedule.map {
                CarbRatioEntry(start: $0.start, offset: $0.offset, ratio: Self.roundedToTenth(12 / $0.ratio))
            }
        )
    }

    private static func roundedToTenth(_ value: Decimal) -> Decimal {
        var value = value
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, 1, .plain)
        return rounded
    }
}
