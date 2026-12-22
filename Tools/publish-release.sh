#!/usr/bin/env bash
# Publishes a release DMG on GitHub Releases for an existing tag at HEAD.
# Usage: Tools/publish-release.sh <tag> <dmg> --notes <file> --appcast <appcast.xml> [--title "<title>"]
#            [--rotate-key] [--dry-run]
#        Tools/publish-release.sh <tag> <dmg> --appcast <appcast.xml> --verify-only [--dry-run]
# Checks gh is logged in, the tag exists and points at HEAD, and the tree is clean; writes a copy of the notes with a
# SHA-256 section into dist/; refuses a DMG that is not notarized, stapled and accepted by Gatekeeper, or whose app is
# not this app at the tag's version or not signed by the team; fetches the published feed and refuses a changed signing
# key, or an update feed that does not describe that DMG or does not keep every published item; pushes the tag; creates
# the release with the DMG and the feed attached and marks it latest; downloads both again and compares them. Never
# creates the tag. Every release marked latest must carry appcast.xml, or installed copies cannot update.
set -euo pipefail

usage() {
    cat <<'USAGE'
Usage: Tools/publish-release.sh <tag> <dmg> --notes <file> --appcast <appcast.xml> [--title "<title>"]
                                [--rotate-key] [--dry-run]
       Tools/publish-release.sh <tag> <dmg> --appcast <appcast.xml> --verify-only [--dry-run]

Publishes <dmg> as a GitHub release for <tag>. The tag must already exist and point at HEAD
(create it on the release commit with git tag -a <tag> -m <tag>); this script never creates it.
Copies the notes to dist/release-notes-<tag>.md with a "## SHA-256" section holding
shasum -a 256 of the DMG, checks the DMG and the feed, pushes the tag, then runs gh release
create --latest with the DMG and the feed attached. Afterwards it downloads the feed from the
app's SUFeedURL and the DMG from the feed's link and compares their SHA-256 with the local files.

<dmg> must be named macOS-App-Duplicator-<version>.dmg, the version being the tag without the "v".

Checks before anything is pushed (only --rotate-key relaxes one, check 5):
  1. the DMG has a stapled notarization ticket
  2. Gatekeeper accepts the DMG
  3. mounted read-only, it holds exactly one .app, which has a stapled ticket, is accepted
     by Gatekeeper and has a signature that verifies (codesign --verify --deep --strict);
     the DMG and the app are signed by team 4NQ2UVJ4EZ
  4. that app is com.mikekuta.MacAppDuplicator, its version is the tag without the "v" and its
     SUFeedURL is this repository's latest appcast.xml
  5. the app's SUPublicEDKey is the one in App/project.yml at the earlier release's tag
  6. Tools/verify-appcast.swift passes: the feed holds the app's build once and none higher,
     with this version, the DMG's length, the tag's download URL and a signature that
     verifies with the app's SUPublicEDKey; and, compared with the feed published now,
     the build is higher than all of them and every one of them is kept unchanged
     (no published feed is accepted only when no release carries one yet)

Options:
  --notes FILE      release notes (Markdown); required
  --appcast FILE    the update feed made by Tools/make-appcast.sh, named appcast.xml; required
  --title TITLE     release title (default: the tag)
  --rotate-key      accept an app whose SUPublicEDKey differs from the earlier release's
  --verify-only     publish nothing; only download the published feed and DMG again and compare
                    them with <appcast> and <dmg> (use it after a failed comparison)
  --dry-run         check the tag and the tree and write the notes copy, but print the gh login
                    check, the DMG and feed checks, the push, the gh command and the download
                    comparison instead of running them (no network, keychain or disk image)
  --help            show this help

Exit status: 0 published (or dry run), 1 a step or a check failed (also when the published
files differ from the local ones; the release is then already public), 64 usage error
or a tag that is missing or not at HEAD, 69 missing tool or gh not logged in.
USAGE
}

usage_error() {
    echo "error: $1" >&2
    echo "Run Tools/publish-release.sh --help for usage." >&2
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

# run <command...>: runs the command, or only prints it under --dry-run.
run() {
    if [ "$DRY_RUN" = "1" ]; then
        show "$@"
    else
        "$@"
    fi
}

BUNDLE_ID="com.mikekuta.MacAppDuplicator"
DOWNLOADS="https://github.com/cubbieblue16/MacAppDuplicator/releases/download"
FEED_URL="https://github.com/cubbieblue16/MacAppDuplicator/releases/latest/download/appcast.xml"
CURL_HTTPS=(curl -fsSL --proto "=https" --proto-redir "=https" --retry 3 --retry-all-errors --retry-delay 5 --max-time 600)
# Without -f: the status of the published feed decides, and a 404 has one allowed meaning.
CURL_STATUS=(curl -sSL --proto "=https" --proto-redir "=https" --retry 3 --retry-delay 5 --max-time 600)
TEAM_ID="4NQ2UVJ4EZ"
LIVE_FEED=""
MOUNT_DIR=""
FETCH_DIR=""
# Read from the app in the DMG, for the feed check.
APP_BUILD=""
APP_PUBLIC_KEY=""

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
    if [ -n "$FETCH_DIR" ]; then
        rm -rf "$FETCH_DIR"
    fi
}
trap cleanup EXIT

refuse() {
    echo "error: $1; nothing was pushed or published" >&2
    exit 1
}

# info <app> <key>: that value of the app's Info.plist, or nothing. plutil reports a missing key on stdout, so its
# output counts only when it succeeds.
info() {
    local value
    if value="$(plutil -extract "$2" raw -o - "$1/Contents/Info.plist" 2>/dev/null)"; then
        printf '%s' "$value"
    fi
}

# check_team <path> <what>: refuses unless signed by $TEAM_ID. Nothing else codesign prints is shown.
check_team() {
    local found
    found="$(codesign -dvv "$1" 2>&1 | grep -cx "TeamIdentifier=$TEAM_ID" || true)"
    [ "$found" = "1" ] || refuse "$2 is not signed by team $TEAM_ID"
}

# verify_dmg <version>: exits 1 unless $DMG is notarized, stapled and accepted by Gatekeeper, and the one app inside is
# too, has a valid signature, and is $BUNDLE_ID at <version>. Under --dry-run it only prints the checks.
verify_dmg() {
    local version="$1" tmproot mount app="" count=0 candidate found
    if [ "$DRY_RUN" = "1" ]; then
        mount="<mount folder>"
        app="$mount/<app>.app"
        show xcrun stapler validate "$DMG"
        show codesign --verify "$DMG"
        echo "dry-run: check that the DMG and the app are signed by team $TEAM_ID"
        show spctl --assess --type open --context context:primary-signature -v "$DMG"
        show hdiutil attach -readonly -nobrowse -mountpoint "$mount" "$DMG"
        show xcrun stapler validate "$app"
        show spctl --assess --type execute -v "$app"
        show codesign --verify --deep --strict "$app"
        echo "dry-run: check that the DMG holds exactly one .app, with bundle identifier $BUNDLE_ID and version $version"
        echo "dry-run: check SUFeedURL is $FEED_URL"
        APP_BUILD="<build>"
        APP_PUBLIC_KEY="<SUPublicEDKey>"
        return 0
    fi

    xcrun stapler validate "$DMG" || refuse "the DMG has no stapled notarization ticket (xcrun stapler validate failed)"
    spctl --assess --type open --context context:primary-signature -v "$DMG" || refuse "Gatekeeper rejects the DMG"
    codesign --verify "$DMG" || refuse "the DMG's signature does not verify (codesign --verify failed)"
    check_team "$DMG" "the DMG"

    tmproot="${TMPDIR:-/tmp}"
    MOUNT_DIR="$(mktemp -d "${tmproot%/}/mad-publish.XXXXXX")"
    hdiutil attach -readonly -nobrowse -mountpoint "$MOUNT_DIR" "$DMG" </dev/null >/dev/null || refuse "could not mount the DMG"
    for candidate in "$MOUNT_DIR"/*.app; do
        if [ -e "$candidate" ] || [ -L "$candidate" ]; then
            count=$((count + 1))
            app="$candidate"
        fi
    done
    [ "$count" = "1" ] || refuse "the DMG must hold exactly one .app at its top level (found $count)"
    # A link would have the checks below look at an app on this Mac instead of the one in the DMG.
    [ ! -L "$app" ] || refuse "the .app in the DMG is a symbolic link"

    xcrun stapler validate "$app" || refuse "the app in the DMG has no stapled notarization ticket (xcrun stapler validate failed)"
    spctl --assess --type execute -v "$app" || refuse "Gatekeeper rejects the app in the DMG"
    codesign --verify --deep --strict "$app" || refuse "the app's signature does not verify (codesign --verify --deep --strict failed)"
    check_team "$app" "the app in the DMG"
    found="$(plutil -extract CFBundleIdentifier raw -o - "$app/Contents/Info.plist" 2>/dev/null || true)"
    [ "$found" = "$BUNDLE_ID" ] || refuse "the app's bundle identifier is \"$found\", not $BUNDLE_ID"
    found="$(plutil -extract CFBundleShortVersionString raw -o - "$app/Contents/Info.plist" 2>/dev/null || true)"
    [ "$found" = "$version" ] || refuse "the app's version is \"$found\", but tag $TAG is for version $version"
    found="$(info "$app" SUFeedURL)"
    [ "$found" = "$FEED_URL" ] || refuse "the app's SUFeedURL is \"$found\", not $FEED_URL"
    APP_BUILD="$(info "$app" CFBundleVersion)"
    case "$APP_BUILD" in
        "" | *[!0-9]*) refuse "the app's build number is \"$APP_BUILD\", not a number" ;;
    esac
    APP_PUBLIC_KEY="$(info "$app" SUPublicEDKey)"
    case "$APP_PUBLIC_KEY" in
        "" | *[!A-Za-z0-9+/=]*) refuse "the app has no usable SUPublicEDKey" ;;
    esac

    unmount_dmg
    echo "publish: the DMG and the app $BUNDLE_ID $version in it passed every check"
}

make_fetch_dir() {
    local tmproot
    [ -z "$FETCH_DIR" ] || return 0
    tmproot="${TMPDIR:-/tmp}"
    FETCH_DIR="$(mktemp -d "${tmproot%/}/mad-published.XXXXXX")"
}

# Sets LIVE_FEED to a copy of the feed installed copies read now, or to nothing when no release has one yet.
fetch_live_feed() {
    local code released
    if [ "$DRY_RUN" = "1" ]; then
        show "${CURL_STATUS[@]}" -o "<folder>/live.xml" -w "%{http_code}" "$FEED_URL"
        echo "dry-run: a 404 is accepted only if no published release has an appcast.xml (gh api)"
        LIVE_FEED="<folder>/live.xml"
        return 0
    fi
    make_fetch_dir || refuse "could not make a temporary folder"
    code="$("${CURL_STATUS[@]}" -o "$FETCH_DIR/live.xml" -w '%{http_code}' "$FEED_URL")" \
        || refuse "could not fetch the published feed from $FEED_URL"
    case "$code" in
        200)
            [ -s "$FETCH_DIR/live.xml" ] || refuse "the published feed at $FEED_URL is empty"
            LIVE_FEED="$FETCH_DIR/live.xml"
            ;;
        404)
            # A withdrawn release (marked prerelease) is not history that installed copies are offered.
            released="$(releases_with_feed '(.draft or .prerelease) | not')" \
                || refuse "$FEED_URL answers 404 and gh api cannot tell whether a release already has a feed"
            [ -z "$released" ] \
                || refuse "$FEED_URL answers 404, but release ${released%%$'\n'*} has an appcast.xml. The latest release must carry the feed: make that release latest again (gh release edit ${released%%$'\n'*} --latest), then make this feed with make-appcast.sh --fetch-previous"
            echo "publish: no release has a feed yet; this is the first"
            ;;
        *) refuse "could not fetch the published feed: $FEED_URL answered $code" ;;
    esac
}

# verify_feed <version>: exits 1 unless $APPCAST describes $DMG as the app's public key will accept it.
verify_feed() {
    local url
    local previous=()
    url="$DOWNLOADS/$TAG/$(basename "$DMG")"
    [ -z "$LIVE_FEED" ] || previous=(--previous "$LIVE_FEED")
    if ! run xcrun swift "$REPO/Tools/verify-appcast.swift" --appcast "$APPCAST" --dmg "$DMG" \
        --public-key "$APP_PUBLIC_KEY" --version "$1" --build "$APP_BUILD" --url "$url" \
        ${previous[@]+"${previous[@]}"}; then
        refuse "the feed $APPCAST does not match the DMG and the published feed (Tools/verify-appcast.swift failed). Make it again with Tools/make-appcast.sh --fetch-previous; if $TAG is already published, check it with --verify-only instead"
    fi
}

# published_failure <message> <url> <local file>: names the asset that failed and prints the commands for that one.
published_failure() {
    {
        echo "error: $1"
        if [ "$VERIFY_ONLY" = "1" ]; then
            echo "Check the state of the release with: gh release view $TAG"
            echo "Compare what GitHub serves with the local file:"
        else
            echo "The release $TAG is already public. Check what GitHub serves before doing anything else:"
        fi
        echo "    curl -fsSL $2 | shasum -a 256"
        printf '    shasum -a 256 %q\n' "$3"
        echo "A new release can take a few minutes to be served. Check both files again with:"
        printf '    Tools/publish-release.sh %q %q --appcast %q --verify-only\n' "$TAG" "$DMG" "$APPCAST"
        echo "If it stays different, installed copies may be offered a broken update. Do not delete the release;"
        echo "take it out of \"latest\" with: gh release edit $TAG --prerelease"
        echo "then publish a fixed release with a higher build number (spec §6.6)."
    } >&2
    exit 1
}

# digest <file>: the file's SHA-256.
digest() {
    local line
    line="$(shasum -a 256 < "$1")" || return 1
    printf '%s' "${line%% *}"
}

# same_as_published <url> <local file> <what>: downloads <url> and compares it with <local file>.
same_as_published() {
    local ours theirs
    "${CURL_HTTPS[@]}" -o "$FETCH_DIR/asset" "$1" \
        || published_failure "could not download the published $3 from $1" "$1" "$2"
    ours="$(digest "$2")" || published_failure "shasum failed for $2" "$1" "$2"
    theirs="$(digest "$FETCH_DIR/asset")" || published_failure "shasum failed for the downloaded $3" "$1" "$2"
    [ "$ours" = "$theirs" ] || published_failure "the published $3 at $1 differs from $2" "$1" "$2"
    echo "publish: the published $3 is the local file"
    rm -f "$FETCH_DIR/asset"
}

# The feed from where installed copies read it, then the DMG from the link in it (verify_feed checked that link).
verify_published() {
    local url
    url="$DOWNLOADS/$TAG/$(basename "$DMG")"
    if [ "$DRY_RUN" = "1" ]; then
        show "${CURL_HTTPS[@]}" -o "<folder>/appcast.xml" "$FEED_URL"
        show "${CURL_HTTPS[@]}" -o "<folder>/$(basename "$DMG")" "$url"
        echo "dry-run: compare the SHA-256 of both downloads with $APPCAST and $DMG"
        return 0
    fi
    make_fetch_dir || published_failure "could not make a temporary folder" "$FEED_URL" "$APPCAST"
    same_as_published "$FEED_URL" "$APPCAST" feed
    same_as_published "$url" "$DMG" DMG
}

TAG=""
DMG=""
NOTES=""
APPCAST=""
TITLE=""
DRY_RUN=0
ROTATE_KEY=0
VERIFY_ONLY=0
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
        --appcast)
            need_value "$1" "${2-}"
            APPCAST="$(abspath "$2")"
            shift 2
            ;;
        --title)
            need_value "$1" "${2-}"
            TITLE="$2"
            shift 2
            ;;
        --rotate-key)
            ROTATE_KEY=1
            shift
            ;;
        --verify-only)
            VERIFY_ONLY=1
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
            if [ -z "$TAG" ]; then
                TAG="$1"
            elif [ -z "$DMG" ]; then
                DMG="$(abspath "$1")"
            else
                usage_error "unexpected argument: $1"
            fi
            shift
            ;;
    esac
done

if [ -z "$TAG" ]; then
    usage_error "missing <tag>"
fi
if [ -z "$DMG" ]; then
    usage_error "missing <dmg>"
fi
if [ -z "$NOTES" ] && [ "$VERIFY_ONLY" = "0" ]; then
    usage_error "--notes is required"
fi
if [ -z "$APPCAST" ]; then
    usage_error "--appcast is required"
fi
case "$TAG" in
    -* | *[!A-Za-z0-9._-]*) usage_error "tag must use letters, digits, dots, dashes and underscores only: $TAG" ;;
esac
case "$DMG" in
    *.dmg) ;;
    *) usage_error "<dmg> must be a .dmg file: $DMG" ;;
esac
if [ ! -f "$DMG" ]; then
    usage_error "no such file: $DMG"
fi
if [ "$VERIFY_ONLY" = "0" ] && [ ! -f "$NOTES" ]; then
    usage_error "no such notes file: $NOTES"
fi
# GitHub renames an asset with other characters, and the feed's link would then lead nowhere.
case "$(basename "$DMG")" in
    *[!A-Za-z0-9._+-]*) usage_error "the DMG's name may hold only letters, digits and . _ + - : $(basename "$DMG")" ;;
esac
# Installed copies ask for this exact asset name.
if [ "$(basename "$APPCAST")" != "appcast.xml" ]; then
    usage_error "--appcast must be a file named appcast.xml: $APPCAST"
fi
if [ ! -f "$APPCAST" ]; then
    usage_error "no such feed file: $APPCAST"
fi
if [ -z "$TITLE" ]; then
    TITLE="$TAG"
fi

if [ "$VERIFY_ONLY" = "1" ]; then
    for tool in curl shasum; do
        if ! command -v "$tool" >/dev/null 2>&1; then
            echo "error: $tool not found" >&2
            exit 69
        fi
    done
    verify_published
    if [ "$DRY_RUN" = "1" ]; then
        echo "publish: dry run; nothing was downloaded"
    else
        echo "publish: $TAG is served as the local files"
    fi
    exit 0
fi

for tool in git shasum; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: $tool not found" >&2
        exit 69
    fi
done
if ! command -v gh >/dev/null 2>&1; then
    echo "error: gh not found (install it with: brew install gh)" >&2
    exit 69
fi
if [ "$DRY_RUN" = "0" ]; then
    for tool in xcrun spctl codesign hdiutil plutil curl; do
        if ! command -v "$tool" >/dev/null 2>&1; then
            echo "error: $tool not found (install the Xcode command line tools)" >&2
            exit 69
        fi
    done
fi
cd "$REPO"

# gh reads its token from the keychain and asks GitHub about it, so a dry run only prints this.
if [ "$DRY_RUN" = "1" ]; then
    show gh auth status
elif ! gh auth status >/dev/null 2>&1; then
    echo "error: gh is not logged in to GitHub; run: gh auth login" >&2
    exit 69
fi
if ! git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
    echo "error: tag $TAG does not exist; create it on the release commit first: git tag -a $TAG -m \"$TAG\"" >&2
    exit 64
fi
# An annotated tag names a tag object; ^{commit} peels it to the commit it points at.
TAG_COMMIT="$(git rev-parse "$TAG^{commit}")"
HEAD_COMMIT="$(git rev-parse HEAD)"
if [ "$TAG_COMMIT" != "$HEAD_COMMIT" ]; then
    echo "error: tag $TAG points at ${TAG_COMMIT:0:7}, not at HEAD (${HEAD_COMMIT:0:7}); check out the tagged commit or re-tag" >&2
    exit 64
fi
if [ "$(basename "$DMG")" != "macOS-App-Duplicator-${TAG#v}.dmg" ]; then
    usage_error "the DMG for $TAG must be named macOS-App-Duplicator-${TAG#v}.dmg: $(basename "$DMG")"
fi
if ! STATUS="$(git status --porcelain)"; then
    echo "error: git status failed" >&2
    exit 1
fi
if [ -n "$STATUS" ]; then
    echo "error: the working tree has uncommitted changes; commit or stash them before publishing:" >&2
    printf '%s\n' "$STATUS" >&2
    exit 1
fi

mkdir -p dist
NOTES_COPY="$REPO/dist/release-notes-$TAG.md"
if [ -e "$NOTES_COPY" ] && [ "$NOTES" -ef "$NOTES_COPY" ]; then
    usage_error "--notes must not be dist/release-notes-$TAG.md itself (that file is rewritten)"
fi
if ! SUM="$(cd "$(dirname "$DMG")" >/dev/null && shasum -a 256 "$(basename "$DMG")")"; then
    echo "error: shasum failed for $DMG" >&2
    exit 1
fi
if ! {
    cat "$NOTES"
    printf '\n## SHA-256\n\n    %s\n' "$SUM"
} > "$NOTES_COPY"; then
    echo "error: could not write $NOTES_COPY" >&2
    exit 1
fi
echo "publish: notes with SHA-256 written to dist/release-notes-$TAG.md"

verify_dmg "${TAG#v}"
fetch_live_feed
if [ "$DRY_RUN" = "1" ]; then
    echo "dry-run: compare SUPublicEDKey with App/project.yml at the earlier release's v* tag; a changed key is refused without --rotate-key"
else
    check_signing_key "$APP_PUBLIC_KEY" "$TAG" "$LIVE_FEED" "$ROTATE_KEY" 1
fi
verify_feed "${TAG#v}"

if ! run git push origin "$TAG"; then
    echo "error: git push origin $TAG failed" >&2
    exit 1
fi
# One command for both files: gh uploads them to a draft and publishes it only then.
if ! run gh release create "$TAG" "$DMG" "$APPCAST" --title "$TITLE" --notes-file "$NOTES_COPY" --verify-tag --latest; then
    {
        echo "error: gh release create failed. The tag is pushed, and the release or a draft of it may already exist."
        echo "Before you rerun, look: gh release view $TAG"
        printf '    published: do not rerun; check its files: Tools/publish-release.sh %q %q --appcast %q --verify-only\n' \
            "$TAG" "$DMG" "$APPCAST"
        echo "    a draft: delete it with gh release delete $TAG, then rerun"
        echo "    not found: fix the problem and rerun this script"
    } >&2
    exit 1
fi
verify_published
if [ "$DRY_RUN" = "1" ]; then
    echo "publish: dry run; nothing was pushed or published"
else
    echo "publish: released $TAG"
fi
