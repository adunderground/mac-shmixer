#!/bin/sh
# Builds mac-shmixer, installs it in /Applications and opens it.
set -e
cd "$(dirname "$0")"
swift build -c release
app=build/mac-shmixer.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/MacShmixer" "$app/Contents/MacOS/"
cp Packaging/Info.plist "$app/Contents/"
cp Packaging/AppIcon.icns "$app/Contents/Resources/"
codesign --force --sign - "$app"
pkill -x MacShmixer && sleep 1 || true
rm -rf /Applications/mac-shmixer.app
cp -R "$app" /Applications/
open /Applications/mac-shmixer.app --args "$@"
