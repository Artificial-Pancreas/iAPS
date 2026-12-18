import Combine
import SwiftUI
import Swinject

enum Screen: Identifiable, Hashable {
    case loading
    case home
    case settings
    case configEditor(file: String)
    case nighscoutConfig
    case pumpConfig
    case pumpSettingsEditor
    case basalProfileEditor(saveNewConcentration: Bool)
    case isfEditor
    case crEditor
    case targetsEditor
    case preferencesEditor
    case addCarbs(override: Bool, mode: MealMode.Mode)
    case addTempTarget
    case bolus(waitForSuggestion: Bool)
    case manualTempBasal
    case autotuneConfig
    case dataTable
    case cgm
    case healthkit
    case calibrations
    case notificationsConfig
    case fpuConfig
    case iconConfig
    case overrideProfilesConfig
    case snooze
    /// `nutrients`: the Meals tab with its Nutrients screen pushed (Home's meal card); `focus`: scrolled to that card.
    /// The Day tab with 24 h opens on its 24 hours, else on today.
    case statistics(period: StatsPeriod, tab: StatsTab, nutrients: Bool = false, focus: StatsFocus? = nil)
    /// the Loops screen (Home's Loops card): the last five weeks of loops, day by day
    case loops
    case watch
    case uiConfig
    case mainChartConfig
    case bolusCalculatorConfig
    case dynamicISF
    case calendar
    case contactTrick
    /// `fromDemographics` / `fromSharing`: pushed from the other one, whose row then goes back instead of pushing again
    case sharing(fromDemographics: Bool = false)
    case demographics(fromSharing: Bool = false)
    case autoISF
    case boostConfig
    var id: Int { String(reflecting: self).hashValue }
}

extension Screen {
    @ViewBuilder func view(resolver: Resolver) -> some View {
        switch self {
        case .loading:
            ProgressView()
        case .home:
            Home.RootView(resolver: resolver)
        case .settings:
            Settings.RootView(resolver: resolver)
        case let .configEditor(file):
            ConfigEditor.RootView(resolver: resolver, file: file)
        case .nighscoutConfig:
            NightscoutConfig.RootView(resolver: resolver)
        case .pumpConfig:
            PumpConfig.RootView(resolver: resolver)
        case .pumpSettingsEditor:
            PumpSettingsEditor.RootView(resolver: resolver)
        case let .basalProfileEditor(saveNewConcentration):
            BasalProfileEditor.RootView(resolver: resolver, saveNewConcentration: saveNewConcentration)
        case .isfEditor:
            ISFEditor.RootView(resolver: resolver)
        case .crEditor:
            CREditor.RootView(resolver: resolver)
        case .targetsEditor:
            TargetsEditor.RootView(resolver: resolver)
        case .preferencesEditor:
            PreferencesEditor.RootView(resolver: resolver)
        case let .addCarbs(override, mode):
            AddCarbs.RootView(resolver: resolver, override: override, mode: mode)
        case .addTempTarget:
            AddTempTarget.RootView(resolver: resolver)
        case let .bolus(waitForSuggestion):
            Bolus.RootView(resolver: resolver, waitForSuggestion: waitForSuggestion, meal: nil)
        case .manualTempBasal:
            ManualTempBasal.RootView(resolver: resolver)
        case .autotuneConfig:
            AutotuneConfig.RootView(resolver: resolver)
        case .dataTable:
            DataTable.RootView(resolver: resolver)
        case .cgm:
            CGM.RootView(resolver: resolver)
        case .healthkit:
            AppleHealthKit.RootView(resolver: resolver)
        case .calibrations:
            Calibrations.RootView(resolver: resolver)
        case .notificationsConfig:
            NotificationsConfig.RootView(resolver: resolver)
        case .fpuConfig:
            FPUConfig.RootView(resolver: resolver)
        case .iconConfig:
            IconConfig.RootView(resolver: resolver)
        case .overrideProfilesConfig:
            OverrideProfilesConfig.RootView(resolver: resolver)
        case .snooze:
            Snooze.RootView(resolver: resolver)
        case .watch:
            WatchConfig.RootView(resolver: resolver)
        case let .statistics(period, tab, nutrients, focus):
            Stat.RootView(resolver: resolver, period: period, tab: tab, nutrients: nutrients, focus: focus)
        case .loops:
            LoopHistory.RootView(resolver: resolver)
        case .uiConfig:
            UIUX.RootView(resolver: resolver)
        case .mainChartConfig:
            MainChartConfig.RootView(resolver: resolver)
        case .bolusCalculatorConfig:
            BolusCalculatorConfig.RootView(resolver: resolver)
        case .dynamicISF:
            Dynamic.RootView(resolver: resolver)
        case .calendar:
            CalendarShare.RootView(resolver: resolver)
        case .contactTrick:
            ContactTrick.RootView(resolver: resolver)
        case let .sharing(fromDemographics):
            Sharing.RootView(resolver: resolver, fromDemographics: fromDemographics)
        case let .demographics(fromSharing):
            Demographics.RootView(resolver: resolver, fromSharing: fromSharing)
        case .autoISF:
            AutoISF.RootView(resolver: resolver)
        case .boostConfig:
            BoostConfig.RootView(resolver: resolver)
        }
    }

    func modal(resolver: Resolver) -> Main.Modal {
        .init(screen: self, view: view(resolver: resolver).asAny())
    }
}
