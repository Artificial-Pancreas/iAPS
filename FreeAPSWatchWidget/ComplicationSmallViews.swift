import SwiftUI
import WidgetKit

// Glucose in the small complication families, by the rectangular view's rules (`ComplicationSnapshot.SmallFamilyText`):
// a stale reading is grey with its age in orange, an old one loses its trend and delta, and "--" stands in without
// a snapshot. The source of a fresh reading shows as a symbol in the circular and inline ones; the corner has no room.

/// The value with the trend under it, and beside the trend the reading's source, from stale on its age.
/// What it draws is compared by `ComplicationSnapshot.drawsSame`: keep both in step.
struct ComplicationCircularView: View {
    let entry: ComplicationEntry

    var body: some View {
        let text = ComplicationSnapshot.SmallFamilyText(entry.snapshot, at: entry.date)
        let foreground = text.isDimmed ? Color.secondary : Color.primary
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: -1) {
                Text(text.value)
                    .font(.system(size: 22, weight: .semibold, design: .rounded))
                    .foregroundStyle(foreground)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                if text.trend != nil || text.age != nil || text.source != nil {
                    HStack(spacing: 2) {
                        if let trend = text.trend {
                            Text(trend)
                                .foregroundStyle(foreground)
                        }
                        if let age = text.age {
                            Text(age)
                                .foregroundStyle(Color.orange)
                        }
                        if let source = text.source {
                            Image(systemName: source.symbolName)
                                .font(.system(size: 9))
                                .foregroundStyle(Color.secondary)
                        }
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                }
            }
            .padding(.horizontal, 4)
        }
    }
}

/// The value in the corner; trend, delta and age along the curve.
/// What it draws is compared by `ComplicationSnapshot.drawsSame`: keep both in step.
struct ComplicationCornerView: View {
    let entry: ComplicationEntry

    var body: some View {
        let text = ComplicationSnapshot.SmallFamilyText(entry.snapshot, at: entry.date)
        let label = text.cornerLabel
        if label.isEmpty {
            value(text)
        } else {
            value(text)
                .widgetLabel {
                    Text(label)
                }
        }
    }

    private func value(_ text: ComplicationSnapshot.SmallFamilyText) -> some View {
        Text(text.value)
            .font(.system(size: 22, weight: .semibold, design: .rounded))
            .foregroundStyle(text.isDimmed ? Color.secondary : Color.primary)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
    }
}

/// One line of text: the face draws the inline family in its own style, so the age is the only staleness cue.
/// What it draws is compared by `ComplicationSnapshot.drawsSame`: keep both in step.
struct ComplicationInlineView: View {
    let entry: ComplicationEntry

    var body: some View {
        let text = ComplicationSnapshot.SmallFamilyText(entry.snapshot, at: entry.date)
        if let source = text.source {
            Label(text.inlineText, systemImage: source.symbolName)
        } else {
            Text(text.inlineText)
        }
    }
}
