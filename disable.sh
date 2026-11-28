#!/bin/zsh
# Turns Mac Health off (now and at future logins). Nothing is deleted.
LABEL=local.machealth.menubar
DOMAIN="gui/$(id -u)"
launchctl disable "$DOMAIN/$LABEL"
launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
echo "Mac Health is off. Run ./enable.sh to turn it back on."
