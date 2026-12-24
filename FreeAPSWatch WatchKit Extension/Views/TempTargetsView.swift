import SwiftUI

/// The running temp target, the phone's presets, "Custom…" for one entered here, and cancel.
struct TempTargetsView: View {
    @EnvironmentObject var state: WatchStateModel

    @State private var isCustomShown = false

    var body: some View {
        List {
            if let running = state.activeAdjustments(at: state.timerDate).first(where: { $0.kind == .tempTarget }) {
                Section {
                    VStack(alignment: .leading) {
                        HStack {
                            Text(running.name)
                            Spacer()
                            Text(WatchActiveAdjustment.remainingText(until: running.until, now: state.timerDate))
                                .foregroundColor(.loopGreen)
                        }
                        if let detail = running.detail {
                            Text(detail).font(.caption2).foregroundColor(.secondary)
                        }
                    }
                } header: {
                    Text("Running")
                }
            }

            ForEach(state.tempTargets) { target in
                Button {
                    WKInterfaceDevice.current().play(.click)
                    state.enactTempTarget(id: target.id)
                } label: {
                    VStack(alignment: .leading) {
                        HStack {
                            Text(target.name)
                            if let until = target.until, until > Date() {
                                Spacer()
                                Text(until, style: .timer).foregroundColor(.loopGreen)
                            }
                        }
                        Text(target.description).font(.caption2).foregroundColor(.secondary)
                    }
                }
            }

            Button {
                isCustomShown = true
            } label: {
                Text("Custom…")
            }

            Button {
                WKInterfaceDevice.current().play(.click)
                state.enactTempTarget(id: "cancel")
            } label: {
                Text("Cancel Temp Target")
            }
        }
        .navigationTitle("Temp Targets")
        .navigationDestination(isPresented: $isCustomShown) {
            CustomTempTargetView(mmol: state.usesMmol)
        }
    }
}

/// Target and duration on the crown: the selected row has −/+ and takes the crown, a tap selects the other. Quick
/// durations where there is room; Set asks to confirm.
private struct CustomTempTargetView: View {
    @EnvironmentObject var state: WatchStateModel

    private enum Field {
        case target
        case duration
    }

    private static let lastTargetKey = "tempTarget.custom.mgdl"
    private static let lastDurationKey = "tempTarget.custom.minutes"

    let mmol: Bool

    @State private var field = Field.target
    @State private var target: Double
    @State private var minutes: Double
    @State private var isConfirming = false

    init(mmol: Bool) {
        self.mmol = mmol
        let defaults = UserDefaults.standard
        _target = State(initialValue: WatchCustomTempTarget.initialTarget(
            lastMgdl: defaults.object(forKey: Self.lastTargetKey) as? Double,
            mmol: mmol
        ))
        _minutes = State(initialValue: WatchCustomTempTarget.initialDuration(
            last: defaults.object(forKey: Self.lastDurationKey) as? Double
        ))
    }

    private var entry: WatchCustomTempTarget {
        WatchCustomTempTarget(target: target, mmol: mmol, minutes: minutes)
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            content(showsQuickDurations: true)
            content(showsQuickDurations: false)
        }
        .scenePadding(.horizontal)
        .navigationTitle("Custom")
        .confirmationDialog(
            "\(entry.targetText) for \(WatchCustomTempTarget.durationText(entry.minutes))",
            isPresented: $isConfirming,
            titleVisibility: .visible
        ) {
            Button("Set Temp Target") {
                WKInterfaceDevice.current().play(.click)
                UserDefaults.standard.set(entry.mgdl, forKey: Self.lastTargetKey)
                UserDefaults.standard.set(entry.minutes, forKey: Self.lastDurationKey)
                state.enactCustomTempTarget(entry)
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func content(showsQuickDurations: Bool) -> some View {
        VStack(spacing: 4) {
            WatchCrownRow(
                text: entry.targetText,
                value: $target,
                range: WatchCustomTempTarget.targetRange(mmol: mmol),
                step: WatchCustomTempTarget.targetStep(mmol: mmol),
                buttonStep: mmol ? 0.5 : 5,
                isSelected: field == .target
            ) { field = .target }
            WatchCrownRow(
                text: WatchCustomTempTarget.durationText(minutes),
                value: $minutes,
                range: WatchCustomTempTarget.durationRange(),
                step: WatchCustomTempTarget.durationStep,
                buttonStep: 15,
                isSelected: field == .duration
            ) { field = .duration }
            if showsQuickDurations {
                WatchQuickDurations { duration in
                    minutes = duration
                    field = .duration
                }
            }
            Button {
                isConfirming = true
            } label: {
                Text("Set").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.blue)
            .disabled(!entry.isValid)
        }
    }
}

/// A value on the crown, in the custom temp target's and override's screens: selected it has −/+ and takes the crown,
/// a tap selects it.
struct WatchCrownRow: View {
    let text: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let buttonStep: Double
    let isSelected: Bool
    let onSelect: () -> Void

    /// −/+ grow with the text size up to the watch's default control height, and give way to the value on a
    /// narrow screen
    @ScaledMetric(relativeTo: .body) private var stepWidth: CGFloat = 36
    @ScaledMetric(relativeTo: .body) private var stepHeight: CGFloat = 40
    private let stepLimits: ClosedRange<CGFloat> = 26 ... 44

    init(
        text: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        buttonStep: Double,
        isSelected: Bool,
        onSelect: @escaping () -> Void
    ) {
        self.text = text
        _value = value
        self.range = range
        self.step = step
        self.buttonStep = buttonStep
        self.isSelected = isSelected
        self.onSelect = onSelect
    }

    var body: some View {
        HStack(spacing: 2) {
            if isSelected {
                stepButton("minus") { value = max(value - buttonStep, range.lowerBound) }
            }
            Spacer(minLength: 0)
            Text(text)
                .font(isSelected ? .title3 : .body)
                .foregroundStyle(isSelected ? Color.white : Color.secondary)
                .monospacedDigit()
                .focusable(isSelected)
                .digitalCrownRotation(
                    $value,
                    from: range.lowerBound,
                    through: range.upperBound,
                    by: step,
                    sensitivity: .medium,
                    isContinuous: false,
                    isHapticFeedbackEnabled: true
                )
                .layoutPriority(1)
            Spacer(minLength: 0)
            if isSelected {
                stepButton("plus") { value = min(value + buttonStep, range.upperBound) }
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.5)
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
    }

    private func stepButton(_ systemImage: String, action: @escaping () -> Void) -> some View {
        let width = min(stepWidth, stepLimits.upperBound)
        let height = min(stepHeight, stepLimits.upperBound)
        return Button {
            WKInterfaceDevice.current().play(.click)
            action()
        } label: {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.blue)
                // the ideal height keeps the quick durations from squeezing the buttons
                .frame(
                    minWidth: stepLimits.lowerBound,
                    idealWidth: width,
                    maxWidth: width,
                    minHeight: stepLimits.lowerBound,
                    idealHeight: height,
                    maxHeight: height
                )
                .background(Color.blue.opacity(0.2), in: Capsule())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The quick durations of the custom temp target's and override's screens.
struct WatchQuickDurations: View {
    let onSelect: (Double) -> Void

    var body: some View {
        HStack(spacing: 4) {
            ForEach(WatchCustomTempTarget.quickDurations, id: \.self) { duration in
                Button {
                    WKInterfaceDevice.current().play(.click)
                    onSelect(duration)
                } label: {
                    Text(WatchCustomTempTarget.durationText(duration))
                        .font(.caption2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
    }
}

struct TempTargetsView_Previews: PreviewProvider {
    static var previews: some View {
        let model = WatchStateModel()
        model.tempTargets = [
            TempTargetWatchPreset(
                name: "Target 0",
                id: UUID().uuidString,
                description: "blablabla",
                until: Date().addingTimeInterval(60 * 60)
            ),
            TempTargetWatchPreset(name: "target1", id: UUID().uuidString, description: "blablabla", until: nil),
            TempTargetWatchPreset(name: "🤖 Target 2", id: UUID().uuidString, description: "blablabla", until: nil)
        ]
        return TempTargetsView().environmentObject(model)
    }
}
