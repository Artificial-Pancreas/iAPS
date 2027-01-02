# iAPS: Your Experimental Artificial Pancreas System for iOS

iAPS is an advanced artificial pancreas system for iOS, built upon the foundation of Ivan Valkou's original `freeaps.git` Swift repository and powered by the **OpenAPS Reference (Master 0.7.1)** algorithms. After thousands of commits and the addition of many unique features, the app has been rebranded as iAPS under the new organization, Artificial Pancreas. We also leverage numerous frameworks published by the **Loop community** to bring you this robust system.

-----

## Get Started with iAPS

Ready to explore iAPS? Here's how you can download and build the repository:

### Download the Repo

  * **Using Terminal:**

    clone and open workspace project in Xcode

    Stable release (`main` branch, recommended):
    ```bash
    git clone --recurse-submodules --branch=main https://github.com/artificial-pancreas/iaps.git && cd iaps && xed .
    ```

    Development version (`dev` branch, latest features, may be less stable):
    ```bash
    git clone --recurse-submodules --branch=dev https://github.com/artificial-pancreas/iaps.git && cd iaps && xed .
    ```
### Update the submodules in your local (old) clone 

  * **Using Terminal:**
  * 
    ```bash
    git submodule update --recursive
    ```

### Update the iaps project in your local clone 

  * **Using Terminal:**
  * 
    ```bash
    git pull
    ```
  
### Build Without Xcode (Directly in GitHub)

For instructions on how to build iAPS directly within GitHub, refer to these resources:

  * **iAPS-Specific Instructions:** [https://github.com/Artificial-Pancreas/iAPS/blob/main/fastlane/testflight.md](https://github.com/Artificial-Pancreas/iAPS/blob/main/fastlane/testflight.md)
  * **General GitHub Actions Overview:** [https://loopkit.github.io/loopdocs/gh-actions/gh-overview/](https://loopkit.github.io/loopdocs/gh-actions/gh-overview/)

### Build Without Xcode (Xcode Cloud)

Apple can build iAPS from your fork and send it to TestFlight, without GitHub's Macs. A Mac is needed once, for the setup.

  * **Instructions:** [https://github.com/Artificial-Pancreas/iAPS/blob/dev/ci_scripts/README.md](https://github.com/Artificial-Pancreas/iAPS/blob/dev/ci_scripts/README.md)

#### Apple Watch Series 3

GitHub builds use Xcode 27, which can no longer produce a watch app for watchOS 8, the last version the Apple Watch Series 3 supports. The phone app is unaffected, but the watch app will not install on a Series 3.

If you use a Series 3, add a repository **variable** named `USE_XCODE_26` with the value `true` (Settings → Secrets and variables → Actions → Variables) and run the "4. Build iAPS" workflow again. The build then uses Xcode 26 and the watch app installs on the Series 3 again. Everyone else should leave the variable unset. See [fastlane/docs/github.md](fastlane/docs/github.md) for details.

If you build locally with Xcode instead, the same limit applies: Xcode 27 and later cannot build the watch app for watchOS 8. If your Xcode has updated past 26, you can download Xcode 26 from [Apple's developer downloads page](https://developer.apple.com/download/all/?q=Xcode%2026) and keep it installed alongside.

-----

## Important Considerations

Please understand that iAPS is:

  * **Highly experimental and rapidly evolving.**
  * **Not CE or FDA approved for therapy.**

The Near Field Communication (NFC) capability requires a paid Apple developer membership, however if using Dexcom sensors with iAPS you don't need the NFC capability enabled in Xcode capability settings.
Distributing and building TestFlight apps also requires a paid membership.

-----

## Compatible Devices

### Insulin Pumps

  * **Omnipod EROS**
  * **Omnipod DASH**
  * **Omnipod 5**
  * **Medtrum TouchCare Nano**
  * **Dana:**
      * Dana-I
      * DanaRS (firmware 3 only)
  * **Medtronic:**
      * 515 or 715 (any firmware)
      * 522 or 722 (any firmware)
      * 523 or 723 (firmware 2.4 or lower)
      * Worldwide Veo 554 or 754 (firmware 2.6A or lower)
      * Canadian/Australian Veo 554 or 754 (firmware 2.7A or lower)

### CGM Sensors

  * **Dexcom:**
      * G5
      * G6
      * ONE
      * ONE +
      * G7
  * **Libre:**
      * 1
      * 2 (European)
      * 2 Plus (European)
      * 3
      * 3 Plus
  * **Eversense**
      * E3 (90 & 180 days)
      * 365
  * **Medtronic Enlite**
  * **Nightscout** (as CGM)

### iPhone and iPod Compatibility

The iAPS app runs on your **iPhone** or **iPod**. An **iPhone 8 or newer** is required, running a **minimum of iOS 17**.

-----

## Documentation and Community

Connect with the iAPS community and find helpful resources here:

  * **Discord iAPS Server:** [https://discord.com/invite/ptkk2Y264Z](https://discord.com/invite/ptkk2Y264Z)
  * **Facebook Group:** [https://www.facebook.com/groups/403549385863967](https://www.facebook.com/groups/403549385863967)
  * **iAPS Statistics:** [https://open-iaps.org](https://open-iaps.org)
  * **iAPS Documentation (under development):** [https://iaps.readthedocs.io/en/latest/](https://iaps.readthedocs.io/en/latest/)
  * **OpenAPS Documentation:** [https://openaps.readthedocs.io/en/latest/](https://openaps.readthedocs.io/en/latest/)
  * **Crowdin Project for iAPS Translation:** [https://crowdin.com/project/iaps](https://crowdin.com/project/iaps)
    [](https://crowdin.com/project/iaps) [![Crowdin](https://badges.crowdin.net/iaps/localized.svg)](https://crowdin.com/project/iaps)
  * **Middleware code for iAPS:** [https://github.com/Jon-b-m/middleware](https://github.com/Jon-b-m/middleware)
  * **Omnipod DASH Pump and Settings:** [https://loopkit.github.io/loopdocs/loop-3/omnipod/](https://loopkit.github.io/loopdocs/loop-3/omnipod/)

-----

## Contribute to iAPS

We welcome your contributions to improve iAPS\!

  * **Code contributions** via Pull Requests are highly encouraged.
  * **Translators** can join our Crowdin project by clicking the link above.
  * For **questions or other contributions**, please email jon.m@live.se.

-----

## Boost

iAPS includes Boost. Boost is the work of **Tim Street** ([Diabettech](https://www.diabettech.com)), who wrote it for AndroidAPS and ported it to Swift for Trio. The iAPS version is built on his Swift port. See [`ACKNOWLEDGEMENTS.md`](ACKNOWLEDGEMENTS.md) and [`Packages/Boost/README.md`](Packages/Boost/README.md).

-----

## Licence

iAPS is licensed under the MIT licence (see [`LICENSE.txt`](LICENSE.txt)), with one exception: the Boost package in `Packages/Boost` is licensed under the **GNU Affero General Public License v3.0 or later (AGPL-3.0-or-later)** (see [`Packages/Boost/LICENSE`](Packages/Boost/LICENSE)), because it is ported from AndroidAPS code released under that licence.

What this means, without replacing the licences themselves:

- Every file outside `Packages/Boost` stays under the MIT licence and can be reused on those terms.
- The app is built with Boost inside it, so the app as a whole, in source or built form, is distributed under the AGPL-3.0-or-later.
- If you distribute iAPS or a modified version, you must make the complete source of your version available under the AGPL and keep the copyright and licence notices intact.
- There is no warranty.

Details, copyright notices and third-party terms are in [`NOTICE.md`](NOTICE.md) and [`ACKNOWLEDGEMENTS.md`](ACKNOWLEDGEMENTS.md).
