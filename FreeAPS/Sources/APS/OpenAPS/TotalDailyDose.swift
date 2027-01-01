import Combine
import CoreData
import Foundation

final class TotalDailyDose {
    func totalDailyDose(_ data: [PumpHistoryEvent], now: Date = .now) -> (bolus: Decimal, basal: Decimal, hours: Double) {
        calculate(data, basalData: data, windowStart: now.subtractingTimeInterval(.hours(24)), now: now)
    }

    func insulinToday(_ data: [PumpHistoryEvent], now: Date = .now) -> (bolus: Decimal, basal: Decimal, hours: Double) {
        let startOfDay = Calendar.current.startOfDay(for: now)
        let filtered = data.filter({ $0.timestamp > startOfDay })
        return calculate(filtered, basalData: data, windowStart: startOfDay, now: now)
    }

    /// Boluses and hours from `data`; temp basals from `basalData`, counted only between `windowStart` and `now`.
    private func calculate(
        _ data: [PumpHistoryEvent],
        basalData: [PumpHistoryEvent],
        windowStart: Date,
        now: Date
    ) -> (bolus: Decimal, basal: Decimal, hours: Double) {
        let started = Date.now
        // since the earliest event, whichever way the history is ordered (the shared pump history is newest -> oldest)
        let hours = -1 * (data.map(\.timestamp).min() ?? .distantFuture).timeIntervalSince(now) / 36E2
        guard hours > 0 else {
            return (bolus: 0, basal: 0, hours: 0)
        }
        let tdd = (bolus: bolus(data), basal: tempBasals(basalData, windowStart: windowStart, now: now), hours: hours)
        // Dev testing
        print("Time for TDD: \(-1 * started.timeIntervalSinceNow) seconds")
        debug(.dynamic, "TDD: " + (tdd.basal + tdd.bolus).formatted() + " U; basal: " + tdd.basal.formatted() + " U.")
        return tdd
    }

    // All delivered boli (manual, external and SMBs)
    private func bolus(_ data: [PumpHistoryEvent]) -> Decimal {
        data.compactMap(\.amount).reduce(0, +)
    }

    /// Temp basal insulin: the amount the pump reported for a finished temp basal, otherwise rate × the time it ran.
    /// A temp basal runs until its programmed end, the next temp basal, a suspend, a rewind or prime, or now,
    /// whichever comes first.
    /// One partly before `windowStart` counts the part inside the window (pro rata for a reported amount).
    private func tempBasals(_ data: [PumpHistoryEvent], windowStart: Date, now: Date) -> Decimal {
        let bounds: Set<EventType> = [.tempBasal, .pumpSuspend, .rewind, .prime]
        let events = data.filter { bounds.contains($0.type) }
            .sorted { $0.timestamp < $1.timestamp }
        let programmedMinutes = Dictionary(
            data.filter { $0.type == .tempBasalDuration }.map { ($0.timestamp, $0.durationMin ?? 0) },
            uniquingKeysWith: { first, _ in first }
        )

        var total: Decimal = 0
        for (index, event) in events.enumerated() where event.type == .tempBasal {
            let start = event.timestamp
            let next = index + 1 < events.count ? events[index + 1].timestamp : now
            let end = min(start.addingTimeInterval(.minutes(programmedMinutes[start] ?? 30)), next, now)

            if let delivered = event.deliveredUnits {
                guard start <= end, windowStart < end else { continue }
                if start >= windowStart {
                    total += delivered
                } else {
                    total += delivered * Decimal(end.timeIntervalSince(windowStart)) / Decimal(end.timeIntervalSince(start))
                }
            } else {
                let from = max(start, windowStart)
                guard from < end else { continue }
                total += (event.rate ?? 0) * Decimal(end.timeIntervalSince(from)) / 3600
            }
        }
        return total
    }
}
