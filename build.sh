#!/bin/bash
# Builds "EZ Capture.app" in this folder.
#   ./build.sh            build for this Mac
#   ./build.sh universal  build one app that runs on both Intel and Apple Silicon Macs
set -euo pipefail
cd "$(dirname "$0")"

APP="EZ Capture.app"
BIN_NAME="EZCapture"

# 1. App icon (only when the source picture is newer than the .icns).
if [ ! -f Resources/AppIcon.icns ] || [ Resources/icon-source.webp -nt Resources/AppIcon.icns ]; then
  echo "Making the app icon…"
  swift scripts/make_icon.swift Resources/icon-source.webp .build/AppIcon.iconset
  iconutil -c icns .build/AppIcon.iconset -o Resources/AppIcon.icns
fi

# 2. Program.
if [ "${1:-}" = "universal" ]; then
  echo "Building for Intel and Apple Silicon…"
  swift build -c release --triple x86_64-apple-macosx15.0
  swift build -c release --triple arm64-apple-macosx15.0
  mkdir -p .build/universal
  lipo -create \
    .build/x86_64-apple-macosx/release/$BIN_NAME \
    .build/arm64-apple-macosx/release/$BIN_NAME \
    -output .build/universal/$BIN_NAME
  BIN=".build/universal/$BIN_NAME"
else
  echo "Building…"
  swift build -c release
  BIN="$(swift build -c release --show-bin-path)/$BIN_NAME"
fi

# 3. App bundle.
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$BIN_NAME"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# 4. Sign for this Mac (ad-hoc; no Apple developer account needed).
codesign --force --deep --sign - "$APP"
codesign --verify --strict "$APP"

echo "Done: $(pwd)/$APP"
lipo -archs "$APP/Contents/MacOS/$BIN_NAME"
