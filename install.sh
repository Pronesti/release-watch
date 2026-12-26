#!/bin/sh
# Builds the app, installs it in your personal Applications folder and reopens it.
set -e
APP=ReleaseWatch
DEST="${INSTALL_DIR:-$HOME/Applications}"
cd "$(dirname "$0")"
xcodebuild -quiet -project "App/$APP.xcodeproj" -scheme "$APP" \
    -destination "platform=macOS,arch=$(uname -m)" \
    -configuration Release -derivedDataPath DerivedData build
# Wait for the old copy to exit.
pkill -x "$APP" || true
tries=0
while pgrep -x "$APP" >/dev/null && [ $tries -lt 50 ]; do sleep 0.2; tries=$((tries + 1)); done
mkdir -p "$DEST"
rm -rf "${DEST:?}/${APP:?}.app"
# Moved, not copied, so Spotlight can't open a leftover copy instead.
mv "DerivedData/Build/Products/Release/$APP.app" "$DEST/$APP.app"
# macOS can take a moment longer to notice that the old copy is gone, and until then this fails with error -600.
tries=0
until open "$DEST/$APP.app" 2>/dev/null; do
    tries=$((tries + 1))
    if [ $tries -ge 20 ]; then echo "Installed $DEST/$APP.app, but it couldn't be opened. Open it yourself." >&2; exit 1; fi
    sleep 0.5
done
echo "Installed and opened $DEST/$APP.app"
