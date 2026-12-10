#!/bin/zsh
# Build the menu bar app with the Command Line Tools' swiftc (no Xcode), put it in
# ~/Applications and start it at every login through a LaunchAgent.
#
# Usage: ./install.sh <path to unread.json as synced by OneDrive on this Mac>
#   e.g. ./install.sh ~/Library/CloudStorage/OneDrive-Contoso/Apps/macos-outlook-unread-menubar/unread.json
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "Usage: $0 <path to unread.json as synced by OneDrive on this Mac>" >&2
  exit 1
fi
DATA_FILE="${1:A}"
[[ -e "$DATA_FILE" ]] || echo "Warning: cannot see $DATA_FILE from here; the app will keep retrying." >&2
# OneDrive folder names may contain characters that are special in the plist's XML.
xml_escape() { local s="$1"; s="${s//&/&amp;}"; s="${s//</&lt;}"; s="${s//>/&gt;}"; print -r -- "$s"; }
DATA_FILE_XML="$(xml_escape "$DATA_FILE")"

NAME="macos-outlook-unread-menubar"
LABEL="local.$NAME"
HERE="${0:A:h}"
APP="$HOME/Applications/$NAME.app"
AGENT="$HOME/Library/LaunchAgents/$LABEL.plist"

mkdir -p "$APP/Contents/MacOS" "$HOME/Library/LaunchAgents"
swiftc -O -swift-version 5 -o "$APP/Contents/MacOS/$NAME" "$HERE"/Sources/*.swift

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$LABEL</string>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleExecutable</key><string>$NAME</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
EOF
codesign --force --sign - --identifier "$LABEL" "$APP"

cat > "$AGENT" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array>
    <string>$APP/Contents/MacOS/$NAME</string>
    <string>$DATA_FILE_XML</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
  <key>ProcessType</key><string>Interactive</string>
</dict>
</plist>
EOF

launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
# bootout returns before the old job is fully gone; bootstrap right after it can fail.
for attempt in 1 2 3 4 5; do
  launchctl bootstrap "gui/$(id -u)" "$AGENT" 2>/dev/null && break
  sleep 1
done
launchctl print "gui/$(id -u)/$LABEL" >/dev/null
echo "Installed $APP and started $LABEL"
