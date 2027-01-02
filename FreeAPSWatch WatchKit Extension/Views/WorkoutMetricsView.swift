import SwiftUI

// The elapsed workout time of the session's metrics.

/// Elapsed workout time. Ticks only while running, at the cadence the system allows
/// (once a minute without seconds when the wrist is down).
struct WorkoutElapsedText: View {
    let clock: WorkoutClock

    var body: some View {
        Group {
            if let runningSince = clock.runningSince {
                TimelineView(.periodic(from: runningSince, by: 1)) { context in
                    Text(
                        WorkoutFormatter.elapsed(
                            clock.elapsed(at: context.date),
                            showsSeconds: context.cadence < .minutes
                        )
                    )
                }
            } else {
                Text(WorkoutFormatter.elapsed(clock.elapsed(at: Date()), showsSeconds: true))
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
    }
}
