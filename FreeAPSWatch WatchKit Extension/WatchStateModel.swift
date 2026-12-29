import Combine
import Foundation
import SwiftUI
import WatchConnectivity

enum AwConfig: String, CaseIterable, Identifiable, Codable {
    var id: String { rawValue }
    case HR
    case BGTarget
    case steps
    case isf
    case override
}

class WatchStateModel: NSObject, ObservableObject {
    var session: WCSession

    /// placeholders until the first state arrives; `glucoseGlance` never draws them as a reading
    @Published var glucose = WatchGlucoseGlance.placeholder
    @Published var trend = ""
    @Published var delta = WatchGlucoseGlance.placeholder
    @Published var lastLoopDate: Date?
    @Published var glucoseDate: Date?
    @Published var bolusIncrement: Decimal?
    @Published var maxCOB: Decimal?
    @Published var maxBolus: Decimal?
    @Published var bolusRecommended: Decimal?
    @Published var carbsRequired: Decimal?
    @Published var iob: Decimal?
    @Published var cob: Decimal?
    @Published var tempTargets: [TempTargetWatchPreset] = []
    @Published var overrides: [OverridePresets_] = []
    @Published var bolusAfterCarbs = true
    @Published var isCarbsViewActive = false
    @Published var isOverridesViewActive = false
    @Published var isTempTargetViewActive = false
    /// a text for the user after a treatment the phone could not take, shown as an alert
    @Published var treatmentNotice: String?
    /// nil from an older phone app; then the stored snapshot's units
    @Published var glucoseMmol: Bool?
    /// nil without one or from an older phone app
    @Published var runningTempTarget: WatchRunningTempTarget?
    /// overrides go up to 400 % instead of 200 %, as set on the phone
    @Published var extendedOverrides = false
    @Published var isBolusViewActive = false
    @Published var displayOnWatch: AwConfig = .BGTarget
    @Published var displayFatAndProteinOnWatch = false
    @Published var confirmBolusFaster = false
    @Published var useNewCalc = false
    @Published var eventualBG = ""
    @Published var profilesOrTempTargets = true
    @Published var isConfirmationViewActive = false {
        didSet {
            confirmationTimeout = nil
            if isConfirmationViewActive {
                confirmationTimeout = Just(())
                    .delay(for: 30, scheduler: DispatchQueue.main)
                    .sink {
                        WKInterfaceDevice.current().play(.retry)
                        self.isConfirmationViewActive = false
                    }
            }
        }
    }

    @Published var isConfirmationBolusViewActive = false
    @Published var confirmationSuccess: Bool?
    @Published var lastUpdate: Date = .distantPast
    /// the screens' "now": the root's tick advances it, and becoming active and new data set it at once
    @Published var timerDate = Date()
    @Published var pendingBolus: Double?
    @Published var isf: Decimal?
    @Published var override: String?
    @Published var target: Decimal?
    @Published var carbRatio: Decimal?
    @Published var eventualGlucose: Decimal?
    @Published var deltaBG: Decimal?
    @Published var minPredBG: Decimal?
    /// the basal and the latest automatic bolus; nil before a state that has them
    @Published var dosing: WatchDosing?
    /// boluses and temp basals for the charts; nil from an older phone app
    @Published var chartTreatments: GlucoseChartTreatments?
    /// chart on the main screen; the last value received, so the layout does not jump at launch
    @Published var showChart = UserDefaults.standard.object(forKey: WatchStateModel.showChartKey) as? Bool ?? true
    /// the stored complication snapshot, which also feeds the app's charts
    @Published var complication: ComplicationSnapshot? = ComplicationStore.read()
    /// the sensor the watch reads itself (`DirectSensorHost`)
    @Published var directSensor: DirectSensorDisplayState?
    @Published var isDirectSensorViewActive = false
    /// save workouts to Health; the last value received, so a workout that ends before the phone answers follows it
    @Published var saveWorkouts = UserDefaults.standard.bool(forKey: WatchStateModel.saveWorkoutsKey)
    /// the second item under the chart; the last value received, so the layout does not jump at launch
    @Published var secondDisplay = UserDefaults.standard.string(forKey: WatchStateModel.secondDisplayKey)
        .flatMap(WatchDisplayItem.init(rawValue:)) ?? .empty

    /// the delta in the glucose rows; the last value received, so the layout does not jump at launch
    @Published var showsDelta = UserDefaults.standard.bool(forKey: WatchStateModel.showDeltaKey)
    /// the eventual glucose over the chart; the last value received
    @Published var showsEventual = UserDefaults.standard.object(forKey: WatchStateModel.showEventualKey) as? Bool ?? true

    /// the main page's button; the last values received
    @Published var quickAction = WatchQuickAction(
        stored: UserDefaults.standard.string(forKey: WatchStateModel.quickActionKey)
    )
    @Published var quickActionTrigger = WatchQuickActionTrigger(
        stored: UserDefaults.standard.string(forKey: WatchStateModel.quickActionTriggerKey)
    )

    private static let showChartKey = "showChart"
    private static let showDeltaKey = "showDelta"
    private static let showEventualKey = "showEventual"
    private static let secondDisplayKey = "secondDisplay"
    private static let quickActionKey = "quickAction"
    private static let quickActionTriggerKey = "quickActionTrigger"
    /// read by `WorkoutManager` when a workout ends
    static let saveWorkoutsKey = "saveWorkouts"

    private var lifetime = Set<AnyCancellable>()
    private var confirmationTimeout: AnyCancellable?
    let timer = Timer.publish(every: 10, on: .main, in: .common).autoconnect()

    init(session: WCSession = .default) {
        self.session = session
        super.init()

        session.delegate = self
        session.activate()
    }

    /// the chart setting is on and there are readings to draw
    var showsChartLayout: Bool {
        showChart && complication?.readings != nil
    }

    /// the items under the chart, each once
    var chartItems: [WatchDisplayItem] {
        WatchDisplayItem.chartItems(first: displayOnWatch, second: secondDisplay)
    }

    /// what the treatments page and the action buttons offer; the quick-action button does not depend on it
    var availableEntryScreens: [WatchEntryScreen] {
        WatchEntryScreen.available(usesTempTargets: profilesOrTempTargets)
    }

    var quickButton: WatchQuickButton? {
        WatchQuickButton(action: quickAction, trigger: quickActionTrigger)
    }

    /// the app root presents it as a sheet
    func open(_ screen: WatchEntryScreen) {
        switch screen {
        case .carbs: isCarbsViewActive = true
        case .tempTargets: isTempTargetViewActive = true
        case .overrides: isOverridesViewActive = true
        case .bolus: isBolusViewActive = true
        }
    }

    func addMeal(_ carbs: Int, fat: Int, protein: Int) {
        confirmationSuccess = nil
        isConfirmationViewActive = true
        isCarbsViewActive = false
        session.sendMessage(["carbs": carbs, "fat": fat, "protein": protein], replyHandler: { reply in
            self.completionHandler(reply)
            if let ok = reply["confirmation"] as? Bool, ok, self.bolusAfterCarbs {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    self.isBolusViewActive = true
                }
            }
        }) { error in
            print(error.localizedDescription)
            DispatchQueue.main.async {
                self.confirmation(false)
            }
        }
    }

    func enactTempTarget(id: String) {
        confirmationSuccess = nil
        isConfirmationViewActive = true
        isTempTargetViewActive = false
        session.sendMessage(["tempTarget": id], replyHandler: completionHandler) { error in
            print(error.localizedDescription)
            DispatchQueue.main.async {
                self.confirmation(false)
            }
        }
    }

    /// the phone's units, as the stored snapshot has them before a state arrives; mg/dL without either
    var usesMmol: Bool {
        glucoseMmol ?? complication?.mmol ?? false
    }

    /// Sends a temp target entered on the watch; an older phone app answers without knowing it, which the user is told.
    func enactCustomTempTarget(_ entry: WatchCustomTempTarget) {
        confirmationSuccess = nil
        isConfirmationViewActive = true
        isTempTargetViewActive = false
        session.sendMessage(entry.message, replyHandler: { reply in
            let outcome = WatchCustomTempTarget.Outcome(reply: reply)
            DispatchQueue.main.async {
                self.confirmation(outcome == .confirmed)
                if outcome == .phoneTooOld {
                    self.treatmentNotice = "Update iAPS on the iPhone to set a temp target from the watch."
                }
            }
        }) { error in
            print(error.localizedDescription)
            DispatchQueue.main.async {
                self.confirmation(false)
            }
        }
    }

    func enactOverride(id: String) {
        confirmationSuccess = nil
        isConfirmationViewActive = true
        isOverridesViewActive = false
        session.sendMessage(["override": id], replyHandler: completionHandler) { error in
            print(error.localizedDescription)
            DispatchQueue.main.async {
                self.confirmation(false)
            }
        }
    }

    /// Sends an override entered on the watch; an older phone app answers without knowing it, which the user is told.
    func enactCustomOverride(_ entry: WatchCustomOverride) {
        confirmationSuccess = nil
        isConfirmationViewActive = true
        isOverridesViewActive = false
        session.sendMessage(entry.message, replyHandler: { reply in
            let outcome = WatchCustomTempTarget.Outcome(reply: reply, key: WatchCustomOverride.messageKey)
            DispatchQueue.main.async {
                self.confirmation(outcome == .confirmed)
                if outcome == .phoneTooOld {
                    self.treatmentNotice = "Update iAPS on the iPhone to set an override from the watch."
                }
            }
        }) { error in
            print(error.localizedDescription)
            DispatchQueue.main.async {
                self.confirmation(false)
            }
        }
    }

    func addBolus(amount: Double) {
        isBolusViewActive = false
        pendingBolus = amount
        isConfirmationBolusViewActive = true
    }

    func enactBolus() {
        isConfirmationBolusViewActive = false
        guard let amount = pendingBolus else { return }

        confirmationSuccess = nil
        isConfirmationViewActive = true
        session.sendMessage(["bolus": amount], replyHandler: completionHandler) { error in
            print(error.localizedDescription)
            DispatchQueue.main.async {
                self.confirmation(false)
            }
        }
    }

    func requestState() {
        guard session.activationState == .activated else {
            session.activate()
            return
        }
        // the state comes back in the reply: the phone's own sends can be refused while this one gets through
        session.sendMessage(["stateRequest": true], replyHandler: { [weak self] reply in
            self?.receiveRequestedState(reply)
        }) { error in
            print("WatchStateModel error: " + error.localizedDescription)
        }
    }

    private func receiveRequestedState(_ reply: [String: Any]) {
        if let data = reply[WatchPullResult.stateKey] as? Data,
           let state = try? JSONDecoder().decode(WatchState.self, from: data)
        {
            DispatchQueue.main.async {
                self.processState(state)
            }
        }
        receiveComplication(reply)
    }

    private func completionHandler(_ reply: [String: Any]) {
        if let ok = reply["confirmation"] as? Bool {
            DispatchQueue.main.async {
                self.confirmation(ok)
            }
        } else {
            DispatchQueue.main.async {
                self.confirmation(false)
            }
        }
    }

    private func confirmation(_ ok: Bool) {
        WKInterfaceDevice.current().play(ok ? .success : .failure)
        withAnimation {
            confirmationSuccess = ok
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            withAnimation {
                self.isConfirmationViewActive = false
            }
        }
    }

    /// On the main thread: `timerDate` to `now`, so ages, the loop status and the chart's now line match fresh data
    /// at once instead of at the next tick. A change under a second is not published.
    func refreshClock(_ now: Date = Date()) {
        guard abs(timerDate.timeIntervalSince(now)) >= 1 else { return }
        timerDate = now
    }

    private func processState(_ state: WatchState) {
        refreshClock()
        glucose = state.glucose ?? "?"
        trend = state.trend ?? "?"
        delta = state.delta ?? "?"
        glucoseDate = state.glucoseDate
        lastLoopDate = state.lastLoopDate
        bolusIncrement = state.bolusIncrement
        maxCOB = state.maxCOB
        maxBolus = state.maxBolus
        bolusRecommended = state.bolusRecommended
        carbsRequired = state.carbsRequired
        iob = state.iob
        cob = state.cob
        tempTargets = state.tempTargets
        overrides = state.overrides
        bolusAfterCarbs = state.bolusAfterCarbs ?? true
        lastUpdate = Date()
        eventualBG = state.eventualBG ?? ""
        displayOnWatch = state.displayOnWatch ?? .BGTarget
        displayFatAndProteinOnWatch = state.displayFatAndProteinOnWatch ?? false
        confirmBolusFaster = state.confirmBolusFaster ?? false
        profilesOrTempTargets = state.profilesOrTempTargets ?? true
        useNewCalc = state.useNewCalc ?? false
        isf = state.isf
        target = state.target
        carbRatio = state.carbRatio
        deltaBG = state.deltaBG
        minPredBG = state.minPredBG
        dosing = state.dosing
        glucoseMmol = state.glucoseMmol
        runningTempTarget = state.runningTempTarget
        extendedOverrides = state.extendedOverrides ?? false
        if chartTreatments != state.chartTreatments {
            chartTreatments = state.chartTreatments
        }

        override = state.override

        if showChart != state.showsChart {
            showChart = state.showsChart
            UserDefaults.standard.set(showChart, forKey: Self.showChartKey)
        }
        if secondDisplay != state.secondDisplayItem {
            secondDisplay = state.secondDisplayItem
            UserDefaults.standard.set(secondDisplay.rawValue, forKey: Self.secondDisplayKey)
        }
        if showsDelta != state.showsDelta {
            showsDelta = state.showsDelta
            UserDefaults.standard.set(showsDelta, forKey: Self.showDeltaKey)
        }
        if showsEventual != state.showsEventual {
            showsEventual = state.showsEventual
            UserDefaults.standard.set(showsEventual, forKey: Self.showEventualKey)
        }
        if quickAction != state.chosenQuickAction {
            quickAction = state.chosenQuickAction
            UserDefaults.standard.set(quickAction.rawValue, forKey: Self.quickActionKey)
        }
        if quickActionTrigger != state.chosenQuickActionTrigger {
            quickActionTrigger = state.chosenQuickActionTrigger
            UserDefaults.standard.set(quickActionTrigger.rawValue, forKey: Self.quickActionTriggerKey)
        }
        if saveWorkouts != state.savesWorkouts {
            saveWorkouts = state.savesWorkouts
            UserDefaults.standard.set(saveWorkouts, forKey: Self.saveWorkoutsKey)
        }
    }
}

// What the glance rows draw: the last state from the phone, or the stored snapshot before one arrives
// (or when the snapshot's reading is newer).
extension WatchStateModel {
    /// a state from the phone has arrived since launch
    var hasReceivedState: Bool { lastUpdate > .distantPast }

    var glucoseGlance: WatchGlucoseGlance {
        WatchGlucoseGlance.newest(
            phone: WatchGlucoseGlance.newest(
                hasReceivedState ? WatchGlucoseGlance(glucose: glucose, trend: trend, delta: delta, date: glucoseDate) : nil,
                complication.flatMap(WatchGlucoseGlance.init(snapshot:))
            ),
            direct: WatchGlucoseGlance(direct: directSensor?.series, mmol: usesMmol),
            isReaderOn: directSensor.map { $0.status.state != .off } ?? false
        )
    }

    /// the newer of the state's and the snapshot's loop
    var loopDate: Date? {
        [lastLoopDate, complication?.loopDate].compactMap { $0 }.max()
    }

    /// one decimal, always "." as the separator, like the glucose value
    var iobText: String {
        guard hasReceivedState else { return complication?.iob ?? WatchGlucoseGlance.placeholder }
        return (iob ?? 0).formatted(.number.precision(.fractionLength(0 ... 1)).grouping(.never).locale(Self.pointLocale))
    }

    /// whole grams; nil before any value
    var cobText: String? {
        guard hasReceivedState else { return complication?.cob }
        return (cob ?? 0).formatted(.number.precision(.fractionLength(0)).grouping(.never).locale(Self.pointLocale))
    }

    var eventualText: String? {
        guard hasReceivedState else {
            guard let eventual = complication?.eventual, !eventual.isEmpty, eventual != WatchGlucoseGlance.placeholder
            else { return nil }
            return "⇢ " + eventual
        }
        return eventualBG.nonEmpty
    }

    /// nothing before a state from the phone
    func dosingGlance(at now: Date) -> WatchDosingGlance {
        hasReceivedState ? WatchDosingGlance(dosing, now: now) : .none
    }

    func activeAdjustments(at now: Date) -> [WatchActiveAdjustment] {
        WatchActiveAdjustment.active(tempTargets: tempTargets, running: runningTempTarget, overrides: overrides, now: now)
    }

    private static let pointLocale = Locale(identifier: "en_US_POSIX")
}

/// When a complication push (a transfer from the phone) last arrived; tells a push wake from other WatchConnectivity
/// content.
final class ComplicationTransferClock: @unchecked Sendable {
    static let shared = ComplicationTransferClock()

    private let lock = NSLock()
    private var last: Date?

    func record(at date: Date = Date()) {
        lock.lock()
        last = date
        lock.unlock()
    }

    func received(since date: Date) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return (last ?? .distantPast) >= date
    }
}

extension WatchStateModel: WCSessionDelegate {
    func session(_: WCSession, activationDidCompleteWith state: WCSessionActivationState, error _: Error?) {
        print("WCSession activated: \(state == .activated)")
        if state == .activated { DirectSensorHost.shared.phoneReachable() }
        requestState()
    }

    func session(_: WCSession, didReceiveMessage message: [String: Any]) {
        if DirectSensorHost.shared.receive(message, reply: nil) { return }
        receiveComplication(message)
    }

    /// The phone's sensor commands; any other message sent with a reply handler gets an empty reply.
    func session(_: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        // answered before it returns
        if DirectSensorHost.shared.receive(message, reply: replyHandler) { return }
        receiveComplication(message)
        replyHandler([:])
    }

    func session(_: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        if DirectSensorHost.shared.receive(userInfo, reply: nil) { return }
        if userInfo["complication"] != nil {
            ComplicationTransferClock.shared.record()
        }
        receiveComplication(userInfo)
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        print("WCSession Reachability: \(session.isReachable)")
        if session.isReachable { DirectSensorHost.shared.phoneReachable() }
    }

    func session(_: WCSession, didReceiveMessageData messageData: Data) {
        if let state = try? JSONDecoder().decode(WatchState.self, from: messageData) {
            DispatchQueue.main.async {
                self.processState(state)
            }
        }
    }

    private func receiveComplication(_ payload: [String: Any]) {
        guard let data = payload["complication"] as? Data else { return }
        storeComplication(data)
    }

    /// Stores a snapshot from the phone (a push, a message, or the answer to a pull) and reloads the complication
    /// when `ComplicationStore` says so and one on a face would draw something else.
    /// - Returns: whether the complication's timeline was reloaded
    @discardableResult func storeComplication(_ data: Data) -> Bool {
        guard let snapshot = try? JSONDecoder().decode(ComplicationSnapshot.self, from: data),
              case let .store(reloadsTimeline) = ComplicationStore.store(snapshot)
        else { return false }
        let reloaded = reloadsTimeline && ComplicationReload.shared.reloadIfChanged()
        DispatchQueue.main.async {
            // stores can finish out of order across delegate threads
            guard snapshot.isNewer(than: self.complication) else { return }
            self.refreshClock()
            self.complication = snapshot
        }
        return reloaded
    }
}
