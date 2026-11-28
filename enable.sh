#!/bin/zsh
# Turns Mac Health on (now and at every login).
LABEL=local.machealth.menubar
DOMAIN="gui/$(id -u)"
launchctl enable "$DOMAIN/$LABEL"
launchctl bootstrap "$DOMAIN" "$HOME/Library/LaunchAgents/$LABEL.plist" 2>/dev/null || true
launchctl kickstart "$DOMAIN/$LABEL"
echo "Mac Health is on."
