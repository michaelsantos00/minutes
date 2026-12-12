#!/bin/bash
set -euo pipefail

if [ "$#" -ne 2 ] || [ ! -f "$1/Contents/Info.plist" ]; then
  echo "Usage: scripts/package-dmg.sh /path/to/Minutes.app /path/to/Minutes.dmg" >&2
  exit 2
fi

DMGBUILD="${DMGBUILD:-dmgbuild}"
if ! command -v "$DMGBUILD" >/dev/null; then
  echo "Install dmgbuild 1.6.5 or set DMGBUILD to its executable path." >&2
  exit 1
fi

ROOT=$(cd "$(dirname "$0")/.." && pwd)
APP=$(cd "$1" && pwd)
BACKGROUND=$(mktemp -d "${TMPDIR:-/tmp}/minutes-installer.XXXXXXXX")
trap 'rm -r "$BACKGROUND"' EXIT

xcrun swift "$ROOT/tools/make-installer.swift" "$BACKGROUND"
"$DMGBUILD" -s "$ROOT/scripts/dmg-settings.py" \
  -D "app=$APP" -D "background=$BACKGROUND/background.tiff" Minutes "$2"
