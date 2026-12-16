import SwiftUI

/// What Boost's marks mean: the chart band's kinds, the meal engine's SMB outline and the strip's colours. Rows come
/// from the kinds and categories themselves, drawn with the band's and the strip's own geometry and palette.
public enum BoostLegend {
    public struct BandRow: Equatable, Sendable {
        public var kind: BoostChartTimeline.Kind
        public var meaning: String
    }

    public struct StripRow: Equatable, Sendable {
        public var category: BoostHourStrip.Category
        public var symbol: String
        public var title: String
        public var meaning: String
    }

    /// Every band kind, in drawing order.
    public static var bandRows: [BandRow] {
        BoostChartTimeline.Kind.allCases.map { BandRow(kind: $0, meaning: meaning($0)) }
    }

    /// Every strip category.
    public static var stripRows: [StripRow] {
        BoostHourStrip.Category.allCases.map { category in
            let (symbol, title, meaning) = describe(category)
            return StripRow(category: category, symbol: symbol, title: title, meaning: meaning)
        }
    }

    /// The band sample's width in the legend.
    static let sampleWidth: CGFloat = 48

    /// A kind's sample: one bar `sampleWidth` wide, cut and centred as on the chart.
    static func samplePath(_ kind: BoostChartTimeline.Kind) -> Path {
        let bar = BoostChartTimeline.Bar(x0: 0, x1: sampleWidth, kind: kind)
        return BoostChartTimeline.ribbonPaths([bar], top: 0).first?.path ?? Path()
    }

    private static func meaning(_ kind: BoostChartTimeline.Kind) -> String {
        switch kind {
        case .running: return "Boost ran, nothing to show"
        case .mealTentative: return "Meal engine watching or recovering"
        case .mealConfirmed: return "Meal confirmed or committed"
        case .limited: return "A limit held the SMB back"
        case .paused: return "Paused on purpose"
        case .failed: return "No decision"
        }
    }

    private static func describe(_ category: BoostHourStrip.Category) -> (String, String, String) {
        switch category {
        case .idle: return ("bolt", "Idle", "No SMB needed")
        case .acting: return ("gauge.medium", "Dosing", "An SMB this cycle")
        case .watching: return ("fork.knife", "Meal engine", "Watching a possible meal, or a meal")
        case .paused: return ("pause.circle", "Paused", "On purpose: night, sleep, a high temp or override target, Auto ISF")
        case .limited: return ("arrow.down.to.line", "Limit", "A cap, a low ahead or SMBs off held it back")
        case .problem: return ("exclamationmark.triangle", "Problem", "No decision, or no new one")
        }
    }
}

/// The legend sheet's content. `insulin` and `insulinBars` match the chart's SMB marks.
public struct BoostLegendView: View {
    let insulin: Color
    let insulinBars: Bool

    @Environment(\.colorScheme) private var colorScheme

    public init(insulin: Color, insulinBars: Bool) {
        self.insulin = insulin
        self.insulinBars = insulinBars
    }

    private var palette: BoostStripPalette { BoostStripPalette(colorScheme) }

    public var body: some View {
        List {
            Section {
                ForEach(BoostLegend.bandRows, id: \.kind) { row in
                    HStack(spacing: 12) {
                        BoostLegend.samplePath(row.kind)
                            .fill(palette.ribbon(row.kind))
                            .frame(width: BoostLegend.sampleWidth, height: BoostChartTimeline.bandHeight)
                        Text(row.meaning)
                    }
                }
            } header: {
                Text("Chart band")
            } footer: {
                Text("Along the bottom of the chart, one loop cycle at a time.")
            }

            Section {
                HStack(spacing: 12) {
                    smbMark
                        .frame(width: BoostLegend.sampleWidth)
                    Text("An SMB the meal engine gave")
                }
            } header: {
                Text("SMBs")
            }

            Section {
                ForEach(BoostLegend.stripRows, id: \.category) { row in
                    HStack(spacing: 12) {
                        Image(systemName: row.symbol)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.color(row.category))
                            .frame(width: BoostHourStripView.narrowWell, height: BoostHourStripView.narrowWell)
                            .background(Circle().fill(palette.well(row.category)))
                            .frame(width: BoostLegend.sampleWidth)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(row.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(row.category == .idle ? palette.secondary : palette.color(row.category))
                            Text(row.meaning)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("Strip colours")
            }
        }
        .navigationTitle("Boost legend")
    }

    /// The chart's SMB mark with the meal engine's outline and amount.
    private var smbMark: some View {
        HStack(spacing: 3) {
            Group {
                if insulinBars {
                    Rectangle()
                        .fill(insulin)
                        .overlay(Rectangle().stroke(palette.mealEngine, lineWidth: BoostStripPalette.mealEngineOutlineWidth))
                        .frame(width: 5, height: 14)
                } else {
                    Circle()
                        .fill(insulin)
                        .overlay(Circle().stroke(palette.mealEngine, lineWidth: BoostStripPalette.mealEngineOutlineWidth))
                        .frame(width: 10, height: 10)
                }
            }
            Text("0.4")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(palette.mealEngine)
        }
    }
}
