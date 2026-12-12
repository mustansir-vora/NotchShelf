#!/bin/bash
# Builds NotchShelf.app into ./build. Needs only the Xcode Command Line Tools.
#
#   ./scripts/build-app.sh            # build
#   ./scripts/build-app.sh --install  # build and copy to /Applications
#
# Set SIGN_IDENTITY to a code-signing identity name to sign with it instead of ad-hoc.
# Set BUILD_NUMBER to stamp it into the app's CFBundleVersion.
# (A stable identity keeps the Accessibility permission across rebuilds.)
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$(pwd)"
APP_NAME="NotchShelf"
BUILD_DIR="$ROOT/build"
APP="$BUILD_DIR/$APP_NAME.app"

echo "▸ Compiling Swift sources (release)…"
swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"

echo "▸ Assembling $APP_NAME.app…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
cp -R "$ROOT/Resources/MeetingIcons" "$APP/Contents/Resources/MeetingIcons"
if [ -n "${BUILD_NUMBER:-}" ]; then
    # Set by the CI workflow so each published build shows its own number in About.
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"
fi

echo "▸ Building media adapter…"
clang -dynamiclib -fobjc-arc -O2 -mmacosx-version-min=14.0 \
    -framework Foundation \
    "$ROOT/MediaAdapter/adapter.m" \
    -o "$APP/Contents/Resources/NotchShelfMediaAdapter.dylib"
cp "$ROOT/MediaAdapter/adapter.pl" "$APP/Contents/Resources/adapter.pl"

echo "▸ Drawing app icon…"
ICON_TMP="$(mktemp -d)"
swift "$ROOT/scripts/make-icon.swift" "$ICON_TMP/AppIcon.iconset" >/dev/null 2>&1 \
    && iconutil -c icns "$ICON_TMP/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns" \
    || echo "  (icon generation skipped)"
rm -rf "$ICON_TMP"

echo "▸ Signing…"
IDENTITY="${SIGN_IDENTITY:--}"
codesign --force --sign "$IDENTITY" "$APP/Contents/Resources/NotchShelfMediaAdapter.dylib"
if [ "$IDENTITY" = "-" ]; then
  # An ad-hoc signature's default requirement is the hash of this exact build, so macOS
  # would drop the Accessibility approval on every rebuild. Pin it to the bundle ID instead.
  # Trade-off: any other ad-hoc app claiming this bundle ID would match too. Sign with
  # SIGN_IDENTITY (a real certificate) to avoid that.
  BUNDLE_ID=$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" "$APP/Contents/Info.plist")
  codesign --force --sign - --requirements "=designated => identifier \"$BUNDLE_ID\"" "$APP"
else
  codesign --force --sign "$IDENTITY" "$APP"
fi

echo "✓ Built $APP"

if [[ "${1:-}" == "--install" ]]; then
    echo "▸ Installing to /Applications…"
    pkill -x "$APP_NAME" 2>/dev/null || true
    rm -rf "/Applications/$APP_NAME.app"
    cp -R "$APP" "/Applications/$APP_NAME.app"
    echo "✓ Installed /Applications/$APP_NAME.app"
fi
