import SwiftUI

/// The shared glucose chart as the watch app draws it, `history` back from now and the forecast's hour ahead, with
/// the boluses and temp basals the phone sent.
/// Equatable, and `now` is rounded up to the minute, so the 10-second clock redraws it once a minute.
struct WatchChartSection: View, Equatable {
    /// below this height the chart is hidden instead of squeezing the rest of the screen
    static let minimumHeight: CGFloat = 40
    /// the main page's; the snapshot holds about this much
    static let mainHistory: TimeInterval = 3 * 60 * 60
    /// a workout's: the readings of the last hour stay apart
    static let workoutHistory: TimeInterval = 60 * 60

    let snapshot: ComplicationSnapshot
    let treatments: GlucoseChartTreatments?
    let now: Date
    let history: TimeInterval

    init(
        snapshot: ComplicationSnapshot,
        treatments: GlucoseChartTreatments? = nil,
        now: Date,
        history: TimeInterval = mainHistory
    ) {
        self.snapshot = snapshot
        self.treatments = treatments
        self.now = Date(timeIntervalSinceReferenceDate: (now.timeIntervalSinceReferenceDate / 60).rounded(.up) * 60)
        self.history = history
    }

    nonisolated static func == (lhs: WatchChartSection, rhs: WatchChartSection) -> Bool {
        lhs.snapshot == rhs.snapshot && lhs.treatments == rhs.treatments && lhs.now == rhs.now && lhs.history == rhs.history
    }

    var body: some View {
        // readings before the window would draw left of the plot, and set the glucose labels
        GlucoseChartView(
            snapshot: snapshot.keepingReadings(from: now.addingTimeInterval(-history)),
            now: now,
            style: .watchApp(history: history),
            treatments: treatments
        )
    }
}

/// Takes the space it is offered and draws the chart only when that is at least `minimumHeight` tall
/// and there are readings to draw.
struct WatchChartArea: View {
    let snapshot: ComplicationSnapshot?
    var treatments: GlucoseChartTreatments?
    let now: Date
    var history: TimeInterval = WatchChartSection.mainHistory

    var body: some View {
        GeometryReader { proxy in
            if let snapshot, snapshot.readings != nil, proxy.size.height >= WatchChartSection.minimumHeight {
                WatchChartSection(snapshot: snapshot, treatments: treatments, now: now, history: history)
                    .equatable()
                    .frame(width: proxy.size.width, height: proxy.size.height)
            }
        }
    }
}

// MARK: - Chart style

extension GlucoseChartStyle {
    /// Fixed-size dots, one divider at now, hour and glucose labels, `history` back and an hour ahead. Styles are
    /// plain colours: a hierarchical style inside a chart resolves against the default mark colour, which is blue.
    static func watchApp(history: TimeInterval) -> GlucoseChartStyle {
        GlucoseChartStyle(
            palette: .watchApp,
            xDomain: .anchoredToNow(before: history, after: 60 * 60),
            showsAxisLabels: true,
            predictionLimit: 12,
            drawsReadingLine: false,
            readingSymbolSize: 18,
            inRangeReadingOpacity: 1,
            outOfRangeReadingOpacity: 1,
            predictionSymbolSize: 6,
            predictionOpacity: 0.4,
            nowMarker: Rule(style: AnyShapeStyle(Color.white.opacity(0.6)), stroke: StrokeStyle(lineWidth: 1)),
            readingMarker: nil,
            marksBehindData: true,
            defaultsUnsetThresholds: true,
            axisLabel: AxisLabel(color: Color.white.opacity(0.55), font: .system(size: 12)),
            treatmentMarks: TreatmentMarks(
                bolus: Color(red: 0.118, green: 0.588, blue: 0.988),
                automaticBolus: Color(red: 0.118, green: 0.588, blue: 0.988).opacity(0.8),
                bolusSize: 9,
                basal: Color(red: 0.118, green: 0.588, blue: 0.988),
                basalHeight: 0.09
            )
        )
    }
}

private extension GlucoseChartStyle.Palette {
    /// the complication's full-colour palette: the dark-appearance values of the main app's colour assets
    static var watchApp: GlucoseChartStyle.Palette {
        GlucoseChartStyle.Palette(
            low: .red,
            high: .orange,
            inRange: Color(red: 0.300, green: 0.780, blue: 0.100),
            readingLine: Color(white: 0.319),
            iob: Color(red: 0.118, green: 0.588, blue: 0.988),
            zt: Color(red: 0.443, green: 0.380, blue: 0.937),
            cob: Color(red: 1.000, green: 0.757, blue: 0.271),
            uam: Color(red: 1.000, green: 0.518, blue: 0.271),
            inRangeBand: AnyShapeStyle(Color.green.opacity(0.09)),
            gridLine: AnyShapeStyle(Color.white.opacity(0.2))
        )
    }
}
