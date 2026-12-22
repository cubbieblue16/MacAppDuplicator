# Self-update with Sparkle — Design

Date: 2026-12-22
Status: proposed; the decisions in §2 wait for the owner's confirmation
Target: the main app only, first shipped in 0.9.0. Extends `2026-10-09-macos-app-duplicator-design.md` (§2, §7, §9, §11). Implementation plan: `docs/superpowers/plans/2026-12-22-self-update.md`.

Statements here are marked by how far they are proven. **Checked** means it was built or run on 2026-12-22 with Xcode 27.2, Swift 6.4.2 and Sparkle 2.11.0. **Source** means it was read in Sparkle's 2.11.0 source or documentation, or an Apple header, and not run. **Open** means neither; §11 says how each one gets settled.

## 1. Goal

A user can update App Duplicator from inside the app: choose Check for Updates…, read what is new, click Install, and get the new version back on screen with shortcuts and settings intact. Nothing is downloaded or installed without that click, and by default the app contacts no server to look for updates.

Not in scope: updating shortcuts automatically after an app update, beta channels, delta updates, and a Mac App Store version.

## 2. Decisions to confirm

| # | Decision | Reason |
|---|---|---|
| D1 | Sparkle 2 through Swift Package Manager, pinned to exactly 2.11.0. | It is the standard updater for Developer ID apps. An exact pin means a release never picks up new updater code by accident. |
| D2 | Check for Updates… in the app menu always works. Automatic checking is a Settings toggle, off by default, with no permission prompt. No silent download or install. No system profile is sent. | Keeps "offline by default" true, and the user always sees what is about to be installed. |
| D3 | The feed is an `appcast.xml` asset on every GitHub release, read from `https://github.com/cubbieblue16/MacAppDuplicator/releases/latest/download/appcast.xml`. Download links in it are absolute, per-tag URLs. | No extra hosting, and the feed is published in the same step as the DMG it describes. |
| D4 | The update archive is the existing notarized, stapled DMG. The owner creates the signing key himself in his login keychain and keeps an exported backup. | One artifact to build and verify. The private key never passes through a script, an agent or the repository. |
| D5 | 0.9.0 is still installed by hand. Self-update works from the version after it. | Installed copies up to 0.8.3 contain no updater. |

This design adds the following to those decisions. They need the same confirmation:

| # | Addition | Reason |
|---|---|---|
| D6 | Turn on `SUVerifyUpdateBeforeExtraction` from 0.9.0. Leave the signed feed for later. | §7.2. |
| D7 | Delete Sparkle's two XPC services from the app. | They are only for sandboxed apps (Source), and it leaves two fewer programs to sign and notarize. |
| D8 | An update waits while the app is writing shortcuts or has a sheet open. | §5.3. |
| D9 | Store the signing key under its own keychain account, `mac-app-duplicator`, not Sparkle's default `ed25519`. | A second app signed on the same Mac cannot end up sharing or being confused with this key. |
| D10 | The feed is made by a new script, `Tools/make-appcast.sh`, not inside `release.sh`. | Release notes must exist first because they are embedded in the feed, and a notes edit should not require notarizing again. |
| D11 | Ship Sparkle's licence text inside the app. | The licence requires the notice in every copy, and the built framework does not contain one (Checked). |

**Fallback for D3.** If a real copy of the app cannot read the feed through GitHub's redirect, move the feed to a file on `main`: `SUFeedURL` becomes `https://raw.githubusercontent.com/cubbieblue16/MacAppDuplicator/main/appcast.xml`, `publish-release.sh` stops uploading the feed as an asset, and the release checklist gains a last step that commits and pushes `appcast.xml` after the release is public. Signing, enclosure URLs and app code do not change. The feed address is compiled into each version, so this choice must be final before 0.9.0 ships.

## 3. What the user sees

### 3.1 Menus

- **App menu:** Check for Updates… directly under About, above Check Profile Updates. It is greyed out while a check is already in progress.
- **Help menu:** the present Check for Updates… item becomes App Duplicator Releases. It still opens the GitHub releases page, as the manual route when an update cannot install.

### 3.2 Settings

A new Updates tab. General is already full.

- Toggle: **Automatically check for updates**, off.
- Caption: "When this is on, App Duplicator asks GitHub once a day whether a newer version exists. It never downloads or installs one until you click Install. When it is off, it looks only when you choose Check for Updates…."
- The version and build now running, and a Check Now button that does the same as the menu item.

Turning the toggle on starts a check within seconds if none was made in the last day, then one every 24 hours while the app is open (Source). Nothing runs when the app is closed.

### 3.3 The update window

Sparkle's standard window: the new version number, the installed version number, the release notes, and Install Update, Remind Me Later and Skip This Version. There is no "Automatically download and install" checkbox, because D2 turns that ability off (Source). After the download the user confirms the install and relaunch. The app quits, is replaced where it stands, and opens again.

macOS asks for an administrator password only when the user cannot write to the app or its folder (Source).

If the app is busy (§5.3), a banner at the bottom of the sidebar reads "Update ready. It installs when the current work is finished and open dialogs and file windows are closed."

### 3.4 When something goes wrong

| Situation | What the user sees |
|---|---|
| Already up to date | "You're up to date!" with the version number. |
| No network, or GitHub is down | Sparkle's error naming the failed address. Shown for a check the user asked for; a background check fails quietly. |
| Feed missing (404) | "A network error occurred while downloading …" with the status code (Source). Help > App Duplicator Releases still works. |
| Opened from the DMG | "macOS App Duplicator can't be updated because it was opened from a read-only or a temporary location", with advice to copy it to Applications (Source). |
| Opened from Downloads and translocated by macOS | "… can't be updated if it's running from the location it was downloaded to", with advice to move it to Applications (Source). |
| Download does not match its signature | Sparkle refuses the update and reports it as improperly signed. The installed app is untouched. |

These messages are Sparkle's own. The app does not replace them.

### 3.5 Privacy statement

README line 15 becomes:

> App Duplicator does not look for updates in the background unless you turn that on. App Duplicator → Check for Updates… asks GitHub whether a newer version exists, shows you what changed, and installs it when you click Install. Settings → Updates has a switch, off by default, that makes the same check once a day while the app is open. A check sends no information about you, your Mac or your shortcuts; like any web request it shows GitHub your IP address and the app's name and version.

The User-Agent is `<app name>/<version> Sparkle/2.11.0`, and with the toggle off starting the updater makes no request (Source). Sparkle's documentation has no blanket "nothing else is sent" statement; the live test in §9 watches the traffic.

## 4. App changes

### 4.1 Project

`App/project.yml`:

```yaml
packages:
  Sparkle:
    url: https://github.com/sparkle-project/Sparkle
    exactVersion: 2.11.0
```

plus `- package: Sparkle` in the app target's dependencies. XcodeGen and Xcode then embed `Contents/Frameworks/Sparkle.framework` without further settings, and the runtime search path is already right (Checked). `Package.swift` does not change, so `madctl`, Launcher and WebShell never link Sparkle (Checked with `otool -L`).

A last post-build phase, **Sign Sparkle**, removes the XPC services and signs what is left from the inside out: `Autoupdate`, `Updater.app`, then the framework. Xcode signs the app afterwards. Two details matter:

- The phase must list `Sparkle.framework` in `inputFiles`. Without it, an incremental build copied the framework again after the script ran. The XPC services and the original helper signatures came back, and the build and `codesign --verify --deep --strict` both still passed (Checked). With the line, four of four builds were right.
- Never use `--deep` or preserve entitlements. `Autoupdate` ships with an application identifier belonging to Sparkle's project (Checked), which must not survive into our signature.

### 4.2 Info.plist keys

Under `info.properties` in `App/project.yml`:

| Key | Value | Why |
|---|---|---|
| `SUFeedURL` | `https://github.com/cubbieblue16/MacAppDuplicator/releases/latest/download/appcast.xml` | D3 |
| `SUPublicEDKey` | the public key printed by `generate_keys` | Public, safe to commit |
| `SUEnableAutomaticChecks` | `false` | Off, and its presence also suppresses the permission prompt (Source) |
| `SUAllowsAutomaticUpdates` | `false` | No silent installs, and hides the checkbox |
| `SUEnableSystemProfiling` | `false` | The default, stated so that a test can assert it |
| `SUVerifyUpdateBeforeExtraction` | `true` | D6 |

`SUEnableInstallerLauncherService` and `SUEnableDownloaderService` stay unset: they turn on the XPC services that D7 deletes. `SUScheduledCheckInterval` stays at its default of one day.

### 4.3 Code

Three small types in `App/Sources/Services/`, all `@MainActor`:

- **`WorkTracker`** counts work that must not be cut off: `run(_:)` wraps an async operation, `isBusy` is true while any is running, and `onIdle` fires when the last one ends.
- **`UpdateGate`** holds the decisions, with no Sparkle import, so it can be unit tested: may the install go ahead now, keep the resume block if not, release it once when the app becomes idle, answer whether a quit is the updater's, and forget both when the update is aborted. `UpdateGate.forApp(watching:)` builds the app's gate, with the checks for sheets and modal panels, and watches for work and sheets ending. Tests pass it their own windows and notification centre.
- **`AppUpdater`** (`@Observable`, `NSObject`, `SPUUpdaterDelegate`) owns `SPUStandardUpdaterController`. It exposes `canCheckForUpdates`, `automaticallyChecks`, `isWaitingToInstall`, `start()` and `checkForUpdates()`.

`MacAppDuplicatorApp` owns one `AppUpdater` in `@State`, created with `startingUpdater: false`, and hands the gate and the updater's `start()` to `AppDelegate`. The delegate attaches the gate and calls `start()` in `applicationDidFinishLaunching`, once, so it does not depend on the main window appearing. The test host hands it nothing. A version of this wiring compiled under Swift 6 complete concurrency checking with no warnings, `@preconcurrency` or `nonisolated` (Checked). `canCheckForUpdates` is copied from Sparkle's key-value publisher, which delivers on the main thread, with `MainActor.assumeIsolated`.

The Settings toggle reads `updater.automaticallyChecksForUpdates` and writes it only when the user moves it. Sparkle stores the value itself. The app keeps no second copy, since two copies would drift.

**Unit-test host.** `AppUpdater(isEnabled: false)` creates no Sparkle object at all. Not starting it would not be enough: Sparkle writes to the app's real preferences, which the test host must never touch. The app's tests ran in this arrangement (Checked).

**`ReleaseLinks`** stays, used by the renamed Help item.

### 4.4 Documentation inside the app

The Known Limitations entry `updates-manual` keeps its place and its id (the count stays 37) and becomes:

- Title: "Updates are installed only when you ask"
- Detail: "App Duplicator looks for a newer version of itself when you choose Check for Updates…, or once a day if you turn that on in Settings > Updates. It never installs one by itself. It has to be in a folder you can write to, such as Applications; it cannot update itself while running from the disk image. Updating keeps your shortcuts and settings. It does not rebuild your shortcuts. An update you accept waits until running work, such as Rebuild All, an export or a deletion, has finished and open dialogs and file windows are closed. Unsaved changes in the shortcut editor are not protected: save them first, or they are lost when the app relaunches, as they are when you quit."

The main design document changes where it says the opposite: §2 "Offline by default", the "Sparkle deferred" line in §7, the release bullet in §9 and the matching text in §11.

## 5. Effect on shortcuts

### 5.1 Existing shortcuts stay trusted

A shortcut is recognised as this install's own by a token stored in the app's preferences (`MADInstallToken` in `com.mikekuta.MacAppDuplicator`), plus the identity selected for signing shortcuts. Neither depends on the app's own path, version or code signature. An in-place update keeps the bundle identifier and preferences, so every shortcut stays the user's own and nothing needs approving again.

It follows that **the bundle identifier must never change in an update**. A changed identifier would start with empty preferences, and every shortcut would appear as one made elsewhere. `make-appcast.sh` and `publish-release.sh` check it.

### 5.2 Running shortcuts, helpers and Rebuild All

Each shortcut holds its own copy of Launcher or WebShell. Updating the app replaces only the copies inside the app. Running shortcuts and their helpers are not stopped, and existing shortcuts keep their old launcher until they are rebuilt.

Rebuild All suggests a rebuild only when `ShortcutConfig.currentEngineVersion` increases. It has been 1 since the first release. With self-update, users will move between versions without reading much, so the release checklist gains a rule: **if Launcher or WebShell behaviour changed since the last release, increase `currentEngineVersion`.** Whether an earlier release should have done so is an existing question that this work does not answer.

### 5.3 Not interrupting work

Writing one shortcut is atomic and runs on the main thread, so a quit cannot land in the middle of it. The longer operations run in the background: Rebuild All, trusting earlier shortcuts, exporting a copy, deleting with data, and removing web data. Being cut off there would leave a job half done.

Open sheets and modal panels are a second case, for two reasons:

- AppKit refuses to quit an app while a sheet with the default setting is open, without asking the app's delegate (Source: `preventsApplicationTerminationWhenModal` in `NSWindow.h`). An update started with the New Shortcut wizard open would therefore seem to do nothing.
- The app's "Choose…" file panels run with `runModal()`. That attaches no sheet and the main actor keeps running, so an install could start under one. A quit that arrives then is dropped without asking the delegate, and is not sent again when the panel closes (Checked with a small AppKit program).

The rule: **busy** means a tracked operation is running, any window has an attached sheet, or a modal window is up (`NSApp.modalWindow`).

1. When the user confirms the install, Sparkle calls `updater(_:shouldPostponeRelaunchForUpdate:untilInvokingBlock:)`. If busy, the gate keeps the block and shows the banner. When the last operation ends or the last sheet closes (`NSWindow.didEndSheetNotification`), it looks again half a second later and calls the block once. No notification arrives when a panel closes, so while a modal window is up and an install or the updater's quit is pending, the gate keeps looking at the same interval. With nothing pending it does not poll. Until the block runs, Sparkle's update window stays open and its Install button does nothing more.
2. Sparkle asks that only once per update (Source), so work that starts in the short time before the quit needs a backstop. `updaterWillRelaunchApplication` marks the coming quit as the updater's. While that mark is set and a tracked operation runs, the app delegate's `applicationShouldTerminate` answers `.terminateCancel`, and the gate calls `NSApp.terminate(nil)` when the app is idle (no work, sheet or modal window). Sparkle's installer waits for the app to exit, however long that takes, so a delayed quit does not break the update (Source).
3. `updater(_:didAbortWithError:)` drops a held install and the mark, so that a failed update cannot quit the app later. Sparkle calls it when an update session ends with an error, "no update found" and a cancelled authorisation included (Source: `SPUUpdater.m`).

A panel can also open after `updaterWillRelaunchApplication` but before the quit arrives, and it drops the quit. So the gate always looks half a second after that call: an app that is still running and idle quits then, and otherwise the gate waits as in 2. Quitting this way does no harm when Sparkle's own quit is merely late, because the installer already has the request to relaunch (Source: `AppInstaller.m`).

`.terminateLater` is not used, because it runs a modal loop while the work being waited for also needs the main thread. An ordinary Quit behaves exactly as it does today.

Unsaved edits in the shortcut editor are lost when the app relaunches, as they are with Quit today. This design does not change that (§11, Q6).

## 6. Release pipeline

```
release.sh           build, sign, notarize, staple, verify the DMG      owner's certificate + notary profile
git tag, notes file
make-appcast.sh      previous feed + new DMG + notes -> dist/appcast.xml   owner's update key
publish-release.sh   verify everything again, push the tag, create the release with both files
```

### 6.1 `build-app.sh` and `test-app.sh`

- Pass `-packageAuthorizationProvider netrc` to `xcodebuild`. Without it, the first package download hung for seven minutes on a keychain prompt for a saved GitHub login (Checked).
- Save the root `Package.resolved` before `xcodebuild` and put it back on every exit. `xcodebuild` adds Sparkle's pin to that tracked file and the next plain `swift build` removes it (Checked), which would leave the tree dirty and make `publish-release.sh` refuse. Committing the pin with "use only resolved versions" flags was tried too; it breaks after any plain `swift build` or `swift test` (Checked).
- In place of the committed pin, `build-app.sh` checks that the Sparkle checkout is at commit `bef2743ccad93e1c04e70c44cd80252d90d2637f` (tag 2.11.0). A moved tag stops the build. Sparkle's own manifest pins the checksum of the binary it downloads.
- Without `--identity`, pass `ENABLE_HARDENED_RUNTIME=NO`. A hardened, ad hoc signed program refuses to load an ad hoc signed Sparkle, even with `get-task-allow` (Checked with a small test program), so an ad hoc Release build would otherwise crash at launch. Debug is unaffected because Xcode already drops the hardened runtime there. Never fix this with the `disable-library-validation` entitlement: it would weaken the shipped app.

Opening the project in Xcode still changes `Package.resolved`; `git restore Package.resolved` undoes it. The README says so.

### 6.2 `release.sh`

- **Build number.** Refuse unless `CURRENT_PROJECT_VERSION` is a whole number greater than the one at the newest `v*` tag. Sparkle compares only this number.
- **Update keys.** Refuse if the built app's `SUFeedURL` is not the expected address or `SUPublicEDKey` is missing or does not decode to 32 bytes.
- **Sparkle's nested code.** Fail if either `XPCServices` path exists. For `Autoupdate`, `Updater.app` and `Sparkle.framework`, run `check_signature`.
- **`check_signature`** keeps its two tests (exactly one `Timestamp=`, no `get-task-allow`) and gains two for everything it checks: the hardened runtime flag, and `TeamIdentifier=4NQ2UVJ4EZ`. This catches §4.1's silent re-copy before notarization does.

The dry run prints the new checks. The verdict steps at the end do not change.

### 6.3 `make-appcast.sh` (new)

```
Tools/make-appcast.sh <dmg> --notes <file> (--previous <appcast.xml> | --fetch-previous | --first)
                      [--account mac-app-duplicator] [--ed-key-file <file>] [--output dist/appcast.xml]
                      [--rotate-key] [--dry-run]
```

1. Remove a feed left at the output path by an earlier run (not the `--previous` file), so that it cannot stand in for this run.
2. From the app inside the DMG, mounted read-only, read and check the bundle identifier, the version (digits and dots), the build (a number), `SUFeedURL` and `SUPublicEDKey`. The DMG's file name may hold only letters, digits and `. _ + -`, because GitHub renames other characters.
3. Get the previous feed. `--fetch-previous` downloads it from `SUFeedURL`, and a failed download is an error. Only `--first` starts an empty feed, so a network fault can never silently drop the history. `--first` is refused unless that address answers 404 **and** no published (non-draft) release has an `appcast.xml`, which it asks `gh`.
4. **Signing key** (`Tools/update-checks.sh`): refuse an app whose `SUPublicEDKey` differs from the one in `App/project.yml` at the newest other `v*` tag that has a key, or at the newest release listed in the previous feed that has one. `--rotate-key` accepts the change. With no tag holding a key, this is the first release with one.
5. In a new temporary folder put exactly three files: the DMG, the notes with the DMG's base name and `.md`, and the previous `appcast.xml`. The tool rewrites the link of every archive it finds there, so older DMGs must not be present.
6. Run:

```
.build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_appcast \
  --account mac-app-duplicator --embed-release-notes --maximum-deltas 0 --maximum-versions 0 \
  --download-url-prefix https://github.com/cubbieblue16/MacAppDuplicator/releases/download/v<version>/ \
  --link https://github.com/cubbieblue16/MacAppDuplicator <folder>
```

`--maximum-versions 0` keeps every older release in the feed; the default keeps three.

7. Check the result with `Tools/verify-appcast.swift` (§6.4), then write `dist/appcast.xml`.

A two-release run with a throwaway key and DMGs kept the older item with its own link, signature and notes, and put the new one first (Checked). `generate_appcast` also succeeds in two cases that would break updates (Checked), which is why step 7 is required:

- **Wrong signing key:** it prints a warning, exits 0 and writes the item with no signature.
- **Build number not increased:** it exits 0 and overwrites the previous release's link.

`--ed-key-file` exists for tests with throwaway keys. The owner's key is read from the keychain, and macOS may ask for permission.

### 6.4 `verify-appcast.swift` (new)

A small CryptoKit and Foundation script, run with `xcrun swift`, that needs no private key. Given the feed, DMG, public key, version, build and expected URL, it fails unless:

- exactly one item has this build, and no item has a higher one;
- its short version, enclosure URL and length are right;
- its `sparkle:edSignature` verifies over the DMG's bytes with the given public key;
- with `--previous <file>`, the new build is higher than every build in that feed, and every one of those is still there exactly once, with the same enclosure URL, length and signature;
- every enclosure URL in the feed is an `https://github.com/cubbieblue16/MacAppDuplicator/releases/download/` URL.

`make-appcast.sh` and `publish-release.sh` both use it, with the public key read from the app inside the DMG.

### 6.5 `publish-release.sh`, including TOOLS-1

```
Tools/publish-release.sh <tag> <dmg> --notes <file> --appcast <appcast.xml> [--title <title>]
                         [--rotate-key] [--dry-run]
Tools/publish-release.sh <tag> <dmg> --appcast <appcast.xml> --verify-only [--dry-run]
```

It gains a required `--appcast <file>`, whose name must be `appcast.xml`. The DMG must be named `macOS-App-Duplicator-<tag without the v>.dmg`. Before this change it published any file it was given. **TOOLS-1: it must refuse a DMG that is not notarized, stapled and accepted by Gatekeeper.** All of these run before the tag is pushed, and there is no option to skip them (`--rotate-key` relaxes only check 5):

1. `xcrun stapler validate <dmg>`
2. `spctl --assess --type open --context context:primary-signature -v <dmg>`, and `codesign --verify <dmg>`
3. Mount read-only; there is exactly one `.app`, not a symbolic link. On it: `xcrun stapler validate`, `spctl --assess --type execute -v`, and `codesign --verify --deep --strict`. The DMG and the app are signed by team `4NQ2UVJ4EZ`
4. The app's bundle identifier is `com.mikekuta.MacAppDuplicator`, its version equals the tag without the `v`, its `SUFeedURL` is the expected address, and it has a numeric build and a `SUPublicEDKey`
5. The signing key check of §6.3 step 4, against the feed published now. It also refuses when that feed lists a release whose tag is not in this repository
6. `verify-appcast.swift` passes, with the expected URL built from the tag and the DMG's file name, and with the published feed as `--previous`

For checks 5 and 6 the script fetches the published feed from `SUFeedURL` itself. A 404 is accepted only if no published release, prereleases not counted, has an `appcast.xml`; any other answer but 200 is an error.

The volume is unmounted on every exit. Then the tag is pushed and `gh release create` receives the DMG and `appcast.xml` in one command, with `--latest`. `gh` makes a draft, uploads both files and only then publishes (its own help text), so users never see a release with one of them missing. A release without the feed would break updates for everyone from the moment it became latest. If `gh release create` fails, the script says how to tell a published release, a draft and nothing apart.

After publishing, the script downloads the feed from `SUFeedURL` and the DMG from the feed's link and compares SHA-256 with the local files. A mismatch exits 1 with instructions. `--verify-only` repeats just this comparison and publishes nothing.

**Standing rule:** every release marked latest must carry `appcast.xml`. A release made by hand on the GitHub website breaks it.

### 6.6 A bad release

Do not delete it and hope. Users who already installed it cannot go back, because Sparkle never offers a lower build number. Publish a fix with a higher build number. To stop further installs in the meantime, mark the bad release as a prerelease on GitHub: GitHub's "latest" should then fall back to the release before it, with its own feed, and other users are told they are up to date. Confirm that the Latest badge moved. The next feed is built from the one then published, so it does not list the withdrawn release, and `release.sh` still requires a build number above the withdrawn one while its tag exists.

## 7. Security

### 7.1 What the signature protects

The EdDSA key signs each DMG. The matching public key is inside the installed app.

| An attacker who has | Can |
|---|---|
| only the GitHub account, or only the network | withhold updates or offer an older feed. Cannot get a changed DMG installed. |
| the update key and the GitHub account | push an update to users of the app |
| the Developer ID certificate and the GitHub account | also push an update |

The last row follows from how Sparkle lets a lost key be replaced: it accepts an update if the EdDSA signature **or** the Apple code signature matches the installed app (Source). The certificate therefore needs the same care as the key.

### 7.2 `SUVerifyUpdateBeforeExtraction` now, signed feed later

By default Sparkle unpacks the download first and checks it afterwards. With this key it checks first, so an unverified DMG is never mounted. It costs nothing here, because every DMG is EdDSA signed, and Developer ID signed, notarized and stapled, which also keeps key replacement possible (Source). It does not change the table above. Turn it on in 0.9.0.

A signed feed (`SURequireSignedFeed`) would also protect the release notes and stop an old feed being replayed. It makes every feed edit a signing step and adds a way for a correct release to fail. Consider it after two releases have updated cleanly.

### 7.3 Creating and backing up the key (owner only)

After a build that includes Sparkle, in the repository:

```bash
BIN=.build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin
$BIN/generate_keys --account mac-app-duplicator            # creates the key in the login keychain
$BIN/generate_keys --account mac-app-duplicator -p         # prints the public key, for project.yml
umask 077
$BIN/generate_keys --account mac-app-duplicator -x "$HOME/mad-update-key-backup"
```

Attach that file to an entry in the password manager, save the entry's copy back to a second file, compare the two with `cmp`, then delete both. The backup must **not** go into the repository, a synced notes folder, iCloud Drive, Desktop or Documents if they sync, a chat, or an agent's brief. Only the public key is ever pasted anywhere. To restore on another Mac: `generate_keys --account mac-app-duplicator -f <file>`.

### 7.4 Losing or replacing the key

- **Lost, no backup:** create a new key under a new account name, put its public key in `project.yml`, and release with the same Developer ID certificate, passing `--account <new name>` to `make-appcast.sh` and `--rotate-key` to both `make-appcast.sh` and `publish-release.sh`, which otherwise refuse the changed key (§6.3 step 4). Installed copies accept the DMG by its Developer ID signature, then use the new key (Source).
- **Stolen:** do the same at once. Copies that have not updated still trust the old key, so secure the GitHub account first.
- **Never change the key and the Developer ID certificate in the same release.** Nothing would then link the new version to the old one, and every installed copy would need a manual download.
- **Certificate renewal** in the same team is expected to work because Sparkle's pre-check compares teams (Source). Still, renew it in a release that keeps the update key.

## 8. Unit and script tests

- `WorkTrackerTests`: nested and overlapping work, a throwing operation still ends its count, `onIdle` fires once.
- `UpdateGateTests`: idle means no delay; busy keeps the block and calls it exactly once; an open sheet counts as busy, and so does a modal window, which is re-checked until it closes and only while something is pending; work that starts after the block ran cancels only a quit marked as the updater's; an ordinary quit is never affected; an abort drops the held block and the mark.
- `AppDelegateTests`: the gate built by `UpdateGate.forApp`, with a real `WorkTracker` and stand-in windows, attached by the real `AppDelegate` at launch; the updater is started once.
- `AppUpdaterTests` also asserts the four delegate selectors Sparkle looks for.
- `AppUpdaterTests`: a disabled updater reports `canCheckForUpdates == false`, ignores every call and writes no `SU*` preference.
- `UpdateConfigurationTests`: reads the test host's Info.plist and asserts every value in §4.2 and that the two XPC keys are absent.
- `KnownLimitationsTests` and `ReleaseLinksTests` follow the new wording.
- `Tools/tests/release-scripts.sh`: refusals for each check in §6.2 to §6.5 using stand-in tools; the feed checker against a throwaway key (good, unsigned, wrong key, wrong length, wrong URL, build not increased, an older item dropped or changed); dry runs still run no build, signing, notary, disk-image or network tool.

## 9. Update tests with the real installer

Both need the owner present, because they launch real apps.

**Stage A, local, before any release.** Two throwaway ad hoc builds, 0.9.0 (12) and 0.9.1 (13), with the bundle identifier `com.mikekuta.MacAppDuplicator.updatetest`, a throwaway EdDSA key, `NSAllowsLocalNetworking`, and a feed on `http://127.0.0.1:8765/`. The separate identifier keeps the real app's preferences out of it. The test app still reads the real shortcut library, sees those shortcuts as made elsewhere, and must not be used to change them. It covers the update window, install and relaunch, the toggle, the busy and open-sheet cases, a tampered DMG, a missing feed, a feed behind two redirects, and running from the DMG.

**Stage B, signed, before 0.9.0.** Two notarized builds with the real identifier and the real key, published as a GitHub **prerelease** (never "latest") with their own feed. Only this proves that notarization accepts the re-signed Sparkle, that the hardened app loads it, and that Sparkle reads a feed through GitHub's asset redirect. The test copy goes in a temporary folder, not over the installed app. These DMGs are valid updates to anyone holding the key, so the real 0.9.0 must have a higher build number than both, and the prerelease is deleted afterwards.

**What done means:**

- *0.9.0:* installed by hand from GitHub; Check for Updates… reads the live feed and says it is up to date; no update traffic with the toggle off.
- *The release after it (0.9.1):* a 0.9.0 installed from GitHub updates to 0.9.1 through the app with one Install click. The new version is running, `spctl` accepts it, all shortcuts are still the user's own with no new review prompt, a shortcut that was running is still running, and the toggle keeps its setting. Self-update is not called finished before this passes.

## 10. Risks

| Risk | Answer |
|---|---|
| Installed copies are stranded by a wrong public key, feed address or bundle identifier in 0.9.0. No update can repair it. | Unit test on the plist, checks in all three scripts, and stage B before 0.9.0. This is the largest risk. |
| A release goes out without a usable feed. | One `gh release create` with both files, checks before the push, and a download comparison after it. |
| Notarization rejects Sparkle's helpers. | Fail-closed checks in `release.sh`; stage B notarizes before the release day. |
| The key is lost. | Backup, and replacement through the Developer ID certificate. |
| A macOS 26 user hits "Failed to create installation cache directory" (Sparkle discussion 2881, still open upstream). | Reported against 2.9.x. Watch for it in both stages; the manual download remains. |

## 11. What is settled and what is open

Settled on 2026-12-22 (items the research had marked unverified or inferred):

- XcodeGen and Xcode embed the framework from the package entry alone. Checked.
- The delegate and controller compile in Swift 6 mode without workarounds. Checked.
- The signing tools are in `.build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/`. Checked.
- The feed carries older items forward with only the new DMG present. Checked.
- Disabling the updater in a test host has no documented recipe. Not creating the controller works. Checked.
- GitHub serves `releases/latest/download/<asset>` by redirects that stay on HTTPS. Checked with the current DMG; `appcast.xml` is a 404 until the first release that has one.

Open:

| # | Question | Settled by |
|---|---|---|
| Q1 | Does Sparkle read the feed through that redirect? Its source uses an ordinary download with no redirect or file-type rule. | Stage A (two local redirects), stage B (GitHub's asset redirect), then 0.9.0 live for the exact `latest` address |
| Q2 | Is a Developer ID build with the re-signed Sparkle notarized, and does it launch? | Stage B |
| Q3 | Do install, relaunch, and the busy and open-sheet delays work in the real app? | Stage A |
| Q4 | Does the macOS 26 cache-directory error affect this app? Its cause is not known. | Stages A and B |
| Q5 | Is anything sent beyond the feed and download requests? | Traffic watched in stage A |
| Q6 | Should an update also wait for unsaved edits in the shortcut editor? Recommended: no for 0.9.0, to match Quit. | Owner |
| Q7 | Does an ad hoc Release build crash without the §6.1 change? Inferred from a test program; the change is needed either way. | Stage A builds |
