#!/usr/bin/env bash
# Tests for the Phase 7 release scripts in Tools/. Usage: Tools/tests/release-scripts.sh
# Runs only bash -n, --help, usage errors, --dry-run, the missing-keychain-profile path and one real hdiutil create from
# a fake .app. Never submits anything to Apple, never staples, never pushes, never calls the real gh, and never touches
# ~/Applications, /Applications or the installed app. Everything it writes lives in one mktemp -d folder that is removed
# on exit (a disk image it mounted is detached first). Prints "ok <n> <check>" per check and "PASS <n> checks" at the
# end; stops with "FAIL <n> <check>" and exit 1 at the first failure.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/../.." >/dev/null && pwd)"
cd "$REPO"

TMPROOT="${TMPDIR:-/tmp}"
T="$(mktemp -d "${TMPROOT%/}/mad-release-scripts.XXXXXX")"
MNT=""

cleanup() {
    if [ -n "$MNT" ]; then
        hdiutil detach "$MNT" -quiet >/dev/null 2>&1 || hdiutil detach "$MNT" -force -quiet >/dev/null 2>&1 || true
    fi
    rm -rf "$T" || true
}
trap cleanup EXIT

N=0

ok() {
    N=$((N + 1))
    echo "ok $N $1"
}

fail() {
    echo "FAIL $((N + 1)) $1" >&2
    if [ -s "$T/out" ]; then
        echo "--- stdout of the last command (first 40 lines)" >&2
        head -n 40 "$T/out" >&2
    fi
    if [ -s "$T/err" ]; then
        echo "--- stderr of the last command (first 40 lines)" >&2
        head -n 40 "$T/err" >&2
    fi
    exit 1
}

# expect_exit <code> <label> <command...>: runs the command with stdout in $T/out and stderr in $T/err and checks its
# exit status.
expect_exit() {
    local want="$1" label="$2" got=0
    shift 2
    "$@" >"$T/out" 2>"$T/err" || got=$?
    if [ "$got" -ne "$want" ]; then
        fail "$label (exit $got, expected $want)"
    fi
    ok "$label"
}

# has / lacks <file> <text> <label>: fixed-string search in $T/<file> (out and err hold the last command's output).
has() {
    if grep -qF -- "$2" "$T/$1"; then
        ok "$3"
    else
        fail "$3 (no \"$2\" in $1)"
    fi
}

lacks() {
    if [ -f "$T/$1" ] && grep -qF -- "$2" "$T/$1"; then
        fail "$3 (unexpected \"$2\" in $1)"
    fi
    ok "$3"
}

# shown <arg>: one argument the way the scripts' dry-run lines print it (double-quoted when it holds a space or any
# character outside A-Za-z0-9_./:=@%+,-).
shown() {
    case "$1" in
        "" | *[!A-Za-z0-9_./:=@%+,-]*) printf '"%s"' "$1" ;;
        *) printf '%s' "$1" ;;
    esac
}

# git with a throwaway identity and no hooks or signing, for the temporary repositories only.
tgit() {
    git -c user.name="Release Test" -c user.email="release-test@example.invalid" -c commit.gpgsign=false \
        -c tag.gpgsign=false -c core.hooksPath=/dev/null -c init.defaultBranch=main "$@"
}

# --- Task 1: build-app.sh secure timestamp and no get-task-allow ---
expect_exit 0 "build-app.sh passes bash -n" bash -n Tools/build-app.sh
SIGN_LINE="$(grep -F '"CODE_SIGN_IDENTITY=$IDENTITY"' Tools/build-app.sh || true)"
case "$SIGN_LINE" in
    *'"OTHER_CODE_SIGN_FLAGS=--timestamp"'*) ok "build-app.sh adds --timestamp to identity builds" ;;
    *) fail "build-app.sh adds --timestamp to identity builds (line: $SIGN_LINE)" ;;
esac
case "$SIGN_LINE" in
    *'"CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO"'*) ok "build-app.sh stops Xcode injecting get-task-allow into identity builds" ;;
    *) fail "build-app.sh stops Xcode injecting get-task-allow into identity builds (line: $SIGN_LINE)" ;;
esac
TS_COUNT="$(grep -c 'OTHER_CODE_SIGN_FLAGS' Tools/build-app.sh || true)"
INJECT_COUNT="$(grep -c 'CODE_SIGN_INJECT_BASE_ENTITLEMENTS' Tools/build-app.sh || true)"
if [ "$TS_COUNT" = "1" ] && [ "$INJECT_COUNT" = "1" ]; then
    ok "build-app.sh sets both overrides once, on the identity line only"
else
    fail "build-app.sh sets both overrides once, on the identity line only (found $TS_COUNT and $INJECT_COUNT)"
fi

# --- Task 2: notarize.sh ---
mkdir -p "$T/Fake.app/Contents/MacOS"
cat > "$T/Fake.app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>Fake</string>
    <key>CFBundleIdentifier</key>
    <string>com.mikekuta.MacAppDuplicator.release-test</string>
    <key>CFBundleName</key>
    <string>Fake</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
</dict>
</plist>
PLIST
printf '#!/bin/sh\nexit 0\n' > "$T/Fake.app/Contents/MacOS/Fake"
chmod 755 "$T/Fake.app/Contents/MacOS/Fake"
printf 'not a real disk image\n' > "$T/dummy.dmg"
printf 'not a real zip\n' > "$T/dummy.zip"
printf 'plain text\n' > "$T/notes.txt"

expect_exit 0 "notarize.sh passes bash -n" bash -n Tools/notarize.sh
if [ -x Tools/notarize.sh ]; then ok "notarize.sh is executable"; else fail "notarize.sh is executable"; fi
expect_exit 0 "notarize.sh --help exits 0" Tools/notarize.sh --help
has out "Usage: Tools/notarize.sh <path> [--profile NAME] [--dry-run]" "notarize.sh --help prints the usage line"
expect_exit 64 "notarize.sh without a path exits 64" Tools/notarize.sh
has err "error: missing <path>" "notarize.sh names the missing path"
expect_exit 64 "notarize.sh rejects a .txt path" Tools/notarize.sh "$T/notes.txt" --dry-run
has err "must be a .app, .dmg or .zip" "notarize.sh explains the accepted path types"
expect_exit 64 "notarize.sh rejects a missing file" Tools/notarize.sh "$T/missing.dmg" --dry-run
has err "no such file" "notarize.sh names the missing file"
expect_exit 64 "notarize.sh refuses an Apple ID option" Tools/notarize.sh "$T/Fake.app" --apple-id someone --dry-run
has err "unknown option: --apple-id" "notarize.sh reports the unknown option"
expect_exit 64 "notarize.sh needs a value after --profile" Tools/notarize.sh "$T/Fake.app" --profile
expect_exit 64 "notarize.sh takes one path only" Tools/notarize.sh "$T/Fake.app" "$T/dummy.dmg" --dry-run
expect_exit 69 "notarize.sh exits 69 when the keychain profile is missing" Tools/notarize.sh "$T/Fake.app" --profile MAD-notary-does-not-exist
has err "xcrun notarytool store-credentials MAD-notary-does-not-exist --apple-id <your Apple ID> --team-id 4NQ2UVJ4EZ" "missing profile prints the store-credentials command"
has err "app-specific password" "missing profile mentions the app-specific password"
expect_exit 0 "notarize.sh --dry-run on a .app exits 0" Tools/notarize.sh "$T/Fake.app" --dry-run
has out "dry-run: xcrun notarytool history --keychain-profile MAD-notary" "dry run checks the default profile"
has out "dry-run: ditto -c -k --keepParent $(shown "$T/Fake.app") dist/Fake.zip" "dry run zips the .app into dist/"
has out "dry-run: xcrun notarytool submit dist/Fake.zip --keychain-profile MAD-notary --wait --output-format json" "dry run submits the zip and waits"
has out "dry-run: xcrun stapler staple $(shown "$T/Fake.app")" "dry run staples the original .app"
has out "dry-run: xcrun stapler validate $(shown "$T/Fake.app")" "dry run validates the staple"
if [ -e dist/Fake.zip ]; then fail "dry run writes nothing"; else ok "dry run writes nothing"; fi
expect_exit 0 "notarize.sh --dry-run on a .dmg exits 0" Tools/notarize.sh "$T/dummy.dmg" --profile Other-profile --dry-run
has out "dry-run: xcrun notarytool submit $(shown "$T/dummy.dmg") --keychain-profile Other-profile --wait --output-format json" "dry run submits the .dmg itself with the chosen profile"
lacks out "ditto" "dry run does not zip a .dmg"
has out "dry-run: xcrun stapler staple $(shown "$T/dummy.dmg")" "dry run staples the .dmg"
expect_exit 0 "notarize.sh --dry-run on a .zip exits 0" Tools/notarize.sh "$T/dummy.zip" --dry-run
has out "dry-run: xcrun notarytool submit $(shown "$T/dummy.zip") --keychain-profile MAD-notary --wait --output-format json" "dry run submits the .zip as is"
lacks out "stapler" "dry run never staples a .zip"
# --- Task 3: make-dmg.sh ---
mkdir -p "$T/dmg" "$T/Empty.app/Contents"
expect_exit 0 "make-dmg.sh passes bash -n" bash -n Tools/make-dmg.sh
if [ -x Tools/make-dmg.sh ]; then ok "make-dmg.sh is executable"; else fail "make-dmg.sh is executable"; fi
expect_exit 0 "make-dmg.sh --help exits 0" Tools/make-dmg.sh --help
has out 'Usage: Tools/make-dmg.sh <app> [--output dist/<name>.dmg] [--identity "<display name>"] [--volname "<name>"]' "make-dmg.sh --help prints the usage line"
expect_exit 64 "make-dmg.sh without an app exits 64" Tools/make-dmg.sh
has err "error: missing <app>" "make-dmg.sh names the missing app"
expect_exit 64 "make-dmg.sh rejects a path that is not a .app" Tools/make-dmg.sh "$T/notes.txt" --output "$T/dmg/x.dmg"
expect_exit 64 "make-dmg.sh rejects a .app without Contents/Info.plist" Tools/make-dmg.sh "$T/Empty.app" --output "$T/dmg/x.dmg"
expect_exit 64 "make-dmg.sh wants an --output ending in .dmg" Tools/make-dmg.sh "$T/Fake.app" --output "$T/dmg/Fake.img"
expect_exit 64 "make-dmg.sh rejects an unknown option" Tools/make-dmg.sh "$T/Fake.app" --background "$T/notes.txt"
expect_exit 0 "make-dmg.sh builds a DMG from the fake app" Tools/make-dmg.sh "$T/Fake.app" --output "$T/dmg/Fake.dmg" --volname "Fake Test"
LAST="$(tail -n 1 "$T/out")"
if [ "$LAST" = "$T/dmg/Fake.dmg" ]; then ok "make-dmg.sh prints the DMG path last"; else fail "make-dmg.sh prints the DMG path last (got: $LAST)"; fi
expect_exit 0 "hdiutil verify accepts the DMG" hdiutil verify "$T/dmg/Fake.dmg"
expect_exit 0 "hdiutil imageinfo reads the DMG" hdiutil imageinfo "$T/dmg/Fake.dmg"
has out "Format: UDZO" "the DMG is UDZO (compressed, read-only)"
MNT="$(mktemp -d "$T/mnt.XXXXXX")"
expect_exit 0 "the DMG mounts read-only" hdiutil attach -nobrowse -readonly -mountpoint "$MNT" "$T/dmg/Fake.dmg"
if [ -f "$MNT/Fake.app/Contents/Info.plist" ]; then ok "the DMG holds Fake.app"; else fail "the DMG holds Fake.app"; fi
LINK="$(readlink "$MNT/Applications" || true)"
if [ "$LINK" = "/Applications" ]; then ok "the DMG has the Applications symlink"; else fail "the DMG has the Applications symlink (got: $LINK)"; fi
expect_exit 0 "diskutil reads the mounted volume" diskutil info "$MNT"
has out "Fake Test" "the volume is named by --volname"
# Spotlight can hold a fresh volume busy for a moment; a forced detach is the fallback.
if hdiutil detach "$MNT" >"$T/out" 2>"$T/err" || hdiutil detach "$MNT" -force >"$T/out" 2>"$T/err"; then
    ok "the DMG detaches"
else
    fail "the DMG detaches"
fi
MNT=""
mkdir -p "$T/mini/Tools" "$T/mini/App"
cp Tools/make-dmg.sh "$T/mini/Tools/make-dmg.sh"
printf 'settings:\n  base:\n    CURRENT_PROJECT_VERSION: "1"\n    MARKETING_VERSION: "9.8.7"\n' > "$T/mini/App/project.yml"
expect_exit 0 "make-dmg.sh without --output builds dist/macOS-App-Duplicator-<version>.dmg" "$T/mini/Tools/make-dmg.sh" "$T/Fake.app"
if [ -f "$T/mini/dist/macOS-App-Duplicator-9.8.7.dmg" ]; then ok "the default DMG name carries MARKETING_VERSION"; else fail "the default DMG name carries MARKETING_VERSION"; fi
LAST="$(tail -n 1 "$T/out")"
if [ "$LAST" = "$T/mini/dist/macOS-App-Duplicator-9.8.7.dmg" ]; then ok "the default DMG path is printed last"; else fail "the default DMG path is printed last (got: $LAST)"; fi
# --- Task 4: release.sh and publish-release.sh ---
TEST_ID="Developer ID Application: Release Test (TEAM000000)"
# Stand-ins that log their call and fail: a dry run must never build, sign, notarize or touch a disk image. The xcrun
# stand-in has its own folder because the missing-profile check needs the real xcrun.
mkdir -p "$T/trap" "$T/trap-xcrun"
for tool in xcodegen xcodebuild swift hdiutil codesign spctl ditto; do
    printf '#!/bin/sh\necho "%s $*" >> "%s/trap.log"\nexit 1\n' "$tool" "$T" > "$T/trap/$tool"
    chmod 755 "$T/trap/$tool"
done
printf '#!/bin/sh\necho "xcrun $*" >> "%s/trap.log"\nexit 1\n' "$T" > "$T/trap-xcrun/xcrun"
chmod 755 "$T/trap-xcrun/xcrun"
TRAP_PATH="$T/trap-xcrun:$T/trap:$PATH"
expect_exit 0 "release.sh passes bash -n" bash -n Tools/release.sh
if [ -x Tools/release.sh ]; then ok "release.sh is executable"; else fail "release.sh is executable"; fi
expect_exit 0 "release.sh --help exits 0" Tools/release.sh --help
has out 'Usage: Tools/release.sh --identity "Developer ID Application: <name> (<team>)" [--profile NAME] [--skip-notarize] [--allow-dirty] [--dry-run]' "release.sh --help prints the usage line"
expect_exit 64 "release.sh without --identity exits 64" Tools/release.sh --dry-run
has err "--identity is required" "release.sh asks for --identity"
expect_exit 64 "release.sh refuses an identity that is not Developer ID Application" Tools/release.sh --identity "Apple Development: Release Test (TEAM000000)" --dry-run
expect_exit 64 "release.sh rejects an unknown option" Tools/release.sh --identity "$TEST_ID" --notary-password x --dry-run
V="$(grep -E 'MARKETING_VERSION:' App/project.yml | head -1 | sed -E 's/.*"([^"]+)".*/\1/' || true)"
REL_APP="$REPO/.build/DerivedData/Build/Products/Release/macOS App Duplicator.app"
expect_exit 0 "release.sh --dry-run exits 0" env PATH="$TRAP_PATH" Tools/release.sh --identity "$TEST_ID" --allow-dirty --dry-run
has out "release: macOS App Duplicator $V (" "dry run reports the version from App/project.yml"
has out "dry-run: xcrun notarytool history --keychain-profile MAD-notary" "dry run checks the notary profile first"
has out "dry-run: Tools/build-app.sh --identity $(shown "$TEST_ID") --configuration Release" "dry run builds Release with the identity"
has out "dry-run: codesign --verify --deep --strict --verbose=2 $(shown "$REL_APP")" "dry run verifies the signature"
has out "Timestamp=" "dry run checks the secure timestamps"
has out "dry-run: Tools/notarize.sh $(shown "$REL_APP") --profile MAD-notary" "dry run notarizes the app"
has out "dry-run: Tools/make-dmg.sh $(shown "$REL_APP") --identity $(shown "$TEST_ID") --output dist/macOS-App-Duplicator-$V.dmg" "dry run builds the signed DMG"
has out "dry-run: Tools/notarize.sh dist/macOS-App-Duplicator-$V.dmg --profile MAD-notary" "dry run notarizes the DMG"
has out "dry-run: spctl --assess --type open --context context:primary-signature -v dist/macOS-App-Duplicator-$V.dmg" "dry run asks Gatekeeper about the DMG"
has out "SHA256SUMS" "dry run writes dist/SHA256SUMS"
if [ -e "$T/trap.log" ]; then fail "dry run runs no build, signing, notary or disk-image tool"; else ok "dry run runs no build, signing, notary or disk-image tool"; fi
expect_exit 0 "release.sh --skip-notarize --dry-run exits 0" env PATH="$TRAP_PATH" Tools/release.sh --identity "$TEST_ID" --allow-dirty --skip-notarize --dry-run
lacks out "notarytool" "--skip-notarize never calls notarytool"
lacks out "Tools/notarize.sh" "--skip-notarize never calls notarize.sh"
has out "spctl --assess --type execute" "--skip-notarize still prints the Gatekeeper checks"
expect_exit 69 "release.sh exits 69 before building when the profile is missing" env PATH="$T/trap:$PATH" Tools/release.sh --identity "$TEST_ID" --allow-dirty --profile MAD-notary-does-not-exist
has err "xcrun notarytool store-credentials MAD-notary-does-not-exist --apple-id <your Apple ID> --team-id 4NQ2UVJ4EZ" "release.sh prints the store-credentials command"
if [ -e "$T/trap.log" ]; then fail "release.sh builds nothing without a profile"; else ok "release.sh builds nothing without a profile"; fi
mkdir -p "$T/rel/Tools" "$T/rel/App"
cp Tools/release.sh "$T/rel/Tools/release.sh"
printf 'settings:\n  base:\n    CURRENT_PROJECT_VERSION: "42"\n    MARKETING_VERSION: "9.8.7"\n' > "$T/rel/App/project.yml"
tgit -C "$T/rel" init -q
tgit -C "$T/rel" add Tools/release.sh App/project.yml
tgit -C "$T/rel" commit -q -m "release test fixture"
printf 'dirty\n' > "$T/rel/dirty-file"
expect_exit 1 "release.sh refuses a dirty tree" env PATH="$TRAP_PATH" "$T/rel/Tools/release.sh" --identity "$TEST_ID" --dry-run
has err "uncommitted changes" "release.sh names the problem"
has err "--allow-dirty" "release.sh names the override"
rm -f "$T/rel/dirty-file"
expect_exit 0 "release.sh accepts a clean tree" env PATH="$TRAP_PATH" "$T/rel/Tools/release.sh" --identity "$TEST_ID" --dry-run
has out "release: macOS App Duplicator 9.8.7 (42)" "release.sh reads both version keys"
expect_exit 0 "publish-release.sh passes bash -n" bash -n Tools/publish-release.sh
if [ -x Tools/publish-release.sh ]; then ok "publish-release.sh is executable"; else fail "publish-release.sh is executable"; fi
expect_exit 0 "publish-release.sh --help exits 0" Tools/publish-release.sh --help
has out 'Usage: Tools/publish-release.sh <tag> <dmg> --notes <file> [--title "<title>"] [--dry-run]' "publish-release.sh --help prints the usage line"
expect_exit 64 "publish-release.sh without arguments exits 64" Tools/publish-release.sh
expect_exit 64 "publish-release.sh requires --notes" Tools/publish-release.sh v9.9.9 "$T/dummy.dmg" --dry-run
expect_exit 64 "publish-release.sh rejects a missing DMG" Tools/publish-release.sh v9.9.9 "$T/missing.dmg" --notes "$T/notes.txt" --dry-run
expect_exit 64 "publish-release.sh rejects a malformed tag" Tools/publish-release.sh 'v9 9' "$T/dummy.dmg" --notes "$T/notes.txt" --dry-run
# Stand-in gh scripts: gh-out answers "not logged in", gh-in answers "logged in"; both only log their arguments.
mkdir -p "$T/gh-out" "$T/gh-in"
printf '#!/bin/sh\necho "$*" >> "%s/gh.log"\nexit 1\n' "$T" > "$T/gh-out/gh"
printf '#!/bin/sh\necho "$*" >> "%s/gh.log"\nexit 0\n' "$T" > "$T/gh-in/gh"
chmod 755 "$T/gh-out/gh" "$T/gh-in/gh"
expect_exit 69 "publish-release.sh exits 69 when gh is not logged in" env PATH="$T/gh-out:$PATH" Tools/publish-release.sh v0.6.0 "$T/dummy.dmg" --notes "$T/notes.txt" --dry-run
has err "gh auth login" "publish-release.sh says how to log in"
expect_exit 64 "publish-release.sh refuses a tag that does not exist" env PATH="$T/gh-in:$PATH" Tools/publish-release.sh v0.0.0-missing "$T/dummy.dmg" --notes "$T/notes.txt" --dry-run
has err "does not exist" "publish-release.sh names the missing tag"
expect_exit 64 "publish-release.sh refuses a tag that is not at HEAD" env PATH="$T/gh-in:$PATH" Tools/publish-release.sh v0.6.0 "$T/dummy.dmg" --notes "$T/notes.txt" --dry-run
has err "not at HEAD" "publish-release.sh explains the tag mismatch"
mkdir -p "$T/pub/Tools"
cp Tools/publish-release.sh "$T/pub/Tools/publish-release.sh"
printf '/dist/\n' > "$T/pub/.gitignore"
tgit -C "$T/pub" init -q
tgit -C "$T/pub" add .gitignore Tools/publish-release.sh
tgit -C "$T/pub" commit -q -m "publish test fixture"
tgit -C "$T/pub" tag -a v9.9.9 -m "v9.9.9"
printf 'First notarized release.\n' > "$T/notes.md"
SUM="$(cd "$T" >/dev/null && shasum -a 256 dummy.dmg)"
rm -f "$T/gh.log"
expect_exit 0 "publish-release.sh --dry-run exits 0 for a tag at HEAD" env PATH="$T/gh-in:$PATH" "$T/pub/Tools/publish-release.sh" v9.9.9 "$T/dummy.dmg" --notes "$T/notes.md" --dry-run
has out "dry-run: git push origin v9.9.9" "dry run pushes the tag"
has out "dry-run: gh release create v9.9.9 $(shown "$T/dummy.dmg") --title v9.9.9 --notes-file $(shown "$T/pub/dist/release-notes-v9.9.9.md") --verify-tag" "dry run creates the release from the pushed tag with the DMG and the notes copy"
has out "nothing was pushed or published" "dry run says nothing was published"
if [ -f "$T/pub/dist/release-notes-v9.9.9.md" ]; then ok "dry run writes the notes copy into dist/"; else fail "dry run writes the notes copy into dist/"; fi
has pub/dist/release-notes-v9.9.9.md "First notarized release." "the notes copy keeps the notes"
has pub/dist/release-notes-v9.9.9.md "## SHA-256" "the notes copy gains a SHA-256 section"
has pub/dist/release-notes-v9.9.9.md "$SUM" "the SHA-256 section holds shasum -a 256 of the DMG"
has gh.log "auth status" "publish-release.sh checks gh auth status"
lacks gh.log "release create" "dry run never calls gh release create"

# --- TOOLS-1: publish-release.sh refuses a DMG that is not notarized, stapled and accepted ---
# Stand-ins for every tool that would look at the DMG, push or publish. Each logs its call to $STANDIN_LOG;
# STANDIN_FAIL names the one thing that fails. The git stand-in swallows "push" and hands everything else to the real git.
# The hdiutil stand-in "mounts" a fake app holding STANDIN_BUNDLE_ID and STANDIN_VERSION, and "detaches" by emptying
# the mount folder.
mkdir -p "$T/stand" "$T/stand-tmp"
REAL_GIT="$(command -v git)"
cat > "$T/stand/git" <<SH
#!/bin/sh
if [ "\$1" = "push" ]; then
    echo "git \$*" >> "\$STANDIN_LOG"
    exit 0
fi
exec "$REAL_GIT" "\$@"
SH
cat > "$T/stand/gh" <<'SH'
#!/bin/sh
echo "gh $*" >> "$STANDIN_LOG"
exit 0
SH
cat > "$T/stand/xcrun" <<'SH'
#!/bin/sh
echo "xcrun $*" >> "$STANDIN_LOG"
case "$1 $2 $3" in
    "stapler validate "*.dmg) [ "$STANDIN_FAIL" != "staple-dmg" ] ;;
    "stapler validate "*.app) [ "$STANDIN_FAIL" != "staple-app" ] ;;
    *) exit 1 ;;
esac
SH
cat > "$T/stand/spctl" <<'SH'
#!/bin/sh
echo "spctl $*" >> "$STANDIN_LOG"
case "$1 $2 $3" in
    "--assess --type open") [ "$STANDIN_FAIL" != "gatekeeper-dmg" ] ;;
    "--assess --type execute") [ "$STANDIN_FAIL" != "gatekeeper-app" ] ;;
    *) exit 1 ;;
esac
SH
cat > "$T/stand/codesign" <<'SH'
#!/bin/sh
echo "codesign $*" >> "$STANDIN_LOG"
[ "$STANDIN_FAIL" != "signature" ]
SH
cat > "$T/stand/hdiutil" <<'SH'
#!/bin/sh
echo "hdiutil $*" >> "$STANDIN_LOG"
verb="$1"
shift
case "$verb" in
    attach)
        [ "$STANDIN_FAIL" != "attach" ] || exit 1
        mp=""
        while [ $# -gt 0 ]; do
            [ "$1" != "-mountpoint" ] || mp="$2"
            shift
        done
        [ -d "$mp" ] || exit 1
        app="$mp/macOS App Duplicator.app"
        mkdir -p "$app/Contents"
        cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$STANDIN_BUNDLE_ID</string>
<key>CFBundleShortVersionString</key><string>$STANDIN_VERSION</string>
</dict></plist>
PLIST
        [ "$STANDIN_FAIL" != "second-app" ] || mkdir "$mp/Extra.app"
        if [ "$STANDIN_FAIL" = "linked-app" ]; then
            rm -rf "$STANDIN_OUTSIDE"
            mv "$app" "$STANDIN_OUTSIDE"
            ln -s "$STANDIN_OUTSIDE" "$app"
        fi
        ;;
    detach)
        case "$1" in
            */mad-publish.*) rm -rf "$1"/* ;;
            *) exit 1 ;;
        esac
        ;;
    *) exit 1 ;;
esac
SH
chmod 755 "$T/stand/git" "$T/stand/gh" "$T/stand/xcrun" "$T/stand/spctl" "$T/stand/codesign" "$T/stand/hdiutil"

# publish_standins <failure> <bundle id> <version>: a real (not dry) publish of v9.9.9 against the stand-ins.
publish_standins() {
    rm -f "$T/standin.log"
    env PATH="$T/stand:$PATH" TMPDIR="$T/stand-tmp" STANDIN_LOG="$T/standin.log" STANDIN_FAIL="$1" \
        STANDIN_BUNDLE_ID="$2" STANDIN_VERSION="$3" STANDIN_OUTSIDE="$T/outside.app" \
        "$T/pub/Tools/publish-release.sh" v9.9.9 "$T/dummy.dmg" --notes "$T/notes.md"
}

# detached <label>: whatever was attached was detached, and no mount folder is left behind.
detached() {
    if grep -qF "hdiutil attach" "$T/standin.log" && ! grep -qF "hdiutil detach" "$T/standin.log"; then
        fail "$1 (attached and never detached)"
    fi
    if [ -n "$(ls -A "$T/stand-tmp")" ]; then
        fail "$1 (a mount folder is left in TMPDIR)"
    fi
    ok "$1"
}

# publish_refusal <name> <failure> <bundle id> <version> <error text>
publish_refusal() {
    expect_exit 1 "publish-release.sh refuses $1" publish_standins "$2" "$3" "$4"
    has err "$5" "$1: the refusal names the check"
    lacks standin.log "git push" "$1: nothing is pushed"
    lacks standin.log "gh release create" "$1: nothing is published"
    detached "$1: the volume is detached"
}

MAD_ID="com.mikekuta.MacAppDuplicator"
publish_refusal "a DMG that is not stapled" staple-dmg "$MAD_ID" 9.9.9 "the DMG has no stapled notarization ticket"
publish_refusal "a DMG Gatekeeper rejects" gatekeeper-dmg "$MAD_ID" 9.9.9 "Gatekeeper rejects the DMG"
publish_refusal "a DMG that does not mount" attach "$MAD_ID" 9.9.9 "could not mount"
publish_refusal "an app that is not stapled" staple-app "$MAD_ID" 9.9.9 "the app in the DMG has no stapled notarization ticket"
publish_refusal "an app Gatekeeper rejects" gatekeeper-app "$MAD_ID" 9.9.9 "Gatekeeper rejects the app"
publish_refusal "a broken app signature" signature "$MAD_ID" 9.9.9 "the app's signature does not verify"
publish_refusal "a wrong bundle identifier" none com.example.other 9.9.9 "bundle identifier is \"com.example.other\""
publish_refusal "a version that is not the tag's" none "$MAD_ID" 9.9.8 "version is \"9.9.8\""
publish_refusal "two apps in the DMG" second-app "$MAD_ID" 9.9.9 "exactly one .app"
publish_refusal "an app that is a link out of the DMG" linked-app "$MAD_ID" 9.9.9 "symbolic link"

expect_exit 0 "publish-release.sh publishes a DMG that passes every check" publish_standins none "$MAD_ID" 9.9.9
has standin.log "xcrun stapler validate $T/dummy.dmg" "the DMG's ticket is validated"
has standin.log "spctl --assess --type open --context context:primary-signature -v $T/dummy.dmg" "Gatekeeper assesses the DMG"
has standin.log "hdiutil attach -readonly -nobrowse -mountpoint $T/stand-tmp/mad-publish." "the DMG is mounted read-only in a temporary folder"
has standin.log "spctl --assess --type execute -v" "Gatekeeper assesses the app"
has standin.log "codesign --verify --deep --strict" "the app's signature is verified"
has standin.log "git push origin v9.9.9" "then the tag is pushed"
has standin.log "gh release create v9.9.9" "then the release is created"
DETACH_LINE="$(grep -nF "hdiutil detach" "$T/standin.log" | head -1 | cut -d: -f1 || true)"
PUSH_LINE="$(grep -nF "git push" "$T/standin.log" | head -1 | cut -d: -f1 || true)"
if [ -n "$DETACH_LINE" ] && [ -n "$PUSH_LINE" ] && [ "$DETACH_LINE" -lt "$PUSH_LINE" ]; then
    ok "the volume is detached before the push"
else
    fail "the volume is detached before the push"
fi
detached "a successful publish leaves nothing mounted"

# A dry run prints the checks and runs none of them.
rm -f "$T/trap.log"
expect_exit 0 "publish-release.sh --dry-run exits 0 with every DMG tool failing" env PATH="$T/trap-xcrun:$T/trap:$T/gh-in:$PATH" "$T/pub/Tools/publish-release.sh" v9.9.9 "$T/dummy.dmg" --notes "$T/notes.md" --dry-run
if [ -e "$T/trap.log" ]; then fail "dry run calls no stapler, spctl, codesign or hdiutil"; else ok "dry run calls no stapler, spctl, codesign or hdiutil"; fi
has out "dry-run: xcrun stapler validate $(shown "$T/dummy.dmg")" "dry run prints the DMG ticket check"
has out "dry-run: spctl --assess --type open --context context:primary-signature -v $(shown "$T/dummy.dmg")" "dry run prints the DMG Gatekeeper check"
has out "dry-run: hdiutil attach -readonly -nobrowse -mountpoint" "dry run prints the mount"
has out "dry-run: spctl --assess --type execute -v" "dry run prints the app Gatekeeper check"
has out "dry-run: codesign --verify --deep --strict" "dry run prints the app signature check"
has out "com.mikekuta.MacAppDuplicator and version 9.9.9" "dry run prints the identifier and version check"

# --- release.sh checks the build number, Sparkle's nested code and the update keys ---
# A fixture repository with stand-in build-app.sh, make-dmg.sh, codesign and spctl, so a whole --skip-notarize run is
# safe: nothing is built, signed or mounted. The stand-ins take the fault to inject from SIX_FAULT and SIX_BAD.
SIX_APP="$T/sixapp/macOS App Duplicator.app"
SIX_FEED="https://github.com/cubbieblue16/MacAppDuplicator/releases/latest/download/appcast.xml"
SIX_KEY="$(head -c 32 /dev/zero | base64)"
mkdir -p "$T/six/Tools" "$T/six/App" "$T/sign"
cp Tools/release.sh "$T/six/Tools/release.sh"
printf 'dist/\n' > "$T/six/.gitignore"
cat > "$T/six/Tools/build-app.sh" <<'BUILD'
#!/bin/sh
echo "build-app $*" >> "$SIX_LOG"
fw="$SIX_APP/Contents/Frameworks/Sparkle.framework"
rm -rf "$SIX_APP"
mkdir -p "$SIX_APP/Contents/Resources" "$fw/Versions/B/Updater.app"
: > "$SIX_APP/Contents/Resources/Launcher"
: > "$SIX_APP/Contents/Resources/WebShell"
: > "$fw/Versions/B/Autoupdate"
case "$SIX_FAULT" in
    xpc-version) mkdir "$fw/Versions/B/XPCServices" ;;
    xpc-link) ln -s Versions/Current/XPCServices "$fw/XPCServices" ;;
    no-autoupdate) rm "$fw/Versions/B/Autoupdate" ;;
esac
plist="$SIX_APP/Contents/Info.plist"
plutil -create xml1 "$plist"
if [ "$SIX_FAULT" != "no-feed" ]; then plutil -insert SUFeedURL -string "$SIX_FEED_VALUE" "$plist"; fi
if [ "$SIX_FAULT" != "no-key" ]; then plutil -insert SUPublicEDKey -string "$SIX_KEY_VALUE" "$plist"; fi
echo "$SIX_APP"
BUILD
cat > "$T/six/Tools/make-dmg.sh" <<'DMG'
#!/bin/sh
echo "make-dmg $*" >> "$SIX_LOG"
while [ $# -gt 0 ]; do
    if [ "$1" = "--output" ]; then mkdir -p dist && echo dmg > "$2"; fi
    shift
done
DMG
cat > "$T/sign/codesign" <<'SIGN'
#!/bin/sh
echo "codesign $*" >> "$SIX_LOG"
[ "$1" = "-dvv" ] || exit 0
timestamp="Timestamp=22 Dec 2026 at 09:00:00"
flags="0x10000(runtime)"
team="4NQ2UVJ4EZ"
case "$2" in
    *"$SIX_BAD")
        case "$SIX_FAULT" in
            timestamp) timestamp="Signed Time=22 Dec 2026 at 09:00:00" ;;
            runtime) flags="0x2(adhoc)" ;;
            team) team="0000000000" ;;
        esac
        ;;
esac
printf 'CodeDirectory v=20500 size=1 flags=%s hashes=1+0 location=embedded\n%s\nTeamIdentifier=%s\n' "$flags" "$timestamp" "$team" >&2
SIGN
printf '#!/bin/sh\nexit 0\n' > "$T/sign/spctl"
chmod 755 "$T/six/Tools/build-app.sh" "$T/six/Tools/make-dmg.sh" "$T/sign/codesign" "$T/sign/spctl"

# six_commit <build number>: commits the fixture's App/project.yml with that CURRENT_PROJECT_VERSION.
six_commit() {
    printf 'settings:\n  base:\n    CURRENT_PROJECT_VERSION: "%s"\n    MARKETING_VERSION: "9.8.7"\n' "$1" > "$T/six/App/project.yml"
    tgit -C "$T/six" add -A
    tgit -C "$T/six" commit -q --allow-empty -m "build $1"
}

# six_release <fault> <path suffix it applies to> [feed] [key]
six_release() {
    rm -rf "$T/six.log" "$T/six/dist" "$T/sixapp"
    env PATH="$T/sign:$PATH" SIX_LOG="$T/six.log" SIX_APP="$SIX_APP" SIX_FAULT="$1" SIX_BAD="$2" \
        SIX_FEED_VALUE="${3-$SIX_FEED}" SIX_KEY_VALUE="${4-$SIX_KEY}" \
        "$T/six/Tools/release.sh" --identity "$TEST_ID" --skip-notarize
}

# six_refuses <what> <stderr text> <fault> <path suffix> [feed] [key]: exit 1, the reason, and no DMG.
six_refuses() {
    local what="$1" reason="$2"
    shift 2
    expect_exit 1 "release.sh refuses $what" six_release "$@"
    has err "$reason" "release.sh names the problem: $what"
    if [ -e "$T/six/dist/macOS-App-Duplicator-9.8.7.dmg" ]; then
        fail "no DMG is made: $what"
    else
        ok "no DMG is made: $what"
    fi
}

tgit -C "$T/six" init -q
six_commit 42
expect_exit 0 "release.sh passes a correct build with no v* tag" six_release none none
has out "release: no v* tag yet" "release.sh says there is no tag to compare with"
for label in "macOS App Duplicator.app" "Contents/Resources/Launcher" "Contents/Resources/WebShell" \
    "Sparkle.framework/Autoupdate" "Sparkle.framework/Updater.app" "Sparkle.framework"; do
    has out "release: signature ok: $label" "release.sh checks the signature of $label"
done
lacks out "TeamIdentifier" "release.sh prints no signature details"
has out "release: no XPCServices in Sparkle.framework" "release.sh reports the XPC services check"
has out "release: update feed address ok" "release.sh reports the feed check"
has out "release: update public key ok" "release.sh reports the key check"
if [ -s "$T/six/dist/SHA256SUMS" ]; then ok "a passing run reaches dist/SHA256SUMS"; else fail "a passing run reaches dist/SHA256SUMS"; fi

# v1.10.0 is the newest tag by version order; v1.2.0 would win a plain text sort.
six_commit 30
tgit -C "$T/six" tag v1.2.0
six_commit 41
tgit -C "$T/six" tag v1.10.0
six_commit 42
expect_exit 0 "release.sh accepts a build number above the newest tag's" six_release none none
has out "release: build number ok: 42 is greater than 41 at v1.10.0" "release.sh compares with the newest tag by version"
six_commit 41
six_refuses "an equal build number" "build number 41 is not greater than 41 at v1.10.0" none none
if [ -e "$T/six.log" ]; then fail "an equal build number is refused before building"; else ok "an equal build number is refused before building"; fi
six_commit 35
six_refuses "a lower build number" "build number 35 is not greater than 41 at v1.10.0" none none
if [ -e "$T/six.log" ]; then fail "a lower build number is refused before building"; else ok "a lower build number is refused before building"; fi

# A dry run prints the new checks and runs none of them: the build number here would be refused.
mkdir -p "$T/trap-six"
for tool in codesign spctl plutil base64; do
    printf '#!/bin/sh\necho "%s $*" >> "%s/trap.log"\nexit 1\n' "$tool" "$T" > "$T/trap-six/$tool"
    chmod 755 "$T/trap-six/$tool"
done
rm -f "$T/trap.log"
expect_exit 0 "release.sh --dry-run runs no new check" env PATH="$T/trap-six:$PATH" "$T/six/Tools/release.sh" --identity "$TEST_ID" --skip-notarize --dry-run
if [ -e "$T/trap.log" ]; then fail "dry run calls no codesign, spctl, plutil or base64"; else ok "dry run calls no codesign, spctl, plutil or base64"; fi
has out "dry-run: check CURRENT_PROJECT_VERSION (35) is greater than at the newest v* tag" "dry run prints the build number check"
has out "hardened runtime flag, TeamIdentifier=4NQ2UVJ4EZ" "dry run prints the runtime and team checks"
has out "Sparkle.framework/Versions/B/Autoupdate" "dry run lists Sparkle's nested code"
has out "Sparkle.framework/Versions/B/Updater.app" "dry run lists Sparkle's updater app"
has out "dry-run: check there is no XPCServices in" "dry run prints the XPC services check"
has out "dry-run: check SUFeedURL is $SIX_FEED" "dry run prints the feed check"
has out "dry-run: check SUPublicEDKey decodes to 32 bytes" "dry run prints the key check"

six_commit 42
six_refuses "Sparkle's versioned XPCServices" "XPCServices" xpc-version none
six_refuses "the XPCServices link" "XPCServices" xpc-link none
six_refuses "a missing Autoupdate" "Sparkle.framework/Autoupdate is missing" no-autoupdate none
for part in "macOS App Duplicator.app:macOS App Duplicator.app" "Contents/Resources/Launcher:Resources/Launcher" \
    "Contents/Resources/WebShell:Resources/WebShell" "Sparkle.framework/Autoupdate:B/Autoupdate" \
    "Sparkle.framework/Updater.app:B/Updater.app" "Sparkle.framework:Frameworks/Sparkle.framework"; do
    label="${part%%:*}"
    suffix="${part#*:}"
    six_refuses "a missing timestamp on $label" "$label has no secure timestamp" timestamp "$suffix"
    six_refuses "a missing runtime flag on $label" "$label does not have the hardened runtime" runtime "$suffix"
    six_refuses "another team on $label" "$label is not signed by team 4NQ2UVJ4EZ" team "$suffix"
done
six_refuses "another feed address" "SUFeedURL" none none "https://example.com/appcast.xml"
six_refuses "a missing feed address" "SUFeedURL" no-feed none
six_refuses "a missing public key" "SUPublicEDKey" no-key none
six_refuses "a public key of 31 bytes" "SUPublicEDKey" none none "$SIX_FEED" "$(head -c 31 /dev/zero | base64)"
six_refuses "a public key that is not base64" "SUPublicEDKey" none none "$SIX_FEED" "not a key"

echo "PASS $N checks"
