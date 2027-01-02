import SwiftUI

/// How the watch app's activity feed and the phone's complication pushes behave: a summary per hour of the day and
/// over the period, an export of the raw records (times and kinds only), and the newest arrivals, newest first
/// (`WatchActivityArrivalLog.shownArrivals`), and when the samples of the watch's sensor wakes came against the loop.
/// Read from UserDefaults when shown; the logs are bounded (`WatchActivityArrivalLog`, `ComplicationPushLog`,
/// `WatchLoopCycleLog`).
struct WatchActivityFeedDebugView: View {
    private enum Period: Hashable {
        case day
        case week

        var interval: TimeInterval { self == .day ? .hours(24) : .days(7) }
    }

    @State private var log = WatchActivityArrivalStore.load()
    @State private var pushLog = ComplicationPushLogStore.load()
    @State private var cycles = WatchLoopCycleStore.load().cycles
    @State private var now = Date()
    @State private var period = Period.day

    var body: some View {
        let summary = log.summary(now: now)
        let statistics = WatchFeedStatistics(
            arrivals: log.arrivals,
            pushes: pushLog.records,
            now: now,
            period: period.interval,
            calendar: .current
        )
        List {
            Section {
                Picker("Period", selection: $period) {
                    Text("24 hours").tag(Period.day)
                    Text("7 days").tag(Period.week)
                }
                .pickerStyle(.segmented)
                overview(statistics)
            } header: {
                Text("Overview")
            } footer: {
                Text(
                    "Contacts are activity samples from the watch. Refresh delay is from the time a background refresh was requested for to when it ran; refreshes 0 and 1 after a push or leaving the app were asked 10 minutes ahead, fallbacks 30."
                )
            }

            loopSection(WatchLoopTimingStatistics(arrivals: log.arrivals, cycles: cycles, now: now))

            Section {
                ForEach(statistics.hours.filter { !$0.isEmpty }, id: \.hour) { hour in
                    hourRow(hour)
                }
            } header: {
                Text("By hour of day")
            } footer: {
                Text(
                    "Wakes: r refresh, p push, c other connectivity, f foreground, w workout, ? older watch app. Refresh delay: from the time asked for to when it ran. HR: median heart-rate measurements per wake."
                )
            }

            Section {
                statsRows("All", summary.all)
                ForEach(summary.bySource.indices, id: \.self) { index in
                    statsRows(summary.bySource[index].source, summary.bySource[index].stats)
                }
                if let sinceLast = summary.sinceLast {
                    row("Since the last sample", Self.duration(sinceLast))
                }
                if log.arrivals.count >= WatchActivityArrivalLog.capacity, let oldest = summary.oldestArrival {
                    row("Records since", oldest.formatted(date: .abbreviated, time: .shortened))
                }
            } header: {
                Text("Last 24 hours by source")
            } footer: {
                Text("Gaps are between the times the watch took consecutive samples; delay is from that time to arrival.")
            }

            Section {
                if log.arrivals.isEmpty {
                    Text("No samples yet").foregroundStyle(.secondary)
                }
                ForEach(Array(log.newest().enumerated()), id: \.offset) { _, arrival in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(arrival.arrivedAt.formatted(date: .omitted, time: .standard))
                            Spacer()
                            Text("\(arrival.wake ?? arrival.source) · \(arrival.transport.rawValue)")
                                .foregroundStyle(.secondary)
                        }
                        Text(
                            "taken \(arrival.sampleAt.formatted(date: .abbreviated, time: .standard)), delay \(Self.duration(arrival.arrivedAt.timeIntervalSince(arrival.sampleAt)))"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .monospacedDigit()
                }
            } header: {
                Text("Arrivals")
            } footer: {
                if log.arrivals.count > WatchActivityArrivalLog.shownArrivals {
                    Text("The newest \(WatchActivityArrivalLog.shownArrivals) of \(log.arrivals.count); the export has them all.")
                }
            }
        }
        .navigationTitle("Activity feed")
        .toolbar {
            ShareLink(
                item: WatchFeedExport.csv(arrivals: log.arrivals, pushes: pushLog.records, cycles: cycles),
                preview: SharePreview("Watch feed records")
            )
        }
        .refreshable {
            log = WatchActivityArrivalStore.load()
            pushLog = ComplicationPushLogStore.load()
            cycles = WatchLoopCycleStore.load().cycles
            now = Date()
        }
    }

    private func loopSection(_ statistics: WatchLoopTimingStatistics) -> some View {
        Section {
            if statistics.routes.isEmpty {
                Text("No samples from sensor wakes yet").foregroundStyle(.secondary)
            }
            ForEach(statistics.routes, id: \.route) { stats in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(Self.title(stats.route))
                        Spacer()
                        Text("\(stats.count) samples").foregroundStyle(.secondary)
                    }
                    Group {
                        Text(
                            WatchLoopTiming.Position.allCases
                                .map { "\($0.rawValue) \(stats.share($0).map { "\($0)%" } ?? "—")" }
                                .joined(separator: ", ") + ", no cycle \(stats.withoutCycle)"
                        )
                        if let lag = stats.lag {
                            Text("from the cycle's start: median \(Self.lag(lag.median)), 90% \(Self.lag(lag.p90))")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .monospacedDigit()
            }
            row(
                "Cycles without a sample under \(Self.duration(WatchLoopTimingStatistics.freshFor))",
                "\(statistics.cyclesWithoutFreshSample) of \(statistics.cycles)"
            )
        } header: {
            Text("Sensor wakes and the loop, last 24 hours")
        } footer: {
            Text(
                "When the watch's sample for a sensor reading arrived against the phone's loop cycle for the same reading. The samples are for display only. A negative time is before the start."
            )
        }
    }

    nonisolated private static func title(_ route: WatchActivityRoute) -> String {
        switch route {
        case .direct: return "Direct"
        case .queued: return "Queued, phone not reachable"
        case .queuedAfterFailure: return "Queued, direct failed"
        }
    }

    /// "-3 s", "12 s", "4 min"
    nonisolated private static func lag(_ seconds: TimeInterval) -> String {
        (seconds <= -0.5 ? "-" : "") + duration(abs(seconds))
    }

    @ViewBuilder private func overview(_ statistics: WatchFeedStatistics) -> some View {
        row("Contacts", "\(statistics.contacts)")
        if let gaps = statistics.gaps {
            row("Gap between contacts", "median \(Self.duration(gaps.median)), longest \(Self.duration(gaps.max))")
        }
        if let delay = statistics.refreshDelay {
            row(
                "Refresh delay (\(delay.count))",
                "median \(Self.duration(delay.median)), 90% \(Self.duration(delay.p90)), max \(Self.duration(delay.max))"
            )
            ForEach(["0", "1", "fallback", WatchFeedStatistics.unknownWake], id: \.self) { chain in
                if let spread = statistics.refreshDelayByChain[chain] {
                    row(
                        "  refresh \(chain) (\(spread.count))",
                        "median \(Self.duration(spread.median)), 90% \(Self.duration(spread.p90)), max \(Self.duration(spread.max))"
                    )
                }
            }
        } else {
            row("Refresh delay", "no refreshes")
        }
        row(
            "Pulls answered",
            statistics.pulls == 0 ? "no pulls" :
                "\(statistics.pullsReplied) of \(statistics.pulls), \(statistics.pullsReloaded) reloaded the complication"
        )
        row(
            "Pushes",
            statistics.pushes == 0 ? "none" : statistics.pushesByReason.keys.sorted()
                .map { "\($0) \(statistics.pushesByReason[$0] ?? 0)" }
                .joined(separator: ", ")
        )
        if let lowest = statistics.lowestRemaining {
            row("Fewest transfers left", "\(lowest) of \(ComplicationPushGate.dailyTransfers)")
        }
    }

    private func hourRow(_ hour: WatchFeedStatistics.Hour) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(String(format: "%02d:00", hour.hour))
                Spacer()
                Text(Self.counts(hour.wakes, order: WatchWakeKind.allCases.map(\.rawValue) + [WatchFeedStatistics.unknownWake]))
                    .foregroundStyle(.secondary)
            }
            Text(
                "gap median \(hour.medianGap.map(Self.duration) ?? "—"), longest \(hour.longestGap.map(Self.duration) ?? "—") · pushes \(hour.pushes.values.reduce(0, +)) · refresh delay median \(hour.medianRefreshDelay.map(Self.duration) ?? "—"), max \(hour.refreshDelays.max().map(Self.duration) ?? "—") · HR \(hour.medianHeartRateCount.map { String(format: "%.0f", $0) } ?? "—")"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .monospacedDigit()
    }

    /// "r3 f12", the first letter of each kind; "?" for an unknown wake, "—" without any
    nonisolated private static func counts(_ counts: [String: Int], order: [String]) -> String {
        let known = order.filter { counts[$0] != nil }
        let keys = known + counts.keys.filter { !order.contains($0) }.sorted()
        guard !keys.isEmpty else { return "—" }
        return keys.map { key in
            let letter = key == WatchFeedStatistics.unknownWake ? "?" : String(key.prefix(1))
            return "\(letter)\(counts[key] ?? 0)"
        }.joined(separator: " ")
    }

    @ViewBuilder private func statsRows(_ title: String, _ stats: WatchActivityArrivalLog.Stats) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text("\(stats.count) samples").foregroundStyle(.secondary)
            }
            Text(
                "median gap \(stats.medianGap.map(Self.duration) ?? "—"), longest \(stats.longestGap.map(Self.duration) ?? "—"), median delay \(stats.medianDelay.map(Self.duration) ?? "—")"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .monospacedDigit()
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        }
    }

    /// "45 s", "12 min", "3 h 05 min"
    nonisolated private static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total < 60 { return "\(total) s" }
        let minutes = total / 60
        if minutes < 60 { return "\(minutes) min" }
        return String(format: "%d h %02d min", minutes / 60, minutes % 60)
    }
}
