import SwiftUI

/// The running override, the phone's other presets, "Custom…" for one entered here, and cancel. A tap starts a preset,
/// and asks to cancel the running override.
struct OverridesView: View {
    @EnvironmentObject var state: WatchStateModel

    @State private var isCustomShown = false
    @State private var isCancelConfirmationShown = false

    private var runningOverrideID: String? {
        state.overrides.first { $0.cancelsOnTap(at: state.timerDate) }?.id
    }

    var body: some View {
        List {
            ForEach(OverridePresets_.runningFirst(state.overrides, now: state.timerDate)) { override in
                Button {
                    if override.cancelsOnTap(at: state.timerDate) {
                        isCancelConfirmationShown = true
                    } else {
                        WKInterfaceDevice.current().play(.click)
                        state.enactOverride(id: override.id)
                    }
                } label: {
                    VStack(alignment: .leading) {
                        HStack {
                            Text(override.title)
                            if let until = override.until, until > Date.now {
                                Spacer()
                                if until > Date.now.addingTimeInterval(WatchActiveAdjustment.longRemaining) {
                                    Text("> 48h").foregroundStyle(.purple)
                                } else {
                                    Text(until, style: .timer).foregroundStyle(.purple)
                                }
                            }
                        }
                        if let detail = override.detail {
                            Text(detail).font(.caption2).foregroundColor(.secondary)
                        }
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
                state.enactOverride(id: "cancel")
            } label: {
                Text("Cancel Override")
            }
        }
        .navigationTitle("Overrides")
        .navigationDestination(isPresented: $isCustomShown) {
            CustomOverrideView()
        }
        .confirmationDialog("Cancel override?", isPresented: $isCancelConfirmationShown, titleVisibility: .visible) {
            Button("Cancel Override", role: .destructive) {
                WKInterfaceDevice.current().play(.click)
                state.enactOverride(id: "cancel")
            }
            Button("Keep", role: .cancel) {}
        }
        // the question is about that override: one started on the phone meanwhile must not be cancelled by it
        .onChange(of: runningOverrideID) {
            isCancelConfirmationShown = false
        }
    }
}

/// Percentage and duration on the crown, as in the custom temp target's screen, and whether SMBs are off. The duration
/// below its first step is no end. Set asks to confirm.
private struct CustomOverrideView: View {
    @EnvironmentObject var state: WatchStateModel

    private enum Field {
        case percentage
        case duration
    }

    @State private var field = Field.percentage
    @State private var percentage = WatchCustomOverride.defaultPercentage
    @State private var minutes = WatchCustomTempTarget.defaultDuration
    @State private var smbIsOff = false
    @State private var isConfirming = false

    private var entry: WatchCustomOverride {
        WatchCustomOverride(percentage: percentage, crownMinutes: minutes, smbIsOff: smbIsOff)
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            content(showsQuickDurations: true)
            content(showsQuickDurations: false)
            ScrollView {
                content(showsQuickDurations: false)
            }
        }
        .scenePadding(.horizontal)
        .navigationTitle("Custom")
        .confirmationDialog(entry.summary, isPresented: $isConfirming, titleVisibility: .visible) {
            Button("Set Override") {
                WKInterfaceDevice.current().play(.click)
                state.enactCustomOverride(entry)
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func content(showsQuickDurations: Bool) -> some View {
        VStack(spacing: 4) {
            WatchCrownRow(
                text: entry.percentageText,
                value: $percentage,
                range: WatchCustomOverride.percentageRange(extended: state.extendedOverrides),
                step: WatchCustomOverride.percentageStep,
                buttonStep: 5,
                isSelected: field == .percentage
            ) { field = .percentage }
            WatchCrownRow(
                text: entry.durationText,
                value: $minutes,
                range: WatchCustomOverride.durationRange(),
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
            Toggle("Disable SMB", isOn: $smbIsOff)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Button {
                isConfirming = true
            } label: {
                Text("Set").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.blue)
            .disabled(!entry.isValid(extended: state.extendedOverrides))
        }
    }
}

struct OverridesView_Previews: PreviewProvider {
    static var previews: some View {
        let model = WatchStateModel()
        model.overrides = [
            OverridePresets_(
                name: "custom",
                id: UUID().uuidString,
                until: Date().addingTimeInterval(60 * 60),
                description: "110%",
                unnamedPercentage: 110,
                isCustom: true
            ),
            OverridePresets_(name: "Override 1", id: UUID().uuidString, until: nil, description: "120 %"),
            OverridePresets_(name: "Override 2", id: UUID().uuidString, until: nil, description: "6,5 mmol/l, 90 %")
        ]
        return OverridesView().environmentObject(model)
    }
}
