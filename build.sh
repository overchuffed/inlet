#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release --arch arm64
BIN="$(swift build -c release --arch arm64 --show-bin-path)/Inlet"

APP="build/Inlet.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Inlet"
cp Resources/Info.plist "$APP/Contents/Info.plist"
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
clang -dynamiclib -fobjc-arc -O2 -arch arm64 -framework Foundation -framework AppKit -o "$APP/Contents/Resources/MediaRemoteBridge.dylib" Bridge/MediaRemoteBridge.m
cp Bridge/MediaRemoteBridge.pl "$APP/Contents/Resources/"
cp -R Extension "$APP/Contents/Resources/Extension"

IDENTITY="${INLET_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | grep 'Apple Development' | grep -v CSSMERR | head -1 | awk '{print $2}')}"
if [ -n "$IDENTITY" ]; then
  codesign --force --sign "$IDENTITY" "$APP/Contents/Resources/MediaRemoteBridge.dylib"
  codesign --force --sign "$IDENTITY" "$APP"
else
  echo "warning: no Apple Development identity; ad-hoc signing (permissions reset on every rebuild)"
  codesign --force --sign - "$APP/Contents/Resources/MediaRemoteBridge.dylib"
  codesign --force --sign - "$APP"
fi

DEST="$HOME/Applications/Inlet.app"
mkdir -p "$HOME/Applications"
pkill -x Inlet 2>/dev/null || true
sleep 0.3
rm -rf "$DEST"
cp -R "$APP" "$DEST"
echo "Installed $DEST"
[ "${1:-}" = "--no-launch" ] || open "$DEST"
