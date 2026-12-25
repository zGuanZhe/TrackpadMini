#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/build"
APP="$BUILD/TrackpadMini.app"
DEST="$HOME/Applications/TrackpadMini.app"

if [ -z "${SIGN_ID:-}" ] && [ -f "$ROOT/.sign-identity" ]; then
  SIGN_ID="$(tr -d '\r\n' < "$ROOT/.sign-identity")"
fi
SIGN_ID="${SIGN_ID:--}"

rm -rf "$BUILD"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O \
  -import-objc-header "$ROOT/Sources/CMultitouch.h" \
  -F /System/Library/PrivateFrameworks \
  -framework MultitouchSupport \
  -framework AppKit \
  -framework ApplicationServices \
  -framework CoreGraphics \
  -o "$APP/Contents/MacOS/TrackpadMini" \
  "$ROOT/Sources/main.swift"

cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
chmod 755 "$APP/Contents/MacOS/TrackpadMini"

if [ "$SIGN_ID" = "-" ]; then
  codesign --force --deep --sign - "$APP"
else
  codesign --force --deep --options runtime --sign "$SIGN_ID" "$APP"
fi
codesign --verify --deep --strict --verbose=2 "$APP"

mkdir -p "$HOME/Applications"
rm -rf "$DEST"
ditto "$APP" "$DEST"
codesign --verify --deep --strict "$DEST"

rm -rf "$BUILD"
echo "Built and installed: $DEST (sign: $SIGN_ID)"
