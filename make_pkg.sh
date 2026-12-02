#!/usr/bin/env bash
# Builds "Update Halo.pkg": installs the app into /Applications
# (replacing any older copy, and removing a leftover "Vishy Island Pro.app"),
# quitting the running app first and relaunching it afterwards. For people
# on a version without the built-in updater. Expects the app to be built
# already (./make_app.sh or ./make_dmg.sh).
set -euo pipefail
cd "$(dirname "$0")"
BUNDLE="Halo.app"
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$BUNDLE/Contents/Info.plist")
PKG="Update Halo.pkg"
ROOT="$(mktemp -d)"
ditto "$BUNDLE" "$ROOT/$BUNDLE"
xattr -cr "$ROOT/$BUNDLE"
COMP="$(mktemp -u).plist"
pkgbuild --analyze --root "$ROOT" "$COMP" >/dev/null
# Always install to /Applications: don't "relocate" onto another copy of the
# app that macOS finds elsewhere (e.g. a build folder).
/usr/libexec/PlistBuddy -c "Delete :0:BundleIsRelocatable" "$COMP" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :0:BundleIsRelocatable bool false" "$COMP"
rm -f "$PKG"
pkgbuild --root "$ROOT" --component-plist "$COMP" --scripts pkg-scripts \
  --identifier com.halo.app.pkg --version "$VERSION" \
  --install-location /Applications "$PKG" >/dev/null
rm -rf "$ROOT" "$COMP"
echo "Done: $PWD/$PKG"
