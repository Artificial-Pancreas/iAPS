import SwiftUI
import UIKit

// The glance views the main screen and the workout screens share: the glucose row, IOB/COB, the loop status
// and the active temp target or override.

/// Glucose and its trend leading; the delta over the reading's age (the age alone with the delta setting off) at
/// the trailing edge, so the arrow never points at the age. A stale reading is grey with an orange age, and an old
/// one loses its trend; the placeholder has neither delta nor age. The main screen and the session's metrics screens
/// share it; the latter add a bar in the range's colour before the value. On a narrow screen the delta and age take
/// smaller type first, then the value and the trend shrink together, never truncated. The row rises into its own empty
/// band above the digits, up to the first ink of any of its items (`WatchRowHeadroom`), so it sits close under the top
/// bar.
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

    private struct Fit: Hashable {
        /// of the value and the trend
        let scale: CGFloat
        let hasSmallDetail: Bool
    }

    /// widest first; in the last one the detail also scales down
    private static let fits = [
        Fit(scale: 1, hasSmallDetail: false),
        Fit(scale: 1, hasSmallDetail: true),
        Fit(scale: 0.9, hasSmallDetail: true),
        Fit(scale: 0.8, hasSmallDetail: true),
        Fit(scale: 0.7, hasSmallDetail: true)
    ]

    var body: some View {
        let valueHeight = CGFloat(Self.line(valueFont).height)
        ViewThatFits(in: .horizontal) {
            ForEach(Self.fits, id: \.self) { row($0, valueHeight: valueHeight) }
        }
        .monospacedDigit()
        .padding(.top, -pull)
    }

    /// - Parameter valueHeight: the full-size value's, so the row keeps its height at every scale
    private func row(_ fit: Fit, valueHeight: CGFloat) -> some View {
        let freshness = glance.freshness(at: now)
        return HStack(alignment: .center, spacing: 6) {
            if showsRangeBar {
                // the digits' height; the stack's spacing and the digit's side bearing keep it 7-8 pt from them
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(barColor(freshness))
                    .frame(width: 3, height: valueSize * fit.scale * 0.72)
            }
            Text(glance.value)
                .font(.system(size: valueSize * fit.scale, weight: .semibold, design: .rounded))
                .foregroundStyle(freshness.valueColor)
                .fixedSize()
                .frame(minHeight: valueHeight)
                .layoutPriority(1)
            if let trend = glance.visibleTrend(at: now) {
                Text(trend)
                    .font(.system(size: trendSize * fit.scale, weight: .semibold))
                    .foregroundStyle(freshness.valueColor)
                    .fixedSize()
            }
            Spacer(minLength: 4)
            WatchGlucoseDetail(
                glance: glance,
                now: now,
                showsDelta: showsDelta,
                deltaFont: (fit.hasSmallDetail ? Font.footnote : .callout).weight(.medium),
                ageFont: (fit.hasSmallDetail ? Font.caption2 : .footnote).weight(.medium)
            )
        }
    }

    private var valueFont: UIFont {
        let font = UIFont.systemFont(ofSize: valueSize, weight: .semibold)
        return font.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: valueSize) } ?? font
    }

    /// From the fonts' metrics, with every item the row can hold (the trend, the delta whenever the setting shows it),
    /// so the row does not move as the reading changes. The detail's lines at the system's text size: at most the
    /// page's capped one, which can only make the rise smaller.
    private var pull: CGFloat {
        typealias Item = WatchRowHeadroom.Item
        var detail = [Self.line(.preferredFont(forTextStyle: .footnote))]
        if showsDelta {
            detail.insert(Self.line(.preferredFont(forTextStyle: .callout)), at: 0)
        }
        var items = [
            Self.line(valueFont),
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
                HStack(spacing: 2) {
                    if let source = glance.source {
                        Image(systemName: source.symbolName)
                            .imageScale(.small)
                            .foregroundStyle(Color.secondary)
                    }
                    Text(glance.ageText(at: now))
                }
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

/// An active temp target or override: its icon, with the texts of `WatchChipContent` at the step.
struct WatchAdjustmentChip: View {
    let adjustment: WatchActiveAdjustment
    let step: WatchChipStep
    let now: Date

    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @ScaledMetric(relativeTo: .footnote) private var iconSize: CGFloat = 13

    var body: some View {
        let color = adjustment.kind == .tempTarget ? Color.loopGreen : Color.purple
        let content = WatchChipContent(adjustment, step: step, now: now)
        let isIconAlone = content.text == nil && content.time == nil
        HStack(spacing: 4) {
            // the icon only where no name, emoji, target or percentage tells what the chip is
            if content.text == nil {
                ZStack {
                    // the chip keeps a text line's height without a text
                    Text("0").hidden()
                    icon
                        .frame(width: iconSize, height: iconSize)
                }
            }
            if let text = content.text {
                if let shortestText = content.shortestText {
                    TruncatingTextLayout {
                        Text(text)
                        Text(shortestText).hidden()
                    }
                } else {
                    Text(text).fixedSize()
                }
            }
            if let time = content.time {
                Text(time).fixedSize()
            }
        }
        .lineLimit(1)
        .font(.footnote.weight(.medium))
        .monospacedDigit()
        .foregroundStyle(color)
        .padding(.horizontal, isIconAlone ? 4 : 8)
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

/// A line of text as wide as the room it gets, from its shortest form's width to its own. Its ideal width is the
/// shortest one, so `ViewThatFits` takes it while that fits. The subviews: the text, then its shortest form.
private struct TruncatingTextLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let full = subviews[0].sizeThatFits(.unspecified)
        let shortest = min(full.width, subviews[1].sizeThatFits(.unspecified).width)
        return CGSize(width: min(full.width, max(shortest, proposal.width ?? shortest)), height: full.height)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        subviews[1].place(at: bounds.origin, proposal: .unspecified)
    }
}

/// The active temp target and override side by side, followed by an optional item in its full or its short form. The
/// item always shows; the chips take the first `WatchChipStep` at which the line fits with the full item, then with
/// the short one.
struct WatchAdjustmentChips<Item: View>: View {
    private let adjustments: [WatchActiveAdjustment]
    private let now: Date
    private let item: ((_ short: Bool) -> Item)?

    init(adjustments: [WatchActiveAdjustment], now: Date, @ViewBuilder item: @escaping (_ short: Bool) -> Item) {
        self.adjustments = adjustments
        self.now = now
        self.item = item
    }

    var body: some View {
        if !adjustments.isEmpty {
            ViewThatFits(in: .horizontal) {
                // one list: the container wants an identity of its own for every line
                ForEach(Array(lines.enumerated()), id: \.offset) { line($0.element.step, short: $0.element.short) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// every step with the full item, then, with an item, every step with the short one
    private var lines: [(step: WatchChipStep, short: Bool)] {
        WatchChipStep.allCases.map { ($0, false) } + (item == nil ? [] : WatchChipStep.allCases.map { ($0, true) })
    }

    /// The priorities give the item its width first, then the chips all of the rest.
    private func line(_ step: WatchChipStep, short: Bool) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                ForEach(adjustments) { WatchAdjustmentChip(adjustment: $0, step: step, now: now) }
            }
            .layoutPriority(1)
            if let item {
                item(short)
                    .layoutPriority(2)
            }
        }
    }
}

extension WatchAdjustmentChips where Item == EmptyView {
    init(adjustments: [WatchActiveAdjustment], now: Date) {
        self.adjustments = adjustments
        self.now = now
        item = nil
    }
}
