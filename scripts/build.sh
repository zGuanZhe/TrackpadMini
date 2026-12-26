#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/build"
APP="$BUILD/TrackpadMini.app"
DEST="$HOME/Applications/TrackpadMini.app"

INSTALL=1
UNIVERSAL=0
for arg in "$@"; do
  case "$arg" in
    --no-install) INSTALL=0 ;;
    --universal)  UNIVERSAL=1 ;;
    *)
      echo "Unknown option: $arg" >&2
      echo "Usage: $0 [--no-install] [--universal]" >&2
      exit 1
      ;;
  esac
done

if [ -z "${SIGN_ID:-}" ] && [ -f "$ROOT/.sign-identity" ]; then
  SIGN_ID="$(tr -d '\r\n' < "$ROOT/.sign-identity")"
fi
SIGN_ID="${SIGN_ID:--}"

SOURCES=(
  "$ROOT/Sources/Logger.swift"
  "$ROOT/Sources/GestureRecognizer.swift"
  "$ROOT/Sources/ScrollSuppressor.swift"
  "$ROOT/Sources/SwitcherHUD.swift"
  "$ROOT/Sources/ActionExecutor.swift"
  "$ROOT/Sources/MultitouchEngine.swift"
  "$ROOT/Sources/main.swift"
)

SDK_VER="$(xcrun --show-sdk-version)"
SDK_MAJOR="${SDK_VER%%.*}"
MIN_MACOS="14.0"

COMMON_FLAGS=(
  -O
  -import-objc-header "$ROOT/Sources/CMultitouch.h"
  -F /System/Library/PrivateFrameworks
  -framework MultitouchSupport
  -framework AppKit
  -framework ApplicationServices
  -framework CoreGraphics
  -framework UniformTypeIdentifiers
)
if [ "$SDK_MAJOR" -ge 26 ] 2>/dev/null; then
  COMMON_FLAGS+=(-D HAS_LIQUID_GLASS)
fi

rm -rf "$BUILD"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

if [ "$UNIVERSAL" -eq 1 ]; then
  swiftc "${COMMON_FLAGS[@]}" -target "arm64-apple-macos${MIN_MACOS}" -o "$BUILD/TrackpadMini-arm64" "${SOURCES[@]}"
  swiftc "${COMMON_FLAGS[@]}" -target "x86_64-apple-macos${MIN_MACOS}" -o "$BUILD/TrackpadMini-x86_64" "${SOURCES[@]}"
  lipo -create "$BUILD/TrackpadMini-arm64" "$BUILD/TrackpadMini-x86_64" -output "$APP/Contents/MacOS/TrackpadMini"
else
  HOST_ARCH="$(uname -m)"
  swiftc "${COMMON_FLAGS[@]}" -target "${HOST_ARCH}-apple-macos${MIN_MACOS}" -o "$APP/Contents/MacOS/TrackpadMini" "${SOURCES[@]}"
fi

cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
if [ -f "$ROOT/Resources/AppIcon.icns" ]; then
  cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi
chmod 755 "$APP/Contents/MacOS/TrackpadMini"

if [ "$SIGN_ID" = "-" ]; then
  codesign --force --deep --sign - "$APP"
else
  codesign --force --deep --options runtime --sign "$SIGN_ID" "$APP"
fi
codesign --verify --deep --strict --verbose=2 "$APP"

if [ "$INSTALL" -eq 1 ]; then
  mkdir -p "$HOME/Applications"
  rm -rf "$DEST"
  ditto "$APP" "$DEST"
  codesign --verify --deep --strict "$DEST"
  rm -rf "$BUILD"
  echo "Built and installed: $DEST (sign: $SIGN_ID)"
else
  echo "Built app bundle: $APP (sign: $SIGN_ID)"
fi
