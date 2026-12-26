#!/bin/zsh
set -euo pipefail

LABEL="com.guan.trackpad-mini"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
BIN="$HOME/Applications/TrackpadMini.app/Contents/MacOS/TrackpadMini"
LOG_DIR="$HOME/Library/Logs"
UID_NUM="$(id -u)"

if [ ! -x "$BIN" ]; then
  echo "Binary not found at $BIN. Run ./scripts/build.sh first." >&2
  exit 1
fi

mkdir -p "$HOME/Library/LaunchAgents" "$LOG_DIR"

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$LABEL</string>
    <key>AssociatedBundleIdentifiers</key>
    <array>
        <string>com.guan.TrackpadMini</string>
    </array>
    <key>ProgramArguments</key>
    <array>
        <string>$BIN</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>ProcessType</key>
    <string>Interactive</string>
    <key>StandardOutPath</key>
    <string>$LOG_DIR/TrackpadMini.stdout.log</string>
    <key>StandardErrorPath</key>
    <string>$LOG_DIR/TrackpadMini.stderr.log</string>
</dict>
</plist>
EOF

launchctl enable "gui/$UID_NUM/$LABEL" 2>/dev/null || true
launchctl bootout "gui/$UID_NUM/$LABEL" 2>/dev/null || true
sleep 0.5
launchctl bootstrap "gui/$UID_NUM" "$PLIST"
echo "Installed and started LaunchAgent: $LABEL"
