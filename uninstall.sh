#!/bin/zsh
# Stop the menu bar app and remove it and its LaunchAgent. The Power Automate flow and the
# OneDrive file stay; turn the flow off in Power Automate if it is no longer needed.
set -euo pipefail

NAME="macos-outlook-unread-menubar"
LABEL="local.$NAME"

launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist"
rm -rf "$HOME/Applications/$NAME.app"
defaults delete "$LABEL" 2>/dev/null || true
echo "Removed $LABEL"
