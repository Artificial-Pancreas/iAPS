#if canImport(JavaScriptCore)
    import Foundation
    import JavaScriptCore
    @testable import OrefCore
    import OrefModels
    import Testing

    /// `InsulinActionCurve` and `Oref0.iobTotal` against the shipped JavaScript's `iob`, for histories of
    /// boluses only: there every dose is a bolus record, so no other part of the calculation is involved.
    /// Serialized: the JavaScript reads the process's time zone, which the oracle switches.
    @Suite(.serialized) struct IOBTotalOracleTests {
        /// The generated case with its history cut down to the boluses up to the clock, newest first.
        static func bolusesOnly(_ input: IOBCase) -> IOBCase {
            var input = input
            input.pumpHistory = input.pumpHistory.enumerated()
                .filter { $0.element.type == .bolus && $0.element.amount != nil && $0.element.timestamp <= input.clock }
                .sorted {
                    $0.element.timestamp != $1.element.timestamp ? $0.element.timestamp > $1.element.timestamp : $0.offset < $1
                        .offset }
                .map(\.element)
            return input
        }

        /// The history's doses, oldest first; those of one instant in the history's order. A record repeated
        /// (the same id) is one dose, the first of them.
        static func doses(of input: IOBCase) -> [Oref0.InsulinDose] {
            var seen: Set<String> = []
            return input.pumpHistory.filter { seen.insert($0.id).inserted }.enumerated()
                .map { (order: $0.offset, dose: Oref0.InsulinDose(
                    date: $0.element.timestamp.millisecondsAsEncoded,
                    insulin: $0.element.amount?.double ?? 0,
                    kind: .bolus
                )) }
                .sorted { ($0.dose.date, $0.order) < ($1.dose.date, $1.order) }
                .map(\.dose)
        }

        /// All six numbers of each of the 48 entries. `iobWithZeroTemp` is not compared: it has the basal
        /// steps of the zero temp. A case with a schedule rate below the minimum has no answer and is left out.
        @Test(arguments: 0 ..< 3) func bolusesOnlyHistoriesMatchTheBundle(zoneIndex: Int) throws {
            let zone = IOBOracleTests.zones[zoneIndex]
            let cases = try IOBOracleTests.generated(zoneIndex: zoneIndex)
                .filter { !IOBOracleTests.scheduleIsRejected($0.input) }
                .map { ($0.seed, Self.bolusesOnly($0.input)) }
            var withBoluses = 0
            var withSmallBoluses = 0
            try JavaScriptOracle.withLocalTimeZone(zone) { oracle in
                for (seed, input) in cases {
                    let label = "seed \(seed), \(zone), clock \(input.clock)"
                    guard case let .entries(entries, _) = try oracle.iob(for: input) else {
                        Issue.record("\(label): no entries")
                        continue
                    }
                    let profile = input.profile
                    let curve = InsulinActionCurve(
                        curve: profile.curve, dia: profile.dia, useCustomPeakTime: profile.useCustomPeakTime,
                        insulinPeakTime: profile.insulinPeakTime
                    )
                    let doses = Self.doses(of: input)
                    let now = input.clock.millisecondsAsEncoded
                    for (index, entry) in entries.enumerated() {
                        let total = Oref0.iobTotal(of: doses, curve: curve, at: now + Double(index) * 5 * 60000)
                        let swift = [
                            total.iob,
                            total.activity,
                            total.basaliob,
                            total.bolusiob,
                            total.netbasalinsulin,
                            total.bolusinsulin
                        ]
                        .map(\.decimal)
                        let bundle = [
                            entry.iob,
                            entry.activity,
                            entry.basaliob,
                            entry.bolusiob,
                            entry.netbasalinsulin,
                            entry.bolusinsulin
                        ]
                        #expect(swift == bundle, "\(label): entry \(index), \(input.profile.curve) DIA \(input.profile.dia)")
                    }
                    withBoluses += doses.isEmpty ? 0 : 1
                    #expect(entries.allSatisfy { $0.basaliob == 0 && $0.netbasalinsulin == 0 }, "\(label)")
                    withSmallBoluses += doses.contains { $0.insulin != 0 && $0.insulin < 0.1 } ? 1 : 0
                }
            }
            // the sweep reaches boluses, and boluses the size of a temp basal step
            #expect(withBoluses >= cases.count / 2)
            #expect(withSmallBoluses >= cases.count / 5)
        }
    }
#endif
