import BoostIAPS
import SwiftUI
import Swinject

extension BoostConfig {
    struct RootView: BaseView {
        let resolver: Resolver
        @StateObject var state: StateModel

        init(resolver: Resolver) {
            self.resolver = resolver
            _state = StateObject(wrappedValue: StateModel(resolver: resolver))
        }

        private static let formatter: NumberFormatter = {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.maximumFractionDigits = 2
            return formatter
        }()

        @Environment(\.colorScheme) var colorScheme
        @State private var isPresented = false
        @State private var description = Text("")
        @State private var descriptionHeader = Text("")
        @State private var scrollView = false
        @State private var graphics: (any View)?
        @State private var confirmClearModelLog = false
        @State private var confirmResetAutoConfig = false

        var body: some View {
            Form {
                if let pending = state.autoConfig.pending {
                    pendingProposal(pending)
                }

                Section {
                    toggle("Enable Boost", \.enabled, .enable)
                        .disabled(state.autoISF && !state.values.enabled)
                } footer: {
                    if state.autoISF {
                        Text("Unavailable while Auto ISF is on.")
                    } else {
                        Text(
                            "Boost doses instead of iAPS's algorithm. A cycle in which an override turns Auto ISF on runs iAPS's algorithm."
                        )
                    }
                }

                if let notice = state.smbPreferences.notice {
                    Section {
                        Label(notice, systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .foregroundStyle(.orange)
                    }
                }

                if !state.values.enabled || state.autoISF {
                    Section {
                        toggle("Log only", \.logOnly, .logOnly)
                    } footer: {
                        Text(
                            "Runs Boost after every loop cycle and logs its decision next to the one iAPS made. Boost never doses."
                        )
                    }
                }

                tierEngine
                night
                activity
                mealEngine
                preMeal
                deriveFromHistory
                automaticChanges

                Section {
                    Button("Reset to defaults", role: .destructive) {
                        state.resetToDefaults()
                    }
                } footer: {
                    Text("Resets the values above; Enable Boost, Log only, Use steps and the schedule stay as they are.")
                }

                Section {
                    if let last = state.lastDecision {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Self.dateFormatter.string(from: last.date)).font(.caption).foregroundStyle(.secondary)
                            BoostDecisionSummaryView(record: last, style: BoostHistoryStyle(boostEnabled: state.values.enabled))
                        }
                    } else {
                        Text("No decision yet").font(.caption)
                    }
                    NavigationLink {
                        BoostHistoryView(
                            store: state.boostRunner.history,
                            units: state.units,
                            style: BoostHistoryStyle(boostEnabled: state.values.enabled)
                        )
                    } label: {
                        Text("History")
                    }
                } header: { header("Last decision", .lastDecision) }

                modelLogSection

                Section {
                    Button("Clear Boost state", role: .destructive) {
                        state.clearState()
                    }
                    .disabled(state.clearing)
                    Button("Clear model log", role: .destructive) {
                        confirmClearModelLog = true
                    }
                    .disabled(state.modelLog.days == 0)
                } footer: {
                    Text(
                        "Clear Boost state forgets the meal state, the model history, the learned sleep and meal times and the override seen last, so the next cycle starts fresh. Clear model log deletes the model log only."
                    )
                }
                .confirmationDialog("Delete the model log?", isPresented: $confirmClearModelLog, titleVisibility: .visible) {
                    Button("Clear model log", role: .destructive) {
                        state.clearModelLog()
                    }
                }
            }
            .disabled(isPresented)
            .blur(radius: isPresented ? 5 : 0)
            .description(isPresented: isPresented, alignment: .center) {
                if scrollView { infoScrollView() } else { infoView() }
            }
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .navigationBarTitle("Boost")
            .navigationBarTitleDisplayMode(.automatic)
            .task {
                await state.refreshLastDecision()
                await state.refreshSteps()
                await state.refreshAutoConfig()
                await state.refreshModelLog()
                await state.refreshLowGate()
                await state.refreshLearnedMealTimes()
            }
            .sheet(isPresented: Binding(
                get: { state.modelLogExport != nil },
                set: { if !$0 { state.removeModelLogExport() } }
            )) {
                if let url = state.modelLogExport {
                    ShareSheet(activityItems: [url])
                }
            }
            .alert(
                "Could not export",
                isPresented: Binding(get: { state.modelLogError != nil }, set: { if !$0 { state.modelLogError = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(state.modelLogError ?? "")
            }
        }

        private var modelLogSection: some View {
            Section {
                toggle("Keep model log", \.keepModelLog, .modelLog)
                HStack {
                    Text(modelLogText).foregroundStyle(.secondary)
                    Spacer()
                    Button("Share") { state.exportModelLog() }
                        .disabled(state.modelLog.days == 0 || state.exportingModelLog)
                }
            } header: { header("Model log", .modelLog) }
            footer: {
                Text("Kept 120 days on this phone. Share exports every day as CSV in one zip, glucose in mg/dL.")
            }
        }

        private var modelLogText: String {
            let log = state.modelLog
            guard log.days > 0 else { return "Empty" }
            let size = ByteCountFormatter.string(fromByteCount: Int64(log.bytes), countStyle: .file)
            return "\(log.days) day\(log.days == 1 ? "" : "s") · \(log.entries) entries · \(size)"
        }

        // MARK: Explanations

        private func show(_ topic: BoostInfoTopic) {
            let graphic = topic.graphic(units: state.units, settings: state.values, colorScheme: colorScheme)
            scrollView = graphic != nil || topic.body(units: state.units).count > 450
            description = Text(topic.body(units: state.units))
            descriptionHeader = Text(topic.header)
            graphics = graphic
            isPresented = true
        }

        private var info: some View {
            VStack(spacing: 20) {
                descriptionHeader.font(.title2).bold()
                description.font(.body)
            }
        }

        private func infoView() -> some View {
            info
                .formatDescription()
                .onTapGesture {
                    isPresented = false
                }
        }

        private func infoScrollView() -> some View {
            ScrollView {
                VStack(spacing: 20) {
                    info
                    if let view = graphics {
                        view.asAny()
                    }
                }
            }
            .frame(maxHeight: 520)
            .formatDescription()
            .onTapGesture {
                isPresented = false
                scrollView = false
            }
        }

        /// A title that explains itself on tap.
        private func label(_ title: String, _ topic: BoostInfoTopic) -> some View {
            Text(title)
                .onTapGesture { show(topic) }
        }

        private func header(_ title: String, _ topic: BoostInfoTopic) -> some View {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: "info.circle").imageScale(.small)
            }
            .contentShape(Rectangle())
            .onTapGesture { show(topic) }
        }

        // MARK: Sections

        private var tierEngine: some View {
            Section {
                row("Standard dose cap", number(\.boostBolus), unit: "U", .boostBolus)
                VStack(alignment: .leading, spacing: 2) {
                    row("Boost max IOB", number(\.boostMaxIOB), unit: "U", .boostMaxIOB)
                    Text("Effective: \(effectiveMaxIOB) U (the lower of this and max IOB)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                row("Standard dose insulin required", number(\.boostInsulinReqPct), unit: "%", .insulinReqPct)
                row("Standard dose scale", number(\.boostScale), .boostScale)
                toggle("Percent scale", \.enableBoostPercentScale, .percentScaleToggle)
                if state.values.enableBoostPercentScale {
                    row("Percent scale", number(\.boostPercentScale), unit: "%", .percentScale)
                }
                VStack(alignment: .leading, spacing: 2) {
                    toggle("Apply override percentage", \.applyOverridePercent, .applyOverridePercent)
                    Text("Boost applies an override's percentage again, as AAPS does with a profile switch")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                row("Normal target", glucose(\.normalTargetMgdl), unit: state.units.rawValue, .normalTarget)
                VStack(alignment: .leading, spacing: 2) {
                    row("60-minute SMB cap", number(\.cumulativeSmbCap60Min), unit: "U", .cumulativeCap)
                    keptNote(.cumulativeSmbCap60Min)
                }
            } header: { header("Standard dose sizing (no meal confirmed)", .tierEngine) }
            footer: {
                Text("A 60-minute SMB cap of 0 is off.")
            }
        }

        private var night: some View {
            Section {
                HStack {
                    label("From", .nightWindow)
                    Spacer()
                    timePicker(\.nightStartMinute)
                }
                HStack {
                    label("To", .nightWindow)
                    Spacer()
                    timePicker(\.nightEndMinute)
                }
                toggle("Night mode", \.nightModeEnabled, .nightMode)
                if state.values.nightModeEnabled {
                    row("Night mode BG offset", glucose(\.nightModeBgOffsetMgdl), unit: state.units.rawValue, .nightModeOffset)
                    toggle("Off with carbs on board", \.nightModeDisableWithCob, .nightModeOffWithCob)
                    toggle("Off with a low temp target", \.nightModeDisableWithLowTempTarget, .nightModeOffWithLowTempTarget)
                }
            } header: { header("Night", .night) }
            footer: {
                Text(
                    "Boost tiers and the meal engine are off in the night window. Night mode also stops SMBs there below the target plus the offset."
                )
            }
        }

        @ViewBuilder private var activity: some View {
            Section {
                Toggle(isOn: Binding(get: { state.values.useSteps }, set: { state.setUseSteps($0) })) {
                    label("Use steps", .useSteps)
                }
                HStack {
                    label("Step counter", .stepCounter)
                    Spacer()
                    Text(state.stepStatus.rawValue).foregroundStyle(.secondary)
                }
                if state.values.useSteps {
                    Text(state.stepReading)
                        .font(.caption)
                        .textSelection(.enabled)
                    Button(state.readingSteps ? "Reading…" : "Read now") {
                        state.readStepsNow()
                    }
                    .disabled(state.readingSteps)
                }
            } header: { header("Activity", .activity) }
            footer: {
                Text(
                    "Reads the phone's step counter (Motion & Fitness) each cycle. Off, or with no answer from the step counter, Boost doses as without steps."
                )
            }

            if state.values.useSteps {
                Section {
                    row("Steps in 5 min", integer(\.activitySteps5), .activitySteps)
                    row("Steps in 15 min", integer(\.activitySteps15), .activitySteps)
                    row("Steps in 30 min", integer(\.activitySteps30), .activitySteps)
                    row("Steps in 60 min", integer(\.activitySteps60), .activitySteps)
                    row("Active profile", number(\.activityPct), unit: "%", .activityPct)
                    toggle("Inactivity", \.inactivityDetection, .inactivity)
                    if state.values.inactivityDetection {
                        row("Inactive below, 60 min", integer(\.inactivitySteps), unit: "steps", .inactivitySteps)
                        row("Inactive profile", number(\.inactivityPct), unit: "%", .inactivityPct)
                    }
                } header: { header("Active and inactive", .activeAndInactive) }
                footer: {
                    Text(
                        "More steps than any threshold (0 is off) is active: the profile % divides ISF and multiplies the basal, and the target rises to \(BoostGlucoseText.text(150, state.units)) without a temp target. Fewer than the inactive steps in 60 min, by day and awake, is inactive. Neither profile % applies while an override has a percentage other than 100%."
                    )
                }

                Section {
                    row("Lie-in", number(\.sleepInHours), unit: "h", .sleepIn)
                    row("Lie-in ends at, 60 min", integer(\.sleepInSteps), unit: "steps", .sleepInSteps)
                    if state.values.nightModeEnabled {
                        toggle("Night mode while asleep", \.nightModeAutoBySleep, .nightModeAutoBySleep)
                    }
                    row("Pre-sleep lead", integer(\.preSleepLeadMin), unit: "min", .preSleepLead)
                    row("Sleep hysteresis", integer(\.sleepHysteresisMin), unit: "min", .sleepHysteresis)
                } header: { header("Sleep", .sleep) }
                footer: {
                    Text(
                        "Sleep is detected from the night window and the steps. Boost stops while asleep and during a lie-in after the night ends, until the steps reach the lie-in threshold. A lie-in of 0 h is off."
                    )
                }

                Section {
                    toggle("Post-exercise recovery", \.postExerciseEnabled, .postExercise)
                    if state.values.postExerciseEnabled {
                        row("Window", number(\.postExerciseHours), unit: "h", .postExerciseWindow)
                        row("Boost scale", number(\.postExerciseScale), .postExerciseScale)
                        row("Minimum exercise", integer(\.postExerciseMinDurationMin), unit: "min", .postExerciseMinimum)
                        row(
                            "Recovery target",
                            glucose(\.postExerciseTargetMgdl),
                            unit: state.units.rawValue,
                            .postExerciseTarget
                        )
                    }
                } header: { header("After exercise", .postExercise) }
                footer: {
                    Text(
                        "After at least the minimum of activity, the Standard dose cap and Standard dose scale are multiplied by the scale for the window, and Boost sets a temp target at the recovery target for it unless a temp target or an override is running."
                    )
                }
            }
        }

        @ViewBuilder private var mealEngine: some View {
            Section {
                row("Aggression", number(\.v6Aggression), .aggression)
                row("Hypo caution", number(\.v6HypoCaution), .hypoCaution)
                row("Sensitivity", number(\.v6Sensitivity), .sensitivity)
                row("Meal dose cap, confirmed", number(\.v6ConfirmedCapU), unit: "U", .confirmedCap)
                row("Meal dose cap, committed", number(\.v6CommittedCapU), unit: "U", .committedCap)
                VStack(alignment: .leading, spacing: 2) {
                    row("Primer cap", number(\.v6PrimerCapU), unit: "U", .primerCap)
                    keptNote(.v6PrimerCapU)
                }
                Picker(selection: toggle(\.primerAsTempBasal)) {
                    Text("Bolus").tag(false)
                    Text("Temp basal").tag(true)
                } label: {
                    label("Primer as", .primerAs)
                }
                toggle("Fast-carb confirm", \.v6FastCarbConfirm, .fastCarbConfirm)
                toggle("Allow with high temp target", \.allowBoostWithHighTempTarget, .allowHighTempTarget)
                toggle("Confirm tranche", \.v6ConfirmTranche, .confirmTranche)
                if state.values.v6ConfirmTranche {
                    row("Given at once", number(\.v6TrancheFraction), .trancheFraction)
                    VStack(alignment: .leading, spacing: 2) {
                        row("Release threshold", number(\.v6TrancheThreshold), .trancheThreshold)
                        keptNote(.v6TrancheThreshold)
                    }
                }
            } header: { header("Meal engine", .mealEngine) }
            footer: {
                Text(
                    "A primer cap of 0 is off. A temp target above the normal target stops Boost's tiers and the meal engine unless allowed."
                )
            }

            Section {
                toggle("Aggressive early confirm", \.v6AggressiveEarlyConfirm, .aggressiveEarlyConfirm)
                toggle("Composed brake floor", \.v6ComposedFloor, .composedFloor)
                toggle("Velocity-budget floor", \.v6VelocityBudgetFloor, .velocityBudgetFloor)
                VStack(alignment: .leading, spacing: 2) {
                    label("14-day low gate", .lowGate)
                    Text(lowGateText)
                        .font(.caption)
                        .foregroundStyle(state.lowGate?.isOpen(at: Date()) == true ? Color.secondary : Color.orange)
                }
            } header: { header("Insulin-adding switches", .lowGate) }
            footer: {
                Text("Each runs only while the 14-day low gate is open.")
            }
        }

        private var lowGateText: String {
            guard let gate = state.lowGate else { return "Not computed yet" }
            let status = gate.status(at: Date())
            let computed = Self.timeFormatter.string(from: gate.computedAt)
            return status.prefix(1)
                .uppercased() + String(status.dropFirst()) + ". \(gate.readings) readings, computed \(computed)."
        }

        private var preMeal: some View {
            Section {
                toggle("Pre-meal target", \.v6PreMealTarget, .preMealTarget)
                if state.values.v6PreMealTarget {
                    row("Target", glucose(\.v6PreMealTargetMgdl), unit: state.units.rawValue, .preMealTargetValue)
                    row("Lead time", integer(\.v6PreMealLeadMin), unit: "min", .preMealLead)
                }
                VStack(alignment: .leading, spacing: 2) {
                    label("Learned meal times", .preMealTarget)
                    Text(learnedMealTimesText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: { header("Pre-meal target", .preMealTarget) }
            footer: {
                Text("Lowers the targets Boost doses to before a learned meal time, never raises them. Learning runs either way.")
            }
        }

        private var learnedMealTimesText: String {
            let times = state.learnedMealTimes
            guard !times.isEmpty else {
                return "None yet (\(state.learnedMealSessions) sessions; a time needs 6 on 4 days)."
            }
            return times.map(\.text).joined(separator: ", ")
        }

        @ViewBuilder private var deriveFromHistory: some View {
            Section {
                Picker(selection: $state.deriveWindowDays) {
                    Text("14 days").tag(14)
                    Text("28 days").tag(28)
                } label: {
                    label("History", .deriveWindow)
                }
                Button(state.deriving ? "Reading the history…" : "Derive from history") {
                    state.derive()
                }
                .disabled(state.deriving || state.applying)
                Button("Reset auto-config values", role: .destructive) {
                    confirmResetAutoConfig = true
                }
                .disabled(state.deriving || state.applying || state.resetChanges.isEmpty)
                .confirmationDialog(
                    "Reset auto-config values?",
                    isPresented: $confirmResetAutoConfig,
                    titleVisibility: .visible
                ) {
                    Button("Reset", role: .destructive) {
                        state.resetAutoConfigValues()
                    }
                } message: {
                    Text(
                        state.resetChanges
                            .map { "\($0.setting.title): \(shown($0.now, $0.setting)) → \(shown($0.after, $0.setting))" }
                            .joined(separator: "\n")
                    )
                }
                if let note = state.deriveNote {
                    Text(note).font(.caption)
                }
            } header: { header("Derive from history", .derive) }
            footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(
                        "Proposes the meal engine's caps and switches, the 60-minute SMB cap and the Standard dose cap from your insulin and CGM history, as AAPS Boost does at its first setup. Nothing changes until you press Apply."
                    )
                    Text(
                        "Reset auto-config values puts each derived setting that gives more insulin than its default back to the default; one at its default or on the side that gives less insulin stays."
                    )
                    if let lastDerived = state.lastDerived {
                        Text("Last derived \(Self.dateFormatter.string(from: lastDerived)).")
                    }
                }
            }

            if let proposal = state.proposal {
                Section {
                    proposalRows(proposal)
                    if proposal.blockedBecause == nil {
                        Button("Apply") {
                            state.applyProposal()
                        }
                        .disabled(!proposal.hasChanges || state.applying)
                    }
                } header: { Text("Proposal from the last \(proposal.windowDays) days") }
                footer: {
                    if proposal.blockedBecause == nil {
                        Text(
                            proposal.hasChanges
                                ? "Apply writes the changed values; held ones and every other setting stay as they are."
                                : "Nothing to change."
                        )
                    }
                }
            }

            Section {
                Picker(selection: schedule) {
                    Text("Off").tag(BoostAutoConfigSchedule.Kind.off)
                    Text("Daily").tag(BoostAutoConfigSchedule.Kind.daily)
                    Text("Weekly").tag(BoostAutoConfigSchedule.Kind.weekly)
                } label: {
                    label("Schedule", .schedule)
                }
                if state.values.autoConfigSchedule != .off {
                    if state.values.autoConfigSchedule == .weekly {
                        Picker(selection: weekday) {
                            ForEach(1 ... 7, id: \.self) { day in
                                Text(Calendar.current.weekdaySymbols[day - 1]).tag(day)
                            }
                        } label: {
                            label("On", .scheduleTime)
                        }
                    }
                    HStack {
                        label("At", .scheduleTime)
                        Spacer()
                        timePicker(\.autoConfigMinute)
                    }
                    toggle("Apply automatically", \.autoConfigApplyAutomatically, .applyAutomatically)
                }
                if let note = state.autoConfigNote {
                    Text(note).font(.caption)
                }
            } header: { header("Derive on a schedule", .schedule) }
            footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(
                        state.values.autoConfigApplyAutomatically
                            ?
                            "Runs on the 28 days of history (14 with less), checked after loop cycles. Changes the derived settings within AAPS's re-derivation rules and lists each change below, to revert."
                            :
                            "Runs on the 28 days of history (14 with less), checked after loop cycles, and leaves a proposal at the top of this screen. Nothing changes until you apply it."
                    )
                    if let lastRun = state.autoConfig.lastRun, let ranAt = lastRun.ranAt {
                        Text("Last run \(Self.dateFormatter.string(from: ranAt)). \(state.autoConfig.lastRunNote ?? "")")
                    }
                }
            }
        }

        @ViewBuilder private var automaticChanges: some View {
            if !state.autoConfig.changes.isEmpty {
                Section {
                    ForEach(state.autoConfig.changes) { change in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(change.setting.title)
                                Spacer()
                                Text("\(shown(change.from, change.setting)) → \(shown(change.to, change.setting))")
                                    .foregroundStyle(change.reverted ? Color.secondary : Color.primary)
                            }
                            Text("\(Self.dateFormatter.string(from: change.date)). \(change.basis)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if change.reverted {
                                Text(
                                    state.autoConfig.isKeptByYou(change.setting, in: state.values)
                                        ? "Reverted; \(BoostAutoConfigState.keptNote)."
                                        : "Reverted"
                                )
                                .font(.caption)
                                .foregroundStyle(.orange)
                            } else {
                                Button("Revert") {
                                    state.revert(change)
                                }
                                .font(.caption)
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                } header: { header("Automatic changes", .automaticChanges) }
                footer: {
                    Text("Revert puts the old value back while the setting still holds the changed one.")
                }
            }
        }

        /// A computed cap the person reverted, which re-derivation leaves alone.
        @ViewBuilder private func keptNote(_ setting: BoostDerivedSetting) -> some View {
            if state.autoConfig.isKeptByYou(setting, in: state.values) {
                Text(BoostAutoConfigState.keptNote.prefix(1).uppercased() + BoostAutoConfigState.keptNote.dropFirst() + ".")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }

        private func pendingProposal(_ pending: BoostAutoConfigState.Pending) -> some View {
            Section {
                proposalRows(pending.proposal, changesOnly: true)
                HStack {
                    Button("Apply") {
                        state.applyPending()
                    }
                    .disabled(state.applying || !pending.proposal.hasChanges)
                    Spacer()
                    Button("Dismiss", role: .destructive) {
                        state.dismissPending()
                    }
                }
                .buttonStyle(.borderless)
            } header: {
                header("New proposal from \(Self.dateFormatter.string(from: pending.date))", .pendingProposal)
            } footer: {
                Text("Apply writes the changed values unless a derived setting was edited since.")
            }
        }

        @ViewBuilder private func proposalRows(_ proposal: BoostAutoConfigProposal, changesOnly: Bool = false) -> some View {
            Text(proposal.dataSummary)
                .font(.caption)
            if let blocked = proposal.blockedBecause {
                Text(blocked).foregroundStyle(.orange)
            }
            ForEach(changesOnly ? proposal.items.filter(\.isChange) : proposal.items) { item in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(item.setting.title)
                        Spacer()
                        Text(change(item))
                            .foregroundStyle(item.isChange ? Color.primary : Color.secondary)
                    }
                    Text(item.basis)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let held = item.heldBecause {
                        Text("Not applied. \(held).")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }
            if !changesOnly, !proposal.notDerived.isEmpty {
                DisclosureGroup("Not derived (\(proposal.notDerived.count))") {
                    ForEach(proposal.notDerived, id: \.title) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                            Text(item.reason)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }

        // MARK: Controls

        private static let timeFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.dateStyle = .none
            formatter.timeStyle = .short
            return formatter
        }()

        private static let dateFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            return formatter
        }()

        private func percent(_ value: Double) -> String {
            String(format: "%.1f%%", value)
        }

        private func shown(_ value: BoostSettingValue, _ setting: BoostDerivedSetting) -> String {
            switch value {
            case let .number(v):
                let text = Self.formatter.string(from: v as NSNumber) ?? ""
                return setting.isUnits ? "\(text) U" : text
            case let .flag(on):
                if setting == .primerAsTempBasal { return on ? "Temp basal" : "Bolus" }
                return on ? "On" : "Off"
            }
        }

        private func change(_ item: BoostAutoConfigProposal.Item) -> String {
            item.proposed == item.current
                ? "\(shown(item.current, item.setting)) (no change)"
                : "\(shown(item.current, item.setting)) → \(shown(item.proposed, item.setting))"
        }

        private var effectiveMaxIOB: String {
            let effective = min(Decimal(string: String(state.values.boostMaxIOB)) ?? 0, state.maxIOB)
            return Self.formatter.string(from: effective as NSNumber) ?? ""
        }

        private func row(_ title: String, _ value: Binding<Decimal>, unit: String? = nil, _ topic: BoostInfoTopic) -> some View {
            HStack {
                label(title, topic)
                Spacer()
                DecimalTextField("0", value: value, formatter: Self.formatter)
                if let unit {
                    Text(unit).foregroundStyle(.secondary)
                }
            }
        }

        private func integer(_ keyPath: WritableKeyPath<BoostSettings, Int>) -> Binding<Decimal> {
            Binding(
                get: { Decimal(state.values[keyPath: keyPath]) },
                set: { state.set(keyPath, Int(NSDecimalNumber(decimal: $0).doubleValue.rounded())) }
            )
        }

        private func toggle(_ keyPath: WritableKeyPath<BoostSettings, Bool>) -> Binding<Bool> {
            Binding(get: { state.values[keyPath: keyPath] }, set: { state.set(keyPath, $0) })
        }

        private func toggle(
            _ title: String,
            _ keyPath: WritableKeyPath<BoostSettings, Bool>,
            _ topic: BoostInfoTopic
        ) -> some View {
            Toggle(isOn: toggle(keyPath)) {
                label(title, topic)
            }
        }

        private var schedule: Binding<BoostAutoConfigSchedule.Kind> {
            Binding(get: { state.values.autoConfigSchedule }, set: { state.set(\.autoConfigSchedule, $0) })
        }

        private var weekday: Binding<Int> {
            Binding(get: { state.values.autoConfigWeekday }, set: { state.set(\.autoConfigWeekday, $0) })
        }

        private func number(_ keyPath: WritableKeyPath<BoostSettings, Double>) -> Binding<Decimal> {
            Binding(
                get: { Decimal(string: String(state.values[keyPath: keyPath])) ?? 0 },
                set: { state.set(keyPath, NSDecimalNumber(decimal: $0).doubleValue) }
            )
        }

        /// A glucose value stored in mg/dL, shown in the user's units (an offset converts the same way).
        private func glucose(_ keyPath: WritableKeyPath<BoostSettings, Double>) -> Binding<Decimal> {
            Binding(
                get: {
                    let mgdl = state.values[keyPath: keyPath]
                    let shown = state.units == .mmolL ? (mgdl * 0.0555 * 10).rounded() / 10 : mgdl.rounded()
                    return Decimal(string: String(shown)) ?? 0
                },
                set: {
                    let value = NSDecimalNumber(decimal: $0).doubleValue
                    state.set(keyPath, (state.units == .mmolL ? value / 0.0555 : value).rounded())
                }
            )
        }

        private func timePicker(_ keyPath: WritableKeyPath<BoostSettings, Int>) -> some View {
            DatePicker(
                "",
                selection: Binding(
                    get: {
                        let minute = state.values[keyPath: keyPath]
                        var components = DateComponents()
                        components.hour = minute / 60
                        components.minute = minute % 60
                        return Calendar.current.date(from: components) ?? Date()
                    },
                    set: { newValue in
                        let components = Calendar.current.dateComponents([.hour, .minute], from: newValue)
                        state.set(keyPath, (components.hour ?? 0) * 60 + (components.minute ?? 0))
                    }
                ),
                displayedComponents: .hourAndMinute
            )
            .datePickerStyle(.graphical)
            .labelsHidden()
        }
    }
}
