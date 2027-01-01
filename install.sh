#!/bin/bash
set -eu
cd "$(dirname "$0")"
bash build.sh
target="$HOME/Applications/HyggeBar.app"
agent="$HOME/Library/LaunchAgents/local.hyggebar.plist"
domain="gui/$(id -u)"
mkdir -p "$HOME/Applications" "$HOME/Library/LaunchAgents"
launchctl bootout "$domain/local.hyggebar" 2>/dev/null || true
# A copy opened from Finder isn't owned by the LaunchAgent.
for pid in $(pgrep -x HyggeBar || true); do
    if [[ "$(ps -p "$pid" -o comm=)" == "$target/Contents/MacOS/HyggeBar" ]]; then
        kill -TERM "$pid" 2>/dev/null || true
    fi
done
ditto build/HyggeBar.app "$target"
codesign --verify "$target"
plutil -create xml1 "$agent"
plutil -insert Label -string local.hyggebar "$agent"
plutil -insert ProgramArguments -array "$agent"
plutil -insert ProgramArguments.0 -string "$target/Contents/MacOS/HyggeBar" "$agent"
plutil -insert RunAtLoad -bool YES "$agent"
plutil -insert StandardErrorPath -string "$HOME/Library/Logs/HyggeBar.log" "$agent"
launchctl bootstrap "$domain" "$agent"
sleep 2
launchctl print "$domain/local.hyggebar" | grep 'pid ='
