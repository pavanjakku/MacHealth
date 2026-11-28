#!/bin/zsh
# Builds Mac Health and installs it as a background service (LaunchAgent), like NetSpeed.
set -euo pipefail
cd "$(dirname "$0")"

LABEL=local.machealth.menubar
DEST="$HOME/Library/Application Support/MacHealth"
APP="$DEST/MacHealth.app"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
DOMAIN="gui/$(id -u)"

rm -rf build
mkdir -p build/MacHealth.app/Contents/MacOS
cp Info.plist build/MacHealth.app/Contents/Info.plist
swiftc -O -swift-version 5 main.swift -o build/MacHealth.app/Contents/MacOS/MacHealth
codesign --force --sign - build/MacHealth.app

launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
mkdir -p "$DEST" "$HOME/Library/LaunchAgents"
rm -rf "$APP"
cp -R build/MacHealth.app "$APP"
rm -rf build

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$APP/Contents/MacOS/MacHealth</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <dict>
        <key>SuccessfulExit</key>
        <false/>
    </dict>
    <key>LimitLoadToSessionType</key>
    <string>Aqua</string>
    <key>ProcessType</key>
    <string>Interactive</string>
</dict>
</plist>
EOF

launchctl enable "$DOMAIN/$LABEL"
launchctl bootstrap "$DOMAIN" "$PLIST"
echo "Installed and started $LABEL"
