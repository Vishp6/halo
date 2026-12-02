#!/usr/bin/env bash
# Builds "Halo.app" from the Swift package.
#   ./make_app.sh                    build ./Halo.app
#   ./make_app.sh --install          also copy it to /Applications (or $INSTALL_DIR)
#   ./make_app.sh --install --open   ...and launch it
set -euo pipefail
cd "$(dirname "$0")"

EXEC_NAME="Halo"
BUNDLE="Halo.app"
INSTALL=0
OPEN=0
for arg in "$@"; do
  case "$arg" in
    --install) INSTALL=1 ;;
    --open) OPEN=1 ;;
    *) echo "Unknown option: $arg" >&2; exit 1 ;;
  esac
done

if ! command -v swift >/dev/null 2>&1; then
  echo "swift not found. Install the Command Line Tools first: xcode-select --install" >&2
  exit 1
fi

echo "==> Building (release)..."
swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"

echo "==> Assembling $BUNDLE..."
rm -rf "$BUNDLE"
mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources"
cp "$BIN_DIR/$EXEC_NAME" "$BUNDLE/Contents/MacOS/$EXEC_NAME"
cp Resources/Info.plist "$BUNDLE/Contents/Info.plist"
printf 'APPL????' > "$BUNDLE/Contents/PkgInfo"

# App icon: rebuild AppIcon.icns from the iconset when the iconset is newer.
if [[ -d Resources/AppIcon.iconset ]] && command -v iconutil >/dev/null 2>&1; then
  if [[ ! -f Resources/AppIcon.icns || Resources/AppIcon.iconset -nt Resources/AppIcon.icns ]]; then
    echo "==> Building AppIcon.icns..."
    iconutil -c icns Resources/AppIcon.iconset -o Resources/AppIcon.icns
  fi
fi
if [[ -f Resources/AppIcon.icns ]]; then
  cp Resources/AppIcon.icns "$BUNDLE/Contents/Resources/AppIcon.icns"
fi

# A stable self-signed identity (kept outside the repo) keeps macOS
# permissions (Accessibility, Full Disk Access, Automation) across rebuilds;
# ad-hoc signatures change every build. Set SIGN_KEYCHAIN/SIGN_ID to override.
SIGN_DIR="$HOME/Library/Application Support/Halo-signing"
SIGN_KEYCHAIN="${SIGN_KEYCHAIN:-$SIGN_DIR/halo-signing.keychain-db}"
SIGN_ID="${SIGN_ID:-Halo Local Signing}"
if [[ -f "$SIGN_KEYCHAIN" && -f "$SIGN_DIR/pass" ]] \
   && security unlock-keychain -p "$(cat "$SIGN_DIR/pass")" "$SIGN_KEYCHAIN" 2>/dev/null \
   && codesign --force --deep --keychain "$SIGN_KEYCHAIN" -s "$SIGN_ID" "$BUNDLE" 2>/dev/null; then
  echo "==> Signed with stable local identity ($SIGN_ID)"
else
  echo "==> Ad-hoc signing (permissions reset on every rebuild)..."
  codesign --force --deep -s - "$BUNDLE"
fi

TARGET="$PWD/$BUNDLE"
if [[ $INSTALL -eq 1 ]]; then
  INSTALL_DIR="${INSTALL_DIR:-/Applications}"
  echo "==> Installing to $INSTALL_DIR..."
  mkdir -p "$INSTALL_DIR"
  pkill -x "$EXEC_NAME" 2>/dev/null || true
  pkill -x VishyIslandPro 2>/dev/null || true
  sleep 0.5
  rm -rf "$INSTALL_DIR/$BUNDLE"
  # Pre-rename app, so a local install doesn't leave two copies.
  rm -rf "$INSTALL_DIR/Vishy Island Pro.app"
  cp -R "$BUNDLE" "$INSTALL_DIR/"
  TARGET="$INSTALL_DIR/$BUNDLE"
  # Nudge Finder/Dock to pick up a changed icon.
  touch "$TARGET"
fi

echo "Done: $TARGET"
if [[ $OPEN -eq 1 ]]; then
  open "$TARGET"
else
  echo "Run it with: open \"$TARGET\""
fi
