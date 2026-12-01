#!/bin/sh
# Usage: ./build.sh           -> builds build/NoMusic.app
#        ./build.sh install   -> builds, copies to /Applications, and launches it
set -e
cd "$(dirname "$0")"
APP=build/NoMusic.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/Info.plist"
swiftc -O -target arm64-apple-macos14 -o build/NoMusic-arm64 Sources/main.swift
swiftc -O -target x86_64-apple-macos14 -o build/NoMusic-x86_64 Sources/main.swift
lipo -create build/NoMusic-arm64 build/NoMusic-x86_64 -output "$APP/Contents/MacOS/NoMusic"
rm build/NoMusic-arm64 build/NoMusic-x86_64
codesign --force --sign - "$APP"
echo "Built $APP"

if [ "$1" = "install" ]; then
    pkill -x NoMusic 2>/dev/null || true
    rm -rf /Applications/NoMusic.app
    cp -R "$APP" /Applications/
    open /Applications/NoMusic.app
    echo "Installed and launched /Applications/NoMusic.app"
fi
