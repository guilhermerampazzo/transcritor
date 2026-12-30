#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")"
APP="build/Transcritor.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 \
  -framework AppKit -framework ApplicationServices -framework CryptoKit -lsqlite3 \
  Sources/Transcritor/*.swift -o "$APP/Contents/MacOS/Transcritor"
cp Packaging/Info.plist "$APP/Contents/Info.plist"
cp Packaging/Resources/AppIcon.icns Packaging/Resources/StatusIcon.png Packaging/Resources/StatusIcon@2x.png "$APP/Contents/Resources/"
codesign --force --sign - --timestamp=none "$APP" >/dev/null 2>&1 || codesign --force --sign - "$APP"
echo "OK: $APP"
