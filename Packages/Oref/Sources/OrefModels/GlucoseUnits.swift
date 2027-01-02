import Foundation

public enum GlucoseUnits: String, Codable, Equatable, Sendable {
    case mgdL = "mg/dL"
    case mmolL = "mmol/L"

    public static let exchangeRate: Decimal = 0.0555
}
