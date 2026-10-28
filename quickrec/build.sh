#!/bin/bash
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
APP="$HOME/Applications/QuickRec.app"

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$DIR/Info.plist" "$APP/Contents/Info.plist"

swiftc -O "$DIR/main.swift" -o "$APP/Contents/MacOS/QuickRec" \
    -framework Cocoa -framework Carbon -framework CoreAudio -framework AudioToolbox -framework AVFoundation

# Ad-hoc sign so macOS gives it a stable identity for the mic-permission grant.
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true

echo "Built $APP"
