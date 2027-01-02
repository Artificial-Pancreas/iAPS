@testable import FreeAPS
import OrefCore
import OrefIAPS
import os
import XCTest

final class OrefEngineRouterTests: XCTestCase {
    // MARK: - Fakes

    private struct FakeError: Error, CustomStringConvertible {
        let description: String
    }

    /// Holds whoever waits until it is opened, without blocking a thread.
    private final class Gate: Sendable {
        private let stream: AsyncStream<Void>
        private let continuation: AsyncStream<Void>.Continuation

        init() {
            (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        }

        func wait() async {
            for await _ in stream {}
        }

        func open() { continuation.finish() }
    }

    private final class Calls: Sendable {
        private let names = OSAllocatedUnfairLock(initialState: [String]())

        func add(_ name: String) { names.withLock { $0.append(name) } }
        var all: [String] { names.withLock { $0 } }
    }

    private final class Instants: Sendable {
        private let dates = OSAllocatedUnfairLock(initialState: [Date]())

        func add(_ date: Date) { dates.withLock { $0.append(date) } }
        var all: [Date] { dates.withLock { $0 } }
    }

    private struct FakeEngine: OrefEngine, OrefAutotuneAtTime {
        let calls = Calls()
        /// autotune: the time it is called at without one, the time it is given otherwise
        let autotuneTimes = Instants()
        var profile: @Sendable(_ clock: Date) throws -> Profile
        /// what every other function that returns a profile gives
        var otherProfile: Profile
        /// awaited before `profile` answers
        var beforeProfile: (@Sendable() async -> Void)?
        var iob: @Sendable() throws -> [IOBEntry] = { [] }
        var meal: @Sendable() throws -> RecentCarbs = { OrefEngineRouterTests.recentCarbs }
        var autosens: @Sendable() throws -> Autosens = { Autosens(ratio: 1, newisf: nil) }
        /// nil: `otherProfile`
        var autoISF: (@Sendable() throws -> Profile)?
        var determineBasal: @Sendable() throws -> Suggestion = { OrefEngineRouterTests.suggestion() }
        /// nil: `otherProfile`
        var autotune: (@Sendable() throws -> Profile)?

        func makeProfile(
            preferences _: Preferences, pumpSettings _: PumpSettings, bgTargets _: BGTargets,
            basalProfile _: [BasalProfileEntry], isf _: InsulinSensitivities, carbRatio _: CarbRatios,
            tempTargets _: [TempTarget], model _: String, autotune _: Profile?, freeaps _: FreeAPSSettings,
            dynamicVariables _: DynamicVariables, settings _: OrefSettings, clock: Date
        ) async throws -> Profile {
            calls.add("profile")
            await beforeProfile?()
            return try profile(clock)
        }

        func iob(
            profile _: Profile, pumpHistory _: [PumpHistoryEvent], autosens _: Autosens?, clock _: Date
        ) async throws -> [IOBEntry] {
            calls.add("iob")
            return try iob()
        }

        func meal(
            profile _: Profile, pumpHistory _: [PumpHistoryEvent], basalProfile _: [BasalProfileEntry],
            carbs _: [CarbsEntry], glucose _: [OrefGlucoseRecord], temporaryCarbs _: CarbsEntry?, clock _: Date
        ) async throws -> RecentCarbs {
            calls.add("meal")
            return try meal()
        }

        func autotune(
            profile _: Profile, pumpProfile _: Profile, pumpHistory _: [PumpHistoryEvent],
            glucose _: [OrefGlucoseRecord], carbs _: [CarbsEntry], categorizeUamAsBasal _: Bool,
            tuneInsulinCurve _: Bool, previousAutotuneResult _: Profile
        ) async throws -> Profile {
            calls.add("autotune")
            autotuneTimes.add(Date())
            return try autotune?() ?? otherProfile
        }

        func autotune(
            profile _: Profile, pumpProfile _: Profile, pumpHistory _: [PumpHistoryEvent],
            glucose _: [OrefGlucoseRecord], carbs _: [CarbsEntry], categorizeUamAsBasal _: Bool,
            tuneInsulinCurve _: Bool, previousAutotuneResult _: Profile, now: Date
        ) async throws -> Profile {
            calls.add("autotune")
            autotuneTimes.add(now)
            return try autotune?() ?? otherProfile
        }

        func determineBasal(
            profile _: Profile, glucose _: [OrefGlucoseRecord], pumpHistory _: [PumpHistoryEvent],
            currentTemp _: TempBasal, iob _: [IOBEntry], autosens _: Autosens?, meal _: RecentCarbs,
            microBolusAllowed _: Bool, reservoir _: Decimal, clock _: Date
        ) async throws -> Suggestion {
            calls.add("determineBasal")
            return try determineBasal()
        }

        func autosens(
            profile _: Profile, glucose _: [OrefGlucoseRecord], pumpHistory _: [PumpHistoryEvent],
            basalProfile _: [BasalProfileEntry], carbs _: [CarbsEntry], tempTargets _: [TempTarget], clock _: Date
        ) async throws -> Autosens {
            calls.add("autosens")
            return try autosens()
        }

        func autosISF(
            profile _: Profile, glucose _: [OrefGlucoseRecord], glucoseFast _: [OrefGlucoseRecord]?,
            iob _: [IOBEntry], autosens _: Autosens?, pumpHistory _: [PumpHistoryEvent], clock _: Date
        ) async throws -> Profile {
            calls.add("autosISF")
            return try autoISF?() ?? otherProfile
        }
    }

    private final class Reports: Sendable {
        private let received = OSAllocatedUnfairLock(initialState: [OrefShadowReport]())
        private let stream: AsyncStream<OrefShadowReport>
        private let continuation: AsyncStream<OrefShadowReport>.Continuation

        init() {
            (stream, continuation) = AsyncStream.makeStream(of: OrefShadowReport.self)
        }

        var reporter: OrefEngineRouter.Reporter {
            { [received, continuation] report in
                received.withLock { $0.append(report) }
                continuation.yield(report)
            }
        }

        var count: Int { received.withLock { $0.count } }

        /// The first report, nil if none comes in time.
        func first(timeout: Duration = .seconds(20)) async -> OrefShadowReport? {
            await withTaskGroup(of: OrefShadowReport?.self) { group in
                group.addTask { [stream] in
                    for await report in stream { return report }
                    return nil
                }
                group.addTask {
                    try? await Task.sleep(for: timeout)
                    return nil
                }
                let report = await group.next() ?? nil
                group.cancelAll()
                return report
            }
        }
    }

    /// A clock that moves only when told.
    private final class TestClock: Sendable {
        private let date = OSAllocatedUnfairLock(initialState: OrefEngineRouterTests.clock)

        var now: Date { date.withLock { $0 } }
        func advance(_ interval: TimeInterval) { date.withLock { $0 = $0.addingTimeInterval(interval) } }
    }

    // MARK: - Synthetic data

    private static let clock = Date(timeIntervalSince1970: 1_781_092_800) // 2026-06-10 12:00 UTC

    private static let recentCarbs = RecentCarbs(
        carbs: 0, nsCarbs: 0, bwCarbs: 0, journalCarbs: 0, mealCOB: 0, maxDeviation: 0, minDeviation: 0,
        slopeFromMaxDeviation: 0, slopeFromMinDeviation: 0, allDeviations: [], bwFound: false
    )

    /// Enough for autosens to run its detection: below 72 records it answers without the core.
    private static let autosensGlucoseCount = 72

    /// Readings every 5 minutes back from the clock.
    private static func glucose(count: Int) -> [OrefGlucoseRecord] {
        (0 ..< count).map { index in
            let date = clock.addingTimeInterval(-300 * Double(index))
            return OrefGlucoseRecord(
                date: Int(date.timeIntervalSince1970 * 1000), dateString: date.ISO8601Format(),
                sgv: 100 + index % 7, glucose: 100 + index % 7, type: "sgv", noise: nil
            )
        }
    }

    private static let dynamicVariables = DynamicVariables(
        average_total_data: 0, weightedAverage: 0, weigthPercentage: 1, past2hoursAverage: 0,
        date: Date(timeIntervalSince1970: 1_770_000_000), isEnabled: false, presetActive: false,
        overridePercentage: 100, useOverride: false, duration: 0, unlimited: false, hbt: 160,
        overrideTarget: 0, smbIsOff: false, advancedSettings: false, isfAndCr: true, isf: true, cr: true,
        basal: true, smbIsAlwaysOff: false, start: 0, end: 0, smbMinutes: 30, uamMinutes: 30, maxIOB: 0,
        overrideMaxIOB: false, preset: "", autoISFoverrides: AutoISFsettings(id: "fixed"), aisfOverridden: false
    )

    /// A time `milliseconds` after the clock, a little inside that millisecond: its text has the same digits
    /// whether the encoder cuts or rounds.
    private static func time(_ milliseconds: Int) -> Date {
        clock.addingTimeInterval((Double(milliseconds) + 0.3) / 1000)
    }

    /// An entry as the first of a result, with the last bolus time and the last temp. The times are given in
    /// milliseconds after the clock, the two numbers in epoch milliseconds.
    private static func iobEntry(
        iob: Decimal = 1.25,
        time: Int = 500,
        zeroTempTime: Int = 500,
        tempTimestamp: Int = 500,
        tempStartedAt: Int = 500,
        lastBolusTime: UInt64 = 1_781_092_000_000,
        tempDate: Decimal = 1_781_092_200_000,
        tempDuration: Decimal = 30
    ) -> IOBEntry {
        IOBEntry(
            iob: iob, activity: 0.0125, basaliob: 0.25, bolusiob: 1, netbasalinsulin: 0.5, bolusinsulin: 2,
            iobWithZeroTemp: IOBEntry.WithZeroTemp(
                iob: 1, activity: 0.01, basaliob: 0, bolusiob: 1, netbasalinsulin: 0.25, bolusinsulin: 2,
                time: Self.time(zeroTempTime)
            ),
            lastBolusTime: lastBolusTime,
            lastTemp: IOBEntry.LastTemp(
                rate: 0.75, timestamp: Self.time(tempTimestamp), started_at: Self.time(tempStartedAt),
                date: tempDate, duration: tempDuration
            ),
            time: Self.time(time)
        )
    }

    /// The last carbs 20 minutes before the clock, in epoch milliseconds.
    private static let mealCarbTime: Double = 1_781_091_600_000

    /// A meal result with every number set and none of them 0.
    private static func mealResult(
        mealCOB: Double = 22,
        lastCarbTime: Double = OrefEngineRouterTests.mealCarbTime
    ) -> RecentCarbs {
        RecentCarbs(
            carbs: 45, nsCarbs: 30, bwCarbs: 10, journalCarbs: 5, mealCOB: mealCOB, currentDeviation: 1.5,
            maxDeviation: 3.25, minDeviation: -0.5, slopeFromMaxDeviation: -0.125, slopeFromMinDeviation: 0.25,
            allDeviations: [1, 2.5, -1], lastCarbTime: lastCarbTime, bwFound: true
        )
    }

    /// An autosens result with the ISF adjusted.
    private static func autosensResult(ratio: Decimal = 0.97, newisf: Decimal? = 52) -> Autosens {
        Autosens(ratio: ratio, newisf: newisf)
    }

    /// A decision as the app reads JavaScript's answer: a temp basal and an SMB, every number set and none of
    /// them 0, the four predictions; `deliverAt` in milliseconds after the clock.
    private static func suggestion(
        reason: String = "COB: 22, Dev: 8.5; Eventual BG 128 >= 100, insulinReq 0.625. Microbolusing 0.25U. ",
        units: Decimal = 0.25,
        rate: Decimal = 0.75,
        iobPrediction: [Int] = [135, 133, 131, 130],
        deliverAt: Int = 500
    ) -> Suggestion {
        Suggestion(
            reason: reason, units: units, insulinReq: 0.625, eventualBG: 128, sensitivityRatio: 1.25, rate: rate,
            duration: 30, iob: 1.25, cob: 22,
            predictions: Predictions(
                iob: iobPrediction, zt: [135, 132, 129, 127], cob: [135, 136, 138, 139], uam: [135, 134, 134, 133]
            ),
            deliverAt: time(deliverAt), carbsReq: 12, temp: .absolute, bg: 135, reservoir: 100, targetBG: 100,
            bgi: -1.5, deviation: 8.5, isf: 50, cr: 10
        )
    }

    /// The numbers of `suggestion()` by JSON key, all `Double`s that hold their digits exactly.
    private static let suggestionNumbers: [(key: String, value: Double)] = [
        ("units", 0.25), ("insulinReq", 0.625), ("sensitivityRatio", 1.25), ("rate", 0.75), ("IOB", 1.25),
        ("COB", 22), ("carbsReq", 12), ("bg", 135), ("reservoir", 100), ("target_bg", 100), ("BGI", -1.5),
        ("deviation", 8.5), ("ISF", 50), ("CR", 10)
    ]

    private static let currentTemp = TempBasal(duration: 0, rate: 0, temp: .absolute, timestamp: OrefEngineRouterTests.clock)

    private struct Inputs {
        var basalRate: Decimal = 1
        var carbUnits: CarbUnit = .grams
        var autotune: Profile?

        func profile(from algorithm: any OrefEngine) async throws -> Profile {
            try await algorithm.makeProfile(
                preferences: Preferences(), pumpSettings: pumpSettings, bgTargets: bgTargets,
                basalProfile: basalProfile, isf: isf, carbRatio: carbRatios, tempTargets: [], model: "Dash",
                autotune: autotune, freeaps: FreeAPSSettings(), dynamicVariables: OrefEngineRouterTests.dynamicVariables,
                settings: OrefSettings(), clock: OrefEngineRouterTests.clock
            )
        }

        private var pumpSettings: PumpSettings { PumpSettings(insulinActionCurve: 6, maxBolus: 10, maxBasal: 2) }
        private var bgTargets: BGTargets {
            BGTargets(
                units: .mgdL, userPreferredUnits: .mgdL,
                targets: [BGTargetEntry(low: 100, high: 110, start: "00:00:00", offset: 0)]
            )
        }

        private var basalProfile: [BasalProfileEntry] {
            [BasalProfileEntry(start: "00:00:00", minutes: 0, rate: basalRate)]
        }

        private var isf: InsulinSensitivities {
            InsulinSensitivities(
                units: .mgdL, userPreferredUnits: .mgdL,
                sensitivities: [InsulinSensitivityEntry(sensitivity: 50, offset: 0, start: "00:00:00")]
            )
        }

        private var carbRatios: CarbRatios {
            CarbRatios(units: carbUnits, schedule: [CarbRatioEntry(start: "00:00:00", offset: 0, ratio: 10)])
        }
    }

    /// basal 1 U/h
    private var profileA: Profile!
    /// basal 1.5 U/h
    private var profileB: Profile!

    private var suiteName: String!
    private var defaults: UserDefaults!
    private var reports: Reports!
    /// the lines of the calls Swift alone served
    private var routeLines: Calls!
    /// the router's run metrics
    private var metrics: OrefEngineMetrics!
    /// a temporary folder for the router's failed cases and their archive
    private var failedCasesFolder: URL!
    private var failedCasesClock: TestClock!
    /// the failed-case store's log lines
    private var failedCaseLog: Calls!
    /// the router's failed cases
    private var failedCases: OrefFailedCases!

    override func setUp() async throws {
        profileA = try await Inputs().profile(from: SwiftOrefEngine())
        profileB = try await Inputs(basalRate: 1.5).profile(from: SwiftOrefEngine())
        suiteName = "OrefEngineRouterTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        reports = Reports()
        routeLines = Calls()
        metrics = OrefEngineMetrics(appState: { .foreground }, dump: { _ in })
        failedCasesFolder = FileManager.default.temporaryDirectory
            .appendingPathComponent("OrefEngineRouterTests-\(UUID().uuidString)", isDirectory: true)
        failedCasesClock = TestClock()
        failedCaseLog = Calls()
        failedCases = makeFailedCases()
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: failedCasesFolder)
    }

    private func setMode(_ value: String?) {
        defaults.set(value, forKey: "oref.implementation.profile")
    }

    private func javascript(_ profile: Result<Profile, FakeError>) -> FakeEngine {
        FakeEngine(profile: { _ in try profile.get() }, otherProfile: profileB)
    }

    private func swiftEngine(_ profile: @escaping @Sendable(_ clock: Date) throws -> Profile) -> FakeEngine {
        FakeEngine(profile: profile, otherProfile: profileB)
    }

    private func setIOBMode(_ value: String?) {
        defaults.set(value, forKey: "oref.implementation.iob")
    }

    private func iobEngine(_ iob: @escaping @Sendable() throws -> [IOBEntry]) -> FakeEngine {
        FakeEngine(profile: { _ in throw FakeError(description: "not a profile call") }, otherProfile: profileB, iob: iob)
    }

    private func iob(from engine: any OrefEngine) async throws -> [IOBEntry] {
        try await engine.iob(profile: profileA, pumpHistory: [], autosens: nil, clock: Self.clock)
    }

    private func setMealMode(_ value: String?) {
        defaults.set(value, forKey: "oref.implementation.meal")
    }

    private func mealEngine(_ meal: @escaping @Sendable() throws -> RecentCarbs) -> FakeEngine {
        FakeEngine(
            profile: { _ in throw FakeError(description: "not a profile call") }, otherProfile: profileB, meal: meal
        )
    }

    private func meal(from engine: any OrefEngine) async throws -> RecentCarbs {
        try await engine.meal(
            profile: profileA, pumpHistory: [], basalProfile: profileA.basalProfile, carbs: [], glucose: [],
            temporaryCarbs: nil, clock: Self.clock
        )
    }

    /// `RecentCarbs` is not `Equatable`: the two are compared as JSON, exactly.
    private func assertSameMeal(
        _ lhs: RecentCarbs,
        _ rhs: RecentCarbs,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let differences = try JSONComparison(tolerance: .absolute(0)).differences(lhs, rhs, encoder: JSONCoding.encoder)
        XCTAssertEqual(differences, [], file: file, line: line)
    }

    private func setAutosensMode(_ value: String?) {
        defaults.set(value, forKey: "oref.implementation.autosens")
    }

    private func autosensEngine(_ autosens: @escaping @Sendable() throws -> Autosens) -> FakeEngine {
        FakeEngine(
            profile: { _ in throw FakeError(description: "not a profile call") }, otherProfile: profileB,
            autosens: autosens
        )
    }

    private func autosens(from engine: any OrefEngine) async throws -> Autosens {
        try await engine.autosens(
            profile: profileA, glucose: [], pumpHistory: [], basalProfile: profileA.basalProfile, carbs: [],
            tempTargets: [], clock: Self.clock
        )
    }

    /// `Autosens` is not `Equatable`.
    private func assertSameAutosens(
        _ lhs: Autosens,
        _ rhs: Autosens,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(lhs.ratio, rhs.ratio, file: file, line: line)
        XCTAssertEqual(lhs.newisf, rhs.newisf, file: file, line: line)
        XCTAssertEqual(lhs.timestamp, rhs.timestamp, file: file, line: line)
    }

    private func setAutoISFMode(_ value: String?) {
        defaults.set(value, forKey: "oref.implementation.autoISF")
    }

    /// Profile A with an Auto ISF answer written.
    private func autoISFResult(ratio: Double = 1.15, reasons: String = "bg 1.15, pp 1, dura 1, acce 1") -> Profile {
        var profile: Profile = profileA
        profile.iaps.autoisf = true
        profile.aisf = ratio
        profile.oldISF = 50
        profile.microbolusAllowed = true
        profile.smbDeliveryRatio = 0.65
        profile.maxSMBBasalMinutes = 45
        profile.autoISFString = "Auto ISF ratio 1.15."
        profile.autoISFReasons = reasons
        return profile
    }

    private func autoISFEngine(_ autoISF: @escaping @Sendable() throws -> Profile) -> FakeEngine {
        FakeEngine(
            profile: { _ in throw FakeError(description: "not a profile call") }, otherProfile: profileB,
            autoISF: autoISF
        )
    }

    private func autoISF(from engine: any OrefEngine) async throws -> Profile {
        try await engine.autosISF(
            profile: profileA, glucose: [], glucoseFast: nil, iob: [], autosens: nil, pumpHistory: [],
            clock: Self.clock
        )
    }

    private func setDetermineBasalMode(_ value: String?) {
        defaults.set(value, forKey: "oref.implementation.determineBasal")
    }

    private func determineBasalEngine(_ determineBasal: @escaping @Sendable() throws -> Suggestion) -> FakeEngine {
        FakeEngine(
            profile: { _ in throw FakeError(description: "not a profile call") }, otherProfile: profileB,
            determineBasal: determineBasal
        )
    }

    private func determineBasal(from engine: any OrefEngine) async throws -> Suggestion {
        try await engine.determineBasal(
            profile: profileA, glucose: [], pumpHistory: [], currentTemp: Self.currentTemp, iob: [], autosens: nil,
            meal: Self.recentCarbs, microBolusAllowed: true, reservoir: 100, clock: Self.clock
        )
    }

    private func setAutotuneMode(_ value: String?) {
        defaults.set(value, forKey: "oref.implementation.autotune")
    }

    /// Hourly basals as the app reads them from JSON: each rate the `Decimal` of its `Double`.
    private static func hourlyBasals(_ rates: [Double]) -> [BasalProfileEntry] {
        rates.enumerated().map { hour, rate in
            BasalProfileEntry(
                start: String(format: "%02d:00:00", hour), minutes: hour * 60, rate: Decimal(floatLiteral: rate)
            )
        }
    }

    private static func sensitivities(_ sensitivity: Decimal) -> InsulinSensitivities {
        InsulinSensitivities(
            units: .mgdL, userPreferredUnits: .mgdL,
            sensitivities: [InsulinSensitivityEntry(sensitivity: sensitivity, offset: 0, start: "00:00:00")]
        )
    }

    /// Profile A as tuned: 24 hourly basals, the ISF and the carb ratio.
    private func autotuneResult(
        rates: [Double] = Array(repeating: 1.25, count: 24),
        sensitivity: Double = 47.5,
        carbRatio: Double = 9.25
    ) -> Profile {
        var profile: Profile = profileA
        profile.basalProfile = Self.hourlyBasals(rates)
        profile.isfProfile = Self.sensitivities(Decimal(sensitivity))
        profile.sens = sensitivity
        profile.carbRatio = carbRatio
        return profile
    }

    private func autotuneEngine(_ autotune: @escaping @Sendable() throws -> Profile) -> FakeEngine {
        FakeEngine(
            profile: { _ in throw FakeError(description: "not a profile call") }, otherProfile: profileB,
            autotune: autotune
        )
    }

    private func autotune(from engine: any OrefEngine) async throws -> Profile {
        try await engine.autotune(
            profile: profileA, pumpProfile: profileA, pumpHistory: [], glucose: [], carbs: [],
            categorizeUamAsBasal: false, tuneInsulinCurve: false, previousAutotuneResult: profileA
        )
    }

    /// `Profile` is not `Equatable`: the two are compared as JSON, exactly.
    private func assertSameProfile(
        _ lhs: Profile,
        _ rhs: Profile,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let comparison = JSONComparison(tolerance: .absolute(0), dateTolerance: 0)
        XCTAssertEqual(try comparison.differences(lhs, rhs, encoder: JSONCoding.encoder), [], file: file, line: line)
    }

    /// A one-entry basal schedule as the app reads it from JSON holding `rate`'s digits.
    private static func basalSchedule(readFrom rate: String) throws -> [BasalProfileEntry] {
        let json = #"[{"start":"00:00:00","minutes":0,"rate":\#(rate)}]"#
        return try JSONCoding.decoder.decode([BasalProfileEntry].self, from: Data(json.utf8))
    }

    private static func decimal(_ text: String) throws -> Decimal { try XCTUnwrap(Decimal(string: text)) }

    private func router(_ javascript: FakeEngine, _ swift: FakeEngine) -> OrefEngineRouter {
        let lines: Calls = routeLines
        return OrefEngineRouter(
            javascript: javascript, swift: swift, defaults: defaults, reporter: reports.reporter,
            routeLog: { lines.add($0) }, metrics: metrics, failedCases: failedCases
        )
    }

    private func assertNoShadow(file: StaticString = #filePath, line: UInt = #line) async throws {
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(reports.count, 0, file: file, line: line)
    }

    /// The report of the one shadow run.
    private func shadowReport(file: StaticString = #filePath, line: UInt = #line) async throws -> OrefShadowReport {
        let first = await reports.first()
        let report = try XCTUnwrap(first, "no shadow report", file: file, line: line)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(reports.count, 1, file: file, line: line)
        return report
    }

    // MARK: - Mode

    func testKeyAndValues() {
        XCTAssertEqual(OrefFunction.profile.defaultsKey, "oref.implementation.profile")
        XCTAssertEqual(OrefFunction.iob.defaultsKey, "oref.implementation.iob")
        XCTAssertEqual(OrefFunction.meal.defaultsKey, "oref.implementation.meal")
        XCTAssertEqual(OrefFunction.autosens.defaultsKey, "oref.implementation.autosens")
        XCTAssertEqual(OrefFunction.autoISF.defaultsKey, "oref.implementation.autoISF")
        XCTAssertEqual(OrefFunction.determineBasal.defaultsKey, "oref.implementation.determineBasal")
        XCTAssertEqual(OrefFunction.autotune.defaultsKey, "oref.implementation.autotune")
        XCTAssertEqual(
            OrefFunction.allCases,
            [.profile, .iob, .meal, .autosens, .autoISF, .determineBasal, .autotune]
        )
        XCTAssertEqual(OrefImplementation.allRawValues, ["javascript", "swift", "both"])
    }

    func testDefaultModeCallsOnlyJavaScript() async throws {
        let javascript = javascript(.success(profileA))
        let swift = swiftEngine { [profileB] _ in profileB! }

        let result = try await Inputs().profile(from: router(javascript, swift))

        XCTAssertEqual(result.basalProfile, profileA.basalProfile)
        XCTAssertEqual(javascript.calls.all, ["profile"])
        XCTAssertEqual(swift.calls.all, [])
        XCTAssertEqual(routeLines.all, [])
        try await assertNoShadow()
    }

    /// The router is given the stored value and nothing else of the app's settings.
    func testStoredChoiceAloneDecidesTheRoute() async throws {
        let cases: [(String, OrefImplementation, javascript: Int, swift: Int)] = [
            ("javascript", .javascript, 1, 0), ("swift", .swift, 0, 1), ("both", .both, 1, 1)
        ]
        for (value, implementation, javascriptCalls, swiftCalls) in cases {
            setMode(value)
            reports = Reports()
            let javascript = javascript(.success(profileA))
            let swift = swiftEngine { [profileA] _ in profileA! }
            let router = router(javascript, swift)

            XCTAssertEqual(router.implementation(for: .profile), implementation)
            _ = try await Inputs().profile(from: router)
            if implementation == .both {
                _ = try await shadowReport()
            }

            XCTAssertEqual(javascript.calls.all.count, javascriptCalls, value)
            XCTAssertEqual(swift.calls.all.count, swiftCalls, value)
        }
    }

    func testSwiftCallIsLoggedByFunctionAndImplementation() async throws {
        setMode("swift")
        let router = router(javascript(.success(profileA)), swiftEngine { [profileB] _ in profileB! })

        _ = try await Inputs().profile(from: router)
        _ = try await Inputs(autotune: profileB).profile(from: router)

        XCTAssertEqual(routeLines.all, ["oref profile [pump]: swift", "oref profile [autotune]: swift"])
    }

    func testUnknownValueMeansJavaScript() async throws {
        for value in ["Swift", "BOTH", "", "native"] {
            setMode(value)
            let javascript = javascript(.success(profileA))
            let swift = swiftEngine { [profileB] _ in profileB! }

            let router = router(javascript, swift)
            XCTAssertEqual(router.implementation(for: .profile), .javascript, value)
            let result = try await Inputs().profile(from: router)

            XCTAssertEqual(result.basalProfile, profileA.basalProfile, value)
            XCTAssertEqual(swift.calls.all, [], value)
        }
        defaults.set(2, forKey: "oref.implementation.profile")
        XCTAssertEqual(
            router(javascript(.success(profileA)), swiftEngine { _ in throw FakeError(description: "") })
                .implementation(for: .profile),
            .javascript
        )
        try await assertNoShadow()
    }

    func testModeIsReadOnEachCall() async throws {
        let javascript = javascript(.success(profileA))
        let swift = swiftEngine { [profileB] _ in profileB! }
        let router = router(javascript, swift)

        _ = try await Inputs().profile(from: router)
        setMode("swift")
        let second = try await Inputs().profile(from: router)
        setMode(nil)
        _ = try await Inputs().profile(from: router)

        XCTAssertEqual(second.basalProfile, profileB.basalProfile)
        XCTAssertEqual(javascript.calls.all, ["profile", "profile"])
        XCTAssertEqual(swift.calls.all, ["profile"])
    }

    func testSwiftModeCallsOnlySwift() async throws {
        setMode("swift")
        let javascript = javascript(.success(profileA))
        let swift = swiftEngine { [profileB] clock in
            XCTAssertEqual(clock, OrefEngineRouterTests.clock)
            return profileB!
        }

        let result = try await Inputs().profile(from: router(javascript, swift))

        XCTAssertEqual(result.basalProfile, profileB.basalProfile)
        XCTAssertEqual(javascript.calls.all, [])
        XCTAssertEqual(swift.calls.all, ["profile"])
        try await assertNoShadow()
    }

    func testSwiftModePropagatesTheErrorWithoutFallback() async throws {
        setMode("swift")
        let javascript = javascript(.success(profileA))
        let swift = swiftEngine { _ in throw ProfileError.emptyBasalSchedule }

        do {
            _ = try await Inputs().profile(from: router(javascript, swift))
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? ProfileError, .emptyBasalSchedule)
        }
        XCTAssertEqual(javascript.calls.all, [])
        try await assertNoShadow()
    }

    // MARK: - Both

    func testBothReturnsJavaScriptWhenSwiftMatches() async throws {
        setMode("both")
        let javascript = javascript(.success(profileA))
        let swift = swiftEngine { [profileA] _ in profileA! }

        let result = try await Inputs().profile(from: router(javascript, swift))

        XCTAssertEqual(result.basalProfile, profileA.basalProfile)
        let report = try await shadowReport()
        XCTAssertEqual(report.function, .profile)
        XCTAssertEqual(report.outcome, .match)
        XCTAssertTrue(report.differences.isEmpty)
        XCTAssertEqual(report.detail, "pump")
        XCTAssertTrue(report.message.hasPrefix("oref shadow profile [pump]: match (javascript "), report.message)
        XCTAssertEqual(routeLines.all, [])
        XCTAssertEqual(javascript.calls.all, ["profile"])
        XCTAssertEqual(swift.calls.all, ["profile"])
    }

    func testProfileReportsAreLabelledPumpOrAutotune() async throws {
        setMode("both")
        for (autotune, label) in [(nil, "pump"), (profileB, "autotune")] as [(Profile?, String)] {
            reports = Reports()
            let javascript = javascript(.success(profileA))
            let swift = swiftEngine { [profileA] _ in profileA! }

            _ = try await Inputs(autotune: autotune).profile(from: router(javascript, swift))

            let report = try await shadowReport()
            XCTAssertEqual(report.detail, label)
            XCTAssertTrue(report.message.hasPrefix("oref shadow profile [\(label)]: match ("), report.message)
        }
    }

    func testBothReturnsJavaScriptWhenSwiftDiffers() async throws {
        setMode("both")
        let javascript = javascript(.success(profileA))
        let swift = swiftEngine { [profileB] _ in profileB! }

        let result = try await Inputs().profile(from: router(javascript, swift))

        XCTAssertEqual(result.basalProfile, profileA.basalProfile)
        let report = try await shadowReport()
        XCTAssertEqual(report.outcome, .mismatch)
        XCTAssertEqual(
            report.differences.map(\.path),
            ["basalprofile[0].rate", "current_basal", "max_daily_basal"]
        )
        XCTAssertEqual(report.differences.first, JSONDifference(path: "basalprofile[0].rate", lhs: "1", rhs: "1.5"))
        XCTAssertTrue(report.message.contains("basalprofile[0].rate: 1 ≠ 1.5"), report.message)
        XCTAssertEqual(swift.calls.all, ["profile"])
    }

    func testBothReturnsJavaScriptWhenSwiftThrows() async throws {
        setMode("both")
        let javascript = javascript(.success(profileA))
        let swift = swiftEngine { _ in throw ProfileError.carbRatiosInExchanges }

        let result = try await Inputs().profile(from: router(javascript, swift))

        XCTAssertEqual(result.basalProfile, profileA.basalProfile)
        let report = try await shadowReport()
        XCTAssertEqual(report.outcome, .swiftFailed)
        XCTAssertEqual(report.swiftError, ProfileError.carbRatiosInExchanges.description)
        XCTAssertNil(report.javascriptError)
        XCTAssertEqual(swift.calls.all, ["profile"])
    }

    func testBothRethrowsTheJavaScriptErrorWhenSwiftSucceeds() async throws {
        setMode("both")
        let javascript = javascript(.failure(FakeError(description: "script failed")))
        let swift = swiftEngine { [profileA] _ in profileA! }

        do {
            _ = try await Inputs().profile(from: router(javascript, swift))
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual((error as? FakeError)?.description, "script failed")
        }
        let report = try await shadowReport()
        XCTAssertEqual(report.outcome, .javascriptFailed)
        XCTAssertEqual(report.javascriptError, "script failed")
        XCTAssertNil(report.swiftError)
        XCTAssertEqual(swift.calls.all, ["profile"])
    }

    func testBothFailedIsAgreement() async throws {
        setMode("both")
        let javascript = javascript(.failure(FakeError(description: "script failed")))
        let swift = swiftEngine { _ in throw ProfileError.emptyISFSchedule }

        do {
            _ = try await Inputs().profile(from: router(javascript, swift))
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual((error as? FakeError)?.description, "script failed")
        }
        let report = try await shadowReport()
        XCTAssertEqual(report.outcome, .bothFailed)
        XCTAssertEqual(report.javascriptError, "script failed")
        XCTAssertEqual(report.swiftError, ProfileError.emptyISFSchedule.description)
        XCTAssertTrue(report.message.contains("javascript failed: script failed"), report.message)
        XCTAssertTrue(report.message.contains("swift failed: \(ProfileError.emptyISFSchedule.description)"), report.message)
        XCTAssertEqual(swift.calls.all, ["profile"])
    }

    /// The shadow runs Swift once, at the caller's clock, also when the two disagree.
    func testShadowRunsSwiftAtTheCallersClock() async throws {
        setMode("both")
        let clocks = OSAllocatedUnfairLock(initialState: [Date]())
        let javascript = javascript(.success(profileA))
        let swift = swiftEngine { [profileB] clock in
            clocks.withLock { $0.append(clock) }
            return profileB!
        }

        _ = try await Inputs().profile(from: router(javascript, swift))

        let report = try await shadowReport()
        XCTAssertEqual(report.outcome, .mismatch)
        XCTAssertEqual(clocks.withLock { $0 }, [Self.clock])
    }

    func testBothDoesNotWaitForTheShadow() async throws {
        setMode("both")
        let gate = Gate()
        let javascript = javascript(.success(profileA))
        var swift = swiftEngine { [profileA] _ in profileA! }
        swift.beforeProfile = { await gate.wait() }
        // a router that waited for the shadow would never return: let it, and fail on the time
        let watchdog = Task {
            try await Task.sleep(for: .seconds(10))
            gate.open()
        }
        defer { watchdog.cancel() }

        let start = ContinuousClock.now
        let result = try await Inputs().profile(from: router(javascript, swift))
        let elapsed = ContinuousClock.now - start

        XCTAssertEqual(result.basalProfile, profileA.basalProfile)
        XCTAssertLessThan(elapsed, .seconds(5))
        XCTAssertEqual(reports.count, 0)
        gate.open()
        let report = try await shadowReport()
        XCTAssertEqual(report.outcome, .match)
    }

    func testBasalRatesMayDifferByOneStep() async throws {
        setMode("both")
        var oneStep = try XCTUnwrap(profileA)
        oneStep.basalProfile = [BasalProfileEntry(start: "00:00:00", minutes: 0, rate: 1.001)]
        oneStep.maxDailyBasal = 1.001
        let javascript = javascript(.success(profileA))
        let swiftResult = oneStep
        let swift = swiftEngine { _ in swiftResult }

        _ = try await Inputs().profile(from: router(javascript, swift))
        let report = try await shadowReport()
        XCTAssertEqual(report.outcome, .match)

        var twoSteps = oneStep
        twoSteps.basalProfile = [BasalProfileEntry(start: "00:00:00", minutes: 0, rate: 1.002)]
        twoSteps.maxDailyBasal = 1.002
        let differences = try OrefEngineRouter.profileComparison.differences(
            profileA, twoSteps, encoder: JSONCoding.encoder
        )
        XCTAssertEqual(differences.map(\.path), ["basalprofile[0].rate", "max_daily_basal"])
    }

    func testMessageShowsAtMostTwentyDifferences() {
        let differences = (0 ..< 25).map { JSONDifference(path: "p\($0)", lhs: "1", rhs: "2") }
        let report = OrefShadowReport(
            function: .profile, outcome: .mismatch, differences: differences,
            javascriptDuration: .milliseconds(12), swiftDuration: .microseconds(1500)
        )
        XCTAssertTrue(report.message.hasPrefix("oref shadow profile: mismatch (javascript 12.0 ms, swift 1.5 ms)"))
        XCTAssertTrue(report.message.contains("25 difference(s)"))
        XCTAssertTrue(report.message.contains("p19: 1 ≠ 2"))
        XCTAssertFalse(report.message.contains("p20:"))
    }

    // MARK: - IOB

    func testIOBDefaultModeCallsOnlyJavaScript() async throws {
        let entries = [Self.iobEntry()]
        let javascript = iobEngine { entries }
        let other = [Self.iobEntry(iob: 1.5)]
        let swift = iobEngine { other }

        let result = try await iob(from: router(javascript, swift))

        XCTAssertEqual(result, entries)
        XCTAssertEqual(javascript.calls.all, ["iob"])
        XCTAssertEqual(swift.calls.all, [])
        XCTAssertEqual(routeLines.all, [])
        try await assertNoShadow()
    }

    /// Each function has its own stored choice.
    func testIOBIsNotRoutedByTheProfileChoice() async throws {
        setMode("swift")
        let entries = [Self.iobEntry()]
        let javascript = iobEngine { entries }
        let other = [Self.iobEntry(iob: 1.5)]
        let swift = iobEngine { other }
        let router = router(javascript, swift)

        XCTAssertEqual(router.implementation(for: .iob), .javascript)
        _ = try await iob(from: router)

        XCTAssertEqual(javascript.calls.all, ["iob"])
        XCTAssertEqual(swift.calls.all, [])
        XCTAssertEqual(routeLines.all, [])
    }

    func testIOBSwiftModeCallsOnlySwiftAndLogsTheRoute() async throws {
        setIOBMode("swift")
        let entries = [Self.iobEntry(iob: 1.5)]
        let other = [Self.iobEntry()]
        let javascript = iobEngine { other }
        let swift = iobEngine { entries }
        let router = router(javascript, swift)

        XCTAssertEqual(router.implementation(for: .iob), .swift)
        let result = try await iob(from: router)

        XCTAssertEqual(result, entries)
        XCTAssertEqual(javascript.calls.all, [])
        XCTAssertEqual(swift.calls.all, ["iob"])
        XCTAssertEqual(routeLines.all, ["oref iob: swift"])
        try await assertNoShadow()
    }

    func testIOBBothReturnsJavaScriptWhenSwiftMatches() async throws {
        setIOBMode("both")
        let entries = [Self.iobEntry()]
        let javascript = iobEngine { entries }
        let swift = iobEngine { entries }

        let result = try await iob(from: router(javascript, swift))

        XCTAssertEqual(result, entries)
        let report = try await shadowReport()
        XCTAssertEqual(report.function, .iob)
        XCTAssertEqual(report.outcome, .match)
        XCTAssertTrue(report.differences.isEmpty)
        XCTAssertNil(report.detail)
        XCTAssertTrue(report.message.hasPrefix("oref shadow iob: match (javascript "), report.message)
        XCTAssertEqual(routeLines.all, [])
        XCTAssertEqual(javascript.calls.all, ["iob"])
        XCTAssertEqual(swift.calls.all, ["iob"])
    }

    func testIOBBothReturnsJavaScriptWhenSwiftDiffers() async throws {
        setIOBMode("both")
        let entries = [Self.iobEntry()]
        let javascript = iobEngine { entries }
        let other = [Self.iobEntry(iob: 1.5)]
        let swift = iobEngine { other }

        let result = try await iob(from: router(javascript, swift))

        XCTAssertEqual(result, entries)
        let report = try await shadowReport()
        XCTAssertEqual(report.outcome, .mismatch)
        XCTAssertEqual(report.differences, [JSONDifference(path: "[0].iob", lhs: "1.25", rhs: "1.5")])
        XCTAssertTrue(report.message.contains("[0].iob: 1.25 ≠ 1.5"), report.message)
        XCTAssertEqual(swift.calls.all, ["iob"])
    }

    func testIOBBothMatchesWhenATimeIsOneMillisecondOff() async throws {
        setIOBMode("both")
        let entries = [Self.iobEntry()]
        let javascript = iobEngine { entries }
        let other = [Self.iobEntry(time: 501)]
        let swift = iobEngine { other }

        let result = try await iob(from: router(javascript, swift))

        XCTAssertEqual(result, entries)
        let report = try await shadowReport()
        XCTAssertEqual(report.outcome, .match, report.message)
        XCTAssertTrue(report.differences.isEmpty)
    }

    func testIOBBothReportsATimeTwoMillisecondsOff() async throws {
        setIOBMode("both")
        let entries = [Self.iobEntry()]
        let javascript = iobEngine { entries }
        let other = [Self.iobEntry(time: 502)]
        let swift = iobEngine { other }

        let result = try await iob(from: router(javascript, swift))

        XCTAssertEqual(result, entries)
        let report = try await shadowReport()
        XCTAssertEqual(report.outcome, .mismatch)
        XCTAssertEqual(report.differences.map(\.path), ["[0].time"])
    }

    func testIOBBothReturnsJavaScriptWhenSwiftThrows() async throws {
        setIOBMode("both")
        let entries = [Self.iobEntry()]
        let javascript = iobEngine { entries }
        let swift = iobEngine { throw FakeError(description: "swift failed") }

        let result = try await iob(from: router(javascript, swift))

        XCTAssertEqual(result, entries)
        let report = try await shadowReport()
        XCTAssertEqual(report.outcome, .swiftFailed)
        XCTAssertEqual(report.swiftError, "swift failed")
        XCTAssertNil(report.javascriptError)
        XCTAssertEqual(swift.calls.all, ["iob"])
    }

    /// Every time of the result may be 1 ms off, in either direction, and no more; the other numbers not at all.
    func testIOBComparisonAllowsOneMillisecondOnEveryTimeAndNothingElse() throws {
        func paths(_ other: IOBEntry) throws -> [String] {
            let base = [Self.iobEntry()]
            let forward = try OrefEngineRouter.iobComparison.differences(base, [other], encoder: JSONCoding.encoder)
            let backward = try OrefEngineRouter.iobComparison.differences([other], base, encoder: JSONCoding.encoder)
            XCTAssertEqual(forward.map(\.path), backward.map(\.path))
            return forward.map(\.path)
        }
        let bolus: UInt64 = 1_781_092_000_000
        let temp: Decimal = 1_781_092_200_000
        let times: [(path: String, oneOff: IOBEntry, twoOff: IOBEntry)] = [
            ("[0].time", Self.iobEntry(time: 501), Self.iobEntry(time: 502)),
            ("[0].iobWithZeroTemp.time", Self.iobEntry(zeroTempTime: 501), Self.iobEntry(zeroTempTime: 502)),
            ("[0].lastTemp.timestamp", Self.iobEntry(tempTimestamp: 501), Self.iobEntry(tempTimestamp: 502)),
            ("[0].lastTemp.started_at", Self.iobEntry(tempStartedAt: 501), Self.iobEntry(tempStartedAt: 502)),
            ("[0].lastBolusTime", Self.iobEntry(lastBolusTime: bolus + 1), Self.iobEntry(lastBolusTime: bolus + 2)),
            ("[0].lastTemp.date", Self.iobEntry(tempDate: temp + 1), Self.iobEntry(tempDate: temp + 2))
        ]
        for (path, oneOff, twoOff) in times {
            XCTAssertEqual(try paths(oneOff), [], path)
            XCTAssertEqual(try paths(twoOff), [path], path)
        }

        XCTAssertEqual(try paths(Self.iobEntry()), [])
        let almost = try XCTUnwrap(Decimal(string: "1.2500000001"))
        XCTAssertEqual(try paths(Self.iobEntry(iob: almost)), ["[0].iob"])
        XCTAssertEqual(try paths(Self.iobEntry(tempDuration: 30.01)), ["[0].lastTemp.duration"])
    }

    // MARK: - Meal

    func testMealDefaultModeCallsOnlyJavaScript() async throws {
        let expected = Self.mealResult()
        let javascript = mealEngine { expected }
        let other = Self.mealResult(mealCOB: 30)
        let swift = mealEngine { other }

        let result = try await meal(from: router(javascript, swift))

        try assertSameMeal(result, expected)
        XCTAssertEqual(javascript.calls.all, ["meal"])
        XCTAssertEqual(swift.calls.all, [])
        XCTAssertEqual(routeLines.all, [])
        try await assertNoShadow()
    }

    /// Each function has its own stored choice.
    func testMealIsNotRoutedByTheProfileOrIOBChoice() async throws {
        setMode("swift")
        setIOBMode("both")
        let entered = Self.mealResult()
        let javascript = mealEngine { entered }
        let other = Self.mealResult(mealCOB: 30)
        let swift = mealEngine { other }
        let router = router(javascript, swift)

        XCTAssertEqual(router.implementation(for: .meal), .javascript)
        _ = try await meal(from: router)

        XCTAssertEqual(javascript.calls.all, ["meal"])
        XCTAssertEqual(swift.calls.all, [])
        XCTAssertEqual(routeLines.all, [])
        try await assertNoShadow()
    }

    func testMealSwiftModeCallsOnlySwiftAndLogsTheRoute() async throws {
        setMealMode("swift")
        let expected = Self.mealResult(mealCOB: 30)
        let other = Self.mealResult()
        let javascript = mealEngine { other }
        let swift = mealEngine { expected }
        let router = router(javascript, swift)

        XCTAssertEqual(router.implementation(for: .meal), .swift)
        let result = try await meal(from: router)

        try assertSameMeal(result, expected)
        XCTAssertEqual(javascript.calls.all, [])
        XCTAssertEqual(swift.calls.all, ["meal"])
        XCTAssertEqual(routeLines.all, ["oref meal: swift"])
        try await assertNoShadow()
    }

    func testMealBothReturnsJavaScriptWhenSwiftMatches() async throws {
        setMealMode("both")
        let expected = Self.mealResult()
        let javascript = mealEngine { expected }
        let same = Self.mealResult()
        let swift = mealEngine { same }

        let result = try await meal(from: router(javascript, swift))

        try assertSameMeal(result, expected)
        let report = try await shadowReport()
        XCTAssertEqual(report.function, .meal)
        XCTAssertEqual(report.outcome, .match)
        XCTAssertTrue(report.differences.isEmpty)
        XCTAssertNil(report.detail)
        XCTAssertTrue(report.message.hasPrefix("oref shadow meal: match (javascript "), report.message)
        XCTAssertEqual(routeLines.all, [])
        XCTAssertEqual(javascript.calls.all, ["meal"])
        XCTAssertEqual(swift.calls.all, ["meal"])
    }

    func testMealBothReturnsJavaScriptWhenSwiftDiffers() async throws {
        setMealMode("both")
        let expected = Self.mealResult()
        let javascript = mealEngine { expected }
        let other = Self.mealResult(mealCOB: 30)
        let swift = mealEngine { other }

        let result = try await meal(from: router(javascript, swift))

        try assertSameMeal(result, expected)
        let report = try await shadowReport()
        XCTAssertEqual(report.outcome, .mismatch)
        XCTAssertEqual(report.differences, [JSONDifference(path: "mealCOB", lhs: "22", rhs: "30")])
        XCTAssertTrue(report.message.contains("mealCOB: 22 ≠ 30"), report.message)
        XCTAssertEqual(swift.calls.all, ["meal"])
    }

    func testMealBothMatchesWhenLastCarbTimeIsOneMillisecondOff() async throws {
        setMealMode("both")
        let expected = Self.mealResult()
        let javascript = mealEngine { expected }
        let other = Self.mealResult(lastCarbTime: Self.mealCarbTime + 1)
        let swift = mealEngine { other }

        let result = try await meal(from: router(javascript, swift))

        try assertSameMeal(result, expected)
        let report = try await shadowReport()
        XCTAssertEqual(report.outcome, .match, report.message)
        XCTAssertTrue(report.differences.isEmpty)
    }

    func testMealBothReportsLastCarbTimeTwoMillisecondsOff() async throws {
        setMealMode("both")
        let expected = Self.mealResult()
        let javascript = mealEngine { expected }
        let other = Self.mealResult(lastCarbTime: Self.mealCarbTime + 2)
        let swift = mealEngine { other }

        let result = try await meal(from: router(javascript, swift))

        try assertSameMeal(result, expected)
        let report = try await shadowReport()
        XCTAssertEqual(report.outcome, .mismatch)
        XCTAssertEqual(report.differences.map(\.path), ["lastCarbTime"])
    }

    func testMealBothReturnsJavaScriptWhenSwiftThrows() async throws {
        setMealMode("both")
        let expected = Self.mealResult()
        let javascript = mealEngine { expected }
        let swift = mealEngine { throw IAPSMealError.emptyBasalProfile }

        let result = try await meal(from: router(javascript, swift))

        try assertSameMeal(result, expected)
        let report = try await shadowReport()
        XCTAssertEqual(report.outcome, .swiftFailed)
        XCTAssertEqual(report.swiftError, IAPSMealError.emptyBasalProfile.description)
        XCTAssertNil(report.javascriptError)
        XCTAssertEqual(swift.calls.all, ["meal"])
    }

    /// Every number differs at the smallest change, in either direction; only `lastCarbTime` may be 1 ms off.
    func testMealComparisonAllowsOneMillisecondOnLastCarbTimeAndNothingElse() throws {
        let base = Self.mealResult()
        func paths(_ change: (inout RecentCarbs) -> Void) throws -> [String] {
            var other = base
            change(&other)
            let forward = try OrefEngineRouter.mealComparison.differences(base, other, encoder: JSONCoding.encoder)
            let backward = try OrefEngineRouter.mealComparison.differences(other, base, encoder: JSONCoding.encoder)
            XCTAssertEqual(forward.map(\.path), backward.map(\.path))
            return forward.map(\.path)
        }

        XCTAssertEqual(try paths { _ in }, [])
        let numbers: [(path: String, keyPath: WritableKeyPath<RecentCarbs, Double>)] = [
            ("carbs", \.carbs), ("nsCarbs", \.nsCarbs), ("bwCarbs", \.bwCarbs), ("journalCarbs", \.journalCarbs),
            ("mealCOB", \.mealCOB), ("maxDeviation", \.maxDeviation), ("minDeviation", \.minDeviation),
            ("slopeFromMaxDeviation", \.slopeFromMaxDeviation), ("slopeFromMinDeviation", \.slopeFromMinDeviation)
        ]
        for (path, keyPath) in numbers {
            XCTAssertEqual(try paths { $0[keyPath: keyPath] = $0[keyPath: keyPath].nextUp }, [path], path)
            XCTAssertEqual(try paths { $0[keyPath: keyPath] = $0[keyPath: keyPath].nextDown }, [path], path)
        }
        let deviation = try XCTUnwrap(base.currentDeviation)
        XCTAssertEqual(try paths { $0.currentDeviation = deviation.nextUp }, ["currentDeviation"])
        XCTAssertEqual(try paths { $0.currentDeviation = nil }, ["currentDeviation"])
        XCTAssertEqual(try paths { $0.allDeviations[1] = $0.allDeviations[1].nextUp }, ["allDeviations[1]"])
        XCTAssertEqual(try paths { $0.allDeviations.append(0) }, ["allDeviations"])
        XCTAssertEqual(try paths { $0.bwFound = false }, ["bwFound"])

        let time = Self.mealCarbTime
        XCTAssertEqual(try paths { $0.lastCarbTime = time + 1 }, [])
        XCTAssertEqual(try paths { $0.lastCarbTime = time - 1 }, [])
        XCTAssertEqual(try paths { $0.lastCarbTime = time + 2 }, ["lastCarbTime"])
        XCTAssertEqual(try paths { $0.lastCarbTime = time - 2 }, ["lastCarbTime"])
        XCTAssertEqual(try paths { $0.lastCarbTime = nil }, ["lastCarbTime"])
    }

    // MARK: - Autosens

    func testAutosensDefaultModeCallsOnlyJavaScript() async throws {
        let expected = Self.autosensResult()
        let javascript = autosensEngine { expected }
        let other = Self.autosensResult(ratio: 1.2, newisf: 42)
        let swift = autosensEngine { other }

        let result = try await autosens(from: router(javascript, swift))

        assertSameAutosens(result, expected)
        XCTAssertEqual(javascript.calls.all, ["autosens"])
        XCTAssertEqual(swift.calls.all, [])
        XCTAssertEqual(routeLines.all, [])
        try await assertNoShadow()
    }

    /// Each function has its own stored choice.
    func testAutosensIsNotRoutedByTheOtherFunctionsChoices() async throws {
        setMode("swift")
        setIOBMode("both")
        setMealMode("swift")
        let expected = Self.autosensResult()
        let javascript = autosensEngine { expected }
        let other = Self.autosensResult(ratio: 1.2, newisf: 42)
        let swift = autosensEngine { other }
        let router = router(javascript, swift)

        XCTAssertEqual(router.implementation(for: .autosens), .javascript)
        _ = try await autosens(from: router)

        XCTAssertEqual(javascript.calls.all, ["autosens"])
        XCTAssertEqual(swift.calls.all, [])
        XCTAssertEqual(routeLines.all, [])
        try await assertNoShadow()
    }

    func testAutosensSwiftModeCallsOnlySwiftAndLogsTheRoute() async throws {
        setAutosensMode("swift")
        let expected = Self.autosensResult(ratio: 1.2, newisf: 42)
        let other = Self.autosensResult()
        let javascript = autosensEngine { other }
        let swift = autosensEngine { expected }
        let router = router(javascript, swift)

        XCTAssertEqual(router.implementation(for: .autosens), .swift)
        let result = try await autosens(from: router)

        assertSameAutosens(result, expected)
        XCTAssertEqual(javascript.calls.all, [])
        XCTAssertEqual(swift.calls.all, ["autosens"])
        XCTAssertEqual(routeLines.all, ["oref autosens: swift"])
        try await assertNoShadow()
    }

    func testAutosensBothReturnsJavaScriptWhenSwiftMatches() async throws {
        setAutosensMode("both")
        let expected = Self.autosensResult()
        let javascript = autosensEngine { expected }
        let same = Self.autosensResult()
        let swift = autosensEngine { same }

        let result = try await autosens(from: router(javascript, swift))

        assertSameAutosens(result, expected)
        let report = try await shadowReport()
        XCTAssertEqual(report.function, .autosens)
        XCTAssertEqual(report.outcome, .match)
        XCTAssertTrue(report.differences.isEmpty)
        XCTAssertNil(report.detail)
        XCTAssertTrue(report.message.hasPrefix("oref shadow autosens: match (javascript "), report.message)
        XCTAssertEqual(routeLines.all, [])
        XCTAssertEqual(javascript.calls.all, ["autosens"])
        XCTAssertEqual(swift.calls.all, ["autosens"])
    }

    func testAutosensBothReturnsJavaScriptWhenSwiftDiffers() async throws {
        setAutosensMode("both")
        let expected = Self.autosensResult()
        let javascript = autosensEngine { expected }
        let other = Self.autosensResult(ratio: 1.2)
        let swift = autosensEngine { other }

        let result = try await autosens(from: router(javascript, swift))

        assertSameAutosens(result, expected)
        let report = try await shadowReport()
        XCTAssertEqual(report.outcome, .mismatch)
        XCTAssertEqual(report.differences, [JSONDifference(path: "ratio", lhs: "0.97", rhs: "1.2")])
        XCTAssertTrue(report.message.contains("ratio: 0.97 ≠ 1.2"), report.message)
        XCTAssertEqual(swift.calls.all, ["autosens"])
    }

    func testAutosensBothReportsANewISFOnOneSideOnly() async throws {
        setAutosensMode("both")
        let expected = Self.autosensResult()
        let javascript = autosensEngine { expected }
        let other = Self.autosensResult(newisf: nil)
        let swift = autosensEngine { other }

        let result = try await autosens(from: router(javascript, swift))

        assertSameAutosens(result, expected)
        let report = try await shadowReport()
        XCTAssertEqual(report.outcome, .mismatch)
        XCTAssertEqual(report.differences, [JSONDifference(path: "newisf", lhs: "52", rhs: JSONComparison.missing)])
    }

    func testAutosensBothReturnsJavaScriptWhenSwiftThrows() async throws {
        setAutosensMode("both")
        let expected = Self.autosensResult()
        let javascript = autosensEngine { expected }
        let swift = autosensEngine { throw IAPSAutosensError.ratioNotANumber }

        let result = try await autosens(from: router(javascript, swift))

        assertSameAutosens(result, expected)
        let report = try await shadowReport()
        XCTAssertEqual(report.outcome, .swiftFailed)
        XCTAssertEqual(report.swiftError, IAPSAutosensError.ratioNotANumber.description)
        XCTAssertNil(report.javascriptError)
        XCTAssertEqual(swift.calls.all, ["autosens"])
    }

    /// The smallest change of `ratio` or `newisf`, in either direction, is a difference; so is a `timestamp`
    /// on one side only.
    func testAutosensComparisonIsExact() throws {
        func paths(_ other: Autosens) throws -> [String] {
            let base = Self.autosensResult()
            let forward = try OrefEngineRouter.autosensComparison.differences(base, other, encoder: JSONCoding.encoder)
            let backward = try OrefEngineRouter.autosensComparison.differences(other, base, encoder: JSONCoding.encoder)
            XCTAssertEqual(forward.map(\.path), backward.map(\.path))
            return forward.map(\.path)
        }
        func decimal(_ text: String) throws -> Decimal { try XCTUnwrap(Decimal(string: text)) }

        XCTAssertEqual(try paths(Self.autosensResult()), [])
        // the same values in other digits: parsed from text against made from a `Double` (a float literal)
        XCTAssertEqual(try paths(Self.autosensResult(ratio: decimal("0.97"), newisf: decimal("52"))), [])
        XCTAssertEqual(try paths(Self.autosensResult(ratio: decimal("0.9700"), newisf: decimal("52.00"))), [])
        XCTAssertEqual(try paths(Self.autosensResult(ratio: decimal("0.970000000001"))), ["ratio"])
        XCTAssertEqual(try paths(Self.autosensResult(ratio: decimal("0.969999999999"))), ["ratio"])
        XCTAssertEqual(try paths(Self.autosensResult(newisf: decimal("52.000000000001"))), ["newisf"])
        XCTAssertEqual(try paths(Self.autosensResult(newisf: decimal("51.999999999999"))), ["newisf"])
        XCTAssertEqual(try paths(Self.autosensResult(newisf: nil)), ["newisf"])
        XCTAssertEqual(try paths(Autosens(ratio: 0.97, newisf: 52, timestamp: Self.clock)), ["timestamp"])
    }

    // MARK: - Auto ISF

    func testAutoISFDefaultModeCallsOnlyJavaScript() async throws {
        let expected = autoISFResult()
        let javascript = autoISFEngine { expected }
        let other = autoISFResult(ratio: 1.2)
        let swift = autoISFEngine { other }

        let result = try await autoISF(from: router(javascript, swift))

        try assertSameProfile(result, expected)
        XCTAssertEqual(javascript.calls.all, ["autosISF"])
        XCTAssertEqual(swift.calls.all, [])
        XCTAssertEqual(routeLines.all, [])
        try await assertNoShadow()
    }

    /// Each function has its own stored choice.
    func testAutoISFIsNotRoutedByTheOtherFunctionsChoices() async throws {
        setMode("swift")
        setIOBMode("both")
        setMealMode("swift")
        setAutosensMode("both")
        let expected = autoISFResult()
        let javascript = autoISFEngine { expected }
        let other = autoISFResult(ratio: 1.2)
        let swift = autoISFEngine { other }
        let router = router(javascript, swift)

        XCTAssertEqual(router.implementation(for: .autoISF), .javascript)
        _ = try await autoISF(from: router)

        XCTAssertEqual(javascript.calls.all, ["autosISF"])
        XCTAssertEqual(swift.calls.all, [])
        XCTAssertEqual(routeLines.all, [])
        try await assertNoShadow()
    }

    func testAutoISFSwiftModeCallsOnlySwiftAndLogsTheRoute() async throws {
        setAutoISFMode("swift")
        let expected = autoISFResult(ratio: 1.2)
        let other = autoISFResult()
        let javascript = autoISFEngine { other }
        let swift = autoISFEngine { expected }
        let router = router(javascript, swift)

        XCTAssertEqual(router.implementation(for: .autoISF), .swift)
        let result = try await autoISF(from: router)

        try assertSameProfile(result, expected)
        XCTAssertEqual(javascript.calls.all, [])
        XCTAssertEqual(swift.calls.all, ["autosISF"])
        XCTAssertEqual(routeLines.all, ["oref autoISF: swift"])
        try await assertNoShadow()
    }

    func testAutoISFBothReturnsJavaScriptWhenSwiftMatches() async throws {
        setAutoISFMode("both")
        let expected = autoISFResult()
        let javascript = autoISFEngine { expected }
        let same = autoISFResult()
        let swift = autoISFEngine { same }

        let result = try await autoISF(from: router(javascript, swift))

        try assertSameProfile(result, expected)
        let report = try await shadowReport()
        XCTAssertEqual(report.function, .autoISF)
        XCTAssertEqual(report.outcome, .match)
        XCTAssertTrue(report.differences.isEmpty)
        XCTAssertNil(report.detail)
        XCTAssertTrue(report.message.hasPrefix("oref shadow autoISF: match (javascript "), report.message)
        XCTAssertEqual(routeLines.all, [])
        XCTAssertEqual(javascript.calls.all, ["autosISF"])
        XCTAssertEqual(swift.calls.all, ["autosISF"])
    }

    func testAutoISFBothReturnsJavaScriptWhenSwiftDiffers() async throws {
        setAutoISFMode("both")
        let expected = autoISFResult()
        let javascript = autoISFEngine { expected }
        let other = autoISFResult(ratio: 1.2)
        let swift = autoISFEngine { other }

        let result = try await autoISF(from: router(javascript, swift))

        try assertSameProfile(result, expected)
        let report = try await shadowReport()
        XCTAssertEqual(report.outcome, .mismatch)
        XCTAssertEqual(report.differences, [JSONDifference(path: "aisf", lhs: "1.15", rhs: "1.2")])
        XCTAssertTrue(report.message.contains("aisf: 1.15 ≠ 1.2"), report.message)
        XCTAssertEqual(swift.calls.all, ["autosISF"])
    }

    /// JavaScript's `1.005` is held as `1.0049999999999997952`, read through a `Double`; Swift keeps the input's
    /// `1.005`. Only Swift's result is changed for the comparison: the router still returns it as it is.
    func testAutoISFBothMatchesABasalRateTheAppReadsThroughADouble() async throws {
        setAutoISFMode("both")
        var expected = autoISFResult()
        expected.basalProfile = try Self.basalSchedule(readFrom: "1.005")
        var other = autoISFResult()
        other.basalProfile = try [BasalProfileEntry(start: "00:00:00", minutes: 0, rate: Self.decimal("1.005"))]
        XCTAssertNotEqual(expected.basalProfile, other.basalProfile)
        let javascript = autoISFEngine { [expected] in expected }
        let swift = autoISFEngine { [other] in other }

        let result = try await autoISF(from: router(javascript, swift))
        try assertSameProfile(result, expected)
        let report = try await shadowReport()
        XCTAssertEqual(report.outcome, .match, report.message)

        setAutoISFMode("swift")
        let swiftResult = try await autoISF(from: router(javascript, swift))
        XCTAssertEqual(swiftResult.basalProfile, other.basalProfile)
    }

    func testAutoISFBothReturnsJavaScriptWhenSwiftThrows() async throws {
        setAutoISFMode("both")
        let expected = autoISFResult()
        let javascript = autoISFEngine { expected }
        let swift = autoISFEngine { throw IAPSAutoISFError.notANumber(field: "smb_delivery_ratio") }

        let result = try await autoISF(from: router(javascript, swift))

        try assertSameProfile(result, expected)
        let report = try await shadowReport()
        XCTAssertEqual(report.outcome, .swiftFailed)
        XCTAssertEqual(report.swiftError, IAPSAutoISFError.notANumber(field: "smb_delivery_ratio").description)
        XCTAssertNil(report.javascriptError)
        XCTAssertEqual(swift.calls.all, ["autosISF"])
    }

    /// JavaScript's result against Swift's as the router compares them: the smallest change of a number, in
    /// either direction, and any change of a text or flag is a difference. A basal rate differs only where a
    /// `Double` does.
    func testAutoISFComparisonIsExact() throws {
        let base = autoISFResult()
        func changedPaths(_ javascript: Profile, _ change: (inout Profile) throws -> Void) throws -> [String] {
            var swift = javascript
            try change(&swift)
            let compared = try OrefEngineRouter.autoISFAsRead(swift)
            let comparison = OrefEngineRouter.autoISFComparison
            let forward = try comparison.differences(javascript, compared, encoder: JSONCoding.encoder)
            let backward = try comparison.differences(compared, javascript, encoder: JSONCoding.encoder)
            XCTAssertEqual(forward.map(\.path), backward.map(\.path))
            return forward.map(\.path)
        }
        func paths(_ change: (inout Profile) throws -> Void) throws -> [String] {
            try changedPaths(base, change)
        }

        XCTAssertEqual(try paths { _ in }, [])
        let numbers: [(path: String, keyPath: WritableKeyPath<Profile, Double>)] = [
            ("smb_delivery_ratio", \.smbDeliveryRatio), ("maxSMBBasalMinutes", \.maxSMBBasalMinutes),
            ("maxUAMSMBBasalMinutes", \.maxUAMSMBBasalMinutes), ("sens", \.sens), ("current_basal", \.currentBasal)
        ]
        for (path, keyPath) in numbers {
            XCTAssertEqual(try paths { $0[keyPath: keyPath] = $0[keyPath: keyPath].nextUp }, [path], path)
            XCTAssertEqual(try paths { $0[keyPath: keyPath] = $0[keyPath: keyPath].nextDown }, [path], path)
        }
        let ratio = try XCTUnwrap(base.aisf)
        XCTAssertEqual(try paths { $0.aisf = ratio.nextUp }, ["aisf"])
        XCTAssertEqual(try paths { $0.aisf = ratio.nextDown }, ["aisf"])
        XCTAssertEqual(try paths { $0.aisf = nil }, ["aisf"])
        let oldISF = try XCTUnwrap(base.oldISF)
        XCTAssertEqual(try paths { $0.oldISF = oldISF.nextUp }, ["old_isf"])
        XCTAssertEqual(try paths { $0.basalRate = 0.8 }, ["basal_rate"])
        XCTAssertEqual(try paths { $0.setBasal = true }, ["set_basal"])
        XCTAssertEqual(try paths { $0.microbolusAllowed = false }, ["microbolusAllowed"])
        XCTAssertEqual(try paths { $0.iaps.autoisf = false }, ["iaps.autoisf"])

        XCTAssertEqual(try paths { $0.autoISFReasons = "bg 1.15, pp 1, dura 1, acce 1.01" }, ["autoISFreasons"])
        XCTAssertEqual(try paths { $0.autoISFReasons = nil }, ["autoISFreasons"])
        XCTAssertEqual(try paths { $0.autoISFString = "Auto ISF ratio 1.15" }, ["autoISFstring"])

        // a rate JavaScript's answer holds as read through a `Double`, against Swift's digits
        var javascript = base
        javascript.basalProfile = try Self.basalSchedule(readFrom: "1.005")
        func rate(_ text: String) throws -> [BasalProfileEntry] {
            try [BasalProfileEntry(start: "00:00:00", minutes: 0, rate: Self.decimal(text))]
        }
        XCTAssertEqual(try changedPaths(javascript) { $0.basalProfile = try rate("1.005") }, [])
        // the next `Double` up, and a pump step
        XCTAssertEqual(
            try changedPaths(javascript) { $0.basalProfile = try rate("1.0050000000000001") },
            ["basalprofile[0].rate"]
        )
        XCTAssertEqual(try changedPaths(javascript) { $0.basalProfile = try rate("1.006") }, ["basalprofile[0].rate"])
        // compared as they are, the two representations of 1.005 differ
        var swift = javascript
        swift.basalProfile = try rate("1.005")
        let unread = try OrefEngineRouter.autoISFComparison.differences(javascript, swift, encoder: JSONCoding.encoder)
        XCTAssertEqual(unread.map(\.path), ["basalprofile[0].rate"])
    }

    // MARK: - Determine basal

    func testDetermineBasalDefaultModeCallsOnlyJavaScript() async throws {
        let expected = Self.suggestion()
        let javascript = determineBasalEngine { expected }
        let other = Self.suggestion(rate: 0.5)
        let swift = determineBasalEngine { other }
        let router = router(javascript, swift)

        XCTAssertEqual(router.implementation(for: .determineBasal), .javascript)
        let result = try await determineBasal(from: router)

        XCTAssertEqual(result, expected)
        XCTAssertEqual(javascript.calls.all, ["determineBasal"])
        XCTAssertEqual(swift.calls.all, [])
        XCTAssertEqual(routeLines.all, [])
        try await assertNoShadow()
    }

    /// Each function has its own stored choice.
    func testDetermineBasalIsNotRoutedByTheOtherFunctionsChoices() async throws {
        setMode("swift")
        setIOBMode("both")
        setMealMode("swift")
        setAutosensMode("both")
        setAutoISFMode("swift")
        let expected = Self.suggestion()
        let javascript = determineBasalEngine { expected }
        let other = Self.suggestion(rate: 0.5)
        let swift = determineBasalEngine { other }
        let router = router(javascript, swift)

        XCTAssertEqual(router.implementation(for: .determineBasal), .javascript)
        let result = try await determineBasal(from: router)

        XCTAssertEqual(result, expected)
        XCTAssertEqual(javascript.calls.all, ["determineBasal"])
        XCTAssertEqual(swift.calls.all, [])
        XCTAssertEqual(routeLines.all, [])
        try await assertNoShadow()
    }

    func testDetermineBasalSwiftModeCallsOnlySwiftAndLogsTheRoute() async throws {
        setDetermineBasalMode("swift")
        let expected = Self.suggestion(rate: 0.5)
        let other = Self.suggestion()
        let javascript = determineBasalEngine { other }
        let swift = determineBasalEngine { expected }
        let router = router(javascript, swift)

        XCTAssertEqual(router.implementation(for: .determineBasal), .swift)
        let result = try await determineBasal(from: router)

        XCTAssertEqual(result, expected)
        XCTAssertEqual(javascript.calls.all, [])
        XCTAssertEqual(swift.calls.all, ["determineBasal"])
        XCTAssertEqual(routeLines.all, ["oref determineBasal: swift"])
        try await assertNoShadow()
    }

    func testDetermineBasalBothReturnsJavaScriptWhenSwiftMatches() async throws {
        setDetermineBasalMode("both")
        let expected = Self.suggestion()
        let javascript = determineBasalEngine { expected }
        let same = Self.suggestion()
        let swift = determineBasalEngine { same }

        let result = try await determineBasal(from: router(javascript, swift))

        XCTAssertEqual(result, expected)
        let report = try await shadowReport()
        XCTAssertEqual(report.function, .determineBasal)
        XCTAssertEqual(report.outcome, .match, report.message)
        XCTAssertTrue(report.differences.isEmpty)
        XCTAssertNil(report.detail)
        XCTAssertTrue(report.message.hasPrefix("oref shadow determineBasal: match (javascript "), report.message)
        XCTAssertEqual(routeLines.all, [])
        XCTAssertEqual(javascript.calls.all, ["determineBasal"])
        XCTAssertEqual(swift.calls.all, ["determineBasal"])
    }

    /// A differing rate, SMB, reason or prediction element is a mismatch at its path; JavaScript's result is
    /// returned each time.
    func testDetermineBasalBothReturnsJavaScriptWhenSwiftDiffers() async throws {
        setDetermineBasalMode("both")
        let expected = Self.suggestion()
        let cases: [(path: String, swift: Suggestion, values: (javascript: String, swift: String))] = [
            ("rate", Self.suggestion(rate: 0.5), ("0.75", "0.5")),
            ("units", Self.suggestion(units: 0.5), ("0.25", "0.5")),
            (
                "reason",
                Self.suggestion(reason: "Eventual BG 128 >= 100"),
                ("\"\(expected.reason)\"", "\"Eventual BG 128 >= 100\"")
            ),
            ("predBGs.IOB[2]", Self.suggestion(iobPrediction: [135, 133, 132, 130]), ("131", "132"))
        ]
        for (path, other, values) in cases {
            reports = Reports()
            let javascript = determineBasalEngine { expected }
            let swift = determineBasalEngine { other }

            let result = try await determineBasal(from: router(javascript, swift))

            XCTAssertEqual(result, expected, path)
            let report = try await shadowReport()
            XCTAssertEqual(report.function, .determineBasal, path)
            XCTAssertEqual(report.outcome, .mismatch, path)
            XCTAssertEqual(report.differences, [JSONDifference(path: path, lhs: values.javascript, rhs: values.swift)], path)
            XCTAssertTrue(report.message.contains("\(path): \(values.javascript) ≠ \(values.swift)"), report.message)
            XCTAssertEqual(swift.calls.all, ["determineBasal"], path)
        }
    }

    func testDetermineBasalBothReturnsJavaScriptWhenSwiftThrows() async throws {
        setDetermineBasalMode("both")
        let expected = Self.suggestion()
        let javascript = determineBasalEngine { expected }
        let swift = determineBasalEngine { throw IAPSDetermineBasalError.notWhole(field: "eventualBG") }

        let result = try await determineBasal(from: router(javascript, swift))

        XCTAssertEqual(result, expected)
        let report = try await shadowReport()
        XCTAssertEqual(report.outcome, .swiftFailed)
        XCTAssertEqual(report.swiftError, IAPSDetermineBasalError.notWhole(field: "eventualBG").description)
        XCTAssertNil(report.javascriptError)
        XCTAssertEqual(swift.calls.all, ["determineBasal"])
    }

    func testDetermineBasalBothRethrowsTheJavaScriptError() async throws {
        setDetermineBasalMode("both")
        let javascript = determineBasalEngine { throw FakeError(description: "script failed") }
        let other = Self.suggestion()
        let swift = determineBasalEngine { other }

        do {
            _ = try await determineBasal(from: router(javascript, swift))
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual((error as? FakeError)?.description, "script failed")
        }
        let report = try await shadowReport()
        XCTAssertEqual(report.outcome, .javascriptFailed)
        XCTAssertEqual(report.javascriptError, "script failed")
        XCTAssertNil(report.swiftError)
        XCTAssertEqual(swift.calls.all, ["determineBasal"])
    }

    /// JavaScript's result against Swift's as the router compares them: the smallest change of a number, in
    /// either direction, and any change of a text, a prediction element or a curve's length is a difference;
    /// so is a `timestamp` on one side only. `deliverAt` may be 1 ms off, in either direction, and no more;
    /// `reservoir` may be a rounding step off.
    /// The numbers are changed in the JSON and read back as the app reads JavaScript's answer.
    func testDetermineBasalComparisonIsExactAndAllowsOneMillisecondOnDeliverAt() throws {
        let base = Self.suggestion()
        let baseObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONCoding.encoder.encode(base)) as? [String: Any]
        )
        func paths(_ other: Suggestion) throws -> [String] {
            let comparison = OrefEngineRouter.determineBasalComparison
            let forward = try comparison.differences(base, other, encoder: JSONCoding.encoder)
            let backward = try comparison.differences(other, base, encoder: JSONCoding.encoder)
            XCTAssertEqual(forward.map(\.path), backward.map(\.path))
            return forward.map(\.path)
        }
        func read(_ change: (inout [String: Any]) throws -> Void) throws -> Suggestion {
            var object = baseObject
            try change(&object)
            return try JSONCoding.decoder.decode(Suggestion.self, from: JSONSerialization.data(withJSONObject: object))
        }
        /// A number with the shortest digits of the `Double`, as JavaScript writes it.
        func number(_ value: Double) -> NSDecimalNumber {
            NSDecimalNumber(string: value.description, locale: Locale(identifier: "en_US_POSIX"))
        }
        func curve(_ name: String, _ change: (inout [Int]) -> Void) throws -> Suggestion {
            try read {
                var curves = try XCTUnwrap($0["predBGs"] as? [String: Any])
                var values = try XCTUnwrap(curves[name] as? [Int])
                change(&values)
                curves[name] = values
                $0["predBGs"] = curves
            }
        }

        XCTAssertEqual(try paths(base), [])
        XCTAssertEqual(try paths(read { _ in }), [])

        for (key, value) in Self.suggestionNumbers {
            XCTAssertEqual((baseObject[key] as? NSNumber)?.doubleValue, value, key)
            // the reservoir may be a rounding step off, and no more than that
            let step: [String] = key == "reservoir" ? [] : [key]
            XCTAssertEqual(try paths(read { $0[key] = number(value.nextUp) }), step, key)
            XCTAssertEqual(try paths(read { $0[key] = number(value.nextDown) }), step, key)
            XCTAssertEqual(try paths(read { $0[key] = nil }), [key], key)
        }
        XCTAssertEqual(try paths(read { $0["reservoir"] = number(100.000001) }), ["reservoir"])
        XCTAssertEqual(try paths(read { $0["reservoir"] = number(99.999999) }), ["reservoir"])
        for (key, value) in [("eventualBG", 128), ("duration", 30)] {
            XCTAssertEqual((baseObject[key] as? NSNumber)?.intValue, value, key)
            XCTAssertEqual(try paths(read { $0[key] = value + 1 }), [key], key)
            XCTAssertEqual(try paths(read { $0[key] = value - 1 }), [key], key)
            XCTAssertEqual(try paths(read { $0[key] = nil }), [key], key)
        }

        for name in ["IOB", "ZT", "COB", "UAM"] {
            XCTAssertEqual(try paths(curve(name) { $0[1] += 1 }), ["predBGs.\(name)[1]"], name)
            XCTAssertEqual(try paths(curve(name) { $0[3] -= 1 }), ["predBGs.\(name)[3]"], name)
            XCTAssertEqual(try paths(curve(name) { $0.append(120) }), ["predBGs.\(name)"], name)
            XCTAssertEqual(try paths(curve(name) { $0.removeLast() }), ["predBGs.\(name)"], name)
        }
        XCTAssertEqual(
            try paths(read {
                var curves = try XCTUnwrap($0["predBGs"] as? [String: Any])
                curves["UAM"] = nil
                $0["predBGs"] = curves
            }),
            ["predBGs.UAM"]
        )

        XCTAssertEqual(try paths(read { $0["reason"] = base.reason + " " }), ["reason"])
        XCTAssertEqual(try paths(read { $0["reason"] = base.reason.replacingOccurrences(of: "0.25U", with: "0.2U") }), ["reason"])
        XCTAssertEqual(try paths(read { $0["temp"] = "percent" }), ["temp"])
        XCTAssertEqual(try paths(read { $0["error"] = "Error: CGM data is unchanged" }), ["error"])

        var other = base
        other.deliverAt = Self.time(501)
        XCTAssertEqual(try paths(other), [])
        other.deliverAt = Self.time(499)
        XCTAssertEqual(try paths(other), [])
        other.deliverAt = Self.time(502)
        XCTAssertEqual(try paths(other), ["deliverAt"])
        other.deliverAt = Self.time(498)
        XCTAssertEqual(try paths(other), ["deliverAt"])
        other.deliverAt = nil
        XCTAssertEqual(try paths(other), ["deliverAt"])

        other = base
        other.timestamp = Self.time(500)
        XCTAssertEqual(try paths(other), ["timestamp"])
    }

    // MARK: - Autotune

    func testAutotuneDefaultModeCallsOnlyJavaScript() async throws {
        let expected = autotuneResult()
        let javascript = autotuneEngine { expected }
        let other = autotuneResult(carbRatio: 9.5)
        let swift = autotuneEngine { other }
        let router = router(javascript, swift)

        XCTAssertEqual(router.implementation(for: .autotune), .javascript)
        let result = try await autotune(from: router)

        try assertSameProfile(result, expected)
        XCTAssertEqual(javascript.calls.all, ["autotune"])
        XCTAssertEqual(swift.calls.all, [])
        XCTAssertEqual(routeLines.all, [])
        try await assertNoShadow()
    }

    /// Each function has its own stored choice.
    func testAutotuneIsNotRoutedByTheOtherFunctionsChoices() async throws {
        setMode("swift")
        setIOBMode("both")
        setMealMode("swift")
        setAutosensMode("both")
        setAutoISFMode("swift")
        setDetermineBasalMode("both")
        let expected = autotuneResult()
        let javascript = autotuneEngine { expected }
        let other = autotuneResult(carbRatio: 9.5)
        let swift = autotuneEngine { other }
        let router = router(javascript, swift)

        XCTAssertEqual(router.implementation(for: .autotune), .javascript)
        let result = try await autotune(from: router)

        try assertSameProfile(result, expected)
        XCTAssertEqual(javascript.calls.all, ["autotune"])
        XCTAssertEqual(swift.calls.all, [])
        XCTAssertEqual(routeLines.all, [])
        try await assertNoShadow()
    }

    func testAutotuneSwiftModeCallsOnlySwiftAndLogsTheRoute() async throws {
        setAutotuneMode("swift")
        let expected = autotuneResult(carbRatio: 9.5)
        let other = autotuneResult()
        let javascript = autotuneEngine { other }
        let swift = autotuneEngine { expected }
        let router = router(javascript, swift)

        XCTAssertEqual(router.implementation(for: .autotune), .swift)
        let result = try await autotune(from: router)

        try assertSameProfile(result, expected)
        XCTAssertEqual(javascript.calls.all, [])
        XCTAssertEqual(swift.calls.all, ["autotune"])
        XCTAssertEqual(routeLines.all, ["oref autotune: swift"])
        try await assertNoShadow()
    }

    func testAutotuneBothReturnsJavaScriptWhenSwiftMatches() async throws {
        setAutotuneMode("both")
        let expected = autotuneResult()
        let javascript = autotuneEngine { expected }
        let same = autotuneResult()
        let swift = autotuneEngine { same }

        let result = try await autotune(from: router(javascript, swift))

        try assertSameProfile(result, expected)
        let report = try await shadowReport()
        XCTAssertEqual(report.function, .autotune)
        XCTAssertEqual(report.outcome, .match, report.message)
        XCTAssertTrue(report.differences.isEmpty)
        XCTAssertNil(report.detail)
        XCTAssertTrue(report.message.hasPrefix("oref shadow autotune: match (javascript "), report.message)
        XCTAssertEqual(routeLines.all, [])
        XCTAssertEqual(javascript.calls.all, ["autotune"])
        XCTAssertEqual(swift.calls.all, ["autotune"])
    }

    /// A differing basal rate, ISF or carb ratio is a mismatch at its paths; JavaScript's result is returned
    /// each time.
    func testAutotuneBothReturnsJavaScriptWhenSwiftDiffers() async throws {
        setAutotuneMode("both")
        let expected = autotuneResult()
        var rates = Array(repeating: 1.25, count: 24)
        rates[3] = 1.5
        let cases: [(label: String, swift: Profile, differences: [JSONDifference])] = [
            (
                "rate",
                autotuneResult(rates: rates),
                [JSONDifference(path: "basalprofile[3].rate", lhs: "1.25", rhs: "1.5")]
            ),
            (
                "ISF",
                autotuneResult(sensitivity: 45),
                [
                    JSONDifference(path: "isfProfile.sensitivities[0].sensitivity", lhs: "47.5", rhs: "45"),
                    JSONDifference(path: "sens", lhs: "47.5", rhs: "45")
                ]
            ),
            (
                "carb ratio",
                autotuneResult(carbRatio: 9.5),
                [JSONDifference(path: "carb_ratio", lhs: "9.25", rhs: "9.5")]
            )
        ]
        for (label, other, differences) in cases {
            reports = Reports()
            let javascript = autotuneEngine { expected }
            let swift = autotuneEngine { other }

            let result = try await autotune(from: router(javascript, swift))

            try assertSameProfile(result, expected)
            let report = try await shadowReport()
            XCTAssertEqual(report.function, .autotune, label)
            XCTAssertEqual(report.outcome, .mismatch, label)
            XCTAssertEqual(report.differences, differences, label)
            XCTAssertTrue(report.message.contains(differences[0].description), report.message)
            XCTAssertEqual(swift.calls.all, ["autotune"], label)
        }
    }

    func testAutotuneBothReturnsJavaScriptWhenSwiftThrows() async throws {
        setAutotuneMode("both")
        let expected = autotuneResult()
        let javascript = autotuneEngine { expected }
        let swift = autotuneEngine { throw IAPSAutotuneError.notANumber(field: "carb_ratio") }

        let result = try await autotune(from: router(javascript, swift))

        try assertSameProfile(result, expected)
        let report = try await shadowReport()
        XCTAssertEqual(report.outcome, .swiftFailed)
        XCTAssertEqual(report.swiftError, IAPSAutotuneError.notANumber(field: "carb_ratio").description)
        XCTAssertNil(report.javascriptError)
        XCTAssertEqual(swift.calls.all, ["autotune"])
    }

    func testAutotuneBothRethrowsTheJavaScriptError() async throws {
        setAutotuneMode("both")
        let javascript = autotuneEngine { throw FakeError(description: "script failed") }
        let other = autotuneResult()
        let swift = autotuneEngine { other }

        do {
            _ = try await autotune(from: router(javascript, swift))
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual((error as? FakeError)?.description, "script failed")
        }
        let report = try await shadowReport()
        XCTAssertEqual(report.outcome, .javascriptFailed)
        XCTAssertEqual(report.javascriptError, "script failed")
        XCTAssertNil(report.swiftError)
        XCTAssertEqual(swift.calls.all, ["autotune"])
    }

    /// Swift is given the instant the router takes before it calls JavaScript, not a time of its own read
    /// after JavaScript has answered.
    func testAutotuneBothGivesSwiftTheInstantTakenBeforeJavaScript() async throws {
        setAutotuneMode("both")
        let expected = autotuneResult()
        let javascript = autotuneEngine {
            // JavaScript takes a while: a time Swift read itself would be well after it was called
            Thread.sleep(forTimeInterval: 0.05)
            return expected
        }
        let same = autotuneResult()
        let swift = autotuneEngine { same }

        let before = Date()
        _ = try await autotune(from: router(javascript, swift))
        let report = try await shadowReport()

        XCTAssertEqual(report.outcome, .match, report.message)
        let called = javascript.autotuneTimes.all
        let given = swift.autotuneTimes.all
        XCTAssertEqual(called.count, 1)
        XCTAssertEqual(given.count, 1)
        let calledAt = try XCTUnwrap(called.first)
        let givenNow = try XCTUnwrap(given.first)
        XCTAssertLessThanOrEqual(before, givenNow)
        XCTAssertLessThanOrEqual(givenNow, calledAt)

        // Swift alone is given the instant too
        setAutotuneMode("swift")
        let beforeSwift = Date()
        _ = try await autotune(from: router(javascript, swift))
        let afterSwift = Date()
        let swiftNow = try XCTUnwrap(swift.autotuneTimes.all.last)
        XCTAssertEqual(swift.autotuneTimes.all.count, 2)
        XCTAssertLessThanOrEqual(beforeSwift, swiftNow)
        XCTAssertLessThanOrEqual(swiftNow, afterSwift)
    }

    /// JavaScript's result against Swift's as the router compares them: the smallest change of a tuned number,
    /// in either direction, and a change of the curve flag or of the number of basals is a difference. A tuned
    /// rate the app reads from JavaScript's digits is the one Swift holds for the same `Double`.
    func testAutotuneComparisonIsExact() throws {
        let base = autotuneResult()
        func paths(_ change: (inout Profile) throws -> Void) throws -> [String] {
            var swift = base
            try change(&swift)
            let comparison = OrefEngineRouter.autotuneComparison
            let forward = try comparison.differences(base, swift, encoder: JSONCoding.encoder)
            let backward = try comparison.differences(swift, base, encoder: JSONCoding.encoder)
            XCTAssertEqual(forward.map(\.path), backward.map(\.path))
            return forward.map(\.path)
        }

        XCTAssertEqual(try paths { _ in }, [])
        let numbers: [(path: String, keyPath: WritableKeyPath<Profile, Double>)] = [
            ("sens", \.sens), ("carb_ratio", \.carbRatio), ("dia", \.dia), ("insulinPeakTime", \.insulinPeakTime)
        ]
        for (path, keyPath) in numbers {
            XCTAssertEqual(try paths { $0[keyPath: keyPath] = $0[keyPath: keyPath].nextUp }, [path], path)
            XCTAssertEqual(try paths { $0[keyPath: keyPath] = $0[keyPath: keyPath].nextDown }, [path], path)
        }
        XCTAssertEqual(try paths { $0.useCustomPeakTime.toggle() }, ["useCustomPeakTime"])

        // the digits of the next `Double` up and down
        for rate in [Double(1.25).nextUp, Double(1.25).nextDown] {
            let digits = try Self.decimal(rate.description)
            XCTAssertEqual(
                try paths { $0.basalProfile[5] = BasalProfileEntry(start: "05:00:00", minutes: 300, rate: digits) },
                ["basalprofile[5].rate"],
                rate.description
            )
        }
        for sensitivity in [Double(47.5).nextUp, Double(47.5).nextDown] {
            let digits = try Self.decimal(sensitivity.description)
            XCTAssertEqual(
                try paths { $0.isfProfile = Self.sensitivities(digits) },
                ["isfProfile.sensitivities[0].sensitivity"],
                sensitivity.description
            )
        }
        XCTAssertEqual(try paths { $0.basalProfile.removeLast() }, ["basalprofile"])

        // JavaScript's `1.005`, read through a `Double`, is what Swift holds for that `Double`
        XCTAssertEqual(try Self.basalSchedule(readFrom: "1.005"), Self.hourlyBasals([1.005]))
    }

    // MARK: - Run metrics

    private func makeMetrics(_ clock: TestClock, dumps: Calls = Calls()) -> OrefEngineMetrics {
        OrefEngineMetrics(now: { clock.now }, appState: { .foreground }, dump: { dumps.add($0) })
    }

    private static func shadow(
        _ outcome: OrefShadowReport.Outcome,
        function: OrefFunction = .profile,
        paths: [String] = [],
        swiftError: String? = nil
    ) -> OrefShadowReport {
        OrefShadowReport(
            function: function, outcome: outcome,
            differences: paths.map { JSONDifference(path: $0, lhs: "1", rhs: "2") },
            swiftError: swiftError, javascriptDuration: .milliseconds(5), swiftDuration: .microseconds(400)
        )
    }

    func testMetricsCountMinAndMaxPerStageImplementationAndAppState() throws {
        let metrics = makeMetrics(TestClock())
        metrics.record(.profile, .javascript, duration: .milliseconds(2), appState: .foreground)
        metrics.record(.profile, .javascript, duration: .milliseconds(4), appState: .foreground)
        metrics.record(.profile, .javascript, duration: .milliseconds(10), appState: .background)
        metrics.record(.profile, .swift, duration: .microseconds(500), appState: .foreground)
        metrics.record(.iob, .javascript, duration: .milliseconds(1), appState: .background)

        let summary = metrics.summary()
        let profile = try XCTUnwrap(summary.stages[.profile])
        XCTAssertEqual(profile.javascript.foreground.count, 2)
        XCTAssertEqual(profile.javascript.foreground.min, 2)
        XCTAssertEqual(profile.javascript.foreground.max, 4)
        XCTAssertEqual(profile.javascript.background.count, 1)
        XCTAssertEqual(profile.javascript.background.max, 10)
        XCTAssertEqual(profile.javascript.all.count, 3)
        XCTAssertEqual(profile.javascript.all.min, 2)
        XCTAssertEqual(profile.javascript.all.max, 10)
        XCTAssertEqual(profile.swift.foreground.count, 1)
        XCTAssertEqual(profile.swift.foreground.max, 0.5)
        XCTAssertEqual(profile.swift.background.count, 0)
        XCTAssertNil(profile.swift.background.median)
        XCTAssertNil(profile.swift.background.max)
        XCTAssertEqual(profile.outcomes, [:])
        XCTAssertEqual(summary.stages[.iob]?.javascript.background.count, 1)
        XCTAssertEqual(summary.stages[.iob]?.javascript.foreground.count, 0)
        XCTAssertEqual(summary.stages[.iob]?.swift.all.count, 0)
        XCTAssertEqual(Set(summary.stages.keys), [.profile, .iob])
    }

    func testMetricsMedianAndP95AreEstimatedFromTheHistogram() throws {
        let edges = OrefEngineMetrics.binEdges
        XCTAssertEqual(edges.count, 13)
        XCTAssertEqual(edges[0], 0.1, accuracy: 1E-12)
        XCTAssertEqual(edges[12], 10000, accuracy: 1E-6)
        XCTAssertEqual(OrefEngineMetrics.bin(forMilliseconds: 0.001), 0)
        XCTAssertEqual(OrefEngineMetrics.bin(forMilliseconds: 1), 2)
        XCTAssertEqual(OrefEngineMetrics.bin(forMilliseconds: 1000), 9)
        XCTAssertEqual(OrefEngineMetrics.bin(forMilliseconds: 60000), 11)

        let metrics = makeMetrics(TestClock())
        for _ in 0 ..< 18 {
            metrics.record(.determineBasal, .javascript, duration: .milliseconds(1), appState: .foreground)
        }
        for _ in 0 ..< 2 {
            metrics.record(.determineBasal, .javascript, duration: .seconds(1), appState: .foreground)
        }
        let stats = try XCTUnwrap(metrics.summary().stages[.determineBasal]).javascript.all
        XCTAssertEqual(stats.count, 20)
        XCTAssertEqual(stats.min, 1)
        XCTAssertEqual(stats.max, 1000)
        // the 10th of 20 is in 1 ms's bin, the 19th in 1 s's: each estimated by its bin's geometric midpoint
        let median = try XCTUnwrap(stats.median)
        let p95 = try XCTUnwrap(stats.p95)
        XCTAssertEqual(median, OrefEngineMetrics.midpoint(ofBin: 2), accuracy: 1E-9)
        XCTAssertEqual(p95, OrefEngineMetrics.midpoint(ofBin: 9), accuracy: 1E-9)
        XCTAssertTrue((edges[2] ..< edges[3]).contains(median))
        XCTAssertTrue((edges[9] ..< edges[10]).contains(p95))

        // the midpoint is clamped to what was observed
        metrics.record(.iob, .swift, duration: .milliseconds(3), appState: .foreground)
        let single = try XCTUnwrap(metrics.summary().stages[.iob]).swift.all
        XCTAssertLessThan(OrefEngineMetrics.midpoint(ofBin: OrefEngineMetrics.bin(forMilliseconds: 3)), 3)
        XCTAssertEqual(single.median, 3)
        XCTAssertEqual(single.p95, 3)
    }

    func testMetricsDropBucketsOlderThanTwelveHoursAndMoveTheWindowStart() throws {
        let clock = TestClock()
        let metrics = makeMetrics(clock)
        metrics.record(.iob, .swift, duration: .milliseconds(1), appState: .foreground)
        var summary = metrics.summary()
        XCTAssertEqual(summary.windowStart, Self.clock)
        XCTAssertTrue(summary.startsAtAppStart)

        clock.advance(.hours(6))
        metrics.record(.iob, .swift, duration: .milliseconds(2), appState: .foreground)
        XCTAssertEqual(metrics.bucketCount, 2)

        clock.advance(.hours(6))
        clock.advance(.minutes(2))
        metrics.record(.iob, .swift, duration: .milliseconds(3), appState: .foreground)
        XCTAssertEqual(metrics.bucketCount, 2)
        summary = metrics.summary()
        XCTAssertFalse(summary.startsAtAppStart)
        XCTAssertEqual(summary.windowStart, clock.now.addingTimeInterval(-TimeInterval.hours(12)))
        XCTAssertEqual(summary.stages[.iob]?.swift.all.count, 2)
        XCTAssertEqual(summary.stages[.iob]?.swift.all.min, 2)

        // a query leaves out what aged past the window since the last write
        clock.advance(.hours(7))
        summary = metrics.summary()
        XCTAssertEqual(summary.stages[.iob]?.swift.all.count, 1)
        XCTAssertEqual(summary.stages[.iob]?.swift.all.max, 3)

        clock.advance(.hours(6))
        XCTAssertNil(metrics.summary().stages[.iob])
    }

    func testMetricsCountOutcomesPerStageWithBothDurations() throws {
        let metrics = makeMetrics(TestClock())
        metrics.record(Self.shadow(.match), appState: .background)
        metrics.record(Self.shadow(.match), appState: .background)
        metrics.record(Self.shadow(.mismatch, paths: ["a"]), appState: .foreground)
        metrics.record(Self.shadow(.swiftFailed, swiftError: "failed"), appState: .foreground)
        metrics.record(Self.shadow(.match, function: .iob), appState: .foreground)

        let summary = metrics.summary()
        let profile = try XCTUnwrap(summary.stages[.profile])
        XCTAssertEqual(profile.outcomes, [.match: 2, .mismatch: 1, .swiftFailed: 1])
        XCTAssertEqual(profile.javascript.all.count, 4)
        XCTAssertEqual(profile.javascript.background.count, 2)
        XCTAssertEqual(profile.swift.all.count, 4)
        XCTAssertEqual(profile.swift.foreground.count, 2)
        XCTAssertEqual(profile.javascript.all.max, 5)
        let swiftMax = try XCTUnwrap(profile.swift.all.max)
        XCTAssertEqual(swiftMax, 0.4, accuracy: 1E-12)
        XCTAssertEqual(summary.stages[.iob]?.outcomes, [.match: 1])
    }

    func testMetricsKeepTheNewestTenMismatchesAndSwiftFailures() {
        let clock = TestClock()
        let metrics = makeMetrics(clock)
        for index in 0 ..< 12 {
            clock.advance(.minutes(1))
            metrics.record(Self.shadow(.mismatch, paths: ["p\(index)"]), appState: .foreground)
            metrics.record(Self.shadow(.swiftFailed, function: .autosens, swiftError: "e\(index)"), appState: .foreground)
        }

        let mismatches = metrics.recentMismatches()
        XCTAssertEqual(mismatches.map(\.paths), (2 ..< 12).reversed().map { ["p\($0)"] })
        XCTAssertEqual(mismatches.first?.time, clock.now)
        XCTAssertEqual(mismatches.first?.function, .profile)
        XCTAssertEqual(metrics.recentSwiftFailures().map(\.error), (2 ..< 12).reversed().map { "e\($0)" })
        XCTAssertEqual(metrics.recentSwiftFailures(for: .autosens).count, 10)
        XCTAssertEqual(metrics.recentSwiftFailures(for: .profile), [])
        XCTAssertEqual(metrics.recentMismatches(for: .autosens), [])
    }

    func testMetricsKeepAFewShortPathsAndAShortError() throws {
        let metrics = makeMetrics(TestClock())
        let long = String(repeating: "x", count: 500)
        metrics.record(Self.shadow(.mismatch, paths: [long] + (1 ..< 9).map { "p\($0)" }), appState: .foreground)
        metrics.record(Self.shadow(.swiftFailed, swiftError: long), appState: .foreground)

        let mismatch = try XCTUnwrap(metrics.recentMismatches().first)
        XCTAssertEqual(mismatch.differenceCount, 9)
        XCTAssertEqual(mismatch.paths.count, OrefEngineMetrics.maxPaths)
        XCTAssertEqual(mismatch.paths.first?.count, OrefEngineMetrics.maxPathLength + 1)
        XCTAssertEqual(Array(mismatch.paths.dropFirst()), ["p1", "p2", "p3", "p4"])
        XCTAssertEqual(metrics.recentSwiftFailures().first?.error.count, OrefEngineMetrics.maxErrorLength + 1)
    }

    func testMetricsDumpTheTableOncePerHour() {
        let clock = TestClock()
        let dumps = Calls()
        let metrics = makeMetrics(clock, dumps: dumps)
        metrics.record(.iob, .javascript, duration: .milliseconds(1), appState: .foreground)
        clock.advance(.minutes(59))
        metrics.record(.iob, .javascript, duration: .milliseconds(1), appState: .foreground)
        XCTAssertEqual(dumps.all.count, 0)

        clock.advance(.minutes(1))
        metrics.record(.iob, .javascript, duration: .milliseconds(1), appState: .foreground)
        metrics.record(Self.shadow(.match), appState: .foreground)
        XCTAssertEqual(dumps.all.count, 1)
        XCTAssertTrue(dumps.all.first?.contains("iob") == true, dumps.all.first ?? "")

        clock.advance(.minutes(59))
        metrics.record(.iob, .javascript, duration: .milliseconds(1), appState: .foreground)
        XCTAssertEqual(dumps.all.count, 1)
        clock.advance(.minutes(1))
        metrics.record(Self.shadow(.match), appState: .foreground)
        XCTAssertEqual(dumps.all.count, 2)
    }

    func testMetricsDumpOnceUnderConcurrentCalls() async {
        let clock = TestClock()
        let dumps = Calls()
        let metrics = makeMetrics(clock, dumps: dumps)
        clock.advance(.minutes(60))

        await withTaskGroup(of: Void.self) { group in
            for _ in 0 ..< 50 {
                group.addTask {
                    metrics.record(.iob, .swift, duration: .milliseconds(1), appState: .foreground)
                }
            }
        }

        XCTAssertEqual(dumps.all.count, 1)
        XCTAssertEqual(metrics.summary().stages[.iob]?.swift.all.count, 50)
    }

    func testMetricsTableListsEveryStageWithSamples() {
        let metrics = makeMetrics(TestClock())
        metrics.record(.profile, .javascript, duration: .milliseconds(7), appState: .foreground)
        metrics.record(.determineBasal, .swift, duration: .microseconds(300), appState: .background)
        metrics.record(Self.shadow(.mismatch, function: .iob, paths: ["[0].iob"]), appState: .foreground)

        let table = metrics.table()
        let lines = table.split(separator: "\n").map(String.init)
        XCTAssertTrue(lines.contains { $0.hasPrefix("profile ") && $0.contains("javascript") }, table)
        XCTAssertTrue(lines.contains { $0.hasPrefix("determineBasal ") && $0.contains("swift") }, table)
        XCTAssertTrue(lines.contains { $0.hasPrefix("iob ") && $0.contains("javascript") }, table)
        XCTAssertTrue(lines.contains { $0.hasPrefix("iob ") && $0.contains("swift") }, table)
        XCTAssertTrue(table.contains("iob outcomes: match 0, mismatch 1"), table)
        XCTAssertFalse(table.contains("profile outcomes"), table)
        XCTAssertFalse(table.contains("autotune"), table)
        XCTAssertFalse(table.contains("[0].iob"), table)
    }

    func testMetricsJavaScriptModeRecordsOneJavaScriptSample() async throws {
        _ = try await Inputs().profile(from: router(javascript(.success(profileA)), swiftEngine { [profileB] _ in profileB! }))

        let stage = try XCTUnwrap(metrics.summary().stages[.profile])
        XCTAssertEqual(stage.javascript.all.count, 1)
        XCTAssertEqual(stage.swift.all.count, 0)
        XCTAssertEqual(stage.outcomes, [:])
    }

    func testMetricsSwiftModeRecordsOneSwiftSample() async throws {
        setMode("swift")
        _ = try await Inputs().profile(from: router(javascript(.success(profileA)), swiftEngine { [profileB] _ in profileB! }))

        let stage = try XCTUnwrap(metrics.summary().stages[.profile])
        XCTAssertEqual(stage.javascript.all.count, 0)
        XCTAssertEqual(stage.swift.all.count, 1)
        XCTAssertEqual(stage.outcomes, [:])
    }

    func testMetricsSwiftModeRecordsAFailedRunWithoutAnOutcome() async throws {
        setMode("swift")
        let router = router(javascript(.success(profileA)), swiftEngine { _ in throw ProfileError.emptyBasalSchedule })

        _ = try? await Inputs().profile(from: router)

        let stage = try XCTUnwrap(metrics.summary().stages[.profile])
        XCTAssertEqual(stage.swift.all.count, 1)
        XCTAssertEqual(stage.outcomes, [:])
        XCTAssertEqual(metrics.recentSwiftFailures(), [])
    }

    func testMetricsBothRecordsTwoSamplesAndTheMatch() async throws {
        setMode("both")
        _ = try await Inputs().profile(from: router(javascript(.success(profileA)), swiftEngine { [profileA] _ in profileA! }))
        _ = try await shadowReport()

        let stage = try XCTUnwrap(metrics.summary().stages[.profile])
        XCTAssertEqual(stage.javascript.all.count, 1)
        XCTAssertEqual(stage.swift.all.count, 1)
        XCTAssertEqual(stage.outcomes, [.match: 1])
        XCTAssertEqual(metrics.recentMismatches(), [])
        XCTAssertEqual(metrics.recentSwiftFailures(), [])
    }

    func testMetricsBothRecordsTheMismatchWithItsPaths() async throws {
        setMode("both")
        _ = try await Inputs().profile(from: router(javascript(.success(profileA)), swiftEngine { [profileB] _ in profileB! }))
        _ = try await shadowReport()

        let stage = try XCTUnwrap(metrics.summary().stages[.profile])
        XCTAssertEqual(stage.javascript.all.count, 1)
        XCTAssertEqual(stage.swift.all.count, 1)
        XCTAssertEqual(stage.outcomes, [.mismatch: 1])
        let mismatch = try XCTUnwrap(metrics.recentMismatches().first)
        XCTAssertEqual(mismatch.function, .profile)
        XCTAssertEqual(mismatch.detail, "pump")
        XCTAssertEqual(mismatch.paths, ["basalprofile[0].rate", "current_basal", "max_daily_basal"])
        XCTAssertEqual(mismatch.differenceCount, 3)
    }

    func testMetricsBothRecordsTheSwiftFailure() async throws {
        setMode("both")
        let swift = swiftEngine { _ in throw ProfileError.carbRatiosInExchanges }
        _ = try await Inputs().profile(from: router(javascript(.success(profileA)), swift))
        _ = try await shadowReport()

        let stage = try XCTUnwrap(metrics.summary().stages[.profile])
        XCTAssertEqual(stage.javascript.all.count, 1)
        XCTAssertEqual(stage.swift.all.count, 1)
        XCTAssertEqual(stage.outcomes, [.swiftFailed: 1])
        let failure = try XCTUnwrap(metrics.recentSwiftFailures().first)
        XCTAssertEqual(failure.function, .profile)
        XCTAssertEqual(failure.error, ProfileError.carbRatiosInExchanges.description)
    }

    func testMetricsBothRecordsWhatTheRouterReportsWhenJavaScriptThrows() async throws {
        setMode("both")
        let javascript = javascript(.failure(FakeError(description: "script failed")))
        let router = router(javascript, swiftEngine { [profileA] _ in profileA! })

        _ = try? await Inputs().profile(from: router)
        let report = try await shadowReport()

        let stage = try XCTUnwrap(metrics.summary().stages[.profile])
        XCTAssertEqual(stage.javascript.all.count, 1)
        XCTAssertEqual(stage.swift.all.count, 1)
        XCTAssertEqual(stage.outcomes, [report.outcome: 1])
        XCTAssertEqual(report.outcome, .javascriptFailed)
        XCTAssertEqual(metrics.recentMismatches(), [])
        XCTAssertEqual(metrics.recentSwiftFailures(), [])
    }

    func testMetricsRecordTheAppStateAtTheStartOfTheCall() async throws {
        metrics = OrefEngineMetrics(appState: { .background }, dump: { _ in })
        _ = try await Inputs().profile(from: router(javascript(.success(profileA)), swiftEngine { [profileA] _ in profileA! }))
        setMode("both")
        _ = try await Inputs().profile(from: router(javascript(.success(profileA)), swiftEngine { [profileA] _ in profileA! }))
        _ = try await shadowReport()

        let stage = try XCTUnwrap(metrics.summary().stages[.profile])
        XCTAssertEqual(stage.javascript.background.count, 2)
        XCTAssertEqual(stage.javascript.foreground.count, 0)
        XCTAssertEqual(stage.swift.background.count, 1)
        XCTAssertEqual(stage.swift.foreground.count, 0)
    }

    // MARK: - Failed cases

    private func makeFailedCases(limits: OrefFailedCases.Limits = OrefFailedCases.Limits()) -> OrefFailedCases {
        let clock: TestClock = failedCasesClock
        let log: Calls = failedCaseLog
        return OrefFailedCases(
            folder: failedCasesFolder.appendingPathComponent("cases", isDirectory: true),
            archiveDirectory: failedCasesFolder.appendingPathComponent("archive", isDirectory: true),
            limits: limits,
            now: { clock.now },
            timeZone: { TimeZone(identifier: "Europe/Berlin")! },
            appVersion: "1.2.3",
            appBuild: "45",
            log: { log.add($0) }
        )
    }

    /// A failed case file as written, read back with the app's decoder; `Output` is the stage's result.
    private struct RecordedCase<Output: Decodable>: Decodable {
        struct Zone: Decodable {
            let identifier: String
            let secondsFromGMT: Int
        }

        struct Difference: Decodable {
            let path: String
            let javascript: String
            let swift: String
        }

        let formatVersion: Int
        let stage: String
        let label: String?
        let time: Date
        let appVersion: String
        let appBuild: String
        let timeZone: Zone
        let autotuneNow: Date?
        let outcome: String
        let differenceCount: Int?
        let differences: [Difference]?
        let swiftError: String?
        let swiftComparedAsRead: Bool?
        let javascript: Output?
        let swift: Output?
    }

    private func recordedCase<Output: Decodable>(
        _: Output.Type,
        _ entry: OrefFailedCases.Case,
        in store: OrefFailedCases? = nil
    ) throws -> RecordedCase<Output> {
        let url = (store ?? failedCases).folder.appendingPathComponent(entry.name)
        return try JSONCoding.decoder.decode(RecordedCase<Output>.self, from: Data(contentsOf: url))
    }

    private func recordedObject(_ entry: OrefFailedCases.Case) throws -> [String: Any] {
        let data = try Data(contentsOf: failedCases.folder.appendingPathComponent(entry.name))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func recordedInputKeys(_ entry: OrefFailedCases.Case) throws -> Set<String> {
        try Set(XCTUnwrap(recordedObject(entry)["input"] as? [String: Any]).keys)
    }

    /// The one recorded case of `stage`.
    private func failedCase(
        _ stage: OrefFunction,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> OrefFailedCases.Case {
        let entries = failedCases.cases().filter { $0.stage == stage.rawValue }
        XCTAssertEqual(entries.count, 1, stage.rawValue, file: file, line: line)
        return try XCTUnwrap(entries.first, stage.rawValue, file: file, line: line)
    }

    /// Records `report` in the store directly, with a small input and two autosens results.
    private func recordCase(
        _ report: OrefShadowReport,
        in store: OrefFailedCases? = nil,
        input: () throws -> any Encodable = { ["clock": OrefEngineRouterTests.clock] }
    ) {
        (store ?? failedCases).record(
            report,
            input: input,
            javascript: Self.autosensResult(),
            swift: report.outcome == .mismatch ? Self.autosensResult(ratio: 1.5) : nil
        )
    }

    func testFailedCaseOfAMismatchHoldsTheInputAndBothResults() async throws {
        setIOBMode("both")
        let entries = [Self.iobEntry()]
        let other = [Self.iobEntry(iob: 2)]
        let javascript = iobEngine { entries }
        let swift = iobEngine { other }

        let result = try await router(javascript, swift).iob(
            profile: profileA, pumpHistory: [], autosens: Self.autosensResult(), clock: Self.clock
        )
        XCTAssertEqual(result, entries)
        let report = try await shadowReport()
        XCTAssertEqual(report.outcome, .mismatch)

        let recordedEntries = failedCases.cases()
        XCTAssertEqual(recordedEntries.count, 1)
        let entry = try XCTUnwrap(recordedEntries.first)
        XCTAssertEqual(entry.name, "20260610T120000.000Z-iob-mismatch.json")
        XCTAssertEqual(entry.stage, "iob")
        XCTAssertNil(entry.label)
        XCTAssertEqual(entry.outcome, "mismatch")
        XCTAssertEqual(entry.time, Self.clock)
        XCTAssertGreaterThan(entry.size, 0)

        let recorded = try recordedCase([IOBEntry].self, entry)
        XCTAssertEqual(recorded.formatVersion, OrefFailedCases.formatVersion)
        XCTAssertEqual(recorded.stage, "iob")
        XCTAssertNil(recorded.label)
        XCTAssertEqual(recorded.outcome, "mismatch")
        XCTAssertEqual(recorded.time, Self.clock)
        XCTAssertEqual(recorded.appVersion, "1.2.3")
        XCTAssertEqual(recorded.appBuild, "45")
        XCTAssertEqual(recorded.timeZone.identifier, "Europe/Berlin")
        XCTAssertEqual(recorded.timeZone.secondsFromGMT, 7200)
        XCTAssertNil(recorded.autotuneNow)
        XCTAssertEqual(recorded.differenceCount, report.differences.count)
        XCTAssertEqual(recorded.differences?.map(\.path), report.differences.map(\.path))
        XCTAssertEqual(recorded.differences?.first?.path, "[0].iob")
        XCTAssertNil(recorded.swiftError)
        XCTAssertNil(recorded.swiftComparedAsRead)
        XCTAssertEqual(recorded.javascript?.count, 1)
        XCTAssertEqual(recorded.javascript?.first?.iob, 1.25)
        XCTAssertEqual(recorded.swift?.count, 1)
        XCTAssertEqual(recorded.swift?.first?.iob, 2)
        // IOBCase's input (IobInput)
        XCTAssertEqual(try recordedInputKeys(entry), ["pump_history", "profile", "clock", "autosens"])
        let input = try XCTUnwrap(recordedObject(entry)["input"] as? [String: Any])
        let inputData = try JSONSerialization.data(withJSONObject: XCTUnwrap(input["profile"]))
        let inputProfile = try JSONCoding.decoder.decode(Profile.self, from: inputData)
        XCTAssertEqual(inputProfile.basalProfile, profileA.basalProfile)

        XCTAssertEqual(failedCaseLog.all, ["oref failed case written: \(entry.name) (\(entry.size) bytes)"])
    }

    func testFailedCaseOfASwiftFailureHoldsTheErrorAndNoSwiftResult() async throws {
        setMode("both")
        let swift = swiftEngine { _ in throw ProfileError.carbRatiosInExchanges }

        let result = try await Inputs().profile(from: router(javascript(.success(profileA)), swift))
        XCTAssertEqual(result.basalProfile, profileA.basalProfile)
        let report = try await shadowReport()
        XCTAssertEqual(report.outcome, .swiftFailed)

        let entry = try failedCase(.profile)
        XCTAssertEqual(entry.name, "20260610T120000.000Z-profile-pump-swiftFailed.json")
        XCTAssertEqual(entry.label, "pump")
        XCTAssertEqual(entry.outcome, "swiftFailed")
        let recorded = try recordedCase(Profile.self, entry)
        XCTAssertEqual(recorded.label, "pump")
        XCTAssertEqual(recorded.outcome, "swiftFailed")
        XCTAssertEqual(recorded.swiftError, ProfileError.carbRatiosInExchanges.description)
        XCTAssertEqual(recorded.javascript?.basalProfile, profileA.basalProfile)
        XCTAssertNil(recorded.swift)
        XCTAssertNil(recorded.differences)
        XCTAssertNil(recorded.differenceCount)
        let object = try recordedObject(entry)
        XCTAssertNil(object["swift"])
        XCTAssertNil(object["swiftComparedAsRead"])
        XCTAssertNotNil(object["javascript"])
        XCTAssertNotNil(object["input"])
    }

    /// The recorded input has the keys of the package's case type of each stage (its `javaScriptInput()`),
    /// every optional one given.
    func testFailedCaseInputsHaveTheKeysOfThePackagesCaseTypes() async throws {
        for function in OrefFunction.allCases {
            defaults.set("both", forKey: function.defaultsKey)
        }
        let jsIOB = [Self.iobEntry()]
        let swiftIOB = [Self.iobEntry(iob: 2)]
        let jsMeal = Self.mealResult()
        let swiftMeal = Self.mealResult(mealCOB: 30)
        let jsAutosens = Self.autosensResult()
        let swiftAutosens = Self.autosensResult(ratio: 1.5)
        let jsAutoISF = autoISFResult()
        let swiftAutoISF = autoISFResult(ratio: 1.2)
        let jsSuggestion = Self.suggestion()
        let swiftSuggestion = Self.suggestion(units: 0.5)
        let jsAutotune = autotuneResult()
        let swiftAutotune = autotuneResult(carbRatio: 9.5)
        let javascript = FakeEngine(
            profile: { [profileA] _ in profileA! }, otherProfile: profileB, iob: { jsIOB }, meal: { jsMeal },
            autosens: { jsAutosens }, autoISF: { jsAutoISF }, determineBasal: { jsSuggestion }, autotune: { jsAutotune }
        )
        let swift = FakeEngine(
            profile: { [profileB] _ in profileB! }, otherProfile: profileB, iob: { swiftIOB }, meal: { swiftMeal },
            autosens: { swiftAutosens }, autoISF: { swiftAutoISF }, determineBasal: { swiftSuggestion },
            autotune: { swiftAutotune }
        )
        let autosens = Self.autosensResult()
        let glucose = Self.glucose(count: 3)
        let carbs = CarbsEntry(
            id: "carbs", createdAt: Self.clock, actualDate: nil, carbs: 10, fat: nil, protein: nil, fiber: nil,
            note: nil, enteredBy: nil, isFPU: nil
        )
        /// Runs `call` through a fresh router and waits for its mismatch.
        func run(_ call: (OrefEngineRouter) async throws -> Void) async throws {
            reports = Reports()
            try await call(router(javascript, swift))
            let report = try await shadowReport()
            XCTAssertEqual(report.outcome, .mismatch, report.message)
        }

        try await run { _ = try await Inputs(autotune: profileB).profile(from: $0) }
        try await run { [profileA] in
            _ = try await $0.iob(profile: profileA!, pumpHistory: [], autosens: autosens, clock: Self.clock)
        }
        try await run { [profileA] in
            _ = try await $0.meal(
                profile: profileA!, pumpHistory: [], basalProfile: profileA!.basalProfile, carbs: [carbs],
                glucose: glucose, temporaryCarbs: carbs, clock: Self.clock
            )
        }
        try await run { [profileA] in
            _ = try await $0.autosens(
                profile: profileA!, glucose: glucose, pumpHistory: [], basalProfile: profileA!.basalProfile,
                carbs: [carbs], tempTargets: [], clock: Self.clock
            )
        }
        try await run { [profileA] in
            _ = try await $0.autosISF(
                profile: profileA!, glucose: glucose, glucoseFast: glucose, iob: [Self.iobEntry()], autosens: autosens,
                pumpHistory: [], clock: Self.clock
            )
        }
        try await run { [profileA] in
            _ = try await $0.determineBasal(
                profile: profileA!, glucose: glucose, pumpHistory: [], currentTemp: Self.currentTemp,
                iob: [Self.iobEntry()], autosens: autosens, meal: Self.mealResult(), microBolusAllowed: true,
                reservoir: 100, clock: Self.clock
            )
        }
        let beforeAutotune = Date()
        try await run { _ = try await autotune(from: $0) }

        // ProfileCase (PrepareProfileInput; the app sends all of its settings as `freeaps`)
        let profileCase = try failedCase(.profile)
        XCTAssertEqual(profileCase.label, "autotune")
        XCTAssertEqual(
            try recordedInputKeys(profileCase),
            [
                "preferences", "pump_settings", "bg_targets", "basal_profile", "isf", "carb_ratio", "temp_targets",
                "model", "autotune", "freeaps", "dynamic_variables", "settings", "clock"
            ]
        )
        // IOBCase (IobInput)
        XCTAssertEqual(try recordedInputKeys(failedCase(.iob)), ["pump_history", "profile", "clock", "autosens"])
        // MealCase (MealInput)
        XCTAssertEqual(
            try recordedInputKeys(failedCase(.meal)),
            ["pump_history", "profile", "basal_profile", "clock", "carbs", "glucose", "temporaryCarbs"]
        )
        // AutosensCase (AutosensInput)
        XCTAssertEqual(
            try recordedInputKeys(failedCase(.autosens)),
            ["glucose", "pump_history", "basal_profile", "profile", "carbs", "temp_targets", "clock"]
        )
        // AutoISFCase (AutoIsfInput)
        let autoISFCase = try failedCase(.autoISF)
        XCTAssertEqual(
            try recordedInputKeys(autoISFCase),
            ["glucose", "glucose_fast", "iob", "profile", "autosens", "pump_history", "clock"]
        )
        XCTAssertEqual(try recordedCase(Profile.self, autoISFCase).swiftComparedAsRead, true)
        // DetermineBasalCase (DetermineBasalInput)
        let determineBasalCase = try failedCase(.determineBasal)
        XCTAssertEqual(
            try recordedInputKeys(determineBasalCase),
            [
                "glucose", "current_temp", "iob", "profile", "autosens", "meal", "microbolus_allowed", "reservoir",
                "pump_history", "clock"
            ]
        )
        XCTAssertEqual(try recordedCase(Suggestion.self, determineBasalCase).javascript?.units, 0.25)
        XCTAssertEqual(try recordedCase(Suggestion.self, determineBasalCase).swift?.units, 0.5)
        XCTAssertNil(try recordedCase(Suggestion.self, determineBasalCase).swiftComparedAsRead)
        // AutotuneCase (AutotuneInput); its `clock` is the recorded `autotuneNow`
        let autotuneCase = try failedCase(.autotune)
        XCTAssertEqual(
            try recordedInputKeys(autotuneCase),
            [
                "pump_history", "profile", "glucose", "pump_profile", "carbs", "categorize_uam_as_basal",
                "tune_insulin_curve", "previous_autotune_result"
            ]
        )
        let autotuneNow = try XCTUnwrap(recordedCase(Profile.self, autotuneCase).autotuneNow)
        let given = try XCTUnwrap(swift.autotuneTimes.all.first)
        XCTAssertEqual(autotuneNow.timeIntervalSince(given), 0, accuracy: 0.001)
        XCTAssertLessThanOrEqual(beforeAutotune.timeIntervalSince(autotuneNow), 0.001)
        XCTAssertNil(try recordedCase(Profile.self, autoISFCase).autotuneNow)

        XCTAssertEqual(failedCases.count, OrefFunction.allCases.count)
    }

    func testNoFailedCaseForAMatchAJavaScriptFailureOrASingleImplementation() async throws {
        let failing = swiftEngine { _ in throw ProfileError.emptyISFSchedule }
        let differing = swiftEngine { [profileB] _ in profileB! }
        let same = swiftEngine { [profileA] _ in profileA! }

        setMode("both")
        let cases: [(FakeEngine, FakeEngine, OrefShadowReport.Outcome)] = [
            (javascript(.success(profileA)), same, .match),
            (javascript(.failure(FakeError(description: "script failed"))), same, .javascriptFailed),
            (javascript(.failure(FakeError(description: "script failed"))), failing, .bothFailed)
        ]
        for (javascript, swift, outcome) in cases {
            reports = Reports()
            _ = try? await Inputs().profile(from: router(javascript, swift))
            let report = try await shadowReport()
            XCTAssertEqual(report.outcome, outcome)
        }

        reports = Reports()
        for mode in ["javascript", "swift"] {
            setMode(mode)
            _ = try await Inputs().profile(from: router(javascript(.success(profileA)), differing))
            _ = try? await Inputs().profile(from: router(javascript(.success(profileA)), failing))
        }
        try await assertNoShadow()

        XCTAssertEqual(failedCases.cases(), [])
        XCTAssertTrue(failedCases.isEmpty)
        XCTAssertEqual(failedCaseLog.all, [])
    }

    /// Only a mismatch and a Swift failure are recorded, and the input is asked for only then.
    func testFailedCasesRecordOnlyAMismatchOrASwiftFailure() {
        let inputs = Calls()
        func input() -> any Encodable {
            inputs.add("input")
            return ["clock": Self.clock]
        }
        for outcome in [OrefShadowReport.Outcome.match, .javascriptFailed, .bothFailed, .notCompared] {
            recordCase(Self.shadow(outcome, swiftError: "failed"), input: input)
        }
        XCTAssertEqual(failedCases.count, 0)
        XCTAssertEqual(inputs.all, [])

        recordCase(Self.shadow(.mismatch, paths: ["a"]), input: input)
        recordCase(Self.shadow(.swiftFailed, function: .iob, swiftError: "failed"), input: input)
        // newest first, then by name: `iob` before `profile`, reversed
        XCTAssertEqual(failedCases.cases().map(\.outcome), ["mismatch", "swiftFailed"])
        XCTAssertEqual(inputs.all, ["input", "input"])
    }

    func testFailedCasesKeepTheNewestTwenty() {
        XCTAssertEqual(failedCases.limits.maxFiles, 20)
        for index in 0 ..< 22 {
            recordCase(Self.shadow(.mismatch, paths: ["p\(index)"]))
            failedCasesClock.advance(.minutes(5))
        }

        let entries = failedCases.cases()
        XCTAssertEqual(entries.count, 20)
        XCTAssertEqual(entries.first?.time, Self.clock.addingTimeInterval(.minutes(21 * 5)))
        XCTAssertEqual(entries.last?.time, Self.clock.addingTimeInterval(.minutes(2 * 5)))
        let names = Set(entries.map(\.name))
        XCTAssertFalse(names.contains("20260610T120000.000Z-profile-mismatch.json"))
        XCTAssertFalse(names.contains("20260610T120500.000Z-profile-mismatch.json"))
        XCTAssertTrue(names.contains("20260610T121000.000Z-profile-mismatch.json"))
        let files = try? FileManager.default.contentsOfDirectory(atPath: failedCases.folder.path)
        XCTAssertEqual(files?.count, 20)
    }

    func testFailedCasesWriteOnePerStageAndLabelEveryFiveMinutes() throws {
        XCTAssertEqual(failedCases.limits.interval, .minutes(5))
        recordCase(Self.shadow(.mismatch, paths: ["a"]))
        failedCasesClock.advance(.minutes(4))
        // the same stage within 5 minutes: skipped, whatever the outcome
        recordCase(Self.shadow(.mismatch, paths: ["a"]))
        recordCase(Self.shadow(.swiftFailed, swiftError: "failed"))
        // another stage, and the same stage with another label
        recordCase(Self.shadow(.mismatch, function: .iob, paths: ["a"]))
        var labelled = Self.shadow(.mismatch, paths: ["a"])
        labelled.detail = "autotune"
        recordCase(labelled)
        failedCasesClock.advance(.minutes(1))
        // the same stage 5 minutes later
        recordCase(Self.shadow(.swiftFailed, swiftError: "failed"))

        XCTAssertEqual(
            failedCases.cases().map(\.name),
            [
                "20260610T120500.000Z-profile-swiftFailed.json",
                "20260610T120400.000Z-profile-autotune-mismatch.json",
                "20260610T120400.000Z-iob-mismatch.json",
                "20260610T120000.000Z-profile-mismatch.json"
            ]
        )
        let labelledCase = try XCTUnwrap(failedCases.cases().first { $0.label == "autotune" })
        XCTAssertEqual(labelledCase.stage, "profile")
        XCTAssertEqual(labelledCase.outcome, "mismatch")
        XCTAssertEqual(labelledCase.time, Self.clock.addingTimeInterval(.minutes(4)))
    }

    func testFailedCaseKeepsAtMostTwoHundredDifferences() throws {
        recordCase(Self.shadow(.mismatch, paths: (0 ..< 250).map { "p\($0)" }))

        let entry = try failedCase(.profile)
        let recorded = try recordedCase(Autosens.self, entry)
        XCTAssertEqual(recorded.differenceCount, 250)
        XCTAssertEqual(recorded.differences?.count, 200)
        XCTAssertEqual(recorded.differences?.last?.path, "p199")
        XCTAssertEqual(recorded.differences?.first?.javascript, "1")
        XCTAssertEqual(recorded.differences?.first?.swift, "2")
        XCTAssertNotNil(recorded.javascript)
        XCTAssertNotNil(recorded.swift)
    }

    func testFailedCaseLargerThanTheLimitIsSkipped() {
        var limits = OrefFailedCases.Limits()
        limits.maxFileSize = 100
        let store = makeFailedCases(limits: limits)

        recordCase(Self.shadow(.mismatch, paths: ["a"]), in: store)

        XCTAssertEqual(store.count, 0)
        XCTAssertEqual(failedCaseLog.all.count, 1)
        XCTAssertTrue(failedCaseLog.all.first?.hasPrefix("oref failed case profile skipped: ") == true, "\(failedCaseLog.all)")
        XCTAssertTrue(failedCaseLog.all.first?.hasSuffix(" bytes") == true, "\(failedCaseLog.all)")
    }

    func testDeleteAllFailedCasesEmptiesTheFolder() throws {
        recordCase(Self.shadow(.mismatch, paths: ["a"]))
        recordCase(Self.shadow(.swiftFailed, function: .meal, swiftError: "failed"))
        XCTAssertEqual(failedCases.count, 2)

        failedCases.deleteAll()

        XCTAssertEqual(failedCases.count, 0)
        XCTAssertTrue(failedCases.isEmpty)
        XCTAssertEqual(failedCases.cases(), [])
        let files = try FileManager.default.contentsOfDirectory(atPath: failedCases.folder.path)
        XCTAssertEqual(files.filter { $0.hasSuffix(".json") }, [])
        // the stage can be recorded again at once
        recordCase(Self.shadow(.mismatch, paths: ["a"]))
        XCTAssertEqual(failedCases.count, 1)
    }

    func testFailedCasesArchiveIsAZipOfTheFolder() throws {
        XCTAssertThrowsError(try failedCases.makeArchive()) {
            XCTAssertEqual(($0 as? OrefFailedCases.ArchiveError)?.description, OrefFailedCases.ArchiveError.noCases.description)
        }
        recordCase(Self.shadow(.mismatch, paths: ["a"]))
        recordCase(Self.shadow(.swiftFailed, function: .iob, swiftError: "failed"))

        let url = try failedCases.makeArchive()
        XCTAssertEqual(url, failedCases.archiveURL)
        XCTAssertEqual(url.pathExtension, "zip")
        let data = try Data(contentsOf: url)
        XCTAssertGreaterThan(data.count, 0)
        // a zip's local file header
        XCTAssertEqual(Array(data.prefix(2)), Array("PK".utf8))

        // made again: the previous one is replaced
        let again = try failedCases.makeArchive()
        XCTAssertEqual(again, url)
        XCTAssertTrue(FileManager.default.fileExists(atPath: again.path))
    }

    /// An input that cannot be encoded skips the case, logged by stage and coding path, and leaves the stage
    /// free for the next case.
    func testFailedCaseWithAnInputThatCannotBeEncodedIsSkipped() {
        recordCase(Self.shadow(.mismatch, paths: ["a"])) { throw FakeError(description: "no input") }

        XCTAssertEqual(failedCases.count, 0)
        XCTAssertEqual(failedCaseLog.all, ["oref failed case profile skipped: not encodable (FakeError)"])

        recordCase(Self.shadow(.mismatch, paths: ["a"]))
        XCTAssertEqual(failedCases.count, 1)
    }

    /// Through the router: the case is skipped, the router's answer is JavaScript's and the report is made.
    func testRouterAnswerIsUnaffectedByAFailedCaseThatCannotBeEncoded() async throws {
        setIOBMode("both")
        var profile: Profile = profileA
        profile.sens = .nan
        let javascript = iobEngine { [Self.iobEntry()] }
        let swift = iobEngine { [Self.iobEntry(iob: 2)] }

        let result = try await router(javascript, swift).iob(
            profile: profile, pumpHistory: [], autosens: nil, clock: Self.clock
        )

        XCTAssertEqual(result, [Self.iobEntry()])
        let report = try await shadowReport()
        XCTAssertEqual(report.outcome, .mismatch)
        XCTAssertEqual(failedCases.count, 0)
        XCTAssertEqual(failedCaseLog.all.count, 1)
        XCTAssertTrue(
            failedCaseLog.all.first?.hasPrefix("oref failed case iob skipped: not encodable at input.profile") == true,
            "\(failedCaseLog.all)"
        )
    }

    // MARK: - Middleware

    private final class Count: Sendable {
        private let value = OSAllocatedUnfairLock(initialState: 0)

        func add() { value.withLock { $0 += 1 } }
        var count: Int { value.withLock { $0 } }
    }

    /// The runners a stage made, and how many virtual machines they made.
    private final class Runners: Sendable {
        private let made = OSAllocatedUnfairLock(initialState: [MiddlewareScriptRunner]())

        func make() -> MiddlewareScriptRunner {
            let runner = MiddlewareScriptRunner()
            made.withLock { $0.append(runner) }
            return runner
        }

        var count: Int { made.withLock { $0.count } }
        var virtualMachines: Int { made.withLock { $0.map(\.virtualMachinesCreated).reduce(0, +) } }
    }

    private static let middlewareFunction =
        "function middleware(iob, currenttemp, glucose, profile, autosens, meal, reservoir, clock) {"

    private func middlewareStage(timeLimit: Duration = .seconds(10), runners: Runners = Runners()) -> OrefMiddleware {
        OrefMiddleware(defaults: defaults, timeLimit: timeLimit, makeRunner: { runners.make() })
    }

    private func setMiddlewareEnabled(_ value: Bool?) {
        defaults.set(value, forKey: OpenAPS.Middleware.enabledKey)
    }

    private typealias DecisionInputs = (
        profile: Profile, glucose: [OrefGlucoseRecord], iob: [IOBEntry], meal: RecentCarbs, autosens: Autosens
    )

    /// The stage on `profile` with the inputs of the decision tests, `source` as the user's function.
    private func applyMiddleware(
        _ stage: OrefMiddleware,
        profile: Profile,
        source: String?,
        scriptReads: Count = Count(),
        stuck: Count = Count()
    ) async throws -> Profile {
        try await Self.applyMiddleware(
            stage, profile: profile, source: source, inputs: determineBasalInputs(), scriptReads: scriptReads,
            stuck: stuck
        )
    }

    private static func applyMiddleware(
        _ stage: OrefMiddleware,
        profile: Profile,
        source: String?,
        inputs: DecisionInputs,
        scriptReads: Count = Count(),
        stuck: Count = Count()
    ) async throws -> Profile {
        try await stage.apply(
            profile: profile,
            script: {
                scriptReads.add()
                return source
            },
            input: { profile in
                try MiddlewareInput(
                    glucose: inputs.glucose, current_temp: Self.currentTemp, iob: inputs.iob, profile: profile,
                    autosens: inputs.autosens, meal: inputs.meal, microbolus_allowed: true, reservoir: 100,
                    clock: Self.clock
                ).jsonText()
            },
            stuck: { stuck.add() }
        )
    }

    /// Profile A with an override of 80 % that applies to the basal.
    private var overriddenProfile: Profile {
        var profile: Profile = profileA
        profile.dynamicVariables.useOverride = true
        profile.dynamicVariables.overridePercentage = 80
        profile.dynamicVariables.basal = true
        return profile
    }

    private func jsonObject(_ profile: Profile, without keys: [String] = []) throws -> NSDictionary {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONCoding.encoder.encode(profile)) as? [String: Any])
        for key in keys { object[key] = nil }
        return object as NSDictionary
    }

    private func decide(_ profile: Profile) async throws -> Suggestion {
        let inputs = try await determineBasalInputs()
        return try SwiftOrefEngine().determineBasal(
            profile: profile, glucose: inputs.glucose, pumpHistory: [], currentTemp: Self.currentTemp,
            iob: inputs.iob, autosens: inputs.autosens, meal: inputs.meal, microBolusAllowed: true, reservoir: 100,
            clock: Self.clock
        )
    }

    private func autoISF(_ profile: Profile) async throws -> Profile {
        let inputs = try await determineBasalInputs()
        return try SwiftOrefEngine().autosISF(
            profile: profile, glucose: inputs.glucose, glucoseFast: nil, iob: inputs.iob, autosens: inputs.autosens,
            pumpHistory: [], clock: Self.clock
        )
    }

    /// Off, and on with the app's default function: the same profile but `mw`, the same Auto ISF profile and
    /// the same decision, exactly; and the JSON round trip of the off path changes no decision.
    func testMiddlewareOffAndTheDefaultFunctionGiveTheSameDecision() async throws {
        let source = try XCTUnwrap(OrefMiddleware.bundledScript)
        var autoISFProfile = overriddenProfile
        autoISFProfile.iaps.autoisf = true
        for (label, profile) in [("no override", profileA!), ("override", overriddenProfile), ("auto isf", autoISFProfile)] {
            setMiddlewareEnabled(true)
            let on = try await applyMiddleware(middlewareStage(), profile: profile, source: source)
            setMiddlewareEnabled(false)
            let off = try await applyMiddleware(middlewareStage(), profile: profile, source: source)

            XCTAssertEqual(on.mw, "Nothing changed", label)
            XCTAssertNil(off.mw, label)
            XCTAssertEqual(try jsonObject(on, without: ["mw"]), try jsonObject(off, without: ["mw"]), label)
            XCTAssertEqual(off.old_basal, 1, label)
            XCTAssertEqual(off.currentBasal, label == "no override" ? 1 : 0.8, label)
            XCTAssertEqual(off.oldCR, off.carbRatio, label)

            let onAutoISF = try await autoISF(on)
            let offAutoISF = try await autoISF(off)
            XCTAssertEqual(try jsonObject(onAutoISF, without: ["mw"]), try jsonObject(offAutoISF, without: ["mw"]), label)

            let onDecision = try await decide(onAutoISF)
            let offDecision = try await decide(offAutoISF)
            XCTAssertEqual(onDecision, offDecision, label)

            // without the round trip
            let direct = IAPSAlgorithm.middlewareAfter(IAPSAlgorithm.middlewareBefore(profile).profile, reason: nil).profile
            let directDecision = try await decide(autoISF(direct))
            XCTAssertEqual(directDecision, offDecision, label)
        }
    }

    func testMiddlewareOffNeverReadsTheScriptOrMakesAVirtualMachine() async throws {
        let runners = Runners()
        let stage = middlewareStage(runners: runners)
        let reads = Count()
        setMiddlewareEnabled(false)
        for _ in 0 ..< 3 {
            let profile = try await applyMiddleware(stage, profile: overriddenProfile, source: "x", scriptReads: reads)
            XCTAssertEqual(profile.currentBasal, 0.8)
        }
        XCTAssertEqual(reads.count, 0)
        XCTAssertEqual(runners.count, 0)
        XCTAssertFalse(stage.hasRunner)

        setMiddlewareEnabled(true)
        _ = try await applyMiddleware(stage, profile: profileA, source: OrefMiddleware.bundledScript, scriptReads: reads)
        XCTAssertEqual(reads.count, 1)
        XCTAssertEqual(runners.count, 1)
        XCTAssertEqual(runners.virtualMachines, 1)
        XCTAssertTrue(stage.hasRunner)

        // turned off: the runner is dropped, nothing new is made
        setMiddlewareEnabled(false)
        _ = try await applyMiddleware(stage, profile: profileA, source: "x", scriptReads: reads)
        XCTAssertFalse(stage.hasRunner)
        XCTAssertEqual(reads.count, 1)
        XCTAssertEqual(runners.count, 1)
        XCTAssertEqual(runners.virtualMachines, 1)
    }

    func testMiddlewareWithoutAStoredChoiceRuns() async throws {
        setMiddlewareEnabled(nil)
        let reads = Count()
        let stage = middlewareStage()
        XCTAssertTrue(stage.isEnabled)
        let profile = try await applyMiddleware(
            stage, profile: profileA, source: OrefMiddleware.bundledScript, scriptReads: reads
        )
        XCTAssertEqual(profile.mw, "Nothing changed")
        XCTAssertEqual(reads.count, 1)
    }

    /// Two loops behind a script that never ends: both fail at the limit, middleware is turned off, the user is
    /// told once; the next loop runs without it, and turned on again it runs on a new runner at once.
    func testAStuckScriptFailsTheLoopTurnsMiddlewareOffAndTellsTheUserOnce() async throws {
        setMiddlewareEnabled(true)
        let runners = Runners()
        let stage = middlewareStage(timeLimit: .milliseconds(300), runners: runners)
        let stuck = Count()
        let reads = Count()
        let source = "\(Self.middlewareFunction) while (true) {} }"
        let profile: Profile = profileA

        let inputs = try await determineBasalInputs()
        let start = ContinuousClock.now
        async let first = Self.applyMiddleware(stage, profile: profile, source: source, inputs: inputs, stuck: stuck)
        async let second = Self.applyMiddleware(stage, profile: profile, source: source, inputs: inputs, stuck: stuck)
        var errors: [any Error] = []
        do { _ = try await first } catch { errors.append(error) }
        do { _ = try await second } catch { errors.append(error) }
        XCTAssertEqual(errors.count, 2)
        for error in errors {
            XCTAssertEqual(error as? MiddlewareScriptRunner.Failure, .timedOut(.milliseconds(300)))
        }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(3))
        XCTAssertEqual(stuck.count, 1)
        XCTAssertEqual(defaults.object(forKey: OpenAPS.Middleware.enabledKey) as? Bool, false)
        XCTAssertFalse(stage.hasRunner)

        // the next loop: middleware off, the built-in steps only
        let next = ContinuousClock.now
        let off = try await applyMiddleware(stage, profile: overriddenProfile, source: source, scriptReads: reads, stuck: stuck)
        XCTAssertNil(off.mw)
        XCTAssertEqual(off.currentBasal, 0.8)
        XCTAssertEqual(reads.count, 0)
        XCTAssertLessThan(ContinuousClock.now - next, .seconds(1))

        // on again: a new runner, not queued behind the stuck script
        setMiddlewareEnabled(true)
        let again = ContinuousClock.now
        let on = try await applyMiddleware(stage, profile: profileA, source: OrefMiddleware.bundledScript, stuck: stuck)
        XCTAssertEqual(on.mw, "Nothing changed")
        XCTAssertLessThan(ContinuousClock.now - again, .seconds(2))
        XCTAssertEqual(runners.count, 2)
        XCTAssertEqual(stuck.count, 1)
    }

    func testAnErrorInTheUsersFunctionIsTheReasonAndKeepsItsChanges() async throws {
        setMiddlewareEnabled(true)
        let profile = try await applyMiddleware(
            middlewareStage(), profile: profileA,
            source: "\(Self.middlewareFunction) profile.carb_ratio = 7; throw new Error(\"boom\"); }"
        )
        XCTAssertEqual(profile.mw, "Error: boom")
        XCTAssertEqual(profile.carbRatio, 7)
        XCTAssertEqual(profile.oldCR, 7)
    }

    func testAFailureOutsideTheFunctionOrAnUnreadableProfileFailsTheLoop() async throws {
        setMiddlewareEnabled(true)
        let stuck = Count()
        let stage = middlewareStage()
        do {
            _ = try await applyMiddleware(
                stage, profile: profileA, source: "\(Self.middlewareFunction) profile.dynamicVariables = null; }",
                stuck: stuck
            )
            XCTFail("expected a failure")
        } catch {
            guard case .engineFailed? = error as? MiddlewareScriptRunner.Failure else {
                return XCTFail("\(error)")
            }
        }
        do {
            _ = try await applyMiddleware(
                stage, profile: profileA, source: "\(Self.middlewareFunction) profile.carb_ratio = \"ten\"; }",
                stuck: stuck
            )
            XCTFail("expected a failure")
        } catch {
            XCTAssertTrue(error is DecodingError, "\(error)")
        }
        XCTAssertEqual(stuck.count, 0)
        XCTAssertTrue(stage.isEnabled)
    }

    func testTheUsersFunctionSetsABasal() async throws {
        setMiddlewareEnabled(true)
        let profile = try await applyMiddleware(
            middlewareStage(), profile: profileA,
            source: "\(Self.middlewareFunction) profile.set_basal = true; profile.basal_rate = 0.35; return \"basal\"; }"
        )
        XCTAssertEqual(profile.setBasal, true)
        XCTAssertEqual(profile.basalRate, 0.35)
        XCTAssertEqual(profile.mw, "basal")
    }

    // MARK: - Middleware on/off at the start

    /// The stored choice after the start's normalization, with `saved` as the saved script (nil: none).
    private func normalizedMiddlewareChoice(saved: String?, stored: Bool? = nil) async -> Bool? {
        let files = IsolatedFileStorage()
        if let saved { await files.save(saved, as: OpenAPS.Middleware.determineBasal) }
        setMiddlewareEnabled(stored)
        await DataMigrations.normalizeMiddlewareEnabled(storage: files, defaults: defaults)
        await files.remove(OpenAPS.Middleware.determineBasal)
        return defaults.object(forKey: OpenAPS.Middleware.enabledKey) as? Bool
    }

    func testMiddlewareIsOffWithoutAScriptOfTheUsers() async throws {
        let bundled = try XCTUnwrap(OrefMiddleware.bundledScript)
        let noChoice = await normalizedMiddlewareChoice(saved: nil)
        XCTAssertEqual(noChoice, false, "no file")
        let shipped = await normalizedMiddlewareChoice(saved: bundled)
        XCTAssertEqual(shipped, false, "the shipped script")
        let respaced = bundled.replacingOccurrences(of: "\n", with: "\r\n    ").replacingOccurrences(of: " ", with: "  ")
        let whitespace = await normalizedMiddlewareChoice(saved: "\n" + respaced + "\n\n")
        XCTAssertEqual(whitespace, false, "the shipped script, whitespace aside")
        let empty = await normalizedMiddlewareChoice(saved: "")
        XCTAssertEqual(empty, false, "empty")
        let blank = await normalizedMiddlewareChoice(saved: " \n\t ")
        XCTAssertEqual(blank, false, "blank")
    }

    func testMiddlewareIsOnForAScriptOfTheUsers() async throws {
        let bundled = try XCTUnwrap(OrefMiddleware.bundledScript)
        let custom = await normalizedMiddlewareChoice(
            saved: "\(Self.middlewareFunction) profile.sens = 40; return \"ISF 40\"; }"
        )
        XCTAssertEqual(custom, true)
        let changedAnswer = await normalizedMiddlewareChoice(
            saved: bundled.replacingOccurrences(of: "Nothing changed", with: "Nothing changed at all")
        )
        XCTAssertEqual(changedAnswer, true)
    }

    func testMiddlewareChoiceAlreadyStoredIsKept() async throws {
        let custom = "\(Self.middlewareFunction) return \"x\"; }"
        let keptOff = await normalizedMiddlewareChoice(saved: custom, stored: false)
        XCTAssertEqual(keptOff, false)
        let keptOn = await normalizedMiddlewareChoice(saved: nil, stored: true)
        XCTAssertEqual(keptOn, true)
        // set once: a script saved later does not change it
        let first = await normalizedMiddlewareChoice(saved: nil)
        XCTAssertEqual(first, false)
        let files = IsolatedFileStorage()
        await files.save(custom, as: OpenAPS.Middleware.determineBasal)
        await DataMigrations.normalizeMiddlewareEnabled(storage: files, defaults: defaults)
        await files.remove(OpenAPS.Middleware.determineBasal)
        XCTAssertEqual(defaults.object(forKey: OpenAPS.Middleware.enabledKey) as? Bool, false)
    }

    // MARK: - WebKit runtime

    /// Stands in for the web view: answers each function with fixed JSON; the calls wait for `hold` when set.
    private final class FakeScriptExecutor: OrefScriptExecutor, @unchecked Sendable {
        private let lock = NSLock()
        private var functions: [String] = []
        private var shutdowns = 0
        private let answers: [String: Data]
        private let hold: Gate?

        init(answers: [String: Data], hold: Gate?) {
            self.answers = answers
            self.hold = hold
        }

        func invoke<I: Encodable & Sendable, T: Decodable & Sendable>(
            function: String,
            with _: I,
            as _: T.Type
        ) async throws -> T {
            lock.withLock { functions.append(function) }
            if let hold { await hold.wait() }
            return try JSONCoding.decoder.decode(T.self, from: answers[function] ?? Data("null".utf8))
        }

        @MainActor func shutdown() {
            lock.withLock { shutdowns += 1 }
        }

        var calls: [String] { lock.withLock { functions } }
        var shutdownCount: Int { lock.withLock { shutdowns } }
    }

    /// The executors a runtime made.
    private final class Executors: Sendable {
        private let made = OSAllocatedUnfairLock(initialState: [FakeScriptExecutor]())
        private let answers: [String: Data]
        private let hold: Gate?

        init(answers: [String: Data], hold: Gate? = nil) {
            self.answers = answers
            self.hold = hold
        }

        func make() -> any OrefScriptExecutor {
            let executor = FakeScriptExecutor(answers: answers, hold: hold)
            made.withLock { $0.append(executor) }
            return executor
        }

        var all: [FakeScriptExecutor] { made.withLock { $0 } }
    }

    private func executors(hold: Gate? = nil) throws -> Executors {
        try Executors(answers: ["profile": JSONCoding.encoder.encode(profileA), "iob": Data("[]".utf8)], hold: hold)
    }

    private func webKitRouter(_ runtime: WebKitRuntime) -> OrefEngineRouter {
        let lines: Calls = routeLines
        return OrefEngineRouter(
            javascript: WebKitOrefEngine(runtime: runtime), swift: swiftEngine { [profileA] _ in profileA! },
            defaults: defaults, reporter: reports.reporter, routeLog: { lines.add($0) }, metrics: metrics,
            failedCases: failedCases
        )
    }

    private func setEveryFunction(_ mode: String?) {
        for function in OrefFunction.allCases {
            defaults.set(mode, forKey: function.defaultsKey)
        }
    }

    /// Polls `condition` until it holds or `timeout` passes.
    private func eventually(_ timeout: Duration = .seconds(3), _ condition: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    func testWebKitIsNotStartedByMakingTheEngineOrTheRouter() throws {
        let executors = try executors()
        let runtime = WebKitRuntime(makeExecutor: { executors.make() })
        _ = webKitRouter(runtime)
        XCTAssertEqual(executors.all.count, 0)
        XCTAssertFalse(runtime.isRunning)
        XCTAssertFalse(WebKitOrefEngine().runtime.isRunning)
    }

    func testCallsServedBySwiftDoNotStartWebKit() async throws {
        let executors = try executors()
        let runtime = WebKitRuntime(makeExecutor: { executors.make() })
        let router = webKitRouter(runtime)
        setEveryFunction("swift")
        _ = try await Inputs().profile(from: router)
        _ = try await iob(from: router)
        XCTAssertEqual(executors.all.count, 0)
        XCTAssertFalse(runtime.isRunning)
    }

    func testTheFirstJavaScriptCallStartsWebKitOnce() async throws {
        let executors = try executors()
        let runtime = WebKitRuntime(makeExecutor: { executors.make() })
        let router = webKitRouter(runtime)
        setEveryFunction(nil)
        _ = try await Inputs().profile(from: router)
        _ = try await Inputs().profile(from: router)
        _ = try await iob(from: router)
        XCTAssertEqual(executors.all.count, 1)
        XCTAssertEqual(executors.all.first?.calls, ["profile", "profile", "iob"])
        XCTAssertTrue(runtime.isRunning)
    }

    /// Every function switched to Swift while a JavaScript call is held: the next call shuts WebKit down only
    /// once the held call is over, and only once; switched back, the next JavaScript call starts it again.
    func testWebKitShutsDownAfterTheCallInProgressWhenNoFunctionUsesJavaScript() async throws {
        let gate = Gate()
        let executors = try executors(hold: gate)
        let runtime = WebKitRuntime(makeExecutor: { executors.make() })
        let router = webKitRouter(runtime)
        setEveryFunction(nil)
        let held = Task { try await Inputs().profile(from: router) }
        let started = try await eventually { executors.all.first?.calls == ["profile"] }
        XCTAssertTrue(started)
        let first = try XCTUnwrap(executors.all.first)

        setEveryFunction("swift")
        _ = try await iob(from: router)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(first.shutdownCount, 0, "a call is in progress")
        XCTAssertTrue(runtime.isRunning)

        gate.open()
        let answered = try await held.value
        XCTAssertEqual(answered.currentBasal, profileA.currentBasal)
        let shutDown = try await eventually { first.shutdownCount == 1 }
        XCTAssertTrue(shutDown)
        XCTAssertFalse(runtime.isRunning)

        _ = try await iob(from: router)
        _ = try await Inputs().profile(from: router)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(first.shutdownCount, 1)
        XCTAssertEqual(executors.all.count, 1)

        // back to JavaScript
        setEveryFunction(nil)
        _ = try await Inputs().profile(from: router)
        XCTAssertEqual(executors.all.count, 2)
        XCTAssertEqual(executors.all.last?.calls, ["profile"])
        XCTAssertTrue(runtime.isRunning)
        XCTAssertEqual(first.calls, ["profile"])
        XCTAssertEqual(first.shutdownCount, 1)
    }

    func testWebKitStaysWhileAFunctionUsesJavaScriptOrBoth() async throws {
        let executors = try executors()
        let runtime = WebKitRuntime(makeExecutor: { executors.make() })
        let router = webKitRouter(runtime)
        setEveryFunction(nil)
        _ = try await Inputs().profile(from: router)
        let executor = try XCTUnwrap(executors.all.first)

        setEveryFunction("swift")
        for mode in ["javascript", "both", "unknown"] {
            defaults.set(mode, forKey: OrefFunction.autotune.defaultsKey)
            _ = try await iob(from: router)
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(executor.shutdownCount, 0, mode)
            XCTAssertTrue(runtime.isRunning, mode)
        }

        defaults.set("swift", forKey: OrefFunction.autotune.defaultsKey)
        _ = try await iob(from: router)
        let shutDown = try await eventually { executor.shutdownCount == 1 }
        XCTAssertTrue(shutDown)
    }

    // MARK: - The real Swift implementation

    func testRealSwiftImplementationMakesAProfile() async throws {
        let profile = try await Inputs(basalRate: 0.85).profile(from: SwiftOrefEngine())

        XCTAssertEqual(profile.currentBasal, 0.85)
        XCTAssertEqual(profile.maxDailyBasal, 0.85)
        XCTAssertEqual(profile.sens, 50)
        XCTAssertEqual(profile.carbRatio, 10)
        XCTAssertEqual(profile.dia, 6)
        XCTAssertEqual(profile.model, "Dash")
        XCTAssertEqual(
            try OrefEngineRouter.profileComparison.differences(profile, profile, encoder: JSONCoding.encoder),
            []
        )

        // and through the router, against a JavaScript that agrees
        setMode("both")
        let router = OrefEngineRouter(
            javascript: javascript(.success(profile)),
            swift: SwiftOrefEngine(),
            defaults: defaults,
            reporter: reports.reporter,
            failedCases: failedCases
        )
        _ = try await Inputs(basalRate: 0.85).profile(from: router)
        let report = try await shadowReport()
        XCTAssertEqual(report.outcome, .match, report.message)
    }

    func testRealSwiftImplementationThrowsForExchanges() async throws {
        setMode("swift")
        let router = OrefEngineRouter(
            javascript: javascript(.success(profileA)),
            swift: SwiftOrefEngine(),
            defaults: defaults,
            reporter: reports.reporter,
            failedCases: failedCases
        )
        do {
            _ = try await Inputs(carbUnits: .exchanges).profile(from: router)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? ProfileError, .carbRatiosInExchanges)
        }
    }

    /// A basal schedule with a rate under the minimum stops profile generation with the same error on both
    /// implementations.
    func testBasalRateBelowMinimumIsTheSameErrorOnBothImplementations() async throws {
        do {
            _ = try await Inputs(basalRate: 0).profile(from: SwiftOrefEngine())
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? ProfileError, .basalRateBelowMinimum)
        }

        let valid = [
            BasalProfileEntry(start: "00:00:00", minutes: 0, rate: 1),
            BasalProfileEntry(start: "02:00:00", minutes: 120, rate: Decimal(ProfileLookup.minimumBasalRate))
        ]
        let withZero = [
            BasalProfileEntry(start: "00:00:00", minutes: 0, rate: 1),
            BasalProfileEntry(start: "02:00:00", minutes: 120, rate: 0),
            BasalProfileEntry(start: "05:00:00", minutes: 300, rate: 1)
        ]
        XCTAssertNoThrow(try WebKitOrefEngine.checkBasalRates(basalProfile: valid, autotune: nil))
        XCTAssertThrowsError(try WebKitOrefEngine.checkBasalRates(basalProfile: withZero, autotune: nil)) {
            XCTAssertEqual($0 as? ProfileError, .basalRateBelowMinimum)
        }

        // with autotune its schedule is the one the profile is made from
        var tuned: Profile = profileA
        XCTAssertNoThrow(try WebKitOrefEngine.checkBasalRates(basalProfile: withZero, autotune: tuned))
        tuned.basalProfile = withZero
        XCTAssertThrowsError(try WebKitOrefEngine.checkBasalRates(basalProfile: valid, autotune: tuned)) {
            XCTAssertEqual($0 as? ProfileError, .basalRateBelowMinimum)
        }
    }

    /// Fails on `OrefCoreError.notImplemented`, the one "not ported" error, whichever layer threw it: the
    /// engine's own stub or the package's core.
    private func assertPorted(
        _ function: String,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ call: () async throws -> Void
    ) async throws {
        do {
            try await call()
        } catch let error as OrefCoreError {
            XCTFail("\(function): \(error)", file: file, line: line)
        }
    }

    /// Every routable function must be ported. A new `OrefFunction` case needs a call here whose inputs reach
    /// the core: a wrapper may answer without it. Autosens gives ratio 1 below 72 glucose records, so its call
    /// must pass `Self.glucose(count: Self.autosensGlucoseCount)`, never `[]`; meal throws for an empty basal
    /// schedule before the core, so its call passes the profile's; Auto ISF answers "Auto ISF Disabled" without
    /// the core when it is off in the profile, so its call turns it on (`autoISFInputs`); determine basal stops
    /// before its predictions with fewer than 2 IOB entries, so its call passes the IOB stage's
    /// (`determineBasalInputs`); autotune throws without readings, so its call passes some, with pump history and
    /// carbs to categorise them by (`autotuneInputs`).
    func testRealSwiftImplementationImplementsEveryRoutableFunction() async throws {
        let engine: any OrefEngine = SwiftOrefEngine()
        let carbs = CarbsEntry(
            id: "carbs", createdAt: Self.clock.addingTimeInterval(-3600), actualDate: nil, carbs: 30, fat: nil,
            protein: nil, fiber: nil, note: nil, enteredBy: nil, isFPU: nil
        )
        for function in OrefFunction.allCases {
            try await assertPorted(function.rawValue) {
                switch function {
                case .profile:
                    _ = try await Inputs().profile(from: engine)
                case .iob:
                    _ = try await iob(from: engine)
                case .meal:
                    _ = try await engine.meal(
                        profile: profileA, pumpHistory: [], basalProfile: profileA.basalProfile, carbs: [carbs],
                        glucose: Self.glucose(count: 24), temporaryCarbs: nil, clock: Self.clock
                    )
                case .autosens:
                    let bolus = PumpHistoryEvent(
                        id: "bolus", type: .bolus, timestamp: Self.clock.addingTimeInterval(-7200), amount: 1,
                        duration: 0
                    )
                    _ = try await engine.autosens(
                        profile: profileA, glucose: Self.glucose(count: Self.autosensGlucoseCount),
                        pumpHistory: [bolus], basalProfile: profileA.basalProfile, carbs: [carbs], tempTargets: [],
                        clock: Self.clock
                    )
                case .autoISF:
                    let (profile, glucose, iob, autosens) = autoISFInputs()
                    _ = try await engine.autosISF(
                        profile: profile, glucose: glucose, glucoseFast: nil, iob: iob, autosens: autosens,
                        pumpHistory: [], clock: Self.clock
                    )
                case .determineBasal:
                    let inputs = try await determineBasalInputs()
                    _ = try await engine.determineBasal(
                        profile: inputs.profile, glucose: inputs.glucose, pumpHistory: [], currentTemp: Self.currentTemp,
                        iob: inputs.iob, autosens: inputs.autosens, meal: inputs.meal, microBolusAllowed: true,
                        reservoir: 100, clock: Self.clock
                    )
                case .autotune:
                    let inputs = autotuneInputs()
                    _ = try await engine.autotune(
                        profile: inputs.profile, pumpProfile: inputs.profile, pumpHistory: inputs.pumpHistory,
                        glucose: inputs.glucose, carbs: inputs.carbs, categorizeUamAsBasal: false,
                        tuneInsulinCurve: false, previousAutotuneResult: inputs.profile
                    )
                }
            }
        }
    }

    /// Profile A as the loop's and the pump's profile and as the previous result, 6 h of readings, a bolus and a
    /// temp basal before them, a carb entry an hour ago: what takes autotune to its core.
    private func autotuneInputs()
        -> (profile: Profile, pumpHistory: [PumpHistoryEvent], glucose: [OrefGlucoseRecord], carbs: [CarbsEntry])
    {
        let tempStart = Self.clock.addingTimeInterval(-5400)
        let pumpHistory = [
            PumpHistoryEvent(id: "tempDuration", type: .tempBasalDuration, timestamp: tempStart, durationMin: 30),
            PumpHistoryEvent(id: "temp", type: .tempBasal, timestamp: tempStart, rate: 1.5, temp: .absolute),
            PumpHistoryEvent(
                id: "bolus", type: .bolus, timestamp: Self.clock.addingTimeInterval(-7200), amount: 1, duration: 0
            )
        ]
        let carbs = CarbsEntry(
            id: "carbs", createdAt: Self.clock.addingTimeInterval(-3600), actualDate: nil, carbs: 30, fat: nil,
            protein: nil, fiber: nil, note: nil, enteredBy: nil, isFPU: nil
        )
        return (profileA, pumpHistory, Self.glucose(count: 72), [carbs])
    }

    func testRealSwiftImplementationTunes() async throws {
        let inputs = autotuneInputs()
        func tune(_ engine: any OrefEngine) async throws -> Profile {
            try await engine.autotune(
                profile: inputs.profile, pumpProfile: inputs.profile, pumpHistory: inputs.pumpHistory,
                glucose: inputs.glucose, carbs: inputs.carbs, categorizeUamAsBasal: false, tuneInsulinCurve: false,
                previousAutotuneResult: inputs.profile
            )
        }
        let result = try await tune(SwiftOrefEngine())

        XCTAssertEqual(result.basalProfile.map(\.minutes), (0 ..< 24).map { $0 * 60 })
        XCTAssertGreaterThan(result.sens, 0)
        XCTAssertGreaterThan(result.carbRatio, 0)
        XCTAssertEqual(result.dia, inputs.profile.dia)

        // and through the router, against a JavaScript that agrees
        setAutotuneMode("both")
        let router = OrefEngineRouter(
            javascript: autotuneEngine { result },
            swift: SwiftOrefEngine(),
            defaults: defaults,
            reporter: reports.reporter,
            failedCases: failedCases
        )
        let returned = try await tune(router)
        try assertSameProfile(returned, result)
        let report = try await shadowReport()
        XCTAssertEqual(report.outcome, .match, report.message)
    }

    /// Profile A, 2 h of readings, the IOB the Swift stage gives for a bolus an hour ago (the decision needs 2
    /// entries or more), a meal result, autosens ratio 1: what takes the decision to its predictions and dosing.
    private func determineBasalInputs() async throws
        -> (profile: Profile, glucose: [OrefGlucoseRecord], iob: [IOBEntry], meal: RecentCarbs, autosens: Autosens)
    {
        let bolus = PumpHistoryEvent(
            id: "bolus", type: .bolus, timestamp: Self.clock.addingTimeInterval(-3600), amount: 1, duration: 0
        )
        let iob = try await SwiftOrefEngine().iob(profile: profileA, pumpHistory: [bolus], autosens: nil, clock: Self.clock)
        XCTAssertGreaterThanOrEqual(iob.count, 2)
        return (profileA, Self.glucose(count: 24), iob, Self.mealResult(), Autosens(ratio: 1, newisf: nil))
    }

    func testRealSwiftImplementationDecidesBasal() async throws {
        let inputs = try await determineBasalInputs()
        func decide(_ engine: any OrefEngine) async throws -> Suggestion {
            try await engine.determineBasal(
                profile: inputs.profile, glucose: inputs.glucose, pumpHistory: [], currentTemp: Self.currentTemp,
                iob: inputs.iob, autosens: inputs.autosens, meal: inputs.meal, microBolusAllowed: true,
                reservoir: 100, clock: Self.clock
            )
        }
        let result = try await decide(SwiftOrefEngine())

        XCTAssertFalse(result.reason.isEmpty)
        XCTAssertNotNil(result.predictions?.iob)
        XCTAssertEqual(try XCTUnwrap(result.deliverAt).timeIntervalSince(Self.clock), 0, accuracy: 0.001)
        XCTAssertNil(result.timestamp)

        // and through the router, against a JavaScript that agrees as the app reads it
        setDetermineBasalMode("both")
        let read = try JSONCoding.decoder.decode(Suggestion.self, from: JSONCoding.encoder.encode(result))
        let router = OrefEngineRouter(
            javascript: determineBasalEngine { read },
            swift: SwiftOrefEngine(),
            defaults: defaults,
            reporter: reports.reporter,
            failedCases: failedCases
        )
        let returned = try await decide(router)
        XCTAssertEqual(returned, read)
        let report = try await shadowReport()
        XCTAssertEqual(report.outcome, .match, report.message)
    }

    /// Profile A with Auto ISF on, 2 h of readings, an IOB entry and an autosens ratio: what takes the stage to
    /// its core.
    private func autoISFInputs() -> (Profile, [OrefGlucoseRecord], [IOBEntry], Autosens) {
        var profile: Profile = profileA
        profile.iaps.autoisf = true
        return (profile, Self.glucose(count: 24), [Self.iobEntry()], Autosens(ratio: 1, newisf: nil))
    }

    func testRealSwiftImplementationAppliesAutoISF() async throws {
        let (profile, glucose, iob, autosens) = autoISFInputs()
        let result = try await SwiftOrefEngine().autosISF(
            profile: profile, glucose: glucose, glucoseFast: nil, iob: iob, autosens: autosens, pumpHistory: [],
            clock: Self.clock
        )

        XCTAssertNotNil(result.aisf)
        XCTAssertEqual(result.oldISF, 50)
        XCTAssertNotNil(result.autoISFString)
        XCTAssertNotEqual(result.autoISFReasons, "Auto ISF Disabled")

        // and through the router, against a JavaScript that agrees as the app reads it
        setAutoISFMode("both")
        let read = try JSONCoding.decoder.decode(Profile.self, from: JSONCoding.encoder.encode(result))
        let router = OrefEngineRouter(
            javascript: autoISFEngine { read },
            swift: SwiftOrefEngine(),
            defaults: defaults,
            reporter: reports.reporter,
            failedCases: failedCases
        )
        _ = try await router.autosISF(
            profile: profile, glucose: glucose, glucoseFast: nil, iob: iob, autosens: autosens, pumpHistory: [],
            clock: Self.clock
        )
        let report = try await shadowReport()
        XCTAssertEqual(report.outcome, .match, report.message)
    }

    /// The guard above, over a core that is a stub: the synthetic glucose gets past the wrapper to it, and its
    /// error fails the guard.
    func testPortedGuardFailsForAStubCoreBehindAWrapper() async throws {
        let profile: Profile = profileA
        XCTExpectFailure("the guard must fail for a stub core")
        try await assertPorted("autosens") {
            _ = try IAPSAlgorithm.autosens(
                profile: profile, glucose: Self.glucose(count: Self.autosensGlucoseCount), pumpHistory: [],
                basalProfile: [], carbs: [], tempTargets: [], clock: Self.clock, timeZone: .gmt,
                detect: { _ in throw OrefCoreError.notImplemented(function: "autosens") }
            )
        }
    }
}

private extension OrefImplementation {
    static var allRawValues: [String] { [javascript, swift, both].map(\.rawValue) }
}
