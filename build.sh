#!/bin/zsh
# Builds Mac Health and installs it as a background service (LaunchAgent), like NetSpeed.
set -euo pipefail
cd "$(dirname "$0")"

LABEL=local.machealth.menubar
DEST="$HOME/Library/Application Support/MacHealth.noindex"   # .noindex: Spotlight skips it
APP="$DEST/MacHealth.app"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
DOMAIN="gui/$(id -u)"

rm -rf build
mkdir -p build/MacHealth.app/Contents/MacOS
cp Info.plist build/MacHealth.app/Contents/Info.plist
mkdir -p build/MacHealth.app/Contents/Resources
cp AppIcon.icns build/MacHealth.app/Contents/Resources/AppIcon.icns
# One app for every Mac: built for Apple chips and Intel, joined into a universal binary.
# MIN must match LSMinimumSystemVersion in Info.plist.
MIN=26.0
swiftc -O -swift-version 5 -target arm64-apple-macos$MIN main.swift -o build/MacHealth-arm64
swiftc -O -swift-version 5 -target x86_64-apple-macos$MIN main.swift -o build/MacHealth-x86_64
lipo -create build/MacHealth-arm64 build/MacHealth-x86_64 -output build/MacHealth.app/Contents/MacOS/MacHealth
rm -f build/MacHealth-arm64 build/MacHealth-x86_64
# Sign with the fixed "Claude Projects Code Signing" certificate (in the login keychain) so the
# identity stays the same across rebuilds and macOS keeps permissions. Falls back to ad-hoc.
IDENTITY="Claude Projects Code Signing"
if security find-identity -p codesigning | grep -q "$IDENTITY"; then
    codesign --force --sign "$IDENTITY" build/MacHealth.app
else
    codesign --force --sign - build/MacHealth.app
fi

launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
rm -rf "$HOME/Library/Application Support/MacHealth/MacHealth.app"   # old location (was indexed by Spotlight)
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
    <key>ThrottleInterval</key>
    <integer>30</integer>      <!-- if it ever crashes at launch, retry every 30 s, not every 10 -->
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
