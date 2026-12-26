import SwiftUI
import WidgetKit

/// App glyph that opens the app; replaces the ClockKit launcher complication.
struct LauncherWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: ComplicationStore.launcherKind, provider: LauncherProvider()) { _ in
            LauncherView()
                .containerBackground(for: .widget) {}
        }
        .configurationDisplayName("iAPS launcher")
        .description("Opens iAPS")
        .supportedFamilies([.accessoryCircular, .accessoryCorner])
    }
}

struct LauncherEntry: TimelineEntry {
    let date: Date
}

struct LauncherProvider: TimelineProvider {
    func placeholder(in _: Context) -> LauncherEntry {
        LauncherEntry(date: .now)
    }

    func getSnapshot(in _: Context, completion: @escaping (LauncherEntry) -> Void) {
        completion(LauncherEntry(date: .now))
    }

    func getTimeline(in _: Context, completion: @escaping (Timeline<LauncherEntry>) -> Void) {
        completion(Timeline(entries: [LauncherEntry(date: .now)], policy: .never))
    }
}

struct LauncherView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        switch family {
        case .accessoryCorner:
            glyph
                .widgetLabel {
                    Text(verbatim: "iAPS")
                }
        default:
            ZStack {
                AccessoryWidgetBackground()
                // inset so the shield's top corners stay inside the circle
                glyph
                    .scaleEffect(0.7)
            }
        }
    }

    /// Gradient artwork in full colour; elsewhere its alpha as a template, in the face's accent group.
    private var glyph: some View {
        Image("LauncherGlyph")
            .renderingMode(renderingMode == .fullColor ? .original : .template)
            .resizable()
            .scaledToFit()
            .widgetAccentable()
            .unredacted()
    }
}
