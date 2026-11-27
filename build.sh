#!/bin/bash
# Builds build/OptionTab.app for Intel (x86_64). Needs Xcode or the Command Line Tools (xcode-select --install).
set -euo pipefail
cd "$(dirname "$0")"

APP="build/OptionTab.app"
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -swift-version 5 -target x86_64-apple-macos26.0 Sources/*.swift -o "$APP/Contents/MacOS/OptionTab"

cp Info.plist "$APP/Contents/Info.plist"
iconutil -c icns Resources/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - --identifier com.local.optiontab "$APP"

echo "Built $APP"
echo "Run:  open $APP"
