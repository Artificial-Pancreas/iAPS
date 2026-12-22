import SwiftUI

/// The session's metrics: three screens stepped with the crown, each starting with the same glucose row and status
/// line, so the glucose stays in place while the crown turns. Every screen fits without scrolling, which a vertical
/// page would take before paging: the metric lines take their sizes from the room under the header. The loop status
/// is in the top bar, beside the clock, as on the main page.
struct WorkoutMetricsPager: View {
    /// the window's safe-area top, global; nil until measured
    let systemTop: CGFloat?

    @State private var page = WorkoutMetricsPage.now
    /// global
    @State private var pagerTop: CGFloat = 0

    var body: some View {
        // for the top bar only: nothing is pushed
        NavigationStack {
            TabView(selection: $page) {
                ForEach(WorkoutMetricsPage.allCases, id: \.self) { screen in
                    WorkoutMetricsScreen(page: screen, topRoom: systemTop.map { $0 - pagerTop })
                        .tag(screen)
                }
            }
            .tabViewStyle(.verticalPage)
            // the pager only moves sideways, so this holds while its pages scroll
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { pagerTop = $0 }
        }
    }
}

private struct WorkoutMetricsScreen: View {
    let page: WorkoutMetricsPage
    /// `WorkoutMetricsPage.topInset(pageInset:room:)`
    let topRoom: CGFloat?

    @EnvironmentObject var state: WatchStateModel
    @EnvironmentObject var workout: WorkoutManager
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    var body: some View {
        // takes the top inset itself: the page's own may count the clock twice, once per pager
        GeometryReader { proxy in
            let scale = WorkoutMetricsPage.scale(screenWidth: proxy.size.width)
            VStack(alignment: .leading, spacing: 0) {
                WorkoutGlucoseHeader()
                if page != .chart {
                    Color.white.opacity(0.14)
                        .frame(height: 1)
                        .padding(.vertical, 3 * scale)
                }
                content(scale: scale)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .padding(.top, WorkoutMetricsPage.topInset(pageInset: proxy.safeAreaInsets.top, room: topRoom))
            // clear of the crown's page indicator, and of the session pages' dots below
            .padding(.leading, 8 * scale)
            .padding(.trailing, 17 * scale)
            .padding(.bottom, WorkoutSessionPager.indicatorHeight * scale)
        }
        .ignoresSafeArea(.container, edges: .top)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        // beside the clock; the same item on every screen and redraw, only its text changes
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                WatchLoopStatusLabel(lastLoop: state.loopDate, now: state.timerDate)
            }
        }
    }

    @ViewBuilder private func content(scale: CGFloat) -> some View {
        let activity = workout.activity ?? .other
        switch page {
        case .now:
            WorkoutNowLines(primary: activity.primaryMetric)
        case .chart:
            WatchChartArea(
                snapshot: state.complication,
                treatments: state.chartTreatments,
                now: state.timerDate,
                history: WatchChartSection.workoutHistory
            )
            .padding(.top, 4 * scale)
            .opacity(isLuminanceReduced ? 0.6 : 1)
        case .more:
            WorkoutMetricLines(metrics: page.metrics(for: activity), scale: scale)
        }
    }
}

// MARK: - Glucose row and status line

/// The main screen's glucose row with the range bar, over the status line.
private struct WorkoutGlucoseHeader: View {
    @EnvironmentObject var state: WatchStateModel

    var body: some View {
        let glance = state.glucoseGlance
        let snapshot = state.complication
        VStack(alignment: .leading, spacing: 2) {
            WatchGlucoseRow(
                glance: glance,
                now: state.timerDate,
                showsDelta: state.showsDelta,
                size: 34,
                showsRangeBar: true,
                range: glance.range(
                    lowThreshold: snapshot?.lowThreshold ?? 0,
                    highThreshold: snapshot?.highThreshold ?? 0,
                    mmol: snapshot?.mmol ?? glance.value.contains(".")
                )
            )
            WorkoutStatusLine()
        }
    }
}

/// The active temp target or override (the pause or the saving instead, while they last), the basal and the latest
/// automatic bolus, then IOB and COB. The temp target's or override's name truncates first, then the bolus, the basal
/// and COB drop in that order (`WorkoutStatusLineFit`).
private struct WorkoutStatusLine: View {
    @EnvironmentObject var state: WatchStateModel
    @EnvironmentObject var workout: WorkoutManager
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    private struct Widths: Equatable {
        var line: CGFloat = 0
        var lead: CGFloat = 0
        var leadMinimum: CGFloat = 0
        var iob: CGFloat = 0
        var cob: CGFloat = 0
        var basal: CGFloat = 0
        var bolus: CGFloat = 0
    }

    @State private var widths = Widths()

    private let spacing: CGFloat = 6

    var body: some View {
        let now = state.timerDate
        let adjustment = state.activeAdjustments(at: now).first
        let hasLead = workout.phase == .paused || workout.phase == .ending || adjustment != nil
        let cob = state.cobText.flatMap { $0 == "0" ? nil : $0 }
        let dosing = state.dosingGlance(at: now)
        let fit = WorkoutStatusLineFit(
            width: widths.line,
            chip: hasLead ? (widths.leadMinimum ... max(widths.leadMinimum, widths.lead)) : nil,
            fixed: widths.iob + spacing,
            parts: parts(hasCOB: cob != nil, dosing: dosing),
            spacing: spacing
        )
        // natural widths until measured
        let isMeasured = widths.line > 0
        HStack(spacing: spacing) {
            if hasLead {
                lead(adjustment, name: adjustment?.name ?? "", now: now)
                    .frame(width: isMeasured ? fit.chipWidth : nil, alignment: .leading)
            }
            // only once measured, so they never push the line wider than the screen
            if let basal = dosing.basal, isMeasured, fit.shown.contains(.basal) {
                WatchBasalText(basal: basal)
            }
            if let bolus = dosing.bolus, isMeasured, fit.shown.contains(.bolus) {
                WatchBolusText(bolus: bolus)
            }
            Spacer(minLength: 0)
            iob
            if let cob, !isMeasured || fit.shown.contains(.cob) {
                cobText(cob)
            }
        }
        .font(.footnote.weight(.medium))
        .lineLimit(1)
        .monospacedDigit()
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            widths.line = width
        }
        .background {
            // the parts at their full widths, and the lead with its name cut to the ellipsis
            ZStack {
                if hasLead {
                    lead(adjustment, name: adjustment?.name ?? "", now: now)
                        .fixedSize()
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { widths.lead = $0 }
                    lead(adjustment, name: "…", now: now)
                        .fixedSize()
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { widths.leadMinimum = $0 }
                }
                iob
                    .fixedSize()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { widths.iob = $0 }
                cobText(cob ?? "0")
                    .fixedSize()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { widths.cob = $0 }
                if let basal = dosing.basal {
                    WatchBasalText(basal: basal)
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { widths.basal = $0 }
                }
                if let bolus = dosing.bolus {
                    WatchBolusText(bolus: bolus)
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { widths.bolus = $0 }
                }
            }
            .font(.footnote.weight(.medium))
            .monospacedDigit()
            .hidden()
        }
        .opacity(isLuminanceReduced ? 0.6 : 1)
    }

    /// the measured widths of the parts there are
    private func parts(hasCOB: Bool, dosing: WatchDosingGlance) -> [WorkoutStatusLineFit.Part: CGFloat] {
        var parts: [WorkoutStatusLineFit.Part: CGFloat] = [:]
        if hasCOB { parts[.cob] = widths.cob }
        if dosing.basal != nil { parts[.basal] = widths.basal }
        if dosing.bolus != nil { parts[.bolus] = widths.bolus }
        return parts
    }

    @ViewBuilder private func lead(_ adjustment: WatchActiveAdjustment?, name: String, now: Date) -> some View {
        switch workout.phase {
        case .paused:
            Label("Paused", systemImage: "pause.fill")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color.yellow)
                .fixedSize()
        case .ending:
            Text("Saving…")
                .foregroundStyle(Color.secondary)
                .fixedSize()
        default:
            if let adjustment {
                WorkoutAdjustmentLabel(adjustment: adjustment, name: name, now: now)
            }
        }
    }

    private var iob: some View {
        Text(state.iobText + " U")
            .foregroundStyle(Color.insulin)
    }

    private func cobText(_ cob: String) -> some View {
        Text(cob + " g")
            .foregroundStyle(Color.loopYellow)
    }
}

/// A temp target or override as the status line shows it: the icon, the name, which truncates, and the time left.
private struct WorkoutAdjustmentLabel: View {
    let adjustment: WatchActiveAdjustment
    let name: String
    let now: Date

    @ScaledMetric(relativeTo: .footnote) private var iconSize: CGFloat = 11

    var body: some View {
        HStack(spacing: 3) {
            icon
                .frame(width: iconSize, height: iconSize)
            Text(name)
                .lineLimit(1)
            Text("· " + WatchActiveAdjustment.remainingText(until: adjustment.until, now: now))
                .fixedSize()
        }
        .foregroundStyle(adjustment.kind == .tempTarget ? Color.loopGreen : Color.purple)
    }

    @ViewBuilder private var icon: some View {
        switch adjustment.kind {
        case .tempTarget:
            Image("target", bundle: nil)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
        case .override:
            Image(systemName: "person.fill")
                .resizable()
                .scaledToFit()
        }
    }
}

// MARK: - Metrics

/// the type size the lines' widths are measured at, per point
private let measureSize: CGFloat = 50

/// The elapsed time with the heart rate beside it, then the type's primary metric, sized by `WorkoutNowFit` from
/// the room they are given and their widths measured at `measureSize`.
private struct WorkoutNowLines: View {
    let primary: WorkoutMetric

    @EnvironmentObject var workout: WorkoutManager
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    /// per point of type
    private struct Widths: Equatable {
        var time: CGFloat = 0
        var heartRate: CGFloat = 0
        var heartRateWithUnit: CGFloat = 0
        var primary: CGFloat = 0
    }

    @State private var widths = Widths()

    private let formatter = WorkoutFormatter()

    var body: some View {
        let primaryText = formatter.tile(primary, metrics: workout.metrics)
        let template = WorkoutMetricsFit.timeTemplate(elapsed: workout.clock.elapsed(at: Date()))
        let dimmed = workout.phase == .paused ? 0.5 : 1
        GeometryReader { proxy in
            let fit = WorkoutNowFit(
                width: proxy.size.width,
                height: proxy.size.height,
                time: widths.time,
                heartRate: widths.heartRate,
                heartRateUnit: max(0, widths.heartRateWithUnit - widths.heartRate),
                primary: widths.primary
            )
            VStack(alignment: .leading, spacing: fit.spacing) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    // shrinks rather than truncates, should a wider time arrive before the next measurement
                    WorkoutElapsedText(clock: workout.clock)
                        .font(.system(size: fit.timeSize, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(isLuminanceReduced ? Color.secondary : Color.yellow)
                        .layoutPriority(1)
                    Spacer(minLength: fit.timeSize * WorkoutMetricsFit.rowSpacing)
                    heartRate(
                        formatter.heartRate(workout.metrics.heartRate),
                        size: fit.heartRateSize,
                        showsUnit: fit.showsHeartRateUnit
                    )
                    // the values stop while paused; the elapsed time shows the pause
                    .opacity(dimmed)
                }
                .metricRow(size: fit.timeSize)
                WorkoutValueText(value: primaryText.value, unit: primaryText.caption.uppercased(), size: fit.primarySize)
                    .opacity(dimmed)
                    .metricRow(size: fit.primarySize)
            }
        }
        .background {
            ZStack {
                Text(template)
                    .font(.system(size: measureSize, weight: .semibold, design: .rounded).monospacedDigit())
                    .measuredWidth { widths.time = $0 }
                // three digits, so the size holds between 99 and 100
                heartRate("000", size: measureSize, showsUnit: false)
                    .measuredWidth { widths.heartRate = $0 }
                heartRate("000", size: measureSize, showsUnit: true)
                    .measuredWidth { widths.heartRateWithUnit = $0 }
                WorkoutValueText(value: primaryText.value, unit: primaryText.caption.uppercased(), size: measureSize)
                    .measuredWidth { widths.primary = $0 }
            }
            .hidden()
        }
    }

    private func heartRate(_ value: String, size: CGFloat, showsUnit: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: size * WorkoutMetricsFit.unitSpacing) {
            Image(systemName: "heart.fill")
                .font(.system(size: size * 0.5, weight: .semibold))
                .foregroundStyle(Color.pink.opacity(isLuminanceReduced ? 0.55 : 1))
            WorkoutValueText(value: value, unit: showsUnit ? "BPM" : "", size: size)
        }
    }
}

/// The third screen's values, one to a line in one size from `WorkoutMetricLinesFit`, with a small caption under
/// the values whose unit does not say what they are.
private struct WorkoutMetricLines: View {
    let metrics: [WorkoutMetric]
    let scale: CGFloat

    @EnvironmentObject var workout: WorkoutManager

    /// per point of type
    @State private var widths: [WorkoutMetric: CGFloat] = [:]

    private let formatter = WorkoutFormatter()

    var body: some View {
        let captionHeight = 14 * scale
        let captions = metrics.filter { $0.lineCaption != nil }.count
        GeometryReader { proxy in
            let fit = WorkoutMetricLinesFit(
                width: proxy.size.width,
                height: proxy.size.height,
                widths: metrics.map { widths[$0] ?? 0 },
                captions: captions,
                captionHeight: captionHeight
            )
            VStack(alignment: .leading, spacing: fit.spacing) {
                ForEach(metrics) { metric in
                    VStack(alignment: .leading, spacing: 0) {
                        value(metric, size: fit.size)
                            .metricRow(size: fit.size)
                        if fit.showsCaptions, let caption = metric.lineCaption {
                            Text(caption)
                                .font(.system(size: 11 * scale, weight: .semibold))
                                .foregroundStyle(Color.secondary)
                                .lineLimit(1)
                                .frame(height: captionHeight, alignment: .top)
                        }
                    }
                }
            }
            // the values stop while paused
            .opacity(workout.phase == .paused ? 0.5 : 1)
        }
        .background {
            ZStack {
                ForEach(metrics) { metric in
                    value(metric, size: measureSize)
                        .measuredWidth { widths[metric] = $0 }
                }
            }
            .hidden()
        }
    }

    private func value(_ metric: WorkoutMetric, size: CGFloat) -> some View {
        let text = formatter.tile(metric, metrics: workout.metrics)
        return WorkoutValueText(value: text.value, unit: text.caption.uppercased(), size: size)
    }
}

/// A value large and its unit small on the same baseline; no unit when it is empty.
private struct WorkoutValueText: View {
    let value: String
    let unit: String
    let size: CGFloat

    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: size * WorkoutMetricsFit.unitSpacing) {
            Text(value)
                .font(.system(size: size, weight: .semibold, design: .rounded).monospacedDigit())
            if !unit.isEmpty {
                Text(unit)
                    .font(.system(size: size * WorkoutMetricsFit.unitRatio, weight: .medium, design: .rounded))
            }
        }
        .foregroundStyle(Color.white.opacity(isLuminanceReduced ? 0.85 : 1))
        .lineLimit(1)
        // a safety only: the sizes come from the measured widths
        .minimumScaleFactor(0.8)
    }
}

private extension View {
    /// A metric line `WorkoutMetricsFit.lineHeight` per point of its type, leading-aligned. The text keeps its own
    /// height, so a line closer than the font's does not shrink it.
    func metricRow(size: CGFloat) -> some View {
        fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: size * WorkoutMetricsFit.lineHeight)
    }

    /// the width at its ideal size, per point of `measureSize`
    func measuredWidth(_ action: @escaping (CGFloat) -> Void) -> some View {
        fixedSize()
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width / measureSize }, action: action)
    }
}

private extension WorkoutMetric {
    /// under the value where its unit does not say what it is
    var lineCaption: String? {
        switch self {
        case .pace: return "AVG PACE"
        case .speed: return "AVG SPEED"
        case .activeEnergy: return "ACTIVE"
        case .distance,
             .elapsed,
             .heartRate,
             .steps: return nil
        }
    }
}
