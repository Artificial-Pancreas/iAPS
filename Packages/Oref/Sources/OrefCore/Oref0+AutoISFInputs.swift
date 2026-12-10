import Foundation

public extension Oref0 {
    /// The Auto ISF settings the stage reads, an override's already in place.
    struct AutoISFSettings: Equatable, Sendable {
        /// Whether the parabola fit's acceleration adapts the ISF.
        public var enableBGacceleration: Bool
        /// Weights of the acceleration: away from the target, towards it.
        public var bgAccelISFweight: Double
        public var bgBrakeISFweight: Double
        /// Weights of the glucose level's adaptation: above 10 mg/dL over the target, at or below.
        public var higherISFrangeWeight: Double
        public var lowerISFrangeWeight: Double
        /// Weight of the rise after a meal.
        public var postMealISFweight: Double
        /// The adaptation per hour at a level above the target.
        public var autoISFhourlyChange: Double
        /// The ratio is held at least at `autoisfMin`, else at most at `autoisfMax`.
        public var autoisfMin: Double
        public var autoisfMax: Double
        /// mg/dL above the target over which the SMB delivery ratio goes from the lower to the higher of
        /// `smbDeliveryRatioMin` and `smbDeliveryRatioMax`; under 10: mmol/L; 0: the profile's fixed ratio.
        public var smbDeliveryRatioBGrange: Double
        public var smbDeliveryRatioMin: Double
        public var smbDeliveryRatioMax: Double
        /// Percent of max IOB at which SMBs stop; 100 or more: no limit.
        public var iobThresholdPercent: Double
        /// nil when B30 is off.
        public var b30: B30Settings?

        public init(
            enableBGacceleration: Bool,
            bgAccelISFweight: Double,
            bgBrakeISFweight: Double,
            higherISFrangeWeight: Double,
            lowerISFrangeWeight: Double,
            postMealISFweight: Double,
            autoISFhourlyChange: Double,
            autoisfMin: Double,
            autoisfMax: Double,
            smbDeliveryRatioBGrange: Double,
            smbDeliveryRatioMin: Double,
            smbDeliveryRatioMax: Double,
            iobThresholdPercent: Double,
            b30: B30Settings?
        ) {
            self.enableBGacceleration = enableBGacceleration
            self.bgAccelISFweight = bgAccelISFweight
            self.bgBrakeISFweight = bgBrakeISFweight
            self.higherISFrangeWeight = higherISFrangeWeight
            self.lowerISFrangeWeight = lowerISFrangeWeight
            self.postMealISFweight = postMealISFweight
            self.autoISFhourlyChange = autoISFhourlyChange
            self.autoisfMin = autoisfMin
            self.autoisfMax = autoisfMax
            self.smbDeliveryRatioBGrange = smbDeliveryRatioBGrange
            self.smbDeliveryRatioMin = smbDeliveryRatioMin
            self.smbDeliveryRatioMax = smbDeliveryRatioMax
            self.iobThresholdPercent = iobThresholdPercent
            self.b30 = b30
        }
    }

    /// B30: a high temp basal after a manual bolus with a low target.
    struct B30Settings: Equatable, Sendable {
        /// B30 runs only with the loop closed.
        public var closedLoop: Bool
        /// mg/dL: a temp target or override target below it starts B30.
        public var targetLevel: Double
        /// Minutes after the bolus.
        public var duration: Double
        /// U: the smallest bolus that starts B30.
        public var startBolus: Double
        /// The current basal is multiplied by it.
        public var factor: Double
        /// SMBs are off while the delta is at most `upperDelta` and glucose below `upperLimit`.
        public var upperDelta: Double
        public var upperLimit: Double

        public init(
            closedLoop: Bool,
            targetLevel: Double,
            duration: Double,
            startBolus: Double,
            factor: Double,
            upperDelta: Double,
            upperLimit: Double
        ) {
            self.closedLoop = closedLoop
            self.targetLevel = targetLevel
            self.duration = duration
            self.startBolus = startBolus
            self.factor = factor
            self.upperDelta = upperDelta
            self.upperLimit = upperLimit
        }
    }

    /// The bolus B30 starts from.
    struct ManualBolus: Equatable, Sendable {
        /// Counts in the whole milliseconds of its JSON text.
        public var date: Date
        /// U; nil for none.
        public var amount: Double?

        public init(date: Date, amount: Double?) {
            self.date = date
            self.amount = amount
        }
    }

    /// Everything the Auto ISF stage reads.
    struct AutoISFInputs: Equatable, Sendable {
        public var settings: AutoISFSettings
        /// mg/dL per U.
        public var sens: Double
        /// mg/dL: the target (a temp target's when one is set).
        public var minBG: Double
        public var temptargetSet: Bool
        /// mg/dL; nil without an override in use. Above 6 it is the target of the ratio and of the SMB delivery
        /// ratio, whether a temp target is set or not.
        public var overrideTarget: Double?
        /// Whether an exercise setting is on: a temp target (or override target) of 118 mg/dL or more then
        /// turns the stage off.
        public var exerciseSetting: Bool
        /// U/h.
        public var currentBasal: Double
        public var maxBasal: Double
        /// U: the preference.
        public var maxIOB: Double
        /// The profile's SMB delivery ratio, used without a range.
        public var fixedSMBDeliveryRatio: Double
        /// The SMB and UAM minutes in effect (an override's with its advanced settings).
        public var maxSMBBasalMinutes: Double
        public var maxUAMSMBBasalMinutes: Double
        /// Whether the messages show mmol/L.
        public var mmolOut: Bool
        /// Newest first, in their order.
        public var glucose: [GlucoseReading]
        /// 1-minute readings, newest first: only the parabola fit reads them, when there are more than 3.
        public var fastGlucose: [GlucoseReading]?
        /// U: the first IOB entry's; nil without entries.
        public var currentIOB: Double?
        /// nil without autosens: an error once the ratio is worked out.
        public var autosensRatio: Double?
        /// The first manual bolus of the history at or before the clock, in the history's order.
        public var manualBolus: ManualBolus?
        /// Counts in the whole milliseconds of its JSON text.
        public var clock: Date

        public init(
            settings: AutoISFSettings,
            sens: Double,
            minBG: Double,
            temptargetSet: Bool,
            overrideTarget: Double?,
            exerciseSetting: Bool,
            currentBasal: Double,
            maxBasal: Double,
            maxIOB: Double,
            fixedSMBDeliveryRatio: Double,
            maxSMBBasalMinutes: Double,
            maxUAMSMBBasalMinutes: Double,
            mmolOut: Bool,
            glucose: [GlucoseReading],
            fastGlucose: [GlucoseReading]?,
            currentIOB: Double?,
            autosensRatio: Double?,
            manualBolus: ManualBolus?,
            clock: Date
        ) {
            self.settings = settings
            self.sens = sens
            self.minBG = minBG
            self.temptargetSet = temptargetSet
            self.overrideTarget = overrideTarget
            self.exerciseSetting = exerciseSetting
            self.currentBasal = currentBasal
            self.maxBasal = maxBasal
            self.maxIOB = maxIOB
            self.fixedSMBDeliveryRatio = fixedSMBDeliveryRatio
            self.maxSMBBasalMinutes = maxSMBBasalMinutes
            self.maxUAMSMBBasalMinutes = maxUAMSMBBasalMinutes
            self.mmolOut = mmolOut
            self.glucose = glucose
            self.fastGlucose = fastGlucose
            self.currentIOB = currentIOB
            self.autosensRatio = autosensRatio
            self.manualBolus = manualBolus
            self.clock = clock
        }
    }

    /// The glucose status of the Auto ISF stage, unrounded: the readings' trend, how long glucose stayed at a
    /// level, and the best parabola through the last minutes.
    struct AutoISFGlucoseStatus: Equatable, Sendable {
        public enum Basis: Equatable, Sendable {
            /// all zeros
            case noReadings
            /// the reading's value as glucose and average, the rest zeros
            case oneReading
            case readings
        }

        public var basis: Basis
        /// mg/dL: the newest reading with a value.
        public var glucose: Double
        /// Milliseconds since 1970 of that reading.
        public var date: Double
        /// mg/dL per 5 minutes: of the readings 2.5–7.5 minutes before it (else `shortAvgDelta`), 2.5–17.5,
        /// 17.5–42.5, and of the first reading looked at.
        public var delta: Double
        public var shortAvgDelta: Double
        public var longAvgDelta: Double
        public var avgDelta: Double
        /// Minutes the readings stayed within 2 mg/dL.
        public var cgmFlatMinutes: Double
        /// Minutes glucose stayed within 5 % of its average, and that average.
        public var duraISFMinutes: Double
        public var duraISFAverage: Double
        /// Linear slopes up to 7.5, 17.5 and 42.5 minutes back.
        public var slope05: Double
        public var slope15: Double
        public var slope40: Double
        /// The best parabola: its correlation, minutes covered, 5-minute deltas back and ahead, acceleration
        /// and coefficients (`a0 + a1·t + a2·t²`, t in 5 minutes).
        public var rSquared: Double
        public var duraP: Double
        public var deltaPl: Double
        public var deltaPn: Double
        public var bgAcceleration: Double
        public var a0: Double
        public var a1: Double
        public var a2: Double

        public init(
            basis: Basis,
            glucose: Double,
            date: Double,
            delta: Double,
            shortAvgDelta: Double,
            longAvgDelta: Double,
            avgDelta: Double,
            cgmFlatMinutes: Double,
            duraISFMinutes: Double,
            duraISFAverage: Double,
            slope05: Double,
            slope15: Double,
            slope40: Double,
            rSquared: Double,
            duraP: Double,
            deltaPl: Double,
            deltaPn: Double,
            bgAcceleration: Double,
            a0: Double,
            a1: Double,
            a2: Double
        ) {
            self.basis = basis
            self.glucose = glucose
            self.date = date
            self.delta = delta
            self.shortAvgDelta = shortAvgDelta
            self.longAvgDelta = longAvgDelta
            self.avgDelta = avgDelta
            self.cgmFlatMinutes = cgmFlatMinutes
            self.duraISFMinutes = duraISFMinutes
            self.duraISFAverage = duraISFAverage
            self.slope05 = slope05
            self.slope15 = slope15
            self.slope40 = slope40
            self.rSquared = rSquared
            self.duraP = duraP
            self.deltaPl = deltaPl
            self.deltaPn = deltaPn
            self.bgAcceleration = bgAcceleration
            self.a0 = a0
            self.a1 = a1
            self.a2 = a2
        }

        /// No readings: every number 0.
        public static let empty = AutoISFGlucoseStatus(
            basis: .noReadings, glucose: 0, date: 0, delta: 0, shortAvgDelta: 0, longAvgDelta: 0, avgDelta: 0,
            cgmFlatMinutes: 0, duraISFMinutes: 0, duraISFAverage: 0, slope05: 0, slope15: 0, slope40: 0, rSquared: 0,
            duraP: 0, deltaPl: 0, deltaPn: 0, bgAcceleration: 0, a0: 0, a1: 0, a2: 0
        )

        /// As the stage reads it: worked out from readings, every number but `bgAcceleration` to 4 decimals.
        public var rounded: AutoISFGlucoseStatus {
            guard basis == .readings else { return self }
            func round4(_ value: Double) -> Double {
                (value * 10000).roundHalfUpSigned / 10000
            }
            var status = self
            status.glucose = round4(glucose)
            status.delta = round4(delta)
            status.shortAvgDelta = round4(shortAvgDelta)
            status.longAvgDelta = round4(longAvgDelta)
            status.avgDelta = round4(avgDelta)
            status.cgmFlatMinutes = round4(cgmFlatMinutes)
            status.duraISFMinutes = round4(duraISFMinutes)
            status.duraISFAverage = round4(duraISFAverage)
            status.slope05 = round4(slope05)
            status.slope15 = round4(slope15)
            status.slope40 = round4(slope40)
            status.duraP = round4(duraP)
            status.deltaPl = round4(deltaPl)
            status.deltaPn = round4(deltaPn)
            status.rSquared = round4(rSquared)
            status.a0 = round4(a0)
            status.a1 = round4(a1)
            status.a2 = round4(a2)
            return status
        }
    }

    /// A decision of the stage, as its log shows it.
    enum AutoISFDecision: Equatable, Sendable, CaseIterable {
        case started
        case accelerationOff
        case fitPredictsMax
        case fitPredictsMin
        case fitSawMax
        case fitSawMin
        case brake
        case accelerationBypassed
        case accelerationApplied
        case lowBGLifted
        case lowBGMinimal
        case highBG
        case postMealLow
        case postMealNoRise
        case postMealApplied
        case duraShort
        case duraBelowTarget
        case duraApplied
        case weakened
        case limitedByMin
        case limitedByMax
        case notModified
        case smbRatioMinimum
        case smbRatioMaximum
        case smbRatioInterpolated
        case b30
        case smbsOffByThreshold
        case smbMinutesLimited
        case uamMinutesLimited
        case iobMissing
        case ended
    }

    /// What a full run of the stage gives.
    struct AutoISFRun: Equatable, Sendable {
        /// The ISF ratio, 2 decimals: 1 when nothing adapts it, else within the limits.
        public var ratio: Double
        /// The parts, unrounded: acceleration, glucose level, after a meal, duration at a level.
        public var acce: Double
        public var bg: Double
        public var pp: Double
        public var dura: Double
        /// The ratio before rounding, within the limits; nil when nothing adapts it.
        public var final: Double?
        /// The ISF as shown: mg/dL whole, or mmol/L to 1 decimal.
        public var oldISF: Double
        /// 2 decimals.
        public var smbDeliveryRatio: Double
        public var microbolusAllowed: Bool
        /// U/h, at most max basal (NaN for a rate that is not a number); nil when B30 does not run.
        public var b30Rate: Double?
        /// Whole minutes, where the IOB threshold limits them.
        public var maxSMBBasalMinutes: Double?
        public var maxUAMSMBBasalMinutes: Double?
        /// Unrounded.
        public var glucoseStatus: AutoISFGlucoseStatus
        /// Shown to the user: joined with ". " and ended with ".".
        public var messages: [String]
        /// Shown to the user: joined with ", ".
        public var reasons: [String]
        /// In the order taken.
        public var decisions: [AutoISFDecision]

        public init(
            ratio: Double,
            acce: Double,
            bg: Double,
            pp: Double,
            dura: Double,
            final: Double?,
            oldISF: Double,
            smbDeliveryRatio: Double,
            microbolusAllowed: Bool,
            b30Rate: Double?,
            maxSMBBasalMinutes: Double?,
            maxUAMSMBBasalMinutes: Double?,
            glucoseStatus: AutoISFGlucoseStatus,
            messages: [String],
            reasons: [String],
            decisions: [AutoISFDecision]
        ) {
            self.ratio = ratio
            self.acce = acce
            self.bg = bg
            self.pp = pp
            self.dura = dura
            self.final = final
            self.oldISF = oldISF
            self.smbDeliveryRatio = smbDeliveryRatio
            self.microbolusAllowed = microbolusAllowed
            self.b30Rate = b30Rate
            self.maxSMBBasalMinutes = maxSMBBasalMinutes
            self.maxUAMSMBBasalMinutes = maxUAMSMBBasalMinutes
            self.glucoseStatus = glucoseStatus
            self.messages = messages
            self.reasons = reasons
            self.decisions = decisions
        }
    }

    /// What the stage gives.
    enum AutoISFResult: Equatable, Sendable {
        /// An exercise setting with a high temp target or override target: no ratio, SMBs allowed.
        case disabledByExercise(AutoISFGlucoseStatus)
        case ran(AutoISFRun)
    }
}

/// Why the Auto ISF stage has no answer.
public enum AutoISFError: Error, Equatable, Sendable {
    /// Of two readings or more, none has a value.
    case noGlucoseValue
    /// There is no autosens ratio.
    case missingAutosens
}
