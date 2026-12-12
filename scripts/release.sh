#!/bin/bash
# Builds Minutes for a GitHub release: build/release/Minutes-<version>.dmg,
# signed with a Developer ID, notarized by Apple and stapled, so it opens on
# any Mac without warnings.
#
# Needs:
#   - a "Developer ID Application" certificate in your keychain, named in
#     Config/Signing.local.xcconfig (see the .example)
#   - notarization credentials, either
#       NOTARY_PROFILE=<name>   saved with `xcrun notarytool store-credentials`
#     or an App Store Connect API key:
#       NOTARY_KEY=<path to AuthKey_XXXX.p8> NOTARY_KEY_ID=<key id> NOTARY_ISSUER=<issuer id>
#
#   scripts/release.sh                 build, sign, notarize, staple
#   scripts/release.sh --no-notarize   build and sign only (to check the build)
set -euo pipefail
cd "$(dirname "$0")/.."

NOTARIZE=1
case "${1:-}" in
  --no-notarize) NOTARIZE=0 ;;
  "") ;;
  *) echo "Usage: scripts/release.sh [--no-notarize]" >&2; exit 2 ;;
esac

DERIVED="$HOME/Library/Developer/Xcode/DerivedData/Minutes-release"
OUT="build/release"
APP="$DERIVED/Build/Products/Release/Minutes.app"

fail() { echo "error: $*" >&2; exit 1; }

notary() {
  if [ -n "${NOTARY_PROFILE:-}" ]; then
    xcrun notarytool "$@" --keychain-profile "$NOTARY_PROFILE"
  elif [ -n "${NOTARY_KEY:-}" ] && [ -n "${NOTARY_KEY_ID:-}" ] && [ -n "${NOTARY_ISSUER:-}" ]; then
    xcrun notarytool "$@" --key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER"
  else
    fail "set NOTARY_PROFILE, or NOTARY_KEY, NOTARY_KEY_ID and NOTARY_ISSUER (or pass --no-notarize)"
  fi
}

# Sends a file to Apple and waits; stops with Apple's log if it isn't accepted.
notarize() {
  local file="$1" result
  echo "Notarizing $(basename "$file") (usually a few minutes)…"
  result=$(notary submit "$file" --wait --output-format json) || true
  local status id
  status=$(plutil -extract status raw - <<<"$result" 2>/dev/null || echo "unknown")
  id=$(plutil -extract id raw - <<<"$result" 2>/dev/null || echo "")
  if [ "$status" != "Accepted" ]; then
    echo "$result" >&2
    [ -n "$id" ] && notary log "$id" >&2 || true
    fail "notarization of $(basename "$file") ended as: $status"
  fi
}

if [ "$NOTARIZE" = 1 ] && [ -z "${NOTARY_PROFILE:-}" ] &&
   { [ -z "${NOTARY_KEY:-}" ] || [ -z "${NOTARY_KEY_ID:-}" ] || [ -z "${NOTARY_ISSUER:-}" ]; }; then
  fail "set NOTARY_PROFILE, or NOTARY_KEY, NOTARY_KEY_ID and NOTARY_ISSUER (or pass --no-notarize)"
fi
command -v "${DMGBUILD:-dmgbuild}" >/dev/null || fail "install dmgbuild 1.6.5 or set DMGBUILD"
if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
  echo "warning: the working tree has uncommitted changes; a release should be built from a tagged commit." >&2
fi

# 1. Build. No get-task-allow (notarization refuses it), secure timestamps.
command -v xcodegen >/dev/null && xcodegen generate --quiet
xcodebuild -project Minutes.xcodeproj -scheme Minutes -configuration Release \
  -derivedDataPath "$DERIVED" -destination 'platform=macOS' \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO OTHER_CODE_SIGN_FLAGS=--timestamp \
  clean build -quiet

# 2. Check the signature.
INFO=$(codesign -dvv "$APP" 2>&1)
IDENTITY=$(sed -n 's/^Authority=\(Developer ID Application: .*\)$/\1/p' <<<"$INFO" | head -1)
[ -n "$IDENTITY" ] || fail "the app isn't signed with a Developer ID Application certificate (see Config/Signing.local.xcconfig.example)"
grep -q "flags=.*runtime" <<<"$INFO" || fail "the app isn't built with the hardened runtime"
codesign --verify --deep --strict "$APP"
if codesign -d --entitlements - "$APP" 2>/dev/null | grep -q get-task-allow; then
  fail "the app carries the get-task-allow entitlement"
fi
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist")
echo "Built Minutes $VERSION, signed by $IDENTITY"

rm -rf "$OUT"
mkdir -p "$OUT"
STAGE="$OUT/stage"
DMG="$OUT/Minutes-$VERSION.dmg"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/Minutes.app"

# 3. Notarize the app itself and staple its ticket, so it opens offline too
#    once it has been copied out of the disk image.
if [ "$NOTARIZE" = 1 ]; then
  ditto -c -k --keepParent "$STAGE/Minutes.app" "$OUT/Minutes.zip"
  notarize "$OUT/Minutes.zip"
  rm "$OUT/Minutes.zip"
  xcrun stapler staple "$STAGE/Minutes.app"
  spctl --assess --type execute -v "$STAGE/Minutes.app"
fi

# 4. The disk image: the app beside a link to Applications.
./scripts/package-dmg.sh "$STAGE/Minutes.app" "$DMG"
rm -rf "$STAGE"
codesign --sign "$IDENTITY" --timestamp "$DMG"

if [ "$NOTARIZE" = 1 ]; then
  notarize "$DMG"
  xcrun stapler staple "$DMG"
  xcrun stapler validate "$DMG"
  spctl --assess --type open --context context:primary-signature -v "$DMG"
fi

(cd "$OUT" && shasum -a 256 "$(basename "$DMG")" | tee "$(basename "$DMG").sha256")
echo "Ready: $DMG"
