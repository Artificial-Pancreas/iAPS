import Foundation

public extension Oref0 {
    /// The glucose status of the Auto ISF stage (iAPS `autoisf/glucose-get-last-autoisf.js`), unrounded.
    ///
    /// `glucose` newest first, in its order. A reading's value is its `glucose`, else (missing, 0 or NaN) its
    /// `sgv`, for the readings the delta scan reaches; past them it is `glucose` alone. The newest reading
    /// with a value is the current one. The deltas look at readings above 39 mg/dL and stop at a calibration;
    /// the duration at a level and the parabola fit take every reading as it is. The fit runs on
    /// `fastGlucose` (`glucose` alone, no `sgv`) when it has more than 3 readings, else on `glucose`.
    ///
    /// Throws `AutoISFError.noGlucoseValue` when, of two readings or more, none has a value.
    static func autoISFGlucoseStatus(glucose data: [GlucoseReading], fastGlucose: [GlucoseReading]?) throws
        -> AutoISFGlucoseStatus
    {
        guard let first = data.first else { return .empty }
        if data.count == 1 {
            // autoisf.js: the value without the `sgv` fallback, unrounded
            var status = AutoISFGlucoseStatus.empty
            status.basis = .oneReading
            status.glucose = first.glucose ?? .nan
            status.duraISFAverage = status.glucose
            status.date = first.date
            return status
        }

        let scan = AutoISFDeltaScan(data)
        guard let nowIndex = scan.nowIndex else { throw AutoISFError.noGlucoseValue }
        let values = scan.values
        let now = values[nowIndex] ?? .nan
        let nowDate = data[nowIndex].date

        let flatMinutes = AutoISFDeltaScan.cgmFlatMinutes(data, values: values, now: now, nowDate: nowDate)
        let (duraMinutes, duraAverage) = AutoISFDeltaScan.levelDuration(data, values: values, now: now, nowDate: nowDate)
        let slopes = AutoISFDeltaScan.slopes(data, values: values, nowDate: nowDate)

        var fit = AutoISFParabolaFit()
        if let fastGlucose, fastGlucose.count > 3 {
            fit.run(dates: fastGlucose.map(\.date), values: fastGlucose.map { $0.glucose ?? .nan })
        } else if data.count > 3 {
            fit.run(dates: data.map(\.date), values: values.map { $0 ?? .nan })
        }

        return AutoISFGlucoseStatus(
            basis: .readings,
            glucose: now,
            date: nowDate,
            delta: scan.delta,
            shortAvgDelta: scan.shortAvgDelta,
            longAvgDelta: scan.longAvgDelta,
            avgDelta: scan.avgDelta,
            cgmFlatMinutes: flatMinutes,
            duraISFMinutes: duraMinutes,
            duraISFAverage: duraAverage,
            slope05: slopes.0,
            slope15: slopes.1,
            slope40: slopes.2,
            rSquared: fit.corrMax,
            duraP: fit.duraP,
            deltaPl: fit.deltaPl,
            deltaPn: fit.deltaPn,
            bgAcceleration: fit.bgAcceleration,
            a0: fit.a0,
            a1: fit.a1,
            a2: fit.a2
        )
    }
}

/// The scan for the current reading and the deltas, and the other passes over the readings.
struct AutoISFDeltaScan {
    /// Each reading's value as the later passes read it.
    var values: [Double?]
    var nowIndex: Int?
    var delta = 0.0
    var shortAvgDelta = 0.0
    var longAvgDelta = 0.0
    var avgDelta = 0.0

    /// At most one pass over the readings.
    init(_ data: [Oref0.GlucoseReading]) {
        values = data.map(\.glucose)
        var now = 0.0
        var nowDate = 0.0
        var last: [Double] = []
        var short: [Double] = []
        var long: [Double] = []
        var all: [Double] = []
        for (index, item) in data.enumerated() {
            // autoisf.js: the reading's value is replaced by `glucose || sgv` for every reading the scan reaches
            let value = Self.isTruthy(item.glucose) ? item.glucose : item.sgv
            values[index] = value
            guard Self.isTruthy(value), let value else { continue }
            guard nowIndex != nil else {
                nowIndex = index
                now = value
                nowDate = item.date
                continue
            }
            // autoisf.js: a calibration ends the deltas, older readings included
            if item.isCalibration { break }
            guard value > 39 else { continue }
            guard item.date.isFinite, nowDate.isFinite else { continue }
            let minutesAgo = (nowDate - item.date) / 60000
            let change = now - value
            let averageDelta = change / minutesAgo * 5
            all.append(averageDelta)
            if 2.5 < minutesAgo, minutesAgo < 7.5 {
                last.append(averageDelta)
            }
            if 2.5 < minutesAgo, minutesAgo < 17.5 {
                short.append(averageDelta)
            }
            if 17.5 < minutesAgo, minutesAgo < 42.5 {
                long.append(averageDelta)
            } else if minutesAgo > 42.5 {
                break
            }
        }
        shortAvgDelta = Self.mean(short) ?? 0
        delta = Self.mean(last) ?? shortAvgDelta
        longAvgDelta = Self.mean(long) ?? 0
        avgDelta = all.first ?? 0
    }

    /// Whether a value counts: present, not 0, not NaN.
    static func isTruthy(_ value: Double?) -> Bool {
        guard let value else { return false }
        return value != 0 && !value.isNaN
    }

    /// Summed left to right from the first element; nil for none.
    static func mean(_ values: [Double]) -> Double? {
        guard let first = values.first else { return nil }
        return values.dropFirst().reduce(first, +) / Double(values.count)
    }

    /// Minutes back from the first reading while the readings stay within 2 mg/dL, without a gap over
    /// 11 minutes, within an hour. At most one pass.
    static func cgmFlatMinutes(_ data: [Oref0.GlucoseReading], values: [Double?], now: Double, nowDate: Double) -> Double {
        let newestDate = data[0].date
        var minBG = now
        var maxBG = now
        var oldDate = nowDate
        var minutes = 0.0
        for index in 1 ..< data.count {
            let thenDate = data[index].date
            let value = values[index] ?? .nan
            minBG = .propagatingMin(minBG, value)
            maxBG = .propagatingMax(maxBG, value)
            if maxBG - minBG > 2 || oldDate - thenDate > 660_000 || newestDate - thenDate > 3_600_000 {
                break
            }
            oldDate = thenDate
            minutes = (newestDate - oldDate) / 60000
        }
        return minutes
    }

    /// Whole minutes back while each reading stays within 5 % of the running average, without a step over
    /// 13 minutes; and that average. At most one pass.
    static func levelDuration(
        _ data: [Oref0.GlucoseReading],
        values: [Double?],
        now: Double,
        nowDate: Double
    ) -> (minutes: Double, average: Double) {
        var sum = now
        var average = now
        var minutes = 0.0
        for index in 1 ..< data.count {
            let thenDate = data[index].date
            if ((nowDate - thenDate) / 60000).roundHalfUpSigned - minutes > 13 {
                break
            }
            // autoisf.js: error codes count here and in the fit
            let value = values[index] ?? .nan
            sum += value
            let runningAverage = sum / Double(index + 1)
            guard value > 0.95 * runningAverage, value < 1.05 * runningAverage else { break }
            average = runningAverage
            minutes = ((nowDate - thenDate) / 60000).roundHalfUpSigned
        }
        return (minutes, average)
    }

    /// Linear regression slopes (mg/dL per 5 minutes) of the readings up to 7.5, 17.5 and 42.5 minutes back;
    /// 1.05, 1.15 and 1.4 where not reached. At most one pass.
    static func slopes(_ data: [Oref0.GlucoseReading], values: [Double?], nowDate: Double) -> (Double, Double, Double) {
        var slope05 = 1.05
        var slope15 = 1.15
        var slope40 = 1.4
        var sumBG = 0.0
        var sumT = 0.0
        var sumT2 = 0.0
        var sumXY = 0.0
        var level = 7.5
        for index in data.indices {
            let count = Double(index)
            let b = count * sumT2 == sumT * sumT ? 0 : (count * sumXY - sumT * sumBG) / (count * sumT2 - sumT * sumT)
            let minutes = (nowDate - data[index].date) / 60000
            if minutes > level, level == 7.5 {
                slope05 = 5 * -b
                level = 17.5
            }
            if minutes > level, level == 17.5 {
                slope15 = 5 * -b
                level = 42.5
            }
            if minutes > level, level == 42.5 {
                slope40 = 5 * -b
                break
            }
            let value = values[index] ?? .nan
            sumT += minutes
            sumT2 += minutes * minutes
            sumBG += value
            sumXY += value * minutes
        }
        return (slope05, slope15, slope40)
    }
}

/// The best parabola through the newest readings, fitted over ever more of them.
struct AutoISFParabolaFit {
    var corrMax = 0.0
    var duraP = 0.0
    var deltaPl = 0.0
    var deltaPn = 0.0
    var bgAcceleration = 0.0
    var a0 = 0.0
    var a1 = 0.0
    var a2 = 0.0

    /// Readings newest first, at most 47 minutes back, until a gap over 11 minutes. At most `dates.count`
    /// steps, each summing over the readings so far.
    mutating func run(dates: [Double], values: [Double]) {
        let count = dates.count
        // time in 5 minutes, glucose in 50 mg/dL
        let scaleTime = 300.0
        let scaleBG = 50.0
        var sy = 0.0
        var sx = 0.0
        var sx2 = 0.0
        var sx3 = 0.0
        var sx4 = 0.0
        var sxy = 0.0
        var sx2y = 0.0
        let time0 = dates[0]
        var tiLast = 0.0
        for index in 0 ..< count {
            let ti = (dates[index] - time0) / 1000 / scaleTime
            // autoisf.js: 47 minutes, not 47.5
            if -ti * scaleTime > 2820 {
                break
            }
            if ti < tiLast - 2.2 {
                // autoisf.js: the 10-minute term only matters for readings out of order
                if index < 3 || -ti * scaleTime < 600 {
                    duraP = -tiLast * scaleTime / 60
                    deltaPl = 0
                    deltaPn = 0
                    bgAcceleration = 0
                    corrMax = 0
                    a0 = 0
                    a1 = 0
                    a2 = 0
                }
                break
            }
            tiLast = ti
            let bg = values[index] / scaleBG
            // autoisf.js: powers by multiplication, the cube and fourth power from the square (not `pow`)
            let ti2 = ti * ti
            sx += ti
            sx2 += ti2
            sx3 += ti2 * ti
            sx4 += ti2 * ti2
            sy += bg
            sxy += ti * bg
            sx2y += ti2 * bg
            let n = Double(index + 1)
            var d = 0.0
            var da = 0.0
            var db = 0.0
            var dc = 0.0
            if index + 1 >= 4, -ti * scaleTime >= 600 {
                let m1 = sx2 * n - sx * sx
                let m2 = sx3 * n - sx * sx2
                let m3 = sx3 * sx - sx2 * sx2
                d = sx4 * m1 - sx3 * m2 + sx2 * m3
                da = sx2y * m1 - sxy * m2 + sy * m3
                db = sx4 * (sxy * n - sy * sx) - sx3 * (sx2y * n - sy * sx2) + sx2 * (sx2y * sx - sxy * sx2)
                dc = sx4 * (sx2 * sy - sx * sxy) - sx3 * (sx3 * sy - sx * sx2y) + sx2 * (sx3 * sxy - sx2 * sx2y)
            }
            // NaN passes as well
            guard d != 0 else { continue }
            let a = da / d
            let b = db / d
            let c = dc / d
            let yMean = sy / n
            var squares = 0.0
            var residualSquares = 0.0
            for previous in 0 ... index {
                let scaled = values[previous] / scaleBG
                let spread = scaled - yMean
                squares += spread * spread
                let deltaT = (dates[previous] - time0) / 1000 / scaleTime
                let fitted = a * (deltaT * deltaT) + b * deltaT + c
                let residual = scaled - fitted
                residualSquares += residual * residual
            }
            var rSquared = 0.64
            if squares != 0 {
                rSquared = 1 - residualSquares / squares
            }
            if index + 1 > 3, rSquared >= corrMax {
                corrMax = rSquared
                duraP = -ti * scaleTime / 60
                deltaPl = -scaleBG * (a - b)
                deltaPn = scaleBG * (a + b)
                bgAcceleration = 2 * a * scaleBG
                a0 = c * scaleBG
                a1 = b * scaleBG
                a2 = a * scaleBG
            }
        }
    }
}
