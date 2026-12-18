#!/bin/bash
# Builds build/Hexon.app
set -euo pipefail
cd "$(dirname "$0")"

APP=build/Hexon.app
TMP=build/tmp
rm -rf "$APP" "$TMP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$TMP/Hexon.iconset"

echo "Compiling…"
swiftc -O -o "$APP/Contents/MacOS/Hexon" Sources/*.swift
cp Info.plist "$APP/Contents/Info.plist"

echo "Drawing icon…"
swiftc -O -o "$TMP/icon" Tools/icon.swift
"$TMP/icon" "$TMP/icon.png"
for s in 16 32 128 256 512; do
  sips -z $s $s "$TMP/icon.png" --out "$TMP/Hexon.iconset/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$TMP/icon.png" --out "$TMP/Hexon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$TMP/Hexon.iconset" -o "$APP/Contents/Resources/Hexon.icns"
rm -rf "$TMP"

codesign --force --deep -s - "$APP" 2>/dev/null
echo "Built $APP"
