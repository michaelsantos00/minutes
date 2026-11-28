#!/bin/bash
# Builds Release, installs to ~/Applications and relaunches.
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/build.sh Release
pkill -x Minutes || true
rm -rf "$HOME/Applications/Minutes.app"
ditto "$HOME/Library/Developer/Xcode/DerivedData/Minutes-local/Build/Products/Release/Minutes.app" "$HOME/Applications/Minutes.app"
open "$HOME/Applications/Minutes.app"
echo "Installed ~/Applications/Minutes.app"
