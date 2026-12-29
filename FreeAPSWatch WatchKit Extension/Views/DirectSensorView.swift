import SwiftUI

// The sensor the watch reads itself: its status sheet, the row that opens it and the main page's line. It is switched on
// and off on the iPhone.

/// The state, another try after a stop, the last reading's age and the reader's last events.
struct DirectSensorView: View {
    @EnvironmentObject var state: WatchStateModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if let sensor = state.directSensor {
                    content(sensor, now: state.timerDate)
                } else {
                    Text("Off")
                        .font(.headline)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("Dexcom")
    }

    @ViewBuilder private func content(_ sensor: DirectSensorDisplayState, now: Date) -> some View {
        let status = sensor.status.aged(now: now)
        Text(status.text)
            .font(.headline)
            .foregroundStyle(status.needsAttention ? Color.orange : Color.white)
        if let advice = status.advice {
            Text(advice)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        if status.canTryAgain {
            Button("Try again") { DirectSensorHost.shared.tryAgain() }
        }
        if status.state == .off {
            Text("Switched on in the iPhone app: Watch Configuration, Read on Apple Watch.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        if let glance = WatchGlucoseGlance(direct: sensor.series, mmol: state.usesMmol) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(glance.value)
                    .font(.title2)
                if let trend = glance.visibleTrend(at: now) {
                    Text(trend)
                        .font(.title3)
                }
                Text(glance.ageText(at: now))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        if status.state == .searching || status.state == .waitingToPair {
            Text("The first connection takes up to 5 minutes with this app on screen. Accept the pairing request if one appears.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        if let events = status.events, !events.isEmpty {
            Text("Events, newest first")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
            ForEach(Array(events.reversed().enumerated()), id: \.offset) { _, line in
                Text("\(line.at.formatted(date: .omitted, time: .standard)) \(line.code)")
                    .font(.system(size: 10))
            }
        }
    }
}

/// Under the glucose row, while the reader waits for the user or has stopped; opens the sheet. A button, never a link from
/// a page of the vertical pager.
struct DirectSensorStatusLine: View {
    @EnvironmentObject var state: WatchStateModel

    var body: some View {
        if let status = state.directSensor?.status.aged(now: state.timerDate), status.needsAttention {
            Button { state.isDirectSensorViewActive = true } label: {
                Text("Dexcom: " + status.text)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.orange)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

/// The way to the sheet while the reader is on, orange when it needs attention; nothing while it is off.
struct DirectSensorRow: View {
    @EnvironmentObject var state: WatchStateModel

    var body: some View {
        if let status = state.directSensor?.status.aged(now: state.timerDate), status.state != .off {
            Button { state.isDirectSensorViewActive = true } label: {
                WorkoutsPageRow(
                    symbolName: "sensor.tag.radiowaves.forward",
                    title: "Dexcom",
                    status: status.text,
                    tint: status.needsAttention ? .orange : .white,
                    statusColor: status.needsAttention ? .orange : .secondary
                )
            }
            .buttonStyle(.plain)
        }
    }
}

extension DirectSensorStatus {
    /// The user has something to do or to know. A lost signal shows in the reading's age.
    var needsAttention: Bool {
        switch state {
        case .sensorEnded,
             .stopped,
             .waitingToPair: return true
        case .searching: return pairedAt == nil
        case .connected,
             .off,
             .signalLoss: return false
        }
    }
}

extension WatchStateModel {
    /// The phone's snapshot with the watch's own readings of the sensor laid over it.
    @MainActor var displaySnapshot: ComplicationSnapshot? {
        complication?.withDirect(directSensor?.series, now: timerDate)
    }
}
