import SwiftUI
import UIKit

// The glance views the main screen and the workout screens share: the glucose row, IOB/COB, the loop status
// and the active temp target or override.

/// Glucose and its trend leading; the delta over the reading's age (the age alone with the delta setting off) at
/// the trailing edge, so the arrow never points at the age. A stale reading is grey with an orange age, and an old
/// one loses its trend; the placeholder has neither delta nor age. The main screen and the session's metrics screens
/// share it; the latter add a bar in the range's colour before the value. The row rises into its own empty band above
/// the digits, up to the first ink of any of its items (`WatchRowHeadroom`), so it sits close under the top bar.
struct WatchGlucoseRow: View {
    let glance: WatchGlucoseGlance
    let now: Date
    let showsDelta: Bool
    let showsRangeBar: Bool
    /// the bar's colour; nil for the grey of an unknown range
    let range: WatchGlucoseGlance.Range?

    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @ScaledMetric private var valueSize: CGFloat
    @ScaledMetric private var trendSize: CGFloat

    /// - Parameter size: the value's point size at the default text size
    init(
        glance: WatchGlucoseGlance,
        now: Date,
        showsDelta: Bool,
        size: CGFloat,
        showsRangeBar: Bool = false,
        range: WatchGlucoseGlance.Range? = nil
    ) {
        self.glance = glance
        self.now = now
        self.showsDelta = showsDelta
        self.showsRangeBar = showsRangeBar
        self.range = range
        _valueSize = ScaledMetric(wrappedValue: size, relativeTo: .largeTitle)
        _trendSize = ScaledMetric(wrappedValue: (size * 0.7).rounded(), relativeTo: .largeTitle)
    }

    var body: some View {
        let freshness = glance.freshness(at: now)
        HStack(alignment: .center, spacing: 6) {
            if showsRangeBar {
                // the digits' height; the stack's spacing and the digit's side bearing keep it 7-8 pt from them
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(barColor(freshness))
                    .frame(width: 3, height: valueSize * 0.72)
            }
            Text(glance.value)
                .font(.system(size: valueSize, weight: .semibold, design: .rounded))
                .foregroundStyle(freshness.valueColor)
                .fixedSize()
                .layoutPriority(1)
            if let trend = glance.visibleTrend(at: now) {
                Text(trend)
                    .font(.system(size: trendSize, weight: .semibold))
                    .foregroundStyle(freshness.valueColor)
                    .fixedSize()
            }
            Spacer(minLength: 4)
            WatchGlucoseDetail(glance: glance, now: now, showsDelta: showsDelta)
        }
        .monospacedDigit()
        .padding(.top, -pull)
    }

    /// From the fonts' metrics, with every item the row can hold (the trend, the delta whenever the setting shows it),
    /// so the row does not move as the reading changes. The detail's lines at the system's text size: at most the
    /// page's capped one, which can only make the rise smaller.
    private var pull: CGFloat {
        typealias Item = WatchRowHeadroom.Item
        let roundedValue = UIFont.systemFont(ofSize: valueSize, weight: .semibold).fontDescriptor.withDesign(.rounded)
            .map { UIFont(descriptor: $0, size: valueSize) } ?? .systemFont(ofSize: valueSize, weight: .semibold)
        var detail = [Self.line(.preferredFont(forTextStyle: .footnote))]
        if showsDelta {
            detail.insert(Self.line(.preferredFont(forTextStyle: .callout)), at: 0)
        }
        var items = [
            Self.line(roundedValue),
            Self.line(.systemFont(ofSize: trendSize, weight: .semibold)),
            Item.stack(detail)
        ]
        if showsRangeBar {
            items.append(Item(height: Double(valueSize * 0.72), inkTop: 0))
        }
        return CGFloat(WatchRowHeadroom.pull(items))
    }

    private static func line(_ font: UIFont) -> WatchRowHeadroom.Item {
        .line(
            ascender: Double(font.ascender),
            descender: Double(font.descender),
            leading: Double(font.leading),
            capHeight: Double(font.capHeight)
        )
    }

    /// grey unless the reading is fresh and its range known; dimmed, not grey, in Always On
    private func barColor(_ freshness: WatchGlucoseGlance.Freshness) -> Color {
        guard freshness == .fresh, let range else { return Color.gray.opacity(0.5) }
        let color: Color
        switch range {
        case .low: color = .red
        case .high: color = .orange
        case .inRange: color = Color(red: 0.300, green: 0.780, blue: 0.100)
        }
        return color.opacity(isLuminanceReduced ? 0.55 : 1)
    }
}

/// The delta over the reading's age, trailing-aligned and secondary; nothing for the placeholder.
struct WatchGlucoseDetail: View {
    let glance: WatchGlucoseGlance
    let now: Date
    let showsDelta: Bool
    var deltaFont: Font = .callout.weight(.medium)
    var ageFont: Font = .footnote.weight(.medium)

    var body: some View {
        if glance.isReading {
            VStack(alignment: .trailing, spacing: 0) {
                if let delta = glance.shownDelta(showsDelta) {
                    Text(delta)
                        .font(deltaFont)
                        .foregroundStyle(Color.secondary)
                }
                Text(glance.ageText(at: now))
                    .font(ageFont)
                    .foregroundStyle(glance.freshness(at: now).ageColor)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .monospacedDigit()
        }
    }
}

extension WatchGlucoseGlance.Freshness {
    var valueColor: Color { self == .fresh ? .white : .secondary }
    var ageColor: Color {
        switch self {
        case .fresh,
             .none: return .secondary
        case .old,
             .stale: return .orange
        }
    }
}

/// IOB and COB with their units; COB is hidden at zero or without a value.
struct WatchIOBCOB: View {
    let iob: String
    let cob: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            pair(iob, unit: "U")
            if let cob, cob != "0" {
                pair(cob, unit: "g")
            }
        }
        .lineLimit(1)
        .fixedSize()
    }

    private func pair(_ value: String, unit: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 1) {
            Text(value)
                .font(.body.weight(.medium))
                .monospacedDigit()
            Text(unit)
                .font(.footnote.weight(.medium))
                .foregroundStyle(Color.secondary)
        }
    }
}

/// Loop status: a symbol with the colour, so the state does not rest on colour alone,
/// and the minutes since the loop from its second minute.
struct WatchLoopStatusLabel: View {
    let lastLoop: Date?
    let now: Date

    var body: some View {
        let status = WatchLoopStatus(lastLoop: lastLoop, now: now)
        HStack(spacing: 3) {
            Image(systemName: status.symbolName)
                .foregroundStyle(status.color)
            if let age = WatchLoopStatus.ageText(lastLoop: lastLoop, now: now, placeholder: WatchGlucoseGlance.placeholder) {
                Text(age)
                    .foregroundStyle(Color.secondary)
            }
        }
        .font(.footnote.weight(.semibold))
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
    }
}

private extension WatchLoopStatus {
    var color: Color {
        switch self {
        case .none: return .loopGray
        case .fresh: return .loopGreen
        case .late: return .loopYellow
        case .stale: return .loopRed
        }
    }
}

/// An active temp target or override with its remaining time; the name truncates, the time does not.
struct WatchAdjustmentChip: View {
    let adjustment: WatchActiveAdjustment
    let now: Date

    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @ScaledMetric(relativeTo: .footnote) private var iconSize: CGFloat = 13

    var body: some View {
        let color = adjustment.kind == .tempTarget ? Color.loopGreen : Color.purple
        HStack(spacing: 4) {
            icon
                .frame(width: iconSize, height: iconSize)
            Text(adjustment.name)
                .lineLimit(1)
            Text("· " + WatchActiveAdjustment.remainingText(until: adjustment.until, now: now))
                .fixedSize()
        }
        .font(.footnote.weight(.medium))
        .monospacedDigit()
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        // an outline in Always On
        .background(isLuminanceReduced ? Color.clear : color.opacity(0.22), in: Capsule())
        .overlay(Capsule().stroke(color.opacity(isLuminanceReduced ? 0.5 : 0), lineWidth: 1))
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

/// The active temp target and override side by side, or one under the other where they do not fit.
struct WatchAdjustmentChips: View {
    let adjustments: [WatchActiveAdjustment]
    let now: Date

    var body: some View {
        if !adjustments.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) { chips }
                VStack(alignment: .leading, spacing: 2) { chips }
            }
        }
    }

    private var chips: some View {
        ForEach(adjustments) { WatchAdjustmentChip(adjustment: $0, now: now) }
    }
}
