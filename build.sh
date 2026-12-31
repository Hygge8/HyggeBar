#!/bin/bash
set -eu
cd "$(dirname "$0")"
dest=build/HyggeBar.app/Contents
icons=build/HyggeBar.iconset
mkdir -p "$dest/MacOS" "$dest/Resources" "$icons"
flags=(-O2 -Wall -fobjc-arc -mmacosx-version-min=14.4 -framework Cocoa -framework CoreAudio -lsqlite3)
clang "${flags[@]}" tests.m -o build/tests
build/tests
clang "${flags[@]}" main.m -o "$dest/MacOS/HyggeBar"
cp Info.plist "$dest/"
for n in 16 32 128 256 512; do
  sips -z "$n" "$n" Assets/HyggeBar.png --out "$icons/icon_${n}x${n}.png" >/dev/null
  sips -z "$((2*n))" "$((2*n))" Assets/HyggeBar.png --out "$icons/icon_${n}x${n}@2x.png" >/dev/null
done
iconutil -c icns "$icons" -o "$dest/Resources/HyggeBar.icns"
codesign --force --sign - build/HyggeBar.app
