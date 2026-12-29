# Using Github Actions + FastLane to deploy to TestFlight: the "Browser Build" method

These instructions allow you to build iAPS without having access to a Mac. They also allow you to easily install iAPS on phones that are not connected to your computer. So you can send builds and updates to those you care for easily, or have an easy to access backup if you run iAPS for yourself. You do not need to worry about correct Xcode/Mac versions either. An app built using this method can easily be deployed to newer versions of iOS, as soon as they are available.

The setup steps are somewhat involved, but nearly all are one time steps. Subsequent builds are trivial. Your app must be updated once every 90 days, but it's a simple click to make a new build and can be done from anywhere.

Note that TestFlight requires apple id accounts 13 years or older. This can be circumvented by logging into Media & Purchase on the child's phone with an adult's account. More details on this can be found in [LoopDocs](https://loopkit.github.io/loopdocs/gh-actions/gh-deploy/#install-testflight-loop-for-child).

This method for building without a Mac was ported from Loop. If you have used this method for Loop or one of the other DIY apps (Loop, Loop Caregiver, Loop Follow, Xdrip4iOS), some of the steps can be re-used and the full set of instructions does not need to be repeated. This will be mentioned in relevant sections below.

There are more detailed instructions in LoopDocs for doing Browser Builds of Loop and other apps, including troubleshooting and build errors. Please refer to [LoopDocs](https://loopkit.github.io/loopdocs/gh-actions/gh-other-apps/) for more details.

## Prerequisites

* A [github account](https://github.com/signup). The free level comes with plenty of storage and free compute time to build iAPS, multiple times a day, if you wanted to.
* A paid [Apple Developer account](https://developer.apple.com). You may be able to use the free version, but that has not been tested.
* Some time. Set aside a couple of hours to perform the setup. 
* Use the same GitHub account for all "Browser Builds" of the various DIY apps.


## Generate App Store Connect API Key

This step is common for all "Browser Builds", and should be done only once. Please save the API key somewhere safe, so it can be re-used for other builds, or if needing to start from scratch.

1. Sign in to the [Apple developer portal page](https://developer.apple.com/account/resources/certificates/list).
1. Copy the team id from the upper right of the screen. Record this as your `TEAMID`.
1. Go to the [App Store Connect](https://appstoreconnect.apple.com/access/integrations/api) interface, click the "Keys" tab, and create a new key with "Admin" access. Give it a name like "FastLane API Key".
1. Record the key id; this will be used for `FASTLANE_KEY_ID`.
1. Record the issuer id; this will be used for `FASTLANE_ISSUER_ID`.
1. Download the API key itself, and open it in a text editor. The contents of this file will be used for `FASTLANE_KEY`. Copy the full text, including the "-----BEGIN PRIVATE KEY-----" and "-----END PRIVATE KEY-----" lines.

## Setup Github Match-Secrets repository

This is also a common step for all "browser builds", do this step only once
1. Create a [new empty repository](https://github.com/new) titled `Match-Secrets`. It should be private.

## Setup Github iAPS repository

>    [Click here](docs/github.md)

## Validate repository secrets

1. Click on the "Actions" tab of your iAPS repository.
1. Select "1. Validate Secrets".
1. Click "Run Workflow", and tap the green button.
1. Wait, and within a minute or two you should see a green checkmark indicating the workflow succeeded.
1. The workflow will check if the required secrets are added and that they are correctly formatted. If errors are detected, please check the run log for details. 

## Add Identifiers for iAPS App

1. Click on the "Actions" tab of your iAPS repository.
1. Select "2. Add Identifiers".
1. Click "Run Workflow", and tap the green button.
1. Wait, and within a minute or two you should see a green checkmark indicating the workflow succeeded.

> iAPS needs the Time Sensitive Notifications capability on its main identifier, and the "2. Add Identifiers" workflow **cannot** enable it for you (Apple does not offer it through the API). You must tick it by hand: see [Add Time Sensitive Notifications to the iAPS Identifier](#add-time-sensitive-notifications-to-the-iaps-identifier) below. Until you do, "4. Build iAPS" stops early with `The provisioning profile for ... does not include Time Sensitive Notifications`.

## Create App Group

If you have already built iAPS (or Loop) via Xcode using this Apple ID, the "Loop App Group" likely already exists in your account. In that case skip ahead to [Add App Group to Bundle Identifiers](#add-app-group-to-bundle-identifiers) — **do not** skip past it. The App Group existing in your account is not the same as it being assigned to the iAPS bundle identifiers, and the identifiers created by "2. Add Identifiers" start out with no group assigned. Skipping that section is the most common cause of a build failing with `Provisioning profile ... doesn't support the ... LoopGroup App Group`.
_Please note that in default builds of iAPS, the app group is actually identical to the one used with Loop, so please enter these details exactly as described below. This is to ease the setup of apps such as Xdrip4iOS. It may require some caution if transfering between iAPS and Loop._

1. Go to [Register an App Group](https://developer.apple.com/account/resources/identifiers/applicationGroup/add/) on the apple developer site.
1. For Description, use "Loop App Group".
1. For Identifier, enter "group.com.TEAMID.loopkit.LoopGroup", substituting your team id for `TEAMID`.
1. Click "Continue" and then "Register".
1. If you are told the group already exists, that is fine — continue to the next section to assign it.

## Add App Group to Bundle Identifiers

> This section is required even if the App Group already existed. The identifiers created by "2. Add Identifiers" have the App Groups capability enabled but no group assigned yet, so you must assign it here.

1. Go to [Certificates, Identifiers & Profiles](https://developer.apple.com/account/resources/identifiers/list) on the Apple developer site.
1. For each of the following identifier names:
    * FreeAPS
    * FreeAPS watchkitapp
    * FreeAPS watchkitapp watchkitextension
    * FreeAPSWatchWidgetExtension (`...watchkitapp.widget`, the watch complication)
1. Click on the identifier's name.
1. On the "App Groups" capabilies, click on the "Configure" button.
1. Select the "Loop App Group" _(yes, "Loop App Group" is correct)_
1. Click "Continue".
1. Click "Save".
1. Click "Confirm".
1. Remember to do this for each of the identifiers above.

## Add Time Sensitive Notifications to the iAPS Identifier

> This section is required for everyone, including people who built iAPS before. The capability lets glucose alarms, carbs-required and "iAPS not active" notifications break through Focus and Do Not Disturb. It is freely available (no request to Apple needed), but it cannot be enabled by "2. Add Identifiers", so it must be ticked manually.

1. Go to [Certificates, Identifiers & Profiles](https://developer.apple.com/account/resources/identifiers/list) on the Apple developer site.
1. Click on the "FreeAPS" identifier (the main app, `ru.artpancreas.TEAMID.FreeAPS` unless you set a custom `APP_IDENTIFIER`). Only this identifier needs it, not the watch or LiveActivity identifiers.
1. Scroll down the "Capabilities" list to "Time Sensitive Notifications" and tick the "Enable" box on the left.
1. Click "Save", then "Confirm".

Enabling the capability invalidates the existing provisioning profile for the main app; the build workflow normally regenerates it automatically. If "4. Build iAPS" still fails with `does not include Time Sensitive Notifications`, delete `AppStore_ru.artpancreas.TEAMID.FreeAPS.mobileprovision` from your Match-Secrets repository and build again.

## Create iAPS App in App Store Connect

If you have created a iAPS app in App Store Connect before, you can skip this section as well.

1. Go to the [apps list](https://appstoreconnect.apple.com/apps) on App Store Connect and click the blue "plus" icon to create a New App.
    * Select "iOS".
    * Select a name: this will have to be unique, so you may have to try a few different names here, but it will not be the name you see on your phone, so it's not that important.
    * Select your primary language.
    * Choose the bundle ID that matches `ru.artpancreas.TEAMID.FreeAPS`, with TEAMID matching your team id.
    * SKU can be anything; e.g. "123".
    * Select "Full Access".
1. Click Create

You do not need to fill out the next form. That is for submitting to the app store.

## Create Building Certficates

This step is no longer required. The Build function now takes care of this for you. It does not hurt to run it but is not needed.

Once a year, you will get an email from Apple indicating your certificate will expire in 30 days. You can ignore that email. When it does expire, the next time an automatic or manual build happens, the expired certificate information will be removed (nuked) from your Match-Secrets repository and a new one created. This should happen without you needing to take any action.

## Build iAPS!

1. Click on the "Actions" tab of your iAPS repository.
1. Select "4. Build iAPS". _Are you working on a previuos fork of iAPS and not seeing any GitHub workflows in the Actions tab? You may have to change the default branch so that it contains the .github/workflows files, or merge these changes into your default branch (typically `master`)._
1. Click "Run Workflow", select your branch, and tap the green button.
1. You have some time now. Go enjoy a coffee. The build should take about 15 minutes.
1. Your app should eventually appear on [App Store Connect](https://appstoreconnect.apple.com/apps).
1. For each phone/person you would like to support iAPS on:
    * Add them in [Users and Access](https://appstoreconnect.apple.com/access/users) on App Store Connect.
    * Add them to your TestFlight Internal Testing group.
