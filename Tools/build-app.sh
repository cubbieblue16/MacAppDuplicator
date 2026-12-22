#!/bin/bash
# Builds macOS App Duplicator.app. Usage: Tools/build-app.sh [--identity "Developer ID Application: ..."] [--configuration Debug|Release]
# Without --identity the app, the embedded Launcher and WebShell and Sparkle are ad hoc signed, and the app is built
# without the hardened runtime. With --identity every signature carries a secure timestamp and the app has no
# get-task-allow entitlement, as notarization requires.
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
IDENTITY=""
CONFIG="Debug"
while [ $# -gt 0 ]; do
  case "$1" in
    --identity) IDENTITY="$2"; shift 2 ;;
    --configuration) CONFIG="$2"; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 64 ;;
  esac
done

cd "$REPO"
# Homebrew installs xcodegen in /usr/local/bin on Intel and /opt/homebrew/bin on Apple Silicon.
XCODEGEN="$(command -v xcodegen || true)"
if [ -z "$XCODEGEN" ]; then
  for candidate in /usr/local/bin/xcodegen /opt/homebrew/bin/xcodegen; do
    if [ -x "$candidate" ]; then XCODEGEN="$candidate"; break; fi
  done
fi
if [ -z "$XCODEGEN" ]; then
  echo "error: xcodegen not found on PATH, in /usr/local/bin or in /opt/homebrew/bin; install it with 'brew install xcodegen'" >&2
  exit 69
fi
"$XCODEGEN" generate --spec App/project.yml --project App --quiet
swift build -c release --product Launcher
swift build -c release --product WebShell

ARGS=(
  -project App/MacAppDuplicator.xcodeproj
  -scheme MacAppDuplicator
  -configuration "$CONFIG"
  -destination 'platform=macOS,arch=arm64'
  -derivedDataPath .build/DerivedData
  # Resolving a remote package can otherwise stop on a keychain prompt for a saved github.com login.
  -packageAuthorizationProvider netrc
)
if [ -n "$IDENTITY" ]; then
  # Notarization rejects a signature without a secure timestamp and a hardened app that allows debugging; Xcode's
  # build action signs with --timestamp=none and injects get-task-allow unless these two settings say otherwise.
  ARGS+=("CODE_SIGN_IDENTITY=$IDENTITY" "DEVELOPMENT_TEAM=4NQ2UVJ4EZ" "OTHER_CODE_SIGN_FLAGS=--timestamp" "CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO")
else
  # A hardened, ad hoc signed app cannot load the ad hoc signed Sparkle.framework (library validation).
  ARGS+=("ENABLE_HARDENED_RUNTIME=NO")
fi

# xcodebuild adds the app's Sparkle pin to the tracked root Package.resolved, which belongs to plain swift build. Put the
# file back on every exit.
RESOLVED_COPY="$(mktemp "${TMPDIR:-/tmp}/mad-resolved.XXXXXX")"
cp Package.resolved "$RESOLVED_COPY"
restore_resolved() {
  if cp "$RESOLVED_COPY" Package.resolved; then
    rm -f "$RESOLVED_COPY"
  else
    echo "warning: could not restore Package.resolved; a copy is in $RESOLVED_COPY" >&2
  fi
}
trap restore_resolved EXIT
xcodebuild "${ARGS[@]}" build | { grep -E '^(\*\* BUILD|error:|warning: .*\.swift|.*\.swift:[0-9]+:[0-9]+: (error|warning):)' || true; }

# App/project.yml asks for Sparkle by version; fail unless that version is still the commit that was reviewed (2.11.0).
SPARKLE_COMMIT="bef2743ccad93e1c04e70c44cd80252d90d2637f"
FOUND_COMMIT="$(git -C .build/DerivedData/SourcePackages/checkouts/Sparkle rev-parse HEAD || true)"
if [ "$FOUND_COMMIT" != "$SPARKLE_COMMIT" ]; then
  echo "error: the Sparkle checkout is at '$FOUND_COMMIT', not the reviewed commit $SPARKLE_COMMIT" >&2
  exit 1
fi

APP="$REPO/.build/DerivedData/Build/Products/$CONFIG/macOS App Duplicator.app"
test -d "$APP"
echo "$APP"
