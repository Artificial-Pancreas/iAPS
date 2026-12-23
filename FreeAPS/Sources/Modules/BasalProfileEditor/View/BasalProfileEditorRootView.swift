import CoreData
import OrefCore
import SwiftUI
import Swinject

extension BasalProfileEditor {
    struct RootView: BaseView {
        let resolver: Resolver
        @StateObject var state: StateModel
        @State private var editMode = EditMode.inactive
        @Environment(\.dismiss) var dismiss

        @FetchRequest(
            entity: InsulinConcentration.entity(), sortDescriptors: [NSSortDescriptor(key: "date", ascending: true)]
        ) var concentration: FetchedResults<InsulinConcentration>

        let saveNewConcentration: Bool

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

        @State var set: Decimal = 1
        @State var saving = false
        @State var showAlert = false
        @State var clean = false

        init(
            resolver: Resolver,
            saveNewConcentration: Bool
        ) {
            self.resolver = resolver
            self.saveNewConcentration = saveNewConcentration
            _state = StateObject(wrappedValue: StateModel(resolver: resolver))
        }

        var body: some View {
            Form {
                if !saveNewConcentration {
                    basalProfileView
                } else {
                    concentrationView
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .onAppear {
                set = Decimal(concentration.last?.concentration ?? 1)
            }
            .navigationTitle(saveNewConcentration ? "Insulin Concentration" : "Basal Profile")
            .navigationBarTitleDisplayMode(.automatic)
            .navigationBarItems(
                trailing: !saveNewConcentration ? EditButton() : nil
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
                        Text("Rate").frame(width: geometry.size.width / 2)
                        Text("Time").frame(width: geometry.size.width / 2)
                    }
                    HStack(spacing: 0) {
                        Picker(selection: binding(item, \.rateIndex), label: EmptyView()) {
                            ForEach(0 ..< state.rateValues.count, id: \.self) { i in
                                Text(
                                    (
                                        self.rateFormatter
                                            .string(from: state.rateValues[i] as NSNumber) ?? ""
                                    ) + " U/hr"
                                ).tag(i)
                            }
                        }
                        .onChange(of: item.rateIndex) { state.calcTotal() }
                        .frame(maxWidth: geometry.size.width / 2)
                        .clipped()

                        Picker(selection: binding(item, \.timeIndex), label: EmptyView()) {
                            ForEach(0 ..< state.timeValues.count, id: \.self) { i in
                                Text(
                                    self.dateFormatter
                                        .string(from: Date(
                                            timeIntervalSince1970: state
                                                .timeValues[i]
                                        ))
                                ).tag(i)
                            }
                        }
                        .onChange(of: item.timeIndex) { state.calcTotal() }
                        .frame(maxWidth: geometry.size.width / 2)
                        .clipped()
                    }
                }
            }
            .onDisappear { state.orderAfterEdit() }
        }

        private var list: some View {
            List {
                ForEach(state.items) { item in
                    NavigationLink(destination: pickers(for: item)) {
                        HStack {
                            Text("Rate").foregroundColor(.secondary)
                            Text(
                                "\(rateFormatter.string(from: state.rateValues[item.rateIndex] as NSNumber) ?? "0") U/hr"
                            )
                            .foregroundStyle(item.rateReplaced ? Color.orange : Color.primary)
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
                return AnyView(Button(action: onAdd) { Text("Add") })
            default:
                return AnyView(EmptyView())
            }
        }

        /// Shown until the schedule is saved without the rate it may not have.
        @ViewBuilder private var replacedRateNotice: some View {
            if state.storedRateReplaced {
                Section {
                    Text(
                        String(
                            format: NSLocalizedString(
                                "The saved basal profile has a rate below %@ U/h, which is not supported. It is shown here at the lowest available rate. Check the rates and save.",
                                comment: "Basal profile editor. %@: the minimum basal rate in U/h"
                            ),
                            rateFormatter.string(from: ProfileLookup.minimumBasalRate as NSNumber) ?? ""
                        )
                    )
                    .foregroundStyle(.orange)
                }
            }
        }

        private var basalProfileView: some View {
            Group {
                replacedRateNotice
                Section {
                    list
                    addButton
                } header: {
                    HStack {
                        Text("Schedule")
                        Text("(standard units / hour)")
                    }
                }

                Section {
                    HStack {
                        Text("Total")
                            .bold()
                            .foregroundColor(.primary)
                        Spacer()
                        Text((rateFormatter.string(from: state.total as NSNumber) ?? "0") + " ")
                            .foregroundColor(.primary) +
                            Text("U/day")
                            .foregroundColor(.secondary)
                    }
                }
                Section {
                    HStack {
                        if state.syncInProgress {
                            ProgressView().padding(.trailing, 10)
                        }
                        Button { state.save() }
                        label: {
                            Text(state.syncInProgress ? "Saving..." : "Save on Pump")
                        }
                        .disabled(state.syncInProgress || state.items.isEmpty)
                    }
                } footer: {
                    if state.syncInProgress {
                        EmptyView()
                    } else if let saveError = state.saveError {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(state.saveErrorTitle).bold()
                            Text(saveError)
                            Text("This schedule is not active. iAPS keeps using the last saved one.")
                        }
                        .textCase(nil)
                        .foregroundStyle(.red)
                    } else if state.saved {
                        Text("Saved").textCase(nil)
                    } else if state.ratesAdjusted {
                        Text("Some saved rates can't be used as they are. The nearest rates are shown: check them and save.")
                            .textCase(nil)
                            .foregroundStyle(.orange)
                    }
                }
            }
        }

        private var concentrationView: some View {
            Group {
                replacedRateNotice
                Section {
                    Text("U " + (rateFormatter.string(from: set * 100 as NSNumber) ?? ""))
                } header: { Text("Insulin Concentration") }

                Section {
                    Picker("Insulin", selection: $set) {
                        Text("U100").tag(Decimal(1))
                        Text("U200").tag(Decimal(2))
                        if state.allowDilution {
                            Text("U50").tag(Decimal(0.5))
                            Text("U10").tag(Decimal(0.1))
                        }
                    }._onBindingChange($set) { _ in
                        clean = true
                    }
                } header: { Text("Change Insulin") }

                footer: {
                    let diluted = NSLocalizedString("Insulin diluted to", comment: "") + " \(set) * " +
                        NSLocalizedString("standard concentration:", comment: "") + " \(set * 100) " +
                        NSLocalizedString("units per ml", comment: "")
                    let standard = NSLocalizedString("Standard concentration (U 100)", comment: "")
                    let concentrated = NSLocalizedString("Insulin concentration increased to", comment: "") + " \(set) * " +
                        NSLocalizedString("standard concentration:", comment: "") + " \(set * 100) " +
                        NSLocalizedString("units per ml", comment: "")
                    Text(set < 1 ? diluted : set == 1 ? standard : concentrated)
                }

                Section {
                    HStack {
                        if state.syncInProgress {
                            ProgressView().padding(.trailing, 10)
                        }
                        Button {
                            showAlert.toggle()
                        }
                        label: {
                            Text(state.syncInProgress ? "Saving..." : "Save on Pump")
                                .frame(maxWidth: .infinity, alignment: .center)
                        }
                        .disabled(
                            state.syncInProgress || state.items
                                .isEmpty || set <= 0
                        )
                    }
                } footer: {
                    if state.syncInProgress {
                        EmptyView()
                    } else if let saveError = state.saveError {
                        VStack(spacing: 4) {
                            Text(state.saveErrorTitle).bold()
                            Text(saveError)
                        }
                        .textCase(nil)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .foregroundStyle(.red)
                    } else if saving, state.saved, !clean {
                        VStack(spacing: 4) {
                            Text("Saved")
                            if state.ratesMoved {
                                Text(
                                    "Some basal rates were moved to the nearest ones the pump can deliver with this concentration. Check your basal profile."
                                )
                                .foregroundStyle(.orange)
                            }
                        }
                        .textCase(nil)
                        .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
            }
            .alert(
                Text("Are you sure?"),
                isPresented: $showAlert
            ) {
                Button("No", role: .cancel) {}
                Button("Yes", role: .destructive) {
                    clean = false
                    saving = true
                    state.saveConcentration(Double(set))
                }
            } message: {
                Text("\n" + NSLocalizedString(
                    "Please verify that you have selected the correct insulin concentration before saving your settings.\n\nThe insulin vial or pen should indicate the concentration in units per milliliter (e.g., U100 indicates 100 units per milliliter, which is the standard concentration).\n\nAccurate selection is critical for proper dosing.",
                    comment: "Insulin alert message"
                ))
            }
        }

        func onAdd() {
            state.add()
        }

        private func onDelete(offsets: IndexSet) {
            state.items.remove(atOffsets: offsets)
            state.validate()
            state.calcTotal()
        }
    }
}
