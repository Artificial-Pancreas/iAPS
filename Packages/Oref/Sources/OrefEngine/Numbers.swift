import Foundation

// Inputs are converted from `Decimal` to `Double` once; all rounding is done in `Double`.

extension Decimal {
    /// The nearest `Double`, via the decimal text (`NSDecimalNumber.doubleValue` can be a few ulps off).
    var double: Double {
        Double(description) ?? .nan
    }
}

extension Double {
    /// To the nearest integer, halves towards +∞ (`-2.5` → `-2`).
    var roundHalfUp: Double {
        (self + 0.5).rounded(.down)
    }

    /// To `digits` decimal places, halves towards +∞.
    func roundToScale(_ digits: Int) -> Double {
        let scale = pow(10, Double(digits))
        return (self * scale).roundHalfUp / scale
    }

    /// The double's shortest digits (`0.07`, not `0.07000000000000001024`).
    /// The `0` fallback is unreachable after `validateInputs`, except for a non-zero magnitude below 1e-112.
    var decimal: Decimal {
        guard isFinite, let decimal = Decimal(string: description, locale: posix), !decimal.isNaN else { return 0 }
        return decimal
    }
}

private let posix = Locale(identifier: "en_US_POSIX")
