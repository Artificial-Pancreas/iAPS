import CoreData
import SwiftUI
import Swinject

extension DataTable {
    struct RootView: BaseView {
        let resolver: Resolver
        @StateObject var state: StateModel
        @Environment(\.colorScheme) var colorScheme

        @State private var isRemoveHistoryItemAlertPresented: Bool = false
        @State private var alertTitle: String = ""
        @State private var alertMessage: String = ""

        @State private var alertTreatmentToDelete: Treatment?
        @State private var alertGlucoseToDelete: Glucose?

        @State private var showExternalInsulin: Bool = false
        @State private var showFutureEntries: Bool = false // default to hide equivalents
        @State private var showManualGlucose: Bool = false
        @State private var editIsPresented: Bool = false
        @State private var isAmountUnconfirmed: Bool = true
        @State private var displayMicronutrients: Bool = false
        /// the loop event whose full message is shown in a sheet
        @State private var loopEventDetail: LoopEvent?

        @FetchRequest(
            entity: Meals.entity(),
            sortDescriptors: [NSSortDescriptor(key: "actualDate", ascending: false)],
            predicate: NSCompoundPredicate(
                andPredicateWithSubpredicates: [
                    NSPredicate(format: "actualDate > %@", DateFilter.day.startDate),
                    NSPredicate(format: "actualDate < %@", Date.now as NSDate)
                ]
            )
        ) private var meals: FetchedResults<Meals>

        private var insulinFormatter: NumberFormatter {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.maximumFractionDigits = 2
            return formatter
        }

        private var glucoseFormatter: NumberFormatter {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal

            if state.units == .mmolL {
                formatter.maximumFractionDigits = 1
                formatter.roundingMode = .halfUp
            } else {
                formatter.maximumFractionDigits = 0
            }
            return formatter
        }

        private var manualGlucoseFormatter: NumberFormatter {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            if state.units == .mmolL {
                formatter.maximumFractionDigits = 1
                formatter.roundingMode = .ceiling
            } else {
                formatter.maximumFractionDigits = 0
            }
            return formatter
        }

        private var dateFormatter: DateFormatter {
            let formatter = DateFormatter()
            formatter.timeStyle = .short
            return formatter
        }

        private var hourFormatter: NumberFormatter {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.maximumFractionDigits = 1
            return formatter
        }

        init(resolver: Resolver) {
            self.resolver = resolver
            _state = StateObject(wrappedValue: StateModel(resolver: resolver))
        }

        var body: some View {
            VStack {
                Picker("Mode", selection: $state.mode) {
                    ForEach(Mode.allCases) { item in
                        Text(item.name).tag(item)
                    }
                }
                .pickerStyle(SegmentedPickerStyle())
                .padding(.horizontal)

                Form {
                    switch state.mode {
                    case .treatments:
                        treatmentsList
                    case .glucose: glucoseList
                    case .events: eventsList
                    }
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.large)
            .navigationTitle("History")
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarItems(trailing: Button("Close", action: state.hideModal))
            .sheet(isPresented: $showManualGlucose) {
                addGlucoseView
            }
            .sheet(isPresented: $showExternalInsulin, onDismiss: { if isAmountUnconfirmed { state.externalInsulinAmount = 0
                state.externalInsulinDate = Date() } }) {
                addExternalInsulinView
            }
            .sheet(isPresented: $editIsPresented) { edit }
            .sheet(item: $loopEventDetail) { item in
                loopEventDetailView(item)
            }
        }

        private var treatmentsList: some View {
            List {
                HStack {
                    Button(action: { showExternalInsulin = true
                        state.externalInsulinDate = Date() }, label: {
                        HStack {
                            Image(systemName: "syringe")
                            Text("Add Insulin")
                                .foregroundColor(Color.secondary)
                                .font(.caption)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }).buttonStyle(.borderless)
                    Spacer()
                }

                HStack {
                    HStack {
                        Text("Total")
                        Text(insulinFormatter.string(from: (state.tdd.0 + state.tdd.1) as NSNumber) ?? "")
                        Text("U")
                    }
                    Spacer()
                    HStack {
                        Text(hourFormatter.string(from: state.tdd.2 as NSNumber) ?? "")
                        Text("h")
                    }
                }.foregroundStyle(.gray)

                HStack {
                    HStack {
                        Text("Today")
                        Text(insulinFormatter.string(from: (state.insulinToday.0 + state.insulinToday.1) as NSNumber) ?? "")
                        Text("U")
                    }
                    Spacer()
                    HStack {
                        Text(hourFormatter.string(from: state.insulinToday.2 as NSNumber) ?? "")
                        Text("h")
                    }
                }.foregroundStyle(.gray)

                if state.overrideHistoryUnavailable {
                    Text("Override history unavailable. Reopen History to retry.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                if !state.treatmentRows.isEmpty {
                    ForEach(state.treatmentRows) { row in
                        historyRow(row)
                    }
                } else {
                    HStack {
                        Text("No data.")
                    }
                }
            }
        }

        private var glucoseList: some View {
            List {
                HStack {
                    Button(
                        action: { showManualGlucose = true
                            state.manualGlucose = 0 },
                        label: { Image(systemName: "plus.circle.fill").foregroundStyle(.secondary)
                        }
                    ).buttonStyle(.borderless)
                    Text(state.units.rawValue).foregroundStyle(.secondary)
                    Spacer()
                    Text("Time").foregroundStyle(.secondary)
                }
                if !state.glucoseRows.isEmpty {
                    ForEach(state.glucoseRows) { row in
                        switch row {
                        case let .reading(item):
                            glucoseView(item, isManual: item.glucose)
                        case let .gap(gap):
                            glucoseGapView(gap)
                        }
                    }
                } else {
                    HStack {
                        Text("No data.")
                    }
                }
            }
        }

        /// a period without readings
        @ViewBuilder private func glucoseGapView(_ gap: GlucoseGap) -> some View {
            HStack {
                Image(systemName: LoopEventType.glucoseData.symbol)
                    .foregroundStyle(LoopEventType.glucoseData.color)
                Text(gap.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(dateFormatter.string(from: gap.end))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }

        private var eventsList: some View {
            List {
                HStack {
                    Text("Last 24 hours").foregroundStyle(.secondary)
                    Spacer()
                    Text("Time").foregroundStyle(.secondary)
                }
                if !state.loopEvents.isEmpty {
                    ForEach(state.loopEvents) { item in
                        loopEventView(item)
                    }
                } else {
                    HStack {
                        Text("No failed loops or device errors.")
                    }
                }
            }
        }

        /// A crash report's text is unbounded, and some error descriptions run long too:
        /// those rows show the first lines and open the whole message in a sheet.
        private func loopEventHasDetail(_ item: LoopEvent) -> Bool {
            guard let message = item.message, message != item.type.title else { return false }
            return item.type == .appCrashed || message.count > 120 || message.contains("\n")
        }

        @ViewBuilder private func loopEventView(_ item: LoopEvent) -> some View {
            let hasDetail = loopEventHasDetail(item)
            HStack(alignment: .top) {
                Image(systemName: item.type.symbol)
                    .foregroundStyle(item.type.color)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.type.title)
                    if let message = item.message, message != item.type.title {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(hasDetail ? (item.type == .appCrashed ? 2 : 3) : nil)
                    }
                }

                Spacer()

                Text(dateFormatter.string(from: item.timestamp))
                    .foregroundStyle(.secondary)

                if hasDetail {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 3)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if hasDetail {
                    loopEventDetail = item
                }
            }
            .swipeActions {
                if item.type.canBeDismissed {
                    Button(
                        "Delete",
                        systemImage: "trash.fill",
                        role: .destructive,
                        action: { state.deleteLoopEvent(item) }
                    ).tint(.red)
                }
            }
        }

        private func loopEventDetailView(_ item: LoopEvent) -> some View {
            let date = item.timestamp.formatted(date: .abbreviated, time: .standard)
            let message = item.message ?? ""
            let report = [item.type.title, date, message].joined(separator: "\n")
            return NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(date)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Text(message)
                            .font(.footnote.monospaced())
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                }
                .navigationTitle(item.type.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { loopEventDetail = nil }
                    }
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button {
                            UIPasteboard.general.string = report
                        } label: {
                            Label("Copy", systemImage: "doc.on.doc")
                        }
                        ShareLink(item: report)
                    }
                }
            }
        }

        var addGlucoseView: some View {
            NavigationView {
                VStack {
                    Form {
                        Section {
                            HStack {
                                Text("New Glucose")
                                DecimalTextField(
                                    " ... ",
                                    value: $state.manualGlucose,
                                    formatter: manualGlucoseFormatter,
                                    autofocus: true,
                                    liveEditing: true
                                )
                                Text(state.units.rawValue).foregroundStyle(.secondary)
                            }
                        }

                        Section {
                            HStack {
                                let limitLow: Decimal = state.units == .mmolL ? 0.8 : 14
                                let limitHigh: Decimal = state.units == .mmolL ? 40 : 720
                                Button {
                                    state.addManualGlucose()
                                    isAmountUnconfirmed = false
                                    showManualGlucose = false
                                }
                                label: { Text("Save") }
                                    .frame(maxWidth: .infinity, alignment: .center)
                                    .disabled(state.manualGlucose < limitLow || state.manualGlucose > limitHigh)
                            }
                        }
                    }
                }
                .navigationTitle("Add Glucose")
                .navigationBarTitleDisplayMode(.inline)
                .navigationBarItems(trailing: Button("Close", action: { showManualGlucose = false }))
            }
        }

        private func historySymbol(_ item: Treatment) -> some View {
            Image(systemName: item.type.symbolName)
                .symbolRenderingMode(.hierarchical)
                .fontWeight(.medium)
                .foregroundStyle(item.color)
                .frame(width: HistoryLayout.iconWidth)
                .accessibilityHidden(true)
        }

        private enum HistoryLayout {
            static let iconWidth: CGFloat = 18
            static let spacing: CGFloat = 8
            static let rowInsets = EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16)
            static let detailPadding: CGFloat = 2
        }

        private func historyTime(_ row: TreatmentRow) -> String {
            let item = row.item
            let clock = dateFormatter
            let calendar = Calendar.current
            if item.type.isOverride, !calendar.isDateInToday(item.date) {
                clock.dateStyle = .short
            }
            if row.active {
                return String(format: NSLocalizedString("Since %@", comment: "Override start time"), clock.string(from: item.date))
            }
            guard item.type == .overrideEnded, item.creationDate < item.date else {
                return clock.string(from: item.date)
            }
            let formatter = DateIntervalFormatter()
            formatter.locale = clock.locale
            formatter.timeZone = clock.timeZone
            formatter.dateStyle = calendar.isDateInToday(item.creationDate) && calendar.isDateInToday(item.date) ? .none : .short
            formatter.timeStyle = .short
            return formatter.string(from: item.creationDate, to: item.date)
        }

        private func historyRow(_ row: TreatmentRow) -> some View {
            let item = row.item
            return Group {
                if item.type.isOverride || item.type == .tempTarget {
                    readOnlyTreatmentView(row)
                } else {
                    treatmentView(item)
                }
            }
            .padding(.leading, row.isChild ? HistoryLayout.iconWidth + HistoryLayout.spacing : 0)
            .accessibilityHint(overrideHint(row.guide))
            .listRowInsets(row.guide == .none ? nil : HistoryLayout.rowInsets)
            .listRowBackground(row.guide == .none ? nil : overrideGuide(row))
        }

        private func overrideHint(_ guide: TreatmentRow.Guide) -> Text {
            guard case let .child(name, _) = guide else { return Text("") }
            guard let name else { return Text("During Override") }
            return Text(String(format: NSLocalizedString("During Override: %@", comment: "History row context"), name))
        }

        // Match the actual icon's width and height. The full row background
        // spans list insets, so the guide stays continuous across variable-height rows.
        private func overrideGuide(_ row: TreatmentRow) -> some View {
            let insets = HistoryLayout.rowInsets
            let last: Bool
            if case .child(_, true) = row.guide { last = true } else { last = false }
            return Color(uiColor: .secondarySystemGroupedBackground)
                .overlay(alignment: .leading) {
                    VStack(spacing: 4) {
                        if row.guide == .heading {
                            historySymbol(row.item)
                                .hidden()
                                .padding(.top, insets.top + HistoryLayout.detailPadding)
                        }
                        Rectangle()
                            .fill(Color(uiColor: .separator))
                            .frame(width: 1)
                    }
                    .frame(width: HistoryLayout.iconWidth)
                    .padding(.leading, insets.leading)
                    .padding(.bottom, last ? insets.bottom : 0)
                }
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        }

        private func readOnlyTreatmentView(_ row: TreatmentRow) -> some View {
            let item = row.item
            let details = [item.amountText, item.durationText ?? ""]
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
            let time = historyTime(row)
            return HStack(alignment: .top, spacing: HistoryLayout.spacing) {
                historySymbol(item)
                VStack(alignment: .leading, spacing: 2) {
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            Text(row.title).fixedSize()
                            Spacer(minLength: 6)
                            Text(time).fixedSize()
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.title)
                            Text(time).font(.subheadline)
                        }
                    }
                    if !details.isEmpty {
                        Text(details)
                            .foregroundStyle(.secondary)
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let recorded = row.recordedEnd, recorded > item.date,
                       !Calendar.current.isDate(recorded, equalTo: item.date, toGranularity: .minute)
                    {
                        let clock = dateFormatter
                        Text(String(
                            format: NSLocalizedString("Stop recorded at %@", comment: "Late override stop"),
                            clock.string(from: recorded)
                        ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, HistoryLayout.detailPadding)
        }

        @ViewBuilder private func treatmentView(_ item: Treatment) -> some View {
            VStack {
                if item.type == .carbs, let meal = filtered(id: item.id) {
                    HStack {
                        Image(systemName: "fork.knife.circle.fill").foregroundStyle(Color.loopYellow)

                        if let note = meal.note, !note.isEmpty {
                            Text(note)
                        } else {
                            Text("Meal")
                        }

                        Spacer()

                        Text(dateFormatter.string(from: item.date))
                            .moveDisabled(true)
                    }.padding(.bottom, 1)

                    // Horizontal adjustments
                    let leading: CGFloat = 28
                    let trailing: CGFloat = -100
                    let height: CGFloat = 15

                    if meal.carbs != 0 {
                        HStack(spacing: 0) {
                            Text("Carbs").frame(maxWidth: .infinity, alignment: .leading)
                            Text(item.amountText + NSLocalizedString(" g", comment: ""))
                                .frame(maxWidth: .infinity, alignment: .trailing).offset(x: trailing)
                        }
                        .frame(maxHeight: height)
                        .padding(.leading, leading)
                        .foregroundStyle(.secondary)
                    }

                    if meal.fat != 0 {
                        HStack(spacing: 0) {
                            Text("Fat").frame(maxWidth: .infinity, alignment: .leading)
                            Text(
                                (hourFormatter.string(from: (meal.fat ?? 0) as NSNumber) ?? "") +
                                    NSLocalizedString(" g", comment: "")
                            ).frame(maxWidth: .infinity, alignment: .trailing).offset(x: trailing)
                        }
                        .frame(maxHeight: height)
                        .padding(.leading, leading)
                        .foregroundStyle(.secondary)
                        .font(.callout)
                    }

                    if meal.protein != 0 {
                        HStack(spacing: 0) {
                            Text("Protein").frame(maxWidth: .infinity, alignment: .leading)
                            Text(
                                (hourFormatter.string(from: (meal.protein ?? 0) as NSNumber) ?? "") +
                                    NSLocalizedString(" g", comment: "")
                            ).frame(maxWidth: .infinity, alignment: .trailing).offset(x: trailing)
                        }
                        .frame(maxHeight: height)
                        .padding(.leading, leading)
                        .foregroundStyle(.secondary)
                        .font(.callout)
                    }

                    if meal.fiber != 0 {
                        HStack(spacing: 0) {
                            Text("Fiber").frame(maxWidth: .infinity, alignment: .leading)
                            Text(
                                (hourFormatter.string(from: (meal.fiber ?? 0) as NSNumber) ?? "") +
                                    NSLocalizedString(" g", comment: "")
                            ).frame(maxWidth: .infinity, alignment: .trailing).offset(x: trailing)
                        }
                        .frame(maxHeight: height)
                        .padding(.leading, leading)
                        .foregroundStyle(.secondary)
                        .font(.callout)
                    }

                    // MARK: Micronutrients

                    if !meal.micronutrientTotals.isEmpty {
                        Button {
                            displayMicronutrients.toggle()
                        } label: {
                            Label(
                                micronutrientTitle(meal.micronutrientTotals),
                                systemImage: "pills.fill"
                            )
                            .font(.caption.weight(.semibold))
                            .labelStyle(.titleAndIcon)
                            .padding(.vertical, 4)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.blue)

                        if displayMicronutrients {
                            let micros = typed(meals: meal.micronutrientTotals)
                            ForEach(micros, id: \.id) { micronutrient in
                                HStack(spacing: 0) {
                                    Text(NSLocalizedString(micronutrient.nutrient.displayName, comment: ""))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Text(
                                        (hourFormatter.string(from: micronutrient.value as NSNumber) ?? "") +
                                            micronutrient.unit
                                    )
                                    .frame(maxWidth: .infinity, alignment: .trailing).offset(x: trailing)
                                }
                                .padding(.leading, leading)
                                .font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }

                } else if item.type == .carbs {
                    HStack {
                        Image(systemName: "circle.fill").foregroundStyle(item.color)

                        Text(item.type.name)
                        Text(item.amountText).foregroundColor(.secondary)
                        Spacer()
                        Text(dateFormatter.string(from: item.date))
                            .moveDisabled(true)
                    }
                } else {
                    HStack {
                        Image(systemName: item.type.symbolName).foregroundStyle(item.color)
                        Text((item.isSMB ?? false) ? "SMB" : item.type.name)
                        Text(item.amountText).foregroundColor(.secondary)

                        if let duration = item.durationText {
                            Text(duration).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(dateFormatter.string(from: item.date))
                            .moveDisabled(true)
                    }
                }
            }.padding(.vertical, (item.type == .carbs || item.type == .bolus) ? 10 : 0)
                .swipeActions(edge: .leading) {
                    Button {
                        state.updateVariables(mealItem: item, complex: filtered(id: item.id).map(MealsSnapshot.create(from:)))
                        editIsPresented.toggle()
                    }
                    label: { Label("Edit", systemImage: "pencil.line") }
                }.disabled(item.type != .carbs)
                .swipeActions {
                    Button(
                        "Delete",
                        systemImage: "trash.fill",
                        role: .none,
                        action: {
                            alertTreatmentToDelete = item

                            if item.type == .carbs {
                                alertTitle = "Delete Carbs?"
                                alertMessage = dateFormatter.string(from: item.date) + ", " + item.amountText
                            } else {
                                // item is insulin treatment; item.type == .bolus
                                alertTitle = "Delete Insulin?"
                                alertMessage = dateFormatter.string(from: item.date) + ", " + item.amountText

                                if item.isSMB ?? false {
                                    // Add text snippet, so that alert message is more descriptive for SMBs
                                    alertMessage += "SMB"
                                }
                            }

                            isRemoveHistoryItemAlertPresented = true
                        }
                    ).tint(.red)
                }.disabled(item.type == .tempBasal || item.type == .tempTarget || item.type == .resume || item.type == .suspend)
                .alert(
                    Text(NSLocalizedString(alertTitle, comment: "")),
                    isPresented: $isRemoveHistoryItemAlertPresented
                ) {
                    Button("Cancel", role: .cancel) {}
                    Button("Delete", role: .destructive) {
                        guard let treatmentToDelete = alertTreatmentToDelete else {
                            debug(.default, "Cannot unwrap alertTreatmentToDelete!")
                            return
                        }

                        if treatmentToDelete.type == .carbs {
                            state.deleteCarbs(treatmentToDelete, mealID: filtered(id: treatmentToDelete.id)?.id)
                        } else {
                            state.deleteInsulin(treatmentToDelete)
                        }
                    }
                } message: {
                    Text("\n" + NSLocalizedString(alertMessage, comment: ""))
                }
        }

        var addExternalInsulinView: some View {
            NavigationView {
                VStack {
                    Form {
                        Section {
                            HStack {
                                Text("Amount")
                                Spacer()
                                DecimalTextField(
                                    "0",
                                    value: $state.externalInsulinAmount,
                                    formatter: insulinFormatter,
                                    autofocus: true,
                                    liveEditing: true
                                )
                                Text("U").foregroundColor(.secondary)
                            }
                        }

                        Section {
                            DatePicker("Date", selection: $state.externalInsulinDate, in: ...Date())
                        }

                        let amountWarningCondition = (state.externalInsulinAmount > state.maxBolus)

                        Section {
                            HStack {
                                Button {
                                    state.addExternalInsulin()
                                    isAmountUnconfirmed = false
                                    showExternalInsulin = false
                                }
                                label: {
                                    Text("Log external insulin")
                                }
                                .foregroundColor(amountWarningCondition ? Color.white : Color.accentColor)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .disabled(
                                    state.externalInsulinAmount <= 0 || state.externalInsulinAmount > state.maxBolus * 3
                                )
                            }
                        }
                        header: {
                            if amountWarningCondition
                            {
                                Text("⚠️ Warning! The entered insulin amount is greater than your Max Bolus setting!")
                            }
                        }
                        .listRowBackground(
                            amountWarningCondition ? Color
                                .red : colorScheme == .dark ? Color(UIColor.secondarySystemBackground) : Color.white
                        )
                    }
                }
                .navigationTitle("External Insulin")
                .navigationBarTitleDisplayMode(.inline)
                .navigationBarItems(trailing: Button("Close", action: { showExternalInsulin = false
                    state.externalInsulinAmount = 0 }))
            }
        }

        @ViewBuilder private func glucoseView(_ item: Glucose, isManual: BloodGlucose) -> some View {
            HStack {
                Text(
                    (
                        isManual.type == GlucoseType.manual.rawValue ?
                            manualGlucoseFormatter :
                            glucoseFormatter
                    )
                    .string(from: Double(
                        state.units == .mmolL ? item.glucose.glucose.asMmolL : Decimal(item.glucose.glucose)
                    ) as NSNumber)!
                )
                if isManual.type == GlucoseType.manual.rawValue {
                    Image(systemName: "drop.fill").symbolRenderingMode(.monochrome).foregroundStyle(.red)
                } else {
                    Text(item.glucose.direction?.symbol ?? "--")
                }
                Spacer()

                Text(dateFormatter.string(from: item.glucose.dateString))
            }
            .swipeActions {
                Button(
                    "Delete",
                    systemImage: "trash.fill",
                    role: .none,
                    action: {
                        alertGlucoseToDelete = item
                        let glucoseValue = Double(item.glucose.glucose)
                        let valueText = (
                            isManual.type == GlucoseType.manual.rawValue ?
                                manualGlucoseFormatter :
                                glucoseFormatter
                        ).string(from: Double(
                            state.units == .mmolL ? Double(glucoseValue.asMmolL) : glucoseValue
                        ) as NSNumber)! + " " + state.units.rawValue
                        alertTitle = "Delete Glucose?"
                        alertMessage = dateFormatter.string(from: item.glucose.dateString) + ", " + valueText
                        isRemoveHistoryItemAlertPresented = true
                    }
                ).tint(.red)
            }
            .alert(
                Text(NSLocalizedString(alertTitle, comment: "")),
                isPresented: $isRemoveHistoryItemAlertPresented
            ) {
                Button("Cancel", role: .cancel) {}
                Button("Delete", role: .destructive) {
                    guard let glucoseToDelete = alertGlucoseToDelete else {
                        print("Cannot unwrap alertTreatmentToDelete!")
                        return
                    }
                    state.deleteGlucose(glucoseToDelete)
                }
            } message: {
                Text("\n" + NSLocalizedString(alertMessage, comment: ""))
            }
        }

        private func micronutrientTitle(_ micros: [MicroNutrient: Decimal]) -> String {
            let count = micros.count
            guard count > 1 else {
                return "\(count) " + NSLocalizedString("Micronutrient", comment: "")
            }
            return "\(count) " + NSLocalizedString("Micronutrients", comment: "")
        }

        private var edit: some View {
            VStack(spacing: 0) {
                if let item = state.treatment {
                    Button { editIsPresented = false }
                    label: { Text("Cancel") }.frame(maxWidth: .infinity, alignment: .trailing)
                        .tint(.blue).buttonStyle(.borderless).padding(.top, 20).padding(.trailing, 20).padding(.bottom, 10)
                        .background(Color(.systemGroupedBackground))
                    Form {
                        Section {
                            TextField(
                                "Meal",
                                text: $state.meal.note,
                            )

                            HStack {
                                Text("Carbs")
                                Spacer()
                                DecimalTextField(
                                    "0",
                                    value: $state.meal.carbs,
                                    formatter: hourFormatter,
                                    autofocus: true,
                                    liveEditing: true
                                )
                                Text("grams").foregroundColor(.secondary)
                            }

                            HStack {
                                Text("Fat").foregroundColor(.orange)
                                Spacer()
                                DecimalTextField(
                                    "0",
                                    value: $state.meal.fat,
                                    formatter: hourFormatter,
                                    autofocus: false,
                                    liveEditing: true
                                )
                                Text("grams").foregroundColor(.secondary)
                            }

                            HStack {
                                Text("Protein").foregroundColor(.red)
                                Spacer()
                                DecimalTextField(
                                    "0",
                                    value: $state.meal.protein,
                                    formatter: hourFormatter,
                                    autofocus: false,
                                    liveEditing: true
                                )
                                .foregroundColor(.loopRed)

                                Text("grams").foregroundColor(.secondary)
                            }

                            HStack {
                                Text("Fiber")
                                Spacer()
                                DecimalTextField(
                                    "0",
                                    value: $state.meal.fiber,
                                    formatter: hourFormatter,
                                    autofocus: false,
                                    liveEditing: true
                                )

                                Text("grams")
                            }
                            .foregroundColor(.secondary)
                        } header: {
                            Text("Meal")
                        }

                        // MARK: Micronutrients

                        if !state.meal.micronutrient.isEmpty {
                            Section {
                                ForEach(Array(state.meal.micronutrient.enumerated()), id: \.offset) { index, nutrient in
                                    HStack {
                                        Text(NSLocalizedString(nutrient.substance.displayName, comment: ""))

                                        Spacer()

                                        DecimalTextField(
                                            "0",
                                            value: Binding(
                                                get: {
                                                    state.meal.micronutrient[index].amount
                                                },
                                                set: { newValue in
                                                    state.meal.micronutrient[index].amount = newValue
                                                }
                                            ),
                                            formatter: hourFormatter,
                                            autofocus: false,
                                            liveEditing: true
                                        )

                                        Text(nutrient.substance.unit)
                                            .foregroundColor(.secondary)
                                    }
                                }
                            } header: {
                                Text("Micronutrients")
                            }
                        }

                        Section {
                            Button {
                                editIsPresented.toggle()

                                /// To Do: Fix the saving. Not working properly
                                state.updateCarbs(
                                    treatment: item,
                                    mealID: filtered(id: item.id)?.id
                                )
                            }
                            label: {
                                Text("Save")
                            }
                            .frame(maxWidth: .infinity, alignment: .center)
                            .listRowBackground(Color(.systemBlue))
                            .tint(.white)
                        }
                    }
                }
            }
        }

        private func filtered(id: String?) -> Meals? {
            guard let id else { return nil }

            return meals.first {
                $0.id == id
            }
        }

        private func typed(meals: [MicroNutrient: Decimal]) -> [MicroData] {
            meals.map { micro -> MicroData in
                MicroData(
                    nutrient: micro.key,
                    value: micro.value,
                    unit: micro.key.unit
                )
            }.sorted(by: { $0.value > $1.value })
        }
    }
}
