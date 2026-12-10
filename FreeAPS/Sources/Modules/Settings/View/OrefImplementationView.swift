import SwiftUI

struct OrefImplementationView: View {
    @State private var summary: OrefEngineMetrics.Summary?
    @State private var failedCases: [OrefFailedCases.Case] = []
    @State private var isArchiving = false
    @State private var archive: URL?
    @State private var showShareSheet = false
    @State private var archiveError: String?
    @State private var showDeleteConfirmation = false

    var body: some View {
        Form {
            Section {
                ForEach(OrefFunction.allCases, id: \.self) { function in
                    FunctionRow(function: function)
                    if let stage = summary?.stages[function] {
                        NavigationLink {
                            StageMetricsView(function: function)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                if let timings = stage.timingsLine {
                                    Text(timings)
                                }
                                if let outcomes = stage.outcomesLine {
                                    outcomes
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                }
            } footer: {
                Text(
                    "Swift: the Swift result is used, with no fallback to JavaScript.\nBoth: the JavaScript result is used; Swift runs afterwards and the comparison is written to the log (\"oref shadow\")."
                )
            }

            failedCasesSection
        }
        .navigationTitle("Oref implementation")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button {
                load()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
        }
        .onAppear { load() }
        .sheet(isPresented: $showShareSheet) {
            if let archive {
                ShareSheet(activityItems: [archive])
            }
        }
        .alert(
            "Could not make the archive",
            isPresented: Binding(get: { archiveError != nil }, set: { if !$0 { archiveError = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(archiveError ?? "")
        }
        .confirmationDialog("Delete failed cases", isPresented: $showDeleteConfirmation, titleVisibility: .visible) {
            Button("Delete failed cases", role: .destructive) {
                OrefFailedCases.shared.deleteAll()
                load()
            }
        } message: {
            Text("The recorded failed cases are deleted from this device.")
        }
    }

    private var failedCasesSection: some View {
        Section {
            HStack {
                Text("Cases")
                Spacer()
                Text(String(failedCases.count)).foregroundStyle(.secondary)
            }
            HStack {
                Text("Size")
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: Int64(failedCases.reduce(0) { $0 + $1.size }), countStyle: .file))
                    .foregroundStyle(.secondary)
            }
            Button {
                share()
            } label: {
                HStack {
                    Text("Share failed cases")
                    if isArchiving {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(failedCases.isEmpty || isArchiving)
            Button("Delete failed cases", role: .destructive) {
                showDeleteConfirmation = true
            }
            .disabled(failedCases.isEmpty || isArchiving)
        } header: {
            Text("Failed cases")
        } footer: {
            Text(
                "Each file holds the stage's full input and both results: glucose, insulin history, carbs and settings. Share them only with someone you trust with that data."
            )
        }
    }

    private func load() {
        summary = OrefEngineMetrics.shared.summary()
        failedCases = OrefFailedCases.shared.cases()
    }

    /// Makes the zip off the main thread, then shows the share sheet for it.
    private func share() {
        isArchiving = true
        Task {
            let store = OrefFailedCases.shared
            let made = await Task.detached(priority: .userInitiated) { () -> Result<URL, any Error> in
                Result { try store.makeArchive() }
            }.value
            isArchiving = false
            switch made {
            case let .success(url):
                archive = url
                showShareSheet = true
            case let .failure(error):
                archiveError = String(describing: error)
            }
            load()
        }
    }

    private struct FunctionRow: View {
        let function: OrefFunction
        @AppStorage private var implementation: OrefImplementation

        init(function: OrefFunction) {
            self.function = function
            _implementation = AppStorage(wrappedValue: .javascript, function.defaultsKey)
        }

        var body: some View {
            Picker(function.title, selection: $implementation) {
                ForEach(OrefImplementation.allCases, id: \.self) { implementation in
                    Text(implementation.title).tag(implementation)
                }
            }
            .pickerStyle(.menu)
        }
    }

    /// Run times and comparison outcomes of one stage.
    private struct StageMetricsView: View {
        let function: OrefFunction
        @State private var summary: OrefEngineMetrics.Summary?
        @State private var mismatches: [OrefEngineMetrics.Mismatch] = []
        @State private var failures: [OrefEngineMetrics.SwiftFailure] = []

        var body: some View {
            Form {
                if let summary {
                    Section {
                        HStack {
                            Text("Since")
                            Spacer()
                            Text(summary.windowStart.formatted(date: .abbreviated, time: .shortened))
                                .foregroundStyle(.secondary)
                        }
                    } footer: {
                        Text(
                            summary.startsAtAppStart ? "Since the app started." : "The last 12 hours."
                        )
                    }

                    if let stage = summary.stages[function] {
                        ForEach(OrefEngineMetrics.Engine.allCases, id: \.self) { engine in
                            if !stage.engine(engine).all.isEmpty {
                                engineSection(engine, stage.engine(engine))
                            }
                        }
                        if stage.outcomes.isNotEmpty {
                            Section("Comparison") {
                                ForEach(OrefEngineMetrics.outcomeOrder, id: \.self) { outcome in
                                    if let count = stage.outcomes[outcome] {
                                        HStack {
                                            Text(outcome.title)
                                            Spacer()
                                            Text(String(count)).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                    } else {
                        Section {
                            Text("No runs recorded.").foregroundStyle(.secondary)
                        }
                    }
                }

                if mismatches.isNotEmpty {
                    Section("Recent mismatches") {
                        ForEach(Array(mismatches.enumerated()), id: \.offset) { _, mismatch in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(Self.heading(mismatch.time, mismatch.detail))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                ForEach(mismatch.paths, id: \.self) { path in
                                    Text(path).font(.caption.monospaced())
                                }
                                if mismatch.differenceCount > mismatch.paths.count {
                                    Text("+\(mismatch.differenceCount - mismatch.paths.count) more")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                if failures.isNotEmpty {
                    Section("Recent Swift failures") {
                        ForEach(Array(failures.enumerated()), id: \.offset) { _, failure in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(Self.heading(failure.time, failure.detail))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(failure.error).font(.caption)
                            }
                        }
                    }
                }
            }
            .navigationTitle(function.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button {
                    load()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .onAppear { load() }
        }

        private func load() {
            let metrics = OrefEngineMetrics.shared
            summary = metrics.summary()
            mismatches = metrics.recentMismatches(for: function)
            failures = metrics.recentSwiftFailures(for: function)
        }

        private func engineSection(_ engine: OrefEngineMetrics.Engine, _ summary: OrefEngineMetrics.EngineSummary) -> some View {
            Section {
                Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 6) {
                    GridRow {
                        Text("").gridColumnAlignment(.leading)
                        columnTitle("Count")
                        columnTitle("Median")
                        columnTitle("p95")
                        columnTitle("Max")
                    }
                    statsRow("Foreground", summary.foreground)
                    statsRow("Background", summary.background)
                    statsRow("All", summary.all)
                }
                .font(.callout.monospacedDigit())
            } header: {
                Text(engine.title)
            } footer: {
                Text("Milliseconds. Median and p95 are estimated from a histogram.")
            }
        }

        private func columnTitle(_ title: LocalizedStringKey) -> some View {
            Text(title).font(.caption).foregroundStyle(.secondary)
        }

        private func statsRow(
            _ title: LocalizedStringKey,
            _ stats: OrefEngineMetrics.Stats
        ) -> GridRow<TupleView<(Text, Text, Text, Text, Text)>> {
            GridRow {
                Text(title)
                Text(String(stats.count))
                Text(OrefEngineMetrics.formatted(stats.median))
                Text(OrefEngineMetrics.formatted(stats.p95))
                Text(OrefEngineMetrics.formatted(stats.max))
            }
        }

        private static func heading(_ time: Date, _ detail: String?) -> String {
            let time = time.formatted(date: .omitted, time: .shortened)
            return detail.map { "\(time) [\($0)]" } ?? time
        }
    }
}

private extension OrefEngineMetrics.StageSummary {
    /// e.g. `JS 6.9 ms · Swift 0.4 ms median`
    var timingsLine: String? {
        var timings: [String] = []
        if !javascript.all.isEmpty {
            timings.append("JS \(OrefEngineMetrics.formatted(javascript.all.median)) ms")
        }
        if !swift.all.isEmpty {
            timings.append("Swift \(OrefEngineMetrics.formatted(swift.all.median)) ms")
        }
        return timings.isEmpty ? nil : timings.joined(separator: " · ") + " median"
    }

    /// Outcome counts above zero: matches in green, everything else in red.
    var outcomesLine: Text? {
        let labels: [(OrefShadowReport.Outcome, String, Color)] = [
            (.match, "match", .green),
            (.mismatch, "mismatch", .red),
            (.swiftFailed, "Swift failed", .red),
            (.javascriptFailed, "JS failed", .red),
            (.bothFailed, "both failed", .red),
            (.notCompared, "not compared", .red)
        ]
        var line: Text?
        for (outcome, label, color) in labels {
            guard let count = outcomes[outcome], count > 0 else { continue }
            let part = Text("\(count) \(label)").foregroundColor(color)
            line = line.map { $0 + Text(", ") + part } ?? part
        }
        return line
    }
}

private extension OrefShadowReport.Outcome {
    var title: LocalizedStringKey {
        switch self {
        case .match: "Match"
        case .mismatch: "Mismatch"
        case .swiftFailed: "Swift failed"
        case .javascriptFailed: "JavaScript failed"
        case .bothFailed: "Both failed"
        case .notCompared: "Not compared"
        }
    }
}

private extension OrefEngineMetrics.Engine {
    var title: LocalizedStringKey {
        switch self {
        case .javascript: "JavaScript"
        case .swift: "Swift"
        }
    }
}

private extension OrefFunction {
    var title: LocalizedStringKey {
        switch self {
        case .profile: "Profile"
        case .iob: "IOB"
        case .meal: "Meal"
        case .autosens: "Autosens"
        case .autoISF: "Auto ISF"
        case .determineBasal: "Determine basal"
        case .autotune: "Autotune"
        }
    }
}

private extension OrefImplementation {
    var title: LocalizedStringKey {
        switch self {
        case .javascript: "JavaScript"
        case .swift: "Swift"
        case .both: "Both"
        }
    }
}
