import SwiftUI

struct OrefImplementationView: View {
    var body: some View {
        Form {
            Section {
                ForEach(OrefFunction.allCases, id: \.self) { function in
                    FunctionRow(function: function)
                }
            } footer: {
                Text(
                    "Swift: the Swift result is used, with no fallback to JavaScript.\nBoth: the JavaScript result is used; Swift runs afterwards and the comparison is written to the log (\"oref shadow\")."
                )
            }
        }
        .navigationTitle("Oref implementation")
        .navigationBarTitleDisplayMode(.inline)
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
