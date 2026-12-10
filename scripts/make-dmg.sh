#!/bin/bash
# Packages build/NotchShelf.app into build/NotchShelf.dmg: a disk image with the app and a
# shortcut to Applications, so installing is a drag and drop. Run ./scripts/build-app.sh first.
set -euo pipefail

cd "$(dirname "$0")/.."
APP="build/NotchShelf.app"
DMG="build/NotchShelf.dmg"

if [ ! -d "$APP" ]; then
    echo "No $APP yet. Run ./scripts/build-app.sh first." >&2
    exit 1
fi

STAGE="$(mktemp -d)"
# Keep the script's exit status: bash 3.2 would otherwise report the trap's success.
trap 'status=$?; rm -rf "$STAGE"; exit $status' EXIT
ditto "$APP" "$STAGE/NotchShelf.app"
ln -s /Applications "$STAGE/Applications"

echo "▸ Creating ${DMG}…"
rm -f "$DMG"
# hdiutil occasionally fails with "Resource busy" on CI machines; a retry clears it.
for attempt in 1 2 3; do
    if hdiutil create -volname "NotchShelf" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null; then
        break
    fi
    if [ "$attempt" = 3 ]; then
        echo "hdiutil failed three times" >&2
        exit 1
    fi
    sleep 5
done

test -s "$DMG"
echo "✓ Built ${DMG} ($(du -h "$DMG" | cut -f1 | tr -d ' '))"
