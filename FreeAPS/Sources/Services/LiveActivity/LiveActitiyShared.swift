import ActivityKit
import Foundation

struct LiveActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        let bg: String
        let direction: String?
        let change: String
        let date: Date
        let iob: String
        let cob: String
        let loopDate: Date
        let eventual: String
        let mmol: Bool
        let readings: ValueSeries?
        let predictions: ActivityPredictions?
        let showChart: Bool
        let watchChart: Bool
        let watchPredictions: Bool
        let watchDelta: Bool
        let watchEventual: Bool
        let chartLowThreshold: Int16
        let chartHighThreshold: Int16

        func withoutPredictions() -> ContentState {
            ContentState(
                bg: bg,
                direction: direction,
                change: change,
                date: date,
                iob: iob,
                cob: cob,
                loopDate: loopDate,
                eventual: eventual,
                mmol: mmol,
                readings: readings,
                predictions: nil,
                showChart: showChart,
                watchChart: watchChart,
                watchPredictions: watchPredictions,
                watchDelta: watchDelta,
                watchEventual: watchEventual,
                chartLowThreshold: chartLowThreshold,
                chartHighThreshold: chartHighThreshold
            )
        }
    }

    struct ValueSeries: Codable, Hashable {
        let dates: [Date]
        let values: [Int16]
    }

    struct ActivityPredictions: Codable, Hashable {
        let iob: ValueSeries?
        let zt: ValueSeries?
        let cob: ValueSeries?
        let uam: ValueSeries?
    }

    let startDate: Date
}

extension ComplicationSnapshot {
    /// `predictionLimit` caps each prediction series; the watch payload uses the default.
    init(
        content: LiveActivityAttributes.ContentState,
        glucose: Int,
        sentAt: Date,
        nextPlannedPush: Date? = nil,
        predictionLimit: Int = ComplicationSnapshot.maxPredictionPoints
    ) {
        func series(_ series: LiveActivityAttributes.ValueSeries?, limit: Int = .max) -> Series? {
            series.map { Series(dates: Array($0.dates.prefix(limit)), values: Array($0.values.prefix(limit))) }
        }

        self.init(
            bg: content.bg,
            direction: content.direction,
            change: content.change,
            iob: content.iob,
            cob: content.cob,
            eventual: content.eventual,
            glucose: Int16(clamping: glucose),
            glucoseDate: content.date,
            loopDate: content.loopDate,
            mmol: content.mmol,
            readings: series(content.readings),
            predictions: content.predictions.map {
                Predictions(
                    iob: series($0.iob, limit: predictionLimit),
                    zt: series($0.zt, limit: predictionLimit),
                    cob: series($0.cob, limit: predictionLimit),
                    uam: series($0.uam, limit: predictionLimit)
                )
            },
            lowThreshold: content.chartLowThreshold,
            highThreshold: content.chartHighThreshold,
            sentAt: sentAt,
            nextPlannedPush: nextPlannedPush
        )
    }
}
