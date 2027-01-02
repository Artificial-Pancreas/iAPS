import SwiftUI

/// The first page without a session: the chart layout when the chart setting is on and there are readings to draw,
/// otherwise the classic screen. The loop status is in the top bar, beside the clock.
struct MainView: View {
    @EnvironmentObject var state: WatchStateModel
    @EnvironmentObject var activity: WatchActivityMonitor
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    @GestureState var isDetectingLongPress = false
    @State var completedLongPress = false

    @State var completedLongPressOfBG = false
    @GestureState var isDetectingLongPressOfBG = false

    @ScaledMetric(relativeTo: .largeTitle) private var bigGlucoseSize: CGFloat = 55

    var body: some View {
        Group {
            if completedLongPressOfBG {
                bigHeader
            } else {
                switch MainPageContent(showsChart: state.showsChartLayout) {
                case .chart: chartLayout
                case .classic: classicLayout
                }
            }
        }
        .frame(maxHeight: .infinity)
        .scenePadding(.horizontal)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        // beside the clock; the same item on every redraw, only its text changes
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                WatchLoopStatusLabel(lastLoop: state.loopDate, now: state.timerDate)
            }
        }
        // the periodic state requests and `timerDate` run in the app's root view, for every page
        .onAppear {
            state.requestState()
        }
    }

    /// glucose, IOB/COB and the eventual glucose, the basal and the latest automatic bolus, the chart in the free
    /// height, then the active temp target or override and the display items; the quick-action button over the
    /// bottom trailing corner. The classic layout has the action buttons there.
    private var chartLayout: some View {
        let quickButton = state.quickButton
        return VStack(alignment: .leading, spacing: 2) {
            WatchGlucoseRow(glance: state.glucoseGlance, now: state.timerDate, showsDelta: state.showsDelta, size: 34)
            DirectSensorStatusLine()
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                WatchIOBCOB(iob: state.iobText, cob: state.cobText)
                Spacer(minLength: 4)
                if state.showsEventual, let eventual = state.eventualText {
                    eventualText(eventual)
                }
            }
            dosingLine
            WatchChartArea(snapshot: state.displaySnapshot, treatments: state.chartTreatments, now: state.timerDate)
                .frame(maxHeight: .infinity)
                .opacity(isLuminanceReduced ? 0.6 : 1)
            chartFooter
                .padding(.trailing, CGFloat(WatchQuickButton.trailingRoom(for: quickButton)))
        }
        .gesture(longPresBGs)
        .overlay(alignment: .bottomTrailing) {
            if let quickButton {
                WatchQuickActionButton(button: quickButton)
            }
        }
    }

    /// The chips with the display items after them: the chips give way to the items, then the second item goes and the
    /// first always shows. Without chips the display items, the second one only where it fits.
    @ViewBuilder private var chartFooter: some View {
        let adjustments = state.activeAdjustments(at: state.timerDate)
        let items = state.chartItems.filter(\.isFooterItem)
        if !items.isEmpty, !adjustments.isEmpty {
            WatchAdjustmentChips(adjustments: adjustments, now: state.timerDate) { short in
                // smaller type rather than an ellipsis where even the chips' icons leave too little
                HStack(spacing: 10) {
                    ForEach(items.prefix(short ? 1 : items.count)) { displayItem($0) }
                }
                .minimumScaleFactor(0.6)
            }
        } else if !adjustments.isEmpty {
            WatchAdjustmentChips(adjustments: adjustments, now: state.timerDate)
        } else if !items.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    ForEach(items) { displayItem($0) }
                }
                HStack(spacing: 10) {
                    ForEach(items.prefix(1)) { displayItem($0) }
                }
            }
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// glucose, IOB/COB with the display item, the basal and the latest automatic bolus, the active temp target or
    /// override, then the action buttons
    private var classicLayout: some View {
        VStack(alignment: .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 4) {
                WatchGlucoseRow(glance: state.glucoseGlance, now: state.timerDate, showsDelta: state.showsDelta, size: 42)
                DirectSensorStatusLine()
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    WatchIOBCOB(iob: state.iobText, cob: state.cobText)
                    Spacer(minLength: 4)
                    classicItem
                        .minimumScaleFactor(0.8)
                }
                dosingLine
                WatchAdjustmentChips(adjustments: state.activeAdjustments(at: state.timerDate), now: state.timerDate)
            }
            .contentShape(Rectangle())
            .gesture(longPresBGs)
            Spacer(minLength: 0)
            WatchActionButtons()
                .frame(maxWidth: .infinity)
        }
    }

    /// no line while neither is known
    @ViewBuilder private var dosingLine: some View {
        let dosing = state.dosingGlance(at: state.timerDate)
        if !dosing.isEmpty {
            WatchDosingLine(glance: dosing)
        }
    }

    /// the classic row's item chosen on the phone
    @ViewBuilder private var classicItem: some View {
        switch state.displayOnWatch {
        case .HR:
            heartRateText(font: completedLongPress ? .title3 : .subheadline)
                .scaleEffect(isDetectingLongPress ? 3 : 1)
                .gesture(longPress)
        case .BGTarget:
            if let eventual = state.eventualText {
                eventualText(eventual)
            }
        case .steps:
            stepsText
        case .isf:
            isfLabel
        case .override:
            overrideText
        }
    }

    /// one item of the row under the chart
    @ViewBuilder private func displayItem(_ item: WatchDisplayItem) -> some View {
        switch item {
        case .heartRate:
            heartRateText(font: .subheadline)
        case .steps:
            stepsText
        case .isf:
            isfLabel
        case .override:
            overrideText
        case .empty,
             .eventualBG:
            EmptyView()
        }
    }

    private func eventualText(_ eventual: String) -> some View {
        Text(eventual)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Color.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }

    private func heartRateText(font: Font) -> some View {
        itemLabel(
            activity.heartRate.map { "\($0)" } ?? WatchGlucoseGlance.placeholder,
            systemImage: "heart.fill",
            tint: .red,
            font: font
        )
    }

    private var stepsText: some View {
        itemLabel(activity.steps.map { "\($0)" } ?? WatchGlucoseGlance.placeholder, systemImage: "figure.walk", tint: .loopGreen)
    }

    private var isfLabel: some View {
        itemLabel(
            state.isf.map { "\($0)" } ?? WatchGlucoseGlance.placeholder,
            systemImage: "arrow.up.arrow.down",
            tint: .loopGreen
        )
    }

    private var overrideText: some View {
        itemLabel(state.override ?? WatchGlucoseGlance.placeholder, systemImage: "person.fill", tint: .purple)
    }

    /// a symbol and a value; how far it scales down is the row's
    private func itemLabel(_ value: String, systemImage: String, tint: Color, font: Font = .subheadline) -> some View {
        HStack(spacing: 3) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
                .imageScale(.small)
            Text(value)
                .monospacedDigit()
        }
        .font(font)
        .lineLimit(1)
    }

    /// the long-press layout: glucose alone, large, with its delta and age
    private var bigHeader: some View {
        let glance = state.glucoseGlance
        let freshness = glance.freshness(at: state.timerDate)
        return VStack(spacing: 4) {
            HStack(alignment: .center, spacing: 4) {
                Text(glance.value)
                    .font(.system(size: bigGlucoseSize, weight: .semibold, design: .rounded))
                    .foregroundStyle(freshness.valueColor)
                if let trend = glance.visibleTrend(at: state.timerDate) {
                    Text(trend)
                        .font(.system(size: bigGlucoseSize * 0.55, weight: .semibold))
                        .foregroundStyle(freshness.valueColor)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            // at the trailing edge, as in the glucose row
            WatchGlucoseDetail(
                glance: glance,
                now: state.timerDate,
                showsDelta: state.showsDelta,
                deltaFont: .title3.weight(.medium),
                ageFont: .body.weight(.medium)
            )
            .frame(maxWidth: .infinity, alignment: .trailing)
            DirectSensorStatusLine()
        }
        .monospacedDigit()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(longPresBGs)
    }

    var longPress: some Gesture {
        LongPressGesture(minimumDuration: 1)
            .updating($isDetectingLongPress) { currentState, gestureState,
                _ in
                gestureState = currentState
            }
            .onEnded { _ in
                completedLongPress.toggle()
            }
    }

    var longPresBGs: some Gesture {
        LongPressGesture(minimumDuration: 1)
            .updating($isDetectingLongPressOfBG) { currentState, gestureState,
                _ in
                gestureState = currentState
            }
            .onEnded { _ in
                completedLongPressOfBG.toggle()
            }
    }
}

private extension WatchDisplayItem {
    /// the eventual glucose has its own place in the row over the chart
    var isFooterItem: Bool {
        switch self {
        case .heartRate,
             .isf,
             .override,
             .steps: return true
        case .empty,
             .eventualBG: return false
        }
    }
}

struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        let state = WatchStateModel()

        state.glucose = "15,8"
        state.trend = "↗︎"
        state.delta = "+0,3"
        state.glucoseDate = Date().addingTimeInterval(-90)
        state.lastUpdate = Date()
        state.iob = 1.38
        state.cob = 12
        state.lastLoopDate = Date().addingTimeInterval(-200)
        state
            .tempTargets =
            [TempTargetWatchPreset(name: "Test", id: "test", description: "", until: Date().addingTimeInterval(3600 * 3))]

        return Group {
            MainView()
            MainView().previewDevice("Apple Watch Series 5 - 40mm")
            MainView().previewDevice("Apple Watch Series 3 - 38mm")
        }
        .environmentObject(state)
        .environmentObject(WatchActivityMonitor.shared)
    }
}
