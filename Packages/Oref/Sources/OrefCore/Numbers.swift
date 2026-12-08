import Foundation

// Inputs are converted from `Decimal` to `Double` once; all rounding is done in `Double`.

extension Decimal {
    /// The nearest `Double`, via the decimal text (`NSDecimalNumber.doubleValue` can be a few ulps off).
    package var double: Double {
        Double(description) ?? .nan
    }
}

extension Double {
    /// To the nearest integer, halves towards +∞ (`-2.5` → `-2`): JavaScript's `Math.round`.
    package var roundHalfUp: Double {
        // not `(self + 0.5).rounded(.down)`: the sum is not exact for the double just below 0.5
        let floor = rounded(.down)
        return self - floor >= 0.5 ? floor + 1 : floor
    }

    /// To `digits` decimal places, halves towards +∞.
    package func roundToScale(_ digits: Int) -> Double {
        let scale = pow(10, Double(digits))
        return (self * scale).roundHalfUp / scale
    }

    /// The double's shortest digits (`0.07`, not `0.07000000000000001024`).
    /// 0 for what a `Decimal` cannot hold: a non-finite value, a magnitude of 1e128 or more, a non-zero one
    /// below 1e-112.
    package var decimal: Decimal {
        guard isFinite, let decimal = Decimal(string: description, locale: posix), !decimal.isNaN else { return 0 }
        return decimal
    }
}

private let posix = Locale(identifier: "en_US_POSIX")
