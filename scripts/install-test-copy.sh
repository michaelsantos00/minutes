#!/bin/bash
# A separate test copy of Minutes, "Minutes Test" (bundle id
# com.devenio.Minutes.test), in ~/Applications beside the real one.
#
# It has its own settings, permissions, keychain items, meetings, people and
# dictations (~/Library/Application Support/Minutes (com.devenio.Minutes.test)),
# so it starts like a fresh install, welcome guide and all, and never touches
# the real Minutes or its data. Downloaded models are shared.
#
#   scripts/install-test-copy.sh           build (Release), install, open
#   scripts/install-test-copy.sh --reset   quit it and forget everything it saved
#                                          or was allowed, then build, install, open
#   scripts/install-test-copy.sh --remove  quit it, forget everything, delete it
set -euo pipefail
cd "$(dirname "$0")/.."

ID=com.devenio.Minutes.test
NAME="Minutes Test"
APP="$HOME/Applications/$NAME.app"
DATA="$HOME/Library/Application Support/Minutes ($ID)"
DERIVED="$HOME/Library/Developer/Xcode/DerivedData/Minutes-test"

quit_copy() {
  pkill -x "$NAME" || true
  for _ in {1..50}; do pgrep -x "$NAME" >/dev/null || break; sleep 0.2; done
}

forget() {
  quit_copy
  defaults delete "$ID" >/dev/null 2>&1 || true
  rm -rf "$DATA"
  # Microphone, system audio, calendar, Accessibility… for the test copy only.
  tccutil reset All "$ID" >/dev/null 2>&1 || true
  for _ in 1 2 3 4 5; do
    security delete-generic-password -s "$ID" >/dev/null 2>&1 || break
  done
  echo "Forgot the test copy's settings, permissions, keys and data."
}

case "${1:-}" in
  --remove)
    forget
    rm -rf "$APP"
    echo "Removed $APP. If you turned on Open at Login in it, remove it from System Settings › General › Login Items."
    exit 0
    ;;
  --reset)
    forget
    ;;
  "") ;;
  *)
    echo "Usage: scripts/install-test-copy.sh [--reset|--remove]" >&2
    exit 2
    ;;
esac

command -v xcodegen >/dev/null && xcodegen generate --quiet
xcodebuild -project Minutes.xcodeproj -scheme Minutes -configuration Release \
  -derivedDataPath "$DERIVED" -destination 'platform=macOS' \
  MINUTES_BUNDLE_ID="$ID" MINUTES_APP_NAME="$NAME" \
  build -quiet

quit_copy
rm -rf "$APP"
mkdir -p "$HOME/Applications"
ditto "$DERIVED/Build/Products/Release/$NAME.app" "$APP"
for attempt in 1 2 3 4 5; do
  open "$APP" && break
  if [ "$attempt" = 5 ]; then
    echo "Installed, but couldn't open $APP" >&2
    exit 1
  fi
  sleep 1
done
echo "Installed $APP"
