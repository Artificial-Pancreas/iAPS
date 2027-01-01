import SwiftUI
import Swinject

extension AppleHealthKit {
    struct RootView: BaseView {
        let resolver: Resolver
        @StateObject var state: StateModel

        init(resolver: Resolver) {
            self.resolver = resolver
            _state = StateObject(wrappedValue: StateModel(resolver: resolver))
        }

        var body: some View {
            Form {
                Section {
                    Toggle("Connect to Apple Health", isOn: $state.useAppleHealth)
                    HStack {
                        Image(systemName: "pencil.circle.fill")
                        Text(
                            "This allows iAPS to read from and write to Apple Heath. You must also give permissions in Settings > Health > Data Access."
                        )
                        .font(.caption)
                    }
                    .foregroundColor(Color.secondary)
                    if state.needShowInformationTextForSetPermissions {
                        HStack {
                            Image(systemName: "exclamationmark.circle.fill")
                            Text(
                                "To allow iAPS to write data to Apple Health, you must grant permission in Settings > Health > Data Access."
                            )
                            .font(.caption)
                        }
                        .foregroundColor(Color.secondary)
                    }
                }

                Section {
                    Toggle("Log sleep and workouts from Apple Health", isOn: $state.logHealthSleepWorkouts)
                } footer: {
                    Text(
                        "Read only. Sleep periods and workouts are written to the app log so that log analysis can tell them apart from settings problems. Read when the app is opened, because Health data is locked while the phone is locked."
                    )
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .navigationTitle("Apple Health")
            .navigationBarTitleDisplayMode(.automatic)
        }
    }
}
