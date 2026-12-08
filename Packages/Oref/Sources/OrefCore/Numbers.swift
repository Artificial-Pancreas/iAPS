import Foundation

// Inputs are converted from `Decimal` to `Double` once; all rounding is done in `Double`.

extension Decimal {
    /// The nearest `Double`, via the decimal text (`NSDecimalNumber.doubleValue` can be a few ulps off).
    package var double: Double {
        // a whole number below 2^53 times or over a power of ten up to 10^22: all three are exact doubles,
        // so the one operation rounds as reading the text does
        if let significand = smallSignificand, abs(Int(_exponent)) < powersOfTen.count {
            let magnitude = _exponent < 0
                ? Double(significand) / powersOfTen[-Int(_exponent)]
                : Double(significand) * powersOfTen[Int(_exponent)]
            return _isNegative != 0 ? -magnitude : magnitude
        }
        return Double(description) ?? .nan
    }

    /// The digits as a whole number, when they are not zero and a `Double` holds them exactly.
    private var smallSignificand: UInt64? {
        guard (1 ... 4).contains(_length) else { return nil }
        var significand = UInt64(_mantissa.0)
        if _length > 1 { significand |= UInt64(_mantissa.1) << 16 }
        if _length > 2 { significand |= UInt64(_mantissa.2) << 32 }
        if _length > 3 { significand |= UInt64(_mantissa.3) << 48 }
        return significand != 0 && significand < 1 << 53 ? significand : nil
    }
}

/// 10^0 … 10^22: the powers of ten a `Double` holds exactly.
private let powersOfTen: [Double] = [
    1E0, 1E1, 1E2, 1E3, 1E4, 1E5, 1E6, 1E7, 1E8, 1E9, 1E10, 1E11, 1E12, 1E13, 1E14, 1E15, 1E16, 1E17, 1E18, 1E19, 1E20,
    1E21, 1E22
]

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
        // a number of at most 4 decimals and 15 digits: the only one that short this double is the nearest to,
        // so its shortest digits are these
        let tenThousandths = (self * 10000).rounded()
        if tenThousandths != 0, abs(tenThousandths) < 1E15, tenThousandths / 10000 == self {
            return Decimal(
                sign: tenThousandths < 0 ? .minus : .plus, exponent: -4, significand: Decimal(UInt64(abs(tenThousandths)))
            )
        }
        guard isFinite, let decimal = Decimal(string: description, locale: posix), !decimal.isNaN else { return 0 }
        return decimal
    }
}

private let posix = Locale(identifier: "en_US_POSIX")
