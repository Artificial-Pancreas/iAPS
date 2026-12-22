import SwiftUI

// The treatments: full-width rows with their status on the second page, and the compact buttons of the classic
// main screen and the session's controls. Each sets the state's flag; the app root presents the entry screen
// as a sheet.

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
        return VStack(spacing: 6) {
            TreatmentRow(title: "Carbs", status: showsStatus ? carbsStatus : nil) {
                TreatmentIcon(image: Image("carbs", bundle: nil), color: .loopYellow)
            } action: {
                state.isCarbsViewActive = true
            }
            if state.profilesOrTempTargets {
                TreatmentRow(
                    title: "Temp target",
                    status: showsStatus ? Self.status(adjustments.first { $0.kind == .tempTarget }, now: now) : nil,
                    statusColor: .loopGreen
                ) {
                    TreatmentIcon(image: Image("target", bundle: nil), color: .loopGreen)
                } action: {
                    state.isTempTargetViewActive = true
                }
            } else {
                TreatmentRow(
                    title: "Override",
                    status: showsStatus ? Self.status(adjustments.first { $0.kind == .override }, now: now) : nil,
                    statusColor: .purple
                ) {
                    TreatmentIcon(image: Image(systemName: "person.fill"), color: .purple)
                } action: {
                    state.isOverridesViewActive = true
                }
            }
            TreatmentRow(title: "Bolus", status: showsStatus ? bolusStatus : nil) {
                TreatmentIcon(image: Image("bolus", bundle: nil), color: .insulin)
            } action: {
                state.isBolusViewActive = true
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

    private static func status(_ adjustment: WatchActiveAdjustment?, now: Date) -> String {
        guard let adjustment else { return "None active" }
        return adjustment.name + " · " + WatchActiveAdjustment.remainingText(until: adjustment.until, now: now)
    }
}

/// An icon, a title and the current status.
private struct TreatmentRow<Icon: View>: View {
    let title: String
    let status: String?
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
                        Text(status)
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

/// Carbs, temp targets or overrides, and bolus as one row of icons, for the classic main screen and the session's
/// controls.
struct WatchActionButtons: View {
    @EnvironmentObject var state: WatchStateModel

    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 24

    var body: some View {
        // equal heights: an active temp target or override shows in a chip, not in its button
        HStack(alignment: .center) {
            Button {
                state.isCarbsViewActive = true
            } label: {
                icon(Image("carbs", bundle: nil), color: .loopYellow)
            }

            if state.profilesOrTempTargets {
                Button {
                    state.isTempTargetViewActive = true
                } label: {
                    icon(Image("target", bundle: nil), color: .loopGreen)
                }
            } else {
                Button {
                    state.isOverridesViewActive = true
                } label: {
                    let isActive = state.overrides.contains { ($0.until ?? .distantPast) > Date.now }
                    icon(Image(systemName: isActive ? "person.fill" : "person"), color: .purple)
                }
            }

            Button {
                state.isBolusViewActive = true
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
