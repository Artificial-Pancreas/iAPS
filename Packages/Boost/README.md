# Boost

Boost is the work of Tim Street. The Swift code here comes from the Trio port.

- Origin: Diabettech/Trio, branch `boost-in-trio`, commit `f426ec211` (Boost 6.4.4), followed to commit `c1d29cbce` (Boost 6.4.5), package `BoostPort/BoostV5Core` (module renamed to `BoostCore`). The model files come from `Trio/Resources/boost/` and are unchanged since `26d967b7`.
- Taken since from the same branch:
  - the weekly re-derivation holds every tracked setting to its range before the 60-minute cap is computed from it (`redriveRange`, commit `9883c7f49`; that commit's primer-route rule is not taken, see below).
  - an override's percentage reaches the V1 engine as an AAPS profile switch percentage does (commit `7dba3785f`), behind the setting Apply override percentage (on by default). As there, it applies to ISF and basal whichever parts the iAPS override scales.
  - the setting names and the version label of Boost 6.4.5 (commit `c1d29cbce`): Standard dose cap, Standard dose scale, Standard dose insulin required, and Meal dose cap, confirmed and committed. Stored keys and record fields keep their names.
  - no SMB for 15 minutes after a manual glucose reading, AAPS's calibration block (commit `a183ab6c3`). iAPS stores a manual entry as `Manual` (and a Nightscout meter entry as `mbg`); the app passes the newest one as `BoostCycleInputs.lastManualGlucose`, since the 5-minute glucose input loses it at the next CGM reading. A Dexcom G7 calibration is not seen: iAPS stores one entered through the G7 kit as a CGM reading.
- AAPS reference: tim2000s/Boost, tag `4.0.0-boost-6.4.5` (`597190a198`).
- Ahead of that branch, taken from the AAPS reference at 6.4.5 and to be replaced by the branch's version when it lands there: the 30-minute low temp set with an SMB, when under 30 minutes of basal are to be held back, has the rate that delivers the other minutes (it was the rate of the minutes held back).
- Not taken from 6.4.5: its handling of values that are not numbers in the V1 engine (ending the run with "Aborting run:", 0 for a rounding that cannot be done, profile basal for a rate that is not a number, no carb share when no carbs are entered, the check of the sensitivity inputs before a run). The guards here remain as they were: a cycle with such a value gives no decision. Apart from that the V1 engine follows the reference at 6.4.5.
- `BoostCore` follows that origin, with two deliberate differences: a non-finite number never becomes a dose (the V1 engine refuses carbs on board without carbs entered, and the max-IOB limit gives 0 for a non-finite SMB), and the weekly primer-route re-evaluation keeps a temp-basal route with no record of auto-config writing it, because the Boost screen has a route picker.
- Boost's own post-exercise recovery temp target (AAPS 6.4.0) is `BoostRecoveryTarget` in `BoostIAPS`, over `RecoveryTarget` in `BoostCore`. The app sets and cancels it through the temp target store. As well as AAPS's rules, an override set while it runs cancels it.
- `BoostIAPS` runs one Boost cycle from iAPS's determine-basal inputs and turns the decision into iAPS's suggestion.

## Licence

Everything in this package is licensed under the GNU Affero General Public License v3.0 or later (AGPL-3.0-or-later, see `LICENSE`). The rest of iAPS remains under the MIT licence. See `NOTICE.md` and `ACKNOWLEDGEMENTS.md` in the repository root.
