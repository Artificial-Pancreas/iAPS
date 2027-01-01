import SwiftUI

/// Where the new pod sits. The raw value is the locale-free token written to the log.
enum PodSite: String, Codable, CaseIterable, Identifiable {
    case abdomenLeft = "abdomen_left"
    case abdomenRight = "abdomen_right"
    case armLeft = "arm_left"
    case armRight = "arm_right"
    case thighLeft = "thigh_left"
    case thighRight = "thigh_right"
    case lowerBackLeft = "lower_back_left"
    case lowerBackRight = "lower_back_right"
    case buttockLeft = "buttock_left"
    case buttockRight = "buttock_right"
    case other

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .abdomenLeft: return NSLocalizedString("Abdomen left", comment: "Pod site")
        case .abdomenRight: return NSLocalizedString("Abdomen right", comment: "Pod site")
        case .armLeft: return NSLocalizedString("Arm left", comment: "Pod site")
        case .armRight: return NSLocalizedString("Arm right", comment: "Pod site")
        case .thighLeft: return NSLocalizedString("Thigh left", comment: "Pod site")
        case .thighRight: return NSLocalizedString("Thigh right", comment: "Pod site")
        case .lowerBackLeft: return NSLocalizedString("Lower back left", comment: "Pod site")
        case .lowerBackRight: return NSLocalizedString("Lower back right", comment: "Pod site")
        case .buttockLeft: return NSLocalizedString("Buttock left", comment: "Pod site")
        case .buttockRight: return NSLocalizedString("Buttock right", comment: "Pod site")
        case .other: return NSLocalizedString("Other", comment: "Pod site that is not in the list")
        }
    }

    /// The other side of the same body area, to preselect after this one. None for Other.
    var oppositeSide: PodSite? {
        switch self {
        case .abdomenLeft: return .abdomenRight
        case .abdomenRight: return .abdomenLeft
        case .armLeft: return .armRight
        case .armRight: return .armLeft
        case .thighLeft: return .thighRight
        case .thighRight: return .thighLeft
        case .lowerBackLeft: return .lowerBackRight
        case .lowerBackRight: return .lowerBackLeft
        case .buttockLeft: return .buttockRight
        case .buttockRight: return .buttockLeft
        case .other: return nil
        }
    }
}

/// Why the previous pod came off early. The raw value is the locale-free token written to the log.
enum PodEarlyRemovalReason: String, Codable, CaseIterable, Identifiable {
    case routine
    case fellOff = "fell_off"
    case pain
    case leak
    case badSite = "bad_site"
    case other

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .routine: return NSLocalizedString("Routine / convenient time", comment: "Pod early removal reason")
        case .fellOff: return NSLocalizedString("Fell off or knocked off", comment: "Pod early removal reason")
        case .pain: return NSLocalizedString("Pain or irritation", comment: "Pod early removal reason")
        case .leak: return NSLocalizedString("Leak", comment: "Pod early removal reason")
        case .badSite: return NSLocalizedString("Suspected bad site (high glucose)", comment: "Pod early removal reason")
        case .other: return NSLocalizedString("Other", comment: "Pod early removal reason not in the list")
        }
    }
}

/// Shown once after a new pod is paired: where it is, and - only when the previous pod came off early
/// without a known cause - why. Skippable; the answers only go to the log.
struct PodChangeSheet: View {
    let askReason: Bool
    let onSave: (PodSite?, PodEarlyRemovalReason?) -> Void
    let onSkip: () -> Void

    @State private var site: PodSite?
    @State private var reason: PodEarlyRemovalReason?

    init(
        askReason: Bool,
        lastSite: PodSite?,
        onSave: @escaping (PodSite?, PodEarlyRemovalReason?) -> Void,
        onSkip: @escaping () -> Void
    ) {
        self.askReason = askReason
        self.onSave = onSave
        self.onSkip = onSkip
        _site = State(initialValue: lastSite?.oppositeSide)
        _reason = State(initialValue: nil)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(NSLocalizedString("Site", comment: "Pod change sheet: site picker label"), selection: $site) {
                        Text(NSLocalizedString("Not set", comment: "Pod change sheet: nothing picked")).tag(PodSite?.none)
                        ForEach(PodSite.allCases) { item in
                            Text(item.displayName).tag(PodSite?.some(item))
                        }
                    }
                } header: {
                    Text(NSLocalizedString("Where is the new pod?", comment: "Pod change sheet: site question"))
                }

                if askReason {
                    Section {
                        Picker(
                            NSLocalizedString("Reason", comment: "Pod change sheet: early removal reason picker label"),
                            selection: $reason
                        ) {
                            Text(NSLocalizedString("Not set", comment: "Pod change sheet: nothing picked"))
                                .tag(PodEarlyRemovalReason?.none)
                            ForEach(PodEarlyRemovalReason.allCases) { item in
                                Text(item.displayName).tag(PodEarlyRemovalReason?.some(item))
                            }
                        }
                    } header: {
                        Text(NSLocalizedString(
                            "Why did the previous pod come off early?",
                            comment: "Pod change sheet: early removal question"
                        ))
                    }
                }
            }
            .navigationTitle(NSLocalizedString("New pod", comment: "Pod change sheet title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(NSLocalizedString("Skip", comment: "Pod change sheet: close without saving")) {
                        onSkip()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(NSLocalizedString("Save", comment: "Pod change sheet: save the answers")) {
                        onSave(site, askReason ? reason : nil)
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
