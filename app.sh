#!/usr/bin/env bash
# Build Reel.app into build/.
set -euo pipefail
cd "$(dirname "$0")"
app=build/Reel.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
blood build reel.main -o "$app/Contents/MacOS/reel"
cp mac/Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app"
echo "$app"
