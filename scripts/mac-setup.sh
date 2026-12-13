#!/bin/bash
# Sets Scoop up for building on a Mac:
#   1. checks that Xcode is installed and ready,
#   2. gets XcodeGen (a pinned, checksum-verified copy in .tools/ if you don't have it),
#   3. saves your Apple signing team in Config/Local.xcconfig,
#   4. generates Scoop.xcodeproj and opens it in Xcode.
#
# Usage (from anywhere):
#   bash scripts/mac-setup.sh                 # finds your team if you've signed in to Xcode
#   bash scripts/mac-setup.sh ABCDE12345      # or give your 10-character Team ID
#   BUNDLE_ID=com.yourname.scoop bash scripts/mac-setup.sh   # if Xcode says the bundle ID is taken
#
# Safe to run again at any time, for example after pulling changes.
set -euo pipefail

XCODEGEN_VERSION="2.46.0"
XCODEGEN_SHA256="4d9e34b62172d645eed6457cac13fc222569974098ef4ee9c3368bedf0196806"

bold() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
note() { printf '    %s\n' "$*"; }
die()  { printf '\n\033[31mStopped:\033[0m %s\n' "$*" >&2; exit 1; }

[ "$(uname -s)" = "Darwin" ] || die "This script is for macOS."

cd "$(dirname "$0")/.."
ROOT="$(pwd)"
LOCAL_XCCONFIG="$ROOT/Config/Local.xcconfig"

# ---------------------------------------------------------------------------
bold "Checking Xcode"

DEV_DIR="$(xcode-select -p 2>/dev/null || true)"
case "$DEV_DIR" in
  *.app/Contents/Developer) ;;
  *)
    if [ -d /Applications/Xcode.app ]; then
      die "Xcode is installed but the command-line tools point elsewhere ($DEV_DIR). Run this, then run the script again:
    sudo xcode-select -s /Applications/Xcode.app"
    fi
    open "macappstore://apps.apple.com/app/xcode/id497799835" 2>/dev/null || true
    die "Xcode isn't installed. The App Store should now be open on Xcode (free, several GB).
Install it, open it once and let it finish installing components, then run this script again."
    ;;
esac

if ! XCODE_INFO="$(xcodebuild -version 2>&1)"; then
  die "xcodebuild didn't run:
$XCODE_INFO
If it mentions the license, run:  sudo xcodebuild -license accept"
fi
XCODE_LINE="$(printf '%s\n' "$XCODE_INFO" | head -1)"
XCODE_MAJOR="$(printf '%s\n' "$XCODE_LINE" | awk '{print $2}' | cut -d. -f1)"
note "$XCODE_LINE (macOS $(sw_vers -productVersion))"
if [ "${XCODE_MAJOR:-0}" -lt 16 ]; then
  die "Scoop needs Xcode 16 or newer. Update Xcode from the App Store."
fi
if ! xcodebuild -checkFirstLaunchStatus >/dev/null 2>&1; then
  note "Xcode may still need its first-launch setup; it will offer to finish it when the project opens."
fi

# ---------------------------------------------------------------------------
bold "Getting XcodeGen"

if command -v xcodegen >/dev/null 2>&1; then
  XCODEGEN="$(command -v xcodegen)"
elif [ -x "$ROOT/.tools/xcodegen/bin/xcodegen" ]; then
  XCODEGEN="$ROOT/.tools/xcodegen/bin/xcodegen"
else
  TMP="$(mktemp -d)"
  trap 'rm -rf "$TMP"' EXIT
  note "Downloading XcodeGen $XCODEGEN_VERSION from github.com/yonaskolb/XcodeGen"
  curl -fsSL -o "$TMP/xcodegen.zip" \
    "https://github.com/yonaskolb/XcodeGen/releases/download/$XCODEGEN_VERSION/xcodegen.zip" \
    || die "Couldn't download XcodeGen. Check your internet connection and try again."
  echo "$XCODEGEN_SHA256  $TMP/xcodegen.zip" | shasum -a 256 -c - >/dev/null \
    || die "The XcodeGen download didn't match its expected checksum, so it wasn't used."
  mkdir -p "$ROOT/.tools"
  rm -rf "$ROOT/.tools/xcodegen"
  unzip -q "$TMP/xcodegen.zip" -d "$ROOT/.tools"
  XCODEGEN="$ROOT/.tools/xcodegen/bin/xcodegen"
fi
note "Using $XCODEGEN ($("$XCODEGEN" --version 2>/dev/null || echo "unknown version"))"

# ---------------------------------------------------------------------------
bold "Signing team"

TEAM="${1:-}"
if [ -z "$TEAM" ] && [ -f "$LOCAL_XCCONFIG" ]; then
  TEAM="$(sed -n 's/^DEVELOPMENT_TEAM *= *\([A-Z0-9]\{10\}\).*/\1/p' "$LOCAL_XCCONFIG" | head -1)"
  if [ -n "$TEAM" ]; then
    note "Keeping the team saved earlier: $TEAM"
  fi
fi
if [ -z "$TEAM" ]; then
  # Teams Xcode knows from the Apple IDs added in Xcode > Settings > Accounts.
  KNOWN="$( { defaults read com.apple.dt.Xcode IDEProvisioningTeamByIdentifier 2>/dev/null || true
             defaults read com.apple.dt.Xcode IDEProvisioningTeams 2>/dev/null || true; } \
           | grep -Eo 'teamID = "?[A-Z0-9]{10}' | grep -Eo '[A-Z0-9]{10}$' | sort -u || true)"
  COUNT="$(printf '%s' "$KNOWN" | grep -c . || true)"
  if [ "$COUNT" = "1" ]; then
    TEAM="$KNOWN"
    note "Found your team in Xcode: $TEAM"
  elif [ "${COUNT:-0}" -gt 1 ]; then
    note "Xcode knows several teams:"
    printf '%s\n' "$KNOWN" | sed 's/^/      /'
    note "Run the script again with the one to use, e.g.:  bash scripts/mac-setup.sh $(printf '%s\n' "$KNOWN" | head -1)"
  else
    note "Xcode doesn't know your Apple ID yet. You'll choose your team inside Xcode (step 1 below)."
  fi
fi
if [ -n "$TEAM" ] && ! printf '%s' "$TEAM" | grep -Eq '^[A-Z0-9]{10}$'; then
  die "\"$TEAM\" doesn't look like a Team ID (10 letters/digits, e.g. ABCDE12345)."
fi

if [ -n "$TEAM" ] || [ -n "${BUNDLE_ID:-}" ]; then
  {
    echo "// Written by scripts/mac-setup.sh. Machine-specific; not committed."
    if [ -n "$TEAM" ]; then echo "DEVELOPMENT_TEAM = $TEAM"; fi
    if [ -n "${BUNDLE_ID:-}" ]; then echo "SCOOP_BUNDLE_ID = $BUNDLE_ID"; fi
  } > "$LOCAL_XCCONFIG"
  note "Saved to Config/Local.xcconfig"
fi

# ---------------------------------------------------------------------------
bold "Generating Scoop.xcodeproj"

"$XCODEGEN" generate --spec "$ROOT/project.yml"
if [ -z "${SCOOP_NO_OPEN:-}" ]; then
  open "$ROOT/Scoop.xcodeproj" || note "Open Scoop.xcodeproj in Xcode yourself."
fi

# ---------------------------------------------------------------------------
bold "Done. Xcode is opening the project. To put Scoop on your iPhone:"
STEP=1
if [ -z "$TEAM" ]; then
cat <<'EOF'
 1. Xcode > Settings > Accounts > "+" > Apple ID, and sign in with your Apple ID.
    Then run this script again: it finds your team and sets it for the app and its
    two extensions. (By hand: click "Scoop" at the top of the left sidebar, then set
    "Signing & Capabilities" > Team for Scoop, ScoopShare and ScoopSafari.)
EOF
STEP=2
fi
cat <<EOF
 $STEP. Plug the iPhone into the Mac with a cable, unlock it, and tap "Trust".
 $((STEP + 1)). At the top of the Xcode window, pick your iPhone as the run destination.
 $((STEP + 2)). Press the Run button (Cmd-R). The first time, the iPhone may ask you to turn on
    Settings > Privacy & Security > Developer Mode (it restarts). Then press Run again.
 $((STEP + 3)). If the iPhone says "Untrusted Developer": Settings > General >
    VPN & Device Management > your Apple ID > Trust, then open Scoop.

With a free Apple ID the app stops opening after 7 days: plug in and press Run again.
EOF
