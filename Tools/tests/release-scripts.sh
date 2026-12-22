#!/usr/bin/env bash
# Tests for the Phase 7 release scripts in Tools/. Usage: Tools/tests/release-scripts.sh
# Runs bash -n, --help, usage errors, --dry-run, the missing-keychain-profile path, every refusal against stand-in tools,
# and real hdiutil disk images of fake apps. When Tools/build-app.sh has put Sparkle in .build, make-appcast.sh also runs
# the real generate_appcast. Feeds are signed with throwaway key files made for the run and never printed: no keychain.
# Never uses the network, never submits anything to Apple, never staples, never pushes, never calls the real gh, and
# never touches ~/Applications, /Applications or the installed app. Everything it writes lives in one mktemp -d folder
# that is removed on exit (a disk image it mounted is detached first; so is generate_appcast's cache folder if the run
# created it). Prints "ok <n> <check>" per check and "PASS <n> checks" at the end; stops with "FAIL <n> <check>" and
# exit 1 at the first failure.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/../.." >/dev/null && pwd)"
cd "$REPO"

TMPROOT="${TMPDIR:-/tmp}"
T="$(mktemp -d "${TMPROOT%/}/mad-release-scripts.XXXXXX")"
MNT=""
# Set only when this run is the one that creates generate_appcast's cache folder.
SPARKLE_CACHE=""

cleanup() {
    if [ -n "$MNT" ]; then
        hdiutil detach "$MNT" -quiet >/dev/null 2>&1 || hdiutil detach "$MNT" -force -quiet >/dev/null 2>&1 || true
    fi
    if [ -n "$SPARKLE_CACHE" ]; then
        rm -rf "$SPARKLE_CACHE" || true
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

# build-app.sh's two guards, run for real in a fixture folder with stand-ins: the tracked Package.resolved comes back
# after every exit, and a Sparkle checkout at any commit but the reviewed one stops the build.
BA="$T/build-app"
mkdir -p "$BA/repo/Tools" "$BA/bin" "$BA/tmp"
cp Tools/build-app.sh "$BA/repo/Tools/"
SPARKLE_PIN="bef2743ccad93e1c04e70c44cd80252d90d2637f"
printf '#!/bin/sh\nexit 0\n' > "$BA/bin/xcodegen"
printf '#!/bin/sh\nexit 0\n' > "$BA/bin/swift"
printf '#!/bin/sh\nprintf "%%s\\n" "$STANDIN_COMMIT"\n' > "$BA/bin/git"
cat > "$BA/bin/xcodebuild" <<'SH'
#!/bin/sh
echo "app pin" >> Package.resolved
mkdir -p ".build/DerivedData/Build/Products/Debug/macOS App Duplicator.app"
exit "${STANDIN_XC:-0}"
SH
chmod 755 "$BA/bin/"*

build_app() { # build_app <xcodebuild exit status> <Sparkle commit>
    printf 'original pins\n' > "$BA/repo/Package.resolved"
    STANDIN_XC="$1" STANDIN_COMMIT="$2" PATH="$BA/bin:$PATH" TMPDIR="$BA/tmp" "$BA/repo/Tools/build-app.sh"
}

restored() { # restored <label>: the root Package.resolved is as it was and the saved copy is gone
    if [ "$(cat "$BA/repo/Package.resolved")" = "original pins" ] && [ -z "$(ls -A "$BA/tmp")" ]; then
        ok "$1"
    else
        fail "$1"
    fi
}

expect_exit 0 "build-app.sh builds with the reviewed Sparkle commit (stand-ins)" build_app 0 "$SPARKLE_PIN"
restored "a finished build: Package.resolved is put back"
expect_exit 65 "build-app.sh passes on an xcodebuild failure" build_app 65 "$SPARKLE_PIN"
restored "a failed build: Package.resolved is put back"
expect_exit 1 "build-app.sh refuses another Sparkle commit" build_app 0 "0000000000000000000000000000000000000000"
has err "not the reviewed commit $SPARKLE_PIN" "another Sparkle commit: the refusal names the reviewed one"
restored "another Sparkle commit: Package.resolved is put back"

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
printf 'not a real disk image\n' > "$T/macOS-App-Duplicator-9.9.9.dmg"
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
expect_exit 64 "notarize.sh takes one path only" Tools/notarize.sh "$T/Fake.app" "$T/macOS-App-Duplicator-9.9.9.dmg" --dry-run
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
expect_exit 0 "notarize.sh --dry-run on a .dmg exits 0" Tools/notarize.sh "$T/macOS-App-Duplicator-9.9.9.dmg" --profile Other-profile --dry-run
has out "dry-run: xcrun notarytool submit $(shown "$T/macOS-App-Duplicator-9.9.9.dmg") --keychain-profile Other-profile --wait --output-format json" "dry run submits the .dmg itself with the chosen profile"
lacks out "ditto" "dry run does not zip a .dmg"
has out "dry-run: xcrun stapler staple $(shown "$T/macOS-App-Duplicator-9.9.9.dmg")" "dry run staples the .dmg"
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
# --- Task 8: verify-appcast.swift ---
# Throwaway keys made here and feeds written by hand. The private key files stay in $T and are never printed.
cat > "$T/ed.swift" <<'SWIFT'
import CryptoKit
import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments[0] {
case "new":
    let key = Curve25519.Signing.PrivateKey()
    let secret = Data(key.rawRepresentation.base64EncodedString().utf8)
    guard FileManager.default.createFile(atPath: arguments[1], contents: secret, attributes: [.posixPermissions: 0o600])
    else { exit(1) }
    try Data(key.publicKey.rawRepresentation.base64EncodedString().utf8).write(to: URL(fileURLWithPath: arguments[2]))
case "sign":
    let seed = Data(base64Encoded: try String(contentsOfFile: arguments[1], encoding: .utf8))!
    let key = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
    print(try key.signature(for: Data(contentsOf: URL(fileURLWithPath: arguments[2]))).base64EncodedString())
default:
    exit(64)
}
SWIFT
expect_exit 0 "the test signing helper compiles" xcrun swiftc -o "$T/ed" "$T/ed.swift"
expect_exit 0 "verify-appcast.swift compiles" xcrun swiftc -o "$T/verify" Tools/verify-appcast.swift
"$T/ed" new "$T/key" "$T/key.pub"
"$T/ed" new "$T/other-key" "$T/other-key.pub"
PUB="$(cat "$T/key.pub")"
OTHER_PUB="$(cat "$T/other-key.pub")"
DOWNLOADS="https://github.com/cubbieblue16/MacAppDuplicator/releases/download"
FEED_URL="https://github.com/cubbieblue16/MacAppDuplicator/releases/latest/download/appcast.xml"
URL="$DOWNLOADS/v9.9.9/macOS-App-Duplicator-9.9.9.dmg"
OLD_URL="$DOWNLOADS/v9.9.8/old.dmg"
LEN="$(wc -c < "$T/macOS-App-Duplicator-9.9.9.dmg" | tr -d ' ')"
SIG="$("$T/ed" sign "$T/key" "$T/macOS-App-Duplicator-9.9.9.dmg")"
OTHER_SIG="$("$T/ed" sign "$T/other-key" "$T/macOS-App-Duplicator-9.9.9.dmg")"

# item <build> <version> <url> <length> <signature>: one feed item; an empty build or signature is left out.
item() {
    local build="" sig=""
    [ -z "$1" ] || build="<sparkle:version>$1</sparkle:version>"
    [ -z "$5" ] || sig=" sparkle:edSignature=\"$5\""
    printf '<item><title>%s</title>%s<sparkle:shortVersionString>%s</sparkle:shortVersionString><enclosure url="%s" length="%s" type="application/octet-stream"%s/></item>' \
        "$2" "$build" "$2" "$3" "$4" "$sig"
}

# feed <name> <items>: writes $T/feeds/<name>/appcast.xml, the items on one line, and sets FEED to it.
feed() {
    mkdir -p "$T/feeds/$1"
    FEED="$T/feeds/$1/appcast.xml"
    printf '<?xml version="1.0" encoding="utf-8"?>\n<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>%s</channel></rss>\n' "$2" > "$FEED"
}

GOOD="$(item 42 9.9.9 "$URL" "$LEN" "$SIG")"
OLD="$(item 41 9.9.8 "$OLD_URL" 7 "$SIG")"
NEXT="$(item 43 9.9.10 "$DOWNLOADS/v9.9.10/next.dmg" 7 "$SIG")"
feed good "$GOOD$OLD"
GOOD_FEED="$FEED"
feed previous "$OLD"
PREVIOUS_FEED="$FEED"
feed same "$(item 42 9.9.8 "$OLD_URL" 7 "$SIG")"
SAME_FEED="$FEED"
feed next "$NEXT"
NEXT_FEED="$FEED"
feed newer "$NEXT$GOOD"
NEWER_FEED="$FEED"
feed empty ""
EMPTY_FEED="$FEED"
feed unsigned "$(item 42 9.9.9 "$URL" "$LEN" "")$OLD"
UNSIGNED_FEED="$FEED"
feed other-key "$(item 42 9.9.9 "$URL" "$LEN" "$OTHER_SIG")$OLD"
OTHER_KEY_FEED="$FEED"
feed length "$(item 42 9.9.9 "$URL" "$((LEN + 1))" "$SIG")$OLD"
LENGTH_FEED="$FEED"
feed other-tag "$(item 42 9.9.9 "$DOWNLOADS/v9.9.8/macOS-App-Duplicator-9.9.9.dmg" "$LEN" "$SIG")$OLD"
TAG_FEED="$FEED"

# verify_args <appcast> [more options]: the verifier with the right values for $GOOD_FEED.
verify_args() {
    local appcast="$1"
    shift
    "$T/verify" --appcast "$appcast" --dmg "$T/macOS-App-Duplicator-9.9.9.dmg" --public-key "$PUB" --version 9.9.9 --build 42 --url "$URL" "$@"
}

# verify_fails <name> <error text> <appcast> [more options]
verify_fails() {
    local name="$1" text="$2"
    shift 2
    expect_exit 1 "verify-appcast refuses $name" verify_args "$@"
    has err "$text" "$name: the error names the check"
    lacks out "appcast: ok" "$name: no ok line"
}

expect_exit 0 "verify-appcast accepts a good feed" verify_args "$GOOD_FEED"
if [ "$(cat "$T/out")" = "appcast: ok 9.9.9 (42)" ]; then ok "it prints one line"; else fail "it prints one line"; fi
expect_exit 0 "verify-appcast runs as a script" xcrun swift Tools/verify-appcast.swift --appcast "$GOOD_FEED" --dmg "$T/macOS-App-Duplicator-9.9.9.dmg" --public-key "$PUB" --version 9.9.9 --build 42 --url "$URL"
expect_exit 0 "verify-appcast accepts a build higher than the previous feed's" verify_args "$GOOD_FEED" --previous "$PREVIOUS_FEED"
feed attributes "<item><title>9.9.9</title><enclosure url=\"$URL\" sparkle:version=\"42\" sparkle:shortVersionString=\"9.9.9\" length=\"$LEN\" sparkle:edSignature=\"$SIG\"/></item>"
expect_exit 0 "verify-appcast reads versions written as enclosure attributes" verify_args "$FEED"

verify_fails "an unsigned item" "no sparkle:edSignature" "$UNSIGNED_FEED"
verify_fails "a signature by another key" "does not verify" "$OTHER_KEY_FEED"
expect_exit 1 "verify-appcast refuses a signature that is not the app's key's" "$T/verify" --appcast "$GOOD_FEED" --dmg "$T/macOS-App-Duplicator-9.9.9.dmg" --public-key "$OTHER_PUB" --version 9.9.9 --build 42 --url "$URL"
has err "does not verify" "another public key: the error names the check"
printf 'not a real disk imagE\n' > "$T/changed.dmg"
expect_exit 1 "verify-appcast refuses a DMG changed after signing" "$T/verify" --appcast "$GOOD_FEED" --dmg "$T/changed.dmg" --public-key "$PUB" --version 9.9.9 --build 42 --url "$URL"
has err "does not verify" "a changed DMG: the error names the check"
verify_fails "a wrong length" "the item's length is" "$LENGTH_FEED"
verify_fails "another tag's download URL" "the item's enclosure URL is" "$TAG_FEED"
feed version "$(item 42 9.9.8 "$URL" "$LEN" "$SIG")"
verify_fails "another version" "the item's version is \"9.9.8\"" "$FEED"
verify_fails "a feed without this build" "0 items with build 42" "$PREVIOUS_FEED"
verify_fails "a feed with a higher build" "higher than 42" "$NEWER_FEED"
feed twice "$GOOD$GOOD"
verify_fails "two items with this build" "2 items with build 42" "$FEED"
feed no-build "$(item "" 9.9.9 "$URL" "$LEN" "$SIG")"
verify_fails "an item without a build number" "no readable build number" "$FEED"
feed dotted-build "$(item 4.1 9.9.9 "$URL" "$LEN" "$SIG")"
verify_fails "a build number that is not a number" "no readable build number" "$FEED"
verify_fails "a build that the previous feed already has" "not higher than build 42" "$GOOD_FEED" --previous "$SAME_FEED"
verify_fails "a build lower than the previous feed's" "not higher than build 43" "$GOOD_FEED" --previous "$NEXT_FEED"
verify_fails "a feed with no items" "has no items" "$EMPTY_FEED"
printf 'not xml\n' > "$T/text.xml"
verify_fails "a previous feed that is not XML" "the previous feed is not readable XML" "$GOOD_FEED" --previous "$T/text.xml"
verify_fails "a feed that is not XML" "the feed is not readable XML" "$T/text.xml"
printf '<html><item/></html>\n' > "$T/page.xml"
verify_fails "a page that is not a feed" "the feed is not an RSS feed" "$T/page.xml"

BAD_N=0
for bad in \
    "https://example.com/releases/download/v9.9.8/old.dmg" \
    "http://github.com/cubbieblue16/MacAppDuplicator/releases/download/v9.9.8/old.dmg" \
    "$DOWNLOADS/../../../../other/repo/old.dmg" \
    "$DOWNLOADS/%2E%2E/%2E%2E/old.dmg" \
    "$OLD_URL?x=1" \
    "$OLD_URL#part"; do
    BAD_N=$((BAD_N + 1))
    feed "bad-url-$BAD_N" "$GOOD$(item 41 9.9.8 "$bad" 7 "$SIG")"
    verify_fails "an enclosure URL that is $bad" "an enclosure URL is not under" "$FEED"
done
feed delta "<item><title>9.9.9</title><sparkle:version>42</sparkle:version><sparkle:shortVersionString>9.9.9</sparkle:shortVersionString><enclosure url=\"$URL\" length=\"$LEN\" sparkle:edSignature=\"$SIG\"/><sparkle:deltas><enclosure url=\"https://example.com/a.delta\"/></sparkle:deltas></item>"
verify_fails "a delta hosted elsewhere" "an enclosure URL is not under" "$FEED"

feed version-twice "<item><sparkle:version>42</sparkle:version><sparkle:version>42</sparkle:version><sparkle:shortVersionString>9.9.9</sparkle:shortVersionString><enclosure url=\"$URL\" length=\"$LEN\" sparkle:edSignature=\"$SIG\"/></item>"
verify_fails "an item with two sparkle:version elements" "more than one sparkle:version element" "$FEED"
ENCLOSURE="<enclosure url=\"$URL\" length=\"$LEN\" sparkle:edSignature=\"$SIG\"/>"
feed no-enclosure "<item><sparkle:version>42</sparkle:version><sparkle:shortVersionString>9.9.9</sparkle:shortVersionString></item>"
verify_fails "an item without an enclosure" "the item has 0 enclosures" "$FEED"
feed two-enclosures "<item><sparkle:version>42</sparkle:version><sparkle:shortVersionString>9.9.9</sparkle:shortVersionString>$ENCLOSURE$ENCLOSURE</item>"
verify_fails "an item with two enclosures" "the item has 2 enclosures" "$FEED"

# Every release of the previous feed stays in the new one, exactly as published (generate_appcast drops old ones).
# retention_fails <name> <error text> <new feed's items>
retention_fails() {
    feed "$1" "$3"
    verify_fails "$1" "$2" "$FEED" --previous "$PREVIOUS_FEED"
}
retention_fails "a feed that dropped an older release" "0 items with build 41 from the previous feed" "$GOOD"
retention_fails "a feed that repeats an older release" "2 items with build 41 from the previous feed" "$GOOD$OLD$OLD"
retention_fails "an older release whose URL changed" "the enclosure URL of build 41 differs" \
    "$GOOD$(item 41 9.9.8 "$DOWNLOADS/v9.9.8/other.dmg" 7 "$SIG")"
retention_fails "an older release whose length changed" "the enclosure length of build 41 differs" \
    "$GOOD$(item 41 9.9.8 "$OLD_URL" 8 "$SIG")"
retention_fails "an older release whose signature changed" "the sparkle:edSignature of build 41 differs" \
    "$GOOD$(item 41 9.9.8 "$OLD_URL" 7 "$OTHER_SIG")"
retention_fails "an older release that lost its enclosure" "does not have exactly one enclosure in both feeds" \
    "$GOOD<item><sparkle:version>41</sparkle:version></item>"
retention_fails "an older release with a second enclosure" "does not have exactly one enclosure in both feeds" \
    "$GOOD<item><sparkle:version>41</sparkle:version><enclosure url=\"$OLD_URL\" length=\"7\" sparkle:edSignature=\"$SIG\"/><enclosure url=\"$OLD_URL\" length=\"7\"/></item>"
feed previous-twice "$OLD$OLD"
verify_fails "a previous feed with one build twice" "more than one item with build 41" "$GOOD_FEED" --previous "$FEED"
feed previous-bare "<item><sparkle:version>41</sparkle:version></item>"
verify_fails "a previous item without an enclosure" "does not have exactly one enclosure in both feeds" "$GOOD_FEED" --previous "$FEED"

expect_exit 0 "verify-appcast --help exits 0" "$T/verify" --help
has out "Usage: xcrun swift Tools/verify-appcast.swift" "verify-appcast --help prints the usage"
expect_exit 64 "verify-appcast without arguments exits 64" "$T/verify"
expect_exit 64 "verify-appcast rejects an unknown argument" verify_args "$GOOD_FEED" --bogus x
expect_exit 64 "verify-appcast rejects an option given twice" verify_args "$GOOD_FEED" --build 42
expect_exit 64 "verify-appcast rejects an option without a value" verify_args "$GOOD_FEED" --previous
expect_exit 64 "verify-appcast rejects a missing previous feed" verify_args "$GOOD_FEED" --previous "$T/missing.xml"
expect_exit 64 "verify-appcast rejects a short public key" "$T/verify" --appcast "$GOOD_FEED" --dmg "$T/macOS-App-Duplicator-9.9.9.dmg" --public-key AAAA --version 9.9.9 --build 42 --url "$URL"

expect_exit 0 "publish-release.sh passes bash -n" bash -n Tools/publish-release.sh
if [ -x Tools/publish-release.sh ]; then ok "publish-release.sh is executable"; else fail "publish-release.sh is executable"; fi
expect_exit 0 "publish-release.sh --help exits 0" Tools/publish-release.sh --help
has out 'Usage: Tools/publish-release.sh <tag> <dmg> --notes <file> --appcast <appcast.xml> [--title "<title>"]' "publish-release.sh --help prints the usage line"
has out '[--rotate-key] [--dry-run]' "publish-release.sh --help names --rotate-key"
has out 'Tools/publish-release.sh <tag> <dmg> --appcast <appcast.xml> --verify-only [--dry-run]' "publish-release.sh --help prints the --verify-only form"
expect_exit 64 "publish-release.sh without arguments exits 64" Tools/publish-release.sh
expect_exit 64 "publish-release.sh requires --notes" Tools/publish-release.sh v9.9.9 "$T/macOS-App-Duplicator-9.9.9.dmg" --appcast "$GOOD_FEED" --dry-run
has err "--notes is required" "publish-release.sh names --notes"
expect_exit 64 "publish-release.sh requires --appcast" Tools/publish-release.sh v9.9.9 "$T/macOS-App-Duplicator-9.9.9.dmg" --notes "$T/notes.txt" --dry-run
has err "--appcast is required" "publish-release.sh names --appcast"
expect_exit 64 "publish-release.sh rejects a feed with another name" Tools/publish-release.sh v9.9.9 "$T/macOS-App-Duplicator-9.9.9.dmg" --notes "$T/dummy.zip" --appcast "$T/page.xml" --dry-run
has err "named appcast.xml" "publish-release.sh says what the feed must be called"
expect_exit 64 "publish-release.sh rejects a missing feed" Tools/publish-release.sh v9.9.9 "$T/macOS-App-Duplicator-9.9.9.dmg" --notes "$T/dummy.zip" --appcast "$T/appcast.xml" --dry-run
has err "no such feed file" "publish-release.sh names the missing feed"
expect_exit 64 "publish-release.sh rejects a missing DMG" Tools/publish-release.sh v9.9.9 "$T/missing.dmg" --notes "$T/notes.txt" --appcast "$GOOD_FEED" --dry-run
has err "no such file" "publish-release.sh names the missing DMG"
printf 'not a real disk image\n' > "$T/spaced name.dmg"
expect_exit 64 "publish-release.sh rejects a DMG name GitHub would change" Tools/publish-release.sh v9.9.9 "$T/spaced name.dmg" --notes "$T/dummy.zip" --appcast "$GOOD_FEED" --dry-run
has err "may hold only" "publish-release.sh says which characters are allowed"
expect_exit 64 "publish-release.sh rejects a malformed tag" Tools/publish-release.sh 'v9 9' "$T/macOS-App-Duplicator-9.9.9.dmg" --notes "$T/notes.txt" --appcast "$GOOD_FEED" --dry-run
has err "tag must use" "publish-release.sh names the malformed tag"
# Stand-in gh scripts: gh-out answers "not logged in", gh-in answers "logged in"; both only log their arguments.
mkdir -p "$T/gh-out" "$T/gh-in"
printf '#!/bin/sh\necho "$*" >> "%s/gh.log"\nexit 1\n' "$T" > "$T/gh-out/gh"
printf '#!/bin/sh\necho "$*" >> "%s/gh.log"\nexit 0\n' "$T" > "$T/gh-in/gh"
chmod 755 "$T/gh-out/gh" "$T/gh-in/gh"
# A --notes file that does not exist would stop these first, so they point at one that does.
expect_exit 64 "publish-release.sh refuses a tag that does not exist" env PATH="$T/gh-in:$PATH" Tools/publish-release.sh v0.0.0-missing "$T/macOS-App-Duplicator-9.9.9.dmg" --notes "$T/dummy.zip" --appcast "$GOOD_FEED" --dry-run
has err "does not exist" "publish-release.sh names the missing tag"
expect_exit 64 "publish-release.sh refuses a tag that is not at HEAD" env PATH="$T/gh-in:$PATH" Tools/publish-release.sh v0.6.0 "$T/macOS-App-Duplicator-9.9.9.dmg" --notes "$T/dummy.zip" --appcast "$GOOD_FEED" --dry-run
has err "not at HEAD" "publish-release.sh explains the tag mismatch"
mkdir -p "$T/pub/Tools"
cp Tools/publish-release.sh Tools/verify-appcast.swift Tools/update-checks.sh "$T/pub/Tools/"
printf '/dist/\n' > "$T/pub/.gitignore"
tgit -C "$T/pub" init -q
tgit -C "$T/pub" add .gitignore Tools/publish-release.sh Tools/verify-appcast.swift Tools/update-checks.sh
tgit -C "$T/pub" commit -q -m "publish test fixture"
# The earlier release that the feeds list, and the one being published.
tgit -C "$T/pub" tag -a v9.9.8 -m "v9.9.8"
tgit -C "$T/pub" tag -a v9.9.9 -m "v9.9.9"
printf 'First notarized release.\n' > "$T/notes.md"
SUM="$(cd "$T" >/dev/null && shasum -a 256 macOS-App-Duplicator-9.9.9.dmg)"
rm -f "$T/gh.log"
expect_exit 69 "publish-release.sh exits 69 when gh is not logged in" env PATH="$T/gh-out:$PATH" "$T/pub/Tools/publish-release.sh" v9.9.9 "$T/macOS-App-Duplicator-9.9.9.dmg" --notes "$T/notes.md" --appcast "$GOOD_FEED"
has err "gh auth login" "publish-release.sh says how to log in"
has gh.log "auth status" "publish-release.sh checks gh auth status"
rm -f "$T/gh.log"
expect_exit 0 "publish-release.sh --dry-run exits 0 for a tag at HEAD" env PATH="$T/gh-out:$PATH" "$T/pub/Tools/publish-release.sh" v9.9.9 "$T/macOS-App-Duplicator-9.9.9.dmg" --notes "$T/notes.md" --appcast "$GOOD_FEED" --dry-run
has out "dry-run: gh auth status" "dry run prints the gh login check"
has out "dry-run: xcrun swift $(shown "$T/pub/Tools/verify-appcast.swift") --appcast $(shown "$GOOD_FEED")" "dry run prints the feed check"
has out "--url $URL" "the feed check expects the tag's download URL"
has out "dry-run: git push origin v9.9.9" "dry run pushes the tag"
has out "dry-run: gh release create v9.9.9 $(shown "$T/macOS-App-Duplicator-9.9.9.dmg") $(shown "$GOOD_FEED") --title v9.9.9 --notes-file $(shown "$T/pub/dist/release-notes-v9.9.9.md") --verify-tag --latest" "dry run creates the latest release with the DMG, the feed and the notes copy"
has out "$FEED_URL" "dry run prints the download of the published feed"
has out "compare the SHA-256 of both downloads" "dry run prints the comparison"
has out "nothing was pushed or published" "dry run says nothing was published"
if [ -f "$T/pub/dist/release-notes-v9.9.9.md" ]; then ok "dry run writes the notes copy into dist/"; else fail "dry run writes the notes copy into dist/"; fi
has pub/dist/release-notes-v9.9.9.md "First notarized release." "the notes copy keeps the notes"
has pub/dist/release-notes-v9.9.9.md "## SHA-256" "the notes copy gains a SHA-256 section"
has pub/dist/release-notes-v9.9.9.md "$SUM" "the SHA-256 section holds shasum -a 256 of the DMG"
if [ -e "$T/gh.log" ]; then fail "dry run never runs gh"; else ok "dry run never runs gh"; fi

# --- TOOLS-1: publish-release.sh refuses a DMG that is not notarized, stapled and accepted ---
# Stand-ins for every tool that would look at the DMG, push or publish. Each logs its call to $STANDIN_LOG;
# STANDIN_FAIL names the one thing that fails. The git stand-in swallows "push" and hands everything else to the real git.
# The hdiutil stand-in "mounts" a fake app holding STANDIN_BUNDLE_ID and STANDIN_VERSION, and "detaches" by emptying
# the mount folder.
mkdir -p "$T/stand" "$T/stand-tmp" "$T/swift-tmp"
REAL_GIT="$(command -v git)"
REAL_XCRUN="$(command -v xcrun)"
cat > "$T/stand/git" <<SH
#!/bin/sh
if [ "\$1" = "push" ]; then
    echo "git \$*" >> "\$STANDIN_LOG"
    [ "\$STANDIN_FAIL" != "push" ] || exit 1
    exit 0
fi
exec "$REAL_GIT" "\$@"
SH
cat > "$T/stand/gh" <<'SH'
#!/bin/sh
echo "gh $*" >> "$STANDIN_LOG"
# "gh api" runs the script's own --jq filter over STANDIN_RELEASES, the JSON GitHub would list.
if [ "$1" = "api" ]; then
    [ "$STANDIN_FAIL" != "api" ] || exit 1
    filter=""
    while [ $# -gt 0 ]; do
        [ "$1" != "--jq" ] || filter="$2"
        shift
    done
    printf '%s' "${STANDIN_RELEASES:-[]}" | /usr/bin/jq -r "$filter"
    exit
fi
[ "$1 $2" != "release create" ] || [ "$STANDIN_FAIL" != "create" ] || exit 1
exit 0
SH
cat > "$T/stand/xcrun" <<'SH'
#!/bin/sh
echo "xcrun $*" >> "$STANDIN_LOG"
# The feed check is the thing under test, so the real verify-appcast.swift runs. swift leaves an empty folder in
# TMPDIR, so it gets its own and the leftover checks see only what the scripts under test made.
[ "$1" != "swift" ] || TMPDIR="${STANDIN_LOG%/*}/swift-tmp" exec "$REAL_XCRUN" "$@"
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
last=""
for arg in "$@"; do last="$arg"; done
# "-dvv" prints the signing team, among other things, on stderr.
if [ "$1" = "-dvv" ]; then
    team=4NQ2UVJ4EZ
    case "$last" in
        *.dmg) [ "$STANDIN_FAIL" != "team-dmg" ] || team=4NQ2UVJ4EZX ;;
        *.app) [ "$STANDIN_FAIL" != "team-app" ] || team=ZZZZZZZZZZ ;;
    esac
    echo "TeamIdentifier=$team" >&2
    exit 0
fi
case "$last" in
    *.dmg) [ "$STANDIN_FAIL" != "signature-dmg" ] ;;
    *) [ "$STANDIN_FAIL" != "signature" ] ;;
esac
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
<key>CFBundleVersion</key><string>$STANDIN_BUILD</string>
<key>SUFeedURL</key><string>$STANDIN_FEED</string>
<key>SUPublicEDKey</key><string>$STANDIN_KEY</string>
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
            */mad-publish.* | */mad-appcast-mount.*) rm -rf "$1"/* ;;
            *) exit 1 ;;
        esac
        ;;
    *) exit 1 ;;
esac
SH
# The curl stand-in "downloads" STANDIN_PUBLISHED as the feed and STANDIN_DMG as anything else, and answers a status
# request with STANDIN_HTTP (000 is a request that never got an answer), writing STANDIN_LIVE when that is 200.
cat > "$T/stand/curl" <<'SH'
#!/bin/sh
echo "curl $*" >> "$STANDIN_LOG"
out=""
url=""
status=0
while [ $# -gt 0 ]; do
    case "$1" in
        -o) out="$2"; shift ;;
        -w) status=1; shift ;;
        --proto | --proto-redir | --max-time | --retry | --retry-delay) shift ;;
        https://*) url="$1" ;;
    esac
    shift
done
if [ "$status" = "1" ]; then
    printf '%s' "$STANDIN_HTTP"
    [ "$STANDIN_HTTP" != "000" ] || exit 6
    if [ "$STANDIN_HTTP" = "200" ] && [ -n "$out" ]; then
        cp "$STANDIN_LIVE" "$out"
    fi
    exit 0
fi
[ "$STANDIN_FAIL" != "download" ] || exit 22
case "$url" in
    */appcast.xml)
        cp "$STANDIN_PUBLISHED" "$out"
        [ "$STANDIN_FAIL" != "published-feed" ] || echo changed >> "$out"
        ;;
    *)
        cp "$STANDIN_DMG" "$out"
        [ "$STANDIN_FAIL" != "published-dmg" ] || echo changed >> "$out"
        ;;
esac
SH
chmod 755 "$T/stand/git" "$T/stand/gh" "$T/stand/xcrun" "$T/stand/spctl" "$T/stand/codesign" "$T/stand/hdiutil" "$T/stand/curl"

# publish_standins <failure> <bundle id> <version>: a real (not dry) publish of v9.9.9 against the stand-ins.
# The feed it publishes and what the app in the DMG says; the feed cases below change one and put it back.
PUB_APPCAST="$GOOD_FEED"
PUB_BUILD=42
PUB_KEY="$PUB"
PUB_FEED="$FEED_URL"
# What the published feed address answers, the feed it serves and the releases gh lists.
PUB_HTTP=200
PUB_LIVE="$PREVIOUS_FEED"
PUB_RELEASES='[]'
PUB_ARGS=()
publish_standins() {
    rm -f "$T/standin.log"
    env PATH="$T/stand:$PATH" TMPDIR="$T/stand-tmp" STANDIN_LOG="$T/standin.log" STANDIN_FAIL="$1" \
        STANDIN_BUNDLE_ID="$2" STANDIN_VERSION="$3" STANDIN_OUTSIDE="$T/outside.app" \
        STANDIN_BUILD="$PUB_BUILD" STANDIN_KEY="$PUB_KEY" STANDIN_FEED="$PUB_FEED" \
        STANDIN_HTTP="$PUB_HTTP" STANDIN_LIVE="$PUB_LIVE" STANDIN_RELEASES="$PUB_RELEASES" \
        STANDIN_PUBLISHED="$PUB_APPCAST" STANDIN_DMG="$T/macOS-App-Duplicator-9.9.9.dmg" REAL_XCRUN="$REAL_XCRUN" \
        "$T/pub/Tools/publish-release.sh" v9.9.9 "$T/macOS-App-Duplicator-9.9.9.dmg" --notes "$T/notes.md" --appcast "$PUB_APPCAST" ${PUB_ARGS[@]+"${PUB_ARGS[@]}"}
}

# detached <label>: whatever was attached was detached, and no mount folder is left behind.
detached() {
    if [ -f "$T/standin.log" ] && grep -qF "hdiutil attach" "$T/standin.log" && ! grep -qF "hdiutil detach" "$T/standin.log"; then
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
publish_refusal "a DMG with a broken signature" signature-dmg "$MAD_ID" 9.9.9 "the DMG's signature does not verify"
publish_refusal "a DMG signed by another team" team-dmg "$MAD_ID" 9.9.9 "the DMG is not signed by team 4NQ2UVJ4EZ"
publish_refusal "an app signed by another team" team-app "$MAD_ID" 9.9.9 "the app in the DMG is not signed by team 4NQ2UVJ4EZ"
cp "$T/macOS-App-Duplicator-9.9.9.dmg" "$T/macOS-App-Duplicator-9.9.8.dmg"
rm -f "$T/standin.log"
expect_exit 64 "publish-release.sh refuses a DMG named for another version" env PATH="$T/stand:$PATH" STANDIN_LOG="$T/standin.log" \
    "$T/pub/Tools/publish-release.sh" v9.9.9 "$T/macOS-App-Duplicator-9.9.8.dmg" --notes "$T/notes.md" --appcast "$GOOD_FEED"
has err "the DMG for v9.9.9 must be named macOS-App-Duplicator-9.9.9.dmg" "a misnamed DMG: the refusal gives the name"
lacks standin.log "git push" "a misnamed DMG: nothing is pushed"

expect_exit 0 "publish-release.sh publishes a DMG that passes every check" publish_standins none "$MAD_ID" 9.9.9
has standin.log "xcrun stapler validate $T/macOS-App-Duplicator-9.9.9.dmg" "the DMG's ticket is validated"
has standin.log "spctl --assess --type open --context context:primary-signature -v $T/macOS-App-Duplicator-9.9.9.dmg" "Gatekeeper assesses the DMG"
has standin.log "hdiutil attach -readonly -nobrowse -mountpoint $T/stand-tmp/mad-publish." "the DMG is mounted read-only in a temporary folder"
has standin.log "spctl --assess --type execute -v" "Gatekeeper assesses the app"
has standin.log "codesign --verify --deep --strict" "the app's signature is verified"
has standin.log "git push origin v9.9.9" "then the tag is pushed"
has standin.log "gh release create v9.9.9 $T/macOS-App-Duplicator-9.9.9.dmg $GOOD_FEED --title v9.9.9" "then the release is created with the DMG and the feed"
has standin.log "--verify-tag --latest" "and marked latest"
has standin.log "xcrun swift $T/pub/Tools/verify-appcast.swift --appcast $GOOD_FEED" "the feed is checked"
has standin.log "$FEED_URL" "the published feed is downloaded"
has standin.log "$URL" "the published DMG is downloaded"
has out "the published feed is the local file" "the published feed is compared"
has out "the published DMG is the local file" "the published DMG is compared"
has standin.log "codesign --verify $T/macOS-App-Duplicator-9.9.9.dmg" "the DMG's signature is verified"
has standin.log "codesign -dvv $T/macOS-App-Duplicator-9.9.9.dmg" "the DMG's signing team is read"
has standin.log "--previous " "the feed is checked against the published one"
has out "signing key: no earlier v* tag has a key" "it says how the signing key was compared"
LIVE_LINE="$(grep -nF "curl " "$T/standin.log" | head -1 | cut -d: -f1 || true)"
CHECK_LINE="$(grep -nF "xcrun swift" "$T/standin.log" | head -1 | cut -d: -f1 || true)"
CREATE_LINE="$(grep -nF "gh release create" "$T/standin.log" | head -1 | cut -d: -f1 || true)"
FETCH_LINE="$(grep -nF "curl " "$T/standin.log" | tail -1 | cut -d: -f1 || true)"
PUSH_AT="$(grep -nF "git push" "$T/standin.log" | head -1 | cut -d: -f1 || true)"
if [ -n "$LIVE_LINE" ] && [ -n "$CHECK_LINE" ] && [ -n "$PUSH_AT" ] && [ -n "$CREATE_LINE" ] && [ -n "$FETCH_LINE" ] \
    && [ "$LIVE_LINE" -lt "$CHECK_LINE" ] && [ "$CHECK_LINE" -lt "$PUSH_AT" ] && [ "$CREATE_LINE" -lt "$FETCH_LINE" ]; then
    ok "the published feed is fetched and checked before the push, and downloaded after the release"
else
    fail "the published feed is fetched and checked before the push, and downloaded after the release"
fi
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
expect_exit 0 "publish-release.sh --dry-run exits 0 with every DMG tool failing" env PATH="$T/trap-xcrun:$T/trap:$T/gh-in:$PATH" "$T/pub/Tools/publish-release.sh" v9.9.9 "$T/macOS-App-Duplicator-9.9.9.dmg" --notes "$T/notes.md" --appcast "$GOOD_FEED" --dry-run
if [ -e "$T/trap.log" ]; then fail "dry run calls no stapler, spctl, codesign or hdiutil";else ok "dry run calls no stapler, spctl, codesign or hdiutil"; fi
has out "dry-run: xcrun stapler validate $(shown "$T/macOS-App-Duplicator-9.9.9.dmg")" "dry run prints the DMG ticket check"
has out "dry-run: spctl --assess --type open --context context:primary-signature -v $(shown "$T/macOS-App-Duplicator-9.9.9.dmg")" "dry run prints the DMG Gatekeeper check"
has out "dry-run: hdiutil attach -readonly -nobrowse -mountpoint" "dry run prints the mount"
has out "dry-run: spctl --assess --type execute -v" "dry run prints the app Gatekeeper check"
has out "dry-run: codesign --verify --deep --strict" "dry run prints the app signature check"
has out "com.mikekuta.MacAppDuplicator and version 9.9.9" "dry run prints the identifier and version check"
has out "dry-run: codesign --verify $(shown "$T/macOS-App-Duplicator-9.9.9.dmg")" "dry run prints the DMG signature check"
has out "signed by team 4NQ2UVJ4EZ" "dry run prints the team check"
has out "a 404 is accepted only if" "dry run prints the published feed fetch"
has out "compare SUPublicEDKey" "dry run prints the signing key check"
has out "--previous \"<folder>/live.xml\"" "dry run checks the feed against the published one"

# --- Task 8: publish-release.sh refuses a feed that does not describe the DMG, and checks what it published ---
# feed_refusal <name> <error text> <appcast>: refused before the push.
feed_refusal() {
    PUB_APPCAST="$3"
    publish_refusal "$1" none "$MAD_ID" 9.9.9 "$2"
    has err "does not match the DMG" "$1: the feed check is what stops the publish"
    PUB_APPCAST="$GOOD_FEED"
}

feed_refusal "a feed with an unsigned item" "no sparkle:edSignature" "$UNSIGNED_FEED"
feed_refusal "a feed signed with another key" "does not verify" "$OTHER_KEY_FEED"
feed_refusal "a feed with the wrong length" "the item's length is" "$LENGTH_FEED"
feed_refusal "a feed that links another tag" "the item's enclosure URL is" "$TAG_FEED"
feed_refusal "a feed from before this release" "0 items with build 42" "$PREVIOUS_FEED"
feed_refusal "a feed with a newer build" "higher than 42" "$NEWER_FEED"
PUB_BUILD=43
feed_refusal "a feed made for another build of the app" "0 items with build 43" "$GOOD_FEED"
PUB_BUILD=4.2
publish_refusal "an app whose build number is not a number" none "$MAD_ID" 9.9.9 "build number is \"4.2\""
PUB_BUILD=42
PUB_KEY=""
publish_refusal "an app without an update key" none "$MAD_ID" 9.9.9 "no usable SUPublicEDKey"
PUB_KEY="$PUB"
PUB_FEED="https://example.com/appcast.xml"
publish_refusal "an app that reads another feed" none "$MAD_ID" 9.9.9 "SUFeedURL is \"https://example.com/appcast.xml\""
PUB_FEED="$FEED_URL"

# published_wrong <name> <failure> <error text>: the release is out, so the script must fail and say what to do.
published_wrong() {
    expect_exit 1 "publish-release.sh fails when $1" publish_standins "$2" "$MAD_ID" 9.9.9
    has err "$3" "$1: the error names the check"
    has err "already public" "$1: the error says the release is public"
    has err "gh release edit v9.9.9 --prerelease" "$1: the error says how to withdraw it"
    has standin.log "gh release create" "$1: it is found after publishing"
    lacks out "publish: released" "$1: no success line"
    detached "$1: the volume is detached and the downloads are removed"
}

published_wrong "the published feed differs" published-feed "the published feed at"
has err "curl -fsSL $FEED_URL | shasum -a 256" "a wrong feed: the command fetches the feed"
has err "shasum -a 256 $GOOD_FEED" "a wrong feed: the command reads the local feed"
has err "--verify-only" "a wrong feed: the error gives the check to run again"
published_wrong "the published DMG differs" published-dmg "the published DMG at"
has err "curl -fsSL $URL | shasum -a 256" "a wrong DMG: the command fetches the DMG"
has err "shasum -a 256 $T/macOS-App-Duplicator-9.9.9.dmg" "a wrong DMG: the command reads the local DMG"
published_wrong "the published feed cannot be downloaded" download "could not download the published feed"

# The publish steps that fail: push, then release create.
expect_exit 1 "publish-release.sh fails when the push fails" publish_standins push "$MAD_ID" 9.9.9
has err "git push origin v9.9.9 failed" "a failed push: the error names it"
lacks standin.log "gh release create" "a failed push: nothing is published"
expect_exit 1 "publish-release.sh fails when gh release create fails" publish_standins create "$MAD_ID" 9.9.9
has err "gh release create failed" "a failed create: the error names it"
has err "gh release view v9.9.9" "a failed create: look at the release before a rerun"
has err "--verify-only" "a failed create: a published release is only checked"
has err "gh release delete v9.9.9" "a failed create: a draft is deleted first"
lacks out "publish: released" "a failed create: no success line"
if grep -qF "releases/latest/download/appcast.xml -o" "$T/standin.log" || [ "$(grep -c '^curl ' "$T/standin.log")" != "1" ]; then
    fail "a failed create: nothing is downloaded afterwards"
else
    ok "a failed create: nothing is downloaded afterwards"
fi

# --- S3: the published feed is fetched before the push ---
# live_refusal <name> <error text>: refused before the push.
live_refusal() {
    publish_refusal "$1" "${3:-none}" "$MAD_ID" 9.9.9 "$2"
}
PUB_HTTP=500
live_refusal "a published feed that answers 500" "answered 500"
PUB_HTTP=000
live_refusal "a published feed that cannot be reached" "could not fetch the published feed from"
PUB_HTTP=200
: > "$T/zero.xml"
PUB_LIVE="$T/zero.xml"
live_refusal "a published feed that is empty" "is empty"
PUB_LIVE="$T/text.xml"
live_refusal "a published feed that is not XML" "the previous feed is not readable XML"
PUB_LIVE="$SAME_FEED"
live_refusal "a build that the published feed already has" "not higher than build 42"
PUB_LIVE="$NEXT_FEED"
tgit -C "$T/pub" tag v9.9.10
live_refusal "a backport below the published build" "not higher than build 43"
tgit -C "$T/pub" tag -d v9.9.10 >/dev/null
# A local feed made before the last release: it does not hold that release.
feed live-ahead "$(item 40 9.9.7 "$DOWNLOADS/v9.9.8/older.dmg" 7 "$SIG")$OLD"
PUB_LIVE="$FEED"
live_refusal "a feed that lacks a published release" "0 items with build 40 from the previous feed"
PUB_LIVE="$PREVIOUS_FEED"

# A 404 is only the first release with a feed.
PUB_HTTP=404
PUB_APPCAST="$T/feeds/only/appcast.xml"
feed only "$GOOD"
PUB_RELEASES='[{"tag_name":"v9.9.8","draft":false,"prerelease":false,"assets":[{"name":"appcast.xml"}]}]'
live_refusal "a 404 while a release has a feed" "release v9.9.8 has an appcast.xml"
has err "gh release edit v9.9.8 --latest" "a 404 with history: the error says what to do"
live_refusal "a 404 when gh cannot list the releases" "cannot tell whether a release already has a feed" api
PUB_RELEASES='[{"tag_name":"v9.9.8","draft":true,"prerelease":false,"assets":[{"name":"appcast.xml"}]},{"tag_name":"v9.9.7","draft":false,"prerelease":true,"assets":[{"name":"appcast.xml"}]},{"tag_name":"v9.9.6","draft":false,"prerelease":false,"assets":[{"name":"notes.txt"}]}]'
expect_exit 0 "publish-release.sh accepts a 404 when only drafts and withdrawn releases have a feed" publish_standins none "$MAD_ID" 9.9.9
has out "no release has a feed yet; this is the first" "a first release: it says so"
has standin.log "gh api repos/cubbieblue16/MacAppDuplicator/releases --paginate" "it asks for every release"
lacks standin.log "--previous " "a first release: there is nothing to compare with"
PUB_HTTP=200
PUB_RELEASES='[]'
PUB_APPCAST="$GOOD_FEED"

# --- S4: --verify-only runs the check after publishing and nothing else ---
# verify_only <failure>: no --notes, no tag needed.
verify_only() {
    rm -f "$T/standin.log"
    env PATH="$T/stand:$PATH" TMPDIR="$T/stand-tmp" STANDIN_LOG="$T/standin.log" STANDIN_FAIL="$1" \
        STANDIN_PUBLISHED="$GOOD_FEED" STANDIN_DMG="$T/macOS-App-Duplicator-9.9.9.dmg" \
        "$T/pub/Tools/publish-release.sh" v9.9.9 "$T/macOS-App-Duplicator-9.9.9.dmg" --appcast "$GOOD_FEED" --verify-only
}
expect_exit 0 "publish-release.sh --verify-only passes when GitHub serves the local files" verify_only none
has out "v9.9.9 is served as the local files" "--verify-only says what it found"
has out "the published DMG is the local file" "--verify-only compares the DMG"
if grep -qv '^curl ' "$T/standin.log"; then fail "--verify-only only downloads"; else ok "--verify-only only downloads"; fi
expect_exit 1 "publish-release.sh --verify-only fails when the DMG differs" verify_only published-dmg
has err "the published DMG at $URL differs" "--verify-only: the error names the DMG"
has err "gh release view v9.9.9" "--verify-only: the error says how to look at the release"
lacks err "already public" "--verify-only does not claim the release is public"
detached "--verify-only removes its downloads"
# N5: the suggested command still works when the feed's path has a space.
mkdir -p "$T/with space"
printf 'another feed\n' > "$T/with space/appcast.xml"
expect_exit 1 "publish-release.sh --verify-only fails when the feed differs" env PATH="$T/stand:$PATH" TMPDIR="$T/stand-tmp" \
    STANDIN_LOG="$T/standin.log" STANDIN_FAIL=none STANDIN_PUBLISHED="$GOOD_FEED" STANDIN_DMG="$T/macOS-App-Duplicator-9.9.9.dmg" \
    "$T/pub/Tools/publish-release.sh" v9.9.9 "$T/macOS-App-Duplicator-9.9.9.dmg" --appcast "$T/with space/appcast.xml" --verify-only
has err "--appcast $(printf '%q' "$T/with space/appcast.xml") --verify-only" "the suggested command quotes the feed's path"
rm -f "$T/trap.log"
expect_exit 0 "publish-release.sh --verify-only --dry-run exits 0 with every tool failing" env PATH="$T/trap-xcrun:$T/trap:$T/gh-out:$PATH" \
    "$T/pub/Tools/publish-release.sh" v9.9.9 "$T/macOS-App-Duplicator-9.9.9.dmg" --appcast "$GOOD_FEED" --verify-only --dry-run
has out "nothing was downloaded" "--verify-only --dry-run says so"

# --- S2: a changed signing key is refused without --rotate-key ---
# key_tag <repo> <tag> <App/project.yml line>: commits that project.yml and tags it.
key_tag() {
    mkdir -p "$1/App"
    printf 'settings:\n  base:\n%s\n' "$3" > "$1/App/project.yml"
    tgit -C "$1" add -f App/project.yml
    tgit -C "$1" commit -q --allow-empty -m "$2"
    tgit -C "$1" tag -f "$2" >/dev/null
}
# pub_key_tag <tag> <key>: the same in the publish fixture, keeping the release tag v9.9.9 at HEAD.
pub_key_tag() {
    key_tag "$T/pub" "$1" "    SUPublicEDKey: $2"
    tgit -C "$T/pub" tag -f v9.9.9 >/dev/null
}
pub_key_tag v9.9.8 "$PUB"
expect_exit 0 "publish-release.sh publishes an app with the same key as the earlier release" publish_standins none "$MAD_ID" 9.9.9
has out "signing key: the same as at v9.9.8" "publish: it says the key is the same"
pub_key_tag v9.9.8 "$OTHER_PUB"
publish_refusal "a changed signing key" none "$MAD_ID" 9.9.9 "differs from the one in App/project.yml at v9.9.8"
has err "--rotate-key" "publish: a changed key: the refusal names the flag"
PUB_ARGS=(--rotate-key)
expect_exit 0 "publish-release.sh --rotate-key publishes a changed key" publish_standins none "$MAD_ID" 9.9.9
has out "accepted because of --rotate-key" "publish: --rotate-key says what it accepted"
PUB_ARGS=()
# An abandoned, never published tag with the new key must not hide the key of the published release.
pub_key_tag v9.9.10 "$PUB"
publish_refusal "a key that differs from the published release's, behind a newer tag with the new key" none "$MAD_ID" 9.9.9 \
    "differs from the one in App/project.yml at v9.9.8"
tgit -C "$T/pub" tag -d v9.9.10 v9.9.8 >/dev/null
publish_refusal "a published release with no tag here" none "$MAD_ID" 9.9.9 "there is no tag v9.9.8 here"
tgit -C "$T/pub" rm -q App/project.yml
tgit -C "$T/pub" commit -q -m "no key"
tgit -C "$T/pub" tag v9.9.8
tgit -C "$T/pub" tag -f v9.9.9 >/dev/null

# --- Task 8: make-appcast.sh ---
# A fixture copy of the script with a stand-in generate_appcast where the build would put Sparkle's; the hdiutil, curl
# and xcrun stand-ins above do the rest. Like the real tool, the stand-in adds the new item to the previous feed,
# replaces an item with the same build and exits 0 when it signs with the wrong key.
expect_exit 0 "make-appcast.sh passes bash -n" bash -n Tools/make-appcast.sh
if [ -x Tools/make-appcast.sh ]; then ok "make-appcast.sh is executable"; else fail "make-appcast.sh is executable"; fi
expect_exit 0 "make-appcast.sh --help exits 0" Tools/make-appcast.sh --help
has out 'Usage: Tools/make-appcast.sh <dmg> --notes <file> (--previous <appcast.xml> | --fetch-previous | --first)' "make-appcast.sh --help prints the usage line"

expect_exit 64 "make-appcast.sh without arguments exits 64" Tools/make-appcast.sh
expect_exit 64 "make-appcast.sh requires --notes" Tools/make-appcast.sh "$T/macOS-App-Duplicator-9.9.9.dmg" --first
has err "--notes is required" "make-appcast.sh names --notes"
expect_exit 64 "make-appcast.sh requires a previous feed option" Tools/make-appcast.sh "$T/macOS-App-Duplicator-9.9.9.dmg" --notes "$T/notes.md"
has err "--previous, --fetch-previous and --first" "make-appcast.sh names the three options"
expect_exit 64 "make-appcast.sh rejects two previous feed options" Tools/make-appcast.sh "$T/macOS-App-Duplicator-9.9.9.dmg" --notes "$T/notes.md" --first --fetch-previous
has err "only one of" "make-appcast.sh says to give one"
expect_exit 64 "make-appcast.sh rejects a file that is not a DMG" Tools/make-appcast.sh "$T/dummy.zip" --notes "$T/notes.md" --first
expect_exit 64 "make-appcast.sh rejects a missing DMG" Tools/make-appcast.sh "$T/missing.dmg" --notes "$T/notes.md" --first
expect_exit 64 "make-appcast.sh rejects a DMG name GitHub would change" Tools/make-appcast.sh "$T/spaced name.dmg" --notes "$T/notes.md" --first
has err "may hold only" "make-appcast.sh says which characters are allowed"
expect_exit 64 "make-appcast.sh rejects a missing notes file" Tools/make-appcast.sh "$T/macOS-App-Duplicator-9.9.9.dmg" --notes "$T/missing.md" --first
expect_exit 64 "make-appcast.sh rejects a missing previous feed" Tools/make-appcast.sh "$T/macOS-App-Duplicator-9.9.9.dmg" --notes "$T/notes.md" --previous "$T/missing.xml"
expect_exit 64 "make-appcast.sh rejects a missing key file" Tools/make-appcast.sh "$T/macOS-App-Duplicator-9.9.9.dmg" --notes "$T/notes.md" --first --ed-key-file "$T/missing-key"
expect_exit 64 "make-appcast.sh rejects an unknown option" Tools/make-appcast.sh "$T/macOS-App-Duplicator-9.9.9.dmg" --bogus
expect_exit 64 "make-appcast.sh rejects an option without a value" Tools/make-appcast.sh "$T/macOS-App-Duplicator-9.9.9.dmg" --first --notes
expect_exit 64 "make-appcast.sh rejects a folder as the output" Tools/make-appcast.sh "$T/macOS-App-Duplicator-9.9.9.dmg" --notes "$T/notes.md" --first --output "$T"

MK="$T/mk"
mkdir -p "$MK/Tools" "$T/mk2/Tools"
cp Tools/make-appcast.sh Tools/verify-appcast.swift Tools/update-checks.sh "$MK/Tools/"
cp Tools/make-appcast.sh Tools/verify-appcast.swift Tools/update-checks.sh "$T/mk2/Tools/"
printf '/dist/\n/.build/\n' > "$MK/.gitignore"
tgit -C "$MK" init -q
tgit -C "$MK" add .gitignore Tools
tgit -C "$MK" commit -q -m "make-appcast test fixture"
MK_BIN="$MK/.build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin"
mkdir -p "$MK_BIN"
cat > "$MK_BIN/generate_appcast" <<'SH'
#!/bin/sh
echo "generate_appcast $*" >> "$STANDIN_LOG"
prefix=""
folder=""
while [ $# -gt 0 ]; do
    case "$1" in
        --download-url-prefix) prefix="$2"; shift ;;
        --account | --ed-key-file | --maximum-deltas | --maximum-versions | --link) shift ;;
        --*) ;;
        *) folder="$1" ;;
    esac
    shift
done
echo "folder: $(ls "$folder" | tr '\n' ' ')" >> "$STANDIN_LOG"
[ "$STANDIN_GEN" != "fail" ] || exit 1
if [ "$STANDIN_GEN" = "nothing" ]; then
    rm -f "$folder/appcast.xml"
    exit 0
fi
dmg="$(ls "$folder"/*.dmg)"
key="$STANDIN_PRIVATE_KEY"
[ "$STANDIN_GEN" != "other-key" ] || key="$STANDIN_OTHER_KEY"
signature=""
[ "$STANDIN_GEN" = "unsigned" ] || signature=" sparkle:edSignature=\"$("$STANDIN_ED" sign "$key" "$dmg")\""
old=""
[ ! -f "$folder/appcast.xml" ] || old="$(sed -n 's/.*<channel>\(.*\)<\/channel>.*/\1/p' "$folder/appcast.xml")"
case "$old" in
    *"<sparkle:version>$STANDIN_BUILD</sparkle:version>"*) old="" ;;
esac
[ "$STANDIN_GEN" != "drops" ] || old=""
{
    printf '<?xml version="1.0" encoding="utf-8"?>\n<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>'
    printf '<item><sparkle:version>%s</sparkle:version><sparkle:shortVersionString>%s</sparkle:shortVersionString>' "$STANDIN_BUILD" "$STANDIN_VERSION"
    printf '<enclosure url="%s%s" length="%s"%s/></item>' "$prefix" "$(basename "$dmg")" "$(wc -c < "$dmg" | tr -d ' ')" "$signature"
    printf '%s</channel></rss>\n' "$old"
} > "$folder/appcast.xml"
SH
chmod 755 "$MK_BIN/generate_appcast"

MK_NOTES="$T/notes.md"
MK_ID="$MAD_ID"
MK_VERSION=9.9.9
MK_BUILD=42
MK_KEY="$PUB"
MK_FEED="$FEED_URL"
MK_HTTP=404
MK_FAIL=none
MK_GEN=good
MK_PUBLISHED="$PREVIOUS_FEED"
MK_RELEASES='[]'
MK_OUT="$MK/dist/appcast.xml"
# mk_run <options>: the fixture's make-appcast.sh on the dummy DMG against the stand-ins.
mk_run() {
    rm -f "$T/standin.log"
    env PATH="$T/stand:$PATH" TMPDIR="$T/stand-tmp" STANDIN_LOG="$T/standin.log" STANDIN_FAIL="$MK_FAIL" \
        STANDIN_BUNDLE_ID="$MK_ID" STANDIN_VERSION="$MK_VERSION" STANDIN_BUILD="$MK_BUILD" STANDIN_KEY="$MK_KEY" \
        STANDIN_FEED="$MK_FEED" STANDIN_HTTP="$MK_HTTP" STANDIN_GEN="$MK_GEN" STANDIN_PUBLISHED="$MK_PUBLISHED" \
        STANDIN_LIVE="$MK_PUBLISHED" STANDIN_RELEASES="$MK_RELEASES" \
        STANDIN_DMG="$T/macOS-App-Duplicator-9.9.9.dmg" STANDIN_OUTSIDE="$T/outside.app" STANDIN_ED="$T/ed" \
        STANDIN_PRIVATE_KEY="$T/key" STANDIN_OTHER_KEY="$T/other-key" REAL_XCRUN="$REAL_XCRUN" \
        "$MK/Tools/make-appcast.sh" "$T/macOS-App-Duplicator-9.9.9.dmg" --notes "$MK_NOTES" "$@"
}

# mk_refusal <name> <error text> <options>: exit 1, and no feed is left, not even one from an earlier run.
mk_refusal() {
    local name="$1" text="$2"
    shift 2
    mkdir -p "$MK/dist"
    printf 'the feed from before\n' > "$MK_OUT"
    expect_exit 1 "make-appcast.sh refuses $name" mk_run "$@"
    has err "$text" "$name: the refusal names the check"
    has err "no feed was written" "$name: the refusal says nothing was written"
    if [ -z "$(ls -A "$MK/dist")" ]; then
        ok "$name: no feed is left, not even the one from before"
    else
        fail "$name: no feed is left, not even the one from before"
    fi
    detached "$name: nothing stays mounted or in TMPDIR"
}

# --first: only a 404 from the published address starts a new feed.
expect_exit 0 "make-appcast.sh --first writes a feed when none is published" mk_run --first
has out "appcast: macOS App Duplicator 9.9.9 (42)" "it reads the version and build from the app in the DMG"
has out "appcast: wrote $MK_OUT" "it writes dist/appcast.xml by default"
has mk/dist/appcast.xml "$URL" "the feed links the tag's download"
has standin.log "generate_appcast --account mac-app-duplicator --embed-release-notes --maximum-deltas 0 --maximum-versions 0 --download-url-prefix $DOWNLOADS/v9.9.9/ --link https://github.com/cubbieblue16/MacAppDuplicator " "generate_appcast gets the fixed account and options"
has standin.log "folder: macOS-App-Duplicator-9.9.9.dmg macOS-App-Duplicator-9.9.9.md" "it works on a folder with only the DMG and the notes"
has standin.log "hdiutil attach -readonly -nobrowse -mountpoint $T/stand-tmp/mad-appcast-mount." "the DMG is mounted read-only in a temporary folder"
detached "a successful run leaves nothing mounted or in TMPDIR"
MK_HTTP=200
mk_refusal "--first while a feed is published" "a feed is already published" --first
lacks standin.log "generate_appcast" "--first with a live feed: nothing is signed"
MK_HTTP=500
mk_refusal "--first when the server answers 500" "answered 500" --first
MK_HTTP=000
mk_refusal "--first when the server cannot be reached" "cannot tell whether a feed is already published" --first
MK_HTTP=404
# A release that is no longer the latest keeps its feed: --first must not start the history over.
MK_RELEASES='[{"tag_name":"v9.9.7","draft":false,"prerelease":true,"assets":[{"name":"appcast.xml"}]}]'
mk_refusal "--first while an earlier release has a feed" "release v9.9.7 already has an appcast.xml" --first
has err "gh release download v9.9.7 -p appcast.xml" "--first with history: the error says how to get the feed"
MK_FAIL=api
mk_refusal "--first when gh cannot list the releases" "cannot tell whether a release already has a feed" --first
MK_FAIL=none
MK_RELEASES='[{"tag_name":"v9.9.7","draft":true,"prerelease":false,"assets":[{"name":"appcast.xml"}]},{"tag_name":"v9.9.6","draft":false,"prerelease":false,"assets":[{"name":"notes.txt"}]}]'
expect_exit 0 "make-appcast.sh --first ignores drafts and releases without a feed" mk_run --first
MK_RELEASES='[]'

# --fetch-previous: a failed download is an error, never an empty feed.
MK_FAIL=download
mk_refusal "--fetch-previous when the download fails" "could not download the published feed" --fetch-previous
lacks standin.log "generate_appcast" "a failed download: nothing is signed"
MK_FAIL=none
: > "$T/zero.xml"
MK_PUBLISHED="$T/zero.xml"
mk_refusal "an empty published feed" "is empty" --fetch-previous
MK_PUBLISHED="$T/page.xml"
mk_refusal "a published address that serves a web page" "did not pass" --fetch-previous
MK_PUBLISHED="$PREVIOUS_FEED"
rm -rf "$MK/dist"
expect_exit 0 "make-appcast.sh --fetch-previous adds to the published feed" mk_run --fetch-previous
has standin.log "--proto =https --proto-redir =https" "the download is https only, redirects included"
has standin.log "--fail -o" "an HTTP error fails the download"
has standin.log "$FEED_URL" "it downloads the app's feed address"
has standin.log "folder: appcast.xml macOS-App-Duplicator-9.9.9.dmg macOS-App-Duplicator-9.9.9.md" "the previous feed goes in with the DMG and the notes"
has mk/dist/appcast.xml "$OLD_URL" "the older item is kept"
has mk/dist/appcast.xml "$URL" "the new item is added"

cp "$PREVIOUS_FEED" "$MK_OUT"
expect_exit 0 "make-appcast.sh can rewrite the feed it was given" mk_run --previous "$MK_OUT" --ed-key-file "$T/key"
has standin.log "generate_appcast --ed-key-file $T/key " "--ed-key-file replaces the keychain account"
lacks standin.log "--account" "no keychain account is named with a key file"
lacks standin.log "curl " "--previous downloads nothing"
has mk/dist/appcast.xml "$OLD_URL" "the older item is still there"
expect_exit 0 "make-appcast.sh takes --output and --account" mk_run --first --account some-name --output "$T/mk-out/deep/feed.xml"
has standin.log "generate_appcast --account some-name " "--account is passed on"
if [ -s "$T/mk-out/deep/feed.xml" ]; then ok "--output is written, folders included"; else fail "--output is written, folders included"; fi

mk_refusal "a build the previous feed already has" "not higher than build 42" --previous "$SAME_FEED"
mk_refusal "a previous feed with a higher build" "higher than 42" --previous "$NEXT_FEED"
MK_GEN=drops
mk_refusal "a generate_appcast that drops an older release" "0 items with build 41 from the previous feed" --previous "$PREVIOUS_FEED"
MK_GEN=unsigned
mk_refusal "an unsigned item" "no sparkle:edSignature" --first
MK_GEN=other-key
mk_refusal "an item signed with another key" "does not verify" --first
MK_GEN=fail
mk_refusal "a failing generate_appcast" "generate_appcast failed" --first
MK_GEN=nothing
mk_refusal "a generate_appcast that writes nothing" "wrote no appcast.xml" --first
MK_GEN=good
MK_NOTES="$T/blank.md"
printf ' \n\n\t\n' > "$MK_NOTES"
mk_refusal "empty release notes" "release notes are empty" --first
MK_NOTES="$T/notes.md"
MK_ID=com.example.other
mk_refusal "another app" "bundle identifier is \"com.example.other\"" --first
MK_ID="$MAD_ID"
MK_FEED="https://example.com/appcast.xml"
mk_refusal "an app that reads another feed" "SUFeedURL is \"https://example.com/appcast.xml\"" --first
MK_FEED="$FEED_URL"
MK_KEY=""
mk_refusal "an app without an update key" "no usable SUPublicEDKey" --first
MK_KEY="$PUB"
MK_BUILD=4.2
mk_refusal "a build number that is not a number" "build number is \"4.2\"" --first
MK_BUILD=42
MK_VERSION="9/9"
mk_refusal "a version that would change the download URL" "not digits and dots" --first
MK_VERSION=9.9.9
MK_FAIL=attach
mk_refusal "a DMG that does not mount" "could not mount" --first
MK_FAIL=second-app
mk_refusal "two apps in the DMG" "exactly one .app" --first
MK_FAIL=linked-app
mk_refusal "an app that is a link out of the DMG" "symbolic link" --first
MK_FAIL=none

# A refused run must not leave an earlier run's feed behind, but the files it was given stay.
cp "$PREVIOUS_FEED" "$MK_OUT"
MK_BUILD=41
expect_exit 1 "make-appcast.sh refuses, with the output as the previous feed" mk_run --previous "$MK_OUT"
if cmp -s "$MK_OUT" "$PREVIOUS_FEED"; then ok "a refused run keeps the --previous file"; else fail "a refused run keeps the --previous file"; fi
MK_BUILD=42
cp "$T/notes.md" "$T/notes-copy.md"
MK_NOTES="$T/notes-copy.md"
expect_exit 64 "make-appcast.sh rejects the notes file as the output" mk_run --first --output "$T/notes-copy.md"
has err "--output is one of the input files" "the notes as output: the error says why"
if cmp -s "$T/notes.md" "$T/notes-copy.md"; then ok "the notes file is left alone"; else fail "the notes file is left alone"; fi
MK_NOTES="$T/notes.md"
cp "$T/key" "$T/key-copy"
expect_exit 64 "make-appcast.sh rejects the key file as the output" mk_run --first --ed-key-file "$T/key-copy" --output "$T/key-copy"
if cmp -s "$T/key" "$T/key-copy"; then ok "the key file is left alone"; else fail "the key file is left alone"; fi
expect_exit 64 "make-appcast.sh rejects the DMG as the output" mk_run --first --output "$T/macOS-App-Duplicator-9.9.9.dmg"
if [ -s "$T/macOS-App-Duplicator-9.9.9.dmg" ]; then ok "the DMG is left alone"; else fail "the DMG is left alone"; fi
mkdir -p "$MK/dist"
printf 'the feed from before\n' > "$MK_OUT"
expect_exit 0 "make-appcast.sh --dry-run exits 0 with a feed in place" mk_run --first --dry-run
if [ "$(cat "$MK_OUT")" = "the feed from before" ]; then ok "a dry run leaves the feed that is there"; else fail "a dry run leaves the feed that is there"; fi

# --- S2: the same key check in make-appcast.sh ---
rm -rf "$MK/dist"
key_tag "$MK" v9.9.8 "    SUPublicEDKey: \"$PUB\" # the update key"
expect_exit 0 "make-appcast.sh accepts the key of the earlier release" mk_run --previous "$PREVIOUS_FEED"
has out "signing key: the same as at v9.9.8" "a quoted key with a comment is read"
key_tag "$MK" v9.9.8 "    SUPublicEDKey: $OTHER_PUB"
mk_refusal "a changed signing key" "differs from the one in App/project.yml at v9.9.8" --previous "$PREVIOUS_FEED"
has err "--rotate-key" "make-appcast: a changed key: the refusal names the flag"
lacks standin.log "generate_appcast" "a changed key: nothing is signed"
mk_refusal "a changed signing key with --first" "differs from the one in App/project.yml at v9.9.8" --first
expect_exit 0 "make-appcast.sh --rotate-key accepts a changed key" mk_run --previous "$PREVIOUS_FEED" --rotate-key
has out "accepted because of --rotate-key" "make-appcast: --rotate-key says what it accepted"
# The newest tag with a key counts even when the feed does not list it.
key_tag "$MK" v9.9.8 "    SUPublicEDKey: $PUB"
key_tag "$MK" v9.9.10 "    SUPublicEDKey: $OTHER_PUB"
mk_refusal "a key that differs from the newest tag's" "differs from the one in App/project.yml at v9.9.10" --previous "$PREVIOUS_FEED"
# And the newest release in the feed counts even behind a newer tag.
key_tag "$MK" v9.9.10 "    SUPublicEDKey: $PUB"
key_tag "$MK" v9.9.8 "    SUPublicEDKey: $OTHER_PUB"
mk_refusal "a key that differs from the published release's" "differs from the one in App/project.yml at v9.9.8" --previous "$PREVIOUS_FEED"
# The tag of the version being made is not compared with itself.
tgit -C "$MK" tag -d v9.9.10 >/dev/null
key_tag "$MK" v9.9.8 "    SUPublicEDKey: $PUB"
key_tag "$MK" v9.9.9 "    SUPublicEDKey: $OTHER_PUB"
expect_exit 0 "make-appcast.sh skips this version's own tag" mk_run --previous "$PREVIOUS_FEED"
tgit -C "$MK" tag -d v9.9.9 >/dev/null
key_tag "$MK" v9.9.8 '    SUPublicEDKey: $(UPDATE_KEY)'
mk_refusal "an earlier key that cannot be read" "could not read SUPublicEDKey from App/project.yml at v9.9.8" --previous "$PREVIOUS_FEED"
key_tag "$MK" v9.9.8 '    CURRENT_PROJECT_VERSION: "41"'
expect_exit 0 "make-appcast.sh accepts a first key after a tag without one" mk_run --previous "$PREVIOUS_FEED"
has out "no earlier v* tag has a key" "it says this is the first release with a key"
tgit -C "$MK" tag -d v9.9.8 >/dev/null

expect_exit 69 "make-appcast.sh exits 69 without Sparkle's tool" "$T/mk2/Tools/make-appcast.sh" "$T/macOS-App-Duplicator-9.9.9.dmg" --notes "$T/notes.md" --first
has err "run Tools/build-app.sh first" "it says how to get the tool"

# Dry runs use no network, keychain or disk image: every tool that would is a trap, and Sparkle is not even there.
mkdir -p "$T/trap-net"
for tool in curl security gh; do
    printf '#!/bin/sh\necho "%s $*" >> "%s/trap.log"\nexit 1\n' "$tool" "$T" > "$T/trap-net/$tool"
    chmod 755 "$T/trap-net/$tool"
done
NET_TRAP_PATH="$T/trap-net:$T/trap-xcrun:$T/trap:$PATH"
rm -f "$T/trap.log"
expect_exit 0 "make-appcast.sh --first --dry-run exits 0" env PATH="$NET_TRAP_PATH" "$T/mk2/Tools/make-appcast.sh" "$T/macOS-App-Duplicator-9.9.9.dmg" --notes "$T/notes.md" --first --dry-run
has out "answers 404" "dry run prints the check --first makes"
has out "nothing was written" "dry run says nothing was written"
expect_exit 0 "make-appcast.sh --fetch-previous --dry-run exits 0" env PATH="$NET_TRAP_PATH" "$T/mk2/Tools/make-appcast.sh" "$T/macOS-App-Duplicator-9.9.9.dmg" --notes "$T/notes.md" --fetch-previous --dry-run
has out "$FEED_URL" "dry run prints the download"
expect_exit 0 "make-appcast.sh --previous --dry-run exits 0" env PATH="$NET_TRAP_PATH" "$T/mk2/Tools/make-appcast.sh" "$T/macOS-App-Duplicator-9.9.9.dmg" --notes "$T/notes.md" --previous "$PREVIOUS_FEED" --dry-run
has out "--account mac-app-duplicator --embed-release-notes --maximum-deltas 0 --maximum-versions 0" "dry run prints the generate_appcast call"
has out "dry-run: xcrun swift Tools/verify-appcast.swift" "dry run prints the feed check"
if [ -e "$T/mk2/dist" ]; then fail "a dry run writes no feed"; else ok "a dry run writes no feed"; fi
expect_exit 0 "publish-release.sh --dry-run exits 0 with every network tool failing" env PATH="$NET_TRAP_PATH" "$T/pub/Tools/publish-release.sh" v9.9.9 "$T/macOS-App-Duplicator-9.9.9.dmg" --notes "$T/notes.md" --appcast "$GOOD_FEED" --dry-run
if [ -e "$T/trap.log" ]; then fail "dry runs use no network, keychain or disk image"; else ok "dry runs use no network, keychain or disk image"; fi

# --- Task 8: make-appcast.sh with the real generate_appcast ---
# Ad-hoc signed stand-in apps in real disk images, signed with the throwaway key file, never the keychain. curl is a
# stand-in, so nothing is downloaded.
if [ -x "$REPO/.build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_appcast" ]; then
    [ -e "$HOME/Library/Caches/Sparkle_generate_appcast" ] || SPARKLE_CACHE="$HOME/Library/Caches/Sparkle_generate_appcast"
    mkdir -p "$T/curl-only" "$T/real/out"
    printf '#!/bin/sh\nprintf 404\n' > "$T/curl-only/curl"
    printf '#!/bin/sh\nexit 0\n' > "$T/curl-only/gh"
    chmod 755 "$T/curl-only/curl" "$T/curl-only/gh"
    # A copy of the scripts in a repository with no tags: the throwaway key is not compared with real releases.
    mkdir -p "$T/real/repo/Tools"
    cp Tools/make-appcast.sh Tools/verify-appcast.swift Tools/update-checks.sh "$T/real/repo/Tools/"
    ln -s "$REPO/.build" "$T/real/repo/.build"
    tgit -C "$T/real/repo" init -q

    # real_dmg <name> <version> <build> <public key>: sets REAL_DMG.
    real_dmg() {
        local app="$T/real/$1/macOS App Duplicator.app"
        mkdir -p "$app/Contents/MacOS"
        cp /usr/bin/true "$app/Contents/MacOS/App"
        cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>App</string>
<key>CFBundleIdentifier</key><string>$MAD_ID</string>
<key>CFBundleName</key><string>macOS App Duplicator</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$2</string>
<key>CFBundleVersion</key><string>$3</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>SUFeedURL</key><string>$FEED_URL</string>
<key>SUPublicEDKey</key><string>$4</string>
</dict></plist>
PLIST
        codesign --force --sign - "$app" >/dev/null 2>&1 || fail "ad-hoc signing the $1 app"
        REAL_DMG="$T/real/macOS-App-Duplicator-$2.dmg"
        hdiutil create -quiet -srcfolder "$T/real/$1" -volname "MAD test $2" -format UDZO "$REAL_DMG" >/dev/null || fail "making the $1 DMG"
    }
    real_appcast() {
        local dmg="$1"
        shift
        env PATH="$T/curl-only:$PATH" TMPDIR="$T/stand-tmp" "$T/real/repo/Tools/make-appcast.sh" "$dmg" --notes "$T/notes.md" \
            --ed-key-file "$T/key" --output "$T/real/out/appcast.xml" "$@"
    }
    # real_refused <name> <error text> <dmg>: the feed that was there stays.
    real_refused() {
        cp "$T/real/out/appcast.xml" "$T/real/before.xml"
        expect_exit 1 "make-appcast.sh refuses $1 (real generate_appcast)" real_appcast "$3" --previous "$T/real/out/appcast.xml"
        has err "$2" "$1: the refusal names the check"
        if cmp -s "$T/real/before.xml" "$T/real/out/appcast.xml"; then ok "$1: the feed stays"; else fail "$1: the feed stays"; fi
    }

    real_dmg first 9.9.8 41 "$PUB"
    expect_exit 0 "make-appcast.sh --first signs a feed (real generate_appcast)" real_appcast "$REAL_DMG" --first
    cp "$T/real/out/appcast.xml" "$T/real/first.xml"
    real_dmg second 9.9.9 42 "$PUB"
    expect_exit 0 "make-appcast.sh adds the next release (real generate_appcast)" real_appcast "$REAL_DMG" --previous "$T/real/first.xml"
    has real/out/appcast.xml "$DOWNLOADS/v9.9.8/macOS-App-Duplicator-9.9.8.dmg" "the older item keeps its link"
    has real/out/appcast.xml "$DOWNLOADS/v9.9.9/macOS-App-Duplicator-9.9.9.dmg" "the new item links its tag"
    has real/out/appcast.xml "First notarized release." "the notes are embedded"
    real_dmg stranger 9.9.10 43 "$OTHER_PUB"
    real_refused "an app whose key did not sign the feed" "sparkle:edSignature" "$REAL_DMG"
    real_dmg again 9.9.11 42 "$PUB"
    real_refused "a build number that did not change" "not higher than build 42" "$REAL_DMG"
    # Releases three to five: every earlier one stays (generate_appcast keeps only three by default).
    for release in "third 9.9.12 43" "fourth 9.9.13 44" "fifth 9.9.14 45"; do
        read -r name version build <<< "$release"
        real_dmg "$name" "$version" "$build" "$PUB"
        expect_exit 0 "make-appcast.sh adds the $name release (real generate_appcast)" real_appcast "$REAL_DMG" --previous "$T/real/out/appcast.xml"
    done
    for version in 9.9.8 9.9.9 9.9.12 9.9.13 9.9.14; do
        has real/out/appcast.xml "$DOWNLOADS/v$version/macOS-App-Duplicator-$version.dmg" "after five releases the feed still has $version"
    done
    if [ "$(grep -o '<item>' "$T/real/out/appcast.xml" | wc -l | tr -d ' ')" = "5" ]; then
        ok "after five releases the feed has five items"
    else
        fail "after five releases the feed has five items"
    fi
    # A feed made from an old copy would drop the releases published since.
    real_dmg stale 9.9.15 44 "$PUB"
    expect_exit 0 "make-appcast.sh cannot tell that a --previous file is old" real_appcast "$REAL_DMG" --previous "$T/real/first.xml"
    cp "$T/real/out/appcast.xml" "$T/real/stale.xml"
    expect_exit 1 "the publish check refuses that feed against the five-release one" xcrun swift "$REPO/Tools/verify-appcast.swift" \
        --appcast "$T/real/stale.xml" --dmg "$REAL_DMG" --public-key "$PUB" --version 9.9.15 --build 44 \
        --url "$DOWNLOADS/v9.9.15/macOS-App-Duplicator-9.9.15.dmg" --previous "$T/real/before.xml"
    # swift itself leaves folders there; only the script's own are mad-*.
    if ls "$T/stand-tmp" | grep -q '^mad-'; then fail "the real runs leave nothing of theirs in TMPDIR"; else ok "the real runs leave nothing of theirs in TMPDIR"; fi
else
    echo "skip: make-appcast.sh with the real generate_appcast (run Tools/build-app.sh first)"
fi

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
tgit -C "$T/six" tag -a v1.0.0 -m v1.0.0
expect_exit 0 "release.sh accepts a build whose only tag is at HEAD" six_release none none
has out "no v* tag yet apart from any at HEAD" "release.sh does not compare a build with its own tag"
tgit -C "$T/six" tag -d v1.0.0 >/dev/null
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
has err "or delete tag v1.10.0 if it was never published" "release.sh says an unpublished tag can be deleted"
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
tgit -C "$T/six" tag -a v2.0.0 -m v2.0.0
tgit -C "$T/six" tag v2.0.1
expect_exit 0 "release.sh skips the tags at HEAD" six_release none none
has out "42 is greater than 41 at v1.10.0" "release.sh compares with the newest tag not at HEAD"
tgit -C "$T/six" tag -d v2.0.0 v2.0.1 >/dev/null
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
