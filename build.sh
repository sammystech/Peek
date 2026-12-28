#!/bin/bash
# Build Peek. `./build.sh install` also puts it in /Applications and opens it. FAST=1 skips optimizing.
# TS=url adds a trusted timestamp, needed for notarizing. BIN=file uses a program compiled elsewhere. If a Private/ folder exists, its look is used; PUBLIC=1 ignores it.
set -euo pipefail
cd "$(dirname "$0")"
NAME="Peek"; BUNDLE="com.sammystech.peek"; EXE="Peek"; ICON="AppIcon.icns"; OUT="build"; LOOK=()
if [ -f Private/PrivateBrand.swift ] && [ -z "${PUBLIC:-}" ]; then . Private/build.env; ICON="Private/AppIcon.icns"; LOOK=(-D PRIVATE_BRAND Private/PrivateBrand.swift); else OUT="build/public"; fi
APP="$OUT/$NAME.app"; mkdir -p "$OUT"
mkdir "$OUT/.lock" 2>/dev/null || { echo "error: another build is running (or remove $OUT/.lock)"; exit 1; }; trap 'rmdir "$OUT/.lock"' EXIT
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
if [ -n "${FAST:-}" ]; then OPT=(-Onone); else OPT=(-O -wmo); fi
if [ -n "${BIN:-}" ]; then cp "$BIN" "$APP/Contents/MacOS/$EXE"; else swiftc -swift-version 5 "${OPT[@]}" -target arm64-apple-macosx26.0 -parse-as-library -o "$APP/Contents/MacOS/$EXE" ${LOOK[@]+"${LOOK[@]}"} Sources/*.swift; fi
cp Info.plist "$APP/Contents/Info.plist"
for k in CFBundleDisplayName CFBundleName; do plutil -replace $k -string "$NAME" "$APP/Contents/Info.plist"; done
plutil -replace CFBundleExecutable -string "$EXE" "$APP/Contents/Info.plist"; plutil -replace CFBundleIdentifier -string "$BUNDLE" "$APP/Contents/Info.plist"
if [ ! -f "$ICON" ]; then
  "$APP/Contents/MacOS/$EXE" --icon "$OUT/icon.png"; S="$OUT/AppIcon.iconset"; mkdir -p "$S"
  for n in 16 32 128 256 512; do
    sips -z $n $n "$OUT/icon.png" --out "$S/icon_${n}x${n}.png" >/dev/null; sips -z $((n*2)) $((n*2)) "$OUT/icon.png" --out "$S/icon_${n}x${n}@2x.png" >/dev/null
  done
  iconutil -c icns "$S" -o "$ICON"
fi
cp "$ICON" "$APP/Contents/Resources/AppIcon.icns"; cp -R Resources/ "$APP/Contents/Resources/"
# A stable identity keeps the Screen Recording and Accessibility grants across rebuilds. Without one it is signed for this Mac only.
ID=$(security find-identity -v -p codesigning | grep -m1 'Developer ID Application' | awk '{print $2}' || true)
codesign --force --options runtime "--timestamp=${TS:-none}" --entitlements Peek.entitlements --sign "${ID:--}" "$APP"
codesign --verify --strict "$APP"
echo "Built $APP"
if [ "${1:-}" = install ]; then
  pkill -x "$EXE" || true; sleep 0.4
  rm -rf "/Applications/$NAME.app"; ditto "$APP" "/Applications/$NAME.app"; open "/Applications/$NAME.app"; echo "Installed"
fi
