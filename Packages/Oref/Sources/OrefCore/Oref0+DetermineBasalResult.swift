import Foundation

public extension Oref0 {
    /// The predicted glucose curves, mg/dL every 5 minutes from now, whole numbers within 39–401 (NaN kept).
    struct DetermineBasalPredictions: Equatable, Sendable {
        public var iob: [Double]
        public var zt: [Double]
        /// nil when not given.
        public var cob: [Double]?
        public var uam: [Double]?

        public init(iob: [Double], zt: [Double], cob: [Double]? = nil, uam: [Double]? = nil) {
            self.iob = iob
            self.zt = zt
            self.cob = cob
            self.uam = uam
        }
    }

    /// The dosing decision's answer, key for key: nil where the answer has no such key. A number that is not
    /// finite is kept (the answer's JSON writes it as null).
    struct DetermineBasalResult: Equatable, Sendable {
        /// "absolute".
        public var temp: String?
        public var bg: Double?
        /// The rounded delta as text: "+3", "-2", "0".
        public var tick: String?
        public var eventualBG: Double?
        public var insulinReq: Double?
        public var reservoir: Double?
        /// Milliseconds since 1970: the clock's.
        public var deliverAt: Double?
        public var sensitivityRatio: Double?
        public var predBGs: DetermineBasalPredictions?
        public var cob: Double?
        public var iob: Double?
        /// mmol/L for mmol/L users: `bgi`, `deviation`, `isf`, `targetBG`.
        public var bgi: Double?
        public var deviation: Double?
        public var isf: Double?
        public var cr: Double?
        public var targetBG: Double?
        /// nil only in an error answer.
        public var reason: String?
        public var carbsReq: Double?
        /// The microbolus, U.
        public var units: Double?
        /// The temp basal to set: U/h and minutes.
        public var rate: Double?
        public var duration: Double?
        /// An answer without a reason: the decision could not be made.
        public var error: String?
        /// Every line written to the log, when the inputs ask for it.
        public var log: [String]?

        public init(
            temp: String? = nil,
            bg: Double? = nil,
            tick: String? = nil,
            eventualBG: Double? = nil,
            insulinReq: Double? = nil,
            reservoir: Double? = nil,
            deliverAt: Double? = nil,
            sensitivityRatio: Double? = nil,
            predBGs: DetermineBasalPredictions? = nil,
            cob: Double? = nil,
            iob: Double? = nil,
            bgi: Double? = nil,
            deviation: Double? = nil,
            isf: Double? = nil,
            cr: Double? = nil,
            targetBG: Double? = nil,
            reason: String? = nil,
            carbsReq: Double? = nil,
            units: Double? = nil,
            rate: Double? = nil,
            duration: Double? = nil,
            error: String? = nil,
            log: [String]? = nil
        ) {
            self.temp = temp
            self.bg = bg
            self.tick = tick
            self.eventualBG = eventualBG
            self.insulinReq = insulinReq
            self.reservoir = reservoir
            self.deliverAt = deliverAt
            self.sensitivityRatio = sensitivityRatio
            self.predBGs = predBGs
            self.cob = cob
            self.iob = iob
            self.bgi = bgi
            self.deviation = deviation
            self.isf = isf
            self.cr = cr
            self.targetBG = targetBG
            self.reason = reason
            self.carbsReq = carbsReq
            self.units = units
            self.rate = rate
            self.duration = duration
            self.error = error
            self.log = log
        }
    }
}
