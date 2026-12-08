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

# Point the post-recording "add to knowledge base" offer at this repo, unless set already.
DOMAIN=io.github.nataliapipas.quickrec
if ! defaults read "$DOMAIN" knowledgeDir >/dev/null 2>&1; then
    defaults write "$DOMAIN" knowledgeDir "$(dirname "$DIR")"
    echo "knowledgeDir -> $(dirname "$DIR")"
fi

echo "Built $APP"
