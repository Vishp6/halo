#!/usr/bin/env bash
# Builds "Vishy Island Pro.app" from the Swift package.
#   ./make_app.sh                    build ./Vishy Island Pro.app
#   ./make_app.sh --install          also copy it to /Applications (or $INSTALL_DIR)
#   ./make_app.sh --install --open   ...and launch it
set -euo pipefail
cd "$(dirname "$0")"

EXEC_NAME="VishyIslandPro"
BUNDLE="Vishy Island Pro.app"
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

echo "==> Ad-hoc signing..."
codesign --force --deep -s - "$BUNDLE"

TARGET="$PWD/$BUNDLE"
if [[ $INSTALL -eq 1 ]]; then
  INSTALL_DIR="${INSTALL_DIR:-/Applications}"
  echo "==> Installing to $INSTALL_DIR..."
  mkdir -p "$INSTALL_DIR"
  pkill -x "$EXEC_NAME" 2>/dev/null || true
  sleep 0.5
  rm -rf "$INSTALL_DIR/$BUNDLE"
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
