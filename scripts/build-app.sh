#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

BUILD_CONFIG="${BUILD_CONFIG:-release}"
BUILD_ARGS=(
  --disable-sandbox
  --configuration "$BUILD_CONFIG"
  --cache-path /tmp/swiftpm-cache
  --manifest-cache local
)

if [ -d /tmp/swift-module-cache ]; then
  export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-/tmp/swift-module-cache}"
  export TMPDIR="${TMPDIR:-/tmp}"
  BUILD_ARGS+=(
    -Xswiftc -module-cache-path -Xswiftc /tmp/swift-module-cache
    -Xcc -fmodules-cache-path=/tmp/swift-module-cache
  )
fi

# CommandLineTools 兼容：无完整 Xcode 时缺少 metal 编译器与 SwiftUIMacros 插件
if ! xcrun --find metal >/dev/null 2>&1; then
  if swift build --help 2>&1 | grep -q -- '--build-system'; then
    BUILD_ARGS+=(--build-system native)
  fi
fi

if [ -z "${SDKROOT:-}" ]; then
  DEV_DIR="$(xcode-select -p 2>/dev/null || true)"
  if [ "$DEV_DIR" = "/Library/Developer/CommandLineTools" ]; then
    DEFAULT_SDK_VER="$(xcrun --show-sdk-version 2>/dev/null || true)"
    case "$DEFAULT_SDK_VER" in
      27.*)
        if [ ! -e "$DEV_DIR/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib" ] \
          && [ -d "$DEV_DIR/SDKs/MacOSX26.sdk" ]; then
          export SDKROOT="$DEV_DIR/SDKs/MacOSX26.sdk"
          BUILD_ARGS+=(-Xswiftc -sdk -Xswiftc "$SDKROOT")
        fi
        ;;
    esac
  fi
fi

if [ "${UNIVERSAL:-0}" = "1" ]; then
  swift build "${BUILD_ARGS[@]}" --triple arm64-apple-macosx14.0
  swift build "${BUILD_ARGS[@]}" --triple x86_64-apple-macosx14.0
  mkdir -p "$ROOT_DIR/.build/universal"
  lipo -create \
    "$ROOT_DIR/.build/arm64-apple-macosx/$BUILD_CONFIG/MyAgy" \
    "$ROOT_DIR/.build/x86_64-apple-macosx/$BUILD_CONFIG/MyAgy" \
    -output "$ROOT_DIR/.build/universal/MyAgy"
  BIN_PATH="$ROOT_DIR/.build/universal/MyAgy"
  BUNDLE_SRC="$ROOT_DIR/.build/x86_64-apple-macosx/$BUILD_CONFIG/SwiftTerm_SwiftTerm.bundle"
else
  swift build "${BUILD_ARGS[@]}"
  BIN_PATH="$ROOT_DIR/.build/$BUILD_CONFIG/MyAgy"
  BUNDLE_SRC="$ROOT_DIR/.build/$BUILD_CONFIG/SwiftTerm_SwiftTerm.bundle"
fi
APP_DIR="$ROOT_DIR/dist/MyAgy.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$BIN_PATH" "$MACOS_DIR/MyAgy"
chmod +x "$MACOS_DIR/MyAgy"

if [ -d "$BUNDLE_SRC" ]; then
  cp -R "$BUNDLE_SRC" "$RESOURCES_DIR/SwiftTerm_SwiftTerm.bundle"
fi

if [ -f "$ROOT_DIR/Resources/AppIcon.icns" ]; then
  cp "$ROOT_DIR/Resources/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
fi

if [ -f "$ROOT_DIR/bin/agy-statusline" ]; then
  cp "$ROOT_DIR/bin/agy-statusline" "$RESOURCES_DIR/agy-statusline"
  chmod +x "$RESOURCES_DIR/agy-statusline"
fi

cat > "$CONTENTS_DIR/Info.plist" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>MyAgy</string>
    <key>CFBundleIdentifier</key>
    <string>com.myagy.terminal</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>MyAgy</string>
    <key>CFBundleDisplayName</key>
    <string>MyAgy</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.5.4</string>
    <key>CFBundleVersion</key>
    <string>24</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.developer-tools</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP_DIR"
touch "$APP_DIR"
echo "Built app bundle at: $APP_DIR"
