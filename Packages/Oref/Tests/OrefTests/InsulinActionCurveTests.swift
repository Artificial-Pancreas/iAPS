import Foundation
@testable import OrefCore
import OrefModels
import Testing

/// `InsulinActionCurve` against oref0's `lib/iob/calculate.js`, with the duration and peak its
/// `lib/iob/total.js` chooses.
struct InsulinActionCurveTests {
    // MARK: Duration and peak

    @Test(arguments: [
        (2, 3),
        (2.9, 3),
        (3, 3),
        (4, 4),
        (5.5, 5.5),
        (8, 8)
    ] as [(Double, Double)])  func bilinearActsForAtLeast3Hours(dia: Double, expected: Double) {
        let curve = InsulinActionCurve(curve: .bilinear, dia: dia, useCustomPeakTime: true, insulinPeakTime: 100)
        #expect(curve.dia == expected)
        #expect(curve.shape == .bilinear)
    }

    @Test(
        arguments: [InsulinCurve.rapidActing, .ultraRapid],
        [2, 4, 4.9, 5, 5.5, 8]
    )  func exponentialActsForAtLeast5Hours(curve: InsulinCurve, dia: Double) {
        #expect(InsulinActionCurve(curve: curve, dia: dia).dia == max(dia, 5))
    }

    @Test func defaultPeaks() {
        // a peak time that is not in use changes nothing
        #expect(InsulinActionCurve(curve: .rapidActing, dia: 6, insulinPeakTime: 90).shape == .exponential(peak: 75))
        #expect(InsulinActionCurve(curve: .ultraRapid, dia: 6, insulinPeakTime: 90).shape == .exponential(peak: 55))
    }

    @Test(arguments: [
        (49, 50),
        (49.9, 50),
        (50, 50),
        (62.5, 62.5),
        (119.9, 119.9),
        (120, 120),
        (120.1, 120),
        (300, 120),
        (0, 50)
    ] as [(Double, Double)])  func rapidActingCustomPeakStaysWithin50To120(given: Double, expected: Double) {
        let curve = InsulinActionCurve(curve: .rapidActing, dia: 6, useCustomPeakTime: true, insulinPeakTime: given)
        #expect(curve.shape == .exponential(peak: expected))
    }

    @Test(arguments: [
        (34, 35),
        (34.9, 35),
        (35, 35),
        (35.5, 35.5),
        (99.9, 99.9),
        (100, 100),
        (100.1, 100),
        (300, 100),
        (0, 35)
    ] as [(Double, Double)])  func ultraRapidCustomPeakStaysWithin35To100(given: Double, expected: Double) {
        let curve = InsulinActionCurve(curve: .ultraRapid, dia: 6, useCustomPeakTime: true, insulinPeakTime: given)
        #expect(curve.shape == .exponential(peak: expected))
    }

    // MARK: Contributions

    /// Every row of `expected`, to the bit.
    @Test(arguments: InsulinCurve.allCases) func contributionsMatchOref0(curve: InsulinCurve) throws {
        let rows = try Self.rows.filter { $0.curve == curve }
        #expect(rows.count >= 30)
        for row in rows {
            let contribution = InsulinActionCurve(
                curve: row.curve,
                dia: row.dia,
                useCustomPeakTime: row.useCustomPeakTime,
                insulinPeakTime: row.insulinPeakTime
            ).contribution(of: row.insulin, minutesAgo: row.minutesAgo)
            #expect(contribution.activity == row.activity, "activity: \(row.text)")
            #expect(contribution.iob == row.iob, "iob: \(row.text)")
        }
    }

    /// Nothing from the end of the duration on, and for the bilinear curve the 3 h floor moves that end.
    @Test func nothingFromTheEndOn() {
        let zero = InsulinActionCurve.Contribution(activity: 0, iob: 0)
        for curve in InsulinCurve.allCases {
            for dia in [2, 4, 5.5, 8] {
                let action = InsulinActionCurve(curve: curve, dia: dia)
                let end = action.dia * 60
                #expect(action.contribution(of: 1, minutesAgo: end) == zero, "\(curve) \(dia)")
                #expect(action.contribution(of: 1, minutesAgo: end + 1) == zero, "\(curve) \(dia)")
                #expect(action.contribution(of: 1, minutesAgo: end - 1) != zero, "\(curve) \(dia)")
            }
        }
    }

    // MARK: Expected values

    struct Row {
        let text: String
        let curve: InsulinCurve
        let dia: Double
        let useCustomPeakTime: Bool
        let insulinPeakTime: Double
        let insulin: Double
        let minutesAgo: Double
        let activity: Double
        let iob: Double
    }

    static var rows: [Row] {
        get throws {
            try expected.split(separator: "\n").map { line in
                let fields = line.split(separator: " ").map(String.init)
                try #require(fields.count == 8, "\(line)")
                func number(_ index: Int) throws -> Double { try #require(Double(fields[index]), "\(line)") }
                return try Row(
                    text: String(line),
                    curve: #require(InsulinCurve(rawValue: fields[0]), "\(line)"),
                    dia: number(1),
                    useCustomPeakTime: fields[2] == "true",
                    insulinPeakTime: number(3),
                    insulin: number(4),
                    minutesAgo: number(5),
                    activity: number(6),
                    iob: number(7)
                )
            }
        }
    }

    /// oref0's own numbers: `lib/iob/calculate.js` called with the curve, duration and peak that
    /// `lib/iob/total.js` passes it for the profile, run in JavaScriptCore.
    /// Columns: curve, profile DIA, useCustomPeakTime, insulinPeakTime, units, minutes ago, activity, IOB.
    static let expected = """
    bilinear 2 false 90 1 0 0 1
    bilinear 2 false 90 1 1 0.00014814814814814815 0.99955552
    bilinear 2 false 90 1 74 0.010962962962962963 0.5669283199999999
    bilinear 2 false 90 1 75 0.011111111111111112 0.55556
    bilinear 2 false 90 1 76 0.011005291005291006 0.54476632
    bilinear 2 false 90 1 179 0.00010582010582010568 -0.0001036800000000504
    bilinear 2 false 90 1 180 0 0
    bilinear 2 false 90 1 181 0 0
    bilinear 4 false 90 1 0 0 1
    bilinear 4 false 90 1 1 0.00008333333333333333 0.99968053
    bilinear 4 false 90 1 99 0.008249999999999999 0.5640901300000001
    bilinear 4 false 90 1 100 0.008333333333333333 0.55556
    bilinear 4 false 90 1 101 0.008273809523809524 0.5474548175
    bilinear 4 false 90 1 239 0.00005952380952380966 -0.00006018249999995007
    bilinear 4 false 90 1 240 0 0
    bilinear 4 false 90 1 241 0 0
    bilinear 5.5 false 90 1 0 0 1
    bilinear 5.5 false 90 1 1 0.0000440771349862259 0.9997759233057851
    bilinear 5.5 false 90 1 136 0.005994490358126721 0.5648651001652893
    bilinear 5.5 false 90 1 137 0.006038567493112947 0.5586460535537192
    bilinear 5.5 false 90 1 138 0.006044864226682409 0.5526057725619836
    bilinear 5.5 false 90 1 329 0.00003148366784730492 -0.000019673388429786165
    bilinear 5.5 false 90 1 330 0 0
    bilinear 5.5 false 90 1 331 0 0
    bilinear 8 false 90 1 0 0 1
    bilinear 8 false 90 1 1 0.000020833333333333333 0.9998506825
    bilinear 8 false 90 1 199 0.004145833333333333 0.5598154824999999
    bilinear 8 false 90 1 200 0.004166666666666667 0.55556
    bilinear 8 false 90 1 201 0.004151785714285715 0.551499966875
    bilinear 8 false 90 1 479 0.000014880952380951981 0.000017466874999927384
    bilinear 8 false 90 1 480 0 0
    bilinear 8 false 90 1 481 0 0
    rapid-acting 2 false 90 1 0 0 1
    rapid-acting 2 false 90 1 1 0.00021004551686537956 0.999894547766301
    rapid-acting 2 false 90 1 74 0.00614007284087871 0.6787803711433884
    rapid-acting 2 false 90 1 75 0.006140684019609894 0.6726398904581075
    rapid-acting 2 false 90 1 76 0.0061400821853836995 0.6664994074367095
    rapid-acting 2 false 90 1 299 0.00001485646858449592 0.00000741451802288573
    rapid-acting 2 false 90 1 300 0 0
    rapid-acting 2 false 90 1 301 0 0
    rapid-acting 4 false 90 1 0 0 1
    rapid-acting 4 false 90 1 1 0.00021004551686537956 0.999894547766301
    rapid-acting 4 false 90 1 74 0.00614007284087871 0.6787803711433884
    rapid-acting 4 false 90 1 75 0.006140684019609894 0.6726398904581075
    rapid-acting 4 false 90 1 76 0.0061400821853836995 0.6664994074367095
    rapid-acting 4 false 90 1 299 0.00001485646858449592 0.00000741451802288573
    rapid-acting 4 false 90 1 300 0 0
    rapid-acting 4 false 90 1 301 0 0
    rapid-acting 5.5 false 90 1 0 0 1
    rapid-acting 5.5 false 90 1 1 0.00020360432981145367 0.9998977740730793
    rapid-acting 5.5 false 90 1 74 0.00589762209615584 0.6907740975937864
    rapid-acting 5.5 false 90 1 75 0.005898196294802603 0.6848760923174528
    rapid-acting 5.5 false 90 1 76 0.005897631179735652 0.6789780847702338
    rapid-acting 5.5 false 90 1 329 0.000009291683262278048 0.000004635985616507909
    rapid-acting 5.5 false 90 1 330 0 0
    rapid-acting 5.5 false 90 1 331 0 0
    rapid-acting 8 false 90 1 0 0 1
    rapid-acting 8 false 90 1 1 0.00018671903403143816 0.9999062361482163
    rapid-acting 8 false 90 1 74 0.0052988030309313065 0.7207960527193775
    rapid-acting 8 false 90 1 75 0.005299294413340906 0.7154969217508504
    rapid-acting 8 false 90 1 76 0.005298811352071352 0.7101977887020489
    rapid-acting 8 false 90 1 479 0.0000010371935701432277 5.170827634959352e-7
    rapid-acting 8 false 90 1 480 0 0
    rapid-acting 8 false 90 1 481 0 0
    ultra-rapid 2 false 90 1 0 0 1
    ultra-rapid 2 false 90 1 1 0.0003561235026817009 0.9998208984754383
    ultra-rapid 2 false 90 1 54 0.00749386349850864 0.7128572496570432
    ultra-rapid 2 false 90 1 55 0.007495179744488486 0.7053625074116086
    ultra-rapid 2 false 90 1 56 0.007493893192808244 0.6978677577426655
    ultra-rapid 2 false 90 1 299 0.000005330378777051831 0.0000026556572324532013
    ultra-rapid 2 false 90 1 300 0 0
    ultra-rapid 2 false 90 1 301 0 0
    ultra-rapid 4 false 90 1 0 0 1
    ultra-rapid 4 false 90 1 1 0.0003561235026817009 0.9998208984754383
    ultra-rapid 4 false 90 1 54 0.00749386349850864 0.7128572496570432
    ultra-rapid 4 false 90 1 55 0.007495179744488486 0.7053625074116086
    ultra-rapid 4 false 90 1 56 0.007493893192808244 0.6978677577426655
    ultra-rapid 4 false 90 1 299 0.000005330378777051831 0.0000026556572324532013
    ultra-rapid 4 false 90 1 300 0 0
    ultra-rapid 4 false 90 1 301 0 0
    ultra-rapid 5.5 false 90 1 0 0 1
    ultra-rapid 5.5 false 90 1 1 0.0003493882637673709 0.9998242774893364
    ultra-rapid 5.5 false 90 1 54 0.0073217297088710945 0.7191701194797357
    ultra-rapid 5.5 false 90 1 55 0.007323003186079367 0.7118475395608395
    ultra-rapid 5.5 false 90 1 56 0.007321758818302337 0.7045249523646535
    ultra-rapid 5.5 false 90 1 329 0.0000029602529375234584 0.0000014744648807463179
    ultra-rapid 5.5 false 90 1 330 0 0
    ultra-rapid 5.5 false 90 1 331 0 0
    ultra-rapid 8 false 90 1 0 0 1
    ultra-rapid 8 false 90 1 1 0.0003337459776969872 0.9998321259958041
    ultra-rapid 8 false 90 1 54 0.006926933320425318 0.7336969523898015
    ultra-rapid 8 false 90 1 55 0.006928111583353411 0.7267692323942843
    ultra-rapid 8 false 90 1 56 0.006926961022137455 0.7198415054734096
    ultra-rapid 8 false 90 1 479 1.7276498940349313e-7 8.598815282034877e-8
    ultra-rapid 8 false 90 1 480 0 0
    ultra-rapid 8 false 90 1 481 0 0
    bilinear 4 false 75 0.05 30 0.00012499999999999998 0.047708150000000005
    bilinear 4 false 75 0.05 150 0.00026785714285714287 0.0111615625
    bilinear 4 false 75 -0.05 30 -0.00012499999999999998 -0.047708150000000005
    bilinear 4 false 75 -0.05 150 -0.00026785714285714287 -0.0111615625
    rapid-acting 6 false 75 2.35 45 0.011956135359386437 2.020485874623753
    rapid-acting 6 false 75 2.35 200 0.005886688417662593 0.3579937331265495
    ultra-rapid 6 false 55 -0.05 45 -0.00035289507947672326 -0.03940772506715887
    ultra-rapid 6 false 55 -0.05 200 -0.00007907855644635544 -0.0038745746302997876
    rapid-acting 5.5 true 49 1 0 0 1
    rapid-acting 5.5 true 49 1 30 0.007057397645779449 0.8698325761997725
    rapid-acting 5.5 true 49 1 120 0.004504713832069382 0.2626766958547405
    rapid-acting 5.5 true 49 1 329 0.0000018979354581618226 9.447458826361554e-7
    rapid-acting 5.5 true 50 1 0 0 1
    rapid-acting 5.5 true 50 1 30 0.007057397645779449 0.8698325761997725
    rapid-acting 5.5 true 50 1 120 0.004504713832069382 0.2626766958547405
    rapid-acting 5.5 true 50 1 329 0.0000018979354581618226 9.447458826361554e-7
    rapid-acting 5.5 true 62.5 1 0 0 1
    rapid-acting 5.5 true 62.5 1 30 0.005336770249443116 0.9059413351974802
    rapid-acting 5.5 true 62.5 1 120 0.004956444569851752 0.3577086109946702
    rapid-acting 5.5 true 62.5 1 329 0.000004988876981196964 0.0000024867861855293327
    rapid-acting 5.5 true 119.9 1 0 0 1
    rapid-acting 5.5 true 119.9 1 30 0.0023534228577823074 0.9621579553013473
    rapid-acting 5.5 true 119.9 1 120 0.004774227322931314 0.5997521555863348
    rapid-acting 5.5 true 119.9 1 329 0.000029491173988514093 0.000014742916250587434
    rapid-acting 5.5 true 120 1 0 0 1
    rapid-acting 5.5 true 120 1 30 0.0023509141459092126 0.962201897929343
    rapid-acting 5.5 true 120 1 120 0.004773095740199442 0.6000176421491864
    rapid-acting 5.5 true 120 1 329 0.000029541034043462118 0.000014767887129618629
    rapid-acting 5.5 true 121 1 0 0 1
    rapid-acting 5.5 true 121 1 30 0.0023509141459092126 0.962201897929343
    rapid-acting 5.5 true 121 1 120 0.004773095740199442 0.6000176421491864
    rapid-acting 5.5 true 121 1 329 0.000029541034043462118 0.000014767887129618629
    ultra-rapid 5.5 true 34 1 0 0 1
    ultra-rapid 5.5 true 34 1 30 0.010695634880480373 0.7823060963872062
    ultra-rapid 5.5 true 34 1 120 0.0031053029984042025 0.12577364312806105
    ultra-rapid 5.5 true 34 1 329 2.1000394887856245e-7 1.0423117835500761e-7
    ultra-rapid 5.5 true 35 1 0 0 1
    ultra-rapid 5.5 true 35 1 30 0.010695634880480373 0.7823060963872062
    ultra-rapid 5.5 true 35 1 120 0.0031053029984042025 0.12577364312806105
    ultra-rapid 5.5 true 35 1 329 2.1000394887856245e-7 1.0423117835500761e-7
    ultra-rapid 5.5 true 35.5 1 0 0 1
    ultra-rapid 5.5 true 35.5 1 30 0.01053361130589038 0.7866062415019416
    ultra-rapid 5.5 true 35.5 1 120 0.0031726972303478835 0.13043358307890263
    ultra-rapid 5.5 true 35.5 1 329 2.3366876967073522e-7 1.1599245219873211e-7
    ultra-rapid 5.5 true 100 1 0 0 1
    ultra-rapid 5.5 true 100 1 30 0.0029574810292106344 0.9514096152971108
    ultra-rapid 5.5 true 100 1 120 0.004979162316696144 0.5397048870197534
    ultra-rapid 5.5 true 100 1 329 0.000019948841586510322 0.000009965732215122536
    ultra-rapid 5.5 true 101 1 0 0 1
    ultra-rapid 5.5 true 101 1 30 0.0029574810292106344 0.9514096152971108
    ultra-rapid 5.5 true 101 1 120 0.004979162316696144 0.5397048870197534
    ultra-rapid 5.5 true 101 1 329 0.000019948841586510322 0.000009965732215122536
    bilinear 5.5 true 120 1 30 0.001322314049586777 0.9741026115702479
    bilinear 5.5 true 120 1 120 0.005289256198347108 0.6583748760330579
    bilinear 5.5 true 120 1 329 0.00003148366784730492 -0.000019673388429786165
    """
}
