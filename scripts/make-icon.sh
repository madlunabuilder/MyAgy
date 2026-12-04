#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-/tmp/swift-module-cache}"
export TMPDIR="${TMPDIR:-/tmp}"
mkdir -p "$CLANG_MODULE_CACHE_PATH"

ICON_BIN="/tmp/myagy-make-icon"
ICONSET_DIR="/tmp/MyAgy.iconset"
cleanup() {
  rm -rf "$ICON_BIN" "$ICONSET_DIR"
}
trap cleanup EXIT

swiftc \
  -sdk /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk \
  -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
  -Xcc -fmodules-cache-path="$CLANG_MODULE_CACHE_PATH" \
  "$ROOT_DIR/scripts/make-icon.swift" \
  -o "$ICON_BIN"

mkdir -p "$ROOT_DIR/Resources"
SRC_PNG="$ROOT_DIR/Resources/AppIcon-1024.png"
"$ICON_BIN" "$SRC_PNG"

rm -rf "$ICONSET_DIR"
mkdir -p "$ICONSET_DIR"

sips -z 16 16     "$SRC_PNG" --out "$ICONSET_DIR/icon_16x16.png"      >/dev/null
sips -z 32 32     "$SRC_PNG" --out "$ICONSET_DIR/icon_16x16@2x.png"   >/dev/null
sips -z 32 32     "$SRC_PNG" --out "$ICONSET_DIR/icon_32x32.png"      >/dev/null
sips -z 64 64     "$SRC_PNG" --out "$ICONSET_DIR/icon_32x32@2x.png"   >/dev/null
sips -z 128 128   "$SRC_PNG" --out "$ICONSET_DIR/icon_128x128.png"    >/dev/null
sips -z 256 256   "$SRC_PNG" --out "$ICONSET_DIR/icon_128x128@2x.png" >/dev/null
sips -z 256 256   "$SRC_PNG" --out "$ICONSET_DIR/icon_256x256.png"    >/dev/null
sips -z 512 512   "$SRC_PNG" --out "$ICONSET_DIR/icon_256x256@2x.png" >/dev/null
sips -z 512 512   "$SRC_PNG" --out "$ICONSET_DIR/icon_512x512.png"    >/dev/null
sips -z 1024 1024 "$SRC_PNG" --out "$ICONSET_DIR/icon_512x512@2x.png" >/dev/null

iconutil -c icns "$ICONSET_DIR" -o "$ROOT_DIR/Resources/AppIcon.icns"
echo "Generated icon at: $ROOT_DIR/Resources/AppIcon.icns"
