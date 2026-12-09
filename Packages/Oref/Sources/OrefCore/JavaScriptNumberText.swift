import Foundation

extension Double {
    /// The number as JavaScript writes it (`String(x)`, `"" + x`): the shortest digits that read back as this
    /// double, plainly from 1e-6 up to below 1e21 (`0.000001`, `120`, `1.25`), with an exponent outside
    /// (`1e-7`, `1.5e+21`); `NaN`, `Infinity`, `-Infinity`; `0` for both zeros.
    package var javaScriptText: String {
        if isNaN { return "NaN" }
        if isInfinite { return self < 0 ? "-Infinity" : "Infinity" }
        if self == 0 { return "0" }
        let (digits, exponent) = Self.shortestDigits(of: abs(self))
        let text = Self.javaScriptLayout(digits: digits, exponent: exponent)
        return self < 0 ? "-" + text : text
    }

    /// The shortest digits of a positive finite double, without leading or trailing zeros, and `n` such that
    /// the double is `0.digits × 10^n`.
    private static func shortestDigits(of magnitude: Double) -> (digits: [Character], exponent: Int) {
        // `description` writes the shortest digits that read back as the double, plainly or with an exponent
        let description = magnitude.description
        let parts = description.split(separator: "e", maxSplits: 1)
        let mantissa = parts[0]
        let power = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
        var digits: [Character] = []
        var whole = 0
        var seenPoint = false
        for character in mantissa {
            if character == "." {
                seenPoint = true
            } else {
                digits.append(character)
                if !seenPoint { whole += 1 }
            }
        }
        var exponent = whole + power
        let leadingZeros = digits.prefix { $0 == "0" }.count
        digits.removeFirst(leadingZeros)
        exponent -= leadingZeros
        while digits.last == "0" {
            digits.removeLast()
        }
        return (digits, exponent)
    }

    /// `0.digits × 10^exponent` laid out as ECMAScript's Number::toString does.
    private static func javaScriptLayout(digits: [Character], exponent n: Int) -> String {
        let k = digits.count
        if k <= n, n <= 21 {
            return String(digits) + String(repeating: "0", count: n - k)
        }
        if 0 < n, n <= 21 {
            return String(digits[..<n]) + "." + String(digits[n...])
        }
        if -6 < n, n <= 0 {
            return "0." + String(repeating: "0", count: -n) + String(digits)
        }
        let power = n - 1
        let sign = power < 0 ? "-" : "+"
        let mantissa = k == 1 ? String(digits) : String(digits[0]) + "." + String(digits[1...])
        return mantissa + "e" + sign + String(abs(power))
    }
}
