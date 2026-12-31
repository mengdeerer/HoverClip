#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${1:-0.2.0}"
ARCH="$(uname -m)"
APP_NAME="HoverClip"
DIST_DIR="$ROOT_DIR/build/release-v${VERSION}"
DMG_NAME="${APP_NAME}-${VERSION}-${ARCH}.dmg"
ZIP_NAME="${APP_NAME}-${VERSION}-${ARCH}.zip"

echo "[1/4] Running compatibility & security verification..."
cd "$ROOT_DIR"
swift run HoverClipVerify

echo "[2/4] Building signed ${APP_NAME}.app..."
SIGN_IDENTITY="${SIGN_IDENTITY:--}" ./scripts/build_app.sh

APP_BUNDLE="$ROOT_DIR/build/${APP_NAME}.app"
rm -rf "$DIST_DIR"
mkdir -p "$DIST_DIR"

echo "[3/4] Creating ${ZIP_NAME} and ${DMG_NAME}..."
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$DIST_DIR/$ZIP_NAME"

STAGING_DIR="$(mktemp -d /tmp/hoverclip-dmg.XXXXXX)"
trap 'rm -rf "$STAGING_DIR"' EXIT
cp -R "$APP_BUNDLE" "$STAGING_DIR/${APP_NAME}.app"
ln -s /Applications "$STAGING_DIR/Applications"

hdiutil create \
  -volname "$APP_NAME" \
  -srcfolder "$STAGING_DIR" \
  -ov \
  -format UDZO \
  "$DIST_DIR/$DMG_NAME"

echo "[4/4] Generating SHA256SUMS.txt..."
(
  cd "$DIST_DIR"
  shasum -a 256 "$DMG_NAME" "$ZIP_NAME" > SHA256SUMS.txt
)

echo "Release artifacts ready in: $DIST_DIR"
ls -lh "$DIST_DIR"
cat "$DIST_DIR/SHA256SUMS.txt"
