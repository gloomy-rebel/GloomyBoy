#!/bin/zsh
# Builds SwiftAdvance.app (release) in the project root.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product SwiftAdvance
BIN="$(swift build -c release --show-bin-path)/SwiftAdvance"

APP="SwiftAdvance.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/SwiftAdvance"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# App icon, drawn by the app itself with Core Graphics.
ICONSET="$(mktemp -d)/AppIcon.iconset"
"$APP/Contents/MacOS/SwiftAdvance" --make-iconset "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$(dirname "$ICONSET")"

codesign --force --sign - "$APP" >/dev/null
echo "Built $(pwd)/$APP"
