import Charts
import SpriteKit
import SwiftDate
import SwiftUI
import Swinject

extension Home {
    struct RootView: BaseView {
        let resolver: Resolver

        @StateObject var state: StateModel
        @State var isStatusPopupPresented = false
        @State var showCancelAlert = false
        @State var showCancelTTAlert = false
        @State var showExpirationAlert = false
        @State var expirationAlertTitle = ""
        @State var expirationAlertMessage = ""
        @State var triggerUpdate = false
        @State var display = false
        @State var displayGlucose = false
        @State var animateLoop = false
        @State var animateTIR = false
        @State var showBolusActiveAlert = false
        @State var displayAutoHistory = false
        @State var displayDynamicHistory = false
        @State var displayAllNutrients = false
        @State private var bottomActionBarHeight: CGFloat = 0
        @State private var isBottomBarHidden = false
        @State private var homeScrollOffset: CGFloat = 0

        private let buttonFont = Font.custom("TimeButtonFont", size: 14)
        private let viewPadding: CGFloat = 5

        @Environment(AppUIState.self) private var appUIState

        @Environment(\.sizeCategory) private var fontSize
        @Environment(\.colorScheme) var colorScheme
        @Environment(\.usesBottomBar) private var usesBottomBar
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        private static let numberFormatter = {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.maximumFractionDigits = 2
            return formatter
        }()

        private static let fetchedTargetFormatterMmol = {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.maximumFractionDigits = 1
            return formatter
        }()

        private static let fetchedTargetFormatterMgdl = {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.maximumFractionDigits = 0
            return formatter
        }()

        private var fetchedTargetFormatter: NumberFormatter {
            state.data.units == .mmolL ? Self.fetchedTargetFormatterMmol : Self.fetchedTargetFormatterMgdl
        }

        private static let targetFormatter = {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.maximumFractionDigits = 1
            return formatter
        }()

        private static let iobFormatter = {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.maximumFractionDigits = 1
            return formatter
        }()

        private static let tirFormatter = {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.maximumFractionDigits = 0
            return formatter
        }()

        private var spriteScene: SKScene {
            let scene = SnowScene()
            scene.scaleMode = .resizeFill
            scene.backgroundColor = .clear
            return scene
        }

        @Environment(\.scenePhase) private var scenePhase
        @AppStorage(WatchHeaderSettings.showsRowKey) private var showsWatchRow = true

        init(resolver: Resolver) {
            self.resolver = resolver
            _state = StateObject(wrappedValue: StateModel(resolver: resolver))
        }

        var glucoseView: some View {
            ForegroundTimelineView(interval: 5) { date in
                CurrentGlucoseView(
                    recentGlucose: state.recentGlucose,
                    delta: state.glucoseDelta,
                    units: state.data.units,
                    lowGlucose: state.data.lowGlucose,
                    highGlucose: state.data.highGlucose,
                    alwaysUseColors: state.alwaysUseColors,
                    displayDelta: state.displayDelta,
                    scrolling: displayGlucose,
                    timerDate: date
                )
            }
            .onTapGesture {
                if appUIState.glucoseAlarm == nil {
                    state.openCGM()
                } else {
                    state.showModal(for: .snooze)
                }
            }
            .onLongPressGesture {
                let impactHeavy = UIImpactFeedbackGenerator(style: .heavy)
                impactHeavy.impactOccurred()
                if appUIState.glucoseAlarm == nil {
                    state.showModal(for: .snooze)
                } else {
                    state.openCGM()
                }
            }
        }

        /// The sensor ring / the CGM's name in the header's top trailing corner, where the glucose view used to draw
        /// the ring. Opens the CGM screen (the list of CGMs when none is configured), or the CGM's status when it has
        /// one: the glucose value's tap keeps the alarm snooze.
        var cgmView: some View {
            HomeDeviceStatusView(
                highlight: appUIState.cgmStatus?.highlight,
                alignment: .top,
                // the middle of the 36 pt ring
                iconOffsetY: 9,
                settingsTitle: NSLocalizedString(
                    "CGM Settings",
                    comment: "Home header, button under a CGM's status message: opens the CGM's settings"
                ),
                openSettings: { state.showModal(for: .cgm) }
            ) { tap in
                ForegroundTimelineView(interval: 5) { date in
                    HomeCGMView(
                        cgmInfo: appUIState.cgmInfo,
                        cgmStatus: appUIState.cgmStatus,
                        recentGlucoseSessionStart: state.recentGlucose?.sessionStartDate,
                        displaySAGE: state.displaySAGE,
                        displayExpiration: state.displayExpiration,
                        sensorLifetime: state.sensorDays,
                        timerDate: date,
                        action: tap
                    )
                }
            }
        }

        var pumpView: some View {
            HomeDeviceStatusView(
                highlight: appUIState.pumpInfo == nil ? nil : appUIState.pumpStatus?.highlight,
                // the pump element is drawn 5 pt below its frame
                iconOffsetY: 5,
                settingsTitle: NSLocalizedString("Pump Settings", comment: ""),
                openSettings: {
                    if appUIState.pumpInfo != nil {
                        state.setupPump = true
                    } else {
                        // "No Pump": the list of pumps to add one
                        state.showModal(for: .pumpConfig)
                    }
                }
            ) { _ in
                ForegroundTimelineView(interval: 5) { date in
                    PumpView(
                        hideInsulinBadge: state.settings?.hideInsulinBadge == true,
                        timerDate: date
                    )
                }
            }
            .offset(y: 2)
        }

        var loopView: some View {
            ForegroundTimelineView(interval: 5) { date in
                LoopView(
                    suggestion: state.data.suggestion,
                    enactedSuggestion: state.enactedSuggestion,
                    closedLoop: state.closedLoop,
                    timerDate: date,
                )
            }
            .onTapGesture {
                state.isStatusPopupPresented.toggle()
            }.onLongPressGesture {
                let impactHeavy = UIImpactFeedbackGenerator(style: .heavy)
                impactHeavy.impactOccurred()
                state.runLoop()
            }
        }

        var tempTargetString: String? {
            state.tempTarget?.displayNameWithEndTime
        }

        var info: some View {
            HStack(spacing: 10) {
                ZStack {
                    // on a timer: the temp's expiry and the schedule's changes come without a pump event
                    ForegroundTimelineView(interval: 5) { date in
                        TempBasalView(
                            pumpSuspended: state.pumpSuspended,
                            tempRate: state.tempRate,
                            tempRateEndDate: state.tempRateEndDate,
                            scheduledRate: state.scheduledBasalRate(at: date),
                            timerDate: date
                        )
                    }
                }
                .padding(.leading, 8)
                .frame(maxWidth: .infinity, alignment: .leading)

                if let tempTargetString = tempTargetString, !(state.latestOverride?.enabled ?? false) {
                    Text(tempTargetString)
                        .font(.buttonFont)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                } else {
                    profileView
                }

                ZStack {
                    HStack {
                        Text("⇢").font(.statusFont).foregroundStyle(.secondary)

                        if let eventualBG = state.eventualBG {
                            Text(
                                fetchedTargetFormatter.string(
                                    from: (state.data.units == .mmolL ? eventualBG.asMmolL : Decimal(eventualBG)) as NSNumber
                                ) ?? ""
                            ).font(.statusFont).foregroundColor(colorScheme == .dark ? .white : .black)
                        } else {
                            Text("?").font(.statusFont).foregroundStyle(.secondary)
                        }
                        Text(state.data.units.rawValue).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 8)
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        }

        var infoPanel: some View {
            info.frame(height: 26)
                .background {
                    InfoPanelBackground(colorScheme: colorScheme)
                }
        }

        var mainChart: some View {
            ZStack {
                if state.animatedBackground {
                    SpriteView(scene: spriteScene, options: [.allowsTransparency])
                        .ignoresSafeArea()
                        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                }
                MainChartView(data: state.data, triggerUpdate: $triggerUpdate)
            }
            .padding(.bottom, 5)
            .modal(for: .dataTable, from: self)
        }

        private func chart(_ geo: GeometryProxy) -> some View {
            let ratio = 1.96
            let ratio2 = 2.0
            let availableHeight = geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom

            return addColouredBackground().shadow(radius: 3, y: 3)
                .overlay {
                    mainChart
                }
                .frame(maxWidth: .infinity)
                .frame(minHeight: availableHeight / (fontSize < .extraExtraLarge ? ratio : ratio2))
        }

        var carbsAndInsulinView: some View {
            HStack {
                // A temporary ugly(?) workaround for displaying last real IOB and COB computation
                let opacity: CGFloat = colorScheme == .dark ? 0.2 : 0.2
                let materialOpacity: CGFloat = colorScheme == .dark ? 0.25 : 0.10
                // Carbs on Board
                HStack {
                    let substance = Double(appUIState.latestCOB ?? 0)
                    let max = max(Double(state.maxCOB), 1)
                    let fraction: Double = 1 - (substance / max)
                    let fill = CGFloat(min(Swift.max(fraction, 0.05), substance > 0 ? 0.92 : 1))
                    TestTube(
                        opacity: opacity,
                        amount: fill,
                        colourOfSubstance: .loopYellow,
                        materialOpacity: materialOpacity
                    )
                    .frame(width: 12, height: 38)
                    .offset(y: -5)
                    HStack(spacing: 0) {
                        if let cob = appUIState.latestCOB {
                            Text(Self.numberFormatter.string(from: cob as NSNumber) ?? "0")
                                .font(.statusFont).bold()
                            // Display last loop, unless very old
                        } else {
                            Text("?").font(.statusFont).bold()
                        }
                        Text(NSLocalizedString(" g", comment: "gram of carbs")).font(.statusFont).foregroundStyle(.secondary)
                    }.offset(y: 5)
                }
                // Instead of Spacer
                Text(" ")

                // Insulin on Board
                HStack {
                    let substance = Double(appUIState.latestIOB ?? 0)
                    let max = max(Double(state.maxIOB), 1)
                    let fraction: Double = 1 - abs(substance) / max
                    let fill = CGFloat(min(Swift.max(fraction, 0.05), 1))
                    TestTube(
                        opacity: opacity,
                        amount: fill,
                        colourOfSubstance: substance < 0 ? .red : .insulin,
                        materialOpacity: materialOpacity
                    )
                    .frame(width: 12, height: 38)
                    .offset(y: -5)
                    HStack(spacing: 0) {
                        if let iob = appUIState.latestIOB {
                            Text(
                                Self.iobFormatter.string(from: iob as NSNumber) ?? "0"
                            ).font(.statusFont).bold()
                        } else {
                            Text("?").font(.statusFont).bold()
                        }
                        Text(NSLocalizedString(" U", comment: "Insulin unit")).font(.statusFont).foregroundStyle(.secondary)
                    }.offset(y: 5)
                }
            }.offset(x: 5, y: 5)
        }

        var preview: some View {
            addBackground()
                .frame(minHeight: 200)
                .overlay {
                    PreviewChart(
                        readings: state.readings,
                        lowLimit: state.data.lowGlucose,
                        highLimit: state.data.highGlucose
                    )
                }
                .clipShape(RoundedRectangle(cornerRadius: 15))
                .addShadows()
                .padding(.horizontal, 10)
                .blur(radius: animateTIR ? 2 : 0)
                .onTapGesture {
                    timeIsNowTIR()
                    state.showModal(for: .statistics)
                }
                .overlay {
                    if animateTIR {
                        animation.asAny()
                    }
                }
        }

        var infoPanelView: some View {
            addBackground()
                .frame(height: 30)
                .overlay {
                    HStack {
                        info
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 15))
                .addShadows()
                .padding(.horizontal, 10)
        }

        var activeIOBView: some View {
            addBackground()
                .frame(minHeight: 190)
                .overlay {
                    ActiveIOBView(
                        data: state.iobData,
                    )
                }
                .clipShape(RoundedRectangle(cornerRadius: 15))
                .addShadows()
                .padding(.horizontal, 10)
        }

        var activeCOBView: some View {
            addBackground()
                .frame(minHeight: 190)
                .overlay {
                    ActiveCOBView(data: state.iobData)
                }
                .clipShape(RoundedRectangle(cornerRadius: 15))
                .addShadows()
                .padding(.horizontal, 10)
        }

        var insulinView: some View {
            addBackground()
                .frame(minHeight: 280)
                .overlay {
                    InsulinSummaryView(stats: state.insulinStatistics)
                }
                .clipShape(RoundedRectangle(cornerRadius: 15))
                .addShadows()
                .padding(.horizontal, 10)
        }

        var mealsView: some View {
            addBackground()
                .frame(minHeight: frameHeight)
                .overlay {
                    mealsSummaryView
                }
                .clipShape(RoundedRectangle(cornerRadius: 15))
                .addShadows()
                .padding(.horizontal, 10)
                .dynamicTypeSize(...DynamicTypeSize.medium)
        }

        var loopPreview: some View {
            addBackground()
                .frame(minHeight: 160)
                .overlay {
                    LoopsView(loopStatistics: state.loopStatistics)
                }
                .clipShape(RoundedRectangle(cornerRadius: 15))
                .addShadows()
                .padding(.horizontal, 10)
                .blur(radius: animateLoop ? 2.5 : 0)
                .onTapGesture {
                    timeIsNowLoop()
                    state.showModal(for: .statistics)
                }
                .overlay {
                    if animateLoop {
                        animation.asAny()
                    }
                }
        }

        var profileView: some View {
            HStack(spacing: 0) {
                if let override = state.latestOverride {
                    if override.enabled {
                        if override.isPreset {
                            if let currentProfile = state.overridePreset {
                                if let name = currentProfile.name, name != "EMPTY", name.nonEmpty != nil, name != "",
                                   name != "\u{0022}\u{0022}"
                                {
                                    if name.count > 15 {
                                        let shortened = name.prefix(15)
                                        Text(shortened).font(.statusFont).foregroundStyle(.secondary)
                                    } else {
                                        Text(name).font(.statusFont).foregroundStyle(.secondary)
                                    }
                                }
                            } else { Text("📉") } // Hypo Treatment is not actually a preset
                        } else if override.percentage != 100 {
                            Text((Self.tirFormatter.string(from: override.percentage as NSNumber) ?? "") + " %").font(.statusFont)
                                .foregroundStyle(.secondary)
                        } else if override.smbIsOff, !override.smbIsAlwaysOff {
                            Text(NSLocalizedString("No ", comment: "No as in no SMBs")).font(.statusFont)
                                .foregroundStyle(.secondary)
                            Image(systemName: "syringe")
                                .font(.previewNormal).foregroundStyle(.secondary)
                        } else if override.smbIsOff {
                            Image(systemName: "clock").font(.statusFont).foregroundStyle(.secondary)
                            Image(systemName: "syringe")
                                .font(.previewNormal).foregroundStyle(.secondary)
                        } else {
                            Text("Override").font(.statusFont).foregroundStyle(.secondary)
                        }
                        if state.succeedingPreset != nil {
                            Image(systemName: "person.2.fill").symbolRenderingMode(.palette).foregroundStyle(.blue, .purple)
                                .padding(.horizontal, 2)
                        }
                    }
                }
            }
        }

        @ViewBuilder private func headerView(_ geo: GeometryProxy) -> some View {
            let height: CGFloat = (displayGlucose ? 140 : 210)
            addHeaderBackground()
                .frame(
                    height: fontSize < .extraExtraLarge ? height + geo.safeAreaInsets.top : height + 10 + geo
                        .safeAreaInsets.top
                )
                .overlay {
                    VStack {
                        ZStack {
                            if !displayGlucose {
                                glucoseView.frame(maxHeight: .infinity, alignment: .center)
                                    .offset(y: isIphoneDuoScreen(for: geo) ? 5 : -5)
                                loopView
                                    .frame(
                                        maxWidth: .infinity,
                                        maxHeight: .infinity,
                                        alignment: .topLeading
                                    )
                                    .padding(20)
                                    .offset(x: 5, y: isIphoneDuoScreen(for: geo) ? 10 : -10)
                            }
                            if displayGlucose {
                                glucoseView.frame(maxHeight: .infinity, alignment: .center)
                                    .offset(y: isIphoneDuoScreen(for: geo) ? 0 : -10)
                            } else {
                                HStack {
                                    carbsAndInsulinView
                                        .frame(maxHeight: .infinity, alignment: .bottom)
                                    // Spacer()
                                    pumpView
                                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                                }
                                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                                .padding(.horizontal, 10)
                                .padding(.bottom, 5)
                            }
                            if !displayGlucose, showsWatchRow {
                                // between the CGM and the pump, trailing-aligned with them; display only
                                ForegroundTimelineView(interval: 5) { date in
                                    WatchHeaderView(timerDate: date)
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                                // the ring's trailing edge: its padding and x offset
                                .padding(.trailing, 20)
                                .offset(x: -5, y: isIphoneDuoScreen(for: geo) ? 5 : -5)
                                .allowsHitTesting(false)
                            }
                            // the glucose view's own place and offsets: the ring stays where it was
                            cgmView
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                                .padding(20)
                                .offset(
                                    x: -5,
                                    y: displayGlucose ? (isIphoneDuoScreen(for: geo) ? 0 : -10) :
                                        (isIphoneDuoScreen(for: geo) ? 5 : -5)
                                )
                        }

                        if displayGlucose {
                            glucosePreview
                        } else {
                            infoPanelView
                        }

                        Divider()
                    }
                    .padding(.top, geo.safeAreaInsets.top)
                }
        }

        var glucosePreview: some View {
            let data = state.data.glucose
            let minimum = data.map(\.glucose).min() ?? 0
            let minimumRange = Double(minimum) * 0.8
            let maximum = Double(data.map(\.glucose).max() ?? 0) * 1.1

            let high = state.data.highGlucose
            let low = state.data.lowGlucose
            let veryHigh = 198

            return Chart(data) {
                PointMark(
                    x: .value("Time", $0.dateString),
                    y: .value("Glucose", Double($0.glucose) * (state.data.units == .mmolL ? 0.0555 : 1.0))
                )
                .foregroundStyle(
                    ($0.glucose > veryHigh || Decimal($0.glucose) < low) ? Color(.red) : Decimal($0.glucose) >
                        high ? Color(.yellow) : Color(.darkGreen)
                )
                .symbolSize(5)
            }
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(values: .automatic(desiredCount: 3))
            }
            .chartYScale(
                domain: minimumRange * (state.data.units == .mmolL ? 0.0555 : 1.0) ... maximum *
                    (state.data.units == .mmolL ? 0.0555 : 1.0)
            )
            .chartXScale(
                domain: Date.now.subtractingTimeInterval(.hours(24)) ... Date.now
            )
            .frame(height: 50)
            .padding(.leading, 30)
            .padding(.trailing, 32)
            .padding(.top, 15)
            .dynamicTypeSize(DynamicTypeSize.medium ... DynamicTypeSize.large)
        }

        var timeSetting: some View {
            let hourLabel = "\(state.hours) " + NSLocalizedString("hours", comment: "") + "   "

            return Menu(hourLabel) {
                ForEach([3, 6, 9, 12, 24], id: \.self) { value in
                    let label = "\(value) " + NSLocalizedString("hours", comment: "")
                    Button(label, action: { state.hours = value })
                }

                Button("UI/UX Settings", action: {
                    state.showModal(for: .uiConfig)
                })
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.primary)
            .font(.timeSettingFont)
            .padding(.vertical, 15)
            .background(TimeEllipse(characters: hourLabel.count))
        }

        private var isfView: some View {
            ZStack {
                HStack(spacing: 4) {
                    Image(systemName: "divide")
                        .font(.system(size: 16))
                        .foregroundStyle(.teal)

                    Text(String(describing: state.data.suggestion?.sensitivityRatio ?? 1))
                        .foregroundStyle(.primary)
                        .lineLimit(1) // maximum 1 row
                        .fixedSize(horizontal: true, vertical: false) // Prevent wrapping
                }
                .font(.timeSettingFont)
                .background(TimeEllipse(characters: 10))
                .onTapGesture {
                    if (state.autoisf && !disabled()) || enabled() {
                        displayAutoHistory.toggle()
                    } else {
                        displayDynamicHistory.toggle()
                    }
                }
            }
            .offset(x: 130)
        }

        private var mealIntervalPicker: some View {
            HStack(spacing: 10) {
                ForEach([DateFilter.today, DateFilter.day, DateFilter.week, DateFilter.month]) { interval in
                    Button {
                        state.selectedMealInterval = interval
                        state.setupMeals()
                    } label: {
                        Text(NSLocalizedString(interval.title, comment: "Interval"))
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(
                                state.selectedMealInterval == interval
                                    ? Color.secondary
                                    : Color.gray.opacity(0.15)
                            )
                            .foregroundStyle(
                                state.selectedMealInterval == interval
                                    ? .white
                                    : .primary
                            )
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }

        private var mealsSummaryView: some View {
            VStack {
                Text("Meals")
                    .font(.previewHeadline)
                    .padding(.top, 20)
                    .padding(.bottom, 15)

                mealIntervalPicker
                    .padding(.bottom, 10)

                servingsView
                    .padding(.horizontal, 23)

                caloriesView
                    .padding(.horizontal, 23)

                carbNutrientsView
                    .padding(.horizontal, 23)
                    .padding(.bottom, (savedMicronutrients.isEmpty && !otherMacros) ? 10 : 0)

                if !(savedMicronutrients.isEmpty && !otherMacros) {
                    micronutrientToggle

                    if displayAllNutrients {
                        micronutrientsAndMoreView
                            .padding(.horizontal, 23)
                            .background(Color(.systemGray5))
                    }
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
        }

        private var micronutrientToggle: some View {
            Button {
                displayAllNutrients.toggle()
            } label: {
                Label(
                    micronutrientTitle(),
                    systemImage: "pills.fill"
                )
                .font(.caption.weight(.semibold))
                .labelStyle(.titleAndIcon)
                .padding(.vertical, 10)
                .padding(.leading, 20)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .buttonStyle(.borderless)
            .foregroundStyle(.blue)
            .padding(.bottom, !displayAllNutrients ? 20 : 10)
        }

        private var caloriesView: some View {
            HStack {
                Text("Kilo Calories")
                Spacer()
                Text(
                    Self.tirFormatter.string(
                        from: displayedCalories as NSNumber
                    ) ?? ""
                )
            }
            .foregroundStyle(.secondary)
        }

        private var servingsView: some View {
            HStack {
                Text("Servings")
                Spacer()
                Text(
                    Self.tirFormatter.string(
                        from: displayedServings as NSNumber
                    ) ?? ""
                )
            }
            .foregroundStyle(.secondary)
        }

        private var carbNutrientsView: some View {
            HStack {
                Text("Carbs")
                Spacer()
                Text(
                    Self.tirFormatter.string(
                        from: displayedCarbs as NSNumber
                    ) ?? ""
                )
            }
            .foregroundStyle(.secondary)
        }

        private var otherMacroNutrientsView: some View {
            VStack {
                if state.mealData.fat > 0 {
                    micronutrientRow(
                        "Fat",
                        value: displayedFat,
                        unit: "g",
                        formatter: Self.tirFormatter
                    )
                }

                if state.mealData.protein > 0 {
                    micronutrientRow(
                        "Protein",
                        value: displayedProtein,
                        unit: "g",
                        progress: MicronutrientProgress.progress(
                            nutrient: .protein,
                            amount: NSDecimalNumber(decimal: displayedProtein).doubleValue,
                            age: state.individual.age,
                            sex: state.individual.sex
                        ),
                        formatter: Self.tirFormatter
                    )
                }

                if state.mealData.fiber > 0 {
                    micronutrientRow(
                        "Fiber",
                        value: displayedFiber,
                        unit: "g",
                        progress: MicronutrientProgress.progress(
                            nutrient: .fiber,
                            amount: NSDecimalNumber(decimal: displayedFiber).doubleValue,
                            age: state.individual.age,
                            sex: state.individual.sex
                        ),
                        formatter: Self.tirFormatter
                    )
                }
            }
            .foregroundStyle(.secondary)
            .font(.callout)
        }

        private var micronutrientsAndMoreView: some View {
            VStack(spacing: 4) {
                otherMacroNutrientsView
                    .padding(.bottom, otherMacros ? 10 : 0)

                ForEach(savedMicronutrients, id: \.nutrient) { item in
                    let value = state.mealData.averaged(item.amount)

                    micronutrientRow(
                        item.nutrient.displayName,
                        value: value,
                        unit: item.nutrient.unit,
                        progress: MicronutrientProgress.progress(
                            nutrient: item.nutrient,
                            amount: NSDecimalNumber(decimal: value).doubleValue,
                            age: state.individual.age,
                            sex: state.individual.sex
                        ),
                        formatter: Self.targetFormatter
                    )
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.top, 10)
            .padding(.bottom, 30)
        }

        private func micronutrientRow(
            _ title: String,
            value: Decimal,
            unit: String,
            progress: NutrientProgress? = nil,
            formatter: NumberFormatter
        ) -> some View {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(NSLocalizedString(title, comment: ""))

                    Spacer()

                    if let progress {
                        Text("\(Int(progress.percent.rounded())) %")
                            .foregroundStyle(progress.color)
                    }

                    Text(formatter.string(from: NSDecimalNumber(decimal: value)) ?? "")

                    Text(NSLocalizedString(unit, comment: ""))
                }

                if let progress {
                    NutrientProgressBar(progress: progress)
                }
            }
        }

        private var otherMacros: Bool {
            state.mealData.fat > 0 || state.mealData.protein > 0 || state.mealData.fiber > 0
        }

        private func countOtherMacros() -> Int {
            var total = 0
            total += state.mealData.fat > 0 ? 1 : 0
            total += state.mealData.protein > 0 ? 1 : 0
            total += state.mealData.fiber > 0 ? 1 : 0
            return total
        }

        private var nutrientsCount: Int {
            state.mealData.micronutrients.count + countOtherMacros()
        }

        private func micronutrientTitle() -> String {
            let count = state.mealData.additionalNutrients + countOtherMacros()

            guard count > 0 else {
                return String.empty
            }

            guard count > 1 else {
                return "\(count) " + NSLocalizedString("more nutrient", comment: "")
            }

            return "\(count) " + NSLocalizedString("more nutrients", comment: "")
        }

        /// Currently constant. The Average Day Title
        private var intervalTitle: String { "Day" }

        private var displayedServings: Decimal {
            state.mealData.averaged(state.mealData.servings)
        }

        private var displayedCarbs: Decimal {
            state.mealData.averaged(state.mealData.carbs)
        }

        private var displayedFat: Decimal {
            state.mealData.averaged(state.mealData.fat)
        }

        private var displayedProtein: Decimal {
            state.mealData.averaged(state.mealData.protein)
        }

        private var displayedFiber: Decimal {
            state.mealData.averaged(state.mealData.fiber)
        }

        private var displayedCalories: Decimal {
            state.mealData.averaged(state.mealData.kcal)
        }

        private var savedMicronutrients: [(nutrient: MicroNutrient, amount: Decimal)] {
            state.mealData.micronutrients
                .filter { $0.value > 0 }
                .sorted {
                    MicronutrientProgress.progress(
                        nutrient: $0.key,
                        amount: NSDecimalNumber(decimal: $0.value).doubleValue,
                        age: state.individual.age,
                        sex: state.individual.sex
                    ).percent
                        >
                        MicronutrientProgress.progress(
                            nutrient: $1.key,
                            amount: NSDecimalNumber(decimal: $1.value).doubleValue,
                            age: state.individual.age,
                            sex: state.individual.sex
                        ).percent
                }
                .map { ($0.key, $0.value) }
        }

        /// Meal Summary Frame Height
        private var frameHeight: CGFloat {
            CGFloat(
                200 +
                    ((state.mealData.micronutrients.isEmpty && !otherMacros) ? 0 : 53) +
                    (displayAllNutrients && state.mealData.micronutrients.isEmpty ? 43 : displayAllNutrients ? 64 : 0) +
                    (displayAllNutrients ? 1 : 0) * nutrientsCount * 31
            )
        }

        private func enabled() -> Bool {
            state.overrideAutoISF == true
        }

        private func disabled() -> Bool {
            state.overrideAutoISF == false
        }

        /// The tapped card's blur and spinner, while the statistics screen opens. Cleared by its own task: nothing
        /// else re-renders Home at the moment a time-based expiry would pass, so the spinner would stay
        private func timeIsNowLoop() {
            animateLoop = true
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.5))
                animateLoop = false
            }
        }

        private func timeIsNowTIR() {
            animateTIR = true
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.5))
                animateTIR = false
            }
        }

        private var animation: any View {
            ActivityIndicator(isAnimating: .constant(true), style: .large)
        }

        private var shouldHideBottomBar: Bool {
            // Show the bar at the top even while deceleration or rubber-banding finishes.
            !state.dontHideButtons && isBottomBarHidden && homeScrollOffset < -1
        }

        private var bottomBarAnimation: Animation? {
            reduceMotion ? nil : .easeInOut(duration: 0.2)
        }

        private func mainContent(_ geo: GeometryProxy) -> some View {
            VStack(spacing: 0) {
                headerView(geo)
                versionBanner
                ScrollView {
                    VStack {
                        chart(geo)
                        timeSetting
                            .overlay { isfView }
                            // Reserve toolbar clearance at the top, then consume it as the user scrolls.
                            .padding(.bottom, usesBottomBar ? max(0, bottomActionBarHeight + min(0, homeScrollOffset)) : 0)

                        if !state.data.glucose.isEmpty {
                            preview.padding(.top, 15)
                        }

                        loopPreview.padding(.vertical, 15)

                        if state.showCOBChart {
                            activeCOBView.padding(.bottom, 15)
                        }

                        if state.showIOBChart {
                            activeIOBView.padding(.bottom, 15)
                        }

                        insulinView.padding(.bottom, 15)
                        mealsView.padding(.bottom, 15)
                    }
                    .frame(maxWidth: .infinity)
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.frame(in: .named("HomeScrollView")).minY
                    } action: { scrollPosition in
                        homeScrollOffset = scrollPosition
                        let showsGlucose = scrollPosition < -550 &&
                            (state.showIOBChart || state.showCOBChart) && !state.skipGlucoseChart
                        if displayGlucose != showsGlucose {
                            withAnimation(.easeOut(duration: showsGlucose ? 0.3 : 0.2)) {
                                displayGlucose = showsGlucose
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .coordinateSpace(name: "HomeScrollView")
                .modifier(HomeScrollActivityModifier(isScrolling: $isBottomBarHidden, scrollOffset: homeScrollOffset))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }

        var body: some View {
            GeometryReader { geo in
                actionBarLayout(
                    for: mainContent(geo)
                        .background(
                            colorScheme == .light ?
                                IAPSconfig.homeViewBackgroundLight :
                                IAPSconfig.homeViewBackgrundDark
                        )
                        .ignoresSafeArea(edges: .top)
                        .overlay {
                            BolusProgressOverlay(
                                cancel: state.cancelBolus
                            )
                        },
                    isOverride: state.latestOverride?.enabled ?? false,
                    isTarget: state.tempTarget != nil
                )
                .onChange(of: scenePhase) {
                    if scenePhase == .active {
                        checkBuildExpiration()
                        state.refreshVersionNotice()
                    }
                }
            }
            .onAppear {
                checkBuildExpiration()
                // After the expiration check, so the chained alert binding below sees it first.
                state.refreshVersionNotice()
            }
            .alert(
                expirationAlertTitle,
                isPresented: $showExpirationAlert
            ) {
                Button("OK", role: .cancel) {}
                Button("More Info") {
                    if let url = URL(string: "https://github.com/Artificial-Pancreas/iAPS/releases") {
                        UIApplication.shared.open(url)
                    }
                }
            } message: {
                Text(expirationAlertMessage)
            }
            .alert(
                NSLocalizedString("Update available", comment: "Title of the newer-release alert on Home"),
                // Held back while the build-expiration alert is up: two alerts flagged in the same
                // cycle would leave one unpresented with its binding still true. Once the expiration
                // alert is dismissed this binding turns true and the version alert follows.
                isPresented: Binding(
                    get: { state.showVersionAlert && !showExpirationAlert },
                    // Acknowledged only by the buttons: SwiftUI also writes false when it tears the alert
                    // down because the getter turned false, and that must not count as seen.
                    set: { _ in }
                )
            ) {
                Button(NSLocalizedString("Later", comment: "Dismiss the newer-release alert"), role: .cancel) {
                    state.acknowledgeVersionAlert()
                }
                Button(NSLocalizedString("What's new", comment: "Open the release highlights page")) {
                    state.acknowledgeVersionAlert()
                    // The page leads with the releases this build has not run yet.
                    var components = URLComponents(string: "https://open-iaps.app/whats-new")
                    components?.queryItems = [URLQueryItem(name: "from", value: state.versionNumber)]
                    if let url = components?.url {
                        UIApplication.shared.open(url)
                    }
                }
            } message: {
                Text(String(
                    format: NSLocalizedString(
                        "iAPS %@ is available. You are running %@. Releases carry dosing and safety fixes; see what changed before you update.",
                        comment: "Body of the newer-release alert, %1$@ new version, %2$@ running version"
                    ),
                    state.newerVersion ?? "", state.versionNumber
                ))
            }
            .navigationTitle("Home")
            .navigationBarHidden(true)
            .ignoresSafeArea(.keyboard)
            .sheet(isPresented: $displayAutoHistory) {
                AutoISFHistoryView(units: state.data.units)
                    .environment(\.colorScheme, colorScheme)
            }
            .sheet(isPresented: $displayDynamicHistory) {
                DynamicHistoryView(units: state.data.units)
                    .environment(\.colorScheme, colorScheme)
            }
            .popup(isPresented: state.isStatusPopupPresented, alignment: .bottom, direction: .bottom) {
                popup
                    .padding()
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.popUpGray)
                    )
                    .onTapGesture {
                        state.isStatusPopupPresented = false
                    }
                    .gesture(
                        DragGesture(minimumDistance: 10, coordinateSpace: .local)
                            .onEnded { value in
                                if value.translation.height < 0 {
                                    state.isStatusPopupPresented = false
                                }
                            }
                    )
            }
        }

        /// A thin strip under the header while a newer release is published: tap to open
        /// Settings (where the version line lives), × to hide it until the next release.
        @ViewBuilder private var versionBanner: some View {
            if state.showVersionBanner, let newer = state.newerVersion {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.up.circle.fill")
                    Text(String(
                        format: NSLocalizedString(
                            "iAPS %@ is available. You are running %@.",
                            comment: "Home banner, %1$@ new version, %2$@ running version"
                        ),
                        newer, state.versionNumber
                    ))
                        .font(.footnote)
                        .lineLimit(2)
                    Spacer()
                    Button { state.dismissVersionBanner() } label: {
                        Image(systemName: "xmark").font(.footnote.bold())
                    }
                    .accessibilityLabel(NSLocalizedString("Dismiss", comment: "Hide the newer-release banner"))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.9))
                .foregroundColor(.white)
                .contentShape(Rectangle())
                .onTapGesture { state.showModal(for: .settings) }
            }
        }

        private func checkBuildExpiration() {
            let manager = BuildExpirationManager.shared
            guard manager.shouldShowAlert else { return }
            manager.markAlertShown()
            expirationAlertTitle = manager.alertTitle
            expirationAlertMessage = manager.alertMessage
            showExpirationAlert = true
        }

        private var popup: some View {
            VStack(alignment: .leading, spacing: 4) {
                Text(state.statusTitle).font(.suggestionHeadline).foregroundColor(.white)
                    .padding(.bottom, 4)
                if let suggestion = state.data.suggestion {
                    TagCloudView(tags: suggestion.reasonParts).animation(.none, value: false)

                    Text(suggestion.reasonConclusion.capitalizingFirstLetter()).font(.suggestionSmallParts)
                        .foregroundColor(.white)
                } else {
                    Text("No suggestion found").font(.suggestionHeadline).foregroundColor(.white)
                }
                LastLoopErrorView(suggestion: state.data.suggestion)
            }
        }

        // Tab bar buttons
        @ViewBuilder private func actionBarLayout<Content: View>(
            for content: Content,
            isOverride: Bool,
            isTarget: Bool
        ) -> some View {
            if #available(iOS 27.1, *) {
                ToolbarEdgeActionBarLayout(
                    content: content,
                    verticalBar: { verticalActionBar(isOverride: isOverride, isTarget: isTarget) },
                    bottomBar: { bottomActionBar(isOverride: isOverride, isTarget: isTarget) }
                )
            } else {
                content
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        bottomActionBar(isOverride: isOverride, isTarget: isTarget)
                    }
            }
        }

        private func verticalActionBar(isOverride: Bool, isTarget: Bool) -> some View {
            VStack(spacing: 20) {
                actionBarItems(isOverride: isOverride, isTarget: isTarget)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .padding(.horizontal, 8)
            .padding(.vertical, 10)
            .background(.bar, in: RoundedRectangle(cornerRadius: 16))
        }

        private func bottomActionBar(isOverride: Bool, isTarget: Bool) -> some View {
            HStack(spacing: 0) {
                actionBarItems(isOverride: isOverride, isTarget: isTarget)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .padding(5)
            .modifier(BottomActionBarBackground(glass: state.glassButtonBar, colorScheme: colorScheme))
            .opacity(shouldHideBottomBar ? 0 : 1)
            .allowsHitTesting(!shouldHideBottomBar)
            .accessibilityHidden(shouldHideBottomBar)
            .animation(bottomBarAnimation, value: shouldHideBottomBar)
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { height in
                bottomActionBarHeight = height
            }
        }

        private func carbTabItem() -> some View {
            ToolbarEdgeAwareButton { showAddCarbs(mode: .meal) } icon: {
                ZStack(alignment: .topTrailing) {
                    tabBarSymbol("fork.knife", color: colorScheme == .dark ? .loopYellow : .orange)
                    carbRequirementBadge
                        .offset(
                            x: ((state.carbsRequired ?? 0) > 99 ? 10 : 5) + (usesBottomBar ? 6 : 0),
                            y: -10
                        )
                }
            }
            .contextMenu {
                carbModeButton("Meal Presets", systemImage: "menucard", mode: .presets)
                carbModeButton("Barcode", systemImage: "barcode.viewfinder", mode: .barcode)
                if state.ai {
                    carbModeButton("AI Image Analysis", systemImage: "photo.badge.magnifyingglass", mode: .image)
                    carbModeButton("Voice Input", systemImage: "mic.fill", mode: .voice)
                }
                carbModeButton("Add Meal", systemImage: "birthday.cake", mode: .meal)
            }
        }

        @ViewBuilder private var carbRequirementBadge: some View {
            if let carbsReq = state.carbsRequired {
                Text(Self.numberFormatter.string(from: carbsReq as NSNumber) ?? "")
                    .font(.caption2)
                    .foregroundStyle(.white)
                    .padding(4)
                    .background(Circle().fill(Color.red))
            }
        }

        private func bolusTabItem() -> some View {
            let bolusInProgress = appUIState.bolusProgress != nil

            return ToolbarEdgeAwareButton {
                // The pump manager is asked on the tap; the published progress only styles the icon.
                if state.pumpIsBolusing() {
                    showBolusActiveAlert = true
                } else {
                    state.showModal(for: .bolus(waitForSuggestion: state.useCalc))
                }
            } icon: {
                tabBarSymbol(
                    bolusInProgress ? "syringe.fill" : "syringe",
                    color: .insulin,
                    active: bolusInProgress
                )
            }
            .confirmationDialog("Bolus already in Progress", isPresented: $showBolusActiveAlert) {
                Button("Bolus already in Progress!", role: .destructive) {
                    showBolusActiveAlert = false
                }
            }
        }

        private func manualTempTabItem() -> some View {
            ToolbarEdgeAwareButton { state.showModal(for: .manualTempBasal) } icon: {
                Image("bolus1")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 22, height: 22)
                    .foregroundStyle(usesBottomBar ? Color.insulin : Color.primary)
            }
        }

        private func profileTabItem(isOverride: Bool) -> some View {
            ToolbarEdgeAwareButton {
                isOverride ? showCancelAlert.toggle() : state.showModal(for: .overrideProfilesConfig)
            } icon: {
                tabBarSymbol(
                    isOverride ? "person.fill" : "person",
                    color: .purple,
                    active: isOverride
                )
            }
            .confirmationDialog("Cancel Profile Override", isPresented: $showCancelAlert) {
                Button("Cancel Profile Override", role: .destructive) {
                    state.cancelActiveOverride()
                    triggerUpdate.toggle()
                }
            }
            // Give the long press precedence over the button's normal tap action.
            .highPriorityGesture(
                LongPressGesture()
                    .onEnded { _ in
                        state.showModal(for: .overrideProfilesConfig)
                    }
            )
        }

        private func tempTargetTabItem(isTarget: Bool) -> some View {
            ToolbarEdgeAwareButton {
                isTarget ? showCancelTTAlert.toggle() : state.showModal(for: .addTempTarget)
            } icon: {
                tabBarSymbol("target", color: .loopGreen, active: isTarget)
            }
            .confirmationDialog("Cancel Temporary Target", isPresented: $showCancelTTAlert) {
                Button("Cancel Temporary Target", role: .destructive) {
                    state.cancelTempTarget()
                }
            }
            .onLongPressGesture { state.showModal(for: .addTempTarget) }
        }

        private func settingsTabItem() -> some View {
            ToolbarEdgeAwareButton { state.showModal(for: .settings) } icon: {
                tabBarSymbol("gear", color: .gray)
            }
        }

        private func showAddCarbs(mode: MealMode.Mode) {
            state.showModal(for: .addCarbs(override: false, mode: mode))
        }

        private func carbModeButton(_ title: String, systemImage: String, mode: MealMode.Mode) -> some View {
            Button { showAddCarbs(mode: mode) } label: {
                Label(title, systemImage: systemImage)
            }
        }

        /// Custom tabBar symbols. active: Bool indicating activated button.
        private func tabBarSymbol(_ systemName: String, color: Color, active: Bool = false) -> some View {
            let symbolColor: Color = usesBottomBar ? color : .primary
            return Image(systemName: systemName)
                .resizable()
                .symbolRenderingMode(.hierarchical)
                .scaledToFit()
                .fontWeight(.medium)
                .frame(width: 22, height: 22)
                .foregroundStyle(symbolColor)
                .background {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(symbolColor.opacity(active ? 0.15 : 0))
                        .frame(width: 40, height: 40)
                }
        }

        private func isIphoneDuoScreen(for geo: GeometryProxy) -> Bool {
            geo.size.width * 1.7 > geo.size.height
        }

        @ViewBuilder private func actionBarItems(isOverride: Bool, isTarget: Bool) -> some View {
            if state.carbButton {
                carbTabItem()
                    .accessibilityLabel("Add Carbs")
            }

            bolusTabItem()
                .accessibilityLabel(appUIState.bolusProgress == nil ? "Bolus" : "Bolus in Progress")

            if state.allowManualTemp {
                manualTempTabItem()
                    .accessibilityLabel("Manual Temporary Basal")
            }

            if state.profileButton {
                profileTabItem(isOverride: isOverride)
                    .accessibilityLabel(isOverride ? "Cancel Profile Override" : "Profile Override")
            }

            if state.useTargetButton {
                tempTargetTabItem(isTarget: isTarget)
                    .accessibilityLabel(isTarget ? "Cancel Temporary Target" : "Temporary Target")
            }

            settingsTabItem()
                .accessibilityLabel("Settings")
        }
    }
}

private struct BolusProgressOverlay: View {
    let cancel: () -> Void

    @Environment(AppUIState.self) private var appUIState
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private static let formatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 1
        return formatter
    }()

    var body: some View {
        if let progress = appUIState.bolusProgress, let amount = appUIState.bolusAmount {
            ZStack {
                RoundedRectangle(cornerRadius: 15)
                    .fill(.clear)
                    .glassEffectWhenAvailable(
                        reduceTransparency ? .regular : .clear,
                        in: RoundedRectangle(cornerRadius: 15)
                    )
                    .frame(maxWidth: 320, maxHeight: cancelOutcome == nil ? 90 : 110)
                bolusProgressView(progress: progress, amount: amount)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .offset(y: -80)
        } else if let amount = appUIState.bolusStarting {
            // the pump reports .initiating: no dose and no progress yet
            ZStack {
                RoundedRectangle(cornerRadius: 15)
                    .fill(.clear)
                    .glassEffectWhenAvailable(
                        reduceTransparency ? .regular : .clear,
                        in: RoundedRectangle(cornerRadius: 15)
                    )
                    .frame(maxWidth: 320, maxHeight: 50)
                HStack {
                    Text(NSLocalizedString("Starting bolus", comment: "Bolus progress bar title while the pump starts the bolus"))
                    Text(amount.formatted() + NSLocalizedString(" U", comment: ""))
                    ProgressView()
                }
                .frame(width: 250, height: 25).font(.bolusProgressBarFont)
                .dynamicTypeSize(...DynamicTypeSize.large)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .offset(y: -80)
        }
    }

    private func bolusProgressView(progress: Decimal, amount: Decimal) -> some View {
        // the pump is canceling this bolus, or a cancel from iAPS is running (shown at once, before the pump reports it)
        let canceling = appUIState.bolusCanceling || appUIState.bolusCancelInFlight
        let outcome = cancelOutcome
        return ZStack {
            VStack {
                HStack {
                    let bolused = Self.formatter.string(from: (amount * progress) as NSNumber) ?? ""
                    if canceling {
                        Text(NSLocalizedString(
                            "Cancelling",
                            comment: "Bolus progress bar title while the pump cancels the bolus"
                        ))
                    } else {
                        Text("Bolusing")
                    }
                    Text(
                        bolused + " " + NSLocalizedString("of", comment: "") + " " + amount
                            .formatted() + NSLocalizedString(" U", comment: "")
                    )
                }.frame(width: 250, height: 25).font(.bolusProgressBarFont)
                VStack(spacing: 4) {
                    HStack(alignment: .bottom, spacing: 5) {
                        ProgressView(value: Double(progress)).progressViewStyle(BolusProgressViewStyle())
                            .overlay {
                                Image(systemName: "pause.fill")
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, .blue)
                                    .font(.bolusProgressStopFont)
                                    .opacity(appUIState.bolusCancelInFlight ? 0.4 : 1)
                            }
                    }
                    if let outcome {
                        Text(cancelOutcomeText(outcome)).font(.caption).foregroundStyle(.orange)
                    }
                }
                // a tap (also on the message) clears the message and sends a fresh cancel
                .onTapGesture { cancel() }
                // one cancel at a time: tappable again once it has failed (APSManager drops a tap while one is running);
                // not on a bar whose bolus has ended (only lingering): nothing to retry
                .allowsHitTesting(!appUIState.bolusCancelInFlight && outcome?.bolusEnded != true)
            }
            .dynamicTypeSize(...DynamicTypeSize.large)
            .padding(.bottom, 8)
        }
    }

    // never next to a newer cancel in flight (its "Cancelling" says what's going on)
    private var cancelOutcome: BolusCancelOutcome? {
        appUIState.bolusCancelInFlight ? nil : appUIState.bolusCancelOutcome
    }

    private func cancelOutcomeText(_ outcome: BolusCancelOutcome) -> String {
        switch (outcome.kind, outcome.bolusEnded) {
        case (.failed, false):
            return NSLocalizedString("Cancel failed - tap to retry", comment: "Bolus progress bar: the bolus cancel failed")
        case (.notConfirmed, false):
            return NSLocalizedString(
                "Cancel not confirmed - tap to retry",
                comment: "Bolus progress bar: the pump didn't confirm the bolus cancel in time"
            )
        case (.failed, true):
            return NSLocalizedString(
                "Cancel failed - check the pump",
                comment: "Bolus progress bar: the bolus cancel failed, and the bolus has ended since"
            )
        case (.notConfirmed, true):
            return NSLocalizedString(
                "Cancel not confirmed - check the pump",
                comment: "Bolus progress bar: the pump didn't confirm the bolus cancel in time, and the bolus has ended since"
            )
        }
    }
}

private struct LastLoopErrorView: View {
    @Environment(AppUIState.self) private var appUIState
    let suggestion: Suggestion?

    private static let dateFormatter = {
        let dateFormatter = DateFormatter()
        dateFormatter.timeStyle = .short
        return dateFormatter
    }()

    var body: some View {
        if let lastLoopError = appUIState.lastLoopError {
            Text(NSLocalizedString("Status at", comment: "") + " " + Self.dateFormatter.string(from: lastLoopError.date))
                .foregroundColor(.white)
                .font(.suggestionError)
                .padding(.bottom, 4)
                .padding(.top, 8)
            Text(
                lastLoopError.error
            ).font(.suggestionError).fontWeight(.semibold).foregroundColor(.orange)
        } else if let suggestion, (suggestion.bg ?? 100) == 400 {
            Text("Invalid CGM reading (HIGH).").font(.suggestionError).bold().foregroundColor(.loopRed).padding(.top, 8)
            Text("SMBs and High Temps Disabled.").font(.suggestionParts).foregroundColor(.white).padding(.bottom, 4)
        }
    }
}

private struct TempBasalView: View {
    @Environment(AppUIState.self) private var appUIState
    let pumpSuspended: Bool
    let tempRate: Decimal?
    let tempRateEndDate: Date?
    /// the basal profile's rate at `timerDate`, nil without a profile
    let scheduledRate: Decimal?
    let timerDate: Date

    private static let numberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 2
        return formatter
    }()

    var body: some View {
        HStack {
            if pumpSuspended {
                Text("Pump suspended")
                    .font(.extraSmall).bold().foregroundColor(.loopGray)
            } else {
                // the scheduled rate is the profile's value, not one the pump confirmed: it is shown apart from a running temp
                Text(basalString)
                    .font(.statusFont).bold()
                    .foregroundColor(runningTempRate != nil ? .insulin : .secondary)
            }
        }
    }

    /// the temp basal's rate while it runs
    private var runningTempRate: Decimal? {
        guard let tempRate, let tempRateEndDate, timerDate < tempRateEndDate else { return nil }
        return tempRate
    }

    var basalString: String {
        let unit = NSLocalizedString(" U/hr", comment: "Unit per hour with space")
        if let tempRate = runningTempRate {
            let rateString = Self.numberFormatter.string(from: tempRate as NSNumber) ?? "0"
            var manualBasalString = ""

            if appUIState.manualTempBasal {
                manualBasalString = NSLocalizedString(
                    " Manual",
                    comment: "Manual Temp basal"
                )
            }
            return rateString + " " + unit + manualBasalString
        }
        guard let scheduledRate else {
            return "?" + unit
        }
        let rateString = Self.numberFormatter.string(from: scheduledRate as NSNumber) ?? "0"
        return rateString + " " + unit
    }
}

private struct HomeScrollActivityModifier: ViewModifier {
    @Binding var isScrolling: Bool
    let scrollOffset: CGFloat
    @State private var scrollEndTask: Task<Void, Never>?

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .onScrollPhaseChange { _, phase in
                    // Programmatic scrolling must not hide the bar when returning to the top.
                    isScrolling = phase == .interacting || phase == .decelerating
                }
                .onDisappear {
                    isScrolling = false
                }
        } else {
            // Earlier systems infer the end of scrolling from a pause in offset changes.
            content
                .onChange(of: scrollOffset) { _, _ in
                    scrollEndTask?.cancel()
                    isScrolling = true
                    scrollEndTask = Task { @MainActor in
                        do {
                            try await Task.sleep(for: .milliseconds(180))
                            isScrolling = false
                        } catch {}
                    }
                }
                .onDisappear {
                    scrollEndTask?.cancel()
                    scrollEndTask = nil
                    isScrolling = false
                }
        }
    }
}

/// Glass only where the system provides it; otherwise the material background with a border.
private struct BottomActionBarBackground: ViewModifier {
    let glass: Bool
    let colorScheme: ColorScheme

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), glass {
            content.glassEffectWhenAvailable(.regular, in: RoundedRectangle(cornerRadius: 16))
        } else {
            content.background {
                let shape = RoundedRectangle(cornerRadius: 16)
                shape
                    .fill(.ultraThickMaterial)
                    .overlay {
                        shape.strokeBorder(
                            colorScheme == .light ? Color.white : Color.black.opacity(0.8),
                            lineWidth: colorScheme == .light ? 1 : 0.6
                        )
                    }
                    .allowsHitTesting(false)
            }
        }
    }
}
