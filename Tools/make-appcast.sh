#!/usr/bin/env bash
# Makes the signed update feed, dist/appcast.xml, for a release DMG (spec §6.3).
# Usage: Tools/make-appcast.sh <dmg> --notes <file> (--previous <appcast.xml> | --fetch-previous | --first)
# Reads the app inside the DMG, gets the previous feed, runs Sparkle's generate_appcast on a folder holding only the
# DMG, the notes and that feed, checks the result with Tools/verify-appcast.swift and only then writes it. The check is
# needed because generate_appcast exits 0 with an unsigned item (wrong key) and when it overwrites the previous item
# (build number not increased). Refuses an app whose signing key differs from the earlier release's unless
# --rotate-key is given. Removes a feed left at the output path by an earlier run. Never publishes anything.
set -euo pipefail

usage() {
    cat <<'USAGE'
Usage: Tools/make-appcast.sh <dmg> --notes <file> (--previous <appcast.xml> | --fetch-previous | --first)
                             [--account mac-app-duplicator] [--ed-key-file <file>] [--output dist/appcast.xml]
                             [--rotate-key] [--dry-run]

Makes the signed Sparkle feed for <dmg> and writes it only after it passes Tools/verify-appcast.swift.

Previous feed (exactly one is required):
  --previous FILE   add the new item to this feed
  --fetch-previous  add it to the published feed (the app's SUFeedURL); a failed download is an error
  --first           start an empty feed; refused unless the published feed address answers 404 and no published
                    release has an appcast.xml (needs gh)

Options:
  --notes FILE      release notes (Markdown), embedded in the feed; required and not empty
  --account NAME    keychain account of the update key (default: mac-app-duplicator)
  --ed-key-file F   sign with the key in this file instead of the keychain (tests, throwaway keys)
  --output PATH     where to write the feed (default: dist/appcast.xml); a file already there is removed at the start
                    of a real run, unless it is the --previous file
  --rotate-key      accept an app whose SUPublicEDKey differs from App/project.yml at the earlier release's tag
  --dry-run         print what would run; no network, keychain or disk image
  --help            show this help

Exit status: 0 written (or dry run), 1 a step or a check failed, 64 usage error, 69 missing tool.
USAGE
}

usage_error() {
    echo "error: $1" >&2
    echo "Run Tools/make-appcast.sh --help for usage." >&2
    exit 64
}

# need_value <option> <value>: the value after an option must be present and must not look like an option.
need_value() {
    case "$2" in
        "" | -*) usage_error "$1 needs a value" ;;
    esac
}

REPO="$(cd "$(dirname "$0")/.." >/dev/null && pwd)"
CALLER_PWD="$PWD"
# shellcheck source=update-checks.sh
. "$REPO/Tools/update-checks.sh"

# abspath <path>: an absolute path for <path>, read relative to the directory the script was started from.
abspath() {
    case "$1" in
        /*) printf '%s\n' "${1%/}" ;;
        *) printf '%s\n' "$CALLER_PWD/${1%/}" ;;
    esac
}

# Prints a command the way --dry-run reports it: one line, arguments with spaces or shell metacharacters double-quoted.
show() {
    local out="dry-run:" arg
    for arg in "$@"; do
        case "$arg" in
            "" | *[!A-Za-z0-9_./:=@%+,-]*) out="$out \"$arg\"" ;;
            *) out="$out $arg" ;;
        esac
    done
    printf '%s\n' "$out"
}

BUNDLE_ID="com.mikekuta.MacAppDuplicator"
HOME_PAGE="https://github.com/cubbieblue16/MacAppDuplicator"
DOWNLOADS="$HOME_PAGE/releases/download"
FEED_URL="$HOME_PAGE/releases/latest/download/appcast.xml"
GENERATE="$REPO/.build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_appcast"
CURL_HTTPS=(curl -sSL --proto "=https" --proto-redir "=https" --max-time 120)

MOUNT_DIR=""
WORK=""
TEMP_OUTPUT=""

# Detaches the DMG and removes its mount folder. rmdir fails while the volume is still mounted.
unmount_dmg() {
    if [ -z "$MOUNT_DIR" ]; then
        return 0
    fi
    hdiutil detach "$MOUNT_DIR" -quiet >/dev/null 2>&1 || hdiutil detach "$MOUNT_DIR" -force -quiet >/dev/null 2>&1 || true
    if ! rmdir "$MOUNT_DIR" 2>/dev/null; then
        echo "warning: could not unmount $MOUNT_DIR; run: hdiutil detach -force $MOUNT_DIR" >&2
    fi
    MOUNT_DIR=""
}

cleanup() {
    unmount_dmg
    if [ -n "$TEMP_OUTPUT" ]; then
        rm -f "$TEMP_OUTPUT"
    fi
    if [ -n "$WORK" ]; then
        rm -rf "$WORK"
    fi
}
trap cleanup EXIT

refuse() {
    echo "error: $1; no feed was written" >&2
    exit 1
}

# info <key>: that value of the mounted app's Info.plist, or nothing. plutil reports a missing key on stdout, so its
# output counts only when it succeeds.
info() {
    local value
    if value="$(plutil -extract "$1" raw -o - "$APP/Contents/Info.plist" 2>/dev/null)"; then
        printf '%s' "$value"
    fi
}

# Sets VERSION, BUILD and PUBLIC_KEY from the one app in the DMG, and refuses an app that is not this one.
read_app() {
    local tmproot candidate count=0 found
    tmproot="${TMPDIR:-/tmp}"
    MOUNT_DIR="$(mktemp -d "${tmproot%/}/mad-appcast-mount.XXXXXX")"
    hdiutil attach -readonly -nobrowse -mountpoint "$MOUNT_DIR" "$DMG" </dev/null >/dev/null || refuse "could not mount the DMG"
    APP=""
    for candidate in "$MOUNT_DIR"/*.app; do
        if [ -e "$candidate" ] || [ -L "$candidate" ]; then
            count=$((count + 1))
            APP="$candidate"
        fi
    done
    [ "$count" = "1" ] || refuse "the DMG must hold exactly one .app at its top level (found $count)"
    [ ! -L "$APP" ] || refuse "the .app in the DMG is a symbolic link"

    found="$(info CFBundleIdentifier)"
    [ "$found" = "$BUNDLE_ID" ] || refuse "the app's bundle identifier is \"$found\", not $BUNDLE_ID"
    VERSION="$(info CFBundleShortVersionString)"
    case "$VERSION" in
        "" | *[!0-9.]*) refuse "the app's version is \"$VERSION\", not digits and dots" ;;
    esac
    BUILD="$(info CFBundleVersion)"
    case "$BUILD" in
        "" | *[!0-9]*) refuse "the app's build number is \"$BUILD\", not a number" ;;
    esac
    found="$(info SUFeedURL)"
    [ "$found" = "$FEED_URL" ] || refuse "the app's SUFeedURL is \"$found\", not $FEED_URL"
    PUBLIC_KEY="$(info SUPublicEDKey)"
    case "$PUBLIC_KEY" in
        "" | *[!A-Za-z0-9+/=]*) refuse "the app has no usable SUPublicEDKey" ;;
    esac
    unmount_dmg
}

# Puts the previous feed, unless there is none, in $WORK/previous.xml.
get_previous() {
    local code
    case "$SOURCE" in
        previous)
            cp "$PREVIOUS" "$WORK/previous.xml" || refuse "could not read $PREVIOUS"
            ;;
        fetch)
            "${CURL_HTTPS[@]}" --fail -o "$WORK/previous.xml" "$FEED_URL" \
                || refuse "could not download the published feed from $FEED_URL"
            [ -s "$WORK/previous.xml" ] || refuse "the published feed at $FEED_URL is empty"
            ;;
        first)
            local released
            # Only a 404 shows that no feed is published: any other answer could hide one whose history would be lost.
            code="$("${CURL_HTTPS[@]}" -o /dev/null -w '%{http_code}' "$FEED_URL")" \
                || refuse "cannot tell whether a feed is already published (the request to $FEED_URL failed)"
            case "$code" in
                404) ;;
                200) refuse "--first, but a feed is already published at $FEED_URL; use --fetch-previous" ;;
                *) refuse "cannot tell whether a feed is already published ($FEED_URL answered $code)" ;;
            esac
            # A release that is no longer the latest keeps its feed: that history must not be started over.
            released="$(releases_with_feed)" \
                || refuse "cannot tell whether a release already has a feed (gh api failed)"
            [ -z "$released" ] \
                || refuse "--first, but release ${released%%$'\n'*} already has an appcast.xml; download it (gh release download ${released%%$'\n'*} -p appcast.xml) and pass it with --previous"
            ;;
    esac
}

DMG=""
NOTES=""
PREVIOUS=""
SOURCE=""
ACCOUNT="mac-app-duplicator"
KEY_FILE=""
OUTPUT=""
DRY_RUN=0
ROTATE_KEY=0

# set_source <previous|fetch|first>: exactly one of the three options may say where the previous feed comes from.
set_source() {
    [ -z "$SOURCE" ] || usage_error "give only one of --previous, --fetch-previous and --first"
    SOURCE="$1"
}

while [ $# -gt 0 ]; do
    case "$1" in
        --help | -h)
            usage
            exit 0
            ;;
        --notes)
            need_value "$1" "${2-}"
            NOTES="$(abspath "$2")"
            shift 2
            ;;
        --previous)
            need_value "$1" "${2-}"
            set_source previous
            PREVIOUS="$(abspath "$2")"
            shift 2
            ;;
        --fetch-previous)
            set_source fetch
            shift
            ;;
        --first)
            set_source first
            shift
            ;;
        --account)
            need_value "$1" "${2-}"
            ACCOUNT="$2"
            shift 2
            ;;
        --ed-key-file)
            need_value "$1" "${2-}"
            KEY_FILE="$(abspath "$2")"
            shift 2
            ;;
        --output)
            need_value "$1" "${2-}"
            OUTPUT="$(abspath "$2")"
            shift 2
            ;;
        --rotate-key)
            ROTATE_KEY=1
            shift
            ;;
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        -*)
            usage_error "unknown option: $1"
            ;;
        *)
            [ -z "$DMG" ] || usage_error "unexpected argument: $1"
            DMG="$(abspath "$1")"
            shift
            ;;
    esac
done

[ -n "$DMG" ] || usage_error "missing <dmg>"
[ -n "$NOTES" ] || usage_error "--notes is required"
[ -n "$SOURCE" ] || usage_error "one of --previous, --fetch-previous and --first is required"
case "$DMG" in
    *.dmg) ;;
    *) usage_error "<dmg> must be a .dmg file: $DMG" ;;
esac
[ -f "$DMG" ] || usage_error "no such file: $DMG"
NAME="$(basename "$DMG")"
# GitHub renames an asset with other characters, and the feed's link would then lead nowhere.
case "$NAME" in
    *[!A-Za-z0-9._+-]*) usage_error "the DMG's name may hold only letters, digits and . _ + - : $NAME" ;;
esac
[ -f "$NOTES" ] || usage_error "no such notes file: $NOTES"
[ "$SOURCE" != "previous" ] || [ -f "$PREVIOUS" ] || usage_error "no such file: $PREVIOUS"
[ -z "$KEY_FILE" ] || [ -f "$KEY_FILE" ] || usage_error "no such key file: $KEY_FILE"
[ -n "$OUTPUT" ] || OUTPUT="$REPO/dist/appcast.xml"
[ ! -d "$OUTPUT" ] || usage_error "--output must be a file, not a folder: $OUTPUT"
for input in "$DMG" "$NOTES" "$KEY_FILE"; do
    if [ -n "$input" ] && [ "$OUTPUT" -ef "$input" ]; then
        usage_error "--output is one of the input files: $OUTPUT"
    fi
done
# A feed left by an earlier run must not stand in for this one if this run fails. The --previous file is an input.
if [ "$DRY_RUN" = "0" ] && { [ -e "$OUTPUT" ] || [ -L "$OUTPUT" ]; }; then
    if [ "$SOURCE" != "previous" ] || ! [ "$OUTPUT" -ef "$PREVIOUS" ]; then
        rm -f "$OUTPUT" || refuse "could not remove the old $OUTPUT"
    fi
fi
grep -q '[^[:space:]]' "$NOTES" || refuse "the release notes are empty: $NOTES"

if [ -n "$KEY_FILE" ]; then
    KEY_ARGS=(--ed-key-file "$KEY_FILE")
else
    KEY_ARGS=(--account "$ACCOUNT")
fi

# --maximum-versions 0 keeps every older release in the feed (generate_appcast keeps only 3 by default).
GENERATE_OPTIONS=(--embed-release-notes --maximum-deltas 0 --maximum-versions 0)

if [ "$DRY_RUN" = "1" ]; then
    show hdiutil attach -readonly -nobrowse -mountpoint "<mount folder>" "$DMG"
    echo "dry-run: read the app in the DMG: bundle identifier $BUNDLE_ID, version, build, SUFeedURL, SUPublicEDKey"
    case "$SOURCE" in
        previous) echo "dry-run: use the previous feed $PREVIOUS" ;;
        fetch) show "${CURL_HTTPS[@]}" --fail -o "<folder>/previous.xml" "$FEED_URL" ;;
        first) echo "dry-run: check that $FEED_URL answers 404 and that no published release has an appcast.xml (gh api)" ;;
    esac
    echo "dry-run: compare SUPublicEDKey with App/project.yml at the earlier release's v* tag; a changed key is refused without --rotate-key"
    show "$GENERATE" "${KEY_ARGS[@]}" "${GENERATE_OPTIONS[@]}" \
        --download-url-prefix "$DOWNLOADS/v<version>/" --link "$HOME_PAGE" "<folder>"
    VERIFY_PREVIOUS=()
    [ "$SOURCE" = "first" ] || VERIFY_PREVIOUS=(--previous "<folder>/previous.xml")
    show xcrun swift Tools/verify-appcast.swift --appcast "<folder>/appcast.xml" --dmg "$DMG" --public-key "<SUPublicEDKey>" \
        --version "<version>" --build "<build>" --url "$DOWNLOADS/v<version>/$NAME" ${VERIFY_PREVIOUS[@]+"${VERIFY_PREVIOUS[@]}"}
    echo "dry-run: write $OUTPUT"
    echo "appcast: dry run; nothing was written"
    exit 0
fi

if [ ! -x "$GENERATE" ]; then
    echo "error: Sparkle's generate_appcast is not at $GENERATE; run Tools/build-app.sh first" >&2
    exit 69
fi
TOOLS="hdiutil plutil xcrun curl git"
[ "$SOURCE" != "first" ] || TOOLS="$TOOLS gh"
for tool in $TOOLS; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: $tool not found (install the Xcode command line tools)" >&2
        exit 69
    fi
done

TMP_BASE="${TMPDIR:-/tmp}"
WORK="$(mktemp -d "${TMP_BASE%/}/mad-appcast.XXXXXX")"
read_app
get_previous
PREVIOUS_FEED=""
[ "$SOURCE" = "first" ] || PREVIOUS_FEED="$WORK/previous.xml"
check_signing_key "$PUBLIC_KEY" "v$VERSION" "$PREVIOUS_FEED" "$ROTATE_KEY" 0

# generate_appcast rewrites the link of every archive it finds, so the folder holds this DMG and nothing older.
mkdir "$WORK/archives"
cp "$DMG" "$WORK/archives/$NAME" || refuse "could not copy the DMG"
cp "$NOTES" "$WORK/archives/${NAME%.dmg}.md" || refuse "could not copy the notes"
VERIFY_PREVIOUS=()
if [ "$SOURCE" != "first" ]; then
    cp "$WORK/previous.xml" "$WORK/archives/appcast.xml" || refuse "could not copy the previous feed"
    VERIFY_PREVIOUS=(--previous "$WORK/previous.xml")
fi

echo "appcast: macOS App Duplicator $VERSION ($BUILD)"
"$GENERATE" "${KEY_ARGS[@]}" "${GENERATE_OPTIONS[@]}" \
    --download-url-prefix "$DOWNLOADS/v$VERSION/" --link "$HOME_PAGE" "$WORK/archives" </dev/null \
    || refuse "generate_appcast failed"
[ -f "$WORK/archives/appcast.xml" ] || refuse "generate_appcast wrote no appcast.xml"

xcrun swift "$REPO/Tools/verify-appcast.swift" --appcast "$WORK/archives/appcast.xml" --dmg "$DMG" \
    --public-key "$PUBLIC_KEY" --version "$VERSION" --build "$BUILD" --url "$DOWNLOADS/v$VERSION/$NAME" \
    ${VERIFY_PREVIOUS[@]+"${VERIFY_PREVIOUS[@]}"} || refuse "the new feed did not pass Tools/verify-appcast.swift"

mkdir -p "$(dirname "$OUTPUT")" || refuse "could not create the folder for $OUTPUT"
TEMP_OUTPUT="$(mktemp "$(dirname "$OUTPUT")/.appcast.XXXXXX")"
cp "$WORK/archives/appcast.xml" "$TEMP_OUTPUT" || refuse "could not write $OUTPUT"
chmod 644 "$TEMP_OUTPUT"
mv -f "$TEMP_OUTPUT" "$OUTPUT" || refuse "could not write $OUTPUT"
TEMP_OUTPUT=""
echo "appcast: wrote $OUTPUT"
