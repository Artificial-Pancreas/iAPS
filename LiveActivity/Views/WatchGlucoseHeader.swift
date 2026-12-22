import SwiftUI

/// Glucose and trend for the watch header. The decimal separator is always drawn as ".".
struct WatchGlucoseDisplay: View {
    let bg: String
    let direction: String?
    let foreground: Color
    var weight: Font.Weight = .semibold
    var design: Font.Design = .rounded
    /// multiplies the font sizes; the watch app draws the header larger than the complication
    var scale: CGFloat = 1

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            let decimal = Self.decimalParts(of: bg)
            if decimal.count > 1 {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text(decimal[0]).font(.system(size: 28 * scale, weight: weight, design: design))
                    Text(verbatim: ".").font(.system(size: 20 * scale, weight: weight, design: design))
                    Text(decimal[1]).font(.system(size: 20 * scale, weight: weight, design: design))
                }
            } else {
                Text(bg)
                    .font(.system(size: 28 * scale, weight: weight, design: design))
            }

            if let direction {
                Text(direction)
                    .font(.system(size: 16 * scale))
            }
        }
        .foregroundStyle(foreground)
    }

    /// Split on whichever separator the preformatted value uses.
    private static func decimalParts(of string: String) -> [String] {
        let separators = [Locale.current.decimalSeparator, ".", ","].compactMap { $0 }
        guard let separator = separators.first(where: { string.contains($0) }) else { return [string] }
        return string.components(separatedBy: separator)
    }
}

/// IOB and COB for the watch header; COB is hidden at "0".
struct WatchIOBCOBDisplay: View {
    let iob: String
    let cob: String
    let foreground: Color
    var scale: CGFloat = 1

    @ViewBuilder var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 0.5) {
                Text(iob)
                    .font(.system(size: 19 * scale))
                    .tracking(-0.5)
                    .foregroundStyle(foreground)
                Text("U")
                    .font(.system(size: 19 * scale).smallCaps())
                    .foregroundStyle(foreground.opacity(0.7))
            }
            .fontWidth(.compressed)

            if cob != "0" {
                HStack(spacing: 0.5) {
                    Text(cob)
                        .font(.system(size: 19 * scale))
                        .tracking(-0.5)
                        .foregroundStyle(foreground)
                    Text("g")
                        .font(.system(size: 19 * scale))
                        .foregroundStyle(foreground.opacity(0.7))
                }
                .fontWidth(.compressed)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}
