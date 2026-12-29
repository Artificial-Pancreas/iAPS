import SwiftUI
import WatchConnectivity

@main struct FreeAPSApp: App {
    /// The only WCSession delegate. Created at launch, also for a background launch without UI,
    /// so transfers that wake the app are received.
    private static let state = WatchStateModel()

    /// recovers an active workout session after a relaunch
    @WKApplicationDelegateAdaptor(WatchAppDelegate.self) private var appDelegate

    @Environment(\.scenePhase) private var scenePhase

    init() {
        DirectSensorHost.shared.onDisplay = { display in
            DispatchQueue.main.async { Self.state.directSensor = display }
        }
        // a relaunch by Bluetooth hands the sensor's link to a manager made before this returns; and the phone's
        // commands, which the state's session delivers, find it
        DirectSensorHost.shared.launched()
        _ = Self.state
        WorkoutManager.shared.glucoseReading = { Self.state.workoutGlucoseReading }
        WatchActivityPhoneFeed.shared.complicationReceiver = { Self.state.storeComplication($0) }
        WatchActivityPhoneFeed.shared.launched()
        ComplicationReload.shared.refreshInstalled()
    }

    @SceneBuilder var body: some Scene {
        WindowGroup {
            WatchPagesView()
                .environmentObject(Self.state)
                .environmentObject(WorkoutManager.shared)
                .environmentObject(WatchActivityMonitor.shared)
                // `onAppear` does not run again when the app returns to the foreground
                .onChange(of: scenePhase) { _, phase in
                    DirectSensorHost.shared.appPhaseChanged(active: phase == .active, background: phase == .background)
                    guard phase == .active else {
                        // a refresh due while the app is in front does not run: the chain restarts from leaving it
                        WatchActivityPhoneFeed.shared.restartRefreshChain()
                        return
                    }
                    // the faces may have changed
                    ComplicationReload.shared.refreshInstalled()
                    // the clock stood still behind the front
                    Self.state.refreshClock()
                    Self.state.requestState()
                    WatchActivityMonitor.shared.refresh()
                    WatchActivityPhoneFeed.shared.trigger(
                        .becameActive,
                        isWorkoutRecording: WorkoutManager.shared.phase.isRecording
                    )
                }
                // the first phase may be there before `onChange` watches it
                .onAppear {
                    if scenePhase == .active { DirectSensorHost.shared.appPhaseChanged(active: true, background: false) }
                }
        }
        .backgroundTask(.watchConnectivity) {
            DirectSensorHost.shared.kick()
            // a push delivered just before the task started still counts as its content
            let since = Date.now.addingTimeInterval(-30)
            await Self.receivePendingContent()
            await Self.wake(ComplicationTransferClock.shared.received(since: since) ? .push : .connectivity)
        }
        .backgroundTask(.appRefresh(WatchRefreshSchedule.identifier)) {
            DirectSensorHost.shared.kick()
            await Self.wake(.refresh)
        }
        .backgroundTask(.bluetoothAlert) {
            // beside the wait for the reading, within the same runtime
            async let sample: Void = Self.wake(.sensorReading)
            await DirectSensorHost.shared.bluetoothWake()
            await sample
        }

//        WKNotificationScene(controller: NotificationController.self, category: "FreeAPSCategory")
    }

    /// Background runtime outside workouts, from the app's scheduled refresh, a transfer from the phone or Bluetooth: the
    /// wake's work (`WatchActivityPhoneFeed`) within it. Returning completes the system's task; when its time runs out
    /// the work is cancelled.
    private static func wake(_ trigger: WatchActivitySendSchedule.Trigger) async {
        ComplicationReload.shared.refreshInstalled()
        let task = await MainActor.run {
            WatchActivityPhoneFeed.shared.trigger(trigger, isWorkoutRecording: WorkoutManager.shared.phase.isRecording)
        }
        await withTaskCancellationHandler {
            await task?.value
        } onCancel: {
            task?.cancel()
        }
    }

    /// Returns, completing the background task, once the session has been activated with nothing pending
    /// for two consecutive checks (time for the delegate to finish the last item), or after `timeout`.
    private static func receivePendingContent(timeout: TimeInterval = 5) async {
        let session = WCSession.default
        let deadline = Date.now.addingTimeInterval(timeout)
        var wasIdle = false
        while Date.now < deadline, !Task.isCancelled {
            let isIdle = session.activationState == .activated && !session.hasContentPending
            if isIdle, wasIdle { return }
            wasIdle = isIdle
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
    }
}

/// Without a session three vertical pages, all always there: main, treatments and workouts, with the last
/// session's summary as a sheet over them; during a session its own pager. The treatments' entry screens are
/// one sheet over either root. Drives the periodic state requests, so they keep coming whichever page is
/// visible, the workout manager's tick for its samples to the phone, and the activity samples' tick.
private struct WatchPagesView: View {
    @EnvironmentObject var state: WatchStateModel
    @EnvironmentObject var workout: WorkoutManager
    @EnvironmentObject var activity: WatchActivityMonitor
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    @State private var page = WatchPage.main
    @State private var sessionPage = WorkoutSessionPage.metrics
    @State private var lastStateRequest: Date?

    var body: some View {
        Group {
            switch WatchRoot(phase: workout.phase) {
            case .idle:
                idlePages
            case .session:
                WorkoutSessionPager(page: $sessionPage)
            }
        }
        // over whichever page is visible
        .overlay { confirmations }
        .alert(state.treatmentNotice ?? "", isPresented: isTreatmentNoticeShown) {
            Button("OK", role: .cancel) {}
        }
        // attached above the pages: a link pushed from a vertical page pops straight back when the pages redraw
        .sheet(item: entryScreen) { screen in
            NavigationStack {
                switch screen {
                case .carbs: CarbsView()
                case .tempTargets: TempTargetsView()
                case .overrides: OverridesView()
                case .bolus: BolusView()
                }
            }
            .environmentObject(state)
        }
        .sheet(isPresented: $state.isDirectSensorViewActive) {
            NavigationStack { DirectSensorView() }
                .environmentObject(state)
        }
        .onAppear(perform: activity.start)
        .onReceive(state.timer, perform: tick)
        .onChange(of: workout.phase) { old, new in
            page = WatchPage.selection(page, from: old, to: new)
            withAnimation { sessionPage = WorkoutSessionPage.selection(sessionPage, from: old, to: new) }
        }
        .onChange(of: workout.isWorkoutPageRequested, initial: true) { _, requested in
            guard requested else { return }
            workout.workoutPageShown()
            page = .main
            sessionPage = .metrics
        }
    }

    private var idlePages: some View {
        NavigationView {
            TabView(selection: $page) {
                MainView()
                    .tag(WatchPage.main)
                TreatmentsPage()
                    .tag(WatchPage.treatments)
                WorkoutsPage()
                    .tag(WatchPage.workouts)
            }
            .tabViewStyle(.verticalPage)
        }
        .sheet(isPresented: isSummaryShown) {
            if let summary = workout.summary {
                WorkoutSummaryView(summary: summary) { workout.dismissSummary() }
            }
        }
    }

    private var isTreatmentNoticeShown: Binding<Bool> {
        Binding(
            get: { state.treatmentNotice != nil },
            set: { isShown in
                if !isShown { state.treatmentNotice = nil }
            }
        )
    }

    /// closing the sheet dismisses the summary
    private var isSummaryShown: Binding<Bool> {
        Binding(
            get: { WatchRoot.showsSummary(phase: workout.phase, hasSummary: workout.summary != nil) },
            set: { isShown in
                if !isShown { workout.dismissSummary() }
            }
        )
    }

    @ViewBuilder private var confirmations: some View {
        if state.isConfirmationViewActive {
            ConfirmationView(success: $state.confirmationSuccess)
                .padding()
                .background(Rectangle().fill(.black))
        }

        if state.isConfirmationBolusViewActive {
            BolusConfirmationView()
                .environmentObject(state)
                .padding()
                .background(Rectangle().fill(.black))
        }
    }

    /// the state's flags as one item; dismissing clears them all
    private var entryScreen: Binding<WatchEntryScreen?> {
        Binding(
            get: {
                WatchEntryScreen(
                    carbs: state.isCarbsViewActive,
                    tempTargets: state.isTempTargetViewActive,
                    overrides: state.isOverridesViewActive,
                    bolus: state.isBolusViewActive
                )
            },
            set: { screen in
                guard screen == nil else { return }
                state.isCarbsViewActive = false
                state.isTempTargetViewActive = false
                state.isOverridesViewActive = false
                state.isBolusViewActive = false
            }
        )
    }

    /// Every 10 s while the screen is lit; once a minute with the wrist down, where the system
    /// redraws about that often anyway. Behind the front the timer also fires when a refresh or a push resumes
    /// the app: their wakes send their own sample, so the tick does not reach the phone then.
    private func tick(_ date: Date) {
        workout.tick(at: date)
        activity.refreshDayIfNeeded(at: date)
        let isWorkoutRecording = workout.phase.isRecording
        guard WatchActivitySendSchedule.tickReachesPhone(appState: .current, isWorkoutRecording: isWorkoutRecording)
        else {
            // still app code running: keeps the refresh chain alive
            WatchActivityPhoneFeed.shared.restartRefreshChainIfOverdue(now: date)
            return
        }
        WatchActivityPhoneFeed.shared.trigger(.tick, now: date, isWorkoutRecording: isWorkoutRecording)
        state.refreshClock(date)
        guard WatchStateRequestSchedule.isDue(
            now: date,
            lastRequest: lastStateRequest,
            isLuminanceReduced: isLuminanceReduced
        ) else { return }
        lastStateRequest = date
        state.requestState()
    }
}

private extension WatchStateModel {
    var workoutGlucoseReading: WorkoutGlucoseReading? {
        WorkoutGlucoseReading(direct: glucoseGlance, now: Date(), isReceived: hasReceivedState)
            ?? WorkoutGlucoseReading(glucose: glucose, trend: trend, isReceived: hasReceivedState)
    }
}
