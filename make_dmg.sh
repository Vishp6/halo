#!/usr/bin/env bash
# Builds the app and packs it into VishyIslandPro.dmg (volume "Vishy Island Pro")
# with an Applications shortcut and the app icon as the volume icon.
set -euo pipefail
cd "$(dirname "$0")"
BUNDLE="Vishy Island Pro.app"
VOLNAME="Vishy Island Pro"
DMG="VishyIslandPro.dmg"
./make_app.sh

STAGE="$(mktemp -d)"
RW="$(mktemp -u).dmg"
cp -R "$BUNDLE" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
# First-launch note (right-click > Open, then Grant all) shown in the window.
if [[ -f Resources/DMG-README.txt ]]; then
  cp Resources/DMG-README.txt "$STAGE/READ ME FIRST.txt"
fi
if [[ -f Resources/AppIcon.icns ]]; then
  cp Resources/AppIcon.icns "$STAGE/.VolumeIcon.icns"
fi

hdiutil create -volname "$VOLNAME" -srcfolder "$STAGE" -ov -format UDRW "$RW" >/dev/null
rm -rf "$STAGE"

# Mark the volume as having a custom icon (needs SetFile from the
# Command Line Tools; skipped if it's missing).
if [[ -f Resources/AppIcon.icns ]] && command -v SetFile >/dev/null 2>&1; then
  MOUNT="$(mktemp -d)"
  hdiutil attach "$RW" -nobrowse -noautoopen -mountpoint "$MOUNT" >/dev/null
  SetFile -a C "$MOUNT"
  SetFile -a V "$MOUNT/.VolumeIcon.icns"
  hdiutil detach "$MOUNT" -quiet
  rmdir "$MOUNT" 2>/dev/null || true
fi

rm -f "$DMG"
hdiutil convert "$RW" -format UDZO -imagekey zlib-level=9 -o "$DMG" >/dev/null
rm -f "$RW"
echo "Done: $PWD/$DMG"
