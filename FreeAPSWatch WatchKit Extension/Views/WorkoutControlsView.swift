import SwiftUI
import WatchKit

// The session's controls page, as in the Workout app: end, pause or resume and Water Lock, then the treatments, as
// tinted platters with captions under the workout's name. Sizes are drawn for a 41 mm screen and scale with its width.

/// Fits without scrolling, so the crown does not scroll it; the Health note goes where it does not fit.
struct WorkoutControlsView: View {
    @EnvironmentObject var state: WatchStateModel
    @EnvironmentObject var workout: WorkoutManager
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    @State private var isEndConfirmationShown = false

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                let scale = WorkoutMetricsPage.scale(screenWidth: proxy.size.width)
                ViewThatFits(in: .vertical) {
                    controls(scale: scale, showsHealthNote: true)
                    controls(scale: scale, showsHealthNote: false)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.bottom, WorkoutSessionPager.indicatorHeight * scale)
            }
            .navigationTitle(workout.activity?.title ?? "")
            .toolbarForegroundStyle(workout.activity?.tint ?? Color.green, for: .navigationBar)
        }
        .opacity(isLuminanceReduced ? 0.7 : 1)
        .confirmationDialog("End workout?", isPresented: $isEndConfirmationShown, titleVisibility: .visible) {
            ForEach(endChoices, id: \.self) { choice in
                Button(choice.title, role: choice == .end ? .destructive : nil) { workout.end(choice) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func controls(scale: CGFloat, showsHealthNote: Bool) -> some View {
        VStack(spacing: 8 * scale) {
            if workout.phase == .ending {
                ProgressView()
                Text("Saving…")
                    .font(.footnote)
                    .foregroundStyle(Color.secondary)
            } else {
                HStack(alignment: .top, spacing: 6 * scale) {
                    platter("End", tint: .red, scale: scale) {
                        isEndConfirmationShown = true
                    } icon: {
                        symbol("xmark", scale: scale)
                    }
                    if workout.phase == .paused {
                        platter("Resume", tint: .yellow, scale: scale) {
                            workout.resume()
                        } icon: {
                            symbol("play.fill", scale: scale)
                        }
                    } else {
                        platter("Pause", tint: .yellow, scale: scale) {
                            workout.pause()
                        } icon: {
                            symbol("pause.fill", scale: scale)
                        }
                    }
                    if WKInterfaceDevice.current().waterResistanceRating.hasWaterLock {
                        platter("Lock", tint: .cyan, scale: scale) {
                            WKInterfaceDevice.current().enableWaterLock()
                        } icon: {
                            symbol("drop.fill", scale: scale)
                        }
                    } else {
                        // keeps the columns
                        Color.clear
                            .frame(width: 44 * scale, height: 1)
                    }
                }
                HStack(alignment: .top, spacing: 6 * scale) {
                    platter("Carbs", tint: .loopYellow, scale: scale) {
                        state.isCarbsViewActive = true
                    } icon: {
                        asset("carbs", scale: scale)
                    }
                    if state.profilesOrTempTargets {
                        platter("Target", tint: .loopGreen, scale: scale) {
                            state.isTempTargetViewActive = true
                        } icon: {
                            asset("target", scale: scale)
                        }
                    } else {
                        platter("Override", tint: .purple, scale: scale) {
                            state.isOverridesViewActive = true
                        } icon: {
                            symbol("person.fill", scale: scale)
                        }
                    }
                    platter("Bolus", tint: .insulin, scale: scale) {
                        state.isBolusViewActive = true
                    } icon: {
                        asset("bolus", scale: scale)
                    }
                }
            }
            if showsHealthNote {
                Text(WorkoutHealthSave.note(workout.activity ?? .other, setting: state.saveWorkouts))
                    .font(.footnote)
                    .foregroundStyle(Color.secondary)
                    .multilineTextAlignment(.center)
                    .scenePadding(.horizontal)
            }
        }
    }

    /// with the save setting off a workout can still be saved this once
    private var endChoices: [WorkoutEndChoice] {
        WorkoutHealthSave.endChoices(workout.activity ?? .other, setting: state.saveWorkouts)
    }

    /// A rounded square in the tint, its icon in the tint, the caption under it.
    private func platter<Icon: View>(
        _ title: String,
        tint: Color,
        scale: CGFloat,
        action: @escaping () -> Void,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        let side = 44 * scale
        return Button(action: action) {
            VStack(spacing: 4 * scale) {
                icon()
                    .foregroundStyle(tint)
                    .frame(width: side, height: side)
                    .background(tint.opacity(0.25), in: RoundedRectangle(cornerRadius: 18.5 * scale, style: .continuous))
                Text(title)
                    .font(.system(size: 12.5 * scale, weight: .medium))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(width: side)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func symbol(_ name: String, scale: CGFloat) -> some View {
        Image(systemName: name)
            .font(.system(size: 19 * scale, weight: .semibold))
    }

    private func asset(_ name: String, scale: CGFloat) -> some View {
        Image(name, bundle: nil)
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: 22 * scale, height: 22 * scale)
    }
}
