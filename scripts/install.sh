#!/bin/bash
# Builds Release, installs to /Applications (where the disk image puts it, so
# the two never leave separate copies; ~/Applications if /Applications isn't
# writable) and relaunches. A copy left in the other folder isn't touched here:
# Minutes offers to move it to the Trash and points agent apps at this one.
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/build.sh Release
if [ -w /Applications ]; then
  dest=/Applications
else
  dest="$HOME/Applications"
  mkdir -p "$dest"
fi
pkill -x Minutes || true
# Let it quit before its bundle is replaced.
for _ in {1..50}; do pgrep -x Minutes >/dev/null || break; sleep 0.2; done
rm -rf "$dest/Minutes.app"
ditto "$HOME/Library/Developer/Xcode/DerivedData/Minutes-local/Build/Products/Release/Minutes.app" "$dest/Minutes.app"
# Right after the swap, `open` can fail with error -600 even with the old
# copy gone; a moment later it works.
for attempt in 1 2 3 4 5; do
  open "$dest/Minutes.app" && break
  if [ "$attempt" = 5 ]; then
    echo "Installed, but couldn't open $dest/Minutes.app" >&2
    exit 1
  fi
  sleep 1
done
echo "Installed $dest/Minutes.app"
