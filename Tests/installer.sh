#!/bin/zsh
# Each case has a new HOME with its own fake launchd service. An optional source directory lets
# the identical scenarios be run against the original installer.
set -euo pipefail

HERE="${0:A:h}"
SOURCE="${1:-${HERE:h}}"
export FIXTURES="$(mktemp -d)"
trap '/bin/rm -rf "$FIXTURES"' EXIT
export HOME="$FIXTURES/build-home" TMPDIR="$FIXTURES/tmp"
export NAME=macos-outlook-unread-menubar
export VERSION="$(sed -n 's/^let appVersion = "\(.*\)"$/\1/p' "$SOURCE/Sources/Core.swift")"
export INSTALLER="$FIXTURES/project/install.sh"
mkdir -p "$HOME" "$TMPDIR" "$FIXTURES/tools" "${INSTALLER:h}/Sources"
cp "$SOURCE/install.sh" "$INSTALLER"
print -r -- "let appVersion = \"$VERSION\"" > "${INSTALLER:h}/Sources/Core.swift"

# Build once. The installer signs the real CLI in each bundle; fake launchd never starts the UI.
swiftc -swift-version 6 -warnings-as-errors -o "$FIXTURES/status-command" "$SOURCE"/Sources/*.swift
for cmd in swiftc launchctl sleep cp mv rm; do
  ln -s "$HERE/installer-fixture.sh" "$FIXTURES/tools/$cmd"
done
export PATH="$FIXTURES/tools:/usr/bin:/bin:/usr/sbin:/sbin"
[[ "$commands[launchctl]" == "$FIXTURES/tools/launchctl" ]] || exit 1

run_case() (
  export SCENARIO="$1" HOME="$FIXTURES/$1-$2"
  export CFFIXED_USER_HOME="$HOME" STATUS_TIME="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  export FLOW_SECONDS=$(( $(date +%s) - 978307200 ))  # Swift's Date reference is 2001-01-01 UTC.
  local previous="$2" expected="$3" result=0
  export APP="$HOME/Applications/$NAME.app" AGENT="$HOME/Library/LaunchAgents/local.$NAME.plist"
  export STATUS="$HOME/Library/Application Support/$NAME/status.json"
  mkdir -p "${STATUS:h}" "${APP:h}" "${AGENT:h}"
  print '{}' > "$HOME/unread.json"
  if [[ "$previous" != fresh ]]; then
    mkdir "$APP"
    print 'previous bundle' > "$APP/previous"
    print 'previous plist' > "$AGENT"
    if [[ "$previous" == loaded ]]; then print old > "$HOME/job"; fi
  fi
  # Even a complete old record with a recycled PID cannot certify a new launch.
  cat > "$STATUS" <<EOF
{
  "pid":2001, "version":"$VERSION", "dataFile":"${HOME:A}/unread.json", "updated":"$STATUS_TIME",
  "visible":true, "title":" 7", "info":"old", "firstReadComplete":true
}
EOF
  "$INSTALLER" "$HOME/unread.json" > "$HOME/install.log" 2>&1 || result=$?

  if [[ "$expected" == success ]]; then
    [[ $result == 0 && -f "$HOME/job" && "$(<"$HOME/job")" == new && ! -e "$APP/previous" ]] || return 1
    if [[ "$SCENARIO" == pending_vanished ]]; then
      [[ -e "$HOME/vanished" && ! -e "$STATUS" ]] || return 1
    else
      [[ -s "$STATUS" ]] || return 1
    fi
    grep -q '^Installed ' "$HOME/install.log" || return 1
    grep -Fxq "$NAME $VERSION" "$HOME/install.log" &&
      grep -Fxq "Data file: ${HOME:A}/unread.json" "$HOME/install.log" || return 1
    plutil -lint -s "$AGENT" && codesign -v "$APP" || return 1
    if [[ "$SCENARIO" == concurrent ]]; then
      [[ -f "$HOME/second" && "$(<"$HOME/second")" == refused ]] || return 1
    elif [[ "$SCENARIO" == dispose_failure ]]; then
      [[ -s "$HOME/retained" ]] || return 1
      local retained="$(<"$HOME/retained")"
      [[ -e "$retained/previous.app/previous" ]] && grep -Fq "Warning:" "$HOME/install.log" &&
        grep -Fq "$retained" "$HOME/install.log" || return 1
    elif [[ "$SCENARIO" == replace_status ]]; then
      [[ -e "$HOME/replaced" ]] && grep -Fxq 'PID: 2001' "$HOME/install.log" &&
        ! grep -Fq 'foreign.json' "$HOME/install.log" || return 1
    elif [[ "$SCENARIO" == delayed_result ]]; then
      grep -Fq '✉ 7 (First read finished)' "$HOME/install.log" || return 1
    elif [[ "$SCENARIO" == problem ]]; then
      grep -Fq 'Read problem: No access to OneDrive' "$HOME/install.log" &&
        grep -Fq 'tccutil reset' "$HOME/install.log" || return 1
    elif [[ "$SCENARIO" == pending_* ]]; then
      [[ -e "$HOME/delays" && "$(wc -l < "$HOME/delays" | tr -d ' ')" == 40 ]] &&
        grep -Fxq 'PID: 2001' "$HOME/install.log" && grep -Fq 'click Allow' "$HOME/install.log" &&
        ! grep -Fq 'foreign.json' "$HOME/install.log" || return 1
    fi
  else
    (( result != 0 )) || return 1
    if grep -q '^Installed ' "$HOME/install.log"; then return 1; fi
    if [[ "$SCENARIO" == restore_failure ]]; then
      local backups=( "${APP:h}"/.*/previous.app/previous(N) )
      [[ ${#backups} == 1 && "$(<"$backups[1]")" == 'previous bundle' &&
         -f "$AGENT" && "$(<"$AGENT")" == 'previous plist' && ! -e "$HOME/job" ]] || return 1
      grep -q 'Rollback was incomplete' "$HOME/install.log" || return 1
    elif [[ "$previous" == fresh ]]; then
      [[ ! -e "$APP" && ! -e "$AGENT" && ! -e "$STATUS" && ! -e "$HOME/job" ]] || return 1
    else
      [[ -f "$APP/previous" && "$(<"$APP/previous")" == 'previous bundle' &&
         -f "$AGENT" && "$(<"$AGENT")" == 'previous plist' ]] || return 1
      if [[ "$previous" == loaded ]]; then
        [[ -f "$HOME/job" && "$(<"$HOME/job")" == old ]] || return 1
        if [[ "$SCENARIO" == pending_replaced_restart ]]; then
          grep -Fq 'exited or restarted while reporting status' "$HOME/install.log" || return 1
        fi
        if [[ "$SCENARIO" == lookup_failure ]]; then [[ ! -e "$HOME/booted-out" ]] || return 1; fi
        if [[ "$SCENARIO" == status_cleanup_* ]]; then
          [[ -e "$HOME/unlink-failed" ]] || return 1
          if [[ "$SCENARIO" == status_cleanup_retry ]]; then [[ ! -e "$STATUS" ]] || return 1
          else grep -q 'Rollback was incomplete' "$HOME/install.log" || return 1
          fi
        fi
      else
        [[ ! -e "$HOME/job" ]] || return 1
      fi
    fi
  fi
)

failed=0
check() {
  if run_case "$@"; then print "PASS installer $1 ($2)"
  else
    print -u2 "FAIL installer $1 ($2)"
    cat "$FIXTURES/$1-$2/install.log" >&2
    failed=1
  fi
}
check healthy fresh success
check healthy loaded success
check problem loaded success
check concurrent loaded success
check dispose_failure loaded success
for scenario in missing_runs invalid_runs nested_runs replace_status delayed_result pending_timeout pending_replaced pending_vanished; do
  check "$scenario" loaded success
done
for scenario in lookup_failure backup_failure publish_failure restore_failure interrupt_TERM interrupt_XFSZ \
                interrupt_XCPU bootstrap_failure stale wrong_pid wrong_version wrong_path exit_after_run restart_before_status \
                restart pending_replaced_restart invalid_status status_cleanup_retry \
                status_cleanup_stuck unload_retry unload_race; do
  check "$scenario" loaded failure
done
check bootstrap_failure unloaded failure
check bootstrap_failure fresh failure
check wrong_pid fresh failure
exit "$failed"
