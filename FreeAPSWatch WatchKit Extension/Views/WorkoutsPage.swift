import SwiftUI

// Third page without a session: the activity types that start a workout session, as cards in the Workout app's
// style, the last one started first; below them the sensor the watch reads itself, while it is on.
struct WorkoutsPage: View {
    @EnvironmentObject var workout: WorkoutManager

    /// the tapped card, which shows the progress until the session starts
    @State private var startingActivity: WorkoutActivity?
    @State private var lastUsed = WorkoutActivity.lastUsed()

    var body: some View {
        // longer than the screen; from its top the crown pages back up
        ScrollView {
            VStack(spacing: 6) {
                if let error = workout.startError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(Color.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                WorkoutActivityCards(
                    activities: WorkoutActivity.ordered(lastUsed: lastUsed),
                    startingActivity: workout.phase == .starting ? startingActivity : nil,
                    pick: start
                )
                DirectSensorRow()
            }
            .scenePadding(.horizontal)
        }
        .onChange(of: workout.phase) { _, phase in
            if phase != .starting { startingActivity = nil }
            lastUsed = WorkoutActivity.lastUsed()
        }
    }

    /// a second tap while one is starting is ignored by the manager
    private func start(_ activity: WorkoutActivity, poolLength: WorkoutPoolLength?) {
        guard workout.phase == .idle else { return }
        startingActivity = activity
        Task { await workout.start(activity, poolLength: poolLength) }
    }
}

/// The activity types as cards: the glyph on a tinted circle at the top, the name at the bottom; a pool swim starts
/// with the last length, which its "…" button changes.
struct WorkoutActivityCards: View {
    let activities: [WorkoutActivity]
    /// shows the progress instead of its glyph
    let startingActivity: WorkoutActivity?
    let pick: (WorkoutActivity, WorkoutPoolLength?) -> Void

    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 28
    @ScaledMetric(relativeTo: .body) private var moreSize: CGFloat = 24
    @State private var isPoolLengthShown = false

    var body: some View {
        VStack(spacing: 6) {
            ForEach(activities) { activity in
                card(activity)
            }
        }
        .confirmationDialog("Pool length", isPresented: $isPoolLengthShown, titleVisibility: .visible) {
            ForEach(WorkoutPoolLength.ordered(last: WorkoutPoolLength.stored())) { length in
                Button(length.title) { pick(.poolSwim, length) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func card(_ activity: WorkoutActivity) -> some View {
        let tint = activity.tint
        return Button {
            pick(activity, nil)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    Circle()
                        .fill(tint.opacity(0.25))
                    if startingActivity == activity {
                        ProgressView()
                    } else {
                        Image(systemName: activity.symbolName)
                            .font(.system(size: iconSize * 0.55, weight: .semibold))
                            .foregroundStyle(tint)
                    }
                }
                .frame(width: iconSize, height: iconSize)
                Text(activity.title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(EdgeInsets(top: 8, leading: 8, bottom: 9, trailing: 8))
            .workoutsPageCard(tint.opacity(0.14))
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            if activity.swimmingLocation == .pool {
                Button {
                    isPoolLengthShown = true
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(tint)
                        .frame(width: moreSize, height: moreSize)
                        .background(Color(white: 0.23), in: Circle())
                }
                .buttonStyle(.plain)
                .padding(8)
            }
        }
    }
}

extension View {
    /// The shape of everything on the workouts page that can be tapped.
    func workoutsPageCard(_ fill: Color) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return background(fill, in: shape).contentShape(shape)
    }
}

/// A row in the look of the activity cards, of single height: the symbol on a tinted circle, a title and a status that
/// takes two lines when it is long. The label of a plain button.
struct WorkoutsPageRow: View {
    let symbolName: String
    let title: String
    let status: String
    let tint: Color
    var statusColor = Color.secondary

    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 28

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbolName)
                .font(.system(size: iconSize * 0.5, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: iconSize, height: iconSize)
                .background(tint.opacity(0.25), in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(status)
                    .font(.footnote)
                    .foregroundStyle(statusColor)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(8)
        .workoutsPageCard(tint.opacity(0.14))
    }
}

extension WorkoutActivity {
    /// as the Workout app groups them: on foot green, cycling yellow, water blue
    var tint: Color {
        switch self {
        case .hike,
             .indoorRun,
             .run,
             .walk: return .green
        case .cycle,
             .indoorCycle: return .yellow
        case .openWaterSwim,
             .poolSwim: return .cyan
        case .strength: return .orange
        case .other: return .mint
        }
    }
}
