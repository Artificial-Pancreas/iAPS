import Foundation
import SwiftUI
import WidgetKit

struct ComplicationWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: ComplicationStore.kind, provider: ComplicationProvider()) { entry in
            ComplicationEntryView(entry: entry)
                .containerBackground(for: .widget) {}
        }
        .configurationDisplayName("iAPS glucose")
        .description("Glucose and trend; the rectangular size adds IOB, COB and the chart")
        .supportedFamilies([.accessoryRectangular, .accessoryCircular, .accessoryCorner, .accessoryInline])
    }
}

/// The view for the slot's family.
struct ComplicationEntryView: View {
    let entry: ComplicationEntry

    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryCircular:
            ComplicationCircularView(entry: entry)
        case .accessoryCorner:
            ComplicationCornerView(entry: entry)
        case .accessoryInline:
            ComplicationInlineView(entry: entry)
        default:
            ComplicationRectangularView(entry: entry)
        }
    }
}

struct ComplicationEntry: TimelineEntry {
    let date: Date
    /// nil until the watch app has stored one
    let snapshot: ComplicationSnapshot?
}

struct ComplicationProvider: TimelineProvider {
    func placeholder(in _: Context) -> ComplicationEntry {
        ComplicationEntry(date: .now, snapshot: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (ComplicationEntry) -> Void) {
        let now = Date.now
        completion(ComplicationEntry(date: now, snapshot: snapshot(in: context, now: now)))
    }

    /// Pre-rendered entries let the age label advance without reloads; the watch app reloads on a new snapshot,
    /// and the timeline ends `timelineReloadAfter` past the snapshot so the system asks again (for a snapshot the app
    /// stored without reloading) even when the app's reload never comes.
    func getTimeline(in context: Context, completion: @escaping (Timeline<ComplicationEntry>) -> Void) {
        let now = Date.now
        guard let snapshot = snapshot(in: context, now: now) else {
            completion(Timeline(entries: [ComplicationEntry(date: now, snapshot: nil)], policy: .never))
            return
        }
        let entries = ComplicationSnapshot.timelineDates(readingDate: snapshot.glucoseDate, sentAt: snapshot.sentAt, now: now)
            .map { ComplicationEntry(date: $0, snapshot: snapshot) }
        let reload = ComplicationSnapshot.timelineReloadDate(sentAt: snapshot.sentAt, now: now)
        completion(Timeline(entries: entries, policy: .after(reload)))
    }

    private func snapshot(in context: Context, now: Date) -> ComplicationSnapshot? {
        context.isPreview ? .sample(now: now) : ComplicationStore.read()?.withDirect(DirectSensorStore.read(), now: now)
    }
}

extension ComplicationSnapshot {
    /// for the complication gallery
    static func sample(now: Date) -> ComplicationSnapshot {
        let readingDate = now.addingTimeInterval(-3 * 60)
        let step: TimeInterval = 5 * 60
        // newest first, swinging in and out of the range
        let readingValues = (0 ..< 36).map { Int16(125 + 70 * sin(Double($0) / 6)) }
        let readings = Series(
            dates: readingValues.indices.map { readingDate.addingTimeInterval(-Double($0) * step) },
            values: readingValues
        )
        func prediction(_ slope: Double) -> Series {
            let start = Double(readingValues[0])
            let points = 1 ... Self.maxPredictionPoints
            return Series(
                dates: points.map { readingDate.addingTimeInterval(Double($0) * step) },
                values: points.map { Int16(max(40, start + slope * Double($0))) }
            )
        }
        return ComplicationSnapshot(
            bg: "\(readingValues[0])",
            direction: "→",
            change: "+2",
            iob: "1.3",
            cob: "12",
            eventual: "105",
            glucose: readingValues[0],
            glucoseDate: readingDate,
            loopDate: readingDate,
            mmol: false,
            readings: readings,
            predictions: Predictions(iob: prediction(-2), zt: prediction(-3.5), cob: prediction(1), uam: prediction(2.5)),
            lowThreshold: 70,
            highThreshold: 180,
            sentAt: readingDate,
            nextPlannedPush: nil
        )
    }
}
