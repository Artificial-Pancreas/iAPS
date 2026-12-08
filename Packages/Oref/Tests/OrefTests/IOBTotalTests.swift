import Foundation
@testable import OrefCore
import OrefModels
import Testing

/// `Oref0.iobTotal` against oref0's `lib/iob/total.js`.
struct IOBTotalTests {
    /// 2026-06-10T12:00:00Z
    static let now = 1_781_092_800_000.0

    struct Case: CustomTestStringConvertible, Sendable {
        let name: String
        let curve: InsulinCurve
        let dia: Double
        let customPeak: Double?
        /// milliseconds from `now`, units, bolus or temp basal step
        let doses: [(offset: Double, insulin: Double, kind: Oref0.InsulinDose.Kind)]
        /// iob, activity, basaliob, bolusiob, netbasalinsulin, bolusinsulin
        let expected: [Double]

        init(
            _ name: String,
            _ curve: InsulinCurve,
            dia: Double,
            customPeak: Double? = nil,
            doses: [(Double, Double, Oref0.InsulinDose.Kind)],
            expected: [Double]
        ) {
            self.name = name
            self.curve = curve
            self.dia = dia
            self.customPeak = customPeak
            self.doses = doses.map { (offset: $0.0, insulin: $0.1, kind: $0.2) }
            self.expected = expected
        }

        var testDescription: String { name }
    }

    @Test(arguments: cases) func totalMatchesOref0(_ input: Case) {
        let curve = InsulinActionCurve(
            curve: input.curve,
            dia: input.dia,
            useCustomPeakTime: input.customPeak != nil,
            insulinPeakTime: input.customPeak ?? 0
        )
        let doses = input.doses.map { Oref0.InsulinDose(date: Self.now + $0.offset, insulin: $0.insulin, kind: $0.kind) }
        let total = Oref0.iobTotal(of: doses, curve: curve, at: Self.now)
        let values = [total.iob, total.activity, total.basaliob, total.bolusiob, total.netbasalinsulin, total.bolusinsulin]
        #expect(values == input.expected)
        // the numbers as oref0's JSON writes them
        #expect(values.map(\.decimal) == input.expected.map { Decimal(string: "\($0)") })
    }

    /// The total with the temp basal steps' contributions kept by the minute, over the doses that can count
    /// only, is the plain total: for doses in order of time with steps, boluses the size of a step and other
    /// amounts, at fractions of a millisecond, at the edges of the duration and after `now`.
    @Test(arguments: [
        (InsulinCurve.rapidActing, 6.0), (.rapidActing, 5.37), (.ultraRapid, 10), (.ultraRapid, 7.123), (.bilinear, 3),
        (.bilinear, 6.45), (.rapidActing, 47.9), (.rapidActing, 60), (.bilinear, .nan)
    ]) func totalWithKeptStepContributionsIsThePlainTotal(curve: InsulinCurve, dia: Double) {
        let curve = InsulinActionCurve(curve: curve, dia: dia)
        let steps = Oref0.StepContributions(curve: curve)
        let amounts = [0.05, -0.05, 0.05, -0.05, 0.1, 0.050000000000000003, -0.049999999999999996, 0, .nan, 1.35]
        let span = (curve.dia.isNaN ? 6 : curve.dia) * 3_600_000 + 600_000
        var state: UInt64 = 3
        func random() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / Double(1 << 53)
        }
        var doses = (0 ..< 3000).map { index in
            var date = Self.now + 300_000 - random() * span
            if index % 3 != 0 { date = date.rounded() }
            if index % 50 == 0 { date = (date / 60000).rounded() * 60000 + 30000 }
            return Oref0.InsulinDose(date: date, insulin: amounts[index % amounts.count], kind: index % 4 == 0 ? .bolus : .basal)
        }
        if !curve.dia.isNaN {
            doses.append(Oref0.InsulinDose(date: Self.now - curve.dia * 3_600_000, insulin: 0.05, kind: .basal))
            doses.append(Oref0.InsulinDose(date: Self.now - curve.dia * 3_600_000 + 1, insulin: -0.05, kind: .basal))
        }
        doses.sort { $0.date < $1.date }
        #expect(doses.isInOrderOfTime)

        for minutes in stride(from: 0.0, to: 240, by: 5) {
            let at = Self.now + minutes * 60000
            let plain = Oref0.iobTotal(of: doses, curve: curve, at: at)
            #expect(Oref0.iobTotal(of: doses, inOrderOfTime: true, curve: curve, steps: steps, at: at) == plain)
            #expect(Oref0.iobTotal(of: doses, inOrderOfTime: false, curve: curve, steps: steps, at: at) == plain)
        }

        // out of order, or with a dose without a date: every dose is read
        var shuffled = doses
        shuffled.swapAt(10, 2000)
        #expect(!shuffled.isInOrderOfTime)
        var undated = doses
        undated[100].date = .nan
        #expect(!undated.isInOrderOfTime)
        for other in [shuffled, undated] {
            let plain = Oref0.iobTotal(of: other, curve: curve, at: Self.now)
            #expect(
                Oref0.iobTotal(of: other, inOrderOfTime: other.isInOrderOfTime, curve: curve, steps: steps, at: Self.now) == plain
            )
        }
    }

    /// oref0's own numbers: `lib/iob/total.js` with `lib/iob/calculate.js`, at `now`.
    static let cases: [Case] = [
        Case("no doses", .rapidActing, dia: 6, doses: [], expected: [0, 0, 0, 0, 0, 0]),
        Case("dose at now", .rapidActing, dia: 6, doses: [(0, 1, .bolus)], expected: [1, 0, 0, 1, 0, 1]),
        Case("dose at now, bilinear", .bilinear, dia: 4, doses: [(0, 1, .bolus)], expected: [1, 0, 0, 1, 0, 1]),
        Case("1 ms after now", .rapidActing, dia: 6, doses: [(1, 1, .bolus)], expected: [0, 0, 0, 0, 0, 0]),
        Case("half a millisecond after now", .rapidActing, dia: 6, doses: [(0.5, 1, .bolus)], expected: [0, 0, 0, 0, 0, 0]),
        Case("half a millisecond before now", .rapidActing, dia: 6, doses: [(-0.5, 1, .bolus)], expected: [1, 0, 0, 1, 0, 1]),
        Case("29999 ms ago is 0 minutes", .rapidActing, dia: 6, doses: [(-29999, 1, .bolus)], expected: [1, 0, 0, 1, 0, 1]),
        Case("30000 ms ago is 1 minute", .rapidActing, dia: 6, doses: [(-30000, 1, .bolus)], expected: [1, 0.0002, 0, 1, 0, 1]),
        Case(
            "fraction cut before the minutes: 30000.5 ms ago",
            .rapidActing,
            dia: 6,
            doses: [(-30000.5, 1, .bolus)],
            expected: [1, 0.0002, 0, 1, 0, 1]
        ),
        Case(
            "fraction cut before the minutes: 29999.5 ms ago",
            .rapidActing,
            dia: 6,
            doses: [(-29999.5, 1, .bolus)],
            expected: [1, 0.0002, 0, 1, 0, 1]
        ),
        Case("an hour ago", .rapidActing, dia: 6, doses: [(-3_600_000, 1, .bolus)], expected: [0.779, 0.0056, 0, 0.779, 0, 1]),
        Case("at the DIA edge: out", .rapidActing, dia: 6, doses: [(-21_600_000, 1, .bolus)], expected: [0, 0, 0, 0, 0, 0]),
        Case(
            "1 ms inside the DIA edge: the minutes round to the end",
            .rapidActing,
            dia: 6,
            doses: [(-21_599_999, 1, .bolus)],
            expected: [0, 0, 0, 0, 0, 0]
        ),
        Case(
            "half a minute inside the DIA edge: still the end",
            .rapidActing,
            dia: 6,
            doses: [(-21_570_000, 1, .bolus)],
            expected: [0, 0, 0, 0, 0, 0]
        ),
        Case(
            "just over half a minute inside the DIA edge",
            .rapidActing,
            dia: 6,
            doses: [(-21_569_999, 1, .bolus)],
            expected: [0, 0, 0, 0, 0, 1]
        ),
        Case(
            "half a millisecond inside the DIA edge",
            .rapidActing,
            dia: 6,
            doses: [(-21_599_999.5, 1, .bolus)],
            expected: [0, 0, 0, 0, 0, 0]
        ),
        Case(
            "bilinear, at the DIA edge: out",
            .bilinear,
            dia: 4,
            doses: [(-14_400_000, 1, .bolus)],
            expected: [0, 0, 0, 0, 0, 0]
        ),
        Case(
            "bilinear, just over half a minute inside the DIA edge",
            .bilinear,
            dia: 4,
            doses: [(-14_369_999, 1, .bolus)],
            expected: [0, 0.0001, 0, 0, 0, 1]
        ),
        Case(
            "bilinear, 2 minutes inside the DIA edge",
            .bilinear,
            dia: 4,
            doses: [(-14_280_000, 1, .bolus)],
            expected: [0, 0.0001, 0, 0, 0, 1]
        ),
        Case(
            "DIA 5.5, a minute inside the edge",
            .ultraRapid,
            dia: 5.5,
            doses: [(-19_740_000, 1, .bolus)],
            expected: [0, 0, 0, 0, 0, 1]
        ),
        Case("DIA 5.5, at the edge", .ultraRapid, dia: 5.5, doses: [(-19_800_000, 1, .bolus)], expected: [0, 0, 0, 0, 0, 0]),
        Case(
            "DIA 5.9 is not cut to 5 h",
            .rapidActing,
            dia: 5.9,
            doses: [(-19_800_000, 1, .bolus)],
            expected: [0.002, 0.0002, 0, 0.002, 0, 1]
        ),
        Case(
            "bilinear DIA 2 acts for 3 h: 170 minutes ago",
            .bilinear,
            dia: 2,
            doses: [(-10_200_000, 1, .bolus)],
            expected: [0.003, 0.0011, 0, 0.003, 0, 1]
        ),
        Case(
            "bilinear DIA 2 acts for 3 h: 180 minutes ago",
            .bilinear,
            dia: 2,
            doses: [(-10_800_000, 1, .bolus)],
            expected: [0, 0, 0, 0, 0, 0]
        ),
        Case(
            "rapid-acting DIA 4 acts for 5 h: 299 minutes ago",
            .rapidActing,
            dia: 4,
            doses: [(-17_940_000, 1, .bolus)],
            expected: [0, 0, 0, 0, 0, 1]
        ),
        Case(
            "rapid-acting DIA 4 acts for 5 h: 300 minutes ago",
            .rapidActing,
            dia: 4,
            doses: [(-18_000_000, 1, .bolus)],
            expected: [0, 0, 0, 0, 0, 0]
        ),
        Case(
            "ultra-rapid DIA 2 acts for 5 h",
            .ultraRapid,
            dia: 2,
            doses: [(-14_400_000, 1, .bolus)],
            expected: [0.015, 0.0006, 0, 0.015, 0, 1]
        ),
        Case(
            "a 0.1 U bolus",
            .rapidActing,
            dia: 6,
            doses: [(-3_600_000, 0.1, .bolus)],
            expected: [0.078, 0.0006, 0, 0.078, 0, 0.1]
        ),
        Case(
            "a 0.09 U bolus",
            .rapidActing,
            dia: 6,
            doses: [(-3_600_000, 0.09, .bolus)],
            expected: [0.07, 0.0005, 0, 0.07, 0, 0.09]
        ),
        Case(
            "a 0.05 U bolus is a bolus",
            .rapidActing,
            dia: 6,
            doses: [(-3_600_000, 0.05, .bolus)],
            expected: [0.039, 0.0003, 0, 0.039, 0, 0.05]
        ),
        Case(
            "a 0.05 U basal step is basal",
            .rapidActing,
            dia: 6,
            doses: [(-3_600_000, 0.05, .basal)],
            expected: [0.039, 0.0003, 0.039, 0, 0.05, 0]
        ),
        Case(
            "a -0.05 U basal step is basal",
            .rapidActing,
            dia: 6,
            doses: [(-3_600_000, -0.05, .basal)],
            expected: [-0.039, -0.0003, -0.039, 0, -0.05, 0]
        ),
        Case(
            "a 0.1 U basal step is basal",
            .rapidActing,
            dia: 6,
            doses: [(-3_600_000, 0.1, .basal)],
            expected: [0.078, 0.0006, 0.078, 0, 0.1, 0]
        ),
        Case(
            "a 2 U basal step is basal",
            .rapidActing,
            dia: 6,
            doses: [(-3_600_000, 2, .basal)],
            expected: [1.559, 0.0112, 1.559, 0, 2, 0]
        ),
        Case(
            "a -2 U basal step is basal",
            .rapidActing,
            dia: 6,
            doses: [(-3_600_000, -2, .basal)],
            expected: [-1.559, -0.0112, -1.559, 0, -2, 0]
        ),
        Case(
            "a negative bolus is a bolus",
            .rapidActing,
            dia: 6,
            doses: [(-3_600_000, -0.05, .bolus)],
            expected: [-0.039, -0.0003, 0, -0.039, 0, -0.05]
        ),
        Case("a zero dose", .rapidActing, dia: 6, doses: [(-3_600_000, 0, .bolus)], expected: [0, 0, 0, 0, 0, 0]),
        Case("a zero basal step", .rapidActing, dia: 6, doses: [(-3_600_000, 0, .basal)], expected: [0, 0, 0, 0, 0, 0]),
        Case(
            "a basal step with nothing left on board is in neither sum",
            .rapidActing,
            dia: 6,
            doses: [(-21_570_000, 0.05, .basal)],
            expected: [0, 0, 0, 0, 0, 0]
        ),
        Case(
            "several doses",
            .rapidActing,
            dia: 6,
            doses: [
                (-18_000_000, 2.35, .bolus),
                (-10_800_000, 0.05, .basal),
                (-7_200_000, -0.05, .basal),
                (-7_200_000, -0.05, .basal),
                (-3_600_000, 0.3, .bolus),
                (-600_000, 0.05, .bolus),
                (0, 1.5, .bolus),
                (60000, 4, .bolus)
            ],
            expected: [1.781, 0.0027, -0.035, 1.816, -0.05, 4.2]
        ),
        Case(
            "several doses, newest first",
            .rapidActing,
            dia: 6,
            doses: [
                (0, 1.5, .bolus),
                (-600_000, 0.05, .bolus),
                (-3_600_000, 0.3, .bolus),
                (-7_200_000, -0.05, .basal),
                (-7_200_000, -0.05, .basal),
                (-10_800_000, 0.05, .basal),
                (-18_000_000, 2.35, .bolus)
            ],
            expected: [1.781, 0.0027, -0.035, 1.816, -0.05, 4.2]
        ),
        Case(
            "several doses, bilinear",
            .bilinear,
            dia: 4,
            doses: [
                (-12_600_000, 2.35, .bolus),
                (-10_800_000, 0.05, .basal),
                (-7_200_000, -0.05, .basal),
                (-3_600_000, 0.3, .bolus),
                (-600_000, 0.05, .bolus),
                (0, 1.5, .bolus)
            ],
            expected: [1.833, 0.0056, -0.015, 1.849, 0, 4.2]
        ),
        Case(
            "several doses, ultra-rapid with a custom peak",
            .ultraRapid,
            dia: 7.25,
            customPeak: 62.5,
            doses: [
                (-25_200_000, 2.35, .bolus),
                (-10_800_000, 0.05, .basal),
                (-7_200_000, -0.05, .basal),
                (-3_600_000, 0.3, .bolus),
                (-600_000, 0.05, .bolus),
                (0, 1.5, .bolus)
            ],
            expected: [1.759, 0.0019, -0.011, 1.77, 0, 4.2]
        ),
        Case(
            "custom peak above the range",
            .rapidActing,
            dia: 6,
            customPeak: 121,
            doses: [(-3_600_000, 1, .bolus)],
            expected: [0.874, 0.0036, 0, 0.874, 0, 1]
        ),
        Case(
            "custom peak at the top of the range",
            .rapidActing,
            dia: 6,
            customPeak: 120,
            doses: [(-3_600_000, 1, .bolus)],
            expected: [0.874, 0.0036, 0, 0.874, 0, 1]
        ),
        Case(
            "negative sums",
            .rapidActing,
            dia: 6,
            doses: [(-3_600_000, -0.05, .basal), (-7_200_000, -0.05, .basal), (-10_800_000, -0.05, .basal)],
            expected: [-0.072, -0.0007, -0.072, 0, -0.15, 0]
        ),
        Case(
            "a negative half rounds up: -0.0005",
            .rapidActing,
            dia: 6,
            doses: [(0, -0.0005, .basal)],
            expected: [0, 0, 0, 0, 0, 0]
        ),
        Case(
            "a negative half rounds up: -0.0015",
            .rapidActing,
            dia: 6,
            doses: [(0, -0.0015, .basal)],
            expected: [-0.001, 0, -0.001, 0, -0.001, 0]
        ),
        Case(
            "a negative half rounds up: -0.0025",
            .rapidActing,
            dia: 6,
            doses: [(0, -0.0025, .basal)],
            expected: [-0.002, 0, -0.002, 0, -0.002, 0]
        ),
        Case(
            "a positive half rounds up: 0.0005",
            .rapidActing,
            dia: 6,
            doses: [(0, 0.0005, .basal)],
            expected: [0.001, 0, 0.001, 0, 0.001, 0]
        ),
        Case(
            "a positive half rounds up: 0.0025",
            .rapidActing,
            dia: 6,
            doses: [(0, 0.0025, .bolus)],
            expected: [0.003, 0, 0, 0.003, 0, 0.003]
        ),
        Case(
            "just under a negative half: -0.0016",
            .rapidActing,
            dia: 6,
            doses: [(0, -0.0016, .basal)],
            expected: [-0.002, 0, -0.002, 0, -0.002, 0]
        ),
        Case(
            "activity to 4 decimals, negative",
            .rapidActing,
            dia: 6,
            doses: [(-4_500_000, -0.05, .basal)],
            expected: [-0.035, -0.0003, -0.035, 0, -0.05, 0]
        )
    ]
}
