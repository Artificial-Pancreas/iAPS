import BoostIAPS
import Foundation
import SwiftDate
import SwiftUI

/// A y-axis tick of the insulin activity chart.
struct ActivityTick: Identifiable {
    let unitsPerHour: Decimal
    let y: CGFloat

    var id: Decimal { unitsPerHour }
}

struct CalculatedGeometries {
    let fullSize: CGSize

    let glucoseDots: [(rect: CGRect, glucose: Int?)]
    /// the Statistics bands the glucose dots and peak labels are coloured by, built once per data change
    let glucoseBands: StatsBands
    let activityDots: [CGPoint]
    let activityZeroPointY: CGFloat?
    let cobDots: [(CGPoint, IOBData)]
    let cobZeroPointY: CGFloat?
    let manualGlucoseDots: [CGRect]
    let announcementDots: [AnnouncementDot]
    let loopEventDots: [LoopEventDot]
    let loopEventBars: [LoopEventBar]
    let manualGlucoseDotsCenter: [CGRect]
    let unSmoothedGlucoseDots: [CGRect]
    let predictionDotsIOB: [CGRect]
    let predictionDotsCOB: [CGRect]
    let predictionDotsZT: [CGRect]
    let predictionDotsUAM: [CGRect]
    let bolusDots: [DotInfo]
    let bolusPath: Path
    /// the outline of the SMBs Boost's meal engine gave
    let boostMealBolusPath: Path
    /// Boost's band above the hour labels, one path per kind in drawing order; empty unless Boost doses
    let boostRibbon: [(kind: BoostChartTimeline.Kind, path: Path)]
    /// under the glucose area and the sub-chart: the hour labels' row, and Boost's band row while Boost doses
    let chartBottomPadding: CGFloat
    let tempBasalPath: Path
    let regularBasalPath: Path
    let tempTargetsPath: Path
    let overridesPath: Path
    let suspensionsPath: Path
    let carbsDots: [DotInfo]
    let carbsPath: Path
    let fpuDots: [DotInfo]
    let fpuPath: Path
    /// labelled y-axis ticks of the insulin activity chart, values in U/hr
    let activityTicks: [ActivityTick]
    /// y-axis grid lines of the insulin activity chart, values in U/hr
    let activityGridLines: [ActivityTick]
    let horizontalGrid: [(CGFloat, Int)]
    let glucoseLabels: [(CGFloat, Int)]
    let lowThresholdLine: (CGFloat, Int)?
    let highThresholdLine: (CGFloat, Int)?
    let glucosePeaks: [GlucosePeak]

    let firstHourDate: Date
    let oneSecondWidth: CGFloat
    let additionalWidth: CGFloat
    let fullGlucoseWidth: CGFloat
    let firstHourPosition: CGFloat
    let currentTimeX: CGFloat

    let bolusFont: Font
    let peaksFont: Font
}

extension CalculatedGeometries {
    static func make(fullSize: CGSize, data: ChartModel) -> CalculatedGeometries {
        GeometriesBuilder(fullSize: fullSize, data: data).make()
    }
}

private final class GeometriesBuilder {
    private static let bolusFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumIntegerDigits = 0
        formatter.maximumFractionDigits = 2
        formatter.decimalSeparator = "."
        return formatter
    }()

    private static let carbsFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 0
        return formatter
    }()

    private static let dotGlucoseFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 1
        formatter.decimalSeparator = "."
        return formatter
    }()

    private static let mmolDotGlucoseFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 1
        formatter.minimumFractionDigits = 1
        formatter.decimalSeparator = "."
        return formatter
    }()

    // simple constants - initialized in the constructor
    private let fullSize: CGSize
    private let data: ChartModel
    private let glucose: [BloodGlucose]
    /// only drawn while smoothing is on
    private let rawGlucose: [BloodGlucose]
    private let boluses: [PumpHistoryEvent]
    private let realCarbs: [CarbsEntry]
    private let fpus: [CarbsEntry]
    private let boostTimeline: BoostChartTimeline?
    /// `CalculatedGeometries.chartBottomPadding`
    private let bottomPadding: CGFloat

    private let lookupGlucoseDots: [(date: Date, glucose: Int)]

    private let firstHourDate: Date
    private let oneSecondWidth: CGFloat
    private let fullGlucoseWidth: CGFloat

    private let glucoseMinValue: Int
    private let glucoseMaxValue: Int

    /// U/min (as the activity values themselves)
    private let activityChartMin: Double
    /// U/min (as the activity values themselves)
    private let activityChartMax: Double

    private let cobChartMin: Double
    private let cobChartMax: Double

    private let bolusFont: Font
    private let bolusUIFont: UIFont

    private let peaksFont: Font
    private let peaksUIFont: UIFont

    private var cachedMaxBasalRate: Decimal?

    init(fullSize: CGSize, data: ChartModel) {
        self.fullSize = fullSize
        self.data = data

        // these need to be sorted by date ascending (for the incremental matching against glucose values)
        glucose = data.glucose.sorted {
            $0.dateString < $1.dateString
        }
        rawGlucose = data.rawGlucose.sorted {
            $0.dateString < $1.dateString
        }
        boluses = data.boluses.sorted {
            $0.timestamp < $1.timestamp
        }
        realCarbs = data.carbs
            .filter { !($0.isFPU ?? false) }
            .sorted {
                ($0.actualDate ?? .distantPast) < ($1.actualDate ?? .distantPast)
            }
        fpus = data.carbs
            .filter { $0.isFPU ?? false }
            .sorted {
                ($0.actualDate ?? .distantPast) < ($1.actualDate ?? .distantPast)
            }
        boostTimeline = data.boostTimeline
        bottomPadding = ChartConfig.bottomPadding + (data.boostTimeline == nil ? 0 : BoostChartTimeline.bottomReserve)

        let cobPredictions = data.suggestion?.predictions?.cob ?? [] // [Int]
        let iobPredictions = data.suggestion?.predictions?.iob ?? []
        let ztPredictions = data.suggestion?.predictions?.zt ?? []
        let uamPredictions = data.suggestion?.predictions?.uam ?? []

        // Start with measured glucose points
        var tmpLookupGlucoseDots: [(date: Date, glucose: Int)] =
            glucose.map { g in
                (date: g.dateString, glucose: g.glucose)
            }

        // Append predicted points after the latest glucose:
        // For each 5-minute prediction step (skip index 0), choose the smallest
        // available predicted glucose across COB/IOB/ZT/UAM and append it.
        if let deliveredAt = data.suggestion?.deliverAt, !data.hidePredictions {
            let maxCount = max(cobPredictions.count, iobPredictions.count, ztPredictions.count, uamPredictions.count)
            if maxCount > 1 {
                for index in 1 ..< maxCount {
                    var candidates: [Int] = []
                    if index < cobPredictions.count { candidates.append(cobPredictions[index]) }
                    if index < iobPredictions.count { candidates.append(iobPredictions[index]) }
                    if index < ztPredictions.count { candidates.append(ztPredictions[index]) }
                    if index < uamPredictions.count { candidates.append(uamPredictions[index]) }

                    if let minValue = candidates.min() {
                        let time = deliveredAt.addingTimeInterval(TimeInterval.minutes(5) * Double(index))
                        tmpLookupGlucoseDots.append((date: time, glucose: minValue))
                    }
                }
            }
        }

        lookupGlucoseDots = tmpLookupGlucoseDots

        firstHourDate = GeometriesBuilder.calculateFirstHourDate()
        oneSecondWidth = GeometriesBuilder.calculateOneSecondStep(fullSize, data)
        fullGlucoseWidth = GeometriesBuilder.calculateFullGlucoseWidth(fullSize, data)

        let (glucoseMinValue, glucoseMaxValue) = data.glucoseMinMaxYValues()
        self.glucoseMinValue = glucoseMinValue
        self.glucoseMaxValue = glucoseMaxValue

        let (activityChartMin, activityChartMax) = GeometriesBuilder.calculateActivityChartMinMax(data)
        self.activityChartMin = activityChartMin
        self.activityChartMax = activityChartMax

        let (cobChartMin, cobChartMax) = data.cobChartMinMax()
        self.cobChartMin = cobChartMin
        self.cobChartMax = cobChartMax

        let (bolusFont, bolusUIFont) = GeometriesBuilder.getBolusFont(data)
        let (peaksFont, peaksUIFont) = GeometriesBuilder.getPeaksFont(data)

        self.bolusFont = bolusFont
        self.bolusUIFont = bolusUIFont
        self.peaksFont = peaksFont
        self.peaksUIFont = peaksUIFont
    }

    func make() -> CalculatedGeometries {
        let additionalWidth = calculateAdditionalWidth()
        let firstHourPosition = calculateFirstHourPosition()

        let currentTimeX = timeToXCoordinate(Date.now.timeIntervalSince1970)

        let activityZeroPointY = activityToCoordinate(date: Date(), activity: 0).y // only y-coordinate matters

        let activityTicks = calculateActivityTicks()
        let activityGridLines = calculateActivityGridLines()

        let predictionDotsIOB = calculatePredictionDots(type: .iob)
        let predictionDotsCOB = calculatePredictionDots(type: .cob)
        let predictionDotsZT = calculatePredictionDots(type: .zt)
        let predictionDotsUAM = calculatePredictionDots(type: .uam)

//        let glucoseYRange = getGlucoseYRange()

        let glucoseDots = calculateGlucoseDots()

        let activityDots = calculateActivityDots()

        let cobDots = calculateCobDots(activityZeroPointY: activityZeroPointY)
        let cobZeroPointY = cobToCoordinate(date: Date(), cob: 0, activityZeroPointY: activityZeroPointY)
            .y // only y-coordinate matters

        let manualGlucoseDots = calculateManualGlucoseDots()

        let manualGlucoseDotsCenter = calculateManualGlucoseDotsCenter()

        let announcementDots = calculateAnnouncementDots()
//        let announcementPath = makeAnnouncementPath(announcementDots: announcementDots)

        let (loopEventDots, loopEventBars): ([LoopEventDot], [LoopEventBar]) = data.loopEventsPlacement == .hidden ?
            ([], []) :
            calculateLoopEventDots()

        let unSmoothedGlucoseDots = calculateUnSmoothedGlucoseDots()

        let bolusDots = calculateBolusDots()
        let bolusPath = data.useInsulinBars ? insulinBarsPath(bolusDots) : insulinCirclesPath(bolusDots)
        let boostMealBolusDots = bolusDots.filter(\.boostMeal)
        let boostMealBolusPath = data.useInsulinBars ?
            insulinBarsPath(boostMealBolusDots) : insulinCirclesPath(boostMealBolusDots)
        let boostRibbon = calculateBoostRibbon()

        let carbsDots = calculateCarbsDots()
        let carbsPath = data.useCarbBars ? carbsBarsPath(carbsDots) : carbsCirclesPath(carbsDots)

        let fpuDots = calculateFPUsDots()
        let fpuPath = data.useCarbBars ? carbsBarsPath(fpuDots) : carbsCirclesPath(fpuDots)

        let tempTargetsPath = calculateTempTargetsRects()

        let overridesPath = calculateOverridesRects(additionalWidth: additionalWidth)

        let (tempBasalPath, regularBasalPath) = calculateBasalPoints()

        let suspensionsPath = calculateSuspensions(additionalWidth: additionalWidth)

        let glucoseBands = StatsBands(low: data.lowGlucose, high: data.highGlucose, units: data.units)
        let (horizontalGrid, lowThresholdLine, highThresholdLine, glucoseLabels) = calculateHorizontalLines(glucoseBands)

        let glucosePeaks = data.chartGlucosePeaks ?
            measure("calculateGlucosePeaks") {
                calculateGlucosePeaks(
                    bolusDots: bolusDots, carbsDots: carbsDots, fpuDots: fpuDots, glucoseDots: glucoseDots,
                    manualGlucoseDots: manualGlucoseDots,
                    unSmoothedGlucoseDots: unSmoothedGlucoseDots
                )
            } :
            []

        return CalculatedGeometries(
            fullSize: fullSize,

            glucoseDots: glucoseDots,
            glucoseBands: glucoseBands,
            activityDots: activityDots,
            activityZeroPointY: activityZeroPointY,
            cobDots: cobDots,
            cobZeroPointY: cobZeroPointY,
            manualGlucoseDots: manualGlucoseDots,
            announcementDots: announcementDots,
            loopEventDots: loopEventDots,
            loopEventBars: loopEventBars,
            manualGlucoseDotsCenter: manualGlucoseDotsCenter,
            unSmoothedGlucoseDots: unSmoothedGlucoseDots,
            predictionDotsIOB: predictionDotsIOB,
            predictionDotsCOB: predictionDotsCOB,
            predictionDotsZT: predictionDotsZT,
            predictionDotsUAM: predictionDotsUAM,
            bolusDots: bolusDots,
            bolusPath: bolusPath,
            boostMealBolusPath: boostMealBolusPath,
            boostRibbon: boostRibbon,
            chartBottomPadding: bottomPadding,
            tempBasalPath: tempBasalPath,
            regularBasalPath: regularBasalPath,
            tempTargetsPath: tempTargetsPath,
            overridesPath: overridesPath,
            suspensionsPath: suspensionsPath,
            carbsDots: carbsDots,
            carbsPath: carbsPath,
            fpuDots: fpuDots,
            fpuPath: fpuPath,
            activityTicks: activityTicks,
            activityGridLines: activityGridLines,
            horizontalGrid: horizontalGrid,
            glucoseLabels: glucoseLabels,
            lowThresholdLine: lowThresholdLine,
            highThresholdLine: highThresholdLine,
            glucosePeaks: glucosePeaks,

            firstHourDate: firstHourDate,
            oneSecondWidth: oneSecondWidth,
            additionalWidth: additionalWidth,
            fullGlucoseWidth: fullGlucoseWidth,
            firstHourPosition: firstHourPosition,
            currentTimeX: currentTimeX,

            bolusFont: bolusFont,
            peaksFont: peaksFont
        )
    }

    private func roundGlucoseToNearestNiceValue(_ value: Int) -> Int {
        if data.units == .mgdL {
            return Int((Double(value) / 50.0).rounded() * 50.0)
        } else {
            // Convert to mmol/L
            let mmol = Decimal(value) * GlucoseUnits.exchangeRate
            let roundedMmol = mmol.rounded(to: 0)
            // Convert back to mg/dL
            let roundedMgdl = roundedMmol / GlucoseUnits.exchangeRate
            return Int(NSDecimalNumber(decimal: roundedMgdl).doubleValue.rounded())
        }
    }

    private func glucoseLines(from: Int, through: Int) -> StrideThrough<Int> {
        let step: Int =
            data.units == .mgdL ?
            Int(NSDecimalNumber(decimal: 3.0 / GlucoseUnits.exchangeRate).doubleValue) // 3 mmol/L
            : 50 // 50 mg/dl

        return stride(from: from + step, through: through - step, by: step)
    }

    /// The threshold lines and the in-range fill are at the bands' edges, the dots' rule: a dot on a line is in range.
    private func calculateHorizontalLines(
        _ bands: StatsBands
    ) -> ([(CGFloat, Int)], (CGFloat, Int), (CGFloat, Int), [(CGFloat, Int)]) {
        var lines: [(CGFloat, Int)] = []
        var labels: [(CGFloat, Int)] = []

        let highGlucoseInt = bands.high
        let lowGlucoseInt = bands.low

        let lowLine = (glucoseToYCoordinate(lowGlucoseInt), lowGlucoseInt)
        let highLine = (glucoseToYCoordinate(highGlucoseInt), highGlucoseInt)

        guard data.displayYgridLines || data.thresholdLines || data.inRangeAreaFill else {
            return (lines, lowLine, highLine, labels)
        }

        func addLineAndLabel(_ glucose: Int) {
            let y = glucoseToYCoordinate(glucose)
            lines.append((y, glucose))
            labels.append((y, glucose))
        }
        func addLabel(_ glucose: Int) {
            labels.append((glucoseToYCoordinate(glucose), glucose))
        }

        if data.displayYgridLines,
           let glucoseMin = glucose.compactMap(\.glucose).min(),
           let glucoseMax = glucose.compactMap(\.glucose).max()
        {
            if glucoseMin < lowGlucoseInt {
                addLineAndLabel(lowGlucoseInt)
                if glucoseMin < lowGlucoseInt - 18 {
                    addLineAndLabel(glucoseMin)
                }
            } else {
                addLineAndLabel(glucoseMin)
            }

            if glucoseMax > highGlucoseInt {
                addLineAndLabel(highGlucoseInt)
                if glucoseMax > highGlucoseInt + 18 {
                    addLineAndLabel(glucoseMax)
                    for g in glucoseLines(from: highGlucoseInt, through: glucoseMax) {
                        let nice = roundGlucoseToNearestNiceValue(g)
                        addLineAndLabel(nice)
                    }
                }
            } else {
                addLineAndLabel(glucoseMax)
            }
        } else {
            addLabel(lowGlucoseInt)
            addLabel(highGlucoseInt)
        }

        return (lines, lowLine, highLine, labels)
    }

    private func calculateGlucosePeaks(
        bolusDots: [DotInfo],
        carbsDots: [DotInfo],
        fpuDots: [DotInfo],
        glucoseDots: [(rect: CGRect, glucose: Int?)],
        manualGlucoseDots: [CGRect],
        unSmoothedGlucoseDots: [CGRect],
    ) -> [GlucosePeak] {
        let peaks = PeakPicker.pick(data: glucose, windowHours: Double(data.screenHours) / 2.5)

        var peakObstacles: [CGRect] =
            bolusDots.map(\.rect) +
            bolusDots.compactMap(\.textRect) +
            carbsDots.map(\.rect) +
            carbsDots.compactMap(\.textRect) +
            fpuDots.map(\.rect)

        var peakObstaclesWithBG: [CGRect] =
            bolusDots.map(\.rect) +
            bolusDots.compactMap(\.textRect) +
            carbsDots.map(\.rect) +
            carbsDots.compactMap(\.textRect) +
            glucoseDots.map(\.rect) +
            manualGlucoseDots +
            unSmoothedGlucoseDots

        // obstacles must be sorted for the placement algorithm
        peakObstacles.sort { $0.minX < $1.minX }
        peakObstaclesWithBG.sort { $0.minX < $1.minX }

        let formatter = data.units == .mmolL ? GeometriesBuilder.mmolDotGlucoseFormatter : GeometriesBuilder.dotGlucoseFormatter

        let peakHorizontalPadding = ChartConfig.peakHorizontalPadding
        let peakVerticalPadding = ChartConfig.peakVerticalPadding
        let peakMargin = ChartConfig.peakMargin

        return peaks.compactMap { peak -> GlucosePeak? in
            let glucose = peak.bg.glucose
            guard glucose != 0 else { return nil }
            let point = glucoseToCoordinate(peak.bg)

            let value = Double(glucose) *
                (data.units == .mmolL ? Double(GlucoseUnits.exchangeRate) : 1)

            guard let string = formatter.string(from: value as NSNumber) else { return nil }
            var textSize = textSize(text: string, font: peaksUIFont)
            textSize.width += peakHorizontalPadding * 2 + peakMargin * 2
            textSize.height += peakVerticalPadding * 2 + peakMargin * 2

            let placedRect = switch peak.type {
            case .min: peakObstacles.placeLabelCenter(
                    desiredRect: CGRect(
                        origin: CGPoint(
                            x: point.x - textSize.width / 2,
                            y: point.y - textSize.height / 2 + 18
                        ),
                        size: textSize
                    ),
                    verticalSide: .below,
                    maxDistance: 80.0
                )
            case .max: peakObstacles.placeLabelCenter(
                    desiredRect: CGRect(
                        origin: CGPoint(
                            x: point.x - textSize.width / 2,
                            y: point.y - textSize.height / 2 - 18
                        ),
                        size: textSize
                    ),
                    verticalSide: .above,
                    maxDistance: 80.0
                )
            case .none: peakObstaclesWithBG.placeLabelCenter(
                    desiredRect: CGRect(
                        origin: CGPoint(
                            x: point.x - textSize.width / 2,
                            y: point.y - textSize.height / 2
                        ),
                        size: textSize
                    ),
                    verticalSide: .both,
                    maxDistance: 80.0
                )
            }

            guard let placedRect else { return nil }

            return GlucosePeak(
                xStart: point.x,
                yStart: point.y,
                glucose: glucose,
                text: string,
                textRect: placedRect,
                type: .max
            )
        }
    }

    private func calculateActivityDots() -> [CGPoint] {
        data.activity.map { value -> CGPoint in
            activityToCoordinate(date: value.time, activity: value.activity)
        }
    }

    private func calculateCobDots(
        activityZeroPointY: CGFloat
    ) -> [(CGPoint, IOBData)] {
        data.cob.map { value -> (CGPoint, IOBData) in
            (cobToCoordinate(date: value.date, cob: value.cob, activityZeroPointY: activityZeroPointY), value)
        }
    }

    private func calculateGlucoseDots() -> [(rect: CGRect, glucose: Int?)] {
        let size = glucoseDotSize
        let dots = glucose.map { value -> (CGRect, Int?) in
            let position = glucoseToCoordinate(value)
            return (
                CGRect(x: position.x - size / 2, y: position.y - size / 2, width: size, height: size),
                value.glucose
            )
        }
        return dots
    }

    private func calculateManualGlucoseDots() -> [CGRect] {
        data.isManual.map { value -> CGRect in
            let position = glucoseToCoordinate(value)
            return CGRect(x: position.x - 6, y: position.y - 6, width: 14, height: 14)
        }
    }

    private func calculateManualGlucoseDotsCenter() -> [CGRect] {
        data.isManual.map { value -> CGRect in
            let position = glucoseToCoordinate(value)
            return CGRect(x: position.x - 4, y: position.y - 4, width: 10, height: 10)
        }
    }

    private func calculateAnnouncementDots() -> [AnnouncementDot] {
        let dots = data.announcement.map { value -> AnnouncementDot in
            let center = timeToInterpolatedPoint(value.createdAt.timeIntervalSince1970)
            let size = ChartConfig.announcementSize * ChartConfig.announcementScale
            let rect = CGRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size)
            let note = value.notes
            return AnnouncementDot(rect: rect, value: 10, note: note)
        }
        return dots
    }

    /// Loop failures / device problems are drawn as symbols in a dedicated lane.
    /// Symbols that would overlap are merged into a single one.
    /// `.top`: between the basal area and the top of the glucose area.
    /// `.bottom`: under the glucose area - in the gap above the activity/COB chart when one of them is
    /// shown, otherwise just above the bottom of the chart.
    private var loopEventsLaneY: CGFloat {
        guard data.loopEventsPlacement == .bottom else { return ChartConfig.loopEventsLaneY }

        let hasSecondaryChart = data.showInsulinActivity || data.showCobChart
        // the same bottom padding the glucose y-coordinates are built on
        let glucoseAreaBottom = fullSize.height - mainChartBottomPadding
        return hasSecondaryChart ?
            glucoseAreaBottom + ChartConfig.activityChartTopGap / 2 :
            glucoseAreaBottom - ChartConfig.loopEventsLaneHeight
    }

    private func calculateLoopEventDots() -> (dots: [LoopEventDot], bars: [LoopEventBar]) {
        let laneY = loopEventsLaneY

        func bar(from start: Date, to end: Date, type: LoopEventType) -> LoopEventBar {
            let startX = timeToXCoordinate(start.timeIntervalSince1970)
            let endX = timeToXCoordinate(end.timeIntervalSince1970)
            return LoopEventBar(
                rect: CGRect(
                    x: startX,
                    y: laneY - 1.5,
                    width: max(endX - startX, 3),
                    height: 3
                ),
                type: type
            )
        }

        let gapBars = data.loopGaps.compactMap { gap -> LoopEventBar? in
            guard gap.end.timeIntervalSince(gap.start) > .minutes(11) else { return nil }
            return bar(from: gap.start, to: gap.end, type: .skippedLoops)
        }

        // an event repeated every cycle (a suspended pump) is one bar with one symbol at its middle, as a gap is
        let (spans, singleEvents) = LoopEvent.collapsingRuns(in: data.loopEvents)
        let spanBars = spans.map { bar(from: $0.start, to: $0.end, type: $0.type) }
        // the run's events all sit at the midpoint, so they cluster into one symbol that counts them
        let spanEvents = spans.flatMap { span in
            let x = (
                timeToXCoordinate(span.start.timeIntervalSince1970) +
                    timeToXCoordinate(span.end.timeIntervalSince1970)
            ) / 2
            return span.events.map { (event: $0, x: x) }
        }

        let gapEvents = data.loopGaps.map { gap in
            (
                event: gap.loopEvent,
                x: (
                    timeToXCoordinate(gap.start.timeIntervalSince1970) +
                        timeToXCoordinate(gap.end.timeIntervalSince1970)
                ) / 2
            )
        }

        // Boost events are informational: the lowest severity, so a problem nearby wins the symbol
        let events = (singleEvents + data.boostEvents).map {
            (event: $0, x: timeToXCoordinate($0.timestamp.timeIntervalSince1970))
        }

        let allEvents = (events + gapEvents + spanEvents).sorted { $0.x < $1.x }

        var clusters: [[(event: LoopEvent, x: CGFloat)]] = []
        var lastX: CGFloat?

        for event in allEvents {
            if let lastX, event.x - lastX < ChartConfig.loopEventClusterDistance, clusters.isNotEmpty {
                clusters[clusters.count - 1].append(event)
            } else {
                clusters.append([event])
                lastX = event.x
            }
        }

        let dots = clusters.compactMap { cluster -> LoopEventDot? in
            guard let first = cluster.first else { return nil }
            // the most important event wins the symbol
            let winner = cluster.max(by: { $0.event.clusterRank < $1.event.clusterRank })?.event ?? first.event
            return LoopEventDot(
                center: CGPoint(x: first.x, y: laneY),
                type: winner.type,
                symbol: winner.symbol,
                color: winner.color,
                // newest -> oldest
                events: cluster.map(\.event).sorted { $0.timestamp > $1.timestamp }
            )
        }

        return (dots, gapBars + spanBars)
    }

    /// Boost's band in its row above the hour labels (`chartBottomPadding`).
    private func calculateBoostRibbon() -> [(kind: BoostChartTimeline.Kind, path: Path)] {
        guard let boostTimeline else { return [] }
        let now = Date()
        let bars = boostTimeline.bars(from: now.subtractingTimeInterval(.hours(24)), to: now) { date in
            self.timeToXCoordinate(date.timeIntervalSince1970)
        }
        return BoostChartTimeline.ribbonPaths(
            bars,
            top: BoostChartTimeline.bandTop(chartHeight: fullSize.height, labelRow: ChartConfig.bottomPadding)
        )
    }

    /// The meal engine gave this SMB; never a manual bolus.
    private func isBoostMealSMB(_ bolus: PumpHistoryEvent) -> Bool {
        boostTimeline?.isMealEngineSMB(at: bolus.timestamp, automatic: bolus.isSMB ?? false) ?? false
    }

    private func makeAnnouncementPath(announcementDots: [AnnouncementDot]) -> Path {
        Path { path in
            for dot in announcementDots {
                path.addEllipse(in: dot.rect)
            }
        }
    }

    private func calculateUnSmoothedGlucoseDots() -> [CGRect] {
        let size = glucoseDotSize
        return rawGlucose.map { value -> CGRect in
            let position = glucoseToCoordinate(value)
            return CGRect(x: position.x - size / 2, y: position.y - size / 2, width: size, height: size)
        }
    }

    private var glucoseDotSize: CGFloat {
        data.smallGlucoseDots ? ChartConfig.smallGlucoseSize : ChartConfig.glucoseSize
    }

    private func calculateBolusDots() -> [DotInfo] {
        data.useInsulinBars ? insulinBarEntries() : insulinCircleEntries()
    }

    private func insulinCirclesPath(_ bolusDots: [DotInfo]) -> Path {
        Path { path in
            for dot in bolusDots {
                path.addEllipse(in: dot.rect)
            }
        }
    }

    // An InsulinBarMark of sorts
    private func insulinBarsPath(_ bolusDots: [DotInfo]) -> Path {
        Path { path in
            for dot in bolusDots {
                let rect = dot.rect
                path.move(to: CGPoint(x: rect.midX, y: rect.maxY + ChartConfig.pointSizeHeight))
                path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
                path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY + ChartConfig.pointSizeHeight))
            }
        }
    }

    private func calculateCarbsDots() -> [DotInfo] {
        data.useCarbBars ? carbsBarEntries(realCarbs) : carbsCircleEntries(realCarbs)
    }

    private func carbsCirclesPath(_ dots: [DotInfo]) -> Path {
        Path { path in
            for dot in dots {
                path.addEllipse(in: dot.rect)
            }
        }
    }

    // A BarMark for Carbs
    private func carbsBarsPath(_ dots: [DotInfo]) -> Path {
        Path { path in
            for dot in dots {
                let rect = dot.rect
                path.move(to: CGPoint(x: rect.midX, y: rect.minY - ChartConfig.pointSizeHeight))
                path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.midX, y: rect.minY - ChartConfig.pointSizeHeight))
            }
        }
    }

    private func calculateFPUsDots() -> [DotInfo] {
        data.useCarbBars ? fpuBarEntries(fpus) : fpuCircleEntries(fpus)
    }

    private func calculatePredictionDots(type: PredictionType) -> [CGRect] {
        let values: [Int] = { () -> [Int] in
            switch type {
            case .iob:
                return data.suggestion?.predictions?.iob ?? []
            case .cob:
                return data.suggestion?.predictions?.cob ?? []
            case .zt:
                return data.suggestion?.predictions?.zt ?? []
            case .uam:
                return data.suggestion?.predictions?.uam ?? []
            }
        }()

        let dots = values.enumerated().map { index, value -> CGRect in
            let position = predictionToCoordinate(value, index: index)
            return CGRect(x: position.x - 1.3, y: position.y - 1.3, width: 2.6, height: 2.6)
        }

        return dots
    }

    private func calculateBasalPoints() -> (Path, Path) {
        cachedMaxBasalRate = nil
        let dayAgoTime = Date().subtractingTimeInterval(.hours(24)).timeIntervalSince1970
        let firstTempTime = (data.tempBasals.first?.timestamp ?? Date()).timeIntervalSince1970
        var lastTimeEnd = firstTempTime
        let firstRegularBasalPoints = findRegularBasalPoints(
            timeBegin: dayAgoTime,
            timeEnd: firstTempTime,
            autotuned: false
        )
        let tempBasalPoints = firstRegularBasalPoints + data.tempBasals.windows(ofCount: 2).map { chunk -> [CGPoint] in
            let chunk = Array(chunk)
            guard chunk.count == 2, chunk[0].type == .tempBasal, chunk[1].type == .tempBasalDuration else { return [] }
            let timeBegin = chunk[0].timestamp.timeIntervalSince1970
            let timeEnd = timeBegin + .minutes(chunk[1].durationMin ?? 0)
            let rateCost = ChartConfig.basalHeight / CGFloat(maxBasalRate())
            let x0 = timeToXCoordinate(timeBegin)
            let y0 = ChartConfig.basalHeight - CGFloat(chunk[0].rate ?? 0) * rateCost
            let regularPoints = findRegularBasalPoints(
                timeBegin: lastTimeEnd,
                timeEnd: timeBegin,
                autotuned: false
            )
            lastTimeEnd = timeEnd
            return regularPoints + [CGPoint(x: x0, y: y0)]
        }.flatMap { $0 }
        let tempBasalPath = Path { path in
            var yPoint: CGFloat = ChartConfig.basalHeight
            path.move(to: CGPoint(x: 0, y: yPoint))

            for point in tempBasalPoints {
                path.addLine(to: CGPoint(x: point.x, y: yPoint))
                path.addLine(to: point)
                yPoint = point.y
            }
            let lastPoint = lastBasalPoint()
            path.addLine(to: CGPoint(x: lastPoint.x, y: yPoint))
            path.addLine(to: CGPoint(x: lastPoint.x, y: ChartConfig.basalHeight))
            path.addLine(to: CGPoint(x: 0, y: ChartConfig.basalHeight))
        }
        let adjustForOptionalExtraHours = data.screenHours > 12 ? data.screenHours - 12 : 0
        let endDateTime = dayAgoTime + TimeInterval
            .hours(min(max(Int(data.screenHours - adjustForOptionalExtraHours), 12), 24)) + TimeInterval
            .hours(min(max(Int(data.screenHours - adjustForOptionalExtraHours), 12), 24))
        let autotunedBasalPoints = findRegularBasalPoints(
            timeBegin: dayAgoTime,
            timeEnd: endDateTime,
            autotuned: true
        )

        let autotunedBasalPath = Path { path in
            var yPoint: CGFloat = ChartConfig.basalHeight
            path.move(to: CGPoint(x: -50, y: yPoint))

            for point in autotunedBasalPoints {
                path.addLine(to: CGPoint(x: point.x, y: yPoint))
                path.addLine(to: point)
                yPoint = point.y
            }
            path.addLine(to: CGPoint(x: timeToXCoordinate(endDateTime), y: yPoint))
        }

        return (tempBasalPath, autotunedBasalPath)
    }

    private func calculateSuspensions(additionalWidth: CGFloat) -> Path {
        var rects = data.suspensions.windows(ofCount: 2).map { window -> CGRect? in
            let window = Array(window)
            guard window[0].type == .pumpSuspend, window[1].type == .pumpResume else { return nil }
            let x0 = self.timeToXCoordinate(window[0].timestamp.timeIntervalSince1970)
            let x1 = self.timeToXCoordinate(window[1].timestamp.timeIntervalSince1970)
            return CGRect(x: x0, y: 0, width: x1 - x0, height: ChartConfig.basalHeight * 0.7)
        }

        let firstRec = data.suspensions.first.flatMap { event -> CGRect? in
            guard event.type == .pumpResume else { return nil }
            let tbrTime = self.data.tempBasals.last { $0.timestamp < event.timestamp }
                .map { $0.timestamp.timeIntervalSince1970 + TimeInterval.minutes($0.durationMin ?? 0) } ??
                Date().subtractingTimeInterval(.hours(24)).timeIntervalSince1970

            let x0 = self.timeToXCoordinate(tbrTime)
            let x1 = self.timeToXCoordinate(event.timestamp.timeIntervalSince1970)
            return CGRect(
                x: x0,
                y: 0,
                width: x1 - x0,
                height: ChartConfig.basalHeight * 0.7
            )
        }

        let lastRec = data.suspensions.last.flatMap { event -> CGRect? in
            guard event.type == .pumpSuspend else { return nil }
            let tbrTimeX = self.data.tempBasals.first { $0.timestamp > event.timestamp }
                .map { self.timeToXCoordinate($0.timestamp.timeIntervalSince1970) }
            let x0 = self.timeToXCoordinate(event.timestamp.timeIntervalSince1970)

            let x1 = tbrTimeX ?? fullGlucoseWidth + additionalWidth

            return CGRect(x: x0, y: 0, width: x1 - x0, height: ChartConfig.basalHeight * 0.7)
        }
        rects.append(firstRec)
        rects.append(lastRec)

        return Path { path in
            path.addRects(rects.compactMap { $0 })
        }
    }

    private func maxBasalRate() -> Decimal {
        if let cached = cachedMaxBasalRate {
            return cached
        }

        let maxRegularBasalRate = max(
            data.basalProfile.map(\.rate).max() ?? data.maxBasal,
            data.autotunedBasalProfile.map(\.rate).max() ?? data.maxBasal
        )

        var maxTempBasalRate = data.tempBasals.compactMap(\.rate).max() ?? maxRegularBasalRate
        if maxTempBasalRate == 0 {
            maxTempBasalRate = maxRegularBasalRate
        }

        cachedMaxBasalRate = max(maxTempBasalRate, maxRegularBasalRate)
        return cachedMaxBasalRate ?? data.maxBasal
    }

    private func calculateTempTargetsRects() -> Path {
        var rects = data.tempTargets.map { tempTarget -> CGRect in
            let x0 = timeToXCoordinate(tempTarget.createdAt.timeIntervalSince1970)
            let y0 = glucoseToYCoordinate(Int(tempTarget.targetTop ?? 0))
            let x1 = timeToXCoordinate(tempTarget.endDate.timeIntervalSince1970)
            let y1 = glucoseToYCoordinate(Int(tempTarget.targetBottom ?? 0))
            return CGRect(
                x: x0,
                y: y0 - 3,
                width: x1 - x0,
                height: y1 - y0 + 6
            )
        }
        if rects.count > 1 {
            rects = rects.reduce([]) { result, rect -> [CGRect] in
                guard var last = result.last else { return [rect] }
                if last.origin.x + last.width > rect.origin.x {
                    last.size.width = rect.origin.x - last.origin.x
                }
                var res = Array(result.dropLast())
                res.append(contentsOf: [last, rect])
                return res
            }
        }
        return Path { path in
            path.addRects(rects)
        }
    }

    private func calculateOverridesRects(additionalWidth: CGFloat) -> Path {
        let latest = data.latestOverride
        let rects = data.overrideHistory.map { each -> CGRect in
            let duration = each.duration
            let xStart = timeToXCoordinate(each.date!.timeIntervalSince1970)
            let xEnd = timeToXCoordinate(
                each.date!.addingTimeInterval(.minutes(Int(duration))).timeIntervalSince1970
            )
            let y = glucoseToYCoordinate(Int(each.target))
            return CGRect(
                x: xStart,
                y: y - 3,
                width: xEnd - xStart,
                height: 6
            )
        }
        // Display active Override
        if let last = latest, last.enabled {
            var old = Array(rects)
            let duration = Double(last.duration ?? 0)
            // Looks better when target isn't == 0 in Home View Main Chart
            let targetRaw = last.target ?? 0
            let target = Int(targetRaw) < 6 ? 6 : targetRaw

            if duration > 0, !last.indefinite {
                let x1 = timeToXCoordinate((latest?.date ?? Date.now).timeIntervalSince1970)
                let plusNow = (last.date ?? Date.now)
                    .addingTimeInterval(.minutes(Int(latest?.duration ?? 0)))
                let x2 = timeToXCoordinate(plusNow.timeIntervalSince1970)
                let oneMore = CGRect(
                    x: x1,
                    y: glucoseToYCoordinate(Int(target)) - 3,
                    width: x2 - x1,
                    height: 6
                )
                old.append(oneMore)

                // The scheduled succeeding override, drawn after a 1 minute gap (there is no real gap)
                if let succeeding = data.succeedingOverride {
                    let succeedingTarget = max(Int(succeeding.target ?? 0), 6)
                    // indefinite: illustrated as 48 hours
                    let succeedingDuration = succeeding.indefinite || (succeeding.duration ?? 0) == 0 ?
                        2880 : Int(succeeding.duration ?? 0)
                    let start = plusNow.addingTimeInterval(.minutes(1))
                    let x1 = timeToXCoordinate(start.timeIntervalSince1970)
                    let x2 = timeToXCoordinate(start.addingTimeInterval(.minutes(succeedingDuration)).timeIntervalSince1970)
                    old.append(CGRect(
                        x: x1,
                        y: glucoseToYCoordinate(succeedingTarget) - 3,
                        width: x2 - x1,
                        height: 6
                    ))
                }

                let path = Path { path in
                    path.addRects(old)
                }
                return path
            } else {
                let x1 = timeToXCoordinate((last.date ?? Date.now).timeIntervalSince1970)
                let x2 = timeToXCoordinate(Date.now.timeIntervalSince1970)
                let oneMore = CGRect(
                    x: x1,
                    y: glucoseToYCoordinate(Int(target)) - 3,
                    width: x2 - x1 + additionalWidth,
                    height: 6
                )
                old.append(oneMore)
                let path = Path { path in
                    path.addRects(old)
                }
                return path
            }
        }
        return Path { path in
            path.addRects(rects)
        }
    }

    private func findRegularBasalPoints(
        timeBegin: TimeInterval,
        timeEnd: TimeInterval,
        autotuned: Bool
    ) -> [CGPoint] {
        guard timeBegin < timeEnd else {
            return []
        }
        let beginDate = Date(timeIntervalSince1970: timeBegin)
        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: beginDate)

        let profile = autotuned ? data.autotunedBasalProfile : data.basalProfile

        let basalNormalized = profile.map {
            (
                time: startOfDay.addingTimeInterval(.minutes($0.minutes)).timeIntervalSince1970,
                rate: $0.rate
            )
        } + profile.map {
            (
                time: startOfDay.addingTimeInterval(.minutes($0.minutes) + .hours(24)).timeIntervalSince1970,
                rate: $0.rate
            )
        } + profile.map {
            (
                time: startOfDay.addingTimeInterval(.minutes($0.minutes) + .days(2)).timeIntervalSince1970,
                rate: $0.rate
            )
        }

        let basalTruncatedPoints = basalNormalized.windows(ofCount: 2)
            .compactMap { window -> CGPoint? in
                let window = Array(window)
                if window[0].time < timeBegin, window[1].time < timeBegin {
                    return nil
                }

                let rateCost = ChartConfig.basalHeight / CGFloat(maxBasalRate())
                if window[0].time < timeBegin, window[1].time >= timeBegin {
                    let x = timeToXCoordinate(timeBegin)
                    let y = ChartConfig.basalHeight - CGFloat(window[0].rate) * rateCost
                    return CGPoint(x: x, y: y)
                }

                if window[0].time >= timeBegin, window[0].time < timeEnd {
                    let x = timeToXCoordinate(window[0].time)
                    let y = ChartConfig.basalHeight - CGFloat(window[0].rate) * rateCost
                    return CGPoint(x: x, y: y)
                }

                return nil
            }
        return basalTruncatedPoints
    }

    private func lastBasalPoint() -> CGPoint {
        let lastBasal = Array(data.tempBasals.suffix(2))
        guard lastBasal.count == 2 else {
            return CGPoint(
                x: timeToXCoordinate(Date().timeIntervalSince1970),
                y: ChartConfig.basalHeight
            )
        }
        let endBasalTime = lastBasal[0].timestamp.timeIntervalSince1970 + .minutes(lastBasal[1].durationMin ?? 0)
        let rateCost = ChartConfig.basalHeight / CGFloat(maxBasalRate())
        let x = timeToXCoordinate(endBasalTime)
        let y = ChartConfig.basalHeight - CGFloat(lastBasal[0].rate ?? 0) * rateCost
        return CGPoint(x: x, y: y)
    }

    private static func calculateFullGlucoseWidth(_ fullSize: CGSize, _ data: ChartModel) -> CGFloat {
        fullSize.width * CGFloat(data.hours) / CGFloat(min(max(data.screenHours, 2), 24))
    }

    private func calculateAdditionalWidth() -> CGFloat {
        guard let predictions = data.suggestion?.predictions,
              let deliveredAt = data.suggestion?.deliverAt,
              let last = glucose.last
        else {
            return ChartConfig.minAdditionalWidth
        }

        let max: Int
        if !data.hidePredictions {
            let iob = predictions.iob?.count ?? 0
            let zt = predictions.zt?.count ?? 0
            let cob = predictions.cob?.count ?? 0
            let uam = predictions.uam?.count ?? 0
            max = [iob, zt, cob, uam].max() ?? 0
        } else {
            max = 120 / 5 // multiplied by 5 below, so we get 120 minutes total and 90 minutes clearly visible
        }

        let lastDeltaTime = last.dateString.timeIntervalSince(deliveredAt)

        let additionalTime = CGFloat(TimeInterval(max) * TimeInterval.minutes(5) - lastDeltaTime)

        return Swift.min(
            Swift
                .max(
                    additionalTime * oneSecondWidth,
                    data.hidePredictions ? ChartConfig.minAdditionalWidth / 2 : ChartConfig.minAdditionalWidth
                ),
            275
        )
    }

    private static func calculateOneSecondStep(_ fullSize: CGSize, _ data: ChartModel) -> CGFloat {
        fullSize.width / (CGFloat(min(max(data.screenHours, 2), 24)) * CGFloat(TimeInterval.hours(1)))
    }

    private func activityToCoordinate(date: Date, activity: Decimal) -> CGPoint {
        let x = timeToXCoordinate(date.timeIntervalSince1970)
        let y = activityToYCoordinate(activity)

        return CGPoint(x: x, y: y)
    }

    private func cobToCoordinate(
        date: Date,
        cob: Decimal,
        activityZeroPointY: CGFloat
    ) -> CGPoint {
        let x = timeToXCoordinate(date.timeIntervalSince1970)
        let y = cobToYCoordinate(cob, activityZeroPointY: activityZeroPointY)

        return CGPoint(x: x, y: y)
    }

    private func glucoseToCoordinate(_ glucoseEntry: BloodGlucose) -> CGPoint {
        let x = timeToXCoordinate(glucoseEntry.dateString.timeIntervalSince1970)
        let y = glucoseToYCoordinate(glucoseEntry.glucose)

        return CGPoint(x: x, y: y)
    }

    private func predictionToCoordinate(_ pred: Int, index: Int) -> CGPoint {
        guard let deliveredAt = data.suggestion?.deliverAt else {
            return .zero
        }

        let predTime = deliveredAt.timeIntervalSince1970 + TimeInterval.minutes(5) * Double(index)
        let x = timeToXCoordinate(predTime)
        let y = glucoseToYCoordinate(pred)

        return CGPoint(x: x, y: y)
    }

    private func timeToXCoordinate(_ time: TimeInterval) -> CGFloat {
        let xOffset = -Date().subtractingTimeInterval(.hours(24)).timeIntervalSince1970
        let stepXFraction = fullGlucoseWidth / CGFloat(TimeInterval.hours(data.hours))
        let x = CGFloat(time + xOffset) * stepXFraction
        return x
    }

    /// Under the glucose area: the bottom padding, and with the activity or COB chart that chart and the gap above it.
    private var mainChartBottomPadding: CGFloat {
        data.showInsulinActivity || data.showCobChart ?
            bottomPadding + ChartConfig.activityChartHeight + ChartConfig.activityChartTopGap : bottomPadding
    }

    private func glucoseToYCoordinate(_ glucoseValue: Int) -> CGFloat {
        let topPadding = ChartConfig.topYPadding + ChartConfig.basalHeight
        let glucoseBottom = mainChartBottomPadding
        let chartHeight = (fullSize.height - topPadding - glucoseBottom)
        let stepYFraction = chartHeight / CGFloat(glucoseMaxValue - glucoseMinValue)
        let yOffset = CGFloat(glucoseMinValue) * stepYFraction
        let y = fullSize.height - CGFloat(glucoseValue) * stepYFraction + yOffset - glucoseBottom
        return y
    }

    private func activityToYCoordinate(_ activityValue: Decimal) -> CGFloat {
        let baseline = fullSize.height - bottomPadding - ChartConfig.activityChartInset
        let usableHeight = ChartConfig.activityChartHeight - 2 * ChartConfig.activityChartInset
        let stepYFraction = usableHeight / CGFloat(activityChartMax - activityChartMin)
        let yOffset = CGFloat(activityChartMin) * stepYFraction
        let y = baseline - CGFloat(activityValue) * stepYFraction + yOffset
        return y
    }

    private func cobToYCoordinate(
        _ cobValue: Decimal,
        activityZeroPointY: CGFloat
    ) -> CGFloat {
        let bottomPadding = activityZeroPointY
        let circleHeight = (ChartConfig.carbsSize + 4.0 + 8.0)
        let stepYFraction = (ChartConfig.cobChartHeight - circleHeight) / CGFloat(cobChartMax - cobChartMin)
        let yOffset = CGFloat(cobChartMin) * stepYFraction
        let y = bottomPadding - CGFloat(cobValue) * stepYFraction + yOffset
        return y
    }

    /// Vertical range of the insulin activity chart, in U/min
    private static func calculateActivityChartMinMax(_ data: ChartModel) -> (Double, Double) {
        let maxInData = (Double(data.maxActivityInData() ?? 0) * 60).rounded(.up)
        let minInData = (Double(data.minActivityInData() ?? 0) * 60).rounded(.down)
        let scheduledBasalMax = Double(data.basalProfile.map(\.rate).max() ?? 0)

        // no data (or nothing but zeroes) - a placeholder scale, so the chart still has an axis
        let maxUnitsPerHour = maxInData > 0 ? maxInData : 1
        var minUnitsPerHour = min(-scheduledBasalMax, minInData)

        // never let the range collapse - `activityToYCoordinate` divides by it
        if maxUnitsPerHour - minUnitsPerHour < 0.1 {
            minUnitsPerHour = maxUnitsPerHour - 1
        }

        return (minUnitsPerHour / 60, maxUnitsPerHour / 60)
    }

    private func calculateActivityTicks() -> [ActivityTick] {
        let maxUnitsPerHour = activityChartMax * 60
        let minUnitsPerHour = activityChartMin * 60

        var ticks: [ActivityTick] = []
        if maxUnitsPerHour > 0.05 {
            ticks.append(makeActivityTick(maxUnitsPerHour))
        }
        if minUnitsPerHour < -0.05 {
            ticks.append(makeActivityTick(minUnitsPerHour))
        }
        if maxUnitsPerHour - 1 > 0.05, 1 - minUnitsPerHour > 0.05 {
            ticks.append(makeActivityTick(1))
        }

        return ticks
    }

    /// Grid lines of the insulin activity y-axis. Zero is left out - it has its own, thicker line.
    private func calculateActivityGridLines() -> [ActivityTick] {
        let maxUnitsPerHour = activityChartMax * 60
        let minUnitsPerHour = activityChartMin * 60

        var values: [Double] = []

        var step = minUnitsPerHour.rounded(.up)
        while step <= maxUnitsPerHour {
            values.append(step)
            step += 1
        }

        values.append(contentsOf: [minUnitsPerHour, maxUnitsPerHour])

        return values
            .filter { abs($0) > 0.05 }
            .reduce(into: [Double]()) { unique, value in
                if !unique.contains(where: { abs($0 - value) < 0.05 }) {
                    unique.append(value)
                }
            }
            .map(makeActivityTick)
    }

    private func makeActivityTick(_ unitsPerHour: Double) -> ActivityTick {
        ActivityTick(unitsPerHour: Decimal(unitsPerHour), y: activityToYCoordinate(Decimal(unitsPerHour / 60)))
    }

    private var previousLookupTime: TimeInterval?
    private var glucoseStartIndex = 0

    private func timeToInterpolatedPoint(_ time: TimeInterval) -> CGPoint {
        if let previousLookupTime = previousLookupTime, previousLookupTime > time {
            glucoseStartIndex = 0
        }
        previousLookupTime = time
        let x = timeToXCoordinate(time)

        if glucoseStartIndex == 0, lookupGlucoseDots.isNotEmpty {
            let first = lookupGlucoseDots[0]
            if time < first.date.timeIntervalSince1970 {
                let y = glucoseToYCoordinate(first.glucose)
                return CGPoint(x: x, y: y)
            }
        }

        // Find the first index >= startIndex such that current.time <= time < next.time
        // If not found, fall back to the last glucose entry.

        var matchIndex: Int?

        if glucoseStartIndex < lookupGlucoseDots.count {
            for i in glucoseStartIndex ..< (lookupGlucoseDots.count - 1) {
                let cur = lookupGlucoseDots[i]
                let nxt = lookupGlucoseDots[i + 1]
                let t0 = cur.date.timeIntervalSince1970
                let t1 = nxt.date.timeIntervalSince1970
                if t0 <= time, time < t1 {
                    matchIndex = i
                    break
                }
            }
        }

        // Case 1: Found bracketing pair → weighted average of glucose values by time
        if let i = matchIndex {
            let cur = lookupGlucoseDots[i]
            let nxt = lookupGlucoseDots[i + 1]
            let t0 = cur.date.timeIntervalSince1970
            let t1 = nxt.date.timeIntervalSince1970

            let dt = t1 - t0
            if dt <= 0 {
                let y = glucoseToYCoordinate(cur.glucose)
                glucoseStartIndex = i // for subsequent searches
                return CGPoint(x: x, y: y)
            }

            // Weighted average of glucose
            let g0 = Double(cur.glucose)
            let g1 = Double(nxt.glucose)
            let w = (time - t0) / dt
            let g = g0 + (g1 - g0) * w
            let y = glucoseToYCoordinate(Int(g.rounded()))
            glucoseStartIndex = i // for subsequent searches
            return CGPoint(x: x, y: y)
        }

        // Case 2: No match found → use last glucose
        if let last = lookupGlucoseDots.last {
            let y = glucoseToYCoordinate(last.glucose)
            glucoseStartIndex = lookupGlucoseDots.count - 1 // for subsequent searches
            return CGPoint(x: x, y: y)
        }

        return CGPoint(x: x, y: 0)
    }

    private func getGlucoseYRange() -> GlucoseYRange {
        let topYPaddint = ChartConfig.topYPadding + ChartConfig.basalHeight
        let stepYFraction = (fullSize.height - topYPaddint - mainChartBottomPadding) / CGFloat(glucoseMaxValue - glucoseMinValue)
        let yOffset = CGFloat(glucoseMinValue) * stepYFraction
        let maxY = fullSize.height - CGFloat(glucoseMinValue) * stepYFraction + yOffset - mainChartBottomPadding
        let minY = fullSize.height - CGFloat(glucoseMaxValue) * stepYFraction + yOffset - mainChartBottomPadding
        return (minValue: glucoseMinValue, minY: minY, maxValue: glucoseMaxValue, maxY: maxY)
    }

    private static func calculateFirstHourDate() -> Date {
        let firstDate = Date().subtractingTimeInterval(.hours(24))
        return DateInRegion(firstDate, region: .current).dateTruncated(from: .minute)!.date
    }

    private func calculateFirstHourPosition() -> CGFloat {
        let firstDate = Date().subtractingTimeInterval(.hours(24))
        let firstHour = firstHourDate

        let lastDeltaTime = firstHour.timeIntervalSince(firstDate)

        return oneSecondWidth * CGFloat(lastDeltaTime)
    }

    private func insulinCircleEntries() -> [DotInfo] {
        boluses.map { value -> DotInfo in
            let center = timeToInterpolatedPoint(value.timestamp.timeIntervalSince1970)
            let size = ChartConfig.bolusSize + CGFloat(value.amount ?? 0) * ChartConfig.bolusScale
            let rect = CGRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size)
            let bolusValue = value.amount ?? 0
            let string = bolusValue >= data.minimumSMB ? GeometriesBuilder.bolusFormatter
                .string(from: bolusValue as NSNumber) : nil

            var textRect: CGRect?
            if let string {
                let stringSize = textSize(text: string, font: bolusUIFont)

                textRect = CGRect(
                    origin: CGPoint(
                        x: rect.midX - stringSize.width / 2,
                        y: rect.minY - ChartConfig.insulinCarbLabelMargin - stringSize.height
                    ),
                    size: CGSize(width: stringSize.width, height: stringSize.height)
                )
            }

            return DotInfo(
                rect: rect, value: bolusValue, text: string, textRect: textRect, boostMeal: isBoostMealSMB(value)
            )
        }
    }

    private func insulinBarEntries() -> [DotInfo] {
        boluses.map { value -> DotInfo in
            let center = timeToInterpolatedPoint(value.timestamp.timeIntervalSince1970)
            let bolusValue = value.amount ?? 0
            let height = bolusHeight(amount: bolusValue)
            let rect = CGRect(
                x: center.x,
                y: center.y - height - ChartConfig.insulinOffset,
                width: width(value: bolusValue),
                height: height + ChartConfig.pointSizeHeight
            )
            let string = bolusValue >= data.minimumSMB ? GeometriesBuilder.bolusFormatter
                .string(from: bolusValue as NSNumber) : nil

            var textRect: CGRect?
            if let string {
                let stringSize = textSize(text: string, font: bolusUIFont)

                textRect = CGRect(
                    origin: CGPoint(
                        x: rect.midX - stringSize.height / 2,
                        y: rect.minY - ChartConfig.pointSizeHeight - ChartConfig
                            .insulinCarbLabelMargin - stringSize.width
                    ),
                    size: CGSize(width: stringSize.height, height: stringSize.width)
                )
            }

            return DotInfo(
                rect: rect, value: bolusValue, text: string, textRect: textRect, boostMeal: isBoostMealSMB(value)
            )
        }
    }

    private func carbsCircleEntries(_ realCarbs: [CarbsEntry]) -> [DotInfo] {
        realCarbs.map { value -> DotInfo in
            let center = timeToInterpolatedPoint(
                value.actualDate != nil ?
                    (value.actualDate ?? Date()).timeIntervalSince1970 :
                    value.createdAt.timeIntervalSince1970
            )
            let size = min(
                ChartConfig.maxCarbSize,
                ChartConfig.carbsSize + CGFloat(value.carbs) * ChartConfig.carbsScale
            )
            let rect = CGRect(
                x: center.x - size / 2,
                y: (center.y - size / 2) + ChartConfig.carbOffset + (size / 2),
                width: size,
                height: size // + CGFloat(value.carbs) * ChartConfig.carbsScale
            )

            let string = GeometriesBuilder.carbsFormatter.string(from: value.carbs as NSNumber)
            var textRect: CGRect?
            if let string {
                let stringSize = textSize(text: string, font: bolusUIFont)

                textRect = CGRect(
                    origin: CGPoint(
                        x: rect.midX - stringSize.width / 2,
                        y: rect.maxY + ChartConfig.insulinCarbLabelMargin
                    ),
                    size: CGSize(width: stringSize.width, height: stringSize.height)
                )
            }

            return DotInfo(rect: rect, value: value.carbs, text: string, textRect: textRect)
        }
    }

    private func carbsBarEntries(_ carbs: [CarbsEntry]) -> [DotInfo] {
        carbs.map { value -> DotInfo in
            let center = timeToInterpolatedPoint(
                (value.actualDate ?? .distantPast).timeIntervalSince1970
            )
            let height = carbHeight(amount: value.carbs)
            let rect = CGRect(
                x: center.x,
                y: center.y + ChartConfig.carbOffset,
                width: min(width(value: value.carbs), ChartConfig.carbWidth),
                height: height + ChartConfig.pointSizeHeight
            )

            let string = GeometriesBuilder.carbsFormatter.string(from: value.carbs as NSNumber)
            var textRect: CGRect?
            if let string {
                let stringSize = textSize(text: string, font: bolusUIFont)

                textRect = CGRect(
                    origin: CGPoint(
                        x: rect.midX - stringSize.height / 2,
                        y: rect.maxY + ChartConfig.pointSizeHeight + ChartConfig.insulinCarbLabelMargin
                    ),
                    size: CGSize(width: stringSize.height, height: stringSize.width)
                )
            }

            return DotInfo(rect: rect, value: value.carbs, text: string, textRect: textRect)
        }
    }

    private func fpuCircleEntries(_ fpus: [CarbsEntry]) -> [DotInfo] {
        fpus.map { value -> DotInfo in
            let center = timeToInterpolatedPoint(
                value.actualDate != nil ?
                    (value.actualDate ?? Date()).timeIntervalSince1970 :
                    value.createdAt.timeIntervalSince1970
            )
            let size = ChartConfig.fpuSize + CGFloat(value.carbs) * ChartConfig.fpuScale
            let rect = CGRect(
                x: center.x - size / 2,
                y: center.y + ChartConfig.carbOffset - size / 2,
                width: size,
                height: size
            )

            let string = GeometriesBuilder.carbsFormatter.string(from: value.carbs as NSNumber)

            var textRect: CGRect?
            if let string {
                let stringSize = textSize(text: string, font: bolusUIFont)

                textRect = CGRect(
                    origin: CGPoint(
                        x: rect.midX - stringSize.width / 2,
                        y: rect.maxY + ChartConfig.insulinCarbLabelMargin
                    ),
                    size: CGSize(width: stringSize.width, height: stringSize.height)
                )
            }

            return DotInfo(rect: rect, value: value.carbs, text: string, textRect: textRect)
        }
    }

    private func fpuBarEntries(_ fpus: [CarbsEntry]) -> [DotInfo] {
        fpus.map { value -> DotInfo in
            let center = timeToInterpolatedPoint(
                (value.actualDate ?? .distantPast).timeIntervalSince1970
            )
            let height = carbHeight(amount: value.carbs)
            let rect = CGRect(
                x: center.x,
                y: center.y + ChartConfig.carbOffset,
                width: min(width(value: value.carbs), 3),
                height: height
            )

            let string = GeometriesBuilder.carbsFormatter.string(from: value.carbs as NSNumber)
            var textRect: CGRect?
            if let string {
                let stringSize = textSize(text: string, font: bolusUIFont)

                textRect = CGRect(
                    origin: CGPoint(
                        x: rect.midX - stringSize.height / 2,
                        y: rect.maxY + ChartConfig.pointSizeHeight + ChartConfig.insulinCarbLabelMargin
                    ),
                    size: CGSize(width: stringSize.height, height: stringSize.width)
                )
            }

            return DotInfo(rect: rect, value: value.carbs, text: string, textRect: textRect)
        }
    }

    private func bolusHeight(amount: Decimal) -> CGFloat {
        let height = (amount / data.maxBolusValue) * ChartConfig.bolusHeight
        return CGFloat(height)
    }

    private func carbHeight(amount: Decimal) -> CGFloat {
        let height = (amount / data.maxCarbsValue) * ChartConfig.carbHeight
        return CGFloat(height)
    }

    private func width(value: Decimal) -> CGFloat {
        switch data.screenHours {
        case 12:
            return value < data.minimumSMB ? 2.5 : 3
        case 24:
            return value < data.minimumSMB ? 1.5 : 2
        default:
            return value < data.minimumSMB ? 3.5 : 4
        }
    }

    private static func getBolusFont(_ data: ChartModel) -> (Font, UIFont) {
        var size = CGFloat(12)
        switch data.screenHours {
        case 12:
            size = 9
        case 24:
            size = 7
        default:
            size = 11
        }
        return (
            Font.custom("BolusDotFont", fixedSize: size),
            UIFont.systemFont(ofSize: size)
        )
    }

    private static func getPeaksFont(_ data: ChartModel) -> (Font, UIFont) {
        var size = CGFloat(12)
        switch data.screenHours {
        case 12:
            size = 11
        case 24:
            size = 9
        default:
            size = 13
        }
        return (
            Font.custom("BolusDotFont", fixedSize: size),
            UIFont.systemFont(ofSize: size)
        )
    }

    private func textSize(text: String, font: UIFont) -> CGSize {
        text.size(withAttributes: [
            .font: font
        ])
    }

    // TODO: remove this
    func measure<T>(_ label: String, _ body: () -> T) -> T {
        let start = Date()
        let result = body()
        let ms = Date().timeIntervalSince(start) * 1000
        print("\(label): \(ms) ms")
        return result
    }
}

private extension ChartModel {
    func maxPredValue() -> Int? {
        [
            suggestion?.predictions?.cob ?? [],
            suggestion?.predictions?.iob ?? [],
            suggestion?.predictions?.zt ?? [],
            suggestion?.predictions?.uam ?? []
        ]
        .flatMap { $0 }
        .max()
    }

    func minPredValue() -> Int? {
        [
            suggestion?.predictions?.cob ?? [],
            suggestion?.predictions?.iob ?? [],
            suggestion?.predictions?.zt ?? [],
            suggestion?.predictions?.uam ?? []
        ]
        .flatMap { $0 }
        .min()
    }

    func maxTargetValue() -> Int? {
        tempTargets.map { $0.targetTop ?? 0 }.filter { $0 > 0 }.max().map(Int.init)
    }

    func minTargetValue() -> Int? {
        tempTargets.map { $0.targetBottom ?? 0 }.filter { $0 > 0 }.min().map(Int.init)
    }

    func cobChartMinMax() -> (Double, Double) {
        return (
            0.0,
            Double(cob.map(\.cob).max() ?? 0.0) * 1.2
        )
    }

    func glucoseMinMaxYValues() -> (min: Int, max: Int) {
        let glucose = self.glucose
        var maxValue = glucose.compactMap(\.glucose).max() ?? ChartConfig.maxGlucose

        if let maxTargetValue = self.maxTargetValue() {
            maxValue = max(maxValue, maxTargetValue)
        }
        var minValue = glucose.compactMap(\.glucose).min() ?? ChartConfig.minGlucose
        if let minPredValue = self.minPredValue() {
            minValue = min(minValue, minPredValue)
        }
        if let minTargetValue = self.minTargetValue() {
            minValue = min(minValue, minTargetValue)
        }

        if minValue == maxValue {
            minValue = ChartConfig.minGlucose
            maxValue = ChartConfig.maxGlucose
        }
        // fix the grah y-axis as long as the min and max BG values are within set borders
        if minValue > ChartConfig.minGlucose {
            minValue = ChartConfig.minGlucose
        }

        return (min: minValue, max: maxValue)
    }

    func maxActivityInData() -> Decimal? {
        activity.map { e in e.activity }.max()
    }

    func minActivityInData() -> Decimal? {
        activity.map { e in e.activity }.min()
    }
}
