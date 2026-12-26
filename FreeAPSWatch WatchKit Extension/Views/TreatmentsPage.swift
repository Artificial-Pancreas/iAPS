import SwiftUI

// The treatments: full-width rows with their status on the second page, and the compact buttons of the classic
// main screen and the session's controls, and the main page's quick-action button. Each opens its screen through the
// state; the app root presents it as a sheet.

/// Second page without a session: carbs, the temp target or the override, and bolus.
struct TreatmentsPage: View {
    @EnvironmentObject var state: WatchStateModel

    var body: some View {
        // without scrolling, which a vertical page would take before paging; the status goes where it does not fit
        ViewThatFits(in: .vertical) {
            rows(showsStatus: true)
            rows(showsStatus: false)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .scenePadding(.horizontal)
    }

    private func rows(showsStatus: Bool) -> some View {
        let now = state.timerDate
        let adjustments = state.activeAdjustments(at: now)
        let tempTarget = adjustments.first { $0.kind == .tempTarget }
        let override = adjustments.first { $0.kind == .override }
        return VStack(spacing: 6) {
            TreatmentRow(title: "Carbs", status: showsStatus ? carbsStatus : nil) {
                TreatmentIcon(screen: .carbs)
            } action: {
                state.open(.carbs)
            }
            if state.availableEntryScreens.contains(.tempTargets) {
                TreatmentRow(
                    title: "Temp target",
                    status: showsStatus ? tempTarget?.name ?? "None active" : nil,
                    remaining: Self.remaining(tempTarget, now: now),
                    statusColor: .loopGreen
                ) {
                    TreatmentIcon(screen: .tempTargets)
                } action: {
                    state.open(.tempTargets)
                }
            } else {
                TreatmentRow(
                    title: "Override",
                    status: showsStatus ? override?.name ?? "None active" : nil,
                    remaining: Self.remaining(override, now: now),
                    statusColor: .purple
                ) {
                    TreatmentIcon(screen: .overrides)
                } action: {
                    state.open(.overrides)
                }
            }
            TreatmentRow(title: "Bolus", status: showsStatus ? bolusStatus : nil) {
                TreatmentIcon(screen: .bolus)
            } action: {
                state.open(.bolus)
            }
        }
    }

    private var carbsStatus: String? {
        guard let cob = state.cobText, cob != WatchGlucoseGlance.placeholder else { return nil }
        return cob == "0" ? "None on board" : cob + " g on board"
    }

    private var bolusStatus: String? {
        let iob = state.iobText
        return iob == WatchGlucoseGlance.placeholder ? nil : iob + " U on board"
    }

    private static func remaining(_ adjustment: WatchActiveAdjustment?, now: Date) -> String? {
        adjustment.map { WatchActiveAdjustment.remainingText(until: $0.until, now: now) }
    }
}

/// An icon, a title and the current status; the status truncates, the remaining time after it does not.
private struct TreatmentRow<Icon: View>: View {
    let title: String
    let status: String?
    var remaining: String?
    var statusColor: Color = .secondary
    @ViewBuilder let icon: Icon
    let action: () -> Void

    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 24

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                icon
                    .frame(width: iconSize, height: iconSize)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title)
                        .font(.body.weight(.medium))
                    if let status {
                        HStack(alignment: .firstTextBaseline, spacing: 0) {
                            // a name cut short keeps the remaining time's size
                            Text(status)
                                .minimumScaleFactor(remaining == nil ? 0.8 : 1)
                            if let remaining {
                                Text(" · " + remaining)
                                    .layoutPriority(1)
                            }
                        }
                        .font(.footnote)
                        .foregroundStyle(statusColor)
                        .monospacedDigit()
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 36)
        }
    }
}

private struct TreatmentIcon: View {
    let image: Image
    let color: Color

    var body: some View {
        image
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .foregroundColor(color)
    }
}

private extension TreatmentIcon {
    init(screen: WatchEntryScreen) {
        switch screen {
        case .carbs: self.init(image: Image("carbs", bundle: nil), color: .loopYellow)
        case .tempTargets: self.init(image: Image("target", bundle: nil), color: .loopGreen)
        case .overrides: self.init(image: Image(systemName: "person.fill"), color: .purple)
        case .bolus: self.init(image: Image("bolus", bundle: nil), color: .insulin)
        }
    }
}

/// The main page's round button for the action chosen on the phone. With the long press a short tap does nothing.
struct WatchQuickActionButton: View {
    let button: WatchQuickButton

    @EnvironmentObject private var state: WatchStateModel
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @State private var isPressed = false

    var body: some View {
        switch button.trigger {
        case .tap:
            Button {
                state.open(button.screen)
            } label: {
                label
            }
            .buttonStyle(.plain)
        case .longPress:
            label
                .scaleEffect(isPressed ? 0.9 : 1)
                .animation(.easeOut(duration: 0.15), value: isPressed)
                .onLongPressGesture(minimumDuration: WatchQuickButton.longPressDuration) {
                    WKInterfaceDevice.current().play(.click)
                    state.open(button.screen)
                } onPressingChanged: { isPressed = $0 }
        }
    }

    private var label: some View {
        let diameter = CGFloat(WatchQuickButton.diameter)
        return TreatmentIcon(screen: button.screen)
            .frame(width: diameter * 0.46, height: diameter * 0.46)
            .frame(width: diameter, height: diameter)
            // opaque: the chart's lower corner is behind it
            .background(Color(white: 0.17), in: Circle())
            .contentShape(Circle())
            .opacity(isLuminanceReduced ? 0.6 : 1)
    }
}

/// Carbs, temp targets or overrides, and bolus as one row of icons, for the classic main screen and the session's
/// controls.
struct WatchActionButtons: View {
    @EnvironmentObject var state: WatchStateModel

    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 24

    var body: some View {
        // equal heights: an active temp target or override shows in a chip, not in its button
        HStack(alignment: .center) {
            Button {
                state.open(.carbs)
            } label: {
                icon(Image("carbs", bundle: nil), color: .loopYellow)
            }

            if state.availableEntryScreens.contains(.tempTargets) {
                Button {
                    state.open(.tempTargets)
                } label: {
                    icon(Image("target", bundle: nil), color: .loopGreen)
                }
            } else {
                Button {
                    state.open(.overrides)
                } label: {
                    let isActive = state.overrides.contains { ($0.until ?? .distantPast) > Date.now }
                    icon(Image(systemName: isActive ? "person.fill" : "person"), color: .purple)
                }
            }

            Button {
                state.open(.bolus)
            } label: {
                icon(Image("bolus", bundle: nil), color: .insulin)
            }
        }
    }

    private func icon(_ image: Image, color: Color) -> some View {
        TreatmentIcon(image: image, color: color)
            .frame(width: iconSize, height: iconSize)
    }
}
