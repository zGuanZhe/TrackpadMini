#!/bin/zsh
set -euo pipefail

LABEL="com.guan.trackpad-mini"
BUNDLE_ID="com.guan.TrackpadMini"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
APP="$HOME/Applications/TrackpadMini.app"
UID_NUM="$(id -u)"

launchctl bootout "gui/$UID_NUM/$LABEL" 2>/dev/null || true
rm -f "$PLIST"

killall TrackpadMini 2>/dev/null || true
tccutil reset Accessibility "$BUNDLE_ID" 2>/dev/null || true

if [ -d "$APP" ]; then
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$APP" 2>/dev/null || true
  rm -rf "$APP"
fi

rm -f "$HOME/Library/Logs/TrackpadMini.log" \
      "$HOME/Library/Logs/TrackpadMini.stdout.log" \
      "$HOME/Library/Logs/TrackpadMini.stderr.log"

echo "Uninstalled TrackpadMini."
