# Build iAPS with Xcode Cloud

Apple can build iAPS from your fork at GitHub and send it to TestFlight. This is called Xcode Cloud. It is included with a paid Apple Developer account (25 hours a month; one iAPS build uses well under an hour), and it does not use GitHub's Macs.

Use it if your GitHub builds fail with "The job was not acquired by Runner of type hosted even after multiple attempts". That message means GitHub had no Mac free; nothing is wrong with your fork or your secrets.

**This method is new.** If a step does not match what you see, ask in the iAPS Discord.

## What You Need

* A paid [Apple Developer account](https://developer.apple.com)
* A GitHub account with a fork of [iAPS](https://github.com/Artificial-Pancreas/iAPS)
* A Mac with a current Xcode, **once**, to create the Xcode Cloud workflow. The Mac does not build the app, so it can be a borrowed one. After the setup you start builds from a browser or your phone.

No secrets, certificates or API keys are needed. Xcode Cloud signs the app itself.

## Before You Start

* **Install over the app you have.** Do not delete iAPS from your phone. Use the same Apple Developer account as before, and your settings, pump and CGM stay as they are.
* **Do not build both ways.** If you also build with GitHub, both builds can get the same build number and TestFlight refuses the second one. In your fork open **Actions**, choose **4. Build iAPS**, open the **...** menu and choose **Disable workflow**.
* **Turn off Automatic Updates in TestFlight** on every phone that gets your builds, so a new build is installed only when you choose.
* **A build expires after 90 days.** Build again before then.

## Set Up, Once

### 1. Update Your Fork

Open your fork at GitHub, choose the `dev` branch, click **Sync fork**, then **Update branch**. The branch you start a build from must contain the `ci_scripts` folder; today that is `dev`. You can still build another branch, see [Choose the Branch to Build](#choose-the-branch-to-build).

If your fork has no `dev` branch: click the branch menu, type `dev`, and create it from `Artificial-Pancreas/iAPS` `dev`.

### 2. Check Your Identifiers

If you have built iAPS with GitHub before, skip this step: they exist.

Otherwise open [Identifiers](https://developer.apple.com/account/resources/identifiers/list) and add them. `TEAMID` is your team ID, shown at the upper right of that page.

| Identifier | Capabilities |
|---|---|
| `ru.artpancreas.TEAMID.FreeAPS` | App Groups, HealthKit, NFC Tag Reading, Time Sensitive Notifications |
| `ru.artpancreas.TEAMID.FreeAPS.watchkitapp` | App Groups, HealthKit |
| `ru.artpancreas.TEAMID.FreeAPS.watchkitapp.watchkitextension` | App Groups, HealthKit |
| `ru.artpancreas.TEAMID.FreeAPS.LiveActivity` | App Groups |

Add the App Group `group.com.TEAMID.loopkit.LoopGroup` (under **App Groups**; it may exist already if you build Loop or Trio), then edit each identifier and assign that group to it.

### 3. Create the Workflow, on the Mac

1. Clone your fork and open the folder:

    ```bash
    git clone --branch dev --recurse-submodules https://github.com/YOUR_GITHUB_NAME/iAPS.git
    cd iAPS
    ```

1. Tell Xcode your team, so it finds the right app. Replace `TEAMID`:

    ```bash
    echo "DEVELOPER_TEAM = TEAMID" > ConfigOverride.xcconfig
    ```

1. Open `FreeAPS.xcworkspace` in Xcode, sign in with your Apple Developer account (**Xcode**, **Settings**, **Accounts**), and choose the scheme **FreeAPSWorkspace** at the top of the window
1. Choose **Integrate**, then **Create Workflow...** (in older Xcode: **Product**, **Xcode Cloud**, **Create Workflow...**)
1. Choose the product **FreeAPS** and continue
1. Before you finish, click **Edit Workflow...** and set it as in [Workflow Settings](#workflow-settings)
1. Continue: grant Xcode Cloud access to your fork at GitHub when asked (choose **Only select repositories** and your `iAPS` fork), and let Xcode create the app in App Store Connect if you never had one
1. Do not start a build yet

### Workflow Settings

| Section | Setting |
|---|---|
| General | Name: `TestFlight` |
| Environment | Xcode: **Latest Release**, macOS: **Latest Release**; turn on **Clean** |
| Start Conditions | Delete the condition that is there. Without one, a build starts only when you start it |
| Actions | One action, **Archive**: scheme **FreeAPSWorkspace**, platform **iOS**, Deployment Preparation **TestFlight (Internal Testing Only)** |
| Post-Actions | **TestFlight Internal Testing**, with the group that should get the builds |

The variables in [Choose the Branch to Build](#choose-the-branch-to-build) and [Other Variables](#other-variables) go in **Environment**, under **Environment Variables**.

### 4. Set the Build Number

Skip this if iAPS was never in your TestFlight.

Xcode Cloud counts builds from 1, and TestFlight refuses a number it has seen. In the TestFlight app, note the highest build number of your iAPS (the number in parentheses). In [App Store Connect](https://appstoreconnect.apple.com/apps) open iAPS, then **Xcode Cloud**, **Settings**, **Build Number**, and set the next build number to a higher one.

## Start a Build

You can do this in a browser, on any device.

1. Open [App Store Connect](https://appstoreconnect.apple.com/apps) and your iAPS app, then **Xcode Cloud**
1. Choose the workflow **TestFlight** and click **Start Build**
1. Choose the branch `dev` and start

The build takes 15 to 40 minutes. Then it appears in the TestFlight app. If this is your first build, Apple emails you an invitation first; accept it on your phone.

To get a newer iAPS later: sync your fork, then start a build the same way.

## Choose the Branch to Build

There are two ways.

**Choose it when you start the build.** The list in **Start Build** shows the branches of your fork. This works for every branch that contains the `ci_scripts` folder.

**Or set `IAPS_BRANCH` in the workflow.** Edit the workflow, and under **Environment**, **Environment Variables** add `IAPS_BRANCH` with the branch name, for example `main` or `alpha`. Then start the build from `dev` as usual. Xcode Cloud replaces the code with that branch before it builds. Use this for a branch that has no `ci_scripts` folder yet, or to keep one workflow that always builds the same branch.

| Variable | Value | Meaning |
|---|---|---|
| `IAPS_BRANCH` | a branch name, such as `main` | Build this branch instead of the one the build was started from |
| `IAPS_REPOSITORY` | `owner/name`, such as `Artificial-Pancreas/iAPS` | Take `IAPS_BRANCH` from this repository at GitHub instead of your fork. Use it when your fork does not have the branch |

* Without `IAPS_REPOSITORY`, the branch comes from your fork, as it is there. Sync it first.
* With `IAPS_REPOSITORY = Artificial-Pancreas/iAPS`, you always build the newest code of that branch, without syncing. Changes you made in your fork are not included.
* If the branch cannot be found, the build fails and says so. It never builds other code instead.
* The app shows the branch and commit it was built from in **Settings**. Check it after you install.
* Remove the variable to go back to the branch you choose in **Start Build**.

## Other Variables

These match the repository variables of the GitHub build. Most people need neither.

| Variable | Meaning |
|---|---|
| `APP_IDENTIFIER` | A bundle identifier other than `ru.artpancreas.TEAMID.FreeAPS`. The Xcode Cloud workflow belongs to one app, so create the workflow with the same identifier: add `BUNDLE_IDENTIFIER = your.identifier` to `ConfigOverride.xcconfig` in step 3 |
| `BUILD_GROUP` | Text shown as the build's group in the app |

## Crash Report Symbols

After the build, `ci_post_xcodebuild.sh` sends the build's symbol tables to open-iaps.app, as the GitHub build does. With them, a crash report from this build shows function names and not bare addresses. This matters only if **Send crash reports** is turned on in the app.

What is sent for each binary: its name and UUID, the branch and commit, the version and build number, and the list of function names with their addresses. No user data and no source code. The site keeps the tables only for commits of the iAPS `main` and `dev` branches.

This step never fails the build. To send nothing, add the environment variable `UPLOAD_SYMBOLS` with the value `false` to the workflow.

## If Something Goes Wrong

* **The build fails in "Run ci_post_clone.sh script".** Open the build, then **Logs**, and read the lines that start with `error:`. They say what to change.
* **The build fails while signing or exporting.** An identifier or a capability from step 2 is missing, or the App Group is not assigned to every identifier.
* **The build succeeds but is not in TestFlight.** Check that the workflow has the post-action **TestFlight Internal Testing** with a group that you are in, and that the build number is higher than every earlier one (step 4).
* **There is no `ci_post_clone.sh` step in the log.** The branch you started from has no `ci_scripts` folder. Start from `dev`, and set `IAPS_BRANCH` for the branch you want.
* **Apple emails you about "one or more issues" with Macs or Apple Vision Pro.** You can ignore it; iAPS is made for iPhone.
