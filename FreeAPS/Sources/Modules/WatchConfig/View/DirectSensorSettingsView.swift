import SwiftUI

/// The watch reads the phone's Dexcom sensor itself: the switch and how the watch gets on. Nothing for a CGM
/// that cannot be read on the watch.
struct DirectSensorSettingsView: View {
    @ObservedObject private var sharing = DirectSensorSharing.shared

    @State private var areEventsShown = false

    var body: some View {
        if sharing.isOffered {
            section
        }
    }

    private var section: some View {
        Section {
            Toggle("Read on Apple Watch", isOn: Binding(get: { sharing.isEnabled }, set: { sharing.setEnabled($0) }))
                .task {
                    sharing.evaluate()
                    await sharing.requestStatus()
                }
            if sharing.isEnabled || sharing.delivery == .pending {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    status(now: context.date)
                }
            }
            if sharing.isEnabled, let events = sharing.watchStatus?.events, !events.isEmpty {
                DisclosureGroup("Last events on the watch", isExpanded: $areEventsShown) {
                    ForEach(Array(events.reversed().enumerated()), id: \.offset) { _, line in
                        HStack {
                            Text(line.code)
                            Spacer()
                            Text(line.at.formatted(date: .omitted, time: .standard))
                                .foregroundStyle(Color.secondary)
                        }
                        .font(.caption)
                    }
                }
            }
        } header: {
            Text("Dexcom on the watch")
        } footer: {
            Text(
                "The watch reads the Dexcom sensor itself, beside the phone, and shows its readings also without the phone. " +
                    "The first connection is made with iAPS open on the watch."
            )
        }
    }

    private func status(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(sharing.statusText(now: now))
            if sharing.isStopShown, let status = sharing.watchStatus {
                if let advice = status.advice {
                    Text(advice)
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                }
                Text(
                    status.canTryAgain
                        ? "To try again, tap the Dexcom line in iAPS on the watch, or switch this off and on."
                        : "To start over, switch this off and on."
                )
                .font(.caption)
                .foregroundStyle(Color.secondary)
            }
            if sharing.desired == .on, let readAt = sharing.watchStatus?.lastLiveAt {
                Text("Last reading on the watch " + readAt.formatted(.relative(presentation: .numeric)))
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
            }
        }
    }
}
