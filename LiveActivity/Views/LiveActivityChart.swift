import ActivityKit
import Charts
import Foundation
import SwiftUI
import WidgetKit

struct LiveActivityChart: View {
    let context: ActivityViewContext<LiveActivityAttributes>
    var isWatch: Bool = false
    var isFullscreen: Bool = false

    private var dropWidth: CGFloat {
        isFullscreen ? 96 : 80
    }

    private var dropHeight: CGFloat {
        dropWidth
    }

    private let decimalString: String = Locale.current.decimalSeparator ?? "."

    private let glucoseColor = Color.white

    var body: some View {
        if isWatch {
            watchBody
        } else {
            standardBody
        }
    }

    private var standardBody: some View {
        ViewThatFits(in: .horizontal) {
            ZStack {
                HStack(alignment: .top) {
                    chartView
                        .padding(.bottom, 10)
                        .padding(.top, 30)
                        .padding(.leading, 15)
                        .padding(.trailing, 10)
                        .background(.black.opacity(0.30))

                    VStack(alignment: .trailing, spacing: 0) {
                        chartRightHandView
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(maxHeight: .infinity)
                    .padding(.vertical, 15)
                    .padding(.trailing, 15)
                }

                timeAndEventualOverlay
            }

            VStack(alignment: .leading, spacing: 0) {
                chartHeader
                    .padding(.horizontal, 12)
                    .padding(.top, 10)

                chartView
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
            }
        }
        .foregroundStyle(.white)
        .privacySensitive()
        .padding(0)
        .background(Color.black.opacity(0.6))
        .activityBackgroundTint(Color.clear)
    }

    private var watchBody: some View {
        VStack(spacing: 0) {
            watchTopRow
            chartView
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 8)
        .overlay(alignment: .bottomLeading) {
            if context.state.watchEventual {
                WatchLoopCircleAndTimestamp(context: context)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 4))
                    .padding(.leading, 5)
                    .padding(.bottom, 5)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            VStack(alignment: .trailing, spacing: 0) {
                if context.state.watchDelta, !context.state.change.isEmpty, !context.isStale {
                    Text(context.state.change)
                        .font(.system(size: 16))
                        .opacity(0.7)
                }
                if context.state.watchEventual {
                    BannerEventualGlucose(context: context)
                        .font(.system(size: 16))
                } else {
                    WatchLoopCircleAndTimestamp(context: context, reversed: true)
                }
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 4))
            .padding(.trailing, 5)
            .padding(.bottom, 5)
        }
        .foregroundStyle(.white)
        .privacySensitive()
        .padding(0)
        .background(Color.black)
        .activityBackgroundTint(Color.black)
    }

    private var watchTopRow: some View {
        HStack(alignment: .center) {
            WatchIOBCOBDisplay(context: context)
            Spacer()
            WatchGlucoseDisplay(context: context)
        }
    }

    private var chartView: some View {
        GlucoseChartView(
            snapshot: chartSnapshot,
            now: Date(),
            style: isWatch ? .liveActivityWatch : .liveActivity
        )
    }

    private var chartSnapshot: ComplicationSnapshot {
        let state = context.state
        return ComplicationSnapshot(
            content: isWatch && !state.watchPredictions ? state.withoutPredictions() : state,
            glucose: Int(state.readings?.values.first ?? 0),
            sentAt: state.date,
            predictionLimit: .max
        )
    }

    @ViewBuilder private var chartRightHandView: some View {
        glucoseDrop
            .offset(y: -7)
            .frame(width: dropWidth, height: dropHeight)

        Grid(horizontalSpacing: 0) {
            GridRow {
                HStack(spacing: 0.5) {
                    Text(context.state.iob)
                        .font(.system(size: 20))
                        .foregroundStyle(Color(.insulin))
                    Text("U")
                        .font(.system(size: 20).smallCaps())
                        .foregroundStyle(Color(.insulin))
                }
                .fontWidth(.condensed)
                .fixedSize(horizontal: true, vertical: false)
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 0.5) {
                    Text(context.state.cob)
                        .foregroundStyle(Color(.loopYellow))
                    Text("g")
                        .foregroundStyle(Color(.loopYellow))
                }
                .font(.system(size: 20))
                .fontWidth(.condensed)
                .fixedSize(horizontal: true, vertical: false)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .frame(width: dropWidth)
    }

    private var chartHeader: some View {
        HStack(alignment: .center, spacing: 10) {
            glucoseDrop
                .frame(width: 54, height: 54)

            VStack(alignment: .leading, spacing: 2) {
                BannerEventualGlucose(context: context)
                    .font(.system(size: 16))
                BannerTimestampLabel(context: context)
                    .font(.caption2)
                    .foregroundStyle(context.isStale ? Color(.loopRed) : .white.opacity(0.7))
            }

            Spacer(minLength: 8)

            chartInlineMetrics
        }
        .lineLimit(1)
        .minimumScaleFactor(0.75)
    }

    private var chartInlineMetrics: some View {
        VStack(alignment: .trailing, spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 0.5) {
                Text(context.state.iob)
                    .foregroundStyle(Color(.insulin))
                Text("U")
                    .font(.caption.smallCaps())
                    .foregroundStyle(Color(.insulin))
            }

            HStack(alignment: .firstTextBaseline, spacing: 0.5) {
                Text(context.state.cob)
                    .foregroundStyle(Color(.loopYellow))
                Text("g")
                    .font(.caption)
                    .foregroundStyle(Color(.loopYellow))
            }
        }
        .font(.system(size: 16))
        .fontWidth(.condensed)
        .monospacedDigit()
    }

    @ViewBuilder private var timeAndEventualOverlay: some View {
        BannerEventualGlucose(context: context)
            .font(.system(size: 16))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .padding(.top, 10)
            .padding(.trailing, dropWidth + 30)

        BannerTimestampLabel(context: context)
            .font(.system(size: 11))
            .foregroundStyle(context.isStale ? Color(.loopRed) : .white.opacity(0.7))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.vertical, 10).padding(.leading, 50)
    }

    private var glucoseDrop: some View {
        ZStack {
            let degree = dropAngle
            let shadowDirection = direction(degree: degree)

            Image("SmallGlucoseDrops")
                .resizable()
                .frame(width: dropWidth, height: dropHeight).rotationEffect(.degrees(degree))
                .animation(.bouncy(duration: 1, extraBounce: 0.2), value: degree)
                .shadow(radius: 3, x: shadowDirection.x, y: shadowDirection.y)

            let string = context.state.bg
            let decimalSeparator =
                string.contains(decimalString) ? decimalString : "."

            let decimal = string.components(separatedBy: decimalSeparator)
            if decimal.count > 1 {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text(decimal[0]).font(Font.custom("SuggestionSmallPartsFont", size: 25))
                    Text(decimalSeparator).font(.system(size: 18).weight(.semibold))
                    Text(decimal[1]).font(.system(size: 18))
                }
                .tracking(-1)
                .offset(x: -2)
                .foregroundStyle(glucoseColor)
            } else {
                Text(string)
                    .font(Font.custom("SuggestionSmallPartsFontMgDl", fixedSize: 23).width(.condensed))
                    .foregroundStyle(glucoseColor)
                    .offset(x: -2)
            }
        }
    }

    private var dropAngle: Double {
        guard let direction = context.state.direction else {
            return 90
        }

        switch direction {
        case "↑",
             "↑↑",
             "↑↑↑":
            return 0
        case "↗︎":
            return 45
        case "→":
            return 90
        case "↘︎":
            return 135
        case "↓",
             "↓↓",
             "↓↓↓":
            return 180
        default:
            return 90
        }
    }

    private func direction(degree: Double) -> (x: CGFloat, y: CGFloat) {
        switch degree {
        case 0:
            return (0, -2)
        case 45:
            return (1, -2)
        case 90:
            return (2, 0)
        case 135:
            return (1, 2)
        case 180:
            return (0, 2)
        default:
            return (2, 0)
        }
    }
}

extension GlucoseChartStyle {
    static var liveActivity: GlucoseChartStyle {
        GlucoseChartStyle(
            palette: .liveActivity,
            xDomain: .data,
            showsAxisLabels: true,
            predictionLimit: nil,
            drawsReadingLine: true,
            readingSymbolSize: 15,
            inRangeReadingOpacity: 1,
            outOfRangeReadingOpacity: 1,
            predictionSymbolSize: 10,
            predictionOpacity: 0.3,
            nowMarker: nil,
            readingMarker: nil,
            marksBehindData: false,
            defaultsUnsetThresholds: false
        )
    }

    static var liveActivityWatch: GlucoseChartStyle {
        var style = liveActivity
        style.xDomain = .extendsPastNow(minimumAhead: 80 * 60)
        style.showsAxisLabels = false
        style.predictionLimit = 10
        style.nowMarker = Rule(
            style: AnyShapeStyle(.white.opacity(0.4)),
            stroke: StrokeStyle(lineWidth: 1.5, dash: [3, 3])
        )
        return style
    }
}

private extension GlucoseChartStyle.Palette {
    static var liveActivity: GlucoseChartStyle.Palette {
        GlucoseChartStyle.Palette(
            low: .red,
            high: .orange,
            inRange: Color(.darkGreen),
            readingLine: Color(.darkerGray),
            iob: Color.insulin,
            zt: Color.zt,
            cob: Color.loopYellow,
            uam: Color.uam,
            inRangeBand: AnyShapeStyle(.secondary.opacity(0.1)),
            gridLine: AnyShapeStyle(.white.opacity(0.2))
        )
    }
}
