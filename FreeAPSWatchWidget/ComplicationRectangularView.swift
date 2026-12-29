import SwiftUI
import WidgetKit

/// The loop status as of sending, IOB/COB and glucose with trend over the chart; the reading's age in the chart's
/// future corner once it is stale. As in the watch app, a stale glucose is grey, and an old one loses its trend.
/// IOB/COB are grey once the phone's reading they came with is old, also under a newer reading of the watch's own, so an
/// old value never reads as current.
/// What it draws is compared by `ComplicationSnapshot.drawsSame`: keep both in step.
struct ComplicationRectangularView: View {
    let entry: ComplicationEntry

    @Environment(\.widgetRenderingMode) private var renderingMode

    private static let glucoseScale: CGFloat = 1.2
    /// the row's height at the glucose's former size
    private static let headerHeight: CGFloat = 32

    var body: some View {
        if let snapshot = entry.snapshot {
            content(snapshot)
        } else {
            Text(verbatim: "--")
                .font(.title3.weight(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func content(_ snapshot: ComplicationSnapshot) -> some View {
        VStack(spacing: 1) {
            header(snapshot)
                // over the chart, which its glucose overlaps
                .zIndex(1)

            if snapshot.readings != nil {
                GlucoseChartView(snapshot: snapshot, now: entry.date, style: .complication(renderingMode))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Spacer(minLength: 0)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            let minutes = snapshot.readingAgeMinutes(at: entry.date)
            // a fresh reading needs no age; short enough to stay clear of the now marker
            if minutes >= ComplicationSnapshot.ReadingAge.staleAfterMinutes {
                Text(verbatim: "\(minutes)m")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.orange)
                    .shadow(color: .black, radius: 2)
            }
        }
    }

    /// The glucose is larger than its row and draws over the chart's top edge, so the chart keeps its height.
    private func header(_ snapshot: ComplicationSnapshot) -> some View {
        let age = snapshot.readingAge(at: entry.date)
        return HStack(alignment: .center, spacing: 4) {
            loopStatus(snapshot)
            WatchIOBCOBDisplay(
                iob: snapshot.iob,
                cob: snapshot.cob,
                foreground: snapshot.dosingAge(at: entry.date) == .old ? .secondary : .primary
            )
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            Spacer(minLength: 2)
            if let source = snapshot.glucoseSource {
                Image(systemName: source.symbolName)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            WatchGlucoseDisplay(
                bg: snapshot.bg,
                direction: age == .old ? nil : snapshot.direction,
                foreground: age == .fresh ? .primary : .secondary,
                weight: .medium,
                design: .default,
                scale: Self.glucoseScale
            )
            .fixedSize()
            .shadow(color: .black, radius: 2)
        }
        .frame(height: Self.headerHeight, alignment: .top)
    }

    /// The status as of sending; once the phone has been out of touch it is unknown: a grey dotted circle, a shape
    /// of its own for the faces that drop colour.
    private func loopStatus(_ snapshot: ComplicationSnapshot) -> some View {
        let status = snapshot.loopStatus(at: entry.date)
        return Image(systemName: status?.symbolName ?? "circle.dotted")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(status.map(Self.color(of:)) ?? Color.gray)
    }

    /// as the watch app's loop status
    private static func color(of status: WatchLoopStatus) -> Color {
        switch status {
        case .none: return .gray
        case .fresh: return .green
        case .late: return .yellow
        case .stale: return .red
        }
    }
}

extension GlucoseChartStyle {
    /// Full colour keeps the Live Activity's hues. Accented and vibrant faces collapse hue,
    /// so range is carried by opacity and predictions are drawn in `.primary`.
    /// Marker and grid styles are plain colours: a hierarchical style inside a chart resolves
    /// against the default mark colour, which is blue.
    static func complication(_ renderingMode: WidgetRenderingMode) -> GlucoseChartStyle {
        let fullColor = renderingMode == .fullColor
        return GlucoseChartStyle(
            palette: fullColor ? .complicationFullColor : .complicationTinted,
            xDomain: .anchoredToNow(before: 3 * 60 * 60, after: 60 * 60),
            showsAxisLabels: false,
            predictionLimit: 10,
            drawsReadingLine: false,
            readingSymbolSize: 18,
            inRangeReadingOpacity: fullColor ? 1 : 0.5,
            outOfRangeReadingOpacity: 1,
            predictionSymbolSize: 5,
            predictionOpacity: 0.28,
            // one divider between history and predictions; the age label and the gap after the last dot show staleness
            nowMarker: Rule(
                style: AnyShapeStyle(Color.white.opacity(0.6)),
                stroke: StrokeStyle(lineWidth: 1)
            ),
            readingMarker: nil,
            marksBehindData: true,
            defaultsUnsetThresholds: true
        )
    }
}

private extension GlucoseChartStyle.Palette {
    /// the dark-appearance values of the main app's colour assets used by the Live Activity
    static var complicationFullColor: GlucoseChartStyle.Palette {
        GlucoseChartStyle.Palette(
            low: .red,
            high: .orange,
            // brighter than DarkGreen: the dots sit on the green band at a small size
            inRange: Color(red: 0.300, green: 0.780, blue: 0.100),
            readingLine: Color(white: 0.319), // DarkerGray
            iob: Color(red: 0.118, green: 0.588, blue: 0.988), // Insulin
            zt: Color(red: 0.443, green: 0.380, blue: 0.937), // ZT
            cob: Color(red: 1.000, green: 0.757, blue: 0.271), // LoopYellow
            uam: Color(red: 1.000, green: 0.518, blue: 0.271), // UAM
            inRangeBand: AnyShapeStyle(Color.green.opacity(0.09)),
            gridLine: AnyShapeStyle(Color.white.opacity(0.2))
        )
    }

    static var complicationTinted: GlucoseChartStyle.Palette {
        GlucoseChartStyle.Palette(
            low: .primary,
            high: .primary,
            inRange: .primary,
            readingLine: .primary,
            iob: .primary,
            zt: .primary,
            cob: .primary,
            uam: .primary,
            inRangeBand: AnyShapeStyle(Color.secondary.opacity(0.1)),
            gridLine: AnyShapeStyle(Color.white.opacity(0.2))
        )
    }
}
