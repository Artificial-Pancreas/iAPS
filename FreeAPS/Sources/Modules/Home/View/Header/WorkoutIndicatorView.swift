import SwiftUI

// Workout indicator in Home's watch row, above the watch symbol.

/// While a watch workout is active: the activity's symbol, and a pause symbol while paused.
/// `timerDate` ends a workout whose samples stopped coming.
struct WorkoutIndicatorView: View {
    @Environment(AppUIState.self) private var appUIState

    let timerDate: Date

    var body: some View {
        if let sample = WorkoutFeedState(latest: appUIState.watchWorkout, now: timerDate).sample {
            HStack(spacing: 2) {
                Image(systemName: sample.activity.symbolName)
                if sample.phase == .paused {
                    Image(systemName: "pause.fill")
                        .imageScale(.small)
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        }
    }
}
