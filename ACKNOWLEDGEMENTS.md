# Acknowledgements

Third-party material included in iAPS, and the terms it is used under.

## Boost

Boost is the work of Tim Street. He wrote the Boost plugins for AndroidAPS ([tim2000s/Boost](https://github.com/tim2000s/Boost)) and ported them to Swift for Trio ([Diabettech/Trio](https://github.com/Diabettech/Trio), branch `boost-in-trio`). iAPS uses that Swift port.

- `Packages/Boost/Sources/BoostCore` is his Swift port, unchanged apart from the module name. The model files come from the same port.
- `Packages/Boost/Sources/BoostIAPS` and the rest of the package connect the port to iAPS and were written for iAPS.
- The exact origin commits are in [`Packages/Boost/README.md`](Packages/Boost/README.md).

The Boost V1 engine builds on AndroidAPS's `DetermineBasalSMB` (Milos Kozak and the AndroidAPS contributors), itself a port of oref0. AndroidAPS is released under the [GNU Affero General Public License v3.0](https://github.com/nightscout/AndroidAPS/blob/master/LICENSE.txt).

Everything in `Packages/Boost` is licensed under the AGPL-3.0-or-later. See [`NOTICE.md`](NOTICE.md) for what that means for the app as a whole.
