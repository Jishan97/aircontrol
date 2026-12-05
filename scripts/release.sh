#!/usr/bin/env bash
# Builds a public, notarized AirControl release: signed .app, .zip and drag-to-Applications .dmg.
#
# One-time setup (secrets go to your keychain; nothing is written to this repo):
#   1. Notarization credentials (app-specific password):
#        xcrun notarytool store-credentials "AirControlNotary" --apple-id "<APPLE_ID>" --team-id "<TEAM_ID>"
#   2. Sparkle update-signing key (prints the PUBLIC key to put in AIRCONTROL_SPARKLE_PUBLIC_KEY;
#      the private key stays in your keychain; back it up, losing it means users can't update):
#        .build/artifacts/sparkle/Sparkle/bin/generate_keys
#
# Usage:
#   AIRCONTROL_VERSION=1.0.0 AIRCONTROL_BUILD=1 ./scripts/release.sh
# Optional:
#   AIRCONTROL_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)"  (default: first Developer ID found)
#   AIRCONTROL_NOTARY_PROFILE=AirControlNotary
#   AIRCONTROL_BUNDLE_ID=com.example.aircontrol
#   AIRCONTROL_APPCAST_URL=https://example.com/aircontrol/appcast.xml   (enables auto-updates)
#   AIRCONTROL_SPARKLE_PUBLIC_KEY=<output of generate_keys>
#   AIRCONTROL_DOWNLOAD_URL_PREFIX=https://example.com/aircontrol/        (where the .zip will be hosted)
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="${AIRCONTROL_VERSION:?Set AIRCONTROL_VERSION, e.g. 1.0.0}"
BUILD_NUMBER="${AIRCONTROL_BUILD:?Set AIRCONTROL_BUILD (an integer that increases every release)}"
NOTARY_PROFILE="${AIRCONTROL_NOTARY_PROFILE:-AirControlNotary}"
APP_PATH="$ROOT_DIR/build/AirControl.app"
DIST_DIR="$ROOT_DIR/dist"
# Update archives live in their own folder: generate_appcast scans every archive it finds.
UPDATES_DIR="$DIST_DIR/updates"
ZIP_PATH="$UPDATES_DIR/AirControl-$VERSION.zip"
DMG_PATH="$DIST_DIR/AirControl-$VERSION.dmg"
DSYM_PATH="$DIST_DIR/AirControl-$VERSION.dSYM"

mkdir -p "$DIST_DIR" "$UPDATES_DIR"

echo "==> Tests"
swift test --package-path "$ROOT_DIR"

echo "==> Release build (Developer ID, Hardened Runtime)"
AIRCONTROL_VERSION="$VERSION" AIRCONTROL_BUILD="$BUILD_NUMBER" "$ROOT_DIR/scripts/build-app.sh" --release
SIGN_IDENTITY="$(codesign -dvv "$APP_PATH" 2>&1 | awk -F'=' '/^Authority=Developer ID Application/ {print $2; exit}')"

echo "==> Archive symbols (keep this to read crash reports for $VERSION)"
rm -rf "$DSYM_PATH"
dsymutil "$APP_PATH/Contents/MacOS/AirControl" -o "$DSYM_PATH"

echo "==> Notarize the app"
rm -f "$ZIP_PATH"
ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$ZIP_PATH"
xcrun notarytool submit "$ZIP_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$APP_PATH"
xcrun stapler validate "$APP_PATH"
spctl --assess --type execute --verbose=4 "$APP_PATH"

# Re-zip the stapled app (works offline; usable for an updater later).
rm -f "$ZIP_PATH"
ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$ZIP_PATH"

echo "==> Build, sign and notarize the DMG"
STAGING="$(mktemp -d)"
trap 'rm -rf "$STAGING"' EXIT
cp -R "$APP_PATH" "$STAGING/"
ln -s /Applications "$STAGING/Applications"
rm -f "$DMG_PATH"
hdiutil create -volname "AirControl" -srcfolder "$STAGING" -ov -format UDZO "$DMG_PATH"
codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG_PATH"
xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$DMG_PATH"
xcrun stapler validate "$DMG_PATH"
spctl --assess --type open --context context:primary-signature --verbose=4 "$DMG_PATH"

if [[ -n "${AIRCONTROL_APPCAST_URL:-}" && -n "${AIRCONTROL_SPARKLE_PUBLIC_KEY:-}" ]]; then
  echo "==> Update feed (appcast.xml)"
  # Signs the .zip with the private key from your keychain and writes/updates dist/updates/appcast.xml.
  # Upload appcast.xml to AIRCONTROL_APPCAST_URL and the .zip to AIRCONTROL_DOWNLOAD_URL_PREFIX.
  "$ROOT_DIR/.build/artifacts/sparkle/Sparkle/bin/generate_appcast" \
    ${AIRCONTROL_DOWNLOAD_URL_PREFIX:+--download-url-prefix "$AIRCONTROL_DOWNLOAD_URL_PREFIX"} \
    "$UPDATES_DIR"
else
  echo "warning: AIRCONTROL_APPCAST_URL / AIRCONTROL_SPARKLE_PUBLIC_KEY not set: this build cannot auto-update." >&2
fi

echo "==> Checksums"
shasum -a 256 "$DMG_PATH" "$ZIP_PATH"
echo "Done: $DMG_PATH"
