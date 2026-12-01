#!/usr/bin/env bash
# Builds everything for a release into ../release-<version>/:
#   VishyIslandPro.dmg, Update Vishy Island Pro.pkg, update.json (feed for
#   the built-in updater: version, build, DMG URL, size, SHA-256).
# Upload all three to a GitHub release tagged v<version> (and commit
# update.json to main as the fallback feed).
set -euo pipefail
cd "$(dirname "$0")"
./make_dmg.sh
./make_pkg.sh
PLIST="Vishy Island Pro.app/Contents/Info.plist"
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$PLIST")
BUILD=$(/usr/libexec/PlistBuddy -c "Print CFBundleVersion" "$PLIST")
REPO=$(sed -n 's/.*static let githubRepo = "\(.*\)".*/\1/p' Sources/VishyIslandPro/Updater.swift)
OUT="${OUT:-../release-$VERSION}"
mkdir -p "$OUT"
mv -f VishyIslandPro.dmg "$OUT/"
mv -f "Update Vishy Island Pro.pkg" "$OUT/"
SIZE=$(stat -f %z "$OUT/VishyIslandPro.dmg")
SHA=$(shasum -a 256 "$OUT/VishyIslandPro.dmg" | cut -d' ' -f1)
URL="${DMG_URL:-https://github.com/$REPO/releases/download/v$VERSION/VishyIslandPro.dmg}"
NOTES="${NOTES:-Vishy Island Pro $VERSION}"
cat > "$OUT/update.json" <<JSON
{
  "version": "$VERSION",
  "build": $BUILD,
  "url": "$URL",
  "size": $SIZE,
  "sha256": "$SHA",
  "notes": "$NOTES"
}
JSON
cp "$OUT/update.json" update.json
echo "Release $VERSION ($BUILD) in $OUT"
ls -l "$OUT"
