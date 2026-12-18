import Foundation

public extension Oref0 {
    /// The profile settings the dosing decision reads, after what runs before it has changed them.
    struct DetermineBasalProfile: Equatable, Sendable {
        /// U/h, unrounded.
        public var currentBasal: Double
        /// mg/dL per U.
        public var sens: Double
        /// g per U.
        public var carbRatio: Double
        /// mg/dL.
        public var minBG: Double
        public var maxBG: Double
        public var temptargetSet: Bool
        /// U.
        public var maxIOB: Double
        /// U/h.
        public var maxBasal: Double
        public var maxDailyBasal: Double
        /// NaN stands for 3 and 4.
        public var maxDailySafetyMultiplier: Double
        public var currentBasalSafetyMultiplier: Double
        public var autosensMax: Double
        public var highTemptargetRaisesSensitivity: Bool
        public var lowTemptargetLowersSensitivity: Bool
        public var exerciseMode: Bool
        /// mg/dL; 0 stands for 160.
        public var halfBasalExerciseTarget: Double
        public var sensitivityRaisesTarget: Bool
        public var resistanceLowersTarget: Bool
        public var noisyCGMTargetMultiplier: Double
        /// mg/dL; 0 stands for 65.
        public var thresholdSetting: Double
        public var skipNeutralTemps: Bool
        public var enableUAM: Bool
        public var enableSMBAlways: Bool
        public var enableSMBWithCOB: Bool
        public var enableSMBAfterCarbs: Bool
        public var enableSMBWithTemptarget: Bool
        public var enableSMBHighBG: Bool
        /// mg/dL.
        public var enableSMBHighBGTarget: Double
        public var allowSMBWithHighTemptarget: Bool
        public var maxSMBBasalMinutes: Double
        /// 0 stands for 30.
        public var maxUAMSMBBasalMinutes: Double
        /// Minutes; 0 stands for 3.
        public var smbInterval: Double
        /// U; 0 stands for 0.1.
        public var bolusIncrement: Double
        /// 0 stands for 0.5.
        public var smbDeliveryRatio: Double
        public var maxDeltaBGThreshold: Double
        public var carbsReqThreshold: Double
        /// g; 0 stands for 90.
        public var remainingCarbsCap: Double
        /// 0 stands for 1.
        public var remainingCarbsFraction: Double
        /// Whether glucose values in the reason are mmol/L.
        public var mmolOut: Bool
        /// The pump model: one ending in 54 or 23 rounds basals under 1 U/h to 0.025 U/h.
        public var model: String?

        public init(
            currentBasal: Double,
            sens: Double,
            carbRatio: Double,
            minBG: Double,
            maxBG: Double,
            temptargetSet: Bool,
            maxIOB: Double,
            maxBasal: Double,
            maxDailyBasal: Double,
            maxDailySafetyMultiplier: Double,
            currentBasalSafetyMultiplier: Double,
            autosensMax: Double,
            highTemptargetRaisesSensitivity: Bool,
            lowTemptargetLowersSensitivity: Bool,
            exerciseMode: Bool,
            halfBasalExerciseTarget: Double,
            sensitivityRaisesTarget: Bool,
            resistanceLowersTarget: Bool,
            noisyCGMTargetMultiplier: Double,
            thresholdSetting: Double,
            skipNeutralTemps: Bool,
            enableUAM: Bool,
            enableSMBAlways: Bool,
            enableSMBWithCOB: Bool,
            enableSMBAfterCarbs: Bool,
            enableSMBWithTemptarget: Bool,
            enableSMBHighBG: Bool,
            enableSMBHighBGTarget: Double,
            allowSMBWithHighTemptarget: Bool,
            maxSMBBasalMinutes: Double,
            maxUAMSMBBasalMinutes: Double,
            smbInterval: Double,
            bolusIncrement: Double,
            smbDeliveryRatio: Double,
            maxDeltaBGThreshold: Double,
            carbsReqThreshold: Double,
            remainingCarbsCap: Double,
            remainingCarbsFraction: Double,
            mmolOut: Bool,
            model: String?
        ) {
            self.currentBasal = currentBasal
            self.sens = sens
            self.carbRatio = carbRatio
            self.minBG = minBG
            self.maxBG = maxBG
            self.temptargetSet = temptargetSet
            self.maxIOB = maxIOB
            self.maxBasal = maxBasal
            self.maxDailyBasal = maxDailyBasal
            self.maxDailySafetyMultiplier = maxDailySafetyMultiplier
            self.currentBasalSafetyMultiplier = currentBasalSafetyMultiplier
            self.autosensMax = autosensMax
            self.highTemptargetRaisesSensitivity = highTemptargetRaisesSensitivity
            self.lowTemptargetLowersSensitivity = lowTemptargetLowersSensitivity
            self.exerciseMode = exerciseMode
            self.halfBasalExerciseTarget = halfBasalExerciseTarget
            self.sensitivityRaisesTarget = sensitivityRaisesTarget
            self.resistanceLowersTarget = resistanceLowersTarget
            self.noisyCGMTargetMultiplier = noisyCGMTargetMultiplier
            self.thresholdSetting = thresholdSetting
            self.skipNeutralTemps = skipNeutralTemps
            self.enableUAM = enableUAM
            self.enableSMBAlways = enableSMBAlways
            self.enableSMBWithCOB = enableSMBWithCOB
            self.enableSMBAfterCarbs = enableSMBAfterCarbs
            self.enableSMBWithTemptarget = enableSMBWithTemptarget
            self.enableSMBHighBG = enableSMBHighBG
            self.enableSMBHighBGTarget = enableSMBHighBGTarget
            self.allowSMBWithHighTemptarget = allowSMBWithHighTemptarget
            self.maxSMBBasalMinutes = maxSMBBasalMinutes
            self.maxUAMSMBBasalMinutes = maxUAMSMBBasalMinutes
            self.smbInterval = smbInterval
            self.bolusIncrement = bolusIncrement
            self.smbDeliveryRatio = smbDeliveryRatio
            self.maxDeltaBGThreshold = maxDeltaBGThreshold
            self.carbsReqThreshold = carbsReqThreshold
            self.remainingCarbsCap = remainingCarbsCap
            self.remainingCarbsFraction = remainingCarbsFraction
            self.mmolOut = mmolOut
            self.model = model
        }
    }

    /// The temp basal the pump runs; rate and duration 0 for none.
    struct CurrentTemp: Equatable, Sendable {
        /// U/h.
        public var rate: Double
        /// Whole minutes left.
        public var duration: Double

        public init(rate: Double, duration: Double) {
            self.rate = rate
            self.duration = duration
        }
    }

    /// One 5-minute tick of the IOB stage's answer.
    struct DetermineBasalIOB: Equatable, Sendable {
        /// U.
        public var iob: Double
        /// U per minute.
        public var activity: Double
        /// The activity with a zero temp from now on; nil ends the predictions at this tick.
        public var zeroTempActivity: Double?

        public init(iob: Double, activity: Double, zeroTempActivity: Double?) {
            self.iob = iob
            self.activity = activity
            self.zeroTempActivity = zeroTempActivity
        }
    }

    /// The newest temp basal of the pump history, as the IOB stage reports it.
    struct DetermineBasalLastTemp: Equatable, Sendable {
        /// U/h; nil when there is none.
        public var rate: Double?
        /// Milliseconds since 1970 (0 when there is none).
        public var date: Double
        /// Minutes; nil when there is none.
        public var duration: Double?

        public init(rate: Double?, date: Double, duration: Double?) {
            self.rate = rate
            self.date = date
            self.duration = duration
        }
    }

    /// What the meal stage gives.
    struct DetermineBasalMeal: Equatable, Sendable {
        /// g within the carb window.
        public var carbs: Double
        /// g on board.
        public var mealCOB: Double
        public var slopeFromMaxDeviation: Double
        public var slopeFromMinDeviation: Double
        /// Milliseconds since 1970; nil when missing.
        public var lastCarbTime: Double?
        public var bwFound: Bool
        public var bwCarbs: Double

        public init(
            carbs: Double,
            mealCOB: Double,
            slopeFromMaxDeviation: Double,
            slopeFromMinDeviation: Double,
            lastCarbTime: Double?,
            bwFound: Bool,
            bwCarbs: Double
        ) {
            self.carbs = carbs
            self.mealCOB = mealCOB
            self.slopeFromMaxDeviation = slopeFromMaxDeviation
            self.slopeFromMinDeviation = slopeFromMinDeviation
            self.lastCarbTime = lastCarbTime
            self.bwFound = bwFound
            self.bwCarbs = bwCarbs
        }
    }

    /// Everything the dosing decision reads.
    struct DetermineBasalInputs: Equatable, Sendable {
        public var glucoseStatus: GlucoseStatus
        public var currentTemp: CurrentTemp
        /// 5 minutes apart from the clock; the first is now.
        public var iob: [DetermineBasalIOB]
        /// U, milliseconds since 1970: the first IOB entry's; nil when missing.
        public var lastBolusTime: Double?
        /// The first IOB entry's; nil when missing.
        public var lastTemp: DetermineBasalLastTemp?
        public var profile: DetermineBasalProfile
        /// nil without autosens.
        public var autosensRatio: Double?
        public var meal: DetermineBasalMeal
        public var microBolusAllowed: Bool
        /// U: passed through.
        public var reservoir: Double
        /// Its milliseconds are those of the JSON date text; its minute of the hour is read in its time zone.
        public var clock: LocalClock
        /// Whether the result keeps the log lines.
        public var recordsLog: Bool

        public init(
            glucoseStatus: GlucoseStatus,
            currentTemp: CurrentTemp,
            iob: [DetermineBasalIOB],
            lastBolusTime: Double?,
            lastTemp: DetermineBasalLastTemp?,
            profile: DetermineBasalProfile,
            autosensRatio: Double?,
            meal: DetermineBasalMeal,
            microBolusAllowed: Bool,
            reservoir: Double,
            clock: LocalClock,
            recordsLog: Bool = false
        ) {
            self.glucoseStatus = glucoseStatus
            self.currentTemp = currentTemp
            self.iob = iob
            self.lastBolusTime = lastBolusTime
            self.lastTemp = lastTemp
            self.profile = profile
            self.autosensRatio = autosensRatio
            self.meal = meal
            self.microBolusAllowed = microBolusAllowed
            self.reservoir = reservoir
            self.clock = clock
            self.recordsLog = recordsLog
        }
    }
}
