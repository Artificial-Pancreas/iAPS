import BoostIAPS
import SwiftUI

/// Boost's decision for every loop cycle of the last 7 days: a list, each cycle's detail, export through the share
/// sheet and clearing. Nothing here is sent anywhere by the app. With Boost enabled, Boost's own history; in log
/// only, Boost against iAPS (`BoostHistoryStyle`).
struct BoostHistoryView: View {
    let store: BoostDecisionHistoryStore
    let units: GlucoseUnits
    let style: BoostHistoryStyle
    /// The entry to scroll to once loaded (a bar of the Home strip).
    var focus: String?

    @State private var records: [BoostDecisionRecord] = []
    @State private var loaded = false
    @State private var filter = BoostHistoryFilter.all
    @State private var shareURL: URL?
    @State private var confirmClear = false
    @State private var exportError: String?

    private var listed: [BoostDecisionRecord] { records.filter(style.lists) }
    private var shown: [BoostDecisionRecord] { listed.filter(filter.includes) }
    /// Boost's own history exports every entry kept, log-only ones included.
    private var exported: [BoostDecisionRecord] { style == .boostOnly ? records : shown }

    var body: some View {
        ScrollViewReader { proxy in
            list
                .onChange(of: loaded) {
                    guard loaded, let focus else { return }
                    // one main-actor hop later, so the rows are in the list
                    Task { @MainActor in
                        await Task.yield()
                        proxy.scrollTo(focus, anchor: .center)
                    }
                }
        }
    }

    private var list: some View {
        List {
            Section {
                if style == .comparison { BoostActorLegend() }
                Picker("Show", selection: $filter) {
                    ForEach(style.filters) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.menu)
            } footer: {
                switch style {
                case .boostOnly:
                    Text(
                        "\(shown.count) of \(listed.count) cycles. Each is the suggestion the loop sent to the pump; whether the pump delivered it is not recorded here."
                    )
                case .comparison:
                    Text(
                        "\(shown.count) of \(records.count) cycles. Enacted is the suggestion the loop sent to the pump; whether the pump delivered it is not recorded here."
                    )
                }
            }

            Section {
                if !loaded {
                    ProgressView()
                } else if style == .boostOnly, listed.isEmpty {
                    Text("No Boost decisions yet. Entries recorded in log-only are shown while log-only is on.")
                        .foregroundStyle(.secondary)
                } else if shown.isEmpty {
                    Text("No decisions.").foregroundStyle(.secondary)
                }
                ForEach(shown) { record in
                    NavigationLink {
                        BoostDecisionDetailView(record: record, units: units, style: style)
                    } label: {
                        BoostHistoryRow(record: record, units: units, style: style)
                    }
                }
            }

            Section {
                Button("Clear history", role: .destructive) {
                    confirmClear = true
                }
                .disabled(records.isEmpty)
            } footer: {
                switch style {
                case .boostOnly:
                    Text(
                        "Kept for 7 days on this phone. Share exports every entry kept, log-only ones included, glucose in mg/dL."
                    )
                case .comparison:
                    Text("Kept for 7 days on this phone. Share exports the list as shown, glucose in mg/dL.")
                }
            }
        }
        .navigationTitle("History")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button("Share as JSON") { share(json: true) }
                    Button("Share as CSV") { share(json: false) }
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .disabled(exported.isEmpty)
            }
        }
        .confirmationDialog("Clear Boost's decision history?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear history", role: .destructive) {
                Task {
                    await store.clear()
                    records = []
                }
            }
        }
        .alert("Could not export", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(exportError ?? "")
        }
        .sheet(isPresented: Binding(get: { shareURL != nil }, set: { if !$0 { removeExport() } })) {
            if let shareURL {
                ShareSheet(activityItems: [shareURL])
            }
        }
        .task {
            records = await store.entries()
            loaded = true
        }
        .refreshable {
            records = await store.entries()
        }
    }

    /// Writes the shown records to a temporary file for the share sheet; removed when the sheet closes.
    private func share(json: Bool) {
        let list = exported
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("boost-decisions-\(stamp).\(json ? "json" : "csv")")
        do {
            let data = json ? try BoostDecisionRecord.json(list) : Data(BoostDecisionRecord.csv(list).utf8)
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            shareURL = url
        } catch {
            exportError = error.localizedDescription
        }
    }

    private func removeExport() {
        if let shareURL {
            try? FileManager.default.removeItem(at: shareURL)
        }
        shareURL = nil
    }
}

/// Glucose stored in mg/dL as the user's units.
enum BoostGlucoseText {
    static func text(_ mgdl: Double, _ units: GlucoseUnits, unit: Bool = true) -> String {
        let value = units == .mmolL ? String(format: "%.1f", mgdl * 0.0555) : String(format: "%.0f", mgdl)
        return unit ? "\(value) \(units.rawValue)" : value
    }

    static func delta(_ mgdl: Double, _ units: GlucoseUnits) -> String {
        let value = units == .mmolL ? String(format: "%+.1f", mgdl * 0.0555) : String(format: "%+.0f", mgdl)
        return "\(value) \(units.rawValue)"
    }
}

/// The two actors' colours and icons, the same in the list, the detail and the Boost screen.
enum BoostActorStyle {
    static func color(_ actor: BoostDecisionRecord.Actor?) -> Color {
        switch actor {
        case .iAPS: return .blue
        case .boost: return .purple
        case nil: return .red
        }
    }

    static func icon(_ actor: BoostDecisionRecord.Actor?) -> String {
        switch actor {
        case .iAPS: return "i.circle.fill"
        case .boost: return "b.circle.fill"
        case nil: return "exclamationmark.circle.fill"
        }
    }

    static let differsIcon = "notequal.circle.fill"
    static let differsColor = Color.orange
}

private struct BoostActorLegend: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Label("iAPS enacted", systemImage: BoostActorStyle.icon(.iAPS))
                    .foregroundStyle(BoostActorStyle.color(.iAPS))
                Label("Boost enacted", systemImage: BoostActorStyle.icon(.boost))
                    .foregroundStyle(BoostActorStyle.color(.boost))
            }
            HStack(spacing: 12) {
                Label("Boost ≠ iAPS SMB", systemImage: BoostActorStyle.differsIcon)
                    .foregroundStyle(BoostActorStyle.differsColor)
                Text("grey italic: computed only").italic().foregroundStyle(.secondary)
            }
        }
        .font(.caption)
    }
}

/// Who enacted what this cycle, then what the other side would have done (or that it did not run); in Boost's own
/// history, Boost's decision alone.
struct BoostDecisionSummaryView: View {
    let record: BoostDecisionRecord
    var style: BoostHistoryStyle = .comparison

    var body: some View {
        switch style {
        case .boostOnly: BoostCleanSummaryView(row: record.cleanRow)
        case .comparison: comparison
        }
    }

    private var comparison: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: BoostActorStyle.icon(record.enactedBy))
                    .foregroundStyle(BoostActorStyle.color(record.enactedBy))
                Text(record.enactedLine)
                    .font(.callout)
                    .fontWeight(.semibold)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if record.smbDiffers {
                    Image(systemName: BoostActorStyle.differsIcon).foregroundStyle(BoostActorStyle.differsColor)
                }
                Text(record.otherLine)
                    .font(.caption)
                    .italic(record.boostWouldHave != nil)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// Boost's decision without actors: dose, tier and meal state, the blocked mark; quiet for a stood-down cycle.
private struct BoostCleanSummaryView: View {
    let row: BoostCleanRow

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            switch row.kind {
            case .quiet:
                Text(row.headline).font(.callout).foregroundStyle(.secondary)
            case .failed:
                Label(row.headline, systemImage: "exclamationmark.circle.fill")
                    .font(.callout)
                    .fontWeight(.semibold)
                    .foregroundStyle(.red)
                if let detail = row.detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            case .decision:
                Text(row.headline).font(.callout).fontWeight(.semibold)
                if row.detail != nil || row.blocked != nil {
                    HStack(spacing: 6) {
                        if let detail = row.detail {
                            Text(detail).foregroundStyle(.secondary)
                        }
                        if let blocked = row.blocked {
                            Text(blocked).foregroundStyle(.orange)
                        }
                    }
                    .font(.caption2)
                }
            }
        }
    }
}

private struct BoostHistoryRow: View {
    let record: BoostDecisionRecord
    let units: GlucoseUnits
    let style: BoostHistoryStyle

    /// A stood-down cycle in Boost's own history: time and glucose only.
    private var quiet: Bool { style == .boostOnly && record.cleanRow.kind == .quiet }

    private static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(Self.time.string(from: record.date))
                Spacer()
                if let glucose = record.glucose {
                    Text(BoostGlucoseText.text(glucose, units))
                }
                if let delta = record.delta, !quiet {
                    Text(BoostGlucoseText.delta(delta, units)).foregroundStyle(.secondary)
                }
            }
            .font(.caption)
            .foregroundStyle(quiet ? .secondary : .primary)
            BoostDecisionSummaryView(record: record, style: style)
            if style == .comparison, record.error == nil {
                Text(
                    [record.mode.title, record.tier.map { "tier \($0)" }, record.v6State.map { "meal state \($0)" }]
                        .compactMap { $0 }.joined(separator: " · ")
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        }
    }
}

struct BoostDecisionDetailView: View {
    let record: BoostDecisionRecord
    let units: GlucoseUnits
    let style: BoostHistoryStyle

    var body: some View {
        List {
            switch style {
            case .boostOnly:
                let detail = record.cleanDetail
                cleanSection(detail)
                ForEach(detail.sections, id: \.title) { fieldSection($0.title, $0.fields) }
                if detail.showsReason { reasonSection }
            case .comparison:
                enactedSection
                otherSection
                fieldSection("Context", BoostDecisionRecord.contextFieldNames)
                fieldSection("Boost internals", BoostDecisionRecord.internalFieldNames)
                reasonSection
            }
        }
        .navigationTitle("Decision")
    }

    private var reasonSection: some View {
        Section {
            Text(record.reason.isEmpty ? "-" : record.reason)
                .font(.caption)
                .textSelection(.enabled)
        } header: { Text("Reason") }
    }

    @ViewBuilder private func cleanSection(_ detail: BoostCleanDetail) -> some View {
        if let dose = detail.dose {
            Section {
                doseRows(dose, computedOnly: false)
            } header: { Text(detail.decisionTitle) }
            footer: { Text(detail.note) }
        } else {
            Section {
                Text(detail.note).foregroundStyle(record.error == nil ? .secondary : Color.red)
            } header: { Text(detail.decisionTitle) }
        }
    }

    private func actorHeader(_ title: String, _ actor: BoostDecisionRecord.Actor?) -> some View {
        Label(title, systemImage: BoostActorStyle.icon(actor))
            .foregroundStyle(BoostActorStyle.color(actor))
    }

    private func doseRows(_ dose: BoostDecisionRecord.Dose, computedOnly: Bool) -> some View {
        Group {
            row("SMB", dose.units.flatMap { $0 > 0 ? String(format: "%.2f U", $0) : nil } ?? "none", computedOnly)
            row(
                "Temp basal",
                dose.rate.map { String(format: "%.2f U/h", $0) + (dose.duration.map { " × \($0) min" } ?? "") }
                    ?? "unchanged",
                computedOnly
            )
        }
    }

    private func row(_ title: String, _ value: String, _ computedOnly: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
            Spacer()
            Text(value)
                .italic(computedOnly)
                .multilineTextAlignment(.trailing)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var enactedSection: some View {
        switch record.enactedBy {
        case .boost:
            Section {
                if let boost = record.boost { doseRows(boost, computedOnly: false) }
            } header: { actorHeader("Enacted — Boost", .boost) }
            footer: { Text("Suggested by Boost and sent by the loop; delivery is not recorded here.") }
        case .iAPS:
            Section {
                if let iaps = record.iapsDose { doseRows(iaps, computedOnly: false) } else { row("SMB", "-") }
            } header: { actorHeader("Enacted — iAPS", .iAPS) }
            footer: { Text("Suggested by iAPS and sent by the loop; delivery is not recorded here.") }
        case nil:
            Section {
                Text("Boost had no decision, so the loop cycle failed.")
            } header: { actorHeader("Nothing enacted", nil) }
        }
    }

    @ViewBuilder private var otherSection: some View {
        if record.mode == .dosing {
            Section {
                Text("Boost dosed this cycle, so iAPS's algorithm did not run.").foregroundStyle(.secondary)
            } header: { actorHeader("iAPS — not run", .iAPS) }
        } else if let error = record.error {
            Section {
                Text("No decision: \(error)").foregroundStyle(.secondary)
            } header: { actorHeader("Computed only — Boost", .boost) }
        } else if let boost = record.boostWouldHave {
            Section {
                doseRows(boost, computedOnly: true)
                if let difference = record.differenceShort {
                    row("Boost − iAPS", difference)
                }
            } header: { actorHeader("Computed only — Boost", .boost) }
            footer: {
                if let sentence = record.differenceSentence { Text(sentence) }
            }
        }
    }

    private func fieldSection(_ title: String, _ names: [String]) -> some View {
        let fields = record.fields.filter { names.contains($0.name) }
        return Section {
            ForEach(fields, id: \.name) { field in
                if let text = text(field) {
                    row(field.title, text)
                }
            }
            // the basal beside the ISF, both with what changed them
            if names.contains("isf_mgdl"), let basal = record.basalChain {
                row("Basal", basal)
            }
            // shown here only, not a field of the export
            if names.contains("gate"), record.lowSuspend == true {
                row("V1 low suspend", "yes")
            }
        } header: { Text(title) }
    }

    private func text(_ field: BoostDecisionRecord.Field) -> String? {
        switch field.value {
        case .none:
            return nil
        case let .text(s):
            return field.name == "time" ? DateFormatter
                .localizedString(from: record.date, dateStyle: .medium, timeStyle: .medium) : s
        case let .flag(b):
            return b ? "yes" : "no"
        case let .glucose(x):
            if field.name == "isf_mgdl", let chain = record.isfChain({ BoostGlucoseText.text($0, units, unit: $1) }) {
                return chain
            }
            return field.name == "delta_mgdl" ? BoostGlucoseText.delta(x, units) : BoostGlucoseText.text(x, units)
        case let .number(x):
            let n = BoostDecisionRecord.numberText(x)
            switch field.name {
            case "insulin_req",
                 "iob",
                 "v1_smb",
                 "v6_dose": return "\(n) U"
            case "cob": return "\(n) g"
            default: return n
            }
        }
    }
}

/// The history as a sheet (from the Home strip's bars), at an entry.
struct BoostHistorySheet: View {
    let store: BoostDecisionHistoryStore
    let units: GlucoseUnits
    let style: BoostHistoryStyle
    var focus: String?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            BoostHistoryView(store: store, units: units, style: style, focus: focus)
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button("Close") { dismiss() }
                    }
                }
        }
    }
}

/// One decision's detail as a sheet (the Home strip's latest decision); History pushes the full history at it.
struct BoostDecisionSheet: View {
    let record: BoostDecisionRecord
    let store: BoostDecisionHistoryStore
    let units: GlucoseUnits
    let style: BoostHistoryStyle

    @Environment(\.dismiss) private var dismiss
    @State private var showHistory = false

    var body: some View {
        NavigationStack {
            BoostDecisionDetailView(record: record, units: units, style: style)
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button("Close") { dismiss() }
                    }
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("History") { showHistory = true }
                    }
                }
                .navigationDestination(isPresented: $showHistory) {
                    BoostHistoryView(store: store, units: units, style: style, focus: record.id)
                }
        }
    }
}
