#!/bin/zsh
# Builds GloomyBoy.app (release, universal: Apple silicon and Intel) in the project root.
set -euo pipefail
cd "$(dirname "$0")/.."

ARCHS=(--arch arm64 --arch x86_64)
swift build -c release $ARCHS --product GloomyBoy
BIN="$(swift build -c release $ARCHS --show-bin-path)/GloomyBoy"

APP="GloomyBoy.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/GloomyBoy"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# App icon, drawn by the app itself with Core Graphics.
ICONSET="$(mktemp -d)/AppIcon.iconset"
"$APP/Contents/MacOS/GloomyBoy" --make-iconset "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$(dirname "$ICONSET")"

codesign --force --sign - "$APP" >/dev/null
echo "Built $(pwd)/$APP"
