import SwiftUI
import Swinject

extension WatchConfig {
    struct RootView: BaseView {
        let resolver: Resolver
        @StateObject var state: StateModel

        init(resolver: Resolver) {
            self.resolver = resolver
            _state = StateObject(wrappedValue: StateModel(resolver: resolver))
        }

        var body: some View {
            Form {
                Section(header: Text("Apple Watch")) {
                    Picker("Layout", selection: $state.showChartOnWatch) {
                        Text("Classic").tag(false)
                        Text("Chart").tag(true)
                    }
                    Toggle("Show delta", isOn: $state.showDeltaOnWatch)
                    if state.showChartOnWatch {
                        Toggle("Show eventual glucose", isOn: $state.showEventualOnWatch)
                    }
                    Picker(
                        selection: $state.selectedAwConfig,
                        label: Text("Display on Watch")
                    ) {
                        ForEach(AwConfig.allCases) { v in
                            Text(v.displayName).tag(v)
                        }
                    }
                    if state.showChartOnWatch {
                        Picker(selection: $state.secondDisplayOnWatch, label: Text("Second item under the chart")) {
                            ForEach(WatchDisplayItem.allCases) { item in
                                Text(item.displayName).tag(item)
                            }
                        }
                    }
                }

                // the classic layout has all the action buttons on its main page
                if state.showChartOnWatch {
                    Section {
                        Picker("Quick action", selection: $state.quickActionOnWatch) {
                            ForEach(WatchQuickAction.allCases) { action in
                                Text(action.displayName).tag(action)
                            }
                        }
                        if state.quickActionOnWatch != .empty {
                            Picker("Quick action responds to", selection: $state.quickActionTriggerOnWatch) {
                                ForEach(WatchQuickActionTrigger.allCases) { trigger in
                                    Text(trigger.displayName).tag(trigger)
                                }
                            }
                        }
                    } footer: {
                        Text(
                            "A button in the corner of the watch app's main page. Temp target and Override show only when chosen as the adjustment button."
                        )
                    }
                }

                Section {
                    Toggle("Save workouts to Health", isOn: $state.saveWorkoutsToHealth)
                } footer: {
                    Text("Workouts started in the watch app are saved to Health when they end. When off, no workout is saved.")
                }

                Toggle("Display Protein & Fat", isOn: $state.displayFatAndProteinOnWatch)

                Toggle("Confirm Bolus Faster", isOn: $state.confirmBolusFaster)

                Picker("Adjustment button", selection: $state.profilesOrTempTargets) {
                    Text("Overrides").tag(false)
                    Text("Temp Targets").tag(true)
                }

                Section {
                    Toggle("Background updates", isOn: $state.complicationPushesEnabled)
                } header: {
                    Text("Complication")
                } footer: {
                    Text(
                        "When off, the complication is updated only while the watch app is open. When on, an update is sent when the watch has gone 10 minutes without one, at most every 29 minutes, so the day's 50 last around the clock."
                    )
                }

                Section(header: Text("Garmin Watch")) {
                    List {
                        ForEach(state.devices, id: \.id) { device in
                            Text(device.friendlyName)
                        }
                        .onDelete(perform: onDelete)
                    }
                    Button("Add devices") {
                        state.selectGarminDevices()
                    }
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .navigationTitle("Watch Configuration")
            .navigationBarTitleDisplayMode(.automatic)
        }

        private func onDelete(offsets: IndexSet) {
            state.devices.remove(atOffsets: offsets)
            state.deleteGarminDevice()
        }
    }
}
