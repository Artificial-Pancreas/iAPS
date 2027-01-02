import BoostIAPS
import SwiftUI

/// The explanation shown on tapping a row of the Boost screen. Facts follow the vendored engine and our adapter.
enum BoostInfoTopic {
    case enable
    case logOnly
    case tierEngine
    case boostBolus
    case boostMaxIOB
    case insulinReqPct
    case boostScale
    case percentScaleToggle
    case percentScale
    case applyOverridePercent
    case normalTarget
    case cumulativeCap
    case allowHighTempTarget
    case night
    case nightWindow
    case nightMode
    case nightModeOffset
    case nightModeOffWithCob
    case nightModeOffWithLowTempTarget
    case activity
    case useSteps
    case stepCounter
    case activeAndInactive
    case activitySteps
    case activityPct
    case inactivity
    case inactivitySteps
    case inactivityPct
    case sleep
    case sleepIn
    case sleepInSteps
    case nightModeAutoBySleep
    case preSleepLead
    case sleepHysteresis
    case postExercise
    case postExerciseWindow
    case postExerciseScale
    case postExerciseMinimum
    case postExerciseTarget
    case mealEngine
    case aggression
    case hypoCaution
    case sensitivity
    case confirmedCap
    case committedCap
    case primerCap
    case primerAs
    case fastCarbConfirm
    case aggressiveEarlyConfirm
    case confirmTranche
    case trancheFraction
    case trancheThreshold
    case lowGate
    case composedFloor
    case velocityBudgetFloor
    case preMealTarget
    case preMealTargetValue
    case preMealLead
    case deriveWindow
    case derive
    case schedule
    case scheduleTime
    case applyAutomatically
    case automaticChanges
    case pendingProposal
    case lastDecision
    case modelLog

    var header: String {
        switch self {
        case .enable: return "Enable Boost"
        case .logOnly: return "Log only"
        case .tierEngine: return "Standard dose sizing (no meal confirmed)"
        case .boostBolus: return "Standard dose cap"
        case .boostMaxIOB: return "Boost max IOB"
        case .insulinReqPct: return "Standard dose insulin required"
        case .boostScale: return "Standard dose scale"
        case .percentScale,
             .percentScaleToggle: return "Percent scale"
        case .applyOverridePercent: return "Apply override percentage"
        case .normalTarget: return "Normal target"
        case .cumulativeCap: return "60-minute SMB cap"
        case .allowHighTempTarget: return "Allow with high temp target"
        case .night: return "Night window and night mode"
        case .nightWindow: return "Night window"
        case .nightMode: return "Night mode"
        case .nightModeOffset: return "Night mode BG offset"
        case .nightModeOffWithCob: return "Off with carbs on board"
        case .nightModeOffWithLowTempTarget: return "Off with a low temp target"
        case .activity,
             .useSteps: return "Use steps"
        case .stepCounter: return "Step counter"
        case .activeAndInactive: return "Active and inactive"
        case .activitySteps: return "Activity step thresholds"
        case .activityPct: return "Active profile"
        case .inactivity: return "Inactivity"
        case .inactivitySteps: return "Inactive below"
        case .inactivityPct: return "Inactive profile"
        case .sleep: return "Sleep"
        case .sleepIn: return "Lie-in"
        case .sleepInSteps: return "Lie-in ends at"
        case .nightModeAutoBySleep: return "Night mode while asleep"
        case .preSleepLead: return "Pre-sleep lead"
        case .sleepHysteresis: return "Sleep hysteresis"
        case .postExercise: return "Post-exercise recovery"
        case .postExerciseWindow: return "Recovery window"
        case .postExerciseScale: return "Recovery scale"
        case .postExerciseMinimum: return "Minimum exercise"
        case .postExerciseTarget: return "Recovery target"
        case .mealEngine: return "Meal engine"
        case .aggression: return "Aggression"
        case .hypoCaution: return "Hypo caution"
        case .sensitivity: return "Sensitivity"
        case .confirmedCap: return "Meal dose cap, confirmed"
        case .committedCap: return "Meal dose cap, committed"
        case .primerCap: return "Primer cap"
        case .primerAs: return "Primer as"
        case .fastCarbConfirm: return "Fast-carb confirm"
        case .aggressiveEarlyConfirm: return "Aggressive early confirm"
        case .confirmTranche: return "Confirm tranche"
        case .trancheFraction: return "Given at once"
        case .trancheThreshold: return "Release threshold"
        case .lowGate: return "Insulin-adding switches"
        case .composedFloor: return "Composed brake floor"
        case .velocityBudgetFloor: return "Velocity-budget floor"
        case .preMealTarget: return "Pre-meal target"
        case .preMealTargetValue: return "Pre-meal target value"
        case .preMealLead: return "Lead time"
        case .deriveWindow: return "History"
        case .derive: return "Derive from history"
        case .schedule: return "Derive on a schedule"
        case .scheduleTime: return "Scheduled time"
        case .applyAutomatically: return "Apply automatically"
        case .automaticChanges: return "Automatic changes"
        case .pendingProposal: return "New proposal"
        case .lastDecision: return "Last decision and history"
        case .modelLog: return "Model log"
        }
    }

    func body(units: GlucoseUnits) -> String {
        func g(_ mgdl: Double) -> String { BoostGlucoseText.text(mgdl, units) }
        switch self {
        case .enable:
            return "Boost replaces iAPS's algorithm on each loop cycle: its tier engine and meal engine size the SMB and the temp basal. iAPS still applies the SMB interval, the pump's max bolus, max IOB and max safe basal afterwards. A cycle in which Auto ISF is on (by the setting or an override) runs iAPS's algorithm, and Boost is logged as stood down. Boost gives SMBs only if at least one of iAPS's Enable SMB Always, With COB, After Carbs or With Temptarget is on (With High BG is not used). The tier engine then follows each setting's own condition every cycle, but the meal engine can give an SMB for a confirmed unannounced meal even on a cycle where that condition does not hold, for example with only With COB on and no carbs entered. This is as in AAPS. Off by default."
        case .logOnly:
            return "Runs Boost after every loop cycle on the same inputs and records its decision next to what iAPS enacted (History). It never doses. Boost's own state (meal engine, sleep, model history) advances as if it were dosing. Off by default."
        case .tierEngine:
            return "Each cycle the tier engine takes the first tier whose trigger holds (table). Tiers 1 to 7 need the Boost gate open: outside the night window, no high temp or override target, and with steps on, awake and not in a lie-in. Regular oref1 does not. After the tier come the fast-carb rebound and post-rescue scaling (a low under \(g(75)) in the last 45 minutes), the hypo model's damping, the 60-minute cap and max IOB. Outside a confirmed or committed meal, the meal engine can only lower the tier's SMB."
        case .boostBolus:
            return "The largest SMB of tiers 3 to 7, and the floor of the COB secondary cap. Meal doses have their own caps. Higher is more aggressive. Default 2.5 U, 0.1 to 10 U. The pump's max bolus still caps every SMB; COB primary is not bound by this cap. Post-exercise recovery multiplies it by its scale."
        case .boostMaxIOB:
            return "Tiers 3 to 7 stop at this IOB and their dose is capped to the headroom below it. The meal engine brakes against it (×0.85, 0.6 and 0.4 at 50, 70 and 85% of it) and scales the primer by it. The lower of this and iAPS max IOB (an override's max IOB included) applies, so the default 12 U, which is also the maximum, means iAPS max IOB. The carb tiers and regular oref1 see only iAPS max IOB."
        case .insulinReqPct:
            return "The share of insulin required an SMB delivers in the carb tiers, UAM high boost, enhanced oref1 and regular oref1, and the \(g(180)) end of the percent scale. While Boost doses it takes the place of iAPS's SMB delivery ratio. Higher is more aggressive. Default 50%, 30 to 100%."
        case .boostScale:
            return "Multiplies the current basal rate to give the starting dose of UAM boost, UAM high boost and acceleration, capped at the Standard dose cap. The active or inactive profile %, or an override's percentage with Apply override percentage on, multiplies it too. Higher is more aggressive, but from an effective scale of 3 (scale × profile %) UAM boost and UAM high boost stop altogether. Default 1, 0.1 to 3; post-exercise recovery multiplies it by its scale."
        case .percentScaleToggle:
            return "On, the share of insulin required in the percent scale tier grows as glucose falls from \(g(180)) to \(g(108)), from the Standard dose insulin required % to the percent scale value (table, for your current values). Off, that tier uses the Standard dose insulin required % throughout, and acceleration doses get smaller away from \(g(180)) instead of larger. On by default; on is more aggressive below \(g(180))."
        case .percentScale:
            return "The share of insulin required at \(g(108)) and below; it falls to the Standard dose insulin required % at \(g(180)) (table, for your current values). Only the percent scale tier (above \(g(110)), below \(g(181)), rising and accelerating) and UAM boost on an accelerating rise use it. Higher is more aggressive. Default 200%, 50 to 500%; the active and inactive profile %, or an override's percentage with Apply override percentage on, multiply it."
        case .applyOverridePercent:
            return "iAPS already scales ISF and basal by an override's percentage, for the parts the override is set to scale. On, Boost applies the percentage again inside its own model, as AAPS Boost does with a profile switch: to ISF and basal whatever the override scales, and to Standard dose scale and the percent scale. So a 50% override makes Boost much more cautious and a 120% one more aggressive. For an override that scales ISF and basal, Boost works with ISF 4 times and basal 0.25 times the profile's at 50%, and ISF 0.69 times and basal 1.44 times at 120%. Off, Boost uses the override once, as iAPS applied it. The active and inactive profile % never apply while an override percentage runs. On by default."
        case .normalTarget:
            return "A temp target above this, or an override's target above it while no temp target is set, closes the Boost gate unless Allow with high temp target is on, leaving only regular oref1 SMBs. A temp target decides over an override's target. Higher is more aggressive. Default \(g(99)), \(g(70)) to \(g(120))."
        case .cumulativeCap:
            return "When the SMBs of the last 60 minutes (from pump history; manual boluses and primer temp basals not counted) reach this, neither engine gives another SMB; temp basals continue. Lower is more conservative; 0 turns the cap off. Default 10 U, 0 to 10 U. Derive from history sets it to the confirmed meal dose cap plus twice the committed meal dose cap."
        case .allowHighTempTarget:
            return "Off, a temp target above the normal target, or an override's target above it without a temp target, closes the Boost gate: tiers 1 to 7 and the meal engine stop. Regular oref1 still follows iAPS's own rule, with no SMBs at a temp target above \(g(100)) unless iAPS's Allow SMB with high temp target is on. Boost's own recovery target does not close it. On keeps Boost running under a high temp or override target, which is more aggressive. Off by default."
        case .night:
            return "The night window always closes the Boost gate: tiers 1 to 7 and the meal engine are off, regular oref1 can still give SMBs, and temp basals continue. Night mode adds, in the window, no SMB at all while glucose is below the profile target plus the offset (table)."
        case .nightWindow:
            return "From and To set the window; it may wrap midnight, and equal times make it empty. In it the Boost gate is closed whatever Night mode says, and the inactive profile never applies. With Use steps, the sleep detector learns your actual sleep start and end up to 90 minutes after these times. Default 22:00 to 07:00."
        case .nightMode:
            return "Inside the night window, stops every SMB (tiers, meal engine, regular oref1) while glucose is below the scheduled profile target plus the offset. Temp basals continue and the target is not changed. With Use steps it also applies during a lie-in, and with Night mode while asleep when the detector reads pre-sleep or asleep. Off by default; on is more conservative."
        case .nightModeOffset:
            return "How far above the scheduled profile target (not an override's or a temp target's) glucose must be for night mode to allow SMBs. Higher is more conservative. Default \(g(27)), up to \(g(90))."
        case .nightModeOffWithCob:
            return "Night mode is off while carbs are on board, so a late meal gets SMBs. Off by default; on is more aggressive."
        case .nightModeOffWithLowTempTarget:
            return "Night mode is off while a temp target below the scheduled profile target is set. Off by default; on is more aggressive."
        case .activity,
             .useSteps:
            return "Reads the phone's step counter each cycle; turning it on asks for Motion & Fitness access, the loop never asks. On enables the active and inactive profiles, sleep detection, the lie-in and post-exercise recovery; asleep then closes the Boost gate even with night mode off. Off by default. With no answer from the step counter, Boost doses as without steps."
        case .stepCounter:
            return "Motion & Fitness access for the step counter: authorized, not asked, denied, restricted, or no step counter. Change it in the iPhone's Settings, Privacy & Security, Motion & Fitness. Read now shows the steps of the last 5, 15, 30 and 60 minutes."
        case .activeAndInactive:
            return "Active: more steps than any threshold in the last 5, 15, 30 or 60 minutes. Inactive: fewer than the inactive steps in 60 minutes, outside the night window, awake, no lie-in, gate open. Each applies its profile %: ISF is divided by it, the basal, Standard dose scale and percent scale are multiplied by it. Active also raises the target to \(g(150)) when no temp target is set. Neither applies while an override's percentage is not 100%."
        case .activitySteps:
            return "More steps than any of these in its window makes the cycle active: the active profile % applies and, without a temp target, the target rises to \(g(150)). Lower thresholds make active more frequent, which is more conservative. 0 turns a window off. Defaults 420, 800, 1200 and 1800."
        case .activityPct:
            return "Profile % while active: ISF is divided by it, and the basal, Standard dose scale and percent scale are multiplied by it. Lower is more conservative. Default 80%, 30 to 150%. Not applied while an override's percentage is not 100%."
        case .inactivity:
            return "Marks a cycle inactive when the 60-minute steps are below the threshold, outside the night window, awake, with no lie-in, the gate open and outside a post-exercise recovery window; the inactive profile % applies and the target is not changed. On by default; on is more aggressive."
        case .inactivitySteps:
            return "60-minute steps below which a cycle is inactive. Higher marks more cycles inactive, which is more aggressive. Default 500, 0 to 1000."
        case .inactivityPct:
            return "Profile % while inactive: ISF is divided by it, and the basal, Standard dose scale and percent scale are multiplied by it. Higher is more aggressive. Default 130%, 100 to 200%. With Standard dose scale × this at 3 or more, UAM boost and UAM high boost stop. Not applied while an override's percentage is not 100%."
        case .sleep:
            return "Sleep is read from the clock and the steps (no heart rate). Pre-sleep is the lead before the learned night start. Asleep is in the window with fewer than 50 steps in 15 minutes and no likely meal, held for the hysteresis. Asleep closes the Boost gate even with night mode off, and pre-sleep or asleep blocks the inactive profile."
        case .sleepIn:
            return "After the night ends, for these hours, the Boost gate stays closed while the 60-minute steps stay below the lie-in threshold (and night mode, if on, applies). Once steps reach the threshold, or the detector reads a wake on steps, the lie-in is over for the rest of the morning, also when you go back to bed. Longer is more conservative. Default 2 h, up to 18 h; 0 is off."
        case .sleepInSteps:
            return "60-minute steps that end the lie-in and the asleep state (held 5 minutes). Higher keeps the gate closed longer, which is more conservative. Default 250, 0 to 1000; 0 acts as 250 for waking."
        case .nightModeAutoBySleep:
            return "Night mode also applies while the detector reads pre-sleep or asleep, outside the night window too, and pre-sleep then closes the Boost gate as well. Off by default; on is more conservative."
        case .preSleepLead:
            return "Minutes before the learned night start counted as pre-sleep. Pre-sleep blocks the inactive profile; with Night mode while asleep it also closes the gate and enables night mode. Longer is more conservative. Default 60 min, 0 to 180."
        case .sleepHysteresis:
            return "Minutes the asleep reading must hold before it counts, and the extra hold (plus 5 minutes) after the window ends. Longer holds sleep, and the closed gate, longer. Default 10 min, 5 to 30."
        case .postExercise:
            return "After an active spell of at least the minimum, for the window, the Standard dose cap and Standard dose scale are multiplied by the recovery scale, and the meal engine halves its budget (a fixed 0.5, not the recovery scale). The inactive profile does not apply in the window. When the window opens, Boost sets a temp target named Boost recovery at the recovery target for the window, unless a temp target or an override is running. Under it Boost stays on, each SMB is at most the Standard dose cap times the recovery scale, and a temp basal above the current basal is reduced by the scale. A temp target you set replaces it; an override you set cancels it. Off by default; on is more conservative."
        case .postExerciseWindow:
            return "Hours after the active spell ends during which recovery applies. Longer is more conservative. Default 2 h, 0.5 to 8 h."
        case .postExerciseScale:
            return "Multiplies the Standard dose cap and Standard dose scale in the recovery window. Lower is more conservative. Default 0.5, 0 to 1; below 0.1 acts as 0.1."
        case .postExerciseTarget:
            return "The temp target Boost sets for the recovery window, 10 mg/dL higher after resistance exercise. Default 144 mg/dL (8.0 mmol/L), 90 to 200 mg/dL."
        case .postExerciseMinimum:
            return "Minutes an active spell must last for its end to open a recovery window. Default 10 min, 1 to 120."
        case .mealEngine:
            return "The meal engine scores each cycle for an unannounced meal (rise, acceleration, the meal model, time of day, no recent low) and moves through the states in the table. Its dose is a budget from insulin required, times sensitivity and damped by the hypo model, times the state's multiplier, then the state's cap and brakes at 50, 70 and 85% of Boost max IOB. In confirmed and committed it replaces the tier engine's SMB; otherwise it can only lower it. A carb entry or a manual bolus in the last 2 hours makes any confirm go straight to committed, without a primer. It gives nothing unless one of iAPS's Enable SMB Always, With COB, After Carbs or With Temptarget is on; with one on, it can dose a confirmed unannounced meal even when that cycle's own SMB condition does not hold (for example only With COB on and no carbs entered), as in AAPS."
        case .aggression:
            return "Multiplies the confirmed shot (1.8 × aggression × budget) and makes the slow confirm easier, as its dose check uses the same product. Higher is more aggressive. Default 1, 0.7 to 1.6. Scheduled re-derivation never raises it above 1."
        case .hypoCaution:
            return "Deepens the meal engine's damping while the hypo model's risk is above 0.3, and lowers its budget floor (0.3 ÷ caution × insulin required). Higher is more conservative. Default 1, 1 to 2."
        case .sensitivity:
            return "Multiplies the meal engine's budget; higher gives more insulin. It changes neither the tier engine nor the profile ISF. Default 1, 0.8 to 1.2."
        case .confirmedCap:
            return "The largest dose of the confirmed cycle, the one shot given when a meal is confirmed. Higher is more aggressive. Default 2.5 U, 0 to 7.5 U. The pump's max bolus and max IOB still apply."
        case .committedCap:
            return "The largest dose per cycle in committed and recovering, the cycles after the shot until the rise ends. Higher is more aggressive. Default 0.5 U, 0 to 5 U."
        case .primerCap:
            return "An early dose while observing, before a meal is confirmed, up to this cap: scaled by the rise, by glucose (ramps up from \(g(90)) to \(g(110)), fades from \(g(180)) to \(g(220))), by IOB against Boost max IOB and by the hypo model. Once per meal, and not on a slowing rise (the last 5-minute change below the short average), after a low under \(g(80)) in the last hour, asleep, exercising or for an announced meal; primer above one cap is netted off later doses. Default 0 (off), up to 2.5 U."
        case .primerAs:
            return "Bolus folds the primer into the SMB. Temp basal gives it as a temp of the basal plus 2 × primer U/h for at least 30 minutes, skipped while a lower temp runs and held to max safe basal. Bolus by default; temp basal is gentler."
        case .fastCarbConfirm:
            return "Confirms a meal at once on a fast rise (at least \(BoostGlucoseText.text(6, units)) per 5 minutes and accelerating, score at least 0.65), when there was no low under \(g(80)) in the last hour and you are awake and not exercising. It skips the slow confirm's checks. On by default; on is more aggressive."
        case .aggressiveEarlyConfirm:
            return "Lets the slow confirm come on the first observing cycle once the score has held at least 0.55 for 4 minutes, a cycle earlier. Runs only while the 14-day low gate is open. Off by default; on is more aggressive."
        case .confirmTranche:
            return "On a confirmed cycle gives part of the meal engine's SMB at once and holds the rest. On the first cycle 7.5 to 30 minutes later that is still committed, a rule on glucose at the confirm, now, the rise since, its peak and the last change decides once: above the release threshold the rest is added, held to what is left of Boost max IOB and the confirmed meal dose cap; otherwise it is never given. The rest is dropped when the meal state leaves committed, a hard gate fires, in the post-rescue window, on a cycle the meal engine does not drive the SMB, and on a restart. It can only give less. Off by default; on is more conservative."
        case .trancheFraction:
            return "The share of the confirm SMB given at once. Default 0.5, 0.3 to 1; lower is more conservative, 1 holds nothing."
        case .trancheThreshold:
            return "The release rule's score the held rest needs. Default 0.48, 0.2 to 0.8; higher withholds more often. Derive from history can raise it from 45 days of the model log and CGM, as AAPS does; it never lowers it."
        case .lowGate:
            return "These switches add insulin. Each runs only while the 14-day low gate is open: of at least 1000 CGM readings in the last 14 days, under 2% below \(g(63)) and under 3.5% below \(g(70)). The gate is computed hourly outside the loop; it is closed until first computed, when the history cannot be read, and when the last computation is over 2 hours old."
        case .composedFloor:
            return "In a meal state above \(g(160)), with eventual glucose over target + \(g(20)), awake and outside the post-rescue window, the meal engine's SMB is at least a quarter of its budget, up to the committed meal dose cap (the tier SMB while recovering), within Boost max IOB and the spike cap. Needs the 14-day low gate. Off by default; on is more aggressive."
        case .velocityBudgetFloor:
            return "Above \(g(180)) with the meal engine's budget at 0.01 U or less, not recovering, awake and outside the post-rescue window, the SMB is at least 0.5 U, up to the committed meal dose cap and within Boost max IOB, also outside a meal. Needs the 14-day low gate. Derive from history turns it on only when well controlled (below \(g(70)) under 1.5% and below \(g(54)) under 0.3%); scheduled re-derivation leaves it, as AAPS does. Off by default; on is more aggressive."
        case .preMealTarget:
            return "Lowers the meal engine's dosing targets before a meal time learned from your meal sessions. The learner keeps 60 days of sessions that started awake outside the night window and trusts a time with at least 6 sessions on 4 days within 45 minutes; it learns with this off too. The target applies from the lead time to 45 minutes before the learned time, only if lower than the current target, and not while exercising, in post-exercise recovery, in the night window, asleep, with a temp target or an override target, or in the post-rescue window. iAPS's target and the bolus calculator are unchanged. Off by default; on is more aggressive."
        case .preMealTargetValue:
            return "The target before a learned meal time. Default \(g(72)), \(g(65)) to \(g(90)); lower is more aggressive."
        case .preMealLead:
            return "How long before the learned meal time the target starts. Default 60 minutes, 30 to 90; below 55 acts as 55; longer is more aggressive."
        case .deriveWindow:
            return "How much history a manual derivation reads: 14 or 28 days. Complete days with at least half covered by pump data count for TDD. Scheduled runs use 28 days when at least 21 have insulin data, else 14."
        case .derive:
            return "Reads TDD, SMB and manual bolus sizes and the CGM time below \(g(70)), \(g(63)) and \(g(54)), and proposes the meal engine's caps, aggression, hypo caution, switches and primer, the 60-minute cap and the Standard dose cap, as AAPS Boost's first setup does. The tranche release threshold comes from the confirms in 45 days of the model log and the CGM after each; it needs 15 scored confirms, 5 small and 5 large, and is only raised. It needs at least 7 days and about 1500 readings. Nothing changes until Apply, which refuses if a derived setting was edited since. Applied values become the baseline for scheduled re-derivation."
        case .schedule:
            return "Runs the derivation daily or weekly at the set time, checked after loop cycles and when this screen opens. It runs at most once per scheduled time and once a day; a missed time runs once at the next chance. Without Apply automatically it leaves a proposal at the top of this screen. Off by default."
        case .scheduleTime:
            return "Local time, and weekday for weekly runs, from which the run is due. A time skipped by a daylight-saving change runs at the next valid minute. After a time-zone change a run waits at least 12 hours from the last."
        case .applyAutomatically:
            return "Changes the derived settings without review, by AAPS's re-derivation rules. Each setting follows the derivation's movement since the last run rather than its value, so your own offset stays; it moves at most 25% a run, small movements are ignored, and aggression and hypo caution must repeat. Aggression never goes above 1, and nothing that adds insulin changes after more than 4% below \(g(70)) or 1% below \(g(54)). Every change is listed, to revert. The tranche release threshold is only raised, and left alone once you set it yourself. A reverted 60-minute cap, primer cap or tranche threshold is marked \"kept: reverted by you\" and is not derived automatically until you change it. Enable Boost, Log only, Use steps and settings outside the derived set are never touched. Off by default."
        case .automaticChanges:
            return "Each unattended change: when, the setting, old and new value, and why. Revert restores the old value while the setting still holds the new one. A reverted 60-minute cap, primer cap or tranche threshold is then marked \"kept: reverted by you\": later runs leave it until you change it."
        case .pendingProposal:
            return "The scheduled derivation's proposal. Apply writes the changed values unless a derived setting was edited since; Dismiss drops it. The next scheduled run replaces it."
        case .lastDecision:
            return "Who enacted the last loop cycle, iAPS (blue) or Boost (purple), and what: SMB and temp basal as suggested and sent by the loop (delivery is not recorded). The second line is the other side: in log only and when Boost stood down, what Boost would have done (computed only, in grey italic, with the difference); when Boost doses, iAPS's algorithm does not run. History keeps every cycle for 7 days on this phone. Share exports it as JSON or CSV through the share sheet; the app sends it nowhere."
        case .modelLog:
            return "While Boost runs (enabled or log only), each loop cycle writes one line: the exact inputs the hypo model (53 values) and the meal model (8 values) scored and their scores, what V1 and the meal engine made of the scores, the enacted dose and Boost's own when it did not dose, glucose, IOB, COB, eventual BG, target, ISF, the tier, the meal state and what blocked an SMB. A cycle the models did not score says why instead. It is kept 120 days, one file per day, about 0.1 MB a day (about 12 MB over the 120 days), so it can show later how well the bundled models fit you. It never changes a dose. It stays on this phone; Share exports every day as CSV files in one zip, glucose in mg/dL. On by default."
        }
    }

    func graphic(units: GlucoseUnits, settings: BoostSettings, colorScheme: ColorScheme) -> (any View)? {
        switch self {
        case .tierEngine: return BoostInfoTable(rows: Self.tierRows(units), colorScheme: colorScheme)
        case .percentScale,
             .percentScaleToggle: return BoostInfoTable(rows: Self.percentRows(units, settings), colorScheme: colorScheme)
        case .mealEngine: return BoostInfoTable(rows: Self.mealRows(units), colorScheme: colorScheme)
        case .night,
             .nightMode,
             .nightWindow: return BoostInfoTable(rows: Self.nightRows(units), colorScheme: colorScheme)
        default: return nil
        }
    }

    // MARK: Tables

    private static func tierRows(_ units: GlucoseUnits) -> [[String]] {
        func g(_ mgdl: Double) -> String { BoostGlucoseText.text(mgdl, units, unit: false) }
        return [
            ["Tier", "Trigger", "Size", "Cap"],
            ["1 COB primary", "carbs entered < 25 min ago", "req × insulin req %", "max IOB, max bolus"],
            [
                "2 COB secondary",
                "carbs < 40 min ago, rising > \(g(5))/5 min",
                "req × insulin req %",
                "COB ÷ CR × %, at least Standard dose cap"
            ],
            [
                "3 UAM boost",
                "sharp rise (≥ \(g(5))/5 min, faster than the averages)",
                "scale × basal, or req × percent-scale share",
                "Standard dose cap, Boost max IOB"
            ],
            [
                "4 UAM high boost",
                "as 3, above \(g(180))",
                "scale × basal + half of req × %, at most req × %",
                "Standard dose cap, Boost max IOB"
            ],
            [
                "5 Percent scale",
                "\(g(110))–\(g(180)), rising > \(g(3)), accelerating",
                "req × percent-scale share",
                "Standard dose cap, Boost max IOB"
            ],
            [
                "6 Acceleration",
                "above \(g(110)), rising > \(g(4)), acceleration > 25%",
                "scale × basal, ½ at \(g(180)) up to × 1 at \(g(108)) by default",
                "Standard dose cap, Boost max IOB"
            ],
            ["7 Enhanced oref1", "rising and accelerating", "req × insulin req %", "Standard dose cap, Boost max IOB"],
            ["8 Regular oref1", "anything else; gate not needed", "req × insulin req %", "iAPS SMB / UAM basal minutes"]
        ]
    }

    private static func percentRows(_ units: GlucoseUnits, _ s: BoostSettings) -> [[String]] {
        let reqPct = 100 / s.boostInsulinReqPct
        let scalePct = (100 / s.boostPercentScale * 1000).rounded() / 1000
        var rows = [["Glucose", "Share of insulin required"]]
        for bg in [108.0, 110, 120, 140, 160, 180] {
            let divisor: Double
            if !s.enableBoostPercentScale {
                divisor = reqPct
            } else if bg < 108 {
                divisor = scalePct
            } else {
                divisor = reqPct - abs(bg - 180) / 72 * (reqPct - scalePct)
            }
            let label = bg == 108 ? "\(BoostGlucoseText.text(bg, units)) and below" : BoostGlucoseText.text(bg, units)
            rows.append([label, divisor > 0 ? String(format: "%.0f%%", 100 / divisor) : "-"])
        }
        return rows
    }

    private static func mealRows(_ units: GlucoseUnits) -> [[String]] {
        func g(_ mgdl: Double) -> String { BoostGlucoseText.text(mgdl, units) }
        return [
            ["State", "Entered", "Doses"],
            ["Idle", "no meal signal", "budget, never above the tier's SMB"],
            ["Observing", "score ≥ 0.44", "0.3 × budget, never above the tier's SMB; the primer if on"],
            [
                "Confirmed",
                "score ≥ 0.55 held and eventual BG ≥ target + \(g(30)), or a fast-carb confirm",
                "1.8 × aggression × budget, one cycle, up to the confirmed meal dose cap"
            ],
            ["Committed", "after confirmed, or back from recovering on a new rise", "budget, up to the committed meal dose cap"],
            [
                "Recovering",
                "the rise slows (under \(g(3)) per 5 min, decelerating)",
                "0.4 × budget, up to the committed meal dose cap; idle once falling"
            ]
        ]
    }

    private static func nightRows(_: GlucoseUnits) -> [[String]] {
        [
            ["In the night window", "Night mode off", "Night mode on"],
            ["Tiers 1–7", "off", "off"],
            ["Meal engine", "off", "off"],
            ["Regular oref1 SMBs", "on", "off below target + offset"],
            ["Temp basals", "on", "on"],
            ["Also applies", "-", "lie-in; pre-sleep and asleep with Night mode while asleep"]
        ]
    }
}

/// A small table in an explanation, styled as the app's other explanation tables.
private struct BoostInfoTable: View {
    let rows: [[String]]
    let colorScheme: ColorScheme

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
            ForEach(rows.indices, id: \.self) { index in
                GridRow {
                    ForEach(rows[index].indices, id: \.self) { column in
                        Text(rows[index][column])
                            .font(index == 0 ? .caption.bold() : .caption)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if index < rows.count - 1 {
                    Divider()
                }
            }
        }
        .padding(.all, 14)
        .foregroundStyle(colorScheme == .dark ? IAPSconfig.previewBackgroundLight : IAPSconfig.previewBackgroundDark)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(colorScheme == .dark ? Color(.black) : Color(.white))
        )
    }
}
