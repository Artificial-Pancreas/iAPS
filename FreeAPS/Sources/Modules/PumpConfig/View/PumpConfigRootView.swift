import SwiftUI
import Swinject

extension PumpConfig {
    struct RootView: BaseView {
        let resolver: Resolver
        @StateObject var state: StateModel

        @Environment(AppUIState.self) private var appUIState

        init(resolver: Resolver) {
            self.resolver = resolver
            _state = StateObject(wrappedValue: StateModel(resolver: resolver))
        }

        var body: some View {
            NavigationView {
                Form {
                    if let pumpInfo = appUIState.pumpInfo {
                        if pumpInfo.isOnboarded {
                            Section(header: Text("Model")) {
                                Button {
                                    state.showCurrentPumpSettings()
                                } label: {
                                    HStack {
                                        Image(uiImage: pumpInfo.image ?? UIImage())
                                            .resizable()
                                            .scaledToFit()
                                            .padding()
                                            .frame(maxWidth: 100)
                                        Text(pumpInfo.name)
                                    }
                                }
                            }
                            if state.profileNeedsSaving {
                                Section {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text("Basal profile needs saving")
                                            .font(.headline)
                                            .foregroundColor(.orange)
                                        Text(
                                            "Some saved basal rates can't be used with this pump as they are. Open the basal profile, check the rates and save it on the pump."
                                        )
                                        .font(.footnote)
                                        .foregroundColor(.secondary)
                                    }
                                    Text("Basal Profile")
                                        .navigationLink(to: .basalProfileEditor(saveNewConcentration: false), from: self)
                                }
                            }
                            Section {
                                if let status = appUIState.pumpStatus?.statusHighlight {
                                    HStack {
                                        Text(status.replacingOccurrences(of: "\n", with: " "))
                                    }
                                }
                                if appUIState.pumpStatus?.deliveryIsUncertain ?? false {
                                    HStack {
                                        Text("Pump delivery uncertain").foregroundColor(.red)
                                    }
                                }
                                if appUIState.alertNotAck {
                                    Spacer()
                                    Button("Acknowledge all alerts") { state.ack() }
                                }
                            }
                        } else {
                            // This corresponds to the "Re-connect pump!" message on the home screen.
                            // Before version 8, iAPS had a bug preventing the Medtronic pump manager from completing the onboarding.
                            // So the pump ended up in a state with `onboarded=false` forever.
                            // The pump kept working correctly, but the state was inconsistent.
                            // In version 8, we introduced a check for this situation instructing the user to re-connect the pump.
                            // But since the pump manager is already initialized (restored from state at app start), and already remembers/holds the RileyLink connection,
                            // that RileyLink device would never show up in the list.
                            // The fix for this is to remove the pump manager completely and restart iAPS to clear the pump manager in-memory state.
                            Section {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("Incomplete pump setup")
                                        .font(.headline)
                                        .foregroundColor(.orange)
                                    Text(
                                        "The previous setup for \(pumpInfo.name) did not finish fully/correctly. Remove it and restart iAPS before adding your pump again (otherwise your RileyLink device may not show up in the device list)."
                                    )
                                    .font(.footnote)
                                    .foregroundColor(.secondary)
                                }
                                Button(role: .destructive) {
                                    state.removePump()
                                } label: {
                                    Text("Remove pump")
                                }
                            }
                        }
                    } else {
                        if let setupError = state.setupError {
                            Section {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("This pump can't be set up with your basal profile")
                                        .font(.headline)
                                        .foregroundColor(.orange)
                                    Text(setupError)
                                        .font(.footnote)
                                        .foregroundColor(.secondary)
                                }
                                Text("Basal Profile")
                                    .navigationLink(to: .basalProfileEditor(saveNewConcentration: false), from: self)
                            }
                        } else if state.loaded, state.initialSettings == nil {
                            Section {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("No valid saved basal profile")
                                        .font(.headline)
                                        .foregroundColor(.orange)
                                    Text(
                                        "A pump is set up with your basal profile. Save a valid basal profile first (no 0 U/hr rates), then add the pump."
                                    )
                                    .font(.footnote)
                                    .foregroundColor(.secondary)
                                }
                                Text("Basal Profile")
                                    .navigationLink(to: .basalProfileEditor(saveNewConcentration: false), from: self)
                            }
                        }
                        Section {
                            ForEach(state.deviceManager.availablePumpManagers, id: \.identifier) { pump in
                                VStack(alignment: .leading) {
                                    Button("Add " + pump.localizedTitle) {
                                        state.setupNewPump(pump.identifier)
                                    }
                                }
                            }
                        }
                        .disabled(state.initialSettings == nil)
                    }
                }
                .onAppear { Task { await state.refresh() } }
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .navigationTitle("Pump config")
                .navigationBarTitleDisplayMode(.inline)
                .sheet(isPresented: $state.pumpSetupPresented) {
                    if let pumpIdentifier = state.pumpIdentifierToSetUp, let initialSettings = state.initialSettings {
                        PumpSetupView(
                            pumpIdentifier: pumpIdentifier,
                            pumpInitialSettings: initialSettings,
                            deviceManager: state.deviceManager,
                            completionDelegate: state
                        )
                    }
                }
                .sheet(isPresented: $state.pumpSettingsPresented) {
                    PumpSettingsView(
                        deviceManager: state.deviceManager,
                        completionDelegate: state
                    )
                }
            }
        }
    }
}
