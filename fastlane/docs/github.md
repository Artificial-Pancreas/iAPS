
## Set Up Your iAPS GitHub Repository

### Generate a Personal Access Token (PAT)

If you've already got a **Personal Access Token (PAT)**, feel free to skip this step and reuse it. Keep in mind that GitHub doesn't let you view existing tokens; you can only regenerate them. Regenerating a token makes the old one invalid, so if you're using an existing token and don't know its value, it's best to create a new one.

To generate a new PAT:

* Give your token a recognizable name, like "FastLane Access Token."
* Change the expiration time from the default 30 days to **No Expiration**.
* Select the **`repo`** and **`workflow`** permission scopes. Without `workflow`, "5. Sync Upstream" cannot bring in iAPS updates that change the build workflows.
* Click **"Generate token."**
* **Copy the generated token immediately and save it somewhere safe.** You'll need this value as `GH_PAT` later.

If you reuse a token that only has `repo`, open it at https://github.com/settings/tokens, tick `workflow` and click **"Update token."** The token keeps its value, so the `GH_PAT` secret does not need to change.

---

### Fork the iAPS Repository

**Important:** You can only have one fork of the iAPS repository in your GitHub account. If you already have a fork, you can either continue using it or delete it and create a new one.

Follow these steps to fork the repository:

1.  **Fork** `https://github.com/Artificial-Pancreas/iAPS` into your GitHub account.
2.  If you are using an organization, do this step at the organization level, e.g., username-org. If you are not using an organization, do this step at the repository level, e.g., username/iAPS:
    * Go to Settings -> Secrets and variables -> Actions and make sure the Secrets tab is open. 
3. For each of the following secrets, tap on "New organization secret" or "New repository secret", then add the name of the secret, along with the value you recorded for it:
    * `TEAMID`
    * `FASTLANE_KEY_ID`
    * `FASTLANE_ISSUER_ID`
    * `FASTLANE_KEY`
    * `GH_PAT` (This is the token you generated earlier)
    * `MATCH_PASSWORD` (Just create a new, strong password for this)
4. If you are using an organization, do this step at the organization level, e.g., username-org. If you are not using an organization, do this step at the repository level, e.g., username/iAPS:
    * Go to Settings -> Secrets and variables -> Actions and make sure the Variables tab is open
4. Tap on "Create new organization variable" or "Create new repository variable", then add the name below and enter the value *true*. Unlike secrets these variables are visible and can be edited.
    * `ENABLE_NUKE_CERTS`
5.  **Optional: most people should skip this step.** Neither of the following is needed for a normal build. Only add them if you specifically need the behaviour described:
    * `APP_IDENTIFIER` (secret *or* variable) - the app's bundle identifier. **Leave it unset** (do not create the secret/variable) unless you are deliberately building with a non-default bundle id (for example a second, separate app). If you don't set it, the build automatically uses `ru.artpancreas.<your team id>.FreeAPS`, with your team id filled in for you - you do **not** need to create anything or type that value anywhere (in particular, do not paste `<your team id>` or `#{TEAMID}` literally, and do not include the extra symbols: `<>`, `${}`, etc; it is just a placeholder for your team id). If you *do* need a custom value, add it as a **secret** named `APP_IDENTIFIER` (preferred, because the bundle id contains your team id, which is best kept private); a repository **variable** of the same name is still supported as a fallback.
    * `BUILD_GROUP` (variable) - leave it unset unless you're labeling a distribution or build shared by multiple users.
    * `USE_XCODE_26` (variable) - set it to *true* **only if you use an Apple Watch Series 3**. iAPS is normally built with Xcode 27, which can no longer produce a watch app for watchOS 8, the last version the Series 3 supports. With this variable set, the "4. Build iAPS" workflow builds with Xcode 26 instead, and the watch app installs on a Series 3 again. Everyone else should leave it unset: newer watches work with the default build, and the Xcode 26 runners have been slower to start than the Xcode 27 ones. Delete the variable (or set it to *false*) to go back to the default.
      
---

### Keep Your Fork Up to Date

To synchronize your forked repository with the original iAPS repository:

1.  Go to the **"Actions"** tab in your iAPS repository.
2.  Select the **"5. Sync Upstream"** workflow.
3.  Click **"Run Workflow,"** choose the branch you want to maintain, and then tap the green button.

While most users will only need to sync one branch, you can repeat this process for any branch where these workflows are available. The workflow also runs daily at 03:00 UTC, and that daily run syncs your repository's **default branch** only; other branches are synced only when you run it by hand. GitHub turns off scheduled workflows in a fork that has had no activity for 60 days: if "5. Sync Upstream" stops running, open it in the Actions tab and enable it again.

If a sync finds changes in your branch that conflict with the iAPS branch, it stops without changing anything and the run fails with an explanation.

#### Turn Off Automatic Syncing

To turn off the daily sync, create a variable named `SCHEDULED_SYNC` with the value `false` (set it where you set `ENABLE_NUKE_CERTS`). Do this if you keep your own changes in your default branch, or if your default branch does not exist in the iAPS repository. Running "5. Sync Upstream" by hand always syncs.

"4. Build iAPS" builds your branch as it is and does not sync it first. To build the latest iAPS by hand, run "5. Sync Upstream" first; if the branch is listed in `AUTO_BUILD_BRANCHES`, the sync starts the build for you when it brings in new commits.

---

### Build Automatically After Each Update

"4. Build iAPS" runs whenever a branch of your fork changes, including when "5. Sync Upstream" brings in new commits. It only builds the branches you list in the `AUTO_BUILD_BRANCHES` variable:

1.  At the same level where you added `ENABLE_NUKE_CERTS` (organization or repository), go to Settings -> Secrets and variables -> Actions and open the Variables tab.
2.  Create a variable named `AUTO_BUILD_BRANCHES` and enter the branch names, separated by commas without spaces, for example *main* or *main,dev*.

Running "4. Build iAPS" by hand always builds, whether or not the branch is listed.

In the list of "4. Build iAPS" runs in the Actions tab:

* **green**: a new build was made and uploaded to TestFlight
* **cancelled (grey)**: the branch is not listed in `AUTO_BUILD_BRANCHES`, so nothing was built
* **red**: a build was attempted and failed
