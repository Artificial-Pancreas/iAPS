import SwiftUI
import Swinject

extension ConfigEditor {
    struct RootView: BaseView {
        let resolver: Resolver
        let file: String
        @StateObject var state: StateModel
        @State private var showShareSheet = false
        @AppStorage(OpenAPS.Middleware.enabledKey) private var middlewareEnabled = true

        init(
            resolver: Resolver,
            file: String
        ) {
            self.resolver = resolver
            self.file = file
            _state = StateObject(wrappedValue: StateModel(resolver: resolver, file: file))
        }

        var body: some View {
            ZStack {
                VStack(alignment: .leading, spacing: 8) {
                    if file == OpenAPS.Middleware.determineBasal {
                        middlewareSwitch
                    }
                    TextEditor(text: $state.configText)
                        .keyboardType(.asciiCapable)
                        .font(.system(.subheadline, design: .monospaced))
                        .allowsTightening(true)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                }
                .toolbar {
                    ToolbarItemGroup(placement: .bottomBar) {
                        Spacer()
                        Button { showShareSheet = true }
                        label: {
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                }
                .navigationBarItems(
                    trailing: Button("Save", action: state.save)
                )
                .alert(
                    "Couldn't save",
                    isPresented: Binding(
                        get: { state.saveError != nil },
                        set: { if !$0 { state.saveError = nil } }
                    ),
                    presenting: state.saveError
                ) { _ in
                    Button("OK", role: .cancel) {}
                } message: { error in
                    Text(error)
                }
                .sheet(isPresented: $showShareSheet) {
                    if let url = state.urlForFile {
                        ShareSheet(activityItems: [url])
                    }
                }
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .navigationTitle(file)
                .navigationBarTitleDisplayMode(.inline)
                .padding()
            }
        }

        private var middlewareSwitch: some View {
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Enable middleware", isOn: $middlewareEnabled)
                    .onChange(of: middlewareEnabled) { _, enabled in
                        if !enabled { OrefMiddleware.shared.discard() }
                    }
                if !middlewareEnabled {
                    Text("Middleware is off: the script is not run. Overrides and the other built-in adjustments still apply.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    typealias Callback = (_ activityType: UIActivity.ActivityType?, _ completed: Bool, _ returnedItems: [Any]?, _ error: Error?)
        -> Void

    let activityItems: [Any]
    let applicationActivities: [UIActivity]? = nil
    let excludedActivityTypes: [UIActivity.ActivityType]? = nil
    let callback: Callback? = nil

    func makeUIViewController(context _: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(
            activityItems: activityItems,
            applicationActivities: applicationActivities
        )
        controller.excludedActivityTypes = excludedActivityTypes
        controller.completionWithItemsHandler = callback
        return controller
    }

    func updateUIViewController(_: UIActivityViewController, context _: Context) {
        // nothing to do here
    }
}
