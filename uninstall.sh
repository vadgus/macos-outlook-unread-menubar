#!/bin/zsh
# Stop the menu bar app and remove it, its LaunchAgent and its status file. The Power Automate
# flow and the OneDrive file stay; turn the flow off in Power Automate if it is no longer needed.
set -euo pipefail

NAME="macos-outlook-unread-menubar"
LABEL="local.$NAME"

LOCK="$HOME/Library/Caches/$LABEL.install.lock"
mkdir -p "${LOCK:h}"
: >> "$LOCK"
zmodload zsh/system
if ! zsystem flock -t 0 -f lock_fd "$LOCK"; then
  print -r -- "uninstall.sh: another installation or removal is in progress or the lock is unavailable." >&2
  exit 1
fi

if error="$(launchctl print "gui/$(id -u)/$LABEL" 2>&1)"; then
  if ! error="$(launchctl bootout "gui/$(id -u)/$LABEL" 2>&1)"; then
    print -r -- "uninstall.sh: could not stop $LABEL: $error" >&2
    exit 1
  fi
else
  result=$?
  if (( result != 113 )); then
    print -r -- "uninstall.sh: could not look up $LABEL: $error" >&2
    exit "$result"
  fi
fi
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist"
rm -rf "$HOME/Applications/$NAME.app"
rm -rf "$HOME/Library/Application Support/$NAME"
defaults delete "$LABEL" 2>/dev/null || true
print -r -- "Removed $NAME."
