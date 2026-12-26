#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${1:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT/Resources/Info.plist")}"
OUT_DIR="$ROOT/build/release"
ZIP_NAME="TrackpadMini-v${VERSION}-macos-universal.zip"

"$ROOT/scripts/test.sh"
SIGN_ID="-" "$ROOT/scripts/build.sh" --no-install --universal

mkdir -p "$OUT_DIR"
rm -f "$OUT_DIR/$ZIP_NAME" "$OUT_DIR/$ZIP_NAME.sha256"
ditto -c -k --sequesterRsrc --keepParent "$ROOT/build/TrackpadMini.app" "$OUT_DIR/$ZIP_NAME"
(cd "$OUT_DIR" && shasum -a 256 "$ZIP_NAME" > "$ZIP_NAME.sha256")

echo "Release archive ready:"
echo "  $OUT_DIR/$ZIP_NAME"
cat "$OUT_DIR/$ZIP_NAME.sha256"
