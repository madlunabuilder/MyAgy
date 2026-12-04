#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

APP_DIR="$ROOT_DIR/dist/MyAgy.app"
PLIST="$APP_DIR/Contents/Info.plist"
if [ ! -f "$PLIST" ]; then
  echo "Error: $APP_DIR not found. Run ./scripts/build-app.sh first." >&2
  exit 1
fi

VER="$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$PLIST")"
ARCHS="$(lipo -archs "$APP_DIR/Contents/MacOS/MyAgy")"
case "$ARCHS" in
  x86_64) ARCH_SUFFIX="-intel" ;;
  arm64) ARCH_SUFFIX="-apple-silicon" ;;
  *) ARCH_SUFFIX="" ;;
esac
DMG_PATH="$ROOT_DIR/dist/MyAgy-${VER}${ARCH_SUFFIX}.dmg"
STAGING_DIR="/tmp/myagy-dmg-staging"

cleanup() {
  rm -rf "$STAGING_DIR"
}
trap cleanup EXIT

rm -rf "$STAGING_DIR"
mkdir -p "$STAGING_DIR"
cp -R "$APP_DIR" "$STAGING_DIR/MyAgy.app"
ln -s /Applications "$STAGING_DIR/Applications"

hdiutil create \
  -volname "MyAgy" \
  -srcfolder "$STAGING_DIR" \
  -ov \
  -format UDZO \
  "$DMG_PATH"

echo "Created DMG at: $DMG_PATH"
