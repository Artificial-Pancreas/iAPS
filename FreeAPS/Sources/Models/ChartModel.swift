import BoostIAPS
import Foundation

class ChartModel: ObservableObject {
    static let smallGlucoseDotsKey = "chart.smallGlucoseDots"

    @Published var suggestion: Suggestion?
    /// smoothed values when smoothing is enabled, raw ones otherwise
    @Published var glucose: [BloodGlucose]
    /// raw readings, drawn on top of `glucose` when smoothing is on
    @Published var rawGlucose: [BloodGlucose]
    @Published var activity: [IOBEntryShort]
    @Published var cob: [IOBData] // we already have IOBData in storage and it contains COB values
    @Published var isManual: [BloodGlucose]
    @Published var tempBasals: [PumpHistoryEvent]
    @Published var boluses: [PumpHistoryEvent]
    @Published var suspensions: [PumpHistoryEvent]
    @Published var announcement: [Announcement]
    /// newest -> oldest
    @Published var loopEvents: [LoopEvent]
    @Published var loopGaps: [LoopGap]
    @Published var loopEventsPlacement: LoopEventsPlacement
    @Published var hours: Int
    @Published var maxBasal: Decimal
    @Published var autotunedBasalProfile: [BasalProfileEntry]
    @Published var basalProfile: [BasalProfileEntry]
    @Published var tempTargets: [TempTarget]
    @Published var carbs: [CarbsEntry]
    @Published var units: GlucoseUnits
    @Published var smooth: Bool
    @Published var highGlucose: Decimal
    @Published var lowGlucose: Decimal
    @Published var displayXgridLines: Bool
    @Published var displayYgridLines: Bool
    @Published var thresholdLines: Bool
    @Published var latestOverride: OverrideSnapshot?
    @Published var succeedingOverride: OverridePresetsSnapshot?
    @Published var overrideHistory: [OverrideHistorySnapshot]
    @Published var minimumSMB: Decimal
    @Published var insulinDIA: Decimal
    @Published var insulinPeak: Decimal
    @Published var maxBolus: Decimal
    @Published var maxBolusValue: Decimal
    @Published var maxCarbsValue: Decimal
    @Published var maxIOB: Decimal
    @Published var useInsulinBars: Bool
    @Published var smallGlucoseDots = UserDefaults.standard.bool(forKey: ChartModel.smallGlucoseDotsKey)
    @Published var screenHours: Int
    @Published var fpus: Bool
    @Published var fpuAmounts: Bool
    @Published var showInsulinActivity: Bool
    @Published var showCobChart: Bool
    @Published var secondaryChartBackdrop: Bool
    @Published var inRangeAreaFill: Bool
    @Published var chartGlucosePeaks: Bool
    @Published var insulinActivityGridLines: Bool
    @Published var insulinActivityLabels: Bool
    @Published var yGridLabels: Bool
    @Published var showPredictionsLegend: Bool
    @Published var hidePredictions: Bool
    @Published var useCarbBars: Bool
    /// nil unless Boost doses
    @Published var boostTimeline: BoostChartTimeline? = nil
    /// Boost events the lane draws, newest -> oldest; empty unless Boost doses. Derived, never in `loopEvents`.
    @Published var boostEvents: [LoopEvent] = []

    init(
        suggestion: Suggestion?,
        glucose: [BloodGlucose],
        rawGlucose: [BloodGlucose],
        activity: [IOBEntryShort],
        cob: [IOBData],
        isManual: [BloodGlucose],
        tempBasals: [PumpHistoryEvent],
        boluses: [PumpHistoryEvent],
        suspensions: [PumpHistoryEvent],
        announcement: [Announcement],
        loopEvents: [LoopEvent],
        loopGaps: [LoopGap],
        loopEventsPlacement: LoopEventsPlacement,
        hours: Int,
        maxBasal: Decimal,
        autotunedBasalProfile: [BasalProfileEntry],
        basalProfile: [BasalProfileEntry],
        tempTargets: [TempTarget],
        carbs: [CarbsEntry],
        units: GlucoseUnits,
        smooth: Bool,
        highGlucose: Decimal,
        lowGlucose: Decimal,
        displayXgridLines: Bool,
        displayYgridLines: Bool,
        thresholdLines: Bool,
        latestOverride: OverrideSnapshot?,
        overrideHistory: [OverrideHistorySnapshot],
        minimumSMB: Decimal,
        insulinDIA: Decimal,
        insulinPeak: Decimal,
        maxBolus: Decimal,
        maxBolusValue: Decimal,
        maxCarbsValue: Decimal,
        maxIOB: Decimal,
        useInsulinBars: Bool,
        screenHours: Int,
        fpus: Bool,
        fpuAmounts: Bool,
        showInsulinActivity: Bool,
        showCobChart: Bool,
        secondaryChartBackdrop: Bool,
        inRangeAreaFill: Bool,
        chartGlucosePeaks: Bool,
        insulinActivityGridLines: Bool,
        insulinActivityLabels: Bool,
        yGridLabels: Bool,
        showPredictionsLegend: Bool,
        hidePredictions: Bool,
        useCarbBars: Bool
    ) {
        self.suggestion = suggestion
        self.glucose = glucose
        self.rawGlucose = rawGlucose
        self.activity = activity
        self.cob = cob
        self.isManual = isManual
        self.tempBasals = tempBasals
        self.boluses = boluses
        self.suspensions = suspensions
        self.announcement = announcement
        self.loopEvents = loopEvents
        self.loopGaps = loopGaps
        self.loopEventsPlacement = loopEventsPlacement
        self.hours = hours
        self.maxBasal = maxBasal
        self.autotunedBasalProfile = autotunedBasalProfile
        self.basalProfile = basalProfile
        self.tempTargets = tempTargets
        self.carbs = carbs
        self.units = units
        self.smooth = smooth
        self.highGlucose = highGlucose
        self.lowGlucose = lowGlucose
        self.displayXgridLines = displayXgridLines
        self.displayYgridLines = displayYgridLines
        self.thresholdLines = thresholdLines
        self.latestOverride = latestOverride
        self.overrideHistory = overrideHistory
        self.minimumSMB = minimumSMB
        self.insulinDIA = insulinDIA
        self.insulinPeak = insulinPeak
        self.maxBolus = maxBolus
        self.maxBolusValue = maxBolusValue
        self.maxCarbsValue = maxCarbsValue
        self.maxIOB = maxIOB
        self.useInsulinBars = useInsulinBars
        self.screenHours = screenHours
        self.fpus = fpus
        self.fpuAmounts = fpuAmounts
        self.showInsulinActivity = showInsulinActivity
        self.showCobChart = showCobChart
        self.secondaryChartBackdrop = secondaryChartBackdrop
        self.inRangeAreaFill = inRangeAreaFill
        self.chartGlucosePeaks = chartGlucosePeaks
        self.insulinActivityGridLines = insulinActivityGridLines
        self.insulinActivityLabels = insulinActivityLabels
        self.yGridLabels = yGridLabels
        self.showPredictionsLegend = showPredictionsLegend
        self.hidePredictions = hidePredictions
        self.useCarbBars = useCarbBars
    }
}
