# Self-update with Sparkle Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** From 0.9.0 on, App Duplicator can update itself when the user asks, and the release scripts cannot publish a DMG or feed that would fail notarization or strand installed copies.

**Architecture:** Sparkle 2.11.0 is linked only by the app target. A thin `AppUpdater` owns Sparkle's standard controller; the decisions about waiting for work live in `UpdateGate` and `WorkTracker`, which do not import Sparkle. `release.sh` checks the nested signatures, a new `make-appcast.sh` produces the signed feed, and `publish-release.sh` verifies everything before it pushes a tag.

**Tech Stack:** Swift 6 (complete concurrency), SwiftUI, AppKit, Sparkle 2.11.0 through SwiftPM, XcodeGen, bash 3.2, CryptoKit, XCTest, `gh`.

**Design:** `docs/superpowers/specs/2026-12-22-self-update-design.md` ("the spec"). Read it before any task.

## Global Constraints

- Do not start Task 1 until the owner has confirmed the spec's §2 decisions. Task 7 needs no confirmation and does not depend on Sparkle.
- `com.mikekuta.MacAppDuplicator`, the feed address and the key account `mac-app-duplicator` are fixed values. Never vary them outside the rehearsal builds of Tasks 9 and 10.
- Only the owner runs `generate_keys`, `sign_update`, `generate_appcast` with the real key, `notarytool`, `Tools/release.sh`, `Tools/notarize.sh`, `Tools/make-dmg.sh` and `Tools/publish-release.sh` for real. Doers use `--dry-run`, stand-in tools and throwaway key files.
- Never print, log or commit a private key, codesign identity hash, certificate fingerprint, Apple ID or password. Name the identity only as `Developer ID Application: Cubbieblue16 (4NQ2UVJ4EZ)`. Never paste whole `codesign -dvv` output; grep single fields.
- No `--deep` when signing, no `disable-library-validation`, no `--preserve-metadata`.
- Swift: no new `try?`, empty `catch`, `@unchecked Sendable`, `nonisolated(unsafe)` or `swiftlint:disable`. XCTest only.
- Scripts: `#!/usr/bin/env bash` for new ones, bash 3.2, `set -euo pipefail`, `usage()`, exit 64 for bad arguments, 69 for a missing tool, 1 for a failed check, `--help`, mode 755.
- Never commit `dist/`, a `.dmg`, a `.zip`, `Package.resolved` with a Sparkle pin, or a LICENSE file for this repository. (Sparkle's own licence text in Task 1 is required.)
- Do not edit `docs/acceptance/`. Never `git reset --hard`, `git clean`, `git stash drop` or `git checkout -- <path>`; discard with `git restore <path>`.
- Do not launch the app or touch `~/Applications/App Duplicator/` or `~/Library/Application Support/App Duplicator/` outside Tasks 9 to 12.

## Implementer contract

- Work in your own worktree and branch. One commit per task unless the task says otherwise, subject in the style of `git log`, the repository's existing identity, no `Co-Authored-By` trailer. Do not push.
- Append commands and raw output to the evidence file your brief names, at least every 10 minutes, ending with a "Problems" section.
- Builds are blocking foreground commands. No sleep polling.
- Do only the task. Report anything else you find.
- Report in at most 8 lines: status, commit, tests with counts, anything the reviewer must check.

## Inputs and conventions

| Fact | Value |
|---|---|
| Current release | 0.8.3 (11), tag `v0.8.3` |
| Sparkle 2.11.0 commit | `bef2743ccad93e1c04e70c44cd80252d90d2637f` |
| Tools after a build | `.build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/` |
| Feed | `https://github.com/cubbieblue16/MacAppDuplicator/releases/latest/download/appcast.xml` |
| DMG URL | `https://github.com/cubbieblue16/MacAppDuplicator/releases/download/v<version>/macOS-App-Duplicator-<version>.dmg` |

Commands used as checks (record the starting counts in Task 1; they were not measured for this plan):

```bash
Tools/build-app.sh | tail -1
Tools/test-app.sh 2>&1 | grep -E "Executed [0-9]+ tests|TEST (SUCCEEDED|FAILED)" | tail -2
Tools/test-app.sh -only-testing:MacAppDuplicatorTests/<Class>
swift test --filter DuplicatorCoreTests 2>&1 | grep -E "Executed [0-9]+ tests" | tail -1
Tools/tests/release-scripts.sh 2>&1 | tail -1
git status --porcelain
```

## Order and owners

| Task | Needs | Who |
|---|---|---|
| 1 Sparkle in the build | spec confirmed | doer |
| 2 Create the update key | 1 | **owner** |
| 3 Work tracking and the gate | none | doer |
| 4 Updater, menus, settings | 1, 2, 3 | doer |
| 5 Words: README, limitations, main design | 4 | doer |
| 6 `release.sh` checks | 1 | doer |
| 7 `publish-release.sh` refuses a bad DMG (TOOLS-1) | none; can ship on its own | doer |
| 8 Feed scripts and publishing the feed | 6, 7 | doer |
| 9 Rehearsal A, local | 4, 8 | doer prepares, **owner present** |
| 10 Rehearsal B, signed prerelease | 5, 9 | **owner** |
| 11 Release 0.9.0 | 10 | **owner** |
| 12 Release 0.9.1, proof of self-update | 11 | **owner** |

## File structure

```
App/project.yml                                  package, dependency, plist keys, Sign Sparkle phase
App/Resources/Sparkle-LICENSE.txt                new
App/Sources/Services/WorkTracker.swift           new
App/Sources/Services/UpdateGate.swift            new
App/Sources/Services/AppUpdater.swift            new
App/Sources/App/AppDelegate.swift                new
App/Sources/App/{MacAppDuplicatorApp,AppState,KnownLimitations}.swift
App/Sources/Views/{SettingsView,SidebarView}.swift
App/Tests/Services/{WorkTracker,UpdateGate,AppUpdater,UpdateConfiguration}Tests.swift   new
Tools/{build-app,test-app,release,publish-release}.sh
Tools/make-appcast.sh, Tools/verify-appcast.swift    new
Tools/tests/release-scripts.sh
README.md, docs/superpowers/specs/2026-10-09-macos-app-duplicator-design.md
```

---

### Task 1: Sparkle in the build

**Files:** `App/project.yml`, `App/Resources/Sparkle-LICENSE.txt`, `Tools/build-app.sh`, `Tools/test-app.sh`

**Interfaces:** Produces an app with a correctly signed `Contents/Frameworks/Sparkle.framework` that nothing uses yet, and the Sparkle tools at the path above.

- [ ] Record the starting test counts and `git status --porcelain`.
- [ ] Add the `Sparkle` package (`exactVersion: 2.11.0`) and `- package: Sparkle` to the app target only.
- [ ] Add this as the **last** entry of `postBuildScripts`, after the whole Embed WebShell entry. The `inputFiles` line is essential (spec §4.1).

```yaml
      - name: Sign Sparkle
        shell: /bin/bash
        # The input file makes Xcode run this after it copies the framework. Without it an incremental build copies the
        # framework again afterwards and silently restores the XPC services and Sparkle's own signatures.
        basedOnDependencyAnalysis: false
        inputFiles:
          - "$(TARGET_BUILD_DIR)/$(FRAMEWORKS_FOLDER_PATH)/Sparkle.framework"
        script: |
          set -euo pipefail
          FW="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH/Sparkle.framework"
          VERSION_DIR="$FW/Versions/B"
          test -d "$VERSION_DIR" || { echo "error: Sparkle.framework is not embedded" >&2; exit 1; }
          # The XPC services are only for sandboxed apps.
          rm -rf "$VERSION_DIR/XPCServices"
          rm -f "$FW/XPCServices"
          if [ "${EXPANDED_CODE_SIGN_IDENTITY:--}" = "-" ]; then
            set -- --force --sign -
          else
            set -- --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" --options runtime --timestamp
          fi
          # Inside out, never --deep. Xcode signs the app last.
          codesign "$@" "$VERSION_DIR/Autoupdate"
          codesign "$@" "$VERSION_DIR/Updater.app"
          codesign "$@" "$FW"
```

- [ ] Copy Sparkle's `LICENSE` from `.build/DerivedData/SourcePackages/checkouts/Sparkle/LICENSE` to `App/Resources/Sparkle-LICENSE.txt` unchanged.
- [ ] `build-app.sh` and `test-app.sh`: add `-packageAuthorizationProvider netrc` to `xcodebuild`; save root `Package.resolved` to a temporary file before it and restore it from an EXIT trap. `test-app.sh` already has an EXIT trap (`cleanup_test_defaults`): combine them, do not replace it, and keep the original exit status.
- [ ] `build-app.sh`: with no `--identity`, pass `ENABLE_HARDENED_RUNTIME=NO`. After the build, fail unless `git -C .build/DerivedData/SourcePackages/checkouts/Sparkle rev-parse HEAD` is the commit above.

**Done when**, for Debug and then Release, each built twice in a row:

```bash
APP=".build/DerivedData/Build/Products/Release/macOS App Duplicator.app"; FW="$APP/Contents/Frameworks/Sparkle.framework"
test ! -e "$FW/XPCServices" && test ! -e "$FW/Versions/B/XPCServices" && echo stripped
codesign --verify --deep --strict "$APP" && echo valid
codesign -dv "$FW/Versions/B/Autoupdate" 2>&1 | grep '^Identifier'
codesign -d --entitlements - "$FW/Versions/B/Autoupdate" 2>&1 | grep -c application-identifier   # 0
for b in madctl Launcher WebShell; do otool -L ".build/release/$b" | grep -c Sparkle; done       # 0 each (build madctl first)
test -f "$APP/Contents/Resources/Sparkle-LICENSE.txt" && echo licence
git status --porcelain                                                                           # only this task's files
```

the full app tests pass, and an interrupted build (stop your own `build-app.sh` with SIGINT) still leaves `Package.resolved` unchanged.

---

### Task 2: Create the update key — OWNER

**Files:** none

- [ ] Run `Tools/build-app.sh` on the Task 1 branch, then the commands in spec §7.3.
- [ ] Store the exported key in the password manager, prove the stored copy with `cmp`, delete the temporary files.
- [ ] Give the implementer **only** the public key (44 characters ending in `=`).

**Done when** `generate_keys --account mac-app-duplicator -p` prints that public key again and no key file is left on disk.

---

### Task 3: Work tracking and the gate

**Files:** `App/Sources/Services/WorkTracker.swift`, `App/Sources/Services/UpdateGate.swift`, `App/Sources/App/AppState.swift`, `App/Tests/Services/WorkTrackerTests.swift`, `App/Tests/Services/UpdateGateTests.swift`

**Interfaces:** Produces

```swift
@MainActor @Observable final class WorkTracker {
    private(set) var activeCount: Int
    var isBusy: Bool { get }
    @ObservationIgnored var onIdle: (() -> Void)?
    func run<T>(_ operation: () async throws -> T) async rethrows -> T
}

@MainActor @Observable final class UpdateGate {
    init(hasActiveWork: @escaping () -> Bool, hasOpenSheet: @escaping () -> Bool,
         hasModalWindow: @escaping () -> Bool, terminate: @escaping () -> Void)   // and `settle`, the wait before looking again
    static func forApp(watching work: WorkTracker, ...) -> UpdateGate   // the app's checks; windows and notification centre can be replaced
    private(set) var isWaitingToInstall: Bool
    func shouldPostpone(resume: @escaping () -> Void) -> Bool   // keeps `resume` when busy
    func updaterWillRelaunch()                                  // the next quit is the updater's
    func shouldCancelTermination() -> Bool                      // true only for the updater's quit during tracked work
    func updaterDidAbort()                                      // drops the held install and the updater's quit
    func becameIdle()                                           // releases the held install, or repeats the updater's quit
}
```

- [ ] Write the tests of spec §8 for both types first.
- [ ] `becameIdle()` does nothing while work, a sheet or a modal window remains. Otherwise it calls a held `resume` once and clears it; with none held and an updater quit pending, it calls `terminate`. While a modal window is up and an install or updater quit is pending, it looks again after the settle time, because nothing reports a panel closing.
- [ ] Give `AppState` a `let work = WorkTracker()` and wrap the bodies of `rebuildAll`, `trustLegacyShortcuts`, `exportCopy`, `delete` and `removeWebData`. `delete` calls `removeWebData`, so nesting must count correctly. No other behaviour changes, `rebuildProgress` included.

**Done when** the new tests and the full app tests pass, and `grep -nE 'try\?|@unchecked|nonisolated\(unsafe\)'` finds nothing in the new files.

---

### Task 4: Updater, menus and settings

**Files:** `App/project.yml`, `App/Sources/Services/AppUpdater.swift`, `App/Sources/App/AppDelegate.swift`, `App/Sources/App/MacAppDuplicatorApp.swift`, `App/Sources/Views/SettingsView.swift`, `App/Sources/Views/SidebarView.swift`, `App/Tests/Services/AppUpdaterTests.swift`, `App/Tests/Services/UpdateConfigurationTests.swift`

**Interfaces:** Consumes Tasks 1 to 3. Produces `AppUpdater` as below. This shape compiled without warnings under Swift 6; keep it.

```swift
@MainActor @Observable
final class AppUpdater: NSObject {
    private(set) var canCheckForUpdates = false
    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var subscription: AnyCancellable?
    @ObservationIgnored private let gate: UpdateGate

    init(isEnabled: Bool, gate: UpdateGate) {
        self.gate = gate
        super.init()
        // The unit-test host must not create any Sparkle object: Sparkle writes to the real standard defaults.
        guard isEnabled else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        self.controller = controller
        subscription = controller.updater.publisher(for: \.canCheckForUpdates).sink { [weak self] value in
            MainActor.assumeIsolated { self?.canCheckForUpdates = value }
        }
    }

    func start() { controller?.startUpdater() }
    func checkForUpdates() { controller?.checkForUpdates(nil) }
    // automaticallyChecks: get and set controller?.updater.automaticallyChecksForUpdates; false and ignored when disabled
    // isWaitingToInstall: gate.isWaitingToInstall
}

extension AppUpdater: SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        gate.shouldPostpone(resume: installHandler)
    }
    func updaterWillRelaunchApplication(_ updater: SPUUpdater) { gate.updaterWillRelaunch() }
    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) { gate.updaterDidAbort() }
    func allowedSystemProfileKeys(for updater: SPUUpdater) -> [String]? { [] }
}
```

- [ ] Add the six plist keys of spec §4.2 after `NSSupportsSuddenTermination`, with the public key from Task 2. Do not invent a placeholder: if the key is not there, stop.
- [ ] Write `UpdateConfigurationTests` (reads `Bundle.main` in the test host) and `AppUpdaterTests` (disabled updater).
- [ ] Create one gate (`UpdateGate.forApp`) and one updater in the app, enabled only when `!Self.isTestHost`. Outside the test host, hand both to `AppDelegate.prepareUpdates(gate:start:)`; the delegate attaches the gate and calls `start()` in `applicationDidFinishLaunching`, once.
- [ ] Wire idleness (`UpdateGate.watch`): `work.onIdle` and `NSWindow.didEndSheetNotification` both lead to `gate.becameIdle()` after a short settle, since one sheet can open another. An open sheet is `NSApp.windows.contains { $0.attachedSheet != nil }`; a modal panel is `NSApp.modalWindow != nil`.
- [ ] Add `AppDelegate` through `@NSApplicationDelegateAdaptor`: `applicationShouldTerminate` returns `.terminateCancel` when `gate.shouldCancelTermination()`, otherwise `.terminateNow`. Besides that it only attaches the gate and starts the updater at launch.
- [ ] App menu: Check for Updates… first in `CommandGroup(after: .appInfo)`, disabled unless `canCheckForUpdates`. Help menu: rename the existing item to App Duplicator Releases; it keeps opening `ReleaseLinks.latestRelease`.
- [ ] Settings: an Updates tab with the wording of spec §3.2. The toggle's state is seeded from `automaticallyChecks` when the tab appears and written only in `.onChange`.
- [ ] Sidebar: the waiting banner of spec §3.3 in the existing bottom inset, without hiding the earlier-shortcuts banner.

**Done when** all app tests pass; the build log has no Swift warning from the new files; after a test run, `defaults read com.mikekuta.MacAppDuplicator` shows no `SU*` key that was not there before it; and `grep -rn 'Check for Updates' App/Sources` shows one menu item.

---

### Task 5: Words

**Files:** `README.md`, `App/Sources/App/KnownLimitations.swift`, `App/Tests/App/KnownLimitationsTests.swift`, `docs/superpowers/specs/2026-10-09-macos-app-duplicator-design.md`

- [ ] README: the privacy text of spec §3.5 in place of line 15, plus one sentence that 0.8.3 and earlier must be updated by hand once; the Known Limitations summary near line 96; Sparkle and its licence file named; `git restore Package.resolved` after opening the project in Xcode; and the release steps ("Releasing (maintainers)", line 174 on) rewritten to the order in Task 11, including one-time key setup, the `currentEngineVersion` rule and "every latest release must carry `appcast.xml`".
- [ ] `updates-manual`: the text of spec §4.4. The count stays 37. Update the test's pinned title and phrases.
- [ ] Main design: §2 "Offline by default" (updates are the second network action, user-triggered or opted in), the §7 "Sparkle deferred" line, the §9 release bullet and §11. Point to the new spec instead of repeating it.

**Done when** `KnownLimitationsTests` passes and `grep -rnE 'does not update itself|never checks for updates|Sparkle deferred' README.md App docs/superpowers/specs/2026-10-09-macos-app-duplicator-design.md` finds nothing.

---

### Task 6: `release.sh` checks

**Files:** `Tools/release.sh`, `Tools/tests/release-scripts.sh`

- [ ] Add failing checks to the test script first, with stand-in tools.
- [ ] Before building: the build number is a whole number greater than `CURRENT_PROJECT_VERSION` in `git show <newest v* tag>:App/project.yml` (sort tags with `--sort=-v:refname`). With no tag, say so and go on.
- [ ] `check_signature`: also require the `runtime` flag in the `CodeDirectory` line and `TeamIdentifier=4NQ2UVJ4EZ`. Print only pass or fail per label.
- [ ] After the build: both `XPCServices` paths absent; `check_signature` on `Autoupdate`, `Updater.app` and `Sparkle.framework`; `SUFeedURL` is exactly the feed address; `SUPublicEDKey` decodes to 32 bytes.
- [ ] Dry run prints each new check and runs none of them.

**Done when** `Tools/tests/release-scripts.sh` passes with a refusal test for: equal build number, lower build number, `XPCServices` present, missing timestamp, missing runtime flag, wrong team, wrong feed, missing key. `bash -n` is clean, and the existing checks still pass.

---

### Task 7: `publish-release.sh` refuses a bad DMG (TOOLS-1)

**Files:** `Tools/publish-release.sh`, `Tools/tests/release-scripts.sh`

This task needs nothing from Sparkle. It can be merged first and protects any release before 0.9.0.

- [ ] After the existing checks and **before `git push origin "$TAG"`**, run steps 1 to 4 of spec §6.5. Mount with `hdiutil attach -readonly -nobrowse -mountpoint <temporary folder>` and detach on every exit. Expect exactly one `.app` at the top level.
- [ ] No option skips these checks. The dry run prints them.
- [ ] Extend the stand-ins (`xcrun`, `spctl`, `codesign`, `hdiutil`) so each can be made to fail. The present test that a dry run accepts a dummy DMG must still pass.

**Done when** the test script has a refusal test for each of: not stapled, Gatekeeper rejects the DMG, Gatekeeper rejects the app, broken app signature, wrong bundle identifier, version different from the tag. In every one, the stand-in log shows no `git push` and no `gh release create`, and the volume is detached.

---

### Task 8: Feed scripts and publishing the feed

**Files:** `Tools/verify-appcast.swift`, `Tools/make-appcast.sh`, `Tools/publish-release.sh`, `Tools/tests/release-scripts.sh`

**Interfaces:**

```
xcrun swift Tools/verify-appcast.swift --appcast <xml> --dmg <dmg> --public-key <base64>
      --version <0.9.0> --build <12> --url <https url> [--previous <xml>]
```

Exit 0 prints one line `appcast: ok <version> (<build>)`. A failed check exits 1 with one line that names it; bad arguments exit 64.

- [ ] `verify-appcast.swift`: the five rules of spec §6.4 (with `--previous`, every older item is kept unchanged), with `XMLDocument` and `Curve25519.Signing.PublicKey`. Read the version from the `sparkle:version` element, or from the enclosure attribute if the element is absent.
- [ ] `make-appcast.sh`: spec §6.3. `--fetch-previous`, `--previous` and `--first` are mutually exclusive and one is required. `--first` exits 1 unless the live feed answers 404 and no published release has a feed. A changed signing key is refused without `--rotate-key` (`Tools/update-checks.sh`), and `generate_appcast` gets `--maximum-versions 0`. Refuse notes that are empty. Write `dist/appcast.xml` only after verification, through a temporary file and `mv`. If the tools are missing, exit 69 and say to run `Tools/build-app.sh`.
- [ ] `publish-release.sh`: required `--appcast`, steps 5 and 6 of spec §6.5 against the live feed, which it fetches itself, both files and `--latest` in the one `gh release create`, then the comparison after publishing, which `--verify-only` repeats. Update the test that asserts the exact `gh` command.
- [ ] Test the checker with a CryptoKit key made during the test and never written outside its temporary folder. One optional test runs the real `generate_appcast` with `--ed-key-file` if the tool is present; it prints a skip line if not. Remove `~/Library/Caches/Sparkle_generate_appcast` only if the test created it.

**Done when** the test script covers: good feed; unsigned item; signature by another key; wrong length; wrong URL; build not higher than the previous feed; a download error with `--fetch-previous` (must fail, not start an empty feed); `--first` with a live feed; a changed signing key with and without `--rotate-key`; an older item missing from the feed; missing `--appcast`; a feed that does not match the DMG stops before the push. Dry runs of both scripts use no network, keychain or disk image.

---

### Task 9: Rehearsal A, local — OWNER PRESENT

**Files:** none committed. Work in a scratch worktree.

- [ ] Prepare two ad hoc builds as spec §9 stage A describes, by local edits: identifier `com.mikekuta.MacAppDuplicator.updatetest`, `SUFeedURL` `http://127.0.0.1:8765/appcast.xml`, a throwaway public key, `NSAppTransportSecurity` with `NSAllowsLocalNetworking`, versions 0.9.0 (12) and 0.9.1 (13). For case A6 only, make a second 0.9.0 build that holds one tracked `work.run` open for 90 seconds after launch.
- [ ] Make plain DMGs with `hdiutil create`, and the feed with `generate_appcast --ed-key-file`. Serve the folder with `python3 -m http.server 8765 --bind 127.0.0.1` (A13 needs a few lines of Python that send the redirects); stop that process by its id afterwards.
- [ ] Put 0.9.0 in a new folder `~/Applications/MAD Update Test/`. Do not edit, rebuild or trust any shortcut from the test app.

| # | Case | Expected |
|---|---|---|
| A1 | Launch with the toggle off, wait 2 minutes | No request in the server log |
| A2 | Check for Updates… | Window shows 0.9.1, the notes, and no automatic-install checkbox |
| A3 | Install and relaunch | 0.9.1 runs from the same folder |
| A4 | Check again on 0.9.1 | Up to date |
| A5 | 0.9.0, turn the toggle on | One request within seconds; still on after a relaunch |
| A6 | Install while the 90-second work runs | Banner shows; the install happens when it ends |
| A7 | Install with the New Shortcut wizard open | Banner shows; the install happens after the sheet closes |
| A8 | One byte of the DMG changed | Refused, 0.9.0 still launches |
| A9 | Feed file removed | Error with 404 |
| A10 | Run 0.9.0 from its DMG and check | The read-only location message |
| A11 | Requests in the server log | Only the feed and the DMG; note the User-Agent |
| A12 | Ad hoc Release build | Launches |
| A13 | Feed URL that answers with two 302 redirects before the file, as GitHub's `latest` address does | Same as A2 |

**Done when** each case has a result and screenshot or log line in the evidence file, the test folder and `com.mikekuta.MacAppDuplicator.updatetest` preferences are removed, and any failure is fixed in the task that caused it and rerun.

---

### Task 10: Rehearsal B, signed prerelease — OWNER

**Files:** none on `main`. Use a throwaway branch.

- [ ] On the branch set `SUFeedURL` to `https://github.com/cubbieblue16/MacAppDuplicator/releases/download/updater-rehearsal/appcast.xml`, and build 0.9.0 (12) then 0.9.1 (13). Sign, notarize and staple both with the real identity. `release.sh` refuses the changed feed address by design, so run its steps by hand (`build-app.sh --identity`, `notarize.sh`, `make-dmg.sh`, `notarize.sh`) and run the Task 6 checks yourself.
- [ ] Make the feed with the real key. Create the release `updater-rehearsal` with `--prerelease --latest=false`, with the 0.9.1 DMG and feed. The enclosure prefix is that release's download address.
- [ ] Confirm that `releases/latest` still points to the current public release.
- [ ] Quit the installed app. Put 0.9.0 in a temporary folder, launch it, update to 0.9.1 through the app, then check `spctl --assess --type execute -v` on the result. It uses the real preferences and shortcuts: confirm there is no new review prompt and every shortcut is still the user's own.
- [ ] Delete the prerelease, its tag, the branch and the temporary copy.

**Done when** notarization accepted both builds, both launched, and the update installed through GitHub's redirect. If the feed cannot be read, switch to the fallback in spec §2 and repeat before 0.9.0.

---

### Task 11: Release 0.9.0 — OWNER

- [ ] Version 0.9.0, **build 14 or higher** (above both rehearsal builds). If Launcher or WebShell behaviour changed since 0.8.3, increase `ShortcutConfig.currentEngineVersion` first.
- [ ] Write `dist/notes-0.9.0.md`. Say that this version is installed by hand and later ones can update from the app.
- [ ] Commit `Release: 0.9.0 (14)`, push `main`, then:

```bash
Tools/release.sh
git tag -a v0.9.0 -m "v0.9.0"
Tools/make-appcast.sh dist/macOS-App-Duplicator-0.9.0.dmg --notes dist/notes-0.9.0.md --first
Tools/publish-release.sh v0.9.0 dist/macOS-App-Duplicator-0.9.0.dmg --notes dist/notes-0.9.0.md --appcast dist/appcast.xml --dry-run
Tools/publish-release.sh v0.9.0 dist/macOS-App-Duplicator-0.9.0.dmg --notes dist/notes-0.9.0.md --appcast dist/appcast.xml
```

**Done when** the DMG downloaded from GitHub is installed by hand, Check for Updates… says it is up to date, and the script's comparison after publishing passed.

---

### Task 12: Release 0.9.1, proof of self-update — OWNER

- [ ] Same steps with a higher build number and `--fetch-previous` in place of `--first`.
- [ ] Before updating, start one shortcut and note the toggle's setting.
- [ ] On the 0.9.0 installed in Task 11, choose Check for Updates… and click Install.

**Done when** every point of "The release after it" in spec §9 is confirmed on the owner's Mac and recorded. Only then is self-update called finished. Decide after the next clean release whether to require a signed feed (spec §7.2).
