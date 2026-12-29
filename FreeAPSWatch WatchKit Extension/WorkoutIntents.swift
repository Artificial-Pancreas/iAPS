import AppIntents

// App Intents for the Action button of Apple Watch Ultra: the first press starts the workout type chosen in
// Settings > Action Button, a press during the session pauses or resumes it, and the Action and side buttons
// pressed together pause or resume it.

/// The activity types as the workout styles listed in the Action button settings; raw values match `WorkoutActivity`.
enum WorkoutIntentStyle: String, AppEnum {
    case walk
    case run
    case indoorRun
    case cycle
    case indoorCycle
    case hike
    case poolSwim
    case openWaterSwim
    case strength
    case other

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Workout"

    static let caseDisplayRepresentations: [WorkoutIntentStyle: DisplayRepresentation] = [
        .walk: DisplayRepresentation(title: "Walk", image: .init(systemName: "figure.walk")),
        .run: DisplayRepresentation(title: "Outdoor run", image: .init(systemName: "figure.run")),
        .indoorRun: DisplayRepresentation(title: "Indoor run", image: .init(systemName: "figure.run")),
        .cycle: DisplayRepresentation(title: "Outdoor cycle", image: .init(systemName: "figure.outdoor.cycle")),
        .indoorCycle: DisplayRepresentation(title: "Indoor cycle", image: .init(systemName: "figure.indoor.cycle")),
        .hike: DisplayRepresentation(title: "Hike", image: .init(systemName: "figure.hiking")),
        .poolSwim: DisplayRepresentation(title: "Pool swim", image: .init(systemName: "figure.pool.swim")),
        .openWaterSwim: DisplayRepresentation(title: "Open water swim", image: .init(systemName: "figure.open.water.swim")),
        .strength: DisplayRepresentation(title: "Strength", image: .init(systemName: "figure.strengthtraining.traditional")),
        .other: DisplayRepresentation(title: "Other", image: .init(systemName: "figure.mixed.cardio"))
    ]

    init(_ activity: WorkoutActivity) {
        switch activity {
        case .walk: self = .walk
        case .run: self = .run
        case .indoorRun: self = .indoorRun
        case .cycle: self = .cycle
        case .indoorCycle: self = .indoorCycle
        case .hike: self = .hike
        case .poolSwim: self = .poolSwim
        case .openWaterSwim: self = .openWaterSwim
        case .strength: self = .strength
        case .other: self = .other
        }
    }

    var activity: WorkoutActivity {
        switch self {
        case .walk: return .walk
        case .run: return .run
        case .indoorRun: return .indoorRun
        case .cycle: return .cycle
        case .indoorCycle: return .indoorCycle
        case .hike: return .hike
        case .poolSwim: return .poolSwim
        case .openWaterSwim: return .openWaterSwim
        case .strength: return .strength
        case .other: return .other
        }
    }
}

/// The system shows the app only once `perform` returns, and fails the start unless that happens with a session
/// started within 30 seconds: `perform` starts the session without waiting for Health and returns.
struct StartIAPSWorkoutIntent: StartWorkoutIntent {
    static let title: LocalizedStringResource = "Start Workout"

    static var suggestedWorkouts: [StartIAPSWorkoutIntent] {
        WorkoutActivity.allCases.map { StartIAPSWorkoutIntent(style: WorkoutIntentStyle($0)) }
    }

    @Parameter(title: "Workout") var workoutStyle: WorkoutIntentStyle

    init() {
        workoutStyle = .walk
    }

    var displayRepresentation: DisplayRepresentation {
        WorkoutIntentStyle.caseDisplayRepresentations[workoutStyle] ?? DisplayRepresentation(title: "Workout")
    }

    /// Selects the workout page; a session that is already active is kept, not doubled.
    @MainActor func perform() async throws -> some IntentResult {
        switch WorkoutManager.shared.startFromActionButton(workoutStyle.activity) {
        case .alreadyActive,
             .started:
            return .result(actionButtonIntent: ToggleIAPSWorkoutPauseIntent())
        case let .failed(message):
            throw WorkoutIntentError(message: message)
        }
    }
}

/// The Action button's press while a session is active.
struct ToggleIAPSWorkoutPauseIntent: AppIntent {
    static let title: LocalizedStringResource = "Pause or Resume Workout"
    static let isDiscoverable = false

    @MainActor func perform() async throws -> some IntentResult {
        WorkoutManager.shared.togglePause()
        return .result()
    }
}

/// The Action and side buttons pressed together while running.
struct PauseIAPSWorkoutIntent: PauseWorkoutIntent {
    static let title: LocalizedStringResource = "Pause Workout"

    @MainActor func perform() async throws -> some IntentResult {
        WorkoutManager.shared.pause()
        return .result()
    }
}

/// The Action and side buttons pressed together while paused.
struct ResumeIAPSWorkoutIntent: ResumeWorkoutIntent {
    static let title: LocalizedStringResource = "Resume Workout"

    @MainActor func perform() async throws -> some IntentResult {
        WorkoutManager.shared.resume()
        return .result()
    }
}

struct WorkoutIntentError: Error, CustomLocalizedStringResourceConvertible {
    let message: String

    var localizedStringResource: LocalizedStringResource { "\(message)" }
}

enum WorkoutActionButton {
    /// Makes the Action button's press during the session pause or resume it, also for a session started in the app.
    static func setNextAction(for activity: WorkoutActivity) async {
        let start = StartIAPSWorkoutIntent(style: WorkoutIntentStyle(activity))
        _ = try? await start.donate(result: .result(actionButtonIntent: ToggleIAPSWorkoutPauseIntent()))
    }
}
