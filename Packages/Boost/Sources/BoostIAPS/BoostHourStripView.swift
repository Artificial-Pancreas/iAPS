import SwiftUI

/// The Home strip, the info panel's second row, laid out from `BoostHourStrip`: now and the mode, the SMBs in pump
/// history in the last 60 minutes, and with steps on the steps over the activity profile %. A hairline above it parts
/// it from the first row.
/// The columns' widths depend on the strip's width and the steps setting alone (`Columns`), so nothing moves between
/// states. No background: the host's panel gives it one.
public struct BoostHourStripView: View {
    public let strip: BoostHourStrip
    /// The latest decision (every section).
    let openDecision: (BoostDecisionRecord) -> Void
    /// The history, before the first decision.
    let openHistory: (String?) -> Void

    @Environment(\.colorScheme) private var colorScheme

    public static let height: CGFloat = 46
    /// The symbol's circle, regular and narrow.
    static let well: CGFloat = 32
    static let narrowWell: CGFloat = 30

    /// The fixed columns; now's takes the rest. Regular while that leaves now `nowRegular`, else compact with a
    /// narrow now (smaller symbol and value, shorter captions).
    struct Columns: Equatable {
        var now: CGFloat
        var mode: CGFloat
        var total: CGFloat
        /// The steps over the profile %; 0 with steps off.
        var activity: CGFloat
        /// now's column below `nowRegular`.
        var narrow: Bool

        static let nowRegular: CGFloat = 128

        private struct Fixed {
            var mode: CGFloat
            var total: CGFloat
            var activity: CGFloat
            var sum: CGFloat { mode + total + activity }
        }

        private static let regular = Fixed(mode: 50, total: 70, activity: 88)
        private static let compact = Fixed(mode: 40, total: 56, activity: 84)

        static func make(width: CGFloat, steps: Bool) -> Columns {
            var fixed = [regular, compact].first { width - $0.sum >= nowRegular } ?? compact
            if !steps { fixed.activity = 0 }
            let now = max(0, width - fixed.sum)
            return Columns(now: now, mode: fixed.mode, total: fixed.total, activity: fixed.activity, narrow: now < nowRegular)
        }
    }

    public init(
        strip: BoostHourStrip,
        openDecision: @escaping (BoostDecisionRecord) -> Void,
        openHistory: @escaping (String?) -> Void
    ) {
        self.strip = strip
        self.openDecision = openDecision
        self.openHistory = openHistory
    }

    public var body: some View {
        GeometryReader { geo in
            let columns = Columns.make(width: geo.size.width, steps: strip.steps != nil)
            HStack(spacing: 0) {
                nowPart(narrow: columns.narrow)
                    .frame(width: columns.now)
                modePart
                    .frame(width: columns.mode)
                totalPart
                    .frame(width: columns.total)
                    .overlay(alignment: .leading) { separator }
                if let steps = strip.steps, let profile = strip.profile {
                    activityPart(steps, profile)
                        .frame(width: columns.activity)
                        .overlay(alignment: .leading) { separator }
                }
                Spacer(minLength: 0)
            }
        }
        .frame(height: Self.height)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(palette.hairline)
                .frame(height: 0.5)
                .padding(.horizontal, 12)
        }
    }

    private var palette: BoostStripPalette { BoostStripPalette(colorScheme) }

    private var separator: some View {
        Rectangle()
            .fill(palette.hairline)
            .frame(width: 0.5, height: Self.height - 18)
    }

    /// What a stale latest decision told: faded.
    private var staleOpacity: Double { strip.stale ? 0.42 : 1 }

    private func openLatest() {
        if let latest = strip.latest { openDecision(latest) } else { openHistory(nil) }
    }

    /// A column that opens the latest decision.
    private func tappable(_ content: some View) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture { openLatest() }
    }

    // MARK: Now and the mode

    private func nowPart(narrow: Bool) -> some View {
        let now = strip.now
        let color = palette.color(now.category)
        return tappable(
            HStack(spacing: narrow ? 4 : 6) {
                Image(systemName: now.symbol)
                    .font(.system(size: narrow ? 15 : 16, weight: .semibold))
                    .foregroundStyle(color)
                    .frame(width: narrow ? Self.narrowWell : Self.well, height: narrow ? Self.narrowWell : Self.well)
                    .background(Circle().fill(palette.well(now.category)))
                VStack(alignment: .leading, spacing: 0) {
                    Text(now.value)
                        .font(.system(size: narrow ? 14 : 15, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(now.category == .idle ? palette.secondary : color)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    ViewThatFits(in: .horizontal) {
                        Text(now.caption)
                        Text(now.shortCaption)
                            .minimumScaleFactor(0.85)
                    }
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.secondary)
                    .lineLimit(1)
                }
                .layoutPriority(1)
                Spacer(minLength: 0)
            }
            .padding(.leading, narrow ? 7 : 10)
            .padding(.trailing, narrow ? 2 : 3)
        )
    }

    /// The mode's symbol over its name; blank, its width kept, without one.
    private var modePart: some View {
        tappable(
            Group {
                if let mode = strip.mode {
                    let color = mode.pausing ? palette.color(.paused) : palette.icon
                    VStack(spacing: 3) {
                        Image(systemName: mode.kind.symbol)
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(color)
                            .frame(height: 19)
                        Text(mode.kind.caption)
                            .font(.system(size: 8, weight: mode.pausing ? .semibold : .regular))
                            .foregroundStyle(mode.pausing ? color : palette.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.9)
                    }
                    .opacity(staleOpacity)
                } else {
                    Color.clear
                }
            }
        )
    }

    // MARK: The hour

    /// The SMBs in pump history in the last 60 minutes, whoever decided them: the figure, the unit smaller, "60 min"
    /// under it; a dim dash without one.
    private var totalPart: some View {
        tappable(
            VStack(spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 1.5) {
                    Text(strip.totalValue)
                        .font(.system(size: 17, weight: strip.totalUnit == nil ? .medium : .semibold))
                        .monospacedDigit()
                        .foregroundStyle(strip.totalUnit == nil ? palette.dim : palette.primary)
                    if let unit = strip.totalUnit {
                        Text(unit)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(palette.secondary)
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                Text(BoostHourStrip.totalCaption)
                    .font(.system(size: 9.5))
                    .foregroundStyle(palette.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 3)
        )
    }

    // MARK: Steps and the profile %

    /// The steps over the profile % and its activity word; at 100% the steps alone, centred.
    private func activityPart(_ steps: BoostHourStrip.Steps, _ profile: BoostHourStrip.Profile) -> some View {
        tappable(
            VStack(spacing: 2) {
                HStack(spacing: 2) {
                    Image(systemName: steps.symbol)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(steps.unavailable ? palette.color(.limited) : palette.icon)
                    Text(steps.value)
                        .font(.system(size: 14, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(palette.primary)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                if let line = profile.line {
                    ViewThatFits(in: .horizontal) {
                        Text(line)
                        Text(profile.shortLine ?? line)
                        Text(profile.value)
                    }
                    .font(.system(size: 10.5, weight: profile.changed ? .semibold : .regular))
                    .monospacedDigit()
                    .foregroundStyle(profile.changed ? palette.primary : palette.dim)
                    .lineLimit(1)
                }
            }
            .padding(.horizontal, 3)
            .opacity(staleOpacity)
        )
    }
}
