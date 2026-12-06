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
#   AIRCONTROL_BUNDLE_ID          (default: lol.tinychaos.aircontrol)
#   AIRCONTROL_APPCAST_URL        (default: https://aircontrol.tinychaos.lol/appcast.xml)
#   AIRCONTROL_SPARKLE_PUBLIC_KEY=<output of generate_keys>   (required to enable auto-updates)
#   AIRCONTROL_DOWNLOAD_URL_PREFIX (default: this version's GitHub Release download URL)
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="${AIRCONTROL_VERSION:?Set AIRCONTROL_VERSION, e.g. 1.0.0}"
BUILD_NUMBER="${AIRCONTROL_BUILD:?Set AIRCONTROL_BUILD (an integer that increases every release)}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "error: AIRCONTROL_VERSION must look like 1.2.3" >&2; exit 1; }
[[ "$BUILD_NUMBER" =~ ^[0-9]+$ ]] || { echo "error: AIRCONTROL_BUILD must be a whole number" >&2; exit 1; }
# install.md and existing installs trust only this team: refuse to sign with anything else.
TEAM_ID="${AIRCONTROL_TEAM_ID:-SBF4BT9C6Z}"
NOTARY_PROFILE="${AIRCONTROL_NOTARY_PROFILE:-AirControlNotary}"
export AIRCONTROL_BUNDLE_ID="${AIRCONTROL_BUNDLE_ID:-lol.tinychaos.aircontrol}"
export AIRCONTROL_APPCAST_URL="${AIRCONTROL_APPCAST_URL:-https://aircontrol.tinychaos.lol/appcast.xml}"
AIRCONTROL_DOWNLOAD_URL_PREFIX="${AIRCONTROL_DOWNLOAD_URL_PREFIX:-https://github.com/Jishan97/aircontrol/releases/download/v$VERSION/}"
# A public build without the update key could never be updated: refuse unless explicitly allowed.
if [[ -z "${AIRCONTROL_SPARKLE_PUBLIC_KEY:-}" && "${AIRCONTROL_ALLOW_NO_UPDATES:-0}" != "1" ]]; then
  echo "error: set AIRCONTROL_SPARKLE_PUBLIC_KEY (or AIRCONTROL_ALLOW_NO_UPDATES=1 for a build that can never auto-update)." >&2
  exit 1
fi
if [[ "$AIRCONTROL_DOWNLOAD_URL_PREFIX" != https://* ]]; then
  echo "error: AIRCONTROL_DOWNLOAD_URL_PREFIX must be https://" >&2
  exit 1
fi
export AIRCONTROL_SPARKLE_PUBLIC_KEY="${AIRCONTROL_SPARKLE_PUBLIC_KEY:-}"
APP_PATH="$ROOT_DIR/build/AirControl.app"
DIST_DIR="$ROOT_DIR/dist"
# Update archives live in their own folder: generate_appcast scans every archive it finds.
UPDATES_DIR="$DIST_DIR/updates"
ZIP_PATH="$UPDATES_DIR/AirControl-$VERSION.zip"
DMG_PATH="$DIST_DIR/AirControl-$VERSION.dmg"
DSYM_PATH="$DIST_DIR/AirControl-$VERSION.dSYM"

mkdir -p "$DIST_DIR" "$UPDATES_DIR"

SPARKLE_BIN="$ROOT_DIR/.build/artifacts/sparkle/Sparkle/bin"
SPARKLE_ACCOUNT="${AIRCONTROL_SPARKLE_ACCOUNT:-ed25519}"
if [[ -n "${AIRCONTROL_SPARKLE_PUBLIC_KEY:-}" ]]; then
  # Fail fast, before notarizing: the keychain key must match the public key shipped in the app.
  [[ -x "$SPARKLE_BIN/generate_keys" ]] || swift package --package-path "$ROOT_DIR" resolve
  KEYCHAIN_PUBLIC_KEY="$("$SPARKLE_BIN/generate_keys" --account "$SPARKLE_ACCOUNT" -p 2>/dev/null || true)"
  if [[ "$KEYCHAIN_PUBLIC_KEY" != "$AIRCONTROL_SPARKLE_PUBLIC_KEY" ]]; then
    echo "error: the Sparkle key in the keychain (account $SPARKLE_ACCOUNT) doesn't match AIRCONTROL_SPARKLE_PUBLIC_KEY." >&2
    exit 1
  fi
fi

echo "==> Tests"
swift test --package-path "$ROOT_DIR"

echo "==> Release build (Developer ID, Hardened Runtime)"
AIRCONTROL_VERSION="$VERSION" AIRCONTROL_BUILD="$BUILD_NUMBER" "$ROOT_DIR/scripts/build-app.sh" --release
SIGN_IDENTITY="${AIRCONTROL_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk '/Developer ID Application/ {print $2; exit}')}"
# Capture first: with pipefail, `grep -q` closing the pipe early would fail the check.
SIGNATURE_INFO="$(codesign -dv "$APP_PATH" 2>&1 || true)"
if ! grep -qx "TeamIdentifier=$TEAM_ID" <<<"$SIGNATURE_INFO"; then
  echo "error: $APP_PATH is not signed by team $TEAM_ID." >&2
  exit 1
fi

# notarytool exits 0 even when Apple rejects a submission: check the status and show the log.
notarize() {
  local file="$1" result status id
  result="$(xcrun notarytool submit "$file" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json)"
  status="$(/usr/bin/plutil -extract status raw -o - - <<<"$result" 2>/dev/null || true)"
  id="$(/usr/bin/plutil -extract id raw -o - - <<<"$result" 2>/dev/null || true)"
  if [[ "$status" != "Accepted" ]]; then
    echo "error: notarization of $(basename "$file") returned '${status:-unknown}'." >&2
    [[ -n "$id" ]] && xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE" >&2
    exit 1
  fi
}

echo "==> Archive symbols (keep this to read crash reports for $VERSION)"
rm -rf "$DSYM_PATH"
ditto "$ROOT_DIR/build/AirControl.dSYM" "$DSYM_PATH" # made by build-app.sh before stripping

echo "==> Notarize the app"
rm -f "$ZIP_PATH"
ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$ZIP_PATH"
notarize "$ZIP_PATH"
xcrun stapler staple "$APP_PATH"
xcrun stapler validate "$APP_PATH"
spctl --assess --type execute --verbose=4 "$APP_PATH"

# Re-zip the stapled app (works offline; usable for an updater later).
rm -f "$ZIP_PATH"
ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$ZIP_PATH"

echo "==> Build, sign and notarize the DMG"
STAGING="$(mktemp -d)"
trap 'rm -rf "$STAGING"' EXIT
ditto "$APP_PATH" "$STAGING/AirControl.app"
ln -s /Applications "$STAGING/Applications"
rm -f "$DMG_PATH"
hdiutil create -volname "AirControl" -srcfolder "$STAGING" -ov -format UDZO "$DMG_PATH"
codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG_PATH"
notarize "$DMG_PATH"
xcrun stapler staple "$DMG_PATH"
xcrun stapler validate "$DMG_PATH"
spctl --assess --type open --context context:primary-signature --verbose=4 "$DMG_PATH"

if [[ -n "${AIRCONTROL_APPCAST_URL:-}" && -n "${AIRCONTROL_SPARKLE_PUBLIC_KEY:-}" ]]; then
  echo "==> Update feed (appcast.xml)"
  # Signs the .zip with the private key from your keychain and writes/updates dist/updates/appcast.xml.
  # Upload appcast.xml to AIRCONTROL_APPCAST_URL and the .zip to AIRCONTROL_DOWNLOAD_URL_PREFIX.
  # --maximum-deltas 0: only full .zip updates, so there are no extra delta files to upload.
  # --account picks AirControl's key; the keychain can hold Sparkle keys for other apps too.
  # The feed lists only this version: generate_appcast would otherwise point older archives at
  # this version's download URL. Older update zips move to dist/older-updates/.
  mkdir -p "$DIST_DIR/older-updates"
  for old_zip in "$UPDATES_DIR"/*.zip; do
    [[ "$old_zip" == "$ZIP_PATH" ]] || mv "$old_zip" "$DIST_DIR/older-updates/"
  done
  rm -f "$UPDATES_DIR/appcast.xml"
  # The app requires a signed feed (SURequireSignedFeed), so generate_appcast signs appcast.xml too.
  APPCAST_ARGS=(--maximum-deltas 0 --account "$SPARKLE_ACCOUNT" --download-url-prefix "$AIRCONTROL_DOWNLOAD_URL_PREFIX")
  "$SPARKLE_BIN/generate_appcast" "${APPCAST_ARGS[@]}" "$UPDATES_DIR"
  # 1.0.1+ reject an unsigned feed: never publish one. Upload appcast.xml byte-for-byte unchanged.
  if ! grep -q '<!-- sparkle-signatures:' "$UPDATES_DIR/appcast.xml"; then
    echo "error: appcast.xml was not signed; apps from 1.0.1 on would reject it." >&2
    exit 1
  fi
else
  echo "warning: AIRCONTROL_APPCAST_URL / AIRCONTROL_SPARKLE_PUBLIC_KEY not set: this build cannot auto-update." >&2
fi

echo "==> Stable-name copy and checksums"
# Upload BOTH DMGs to the GitHub Release. The unversioned name keeps this link working for every
# version, which the website and the agent install guide (install.md) use:
#   https://github.com/Jishan97/aircontrol/releases/latest/download/AirControl.dmg
#   https://github.com/Jishan97/aircontrol/releases/latest/download/SHA256SUMS.txt
STABLE_DMG="$DIST_DIR/AirControl.dmg"
cp "$DMG_PATH" "$STABLE_DMG"
(cd "$DIST_DIR" && shasum -a 256 "$(basename "$DMG_PATH")" "$(basename "$STABLE_DMG")" > SHA256SUMS.txt)
(cd "$UPDATES_DIR" && shasum -a 256 "$(basename "$ZIP_PATH")" >> "$DIST_DIR/SHA256SUMS.txt")
cat "$DIST_DIR/SHA256SUMS.txt"
echo "Done: $DMG_PATH (also $STABLE_DMG and $DIST_DIR/SHA256SUMS.txt)"
