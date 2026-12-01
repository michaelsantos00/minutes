#!/bin/bash
# Usage: scripts/build.sh [Debug|Release]
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG="${1:-Debug}"
command -v xcodegen >/dev/null && xcodegen generate --quiet
xcodebuild -project Minutes.xcodeproj -scheme Minutes -configuration "$CONFIG" \
  -derivedDataPath "$HOME/Library/Developer/Xcode/DerivedData/Minutes-local" \
  -destination 'platform=macOS' build -quiet
echo "Built: $HOME/Library/Developer/Xcode/DerivedData/Minutes-local/Build/Products/$CONFIG/Minutes.app"
