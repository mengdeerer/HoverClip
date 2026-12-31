#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="HoverClip"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/${APP_NAME}.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RESOURCES_DIR="$CONTENTS/Resources"
LICENSES_DIR="$RESOURCES_DIR/Licenses"

echo "[1/5] Building ${APP_NAME} (release)..."
cd "$ROOT_DIR"
swift build -c release

BUILD_BIN_DIR="$(swift build -c release --show-bin-path)"
BIN_PATH="$BUILD_BIN_DIR/${APP_NAME}"
if [[ ! -f "$BIN_PATH" ]]; then
  echo "Error: binary not found at $BIN_PATH"
  exit 1
fi

echo "[2/5] Assembling ${APP_BUNDLE}..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR" "$LICENSES_DIR"
cp "$BIN_PATH" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"

if [[ -f "$ROOT_DIR/Assets/AppIcon.icns" ]]; then
  cp "$ROOT_DIR/Assets/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
fi

# Copy SwiftPM resource bundles (resolved via SwiftPMResourceBundleShim on clean machines)
for bundle in "$BUILD_BIN_DIR"/*.bundle(N); do
  cp -R "$bundle" "$RESOURCES_DIR/"
done

echo "[3/5] Bundling license & third-party attribution notices..."
cp "$ROOT_DIR/LICENSE" "$LICENSES_DIR/HoverClip-LICENSE.txt"
[[ -f "$ROOT_DIR/.build/checkouts/KeyboardShortcuts/license" ]] && cp "$ROOT_DIR/.build/checkouts/KeyboardShortcuts/license" "$LICENSES_DIR/KeyboardShortcuts-LICENSE.txt"
[[ -f "$ROOT_DIR/.build/checkouts/Settings/license" ]] && cp "$ROOT_DIR/.build/checkouts/Settings/license" "$LICENSES_DIR/Settings-LICENSE.txt"
[[ -f "$ROOT_DIR/.build/checkouts/Yams/LICENSE" ]] && cp "$ROOT_DIR/.build/checkouts/Yams/LICENSE" "$LICENSES_DIR/Yams-LICENSE.txt"

cat > "$CONTENTS/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>HoverClip</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.hoverclip.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>HoverClip</string>
    <key>CFBundleDisplayName</key>
    <string>HoverClip</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.2.2</string>
    <key>CFBundleVersion</key>
    <string>4</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAppleEventsUsageDescription</key>
    <string>HoverClip 需要发送 Apple Events 以运行用户安装的 AppleScript 扩展。</string>
</dict>
</plist>
EOF

echo "[4/5] Selecting code signing identity..."
if [[ -z "${SIGN_IDENTITY:-}" ]]; then
  if security find-identity -v -p codesigning 2>/dev/null | grep -q '"HoverClip Local Dev"'; then
    SIGN_IDENTITY="HoverClip Local Dev"
  else
    SIGN_IDENTITY="-"
  fi
fi

echo "Signing inner-to-outer with identity: ${SIGN_IDENTITY}"
for bundle in "$RESOURCES_DIR"/*.bundle(N); do
  codesign --force --sign "$SIGN_IDENTITY" "$bundle"
done
codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

echo "[5/5] Done: ${APP_BUNDLE}"

if [[ "${1:-}" == "--install" ]]; then
  echo "Installing to /Applications/${APP_NAME}.app..."
  pkill -x "$APP_NAME" 2>/dev/null || true
  rm -rf "/Applications/${APP_NAME}.app"
  cp -R "$APP_BUNDLE" "/Applications/${APP_NAME}.app"
  echo "Installed: /Applications/${APP_NAME}.app"
fi
