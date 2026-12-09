import Foundation

public extension Oref0 {
    /// A CGM record as the dosing decision's glucose status reads it.
    struct CGMReading: Equatable, Sendable {
        /// Milliseconds since 1970.
        public var date: Double
        /// mg/dL; `sgv` stands in for a value that is missing or 0.
        public var glucose: Double?
        public var sgv: Double?
        /// A calibration (`type` `cal`) ends the scan of older readings.
        public var isCalibration: Bool
        public var noise: Double?

        public init(date: Double, glucose: Double?, sgv: Double?, isCalibration: Bool = false, noise: Double? = nil) {
            self.date = date
            self.glucose = glucose
            self.sgv = sgv
            self.isCalibration = isCalibration
            self.noise = noise
        }
    }

    /// The newest glucose and its changes, mg/dL per 5 minutes, each to 2 decimals.
    struct GlucoseStatus: Equatable, Sendable {
        public var glucose: Double
        public var delta: Double
        public var shortAvgDelta: Double
        public var longAvgDelta: Double
        /// The newest reading's, whole; NaN without one.
        public var noise: Double
        /// Milliseconds since 1970.
        public var date: Double

        public init(glucose: Double, delta: Double, shortAvgDelta: Double, longAvgDelta: Double, noise: Double, date: Double) {
            self.glucose = glucose
            self.delta = delta
            self.shortAvgDelta = shortAvgDelta
            self.longAvgDelta = longAvgDelta
            self.noise = noise
            self.date = date
        }
    }

    /// The glucose status of readings newest first (oref0 `glucose-get-last`): readings without a value (or 0)
    /// are dropped; from the newest, older readings of more than 39 mg/dL are read until a calibration or one
    /// over 42.5 minutes older. Each one's change per 5 minutes falls into the windows of 2.5–7.5 minutes
    /// (`delta`; when empty, the short average), 2.5–17.5 (`shortAvgDelta`) and 17.5–42.5 (`longAvgDelta`).
    ///
    /// Throws `DetermineBasalError.noGlucose` when no reading has a value.
    static func glucoseStatus(_ readings: [CGMReading], log: inout [String]?) throws -> GlucoseStatus {
        let valued = readings.compactMap { reading -> (reading: CGMReading, value: Double)? in
            if let glucose = reading.glucose, glucose.isTruthy { return (reading, glucose) }
            if let sgv = reading.sgv, sgv.isTruthy { return (reading, sgv) }
            return nil
        }
        guard let now = valued.first else { throw DetermineBasalError.noGlucose }
        let nowDate = now.reading.date
        var lastDeltas: [Double] = []
        var shortDeltas: [Double] = []
        var longDeltas: [Double] = []
        // bounded by the number of readings
        for (then, value) in valued.dropFirst() {
            if then.isCalibration { break }
            guard value > 39 else { continue }
            guard then.date.isFinite, nowDate.isFinite else {
                log?.append("Error: date field not found: cannot calculate avgdelta")
                continue
            }
            let minutesAgo = (nowDate - then.date) / 60000
            let avgDelta = (now.value - value) / minutesAgo * 5
            if minutesAgo > 2.5, minutesAgo < 7.5 {
                lastDeltas.append(avgDelta)
            }
            if minutesAgo > 2.5, minutesAgo < 17.5 {
                shortDeltas.append(avgDelta)
            }
            if minutesAgo > 17.5, minutesAgo < 42.5 {
                longDeltas.append(avgDelta)
            } else if minutesAgo > 42.5 {
                break
            }
        }
        func average(_ values: [Double]) -> Double {
            values.dropFirst().reduce(values[0], +) / Double(values.count)
        }
        let shortAvgDelta = shortDeltas.isEmpty ? 0 : average(shortDeltas)
        let lastDelta = lastDeltas.isEmpty ? shortAvgDelta : average(lastDeltas)
        let longAvgDelta = longDeltas.isEmpty ? 0 : average(longDeltas)
        return GlucoseStatus(
            glucose: (100 * now.value).roundHalfUpSigned / 100,
            delta: (100 * lastDelta).roundHalfUpSigned / 100,
            shortAvgDelta: (100 * shortAvgDelta).roundHalfUpSigned / 100,
            longAvgDelta: (100 * longAvgDelta).roundHalfUpSigned / 100,
            noise: now.reading.noise.map(\.roundHalfUpSigned) ?? .nan,
            date: nowDate
        )
    }
}

/// Why the dosing decision has no answer.
public enum DetermineBasalError: Error, Equatable, Sendable {
    /// No reading has a value.
    case noGlucose
}

extension Double {
    /// Not 0 and not NaN.
    var isTruthy: Bool {
        self != 0 && !isNaN
    }
}
