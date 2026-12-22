import Charts
import SwiftUI

/// What differs between the places that draw `GlucoseChartView`; each target defines its own presets.
struct GlucoseChartStyle {
    struct Palette {
        var low: Color
        var high: Color
        var inRange: Color
        var readingLine: Color
        var iob: Color
        var zt: Color
        var cob: Color
        var uam: Color
        var inRangeBand: AnyShapeStyle
        var gridLine: AnyShapeStyle
    }

    enum XDomain {
        /// first reading to the last reading or prediction
        case data
        /// first reading to the last reading or prediction, but at least `minimumAhead` past now
        case extendsPastNow(minimumAhead: TimeInterval)
        /// a fixed window around now, so the now marker keeps its x position
        case anchoredToNow(before: TimeInterval, after: TimeInterval)
    }

    struct Rule {
        var style: AnyShapeStyle
        var stroke: StrokeStyle
    }

    struct AxisLabel {
        var color: Color
        var font: Font
    }

    /// How boluses and temp basals are drawn: boluses as triangles near the top, temp basals as a strip along the
    /// bottom whose height follows the rate.
    struct TreatmentMarks {
        var bolus: Color
        var automaticBolus: Color
        /// point size of a manual bolus's triangle; an automatic one's is two thirds of it
        var bolusSize: CGFloat
        var basal: Color
        /// the strip's height at the highest rate shown, as a share of the y range
        var basalHeight: Double
    }

    var palette: Palette
    var xDomain: XDomain
    var showsAxisLabels: Bool
    /// points per prediction series; nil draws all
    var predictionLimit: Int?
    var drawsReadingLine: Bool
    var readingSymbolSize: CGFloat
    var inRangeReadingOpacity: Double
    var outOfRangeReadingOpacity: Double
    var predictionSymbolSize: CGFloat
    var predictionOpacity: Double
    var nowMarker: Rule?
    /// at the newest reading
    var readingMarker: Rule?
    /// band and markers behind the data instead of over it
    var marksBehindData: Bool
    /// non-positive thresholds become 70/180 mg/dL
    var defaultsUnsetThresholds: Bool
    /// nil keeps the system's secondary caption labels
    var axisLabel: AxisLabel?
    /// nil draws no treatments
    var treatmentMarks: TreatmentMarks?
}

struct GlucoseChartView: View {
    let snapshot: ComplicationSnapshot
    let now: Date
    let style: GlucoseChartStyle
    /// drawn with `style.treatmentMarks`
    var treatments: GlucoseChartTreatments?

    var body: some View {
        let conversionConstant: Double = (snapshot.mmol ? 0.0555 : 1)

        let predictions = style.predictionLimit.map { limitedPredictions(snapshot.predictions, to: $0) }
            ?? snapshot.predictions

        // Prediction data
        let iob: [Int16] = predictions?.iob?.values ?? []
        let cob: [Int16] = predictions?.cob?.values ?? []
        let zt: [Int16] = predictions?.zt?.values ?? []
        let uam: [Int16] = predictions?.uam?.values ?? []

        // Prepare for domain range
        let lowThreshold = Double(threshold(snapshot.lowThreshold, fallback: 70)) * conversionConstant
        let highThreshold = Double(threshold(snapshot.highThreshold, fallback: 180)) * conversionConstant

        // Min/max BG values
        let minValue = snapshot.readings?.values.min().map({ Double($0) * conversionConstant })
        let maxValue = snapshot.readings?.values.max().map({ Double($0) * conversionConstant })

        // Green AreaMark low/high
        let yStart = lowThreshold
        let yEnd = highThreshold
        let xStart = snapshot.readings?.dates.min()
        let xEnd = maxOptional(
            predictions?.iob?.dates.max(),
            predictions?.cob?.dates.max(),
            predictions?.zt?.dates.max(),
            predictions?.uam?.dates.max(),
            snapshot.readings?.dates.max()
        )

        // Min/max Prediction values
        let maxPrediction = maxOptional(
            iob.max(), cob.max(), zt.max(), uam.max()
        ).map({ Double($0) * conversionConstant })

        let minPrediction = minOptional(
            iob.max(), cob.max(), zt.max(), uam.max()
        ).map({ Double($0) * conversionConstant })

        // Dymamic scaling and avoiding any fatal crashes due to out of bounds errors. Never higher than 400 mg/dl
        let yDomainMin = minOptional1(
            lowThreshold * 0.9,
            minValue.map({ $0 * 0.9 }),
            minPrediction
        )
        let yDomainMax = maxOptional1(
            highThreshold * 1.1,
            maxValue.map({ $0 * 1.1 }),
            maxPrediction
        )
        let yDomain = (
            max(yDomainMin, 0) ... min(yDomainMax, 400 * conversionConstant)
        )

        let glucoseFormatter: FloatingPointFormatStyle<Double> =
            snapshot.mmol ?
            .number.precision(.fractionLength(1)).locale(Locale(identifier: "en_US")) :
            .number.precision(.fractionLength(0))

        let readingsSymbolSize = style.readingSymbolSize

        let bgOpacity: Double = 0.7
        let predictionsOpacity = style.predictionOpacity
        let predictionsSymbolSize = style.predictionSymbolSize

        let bgPoints = snapshot.readings.map({
            makePoints($0.dates, $0.values, conversion: conversionConstant)
        })
        let iobPoints = predictions?.iob.map({ makePoints($0.dates, $0.values, conversion: conversionConstant) })
        let ztPoints = predictions?.zt.map({ makePoints($0.dates, $0.values, conversion: conversionConstant) })
        let cobPoints = predictions?.cob.map({ makePoints($0.dates, $0.values, conversion: conversionConstant) })
        let uamPoints = predictions?.uam.map({ makePoints($0.dates, $0.values, conversion: conversionConstant) })

        let layout = xLayout(xStart: xStart, xEnd: xEnd)
        let lastReading = snapshot.readings?.dates.max()
        let palette = style.palette

        return Chart {
            if style.marksBehindData {
                inRangeBand(layout.band, yStart: yStart, yEnd: yEnd)
                rules(lastReading: lastReading)
            }

            if let marks = style.treatmentMarks, let treatments {
                treatmentMarks(
                    treatments,
                    marks: marks,
                    yDomain: yDomain,
                    xStart: layout.domain?.lowerBound ?? xStart,
                    xEnd: layout.domain?.upperBound ?? xEnd
                )
            }

            if let bg = bgPoints {
                ForEach(bg, id: \.date) {
                    if $0.value < lowThreshold {
                        PointMark(
                            x: .value("Time", $0.date),
                            y: .value("GlucoseLow", $0.value)
                        )
                        .symbolSize(readingsSymbolSize)
                        .foregroundStyle(palette.low)
                        .opacity(style.outOfRangeReadingOpacity)
                    } else if $0.value > highThreshold {
                        PointMark(
                            x: .value("Time", $0.date),
                            y: .value("GlucoseHigh", $0.value)
                        )
                        .symbolSize(readingsSymbolSize)
                        .foregroundStyle(palette.high)
                        .opacity(style.outOfRangeReadingOpacity)
                    } else {
                        PointMark(
                            x: .value("Time", $0.date),
                            y: .value("Glucose", $0.value)
                        )
                        .symbolSize(readingsSymbolSize)
                        .foregroundStyle(palette.inRange)
                        .opacity(style.inRangeReadingOpacity)
                    }
                    if style.drawsReadingLine {
                        LineMark(
                            x: .value("Time", $0.date),
                            y: .value("Glucose", $0.value)
                        )
                        .foregroundStyle(palette.readingLine)
                        .opacity(bgOpacity)
                        .lineStyle(StrokeStyle(lineWidth: 1.0))
                    }
                }
            }

            if let iob = iobPoints {
                ForEach(iob, id: \.date) { point in
                    PointMark(
                        x: .value("Time", point.date),
                        y: .value("IOB", point.value)
                    )
                    .symbolSize(predictionsSymbolSize)
                    .opacity(predictionsOpacity)
                    .foregroundStyle(palette.iob)
                }
            }

            if let zt = ztPoints {
                ForEach(zt, id: \.date) { point in
                    PointMark(
                        x: .value("Time", point.date),
                        y: .value("ZT", point.value)
                    )
                    .symbolSize(predictionsSymbolSize)
                    .opacity(predictionsOpacity)
                    .foregroundStyle(palette.zt)
                }
            }

            if let cob = cobPoints {
                ForEach(cob, id: \.date) { point in
                    PointMark(
                        x: .value("Time", point.date),
                        y: .value("COB", point.value)
                    )
                    .symbolSize(predictionsSymbolSize)
                    .opacity(predictionsOpacity)
                    .foregroundStyle(palette.cob)
                }
            }

            if let uam = uamPoints {
                ForEach(uam, id: \.date) { point in
                    PointMark(
                        x: .value("Time", point.date),
                        y: .value("UAM", point.value)
                    )
                    .symbolSize(predictionsSymbolSize)
                    .opacity(predictionsOpacity)
                    .foregroundStyle(palette.uam)
                }
            }

            if !style.marksBehindData {
                rules(lastReading: lastReading)
                inRangeBand(layout.band, yStart: yStart, yEnd: yEnd)
            }
        }
        .chartYScale(domain: yDomain)
        .chartXAxis {
            AxisMarks(position: .bottom, values: .stride(by: .hour, count: 1)) { _ in
                AxisGridLine().foregroundStyle(palette.gridLine)
                if style.showsAxisLabels {
                    if let axisLabel = style.axisLabel {
                        AxisValueLabel(format: .dateTime.hour())
                            .foregroundStyle(axisLabel.color)
                            .font(axisLabel.font)
                    } else {
                        AxisValueLabel(format: .dateTime.hour())
                            .foregroundStyle(.secondary)
                            .font(.caption)
                    }
                }
            }
        }
        .chartYAxis {
            if style.showsAxisLabels, let minValue, let maxValue {
                AxisMarks(
                    position: .leading,
                    values: abs(maxValue - minValue) < 0.8 ? [
                        (maxValue + minValue) / 2
                    ] : [
                        minValue,
                        maxValue
                    ]
                ) { _ in
                    if let axisLabel = style.axisLabel {
                        AxisValueLabel(format: glucoseFormatter, horizontalSpacing: 6)
                            .foregroundStyle(axisLabel.color)
                            .font(axisLabel.font)
                    } else {
                        AxisValueLabel(format: glucoseFormatter, horizontalSpacing: 10)
                            .foregroundStyle(.secondary)
                            .font(.caption)
                    }
                }
            }
        }
        .applyingChartXScale(domain: layout.domain)
    }

    @ChartContentBuilder private func inRangeBand(
        _ band: (start: Date, end: Date)?,
        yStart: Double,
        yEnd: Double
    ) -> some ChartContent {
        if let band {
            RectangleMark(
                xStart: .value("Start", band.start),
                xEnd: .value("End", band.end),
                yStart: .value("Bottom", yStart),
                yEnd: .value("Top", yEnd)
            )
            .foregroundStyle(style.palette.inRangeBand)
        }
    }

    /// Within the x domain, temp basals cut at its start; behind the readings.
    @ChartContentBuilder private func treatmentMarks(
        _ treatments: GlucoseChartTreatments,
        marks: GlucoseChartStyle.TreatmentMarks,
        yDomain: ClosedRange<Double>,
        xStart: Date?,
        xEnd: Date?
    ) -> some ChartContent {
        let start = xStart ?? .distantPast
        let end = xEnd ?? .distantFuture
        let span = yDomain.upperBound - yDomain.lowerBound
        let basals = treatments.tempBasals.filter { $0.end > start && $0.start < end }
        let maxRate = max(basals.map(\.rate).max() ?? 0, 0.1)
        let fullHeight = span * marks.basalHeight
        ForEach(basals.indices, id: \.self) { index in
            let basal = basals[index]
            // a zero temp as a thin line, so it stays visible
            let height = basal.rate > 0 ? max(fullHeight * basal.rate / maxRate, span * 0.01) : span * 0.006
            RectangleMark(
                xStart: .value("Start", max(basal.start, start)),
                xEnd: .value("End", min(basal.end, end)),
                yStart: .value("Basal", yDomain.lowerBound),
                yEnd: .value("Basal", yDomain.lowerBound + height)
            )
            .foregroundStyle(marks.basal.opacity(basal.rate > 0 ? 0.55 : 0.35))
        }
        let boluses = treatments.boluses.filter { $0.date >= start && $0.date <= end }
        let bolusY = yDomain.upperBound - span * 0.06
        ForEach(boluses.indices, id: \.self) { index in
            let bolus = boluses[index]
            PointMark(x: .value("Time", bolus.date), y: .value("Bolus", bolusY))
                .symbol {
                    Image(systemName: "arrowtriangle.down.fill")
                        .font(.system(size: bolus.isAutomatic ? marks.bolusSize * 2 / 3 : marks.bolusSize))
                        .foregroundStyle(bolus.isAutomatic ? marks.automaticBolus : marks.bolus)
                }
        }
    }

    @ChartContentBuilder private func rules(lastReading: Date?) -> some ChartContent {
        if let rule = style.readingMarker, let lastReading {
            RuleMark(x: .value("Reading", lastReading))
                .foregroundStyle(rule.style)
                .lineStyle(rule.stroke)
        }
        if let rule = style.nowMarker {
            RuleMark(x: .value("Now", now))
                .foregroundStyle(rule.style)
                .lineStyle(rule.stroke)
        }
    }

    /// The in-range band's x extent and the chart's x domain (nil leaves the domain to the data).
    private func xLayout(xStart: Date?, xEnd: Date?) -> (band: (start: Date, end: Date)?, domain: ClosedRange<Date>?) {
        switch style.xDomain {
        case .data:
            guard let xStart, let xEnd else { return (nil, nil) }
            return ((xStart, xEnd), nil)
        case let .extendsPastNow(minimumAhead):
            let xScaleEnd = max(xEnd ?? now, now.addingTimeInterval(minimumAhead))
            guard let xStart else { return (nil, nil) }
            return (xEnd != nil ? (xStart, xScaleEnd) : nil, xStart ... xScaleEnd)
        case let .anchoredToNow(before, after):
            let start = now.addingTimeInterval(-before)
            let end = now.addingTimeInterval(after)
            return ((start, end), start ... end)
        }
    }

    private func threshold(_ value: Int16, fallback: Int16) -> Int16 {
        style.defaultsUnsetThresholds && value <= 0 ? fallback : value
    }

    private func limitedPredictions(
        _ predictions: ComplicationSnapshot.Predictions?,
        to count: Int
    ) -> ComplicationSnapshot.Predictions? {
        guard let predictions else { return nil }
        func limit(_ series: ComplicationSnapshot.Series?) -> ComplicationSnapshot.Series? {
            guard let series else { return nil }
            return .init(dates: Array(series.dates.prefix(count)), values: Array(series.values.prefix(count)))
        }
        return .init(
            iob: limit(predictions.iob),
            zt: limit(predictions.zt),
            cob: limit(predictions.cob),
            uam: limit(predictions.uam)
        )
    }

    private func maxOptional<T: Comparable>(_ values: T?...) -> T? {
        values.compactMap { $0 }.max()
    }

    private func minOptional<T: Comparable>(_ values: T?...) -> T? {
        values.compactMap { $0 }.min()
    }

    private func maxOptional1<T: Comparable>(_ first: T, _ values: T?...) -> T {
        values.compactMap { $0 }.max().map { max($0, first) } ?? first
    }

    private func minOptional1<T: Comparable>(_ first: T, _ values: T?...) -> T {
        values.compactMap { $0 }.min().map { min($0, first) } ?? first
    }

    private func displayValues(_ values: [Int16], conversion: Double) -> [Double] {
        values.map { Double($0) * conversion }
    }

    private func makePoints(_ dates: [Date], _ values: [Int16], conversion: Double) -> [(date: Date, value: Double)] {
        zip(dates, displayValues(values, conversion: conversion)).map { ($0, $1) }
    }
}

private extension View {
    @ViewBuilder func applyingChartXScale(domain: ClosedRange<Date>?) -> some View {
        if let domain {
            chartXScale(domain: domain)
        } else {
            self
        }
    }
}
