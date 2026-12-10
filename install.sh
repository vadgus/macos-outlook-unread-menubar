#!/bin/zsh
# Build the menu bar app with the Command Line Tools' swiftc (no Xcode), put it in
# ~/Applications, start it at every login through a LaunchAgent, and report what it shows.
# Running it again updates the app. A failed launch triggers rollback.
#
# Usage: ./install.sh <path to unread.json as synced by OneDrive on this Mac>
#   e.g. ./install.sh ~/Library/CloudStorage/OneDrive-Contoso/Apps/macos-outlook-unread-menubar/unread.json
set -euo pipefail

fail() { print -r -- "install.sh: $*" >&2; exit 1; }

[[ $# -eq 1 && -n "$1" ]] || { print -r -- "Usage: $0 <path to unread.json as synced by OneDrive on this Mac>" >&2; exit 64; }
command -v swiftc >/dev/null || fail "swiftc not found. Install the Command Line Tools: xcode-select --install"
DOMAIN="gui/$(id -u)"
launchctl print "$DOMAIN" >/dev/null 2>&1 || fail "run this from a logged-in macOS session (not over SSH)."

DATA_FILE="$1"
[[ "$DATA_FILE" == "~/"* ]] && DATA_FILE="$HOME/${DATA_FILE#\~/}"   # "~/…" passed in quotes
DATA_FILE="${DATA_FILE:A}"
[[ -d "$DATA_FILE" ]] && fail "$DATA_FILE is a folder; give the path of unread.json itself."
[[ -e "$DATA_FILE" ]] || print -r -- "Note: this terminal cannot see $DATA_FILE; the app reads it with its own permission." >&2

NAME="macos-outlook-unread-menubar"
LABEL="local.$NAME"
HERE="${0:A:h}"
APP="$HOME/Applications/$NAME.app"
AGENT="$HOME/Library/LaunchAgents/$LABEL.plist"
STATUS="$HOME/Library/Application Support/$NAME/status.json"
VERSION="$(sed -n 's/^let appVersion = "\(.*\)"$/\1/p' "$HERE/Sources/Core.swift")"
[[ -n "$VERSION" ]] || fail "cannot read appVersion from Sources/Core.swift"

xml() { local s="$1"; s="${s//&/&amp;}"; s="${s//</&lt;}"; s="${s//>/&gt;}"; print -r -- "$s"; }

JOB="$DOMAIN/$LABEL"
mkdir -p "$HOME/Library/Caches" "${APP:h}" "${AGENT:h}"
LOCK="$HOME/Library/Caches/$LABEL.install.lock"
: >> "$LOCK"
zmodload zsh/system
zsystem flock -t 0 -f lock_fd "$LOCK" || fail "another installation or removal is in progress or the lock is unavailable."

# Keep each backup on the same volume as its destination so every rename is atomic.
WORK=""
AGENT_WORK=""
armed=0
had_app=0
had_agent=0
was_loaded=0
new_job_possible=0

unload_job() {
  if launchctl print "$JOB" >/dev/null 2>&1; then
    launchctl bootout "$JOB" || return 1
  else
    [[ $? == 113 ]]  # launchctl's "Could not find service"
    return
  fi
  for attempt in {1..10}; do
    if launchctl print "$JOB" >/dev/null 2>&1; then sleep 1
    else [[ $? == 113 ]]; return
    fi
  done
  return 1
}

bootstrap_job() {
  local error
  for attempt in {1..5}; do
    if error="$(launchctl bootstrap "$DOMAIN" "$AGENT" 2>&1)"; then return 0; fi
    sleep 1
  done
  print -r -- "launchctl bootstrap failed: $error" >&2
  return 1
}

restore_file() {
  local destination="$1" backup="$2" previously_present="$3"
  if [[ -e "$backup" || -L "$backup" ]]; then
    rm -rf "$destination" && mv "$backup" "$destination"
  elif (( ! previously_present )); then
    rm -rf "$destination"
  fi
}

finish() {
  local result=$1 files_restored=1 job_restored=1 status_removed=1 directory
  trap - EXIT
  trap '' HUP INT QUIT TERM PIPE ALRM USR1 USR2 XFSZ XCPU
  set +e
  if (( armed )); then
    print -r -- "Installation failed; rolling back." >&2
    unload_job || unload_job || job_restored=0
    restore_file "$APP" "$WORK/previous.app" "$had_app" || files_restored=0
    restore_file "$AGENT" "$AGENT_WORK/previous.plist" "$had_agent" || files_restored=0
    if (( new_job_possible )); then rm -f "$STATUS" || rm -f "$STATUS" || status_removed=0; fi
    # A status cleanup error cannot prevent restarting the restored executable. Even if
    # bootout reported an error, launchd can finish removing the job before bootstrap.
    if (( files_restored && was_loaded )); then
      if bootstrap_job; then job_restored=1; else job_restored=0; fi
    fi
  fi
  if (( files_restored && job_restored && status_removed )); then
    for directory in "$WORK" "$AGENT_WORK"; do
      [[ -z "$directory" ]] || rm -rf "$directory" ||
        print -r -- "Warning: could not fully remove temporary files in $directory." >&2
    done
  else
    print -r -- "Rollback was incomplete. Check $APP and $AGENT. Temporary directories retained: $WORK and $AGENT_WORK." >&2
    result=1
  fi
  exit "$result"
}
trap 'finish $?' EXIT
trap 'exit 1' HUP INT QUIT TERM PIPE ALRM USR1 USR2 XFSZ XCPU
WORK="$(mktemp -d "${APP:h}/.$NAME.XXXXXX")"
AGENT_WORK="$(mktemp -d "${AGENT:h}/.$NAME.XXXXXX")"
NEW="$WORK/$NAME.app"

print -r -- "Building $NAME $VERSION…"
mkdir -p "$NEW/Contents/MacOS"
swiftc -O -swift-version 6 -warnings-as-errors -o "$NEW/Contents/MacOS/$NAME" "$HERE"/Sources/*.swift
cat > "$NEW/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$LABEL</string>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleExecutable</key><string>$NAME</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$(xml "$VERSION")</string>
  <key>CFBundleVersion</key><string>$(xml "$VERSION")</string>
  <key>LSMinimumSystemVersion</key><string>14.5</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
EOF
plutil -lint -s "$NEW/Contents/Info.plist" || fail "the generated Info.plist is invalid"
signed="$(codesign --force --sign - --identifier "$LABEL" "$NEW" 2>&1)" || fail "codesign failed: $signed"

cat > "$AGENT_WORK/agent.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array>
    <string>$(xml "$APP/Contents/MacOS/$NAME")</string>
    <string>$(xml "$DATA_FILE")</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
  <key>ProcessType</key><string>Interactive</string>
</dict>
</plist>
EOF
plutil -lint -s "$AGENT_WORK/agent.plist" || fail "the generated LaunchAgent plist is invalid"

[[ -e "$APP" || -L "$APP" ]] && had_app=1
[[ -e "$AGENT" || -L "$AGENT" ]] && had_agent=1
(( ! had_app )) || [[ -d "$APP" ]] || fail "the app path does not contain an app directory."
(( ! had_agent )) || [[ -f "$AGENT" ]] || fail "the LaunchAgent path does not contain a file."
if launchctl print "$JOB" >/dev/null 2>&1; then
  was_loaded=1
  [[ -d "$APP" && -f "$AGENT" ]] || fail "the loaded job has no app or LaunchAgent plist to restore."
else
  [[ $? == 113 ]] || fail "could not inspect the existing LaunchAgent."
fi

armed=1
if (( was_loaded )); then unload_job || fail "could not stop the previous LaunchAgent."; fi
if (( had_app )); then mv "$APP" "$WORK/previous.app"; fi
if (( had_agent )); then mv "$AGENT" "$AGENT_WORK/previous.plist"; fi
mv "$NEW" "$APP"
mv "$AGENT_WORK/agent.plist" "$AGENT"
rm -f "$STATUS"
new_job_possible=1
bootstrap_job || fail "could not load the new LaunchAgent."

# launchctl list documents the running PID and label in its first and third columns.
running_pid() {
  launchctl list | awk -v label="$LABEL" '
    $3 == label && $1 ~ /^[1-9][0-9]*$/ { pid = $1 }
    END { if (!pid) exit 1; print pid }
  '
}

print -r -- "Waiting for the first result…"
first_pid=""
pending_report=""
typeset -F SECONDS
deadline_seconds=$(( SECONDS + 40 ))
for attempt in {0..40}; do
  report_code=1
  if pid="$(running_pid)"; then
    [[ -z "$first_pid" || "$pid" == "$first_pid" ]] || fail "the new app restarted before reporting status."
    first_pid="$pid"
    # The app publishes by atomic rename. Only validate and report a complete private copy.
    if [[ -s "$STATUS" ]] && cp "$STATUS" "$WORK/status.json"; then
      report_code=0
      report="$("$APP/Contents/MacOS/$NAME" --install-status "$WORK/status.json" \
                "$first_pid" "$VERSION" "$DATA_FILE")" || report_code=$?
      if (( report_code == 0 || report_code == 2 )); then break; fi
      if (( report_code == 3 )); then pending_report="$report"; fi
    fi
  elif [[ -n "$first_pid" ]]; then
    fail "the new app exited before reporting status."
  fi
  remaining_seconds=$(( deadline_seconds - SECONDS ))
  (( attempt < 40 && remaining_seconds > 0 )) || break
  sleep "$(( remaining_seconds < 1 ? remaining_seconds : 1 ))"
done
if (( report_code != 0 && report_code != 2 )); then
  [[ -n "$pending_report" ]] || fail "the new app did not write a matching current status within 40 seconds."
  report="$pending_report"
  report_code=3
fi
[[ "$(running_pid)" == "$first_pid" ]] || fail "the new app exited or restarted while reporting status."
armed=0

if (( report_code == 3 )); then print -r -- "Last matching status captured while waiting:"; fi
print -r -- "$report"
if (( report_code == 3 )); then
  print -r -- "Still waiting for the first OneDrive result. If macOS asks about access, click Allow."
elif grep -q '^Read problem: No access to OneDrive' <<< "$report"; then
  print -r -- "macOS denied access to OneDrive files. To be asked again:"
  print -r -- "  tccutil reset FileProviderDomain $LABEL && \"$0\" \"$DATA_FILE\""
fi
print -r -- "Check again any time: \"$APP/Contents/MacOS/$NAME\" --status"
print -r -- "Installed $NAME $VERSION in $APP; it starts at every login."
