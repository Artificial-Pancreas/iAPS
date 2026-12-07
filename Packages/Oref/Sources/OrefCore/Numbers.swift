import Foundation

// Inputs are converted from `Decimal` to `Double` once; all rounding is done in `Double`.

extension Decimal {
    /// The nearest `Double`, via the decimal text (`NSDecimalNumber.doubleValue` can be a few ulps off).
    package var double: Double {
        Double(description) ?? .nan
    }
}

extension Double {
    /// To the nearest integer, halves towards +∞ (`-2.5` → `-2`).
    package var roundHalfUp: Double {
        (self + 0.5).rounded(.down)
    }

    /// To `digits` decimal places, halves towards +∞.
    package func roundToScale(_ digits: Int) -> Double {
        let scale = pow(10, Double(digits))
        return (self * scale).roundHalfUp / scale
    }
}
