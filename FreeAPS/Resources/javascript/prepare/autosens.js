// from OREF0_DIST_PATH
const oref0_autosens = require('oref0/determine-basal/autosens.js')

/*
*   {
*     glucose: [GlucoseEntry0],
*     pump_history: [PumpHistoryEvent],
*     basal_profile: [BasalProfileEntry],
*     profile: Profile,
*     carbs: [CarbsEntry],
*     temp_targets: [TempTarget],
*     clock: Date
*   }
* */
module.exports = ({ glucose, pump_history, basal_profile, profile, carbs, temp_targets, clock }) => {
    if (glucose.length < 72) {
      return { "ratio": 1, "error": "not enough glucose data to calculate autosens" };
    }
    const iob_inputs = {
      history: pump_history,
      profile,
      clock: new Date(Date.parse(clock)).toISOString()
    };

    const detection_inputs = {
      iob_inputs,
      carbs,
      glucose_data: glucose,
      basalprofile: basal_profile,
      temptargets: temp_targets
    }

    // oref0 autosens mutates its inputs (clock, profile, glucose records, temp targets),
    // so each run gets its own copy of the (plain JSON) inputs
    const detect = (deviations) =>
      oref0_autosens(JSON.parse(JSON.stringify({ ...detection_inputs, deviations })))

    const ratio8h = detect(96)
    const ratio24h = detect(288)

    return ratio8h.ratio < ratio24h.ratio ? ratio8h : ratio24h
}
