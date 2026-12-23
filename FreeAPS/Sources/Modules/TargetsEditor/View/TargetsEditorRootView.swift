import SwiftUI
import Swinject

extension TargetsEditor {
    struct RootView: BaseView {
        let resolver: Resolver
        @StateObject var state: StateModel
        @State private var editMode = EditMode.inactive

        init(resolver: Resolver) {
            self.resolver = resolver
            _state = StateObject(wrappedValue: StateModel(resolver: resolver))
        }

        private var dateFormatter: DateFormatter {
            let formatter = DateFormatter()
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.timeStyle = .short
            return formatter
        }

        private var rateFormatter: NumberFormatter {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            return formatter
        }

        var body: some View {
            Form {
                Section(header: Text("Schedule")) {
                    list
                    addButton
                }
                Section {
                    Button {
                        let impactHeavy = UIImpactFeedbackGenerator(style: .heavy)
                        impactHeavy.impactOccurred()
                        state.save()
                    }
                    label: {
                        Text("Save")
                    }
                    .disabled(state.items.isEmpty)
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .navigationTitle("Target Glucose")
            .navigationBarTitleDisplayMode(.automatic)
            .navigationBarItems(
                trailing: EditButton()
            )
            .environment(\.editMode, $editMode)
        }

        /// Bound to the entry itself, not to its place in the list, which changes when the list is put in order
        private func binding(_ item: Item, _ index: ReferenceWritableKeyPath<Item, Int>) -> Binding<Int> {
            Binding(
                get: { item[keyPath: index] },
                set: {
                    state.objectWillChange.send()
                    item[keyPath: index] = $0
                }
            )
        }

        private func pickers(for item: Item) -> some View {
            GeometryReader { geometry in
                VStack {
                    HStack {
                        Text("Target").frame(width: geometry.size.width / 3)
                        Text("Time").frame(width: geometry.size.width / 3)
                    }
                    HStack(spacing: 0) {
                        Picker(selection: binding(item, \.lowIndex), label: EmptyView()) {
                            ForEach(Array(state.rateValues.enumerated()), id: \.offset) { i, rate in
                                Text(
                                    self.rateFormatter.string(from: rate as NSNumber) ?? ""
                                ).tag(i)
                            }
                        }
                        .frame(maxWidth: geometry.size.width / 3)
                        .clipped()
                        Picker(selection: binding(item, \.timeIndex), label: EmptyView()) {
                            ForEach(Array(state.timeValues.enumerated()), id: \.offset) { i, time in
                                Text(
                                    self.dateFormatter
                                        .string(from: Date(timeIntervalSince1970: time))
                                ).tag(i)
                            }
                        }
                        .frame(maxWidth: geometry.size.width / 3)
                        .clipped()
                    }
                }
            }
            .onDisappear { state.validate() }
        }

        private var list: some View {
            List {
                ForEach(state.items) { item in
                    NavigationLink(destination: pickers(for: item)) {
                        HStack {
                            Text(
                                "\(rateFormatter.string(from: state.rateValues[item.lowIndex] as NSNumber) ?? "0")"
                            )
                            Text("\(state.units.rawValue)").foregroundColor(.secondary)
                            Spacer()
                            Text("starts at").foregroundColor(.secondary)
                            Text(
                                "\(dateFormatter.string(from: Date(timeIntervalSince1970: state.timeValues[item.timeIndex])))"
                            )
                        }
                    }
                    .moveDisabled(true)
                }
                .onDelete(perform: onDelete)
            }
        }

        private var addButton: some View {
            guard state.canAdd else {
                return AnyView(EmptyView())
            }

            switch editMode {
            case .inactive:
                return AnyView(Button(action: state.add) { Text("Add") })
            default:
                return AnyView(EmptyView())
            }
        }

        private func onDelete(offsets: IndexSet) {
            state.items.remove(atOffsets: offsets)
            state.validate()
        }
    }
}
