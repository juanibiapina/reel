#!/usr/bin/env bash
# Build Reel.app into build/. With --install, put it in ~/Applications and `reel` on the PATH,
# and restart it if it was open.
set -euo pipefail
cd "$(dirname "$0")"
app=build/Reel.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
blood build reel.main -o "$app/Contents/MacOS/reel" >/dev/null
cp mac/Info.plist "$app/Contents/Info.plist"

# The Keychain remembers which app may read the account by its signature, so sign with the
# certificate Juan's other apps use (dotfiles, nix/modules/install-signed-app.sh) when it's there.
# Without it, macOS asks again after every build.
keychain="$HOME/Library/Keychains/login.keychain-db"
identity=$({ security find-certificate -c "Pi Launcher" -Z "$keychain" 2>/dev/null || true; } |
  awk '/^SHA-1 hash:/ { print $3; exit }')
codesign --force --sign "${identity:--}" --identifier com.juanibiapina.reel "$app" 2>/dev/null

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
