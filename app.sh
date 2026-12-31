#!/usr/bin/env bash
# Build Reel.app into build/. With --install, put it in ~/Applications and `reel` on the PATH,
# and restart it if it was open. With --test, start a silent copy beside it, with data of its own in
# build/test. It never goes full screen, as that would cover the display.
# HOME=build/test build/ReelTest.app/Contents/MacOS/reel COMMAND controls that one.
set -euo pipefail
cd "$(dirname "$0")"
app=build/Reel.app
id=com.juanibiapina.reel
if [ "${1:-}" = --test ]; then
  app=build/ReelTest.app
  id=com.juanibiapina.reeltest
fi
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
blood build reel.main -o "$app/Contents/MacOS/reel" >/dev/null
cp mac/Info.plist "$app/Contents/Info.plist"
# The network that hears the piano is made once, which takes a minute and a download of 172 MB.
[ -d build/Piano.mlpackage ] || uv run -q mac/piano.py build/Piano.mlpackage
cp -R phone mac/Reel.icns perspectives.md perspectives.ts build/Piano.mlpackage "$app/Contents/Resources/"
rm "$app/Contents/Resources/phone/practice.test.js"
plutil -replace CFBundleIdentifier -string "$id" "$app/Contents/Info.plist"

# macOS ties permissions to a signature, so sign with the certificate Juan's other apps use
# (dotfiles, nix/modules/install-signed-app.sh) when it is there.
keychain="$HOME/Library/Keychains/login.keychain-db"
identity=$({ security find-certificate -c "Pi Launcher" -Z "$keychain" 2>/dev/null || true; } |
  awk '/^SHA-1 hash:/ { print $3; exit }')
codesign --force --sign "${identity:--}" --identifier "$id" "$app" 2>/dev/null

if [ "${1:-}" = --test ]; then
  data="$PWD/build/test"
  mkdir -p "$data/Library/Caches" "$data/Library/Application Support/reel"
  HOME="$data" "$app/Contents/MacOS/reel" quit 2>/dev/null || true
  open -g -j -n --env HOME="$data" --env XDG_CONFIG_HOME="$data/.config" --env REEL_SILENT=1 --env REEL_PHONE_PORT=47322 "$app"
  echo "$app"
  exit
fi

if [ "${1:-}" != --install ]; then
  echo "$app"
  exit
fi

installed="$HOME/Applications/Reel.app"
cli="$HOME/.local/bin/reel"
was_open=false
if pgrep -xq reel; then
  was_open=true
  "$app/Contents/MacOS/reel" quit || true
  for _ in {1..30}; do pgrep -xq reel || break; sleep 0.1; done
  pkill -x reel || true
fi
mkdir -p "$HOME/Applications" "$(dirname "$cli")"
rm -rf "$installed"
cp -R "$app" "$installed"
ln -sf "$installed/Contents/MacOS/reel" "$cli"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$installed"
if $was_open; then open -g "$installed"; fi
echo "$installed"
