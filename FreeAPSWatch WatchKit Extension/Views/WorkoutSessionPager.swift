import SwiftUI
import WatchKit

/// The app's root during a session: the controls, the metrics and Now Playing side by side. The app root keeps
/// the selection, which opens on the metrics and returns to them on pause, resume and end. The controls' top bar has
/// the workout's name, the metrics' the loop status; each metrics screen starts with the glucose under it.
struct WorkoutSessionPager: View {
    /// what the pages leave free at the bottom for the dots, on a 41 mm screen
    static let indicatorHeight: CGFloat = 14

    @Binding var page: WorkoutSessionPage

    /// the window's safe-area top (under the clock), global; nil until measured
    @State private var systemTop: CGFloat?

    var body: some View {
        TabView(selection: $page) {
            WorkoutControlsView()
                .tag(WorkoutSessionPage.controls)
            WorkoutMetricsPager(systemTop: systemTop)
                .tag(WorkoutSessionPage.metrics)
            NowPlayingView()
                .tag(WorkoutSessionPage.nowPlaying)
        }
        .tabViewStyle(.page(indexDisplayMode: .always))
        // the window's root view, so its safe area is the system's; a watch always has the clock's inset
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.frame(in: .global).minY + proxy.safeAreaInsets.top
        } action: { top in
            systemTop = top > 0 ? top : nil
        }
    }
}
