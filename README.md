# macOS App Duplicator

macOS App Duplicator creates launcher shortcut bundles that run a second copy of a macOS app with its own data directory, Dock icon and settings (Apple Silicon, macOS 26+).

## Install

1. Download `macOS-App-Duplicator-<version>.dmg` from the [latest release](https://github.com/cubbieblue16/MacAppDuplicator/releases/latest).
2. Open the DMG and drag `macOS App Duplicator.app` onto the `Applications` shortcut beside it.
3. Eject the DMG and open macOS App Duplicator from Applications.

Releases from 0.8.3 on are signed with a Developer ID certificate and notarized by Apple, so the first launch only shows macOS's one-time question about an app downloaded from the Internet; choose Open. Earlier releases (0.3.0 to 0.8.2) are signed but not notarized, so Gatekeeper blocks their first launch. On macOS 26 right-click (Control-click) → Open no longer gets past that: open the app once, then choose Open Anyway in System Settings → Privacy & Security and confirm with your password or Touch ID.

Requirements: Apple silicon and macOS 26 or later.

### Updates

App Duplicator does not look for updates in the background unless you turn that on. App Duplicator → Check for Updates… asks GitHub whether a newer version exists, shows you what changed, and installs it when you click Install. Settings → Updates has a switch, off by default, that makes the same check once a day while the app is open. A check sends no information about you, your Mac or your shortcuts; like any web request it shows GitHub your IP address and the app's name and version.

**From 0.8.3 or earlier, update by hand once**: those versions cannot update themselves. Quit the app, open the new DMG, drag the app over your existing copy (onto the `Applications` shortcut if you installed it there) and choose Replace. The same steps work later if an update cannot install; Help → App Duplicator Releases opens the download page.

An update quits and reopens the app, but not in the middle of work. While a rebuild, a trust and rebuild, an export, a deletion or a web-data removal is running, or a dialog or a file window (such as Open or Save) is open, the update waits, the sidebar says so, and it installs once the work is finished and the dialogs and file windows are closed. Until then the update window stays open, and clicking its Install button again does nothing more. **Changes in the shortcut editor that you have not saved are not protected**: save them before you install, or they are lost when the app relaunches, as they are when you quit.

The app has to be in a folder you can write to, such as Applications; it cannot update itself while running from the disk image. Updating keeps your shortcuts and settings. It does not rebuild your shortcuts.

Each release's notes end with the DMG's SHA-256. To check a download, compare it with the output of `shasum -a 256 ~/Downloads/macOS-App-Duplicator-<version>.dmg`.

## Phase 1 engine

Phase 1 provides the core library (`DuplicatorCore`), the `Launcher` binary and the `madctl` command-line generator.

### Build and test

```sh
swift build -c release
swift test --filter DuplicatorCoreTests
Tools/build-fixture.sh
MAD_INTEGRATION=1 swift test --filter IntegrationTests
```

Opening the project in Xcode adds a Sparkle pin to `Package.resolved`. Do not commit it: run `git restore Package.resolved`.

A Release build signed ad hoc must be made with `Tools/build-app.sh`, which turns the hardened runtime off for that case: a hardened, ad hoc signed app cannot load the Sparkle framework. This also rules out Xcode's Profile action and a plain `xcodebuild -configuration Release` without a signing identity.

### madctl usage

```sh
madctl inspect <app-path>
madctl plan <app-path> [--data-mode auto|home|disabled] [--data-path P] [--mode dock|system] [--env K=V ...] [--arg A ...] [--appearance system|light|dark] [--language CODE] [--menu-bar-icon] [--erase-on-quit] [--new-window-command T] [--name N]
madctl new <app-path> --name N [same flags] [--out DIR] [--launcher PATH] [--identity NAME]
```

Defaults:

- `--data-mode`: `auto`
- `--mode`: `dock`
- `--appearance`: `system`
- `--language`: none (the system language); a code such as `en`, `fr` or `pt-BR`
- `--menu-bar-icon`, `--erase-on-quit`: off; `--erase-on-quit` needs `--data-mode auto` or `home`
- `--new-window-command`: none; a template such as `open -na {target}` (`{target}`, `{bundleId}` and `{dataPath}` are replaced; the result is split on spaces and never run by a shell)
- `--name`: the target app's name (`plan` only; `new` requires `--name`)
- `--out`: `~/Applications/App Duplicator` (created if missing)
- `--launcher`: the `Launcher` binary beside the `madctl` executable
- `--identity`: optional; the bundle is signed ad hoc when omitted

Launcher events are logged to `~/Library/Logs/App Duplicator/<Name>.log` (rotated at 1 MB, secrets masked).

### Known limitations

- Dock Shortcut mode: the Dock tile keeps the shortcut's name and icon for the life of the process (the Dock does not redraw on LaunchServices check-in), while `lsappinfo`, Activity Monitor and `NSRunningApplication` report the target. Any Dock-tile drawing or badge by the target (download progress, unread count) lands on the shortcut's tile and replaces the custom icon until restart (same limitation Parall documents). Cmd-Tab appearance is untested.
- The Dock tile title can only be the bundle file name: `LSDisplayName` via private LaunchServices items is overwritten at check-in, `CFProcessPath` is ignored by hardened-runtime apps and crashes Electron helpers, and mirror bundles fail strict codesign (§4.1).
- Apple platform binaries (e.g. TextEdit) and third-party apps that opt into launch constraints cannot use Dock Shortcut mode; they launch through System Launch and own their Dock tile.
- Preferences: CFPreferences (`~/Library/Preferences/<bundle id>.plist`) goes to the real home in every data mode, so plist preferences are shared between the original app and all its shortcuts. Profile data separation for Chromium/Electron/Firefox is unaffected because those write under their user-data directory.
- Appearance: no per-app dark override exists outside Chromium/Electron (`--force-dark-mode`, best effort); Light uses `-NSRequiresAquaSystemAppearance YES`.
- Launch order: with Disabled data mode, launching the shortcut while the original app runs may hand off to the running instance. Use separate data or two shortcuts.
- OAuth callbacks go to whichever instance registered the URL scheme last.
- Notifications are attributed to the original app: all copies share one notification settings entry, and clicking a notification may front the wrong instance.
- HOME override does not create a separate Keychain or macOS user.
- Sandboxed native apps outside the supported families stay in their system container.
- Apps that enforce a single instance (lock file or distributed notification) exit, or hand the request to the running copy, when a copy is already running; nothing outside the app can change that.
- Login items, background helpers and launch agents registered by the target run once, for the original bundle identifier; a shortcut gets no copy of them.
- Updates: shortcuts point at the installed app, so a target update is picked up on the next launch. A shortcut built by an older engine version shows `Needs rebuild` in the library app; Rebuild All refreshes it.
- Shortcut bundles declare no document types or URL schemes, so a shortcut is never the default handler for anything. Once a copy is running, macOS treats it as the target app: links for the target's URL schemes go to whichever instance registered the scheme last, and an opened document may land in a shortcut's copy.
- Signing identity: a shortcut without this install's token is only trusted when its signature verifies against `anchor apple generic` and the identity's name, so shortcuts signed with a self-signed (non-Apple-issued) keychain identity read as `Not created here` in another install or after Export; Trust and Rebuild re-signs them. Ad hoc never vouches for a tokenless shortcut. Shortcuts built before 0.8.0 (tokenless and signed ad hoc) are offered a one-time Trust All review at launch; after Not now, the sidebar's Review… button or View > Review Earlier Shortcuts… opens it again.
- Web apps: no passkeys; see Phase 4 web apps below.

## Phase 2 library app

`macOS App Duplicator.app` is a SwiftUI library window over the shortcut bundles in `~/Applications/App Duplicator` (plus any folders added in Settings). There is no database: each shortcut's `Info.plist` `MADConfig` dictionary is the record.

### Build and test

```bash
Tools/build-fixture.sh     # test fixture app, needed by the end-to-end test
Tools/build-app.sh         # regenerates the Xcode project with xcodegen, embeds the release Launcher, prints the .app path
Tools/test-app.sh          # MacAppDuplicatorTests
```

The Xcode project under `App/` is generated from `App/project.yml` and git-ignored. Requirements: macOS 26 or later on Apple silicon, Xcode 26 or later, `xcodegen` (`brew install xcodegen`; the scripts look for it on `PATH`, then in `/usr/local/bin` and `/opt/homebrew/bin`).

### What the app does

- Sidebar of shortcuts grouped by kind, with target version, running indicator and a `Needs rebuild` badge when the shortcut's `MADEngineVersion` is below the app's engine version (`ShortcutConfig.currentEngineVersion`). The folder watcher picks up bundles added, removed or renamed; after editing a bundle in place, choose View → Refresh (⌘R).
- New Shortcut wizard: pick an installed app (grid of `/Applications` and `~/Applications`, search, drag-and-drop or Browse; apps in `/System/Applications` such as TextEdit need Browse), name and icon (copied, custom file or generated tile), data mode, and a review step with the masked launch plan.
- Editor: name, icon, target app, launch mode, data mode and folder, appearance, language, arguments and environment (secret-looking keys masked). The per-shortcut HOME symlink list is not editable; a new shortcut takes the list from Settings. `Erase on quit` (Launch section), `Menu bar icon` and `New Window command` (Advanced) work for application shortcuts since Phase 6 (see Phase 6 helper); a web app's `Menu bar icon` belongs to its web shell (see Phase 4 web apps).
- Actions: Launch, Reveal in Finder, Regenerate, Duplicate, Export (the copy drops this install's token and is signed again; the recipient reviews it in their own App Duplicator with Trust and Rebuild instead of clearing its quarantine flag), Delete (Trash, optional data folder), Rebuild All.
- Diagnostics sheet: resolved target path (plus the stored path when it differs), executable, launch mode, argv, masked environment, warnings and the last 200 log lines, copyable.
- Settings: output and library folders (a change rescans the library), signing identity (Ad-hoc or any codesigning identity in the keychain; defaults to the first Developer ID Application identity), the HOME-override symlink list copied into new shortcuts, and Open Logs Folder.
- Help → Known Limitations (37 entries since Phase 7; the six profile entries are listed under Phase 3 profiles, the four web entries under Phase 4 web apps, the five launcher entries under Phase 5 files, folders and commands, the seven helper entries under Phase 6 helper and the updates entry under Install). App Duplicator → Check for Updates… updates the app (see Updates above); Help → App Duplicator Releases opens the GitHub releases page.

Acceptance checklist: `docs/acceptance/phase2-library-app.md`.

## Phase 3 profiles

Compatibility profiles (`Packages/CompatProfiles`) record, per bundle identifier, a status (`verified`, `partial` or `unsupported`), suggested launch arguments and environment variables, and notes. The New Shortcut wizard fills a new shortcut's arguments and environment from the matching profile, the editor's Profile section shows which profile matched, and Diagnostics lists it.

### What a badge means

The compatibility badge in the New Shortcut wizard is evaluated in this order (`CompatBadge.badge(for:profile:)`):

- `Unsupported`: the profile marks the app unsupported (typically an app that refuses to run twice).
- `Verified`: the profile was checked end to end on one Mac (second account, separate data folder, two Dock icons). It is advisory, not a guarantee for your app version or setup.
- `Unknown`: no app inspected yet, or a sandboxed native app, whose container ignores the HOME override so its data cannot be separated.
- `HOME only`: any other native app; App Duplicator applies the HOME override, untested for this app.
- `Auto`: a Chromium, Electron, ToDesktop, Firefox or Eclipse app without a verified profile; App Duplicator applies its family's data separation, untested for this app.

A `partial` profile still fills in arguments and environment but does not change the badge, so review those values before relying on them. `docs/acceptance/profile-promotion.md` is the procedure that moves a profile from `partial` to `verified`.

### Checking for profile updates

- Profiles change only when you choose Check Profile Updates. Nothing checks automatically or in the background.
- The default profiles URL is the raw `profiles.json` on this repository's `main` branch, so a profile change reaches existing installs once it is on `main`. The URL is a setting, and only `https://raw.githubusercontent.com` addresses are accepted (`ProfilesFetchPolicy.allowedHost`).
- A successful check writes the cache `~/Library/Application Support/App Duplicator/profiles.json`. A failed or invalid download leaves the cache as it was.
- The app uses the cache only when its `updated` date is later than the bundled seed's (`Packages/CompatProfiles/Resources/profiles.json`); otherwise it uses the seed.

### Profile limitations

Also listed in Help → Known Limitations:

- Profiles are advisory: `Verified` means checked on one Mac, not a guarantee.
- `partial` profiles need manual review.
- Check Profile Updates is manual and fetches only from `raw.githubusercontent.com`.
- Sandboxed native apps cannot be separated (`Unknown`, or `Unsupported` when a profile says so).
- Shortcuts whose names give the same slug get `-2`, `-3` and so on appended, so they never share a bundle identifier or default data folder. A slug whose default folder another shortcut uses counts as taken. Renaming a shortcut keeps its slug, bundle identifier and data folder.
- Exporting over an existing bundle moves the old one to the Trash.

Acceptance checklist: `docs/acceptance/phase3-profiles.md`. Promotion procedure: `docs/acceptance/profile-promotion.md`.

## Phase 4 web apps

A web app is a Dock shortcut for a website: App Duplicator builds a bundle whose executable is a small embedded browser (WebKit) that opens one address in its own window, with its own bundle identifier, Dock icon and private website data store. Create one with ⌘N → `Web App`: pick a preset (WhatsApp, Teams, Outlook) or type an https address, then set the user agent, the badge pattern, the extra hosts that stay in the app, the menu bar icon and background mode.
- Logins, cookies and cache live in a WebKit data store named by the id shown in the editor's `Web data` row, under `~/Library/WebKit/<shortcut bundle identifier>/WebsiteDataStore`. A duplicate gets a new id, so it has its own logins. The editor's `Remove Web Data…` and the second question when you delete a web app remove that store; the shortcut must be quit first.
- The page title's unread count (default pattern `(3)`) and the site's own app-badge calls drive the Dock badge; notifications use macOS banners and a click fronts the window.
- With `Menu bar icon` and `Keep running in the menu bar when the window closes` on, closing the window leaves the app running in the menu bar. A web app's menu bar icon belongs to its web shell; application shortcuts get theirs from the Phase 6 helper.
- A rename keeps a web app's bundle identifier, so its logins survive. Editing never refetches the site icon; the icon stays as created unless you pick another.
- Diagnostics shows the address (query and credentials removed), user agent, web data id, background and menu bar state, badge pattern, extra hosts, zoom and the shell's log tail.
- Limits: no passkeys, zoom kept in the shell's own preferences, notification permission decided by macOS, and other sites open in your browser (four new Known Limitations entries).

Acceptance checklist: `docs/acceptance/phase4-webshell.md`.

## Phase 5 launchers

New Shortcut also makes shortcuts that are not apps:

- **File or Folder** opens a document or folder from the Dock with the shortcut's own name and icon. A folder opens in Finder; a file opens in its default app or in an app you choose under Open with.
- **Command** runs a program or script with one argument per line (spaces and quotes are passed as typed), an optional working directory, and a choice of Terminal, iTerm2, Ghostty or no terminal (run in background). In the background it can get its own HOME under `~/Library/Application Support/App Duplicator/<slug>`, so its dotfiles stay apart from yours.

The default icon is the item's or the program's Finder icon. Diagnostics shows the item, opener, terminal, working directory, own HOME and the masked command line. The library row shows Item missing in red when the item or program is gone. Deleting never touches the item or program; a command's own HOME folder is offered for the Trash only when it has one. Commands in Terminal or iTerm2 ask once for Automation permission and leave the command in that shell's history (see Known Limitations).

Acceptance checklist: docs/acceptance/phase5-launchers.md

## Phase 6 helper

Application shortcuts gain three options, all off until you turn them on, and a checked language field:

- **Menu bar icon** (Advanced) shows the shortcut's own icon, in full colour, in the menu bar while the app runs. Its menu has `Show <Name>` (brings the app to the front), `New Window` (only when a New Window command is set) and `Quit <Name>`. Quit sends SIGTERM and, if the app is still running 10 seconds later, SIGKILL: the app does not get to ask about unsaved work.
- **New Window command** (Advanced) is a template such as `open -na {target}`; `{target}`, `{bundleId}` and `{dataPath}` are replaced, and the result is split on spaces and run through `/usr/bin/env`, never a shell, with the shortcut's environment. An app started with `open` gets LaunchServices' environment rather than the shortcut's (no HOME override, no extra variables), so pass the data folder yourself, for example `open -na {target} --args --user-data-dir={dataPath}` for a Chromium browser. The wizard copies a profile's `newWindowCommand`; no bundled profile sets one yet.
- **Erase on quit** (Launch section, under the data folder) empties the data folder every time the app quits, so each launch starts clean and signed out. It needs Data set to Auto or HOME override. A folder inside App Duplicator's data folder is accepted at once; any other folder needs a confirmation. Some folders are never emptied, whatever a shortcut says: your home folder and the folders directly inside it, the folders directly inside `~/Library`, App Duplicator's data folder itself, anything outside your home folder or fewer than four levels below `/`, and symbolic links. Links inside the folder (the HOME override's links to Desktop, Documents and the rest) are removed, never followed, and the folder itself stays. The erase is skipped while another copy of the same shortcut is still running.
- **Repair…** appears beside the Erase on quit refusal when the data folder is marked for another shortcut, which is how 0.8.3 and earlier left a shortcut after a rename. It names the folder and the identifier in its marker and asks you to confirm, then marks the folder for this shortcut and turns Erase on quit off, so you decide again whether to turn it on. The repair itself deletes nothing and never runs by itself. Quit the shortcut first, including any copy of it: one that is still running could empty the folder when it quits. Repair refuses, and says why, while it finds the shortcut or its helper running, when a library folder or shortcut could not be read, when any shortcut in the library or installed app has the old identifier, when another shortcut's data folder overlaps this one, when another shortcut's arguments or environment variables name the folder, and for shortcuts this install did not create. A shortcut in a subfolder of a library folder or on a disk that is not connected may not be found this way, so confirm only if no other shortcut uses the folder.
- **Language** (Launch section) takes a code such as `en`, `fr` or `pt-BR`; anything else shows a message and Save stays disabled. Apps that ignore `AppleLanguages` keep the system language.

The helper runs only while the menu bar icon or erase on quit is on, and only for application shortcuts; with both off a shortcut leaves no process behind, as before. In Dock Shortcut mode the shortcut starts a second copy of its launcher (`posix_spawn`, in its own session) just before it becomes the app, and that copy erases only after it has seen the app start and then exit. In System Launch mode the shortcut itself stays open as the helper, so opening the shortcut again brings the app forward. Helper events go to the shortcut's log in `~/Library/Logs/App Duplicator/` as `helper …` lines: start, exec observed, new window, quit, target exited, erase (or why it was skipped) and exit.

Diagnostics adds `Menu bar icon`, `Erase on quit` (with the reason when the folder would never be emptied, and where to find Repair… when that can fix it), `New Window command` (the masked command line, or why it is hidden) and `Language`, and Copy Report includes them. madctl gains `--menu-bar-icon`, `--erase-on-quit` (needs `--data-mode auto` or `home`) and `--new-window-command <template>`. Help → Known Limitations has six helper entries: the app counts as running until its helper exits, erase confirmation and refusals, apps that ignore `AppleLanguages`, the full-colour icon, New Window needs a command, and System Launch keeps the shortcut open.

Acceptance checklist: `docs/acceptance/phase6-helper.md`.

## Releasing (maintainers)

A release is a Developer ID signed, notarized and stapled app inside a signed, notarized DMG on GitHub Releases, plus the update feed `appcast.xml` that installed copies read. It needs a `Developer ID Application` identity and the update signing key in the login keychain, Xcode 26 or later, `xcodegen`, and `gh` logged in (`gh auth login`). Everything the scripts produce goes to `dist/`, which is git-ignored.

One-time setup, first part: store the notarization credentials as a keychain profile. The scripts refer to it only by name (`MAD-notary` unless you pass `--profile`) and never take an Apple ID or password.

```sh
xcrun notarytool store-credentials MAD-notary --apple-id <your Apple ID> --team-id 4NQ2UVJ4EZ
xcrun notarytool history --keychain-profile MAD-notary   # exits 0 once the profile works
```

`store-credentials` prompts for an app-specific password; create one at appleid.apple.com (Sign-In and Security → App-Specific Passwords).

One-time setup, second part (the owner only): the update signing key. Installed copies accept an update only if it is signed with this key. The private half stays in the login keychain and in one backup; only the public half is ever pasted anywhere, into `SUPublicEDKey` in `App/project.yml`. Run `Tools/build-app.sh` first, which fetches Sparkle's tools.

```sh
BIN=.build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin
$BIN/generate_keys --account mac-app-duplicator            # creates the key in the login keychain
$BIN/generate_keys --account mac-app-duplicator -p         # prints the public key, for project.yml
umask 077
$BIN/generate_keys --account mac-app-duplicator -x "$HOME/mad-update-key-backup"
```

Attach that file to an entry in the password manager, save the entry's copy back to a second file, compare the two with `cmp`, then delete both. The backup must not go into the repository, a synced notes folder, iCloud Drive, Desktop or Documents if they sync, a chat or an agent's brief. To restore on another Mac: `generate_keys --account mac-app-duplicator -f <file>`.

Each release:

1. If the behaviour of `Launcher` or `WebShell` changed, increase `ShortcutConfig.currentEngineVersion` first. Updating the app does not rebuild shortcuts; the higher number is what marks existing ones `Needs rebuild`.
2. Set `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `App/project.yml`; the build number must be higher than every published one. Write the release notes in Markdown under `dist/` (for example `dist/notes-<version>.md`; the publish script refuses a tree with untracked files). Run the tests, commit as `Release: <version> (<build>)` and push it with `git push origin main`.
3. Build, notarize and package from the clean release commit:

   ```sh
   Tools/release.sh --identity "Developer ID Application: <name> (<team>)"
   ```

   It refuses a dirty tree, checks the keychain profile before building, builds the Release configuration, checks every signature for a secure timestamp and no `get-task-allow` entitlement, notarizes and staples the app, builds and signs `dist/macOS-App-Duplicator-<version>.dmg`, notarizes and staples the DMG, prints both Gatekeeper verdicts and writes `dist/SHA256SUMS`. `--profile NAME` uses another keychain profile, `--dry-run` prints the steps without running them, `--skip-notarize` builds an un-notarized DMG for testing (Gatekeeper rejects it) and `--allow-dirty` builds with uncommitted changes.
4. Tag the release commit: `git tag -a v<version> -m "v<version>"`.
5. Make the update feed, `dist/appcast.xml`, signed with the update key:

   ```sh
   Tools/make-appcast.sh dist/macOS-App-Duplicator-<version>.dmg --notes dist/notes-<version>.md --fetch-previous
   ```

   `--fetch-previous` adds this release to the published feed. Use `--first` instead only for the first release that has a feed.
6. Check the run with `--dry-run`, then publish:

   ```sh
   Tools/publish-release.sh v<version> dist/macOS-App-Duplicator-<version>.dmg --notes dist/notes-<version>.md --appcast dist/appcast.xml --dry-run
   Tools/publish-release.sh v<version> dist/macOS-App-Duplicator-<version>.dmg --notes dist/notes-<version>.md --appcast dist/appcast.xml
   ```

   It checks that `gh` is logged in, that the tag points at `HEAD`, that the tree is clean, that the DMG is notarized and that the feed matches the DMG. It then writes `dist/release-notes-v<version>.md` (your notes plus a `SHA-256` section), pushes the tag and creates the release, marked latest, with the DMG and `appcast.xml` attached. `--title` sets a title other than the tag; `--dry-run` writes the notes copy and prints the push and `gh` commands instead of running them.

**Every release marked latest must carry `appcast.xml`**, because installed copies read the feed from the latest release. A release made by hand on the GitHub website breaks updating. If a release turns out to be bad, mark it as a prerelease and publish a fix with a higher build number.

`Tools/notarize.sh <path>` and `Tools/make-dmg.sh <app>` also work on their own; each takes `--help`. `Tools/make-appcast.sh` takes `--help` too. `Tools/tests/release-scripts.sh` tests the release scripts without submitting anything to Apple or publishing anything to GitHub: stand-ins replace the build, signing, notary and `gh` tools, the only real `notarytool` calls name a keychain profile that does not exist, and the DMG checks build a real image from a fake app in a temporary folder.

Acceptance checklist: `docs/acceptance/phase7-release.md`.

## Core API used by the app

- `BundleWriter.write(config:app:launcherBinary:to:)`: creates `<Name>.app` in the target directory.
- `Signer.sign(bundle:identity:)` and `Signer.arguments(bundle:identity:)`.
- `ShortcutConfig`: `init`, `plistDictionary()`, `init(plistDictionary:)`, `slug(for:)`, `bundleIdentifier(forSlug:)`, `defaultDataPath(forSlug:home:)`, `fileSystemName(for:)`.
- `AppInspector.inspect(appAt:)` and `InspectedApp` (family, sandbox, platform-binary and launch-constraint flags, icon URL, `warnings`).
- `DataSeparationPlanner.plan(app:config:baseEnvironment:shortcutBundleURL:)` for previews.
- `HomeTreeBuilder`.
- `SecretMasking.mask`.
- `HelperPlan.isNeeded(for:)`, `HelperPlan.eraseDataPath(for:)`, `HelperPlan.showsMenuBarIcon(for:)` and `HelperPlan.newWindowArguments(for:targetPath:)` for the editor notes, the preview's helper line and Diagnostics.
- `EraseOnQuitPolicy.check(dataPath:home:)` and `EraseOnQuitRefusal` for the erase checks.
- `NewWindowCommandBuilder.validationMessage(for:)` and `LanguageCode.validationMessage(for:)` for the field messages.
- The `Launcher` release binary at `.build/release/Launcher`, to embed as a resource.

Profiles feed `DataSeparationPlanner.plan` through the wizard prefill (`WizardModel(prefillTarget:profileLookup:)`); see "Phase 3 profiles" above.

## License

MIT. See [LICENSE](LICENSE).

The app embeds [Sparkle](https://sparkle-project.org) to update itself. Sparkle's licence is in [App/Resources/Sparkle-LICENSE.txt](App/Resources/Sparkle-LICENSE.txt) and inside the app bundle.
