// from OREF0_DIST_PATH
const { MIN_BASAL_RATE } = require('oref0/profile/basal.js')

module.exports.round = (value, digits) => {
  if (! digits) { digits = 0; }
  const scale = Math.pow(10, digits);
  return Math.round(value * scale) / scale;
}

module.exports.floor = (value, digits) => {
  if (! digits) { digits = 0; }
  const scale = Math.pow(10, digits);
  return Math.floor(value * scale) / scale;
}

// A basal rate scaled by an override: rate * factor, where factor is percentage / 100.
// A rate oref0 accepts (at least MIN_BASAL_RATE) is not taken under that minimum by the override:
// oref0's basal lookup rejects a whole schedule with one rate under it, and the iob stage then counts
// no temp basal at all. A rate that is already under the minimum, or not a number, is scaled as it is.
module.exports.scaleBasalRate = (rate, factor) => {
  const scaled = rate * factor;
  return rate >= MIN_BASAL_RATE && scaled < MIN_BASAL_RATE ? MIN_BASAL_RATE : scaled;
}

// a reading's time is its `date`: epoch milliseconds
module.exports.getDateFromGlucoseEntry = (entry) => {
  return entry.date;
}

// TODO: autoisf has its own copy of exercising but it is different
module.exports.exercising = (profile, dynamicVariables) => {
  // One of two exercise settings (they share the same purpose).
  if (profile.high_temptarget_raises_sensitivity || profile.exercise_mode || dynamicVariables.isEnabled) {
    // Turn dynISF off when using a temp target >= 118 (6.5 mol/l) and if an exercise setting is enabled.
    if (profile.min_bg >= 118) {
      return true
    }
  }
  return false
}

module.exports.disableSMBs = (dynamicVariables, now) => {
  if (dynamicVariables.smbIsOff) {
    // smbIsAlwaysOff=true means "SMB are scheduled, NOT always off"
    if (!dynamicVariables.smbIsAlwaysOff) { return true; }

    const start = dynamicVariables.start;
    const end = dynamicVariables.end;
    const hour = now.getHours();

    if (start <= end) {
      return hour >= start && hour <= end;
    } else {
      return hour >= start || hour <= end;
    }
  }
  return false
}
