import SwiftUI

/// A sheet over the pages after a session ends, until closed: the duration and distance, glucose over the session
/// with its low and high, then one row per value.
struct WorkoutSummaryView: View {
    let summary: WorkoutSummary
    let done: () -> Void

    @EnvironmentObject var state: WatchStateModel

    private let formatter = WorkoutFormatter()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(WorkoutFormatter.elapsed(summary.duration, showsSeconds: true))
                            .font(.system(size: 30, weight: .semibold, design: .rounded))
                            .foregroundStyle(Color.yellow)
                        Spacer(minLength: 0)
                        if summary.activity.distance != nil {
                            Text(formatter.distance(summary.distance))
                                .font(.system(size: 17, weight: .semibold, design: .rounded))
                        }
                    }
                    glucose
                    ForEach(rows, id: \.title) { row in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(row.title)
                                .font(.system(size: 14))
                                .foregroundStyle(Color.secondary)
                            Spacer(minLength: 4)
                            Text(row.value)
                                .font(.system(size: 16, weight: .semibold, design: .rounded))
                        }
                    }
                    Button("Done", action: done)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .monospacedDigit()
                .scenePadding(.horizontal)
            }
            .navigationTitle("Summary")
            .toolbarForegroundStyle(Color.green, for: .navigationBar)
        }
    }

    // MARK: Glucose

    @ViewBuilder private var glucose: some View {
        let snapshot = state.displaySnapshot
        let span = WorkoutGlucoseSpan(readings: snapshot?.readings, from: summary.start, to: summary.end)
        let mmol = snapshot?.mmol ?? (summary.glucoseAtStart?.glucose.contains(".") ?? false)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Glucose")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.secondary)
                Text(
                    (summary.glucoseAtStart?.glucose ?? WorkoutFormatter.placeholder) + " → " +
                        (summary.glucoseAtEnd?.glucose ?? WorkoutFormatter.placeholder)
                )
                .font(.system(size: 15, weight: .semibold, design: .rounded))
            }
            if span.points.count > 1 {
                WorkoutGlucoseSpanChart(
                    span: span,
                    low: Double(threshold(snapshot?.lowThreshold, fallback: 70)),
                    high: Double(threshold(snapshot?.highThreshold, fallback: 180))
                )
                .frame(height: 56)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        if let low = span.low, let high = span.high {
            Text(
                "low " + WorkoutGlucoseSpan.text(low, mmol: mmol) + " · high " + WorkoutGlucoseSpan.text(high, mmol: mmol)
            )
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Color.secondary)
        }
    }

    private func threshold(_ value: Int16?, fallback: Int16) -> Int16 {
        guard let value, value > 0 else { return fallback }
        return value
    }

    // MARK: Rows

    private struct Row {
        let title: String
        let value: String
    }

    /// heart rate first; the duration and distance are above
    private var rows: [Row] {
        let metrics = summary.tiles.filter { $0 != .elapsed && $0 != .distance }
        let ordered = metrics.filter { $0 == .heartRate } + metrics.filter { $0 != .heartRate }
        return ordered.map { metric in
            let text = formatter.tile(metric, metrics: summary.metrics, isSummary: true)
            return Row(title: Self.title(metric), value: Self.value(text, unit: Self.unit(metric, caption: text.caption)))
        }
    }

    private static func title(_ metric: WorkoutMetric) -> String {
        switch metric {
        case .elapsed: return "Duration"
        case .heartRate: return "Avg HR"
        case .distance: return "Distance"
        case .pace: return "Avg pace"
        case .speed: return "Avg speed"
        case .activeEnergy: return "Active energy"
        case .steps: return "Steps"
        }
    }

    /// the tile caption is the unit, except where the row title already says it
    private static func unit(_ metric: WorkoutMetric, caption: String) -> String? {
        switch metric {
        case .elapsed,
             .steps: return nil
        case .heartRate: return "bpm"
        default: return caption
        }
    }

    private static func value(_ text: WorkoutTileText, unit: String?) -> String {
        guard let unit, text.value != WorkoutFormatter.placeholder else { return text.value }
        return text.value + " " + unit
    }
}

/// The session's readings as dots over the target range, with the low threshold as a red line.
private struct WorkoutGlucoseSpanChart: View {
    let span: WorkoutGlucoseSpan
    /// mg/dL
    let low: Double
    /// mg/dL
    let high: Double

    var body: some View {
        Canvas { context, size in
            guard let first = span.points.first?.date, let last = span.points.last?.date else { return }
            let values = span.points.map { Double($0.glucose) }
            let bottom = min(values.min() ?? low, low) - 10
            let top = max(values.max() ?? high, high) + 10
            let radius: CGFloat = 1.8
            let duration = max(last.timeIntervalSince(first), 1)
            func y(_ glucose: Double) -> CGFloat {
                radius + (size.height - 2 * radius) * CGFloat((top - glucose) / (top - bottom))
            }
            func x(_ date: Date) -> CGFloat {
                radius + (size.width - 2 * radius) * CGFloat(date.timeIntervalSince(first) / duration)
            }

            context.fill(
                Path(CGRect(x: 0, y: y(high), width: size.width, height: y(low) - y(high))),
                with: .color(Color.green.opacity(0.09))
            )
            var highLine = Path()
            highLine.move(to: CGPoint(x: 0, y: y(high)))
            highLine.addLine(to: CGPoint(x: size.width, y: y(high)))
            context.stroke(highLine, with: .color(Color.white.opacity(0.22)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            var lowLine = Path()
            lowLine.move(to: CGPoint(x: 0, y: y(low)))
            lowLine.addLine(to: CGPoint(x: size.width, y: y(low)))
            context.stroke(lowLine, with: .color(Color.red.opacity(0.7)), lineWidth: 1.2)

            for point in span.points {
                let glucose = Double(point.glucose)
                let color: Color = glucose < low ? .red : glucose > high ? .orange :
                    Color(red: 0.300, green: 0.780, blue: 0.100)
                let center = CGPoint(x: x(point.date), y: y(glucose))
                context.fill(
                    Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius)),
                    with: .color(color)
                )
            }
        }
    }
}
