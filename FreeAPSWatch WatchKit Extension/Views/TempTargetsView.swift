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

    @ScaledMetric(relativeTo: .body) private var stepWidth: CGFloat = 36
    @ScaledMetric(relativeTo: .body) private var stepHeight: CGFloat = 40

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
            row(
                .target,
                text: entry.targetText,
                value: $target,
                range: WatchCustomTempTarget.targetRange(mmol: mmol),
                step: WatchCustomTempTarget.targetStep(mmol: mmol),
                buttonStep: mmol ? 0.5 : 5
            )
            row(
                .duration,
                text: WatchCustomTempTarget.durationText(minutes),
                value: $minutes,
                range: WatchCustomTempTarget.durationRange(),
                step: WatchCustomTempTarget.durationStep,
                buttonStep: 15
            )
            if showsQuickDurations {
                HStack(spacing: 4) {
                    ForEach(WatchCustomTempTarget.quickDurations, id: \.self) { duration in
                        Button {
                            WKInterfaceDevice.current().play(.click)
                            minutes = duration
                            field = .duration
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

    private func row(
        _ row: Field,
        text: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        buttonStep: Double
    ) -> some View {
        let isSelected = field == row
        return HStack(spacing: 2) {
            if isSelected {
                stepButton("minus") { value.wrappedValue = max(value.wrappedValue - buttonStep, range.lowerBound) }
            }
            Spacer(minLength: 0)
            Text(text)
                .font(isSelected ? .title3 : .body)
                .foregroundStyle(isSelected ? Color.white : Color.secondary)
                .monospacedDigit()
                .focusable(isSelected)
                .digitalCrownRotation(
                    value,
                    from: range.lowerBound,
                    through: range.upperBound,
                    by: step,
                    sensitivity: .medium,
                    isContinuous: false,
                    isHapticFeedbackEnabled: true
                )
            Spacer(minLength: 0)
            if isSelected {
                stepButton("plus") { value.wrappedValue = min(value.wrappedValue + buttonStep, range.upperBound) }
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .contentShape(Rectangle())
        .onTapGesture { field = row }
    }

    private func stepButton(_ systemImage: String, action: @escaping () -> Void) -> some View {
        Button {
            WKInterfaceDevice.current().play(.click)
            action()
        } label: {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.blue)
                .frame(width: stepWidth, height: stepHeight)
                .background(Color.blue.opacity(0.2), in: Circle())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
