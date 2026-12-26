#!/bin/sh
# Builds the app, installs it in your personal Applications folder and reopens it.
set -e
APP=ReleaseWatch
DEST="${INSTALL_DIR:-$HOME/Applications}"
cd "$(dirname "$0")"
xcodebuild -quiet -project "App/$APP.xcodeproj" -scheme "$APP" \
    -destination "platform=macOS,arch=$(uname -m)" \
    -configuration Release -derivedDataPath DerivedData build
# Wait for the old copy to exit: opening the new one too early fails with error -600.
pkill -x "$APP" || true
tries=0
while pgrep -x "$APP" >/dev/null && [ $tries -lt 50 ]; do sleep 0.2; tries=$((tries + 1)); done
mkdir -p "$DEST"
rm -rf "${DEST:?}/${APP:?}.app"
# Moved, not copied, so Spotlight can't open a leftover copy instead.
mv "DerivedData/Build/Products/Release/$APP.app" "$DEST/$APP.app"
open "$DEST/$APP.app"
echo "Installed and opened $DEST/$APP.app"
