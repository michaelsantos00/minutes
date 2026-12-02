#!/bin/bash
# Builds Release, installs to ~/Applications and relaunches.
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/build.sh Release
pkill -x Minutes || true
# Let it quit before its bundle is replaced.
for _ in {1..50}; do pgrep -x Minutes >/dev/null || break; sleep 0.2; done
rm -rf "$HOME/Applications/Minutes.app"
ditto "$HOME/Library/Developer/Xcode/DerivedData/Minutes-local/Build/Products/Release/Minutes.app" "$HOME/Applications/Minutes.app"
# Right after the swap, `open` can fail with error -600 even with the old
# copy gone; a moment later it works.
for attempt in 1 2 3 4 5; do
  open "$HOME/Applications/Minutes.app" && break
  if [ "$attempt" = 5 ]; then
    echo "Installed, but couldn't open ~/Applications/Minutes.app" >&2
    exit 1
  fi
  sleep 1
done
echo "Installed ~/Applications/Minutes.app"
