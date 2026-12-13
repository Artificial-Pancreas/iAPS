# Boost

Boost is the work of Tim Street. The Swift code here comes from the Trio port.

- Origin: Diabettech/Trio, branch `boost-in-trio`, commit `26d967b7`, package `BoostPort/BoostV5Core` (module renamed to `BoostCore`). The model files come from `Trio/Resources/boost/`.
- AAPS reference: tim2000s/Boost, tag `4.0.0-boost-6.4.2`.
- Checked on 2026-12-13 against Trio `boost-in-trio` at `2a3d0dd37` and AAPS `4.0.0-boost-6.4.2` (`6a9c0aee4b`): the engine sources and the model files are unchanged.
- `BoostCore` follows that origin, with one deliberate difference: a non-finite number never becomes a dose (the V1 engine refuses carbs on board without carbs entered, and the max-IOB limit gives 0 for a non-finite SMB).
- `BoostIAPS` runs one Boost cycle from iAPS's determine-basal inputs and turns the decision into iAPS's suggestion.

## Licence

Everything in this package is licensed under the GNU Affero General Public License v3.0 or later (AGPL-3.0-or-later, see `LICENSE`). The rest of iAPS remains under the MIT licence. See `NOTICE.md` and `ACKNOWLEDGEMENTS.md` in the repository root.
