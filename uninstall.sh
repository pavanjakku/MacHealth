#!/bin/zsh
# Removes Mac Health completely.
LABEL=local.machealth.menubar
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
launchctl enable "gui/$(id -u)/$LABEL" 2>/dev/null || true   # clear any saved "disabled" flag
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist"
rm -rf "$HOME/Library/Application Support/MacHealth" "$HOME/Library/Application Support/MacHealth.noindex"
defaults delete "$LABEL" 2>/dev/null || true
echo "Removed Mac Health."
