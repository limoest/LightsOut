#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="关灯.app"
BUILD_DIR="$ROOT_DIR/.build/release"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME"
ICONSET_DIR="$ROOT_DIR/.build/AppIcon.iconset"
ICON_PNG="$ROOT_DIR/.build/AppIcon-1024.png"

cd "$ROOT_DIR"

export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk"

echo "==> Building LightsOut (release with MacOSX26.sdk)..."
swift build -c release

echo "==> Generating app icon..."
rm -rf "$ICONSET_DIR"
mkdir -p "$ICONSET_DIR" "$DIST_DIR"
swift "$ROOT_DIR/scripts/generate_icon.swift" "$ICON_PNG"

for sz in 16 32 128 256 512; do
    sips -z "$sz" "$sz" "$ICON_PNG" --out "$ICONSET_DIR/icon_${sz}x${sz}.png" >/dev/null
    sz2=$((sz * 2))
    sips -z "$sz2" "$sz2" "$ICON_PNG" --out "$ICONSET_DIR/icon_${sz}x${sz}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET_DIR" -o "$ROOT_DIR/.build/AppIcon.icns"

echo "==> Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$BUILD_DIR/LightsOut" "$APP_BUNDLE/Contents/MacOS/LightsOut"
cp "$ROOT_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
cp "$ROOT_DIR/.build/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
chmod +x "$APP_BUNDLE/Contents/MacOS/LightsOut"

echo "==> Signing ad-hoc..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo "==> Done: $APP_BUNDLE"
