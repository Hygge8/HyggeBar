#!/bin/bash
set -eu
cd "$(dirname "$0")"
dest=build/HyggeBar.app/Contents
mkdir -p "$dest/MacOS"
flags=(-O2 -Wall -fobjc-arc -mmacosx-version-min=14.4 -framework Cocoa -framework CoreAudio)
clang "${flags[@]}" tests.m -o build/tests
build/tests
clang "${flags[@]}" main.m -o "$dest/MacOS/HyggeBar"
cp Info.plist "$dest/"
codesign --force --sign - build/HyggeBar.app
