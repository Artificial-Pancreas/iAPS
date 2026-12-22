import SwiftUI
import WidgetKit

// Glucose in the small complication families, by the rectangular view's rules (`ComplicationSnapshot.SmallFamilyText`):
// a stale reading is grey with its age in orange, an old one loses its trend and delta, and "--" stands in without
// a snapshot.

/// The value with the trend under it, and the age beside the trend from stale on.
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
                if text.trend != nil || text.age != nil {
                    HStack(spacing: 2) {
                        if let trend = text.trend {
                            Text(trend)
                                .foregroundStyle(foreground)
                        }
                        if let age = text.age {
                            Text(age)
                                .foregroundStyle(Color.orange)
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
struct ComplicationInlineView: View {
    let entry: ComplicationEntry

    var body: some View {
        Text(ComplicationSnapshot.SmallFamilyText(entry.snapshot, at: entry.date).inlineText)
    }
}
