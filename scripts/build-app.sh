#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="debug"
if [[ "${1:-}" == "--release" ]]; then
  CONFIG="release"
fi

# Release metadata (override from the environment, e.g. AIRCONTROL_VERSION=1.0.0 AIRCONTROL_BUILD=3).
BUNDLE_ID="${AIRCONTROL_BUNDLE_ID:-lol.tinychaos.aircontrol}"
VERSION="${AIRCONTROL_VERSION:-0.1.0}"
BUILD_NUMBER="${AIRCONTROL_BUILD:-1}"
ENTITLEMENTS="$ROOT_DIR/Config/AirControl.entitlements"
# Sparkle auto-updates: only enabled when both are provided (see scripts/release.sh).
APPCAST_URL="${AIRCONTROL_APPCAST_URL:-}"
SPARKLE_PUBLIC_KEY="${AIRCONTROL_SPARKLE_PUBLIC_KEY:-}"

# These values go into Info.plist: allow only plain, expected characters.
[[ "$BUNDLE_ID" =~ ^[A-Za-z0-9.-]+$ ]] || { echo "error: invalid AIRCONTROL_BUNDLE_ID" >&2; exit 1; }
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "error: AIRCONTROL_VERSION must look like 1.2.3" >&2; exit 1; }
[[ "$BUILD_NUMBER" =~ ^[0-9]+$ ]] || { echo "error: AIRCONTROL_BUILD must be a whole number" >&2; exit 1; }
if [[ -n "$APPCAST_URL" && ! "$APPCAST_URL" =~ ^https://[A-Za-z0-9./_-]+$ ]]; then
  echo "error: invalid AIRCONTROL_APPCAST_URL" >&2; exit 1
fi

echo "Building AirControlApp ($CONFIG)..."
if [[ "$CONFIG" == "release" ]]; then
  # Releases build only the exact dependency versions pinned in Package.resolved.
  swift build --package-path "$ROOT_DIR" -c "$CONFIG" --product AirControlApp --force-resolved-versions
else
  swift build --package-path "$ROOT_DIR" -c "$CONFIG" --product AirControlApp
fi

BIN_PATH="$ROOT_DIR/.build/$CONFIG/AirControlApp"
APP_DIR="$ROOT_DIR/build/AirControl.app"
STALE_APP_DIR="$ROOT_DIR/.build/AirControl.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

rm -rf "$APP_DIR" "$STALE_APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_PATH" "$MACOS_DIR/AirControl"
chmod +x "$MACOS_DIR/AirControl"
# SwiftPM adds @loader_path (Contents/MacOS) as the first library search path; Sparkle lives in
# Contents/Frameworks, so drop it and leave nothing else for dyld to search.
LOAD_COMMANDS="$(otool -l "$MACOS_DIR/AirControl")"
if grep -q "path @loader_path (offset" <<<"$LOAD_COMMANDS"; then
  install_name_tool -delete_rpath @loader_path "$MACOS_DIR/AirControl"
fi

# Embed Sparkle.framework (the binary looks for it via @executable_path/../Frameworks).
FRAMEWORKS_DIR="$CONTENTS_DIR/Frameworks"
SPARKLE_SRC="$ROOT_DIR/.build/$CONFIG/Sparkle.framework"
SPARKLE_FW="$FRAMEWORKS_DIR/Sparkle.framework"
if [[ -d "$SPARKLE_SRC" ]]; then
  mkdir -p "$FRAMEWORKS_DIR"
  ditto "$SPARKLE_SRC" "$SPARKLE_FW"
else
  echo "error: $SPARKLE_SRC not found (run swift package resolve)." >&2
  exit 1
fi

SPARKLE_PLIST=""
if [[ -z "$APPCAST_URL" && -n "$SPARKLE_PUBLIC_KEY" ]]; then
  echo "error: AIRCONTROL_SPARKLE_PUBLIC_KEY is set but AIRCONTROL_APPCAST_URL isn't." >&2
  exit 1
fi
if [[ -n "$APPCAST_URL" && -z "$SPARKLE_PUBLIC_KEY" ]]; then
  echo "warning: no AIRCONTROL_SPARKLE_PUBLIC_KEY: this build has no auto-updates." >&2
fi
if [[ -n "$APPCAST_URL" && -n "$SPARKLE_PUBLIC_KEY" ]]; then
  if [[ "$APPCAST_URL" != https://* ]]; then
    echo "error: AIRCONTROL_APPCAST_URL must be https:// (got $APPCAST_URL)" >&2
    exit 1
  fi
  if ! [[ "$SPARKLE_PUBLIC_KEY" =~ ^[A-Za-z0-9+/]{43}=$ ]]; then
    echo "error: AIRCONTROL_SPARKLE_PUBLIC_KEY must be the base64 public key printed by generate_keys (44 characters)." >&2
    exit 1
  fi
  # No SUEnableAutomaticChecks: Sparkle asks the user before it ever checks on its own.
  # System profiling stays off (only the app version is sent with an update check).
  SPARKLE_PLIST="    <key>SUFeedURL</key>
    <string>${APPCAST_URL}</string>
    <key>SUPublicEDKey</key>
    <string>${SPARKLE_PUBLIC_KEY}</string>
    <key>SUEnableSystemProfiling</key>
    <false/>
    <key>SUVerifyUpdateBeforeExtraction</key>
    <true/>
    <key>SURequireSignedFeed</key>
    <true/>"
fi

ICON_SRC="$ROOT_DIR/assets/icon.png"
if [[ -f "$ICON_SRC" ]]; then
  TMP_DIR="$(mktemp -d)"
  trap 'rm -rf "$TMP_DIR"' EXIT
  ICONSET_DIR="$TMP_DIR/AppIcon.iconset"
  mkdir -p "$ICONSET_DIR"

  sips -z 16 16     "$ICON_SRC" --out "$ICONSET_DIR/icon_16x16.png" >/dev/null
  sips -z 32 32     "$ICON_SRC" --out "$ICONSET_DIR/icon_16x16@2x.png" >/dev/null
  sips -z 32 32     "$ICON_SRC" --out "$ICONSET_DIR/icon_32x32.png" >/dev/null
  sips -z 64 64     "$ICON_SRC" --out "$ICONSET_DIR/icon_32x32@2x.png" >/dev/null
  sips -z 128 128   "$ICON_SRC" --out "$ICONSET_DIR/icon_128x128.png" >/dev/null
  sips -z 256 256   "$ICON_SRC" --out "$ICONSET_DIR/icon_128x128@2x.png" >/dev/null
  sips -z 256 256   "$ICON_SRC" --out "$ICONSET_DIR/icon_256x256.png" >/dev/null
  sips -z 512 512   "$ICON_SRC" --out "$ICONSET_DIR/icon_256x256@2x.png" >/dev/null
  sips -z 512 512   "$ICON_SRC" --out "$ICONSET_DIR/icon_512x512.png" >/dev/null
  sips -z 1024 1024 "$ICON_SRC" --out "$ICONSET_DIR/icon_512x512@2x.png" >/dev/null

  iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns"
fi

cat > "$CONTENTS_DIR/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>AirControl</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleDisplayName</key>
    <string>AirControl</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>AirControl</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.utilities</string>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © 2026 Jishan Shaikh. MIT License.</string>
    <key>LSMinimumSystemVersion</key>
    <string>26.0</string>
    <key>NSCameraUsageDescription</key>
    <string>AirControl uses your camera locally on-device to track hand gestures and steer the cursor.</string>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
${SPARKLE_PLIST}
</dict>
</plist>
PLIST

plutil -lint "$CONTENTS_DIR/Info.plist" >/dev/null

SIGN_IDENTITY="${AIRCONTROL_SIGN_IDENTITY:-}"

if [[ "$CONFIG" == "release" ]]; then
  # Keep full debug symbols for reading crash reports, then strip the shipped binary
  # (removes local paths and symbol tables) before signing.
  rm -rf "$ROOT_DIR/build/AirControl.dSYM"
  dsymutil "$MACOS_DIR/AirControl" -o "$ROOT_DIR/build/AirControl.dSYM"
  strip -S -x "$MACOS_DIR/AirControl"
  # Public builds: Developer ID + Hardened Runtime + secure timestamp + camera entitlement
  # (all required for notarization). Never fall back to a development or ad-hoc identity.
  if [[ -z "$SIGN_IDENTITY" ]]; then
    # The certificate's SHA-1 (unambiguous even if a renewed certificate shares the same name).
    SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk '/Developer ID Application/ {print $2; exit}' || true)"
  fi
  if [[ -z "$SIGN_IDENTITY" ]]; then
    echo "error: no 'Developer ID Application' signing identity found for a release build." >&2
    exit 1
  fi
  # Finder info / resource forks make codesign fail ("detritus not allowed").
  xattr -cr "$APP_DIR" 2>/dev/null || true
  # Sign inside-out (no --deep): Sparkle's helpers, then the framework, then the app.
  SPARKLE_B="$SPARKLE_FW/Versions/B"
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$SPARKLE_B/XPCServices/Installer.xpc"
  codesign --force --options runtime --timestamp --preserve-metadata=entitlements --sign "$SIGN_IDENTITY" "$SPARKLE_B/XPCServices/Downloader.xpc"
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$SPARKLE_B/Autoupdate"
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$SPARKLE_B/Updater.app"
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$SPARKLE_FW"
  codesign --force --options runtime --timestamp --entitlements "$ENTITLEMENTS" --sign "$SIGN_IDENTITY" "$APP_DIR"
  codesign --verify --deep --strict --verbose=2 "$APP_DIR"
else
  # Local development builds: keep the stable development identity so macOS permissions persist.
  if [[ -z "$SIGN_IDENTITY" ]]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development/ {print $2; exit}' || true)"
  fi
  if [[ -z "$SIGN_IDENTITY" ]]; then
    SIGN_IDENTITY="-"
  fi
  codesign --force --deep --sign "$SIGN_IDENTITY" "$SPARKLE_FW"
  codesign --force --sign "$SIGN_IDENTITY" "$APP_DIR"
fi
echo "Built and signed ($SIGN_IDENTITY): $APP_DIR"
