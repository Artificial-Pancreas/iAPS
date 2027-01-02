import SwiftUI

/// Boost's colours, the strip's and the Home chart's: the dark ones on the black card, deeper ones on the white
/// card in light mode.
public struct BoostStripPalette {
    let dark: Bool

    public init(_ scheme: ColorScheme) {
        dark = scheme == .dark
    }

    public func color(_ category: BoostHourStrip.Category) -> Color {
        switch category {
        case .idle: return dark ? Self.rgb(0x8E8E93) : Self.rgb(0x8A8A8E)
        case .acting: return dark ? Self.rgb(0x0A84FF) : Self.rgb(0x007AFF)
        case .watching: return dark ? Self.rgb(0xFF9F0A) : Self.rgb(0xE06C00)
        case .paused: return dark ? Self.rgb(0x8E8CFF) : Self.rgb(0x5856D6)
        case .limited: return dark ? Self.rgb(0xF2E205) : Self.rgb(0xA09200)
        case .problem: return dark ? Self.rgb(0xFF453A) : Self.rgb(0xE0281E)
        }
    }

    /// The chart band's fill: solid, a mid grey for the running track.
    public func ribbon(_ kind: BoostChartTimeline.Kind) -> Color {
        kind == .running ? track : color(kind.category)
    }

    /// The band's running track: plainly visible on the chart's background.
    var track: Color { dark ? Self.rgb(0x636366) : Self.rgb(0x8E8E93) }

    /// The meal engine's mark: the chart's SMB outline and amount.
    public var mealEngine: Color { color(.watching) }

    /// The meal-engine SMB outline's line width on the chart.
    public static let mealEngineOutlineWidth: CGFloat = 1

    /// The symbol's circle behind it.
    func well(_ category: BoostHourStrip.Category) -> Color {
        switch category {
        case .idle: return color(.idle).opacity(0.14)
        case .limited: return color(.limited).opacity(dark ? 0.18 : 0.16)
        case .problem: return color(.problem).opacity(0.22)
        case .acting,
             .paused,
             .watching: return color(category).opacity(0.2)
        }
    }

    var primary: Color { dark ? .white : .black }
    var secondary: Color { dark ? Self.rgb(0x8E8E93) : Self.rgb(0x6C6C70) }
    var icon: Color { dark ? Self.rgb(0xAEAEB2) : Self.rgb(0x6C6C70) }
    /// A quiet value: the hour's dash, an unknown profile %.
    var dim: Color { dark ? Self.rgb(0x636366) : Self.rgb(0xAEAEB2) }
    var hairline: Color { dark ? Self.rgb(0x3A3A3C) : Self.rgb(0xD1D1D6) }

    private static func rgb(_ hex: Int) -> Color {
        Color(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

public extension BoostChartTimeline {
    /// The band's rectangles from its `top` (on a whole point), one path per kind present, in drawing order (`Kind`),
    /// each kind's `thickness` centred in `bandHeight`, a dashed kind's bars cut into dashes (`segments`).
    static func ribbonPaths(_ bars: [Bar], top: CGFloat) -> [(kind: Kind, path: Path)] {
        Kind.allCases.compactMap { kind in
            let y = top.rounded() + (bandHeight - kind.thickness) / 2
            let rects = bars.filter { $0.kind == kind }
                .flatMap(segments)
                .map { CGRect(x: $0.x0, y: y, width: $0.x1 - $0.x0, height: kind.thickness) }
            guard !rects.isEmpty else { return nil }
            return (kind, Path { $0.addRects(rects) })
        }
    }
}
