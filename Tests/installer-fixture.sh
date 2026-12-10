#!/bin/zsh
# Commands on the harness's private PATH. Filesystem operations use the system tools except
# when a test explicitly injects a failure.
set -eu

write_status() {
  local pid="$1" version="$2" data_file="$3" complete=true info="First read finished" problem=null
  local updated="$STATUS_TIME" visible=true title=" 7"
  local snapshot="{\"unread\":7,\"start\":{\"seconds\":$FLOW_SECONDS,\"nanoseconds\":0},\"hours\":{\"days\":[\"monday\"],\"startMinute\":0,\"endMinute\":60}}"
  case "$SCENARIO" in
    delayed_result|pending_*)
      if [[ "$SCENARIO" != delayed_result || ! -e "$HOME/delays" ]]; then
        complete=false visible=false title="" info="Waiting for OneDrive (first read)"
        snapshot=null
        if [[ "$SCENARIO" == pending_timeout ]]; then problem='"Waiting for OneDrive (file access or download)"'; fi
      fi
      if [[ "$SCENARIO" == pending_replaced* && -e "$HOME/copied-status" ]]; then
        version="other" data_file="/foreign.json"
      fi
      ;;
    problem) problem='"No access to OneDrive files"' snapshot=null ;;
    invalid_status|status_cleanup_retry|status_cleanup_stuck|unload_retry|unload_race) updated="invalid" ;;
  esac
  cat > "$STATUS.next" <<EOF
{
  "pid":$pid, "version":"$version", "updated":"$updated", "dataFile":"$data_file",
  "visible":$visible, "title":"$title", "info":"$info", "readProblem":$problem,
  "firstReadComplete":$complete, "snapshot":$snapshot
}
EOF
  /bin/mv -f "$STATUS.next" "$STATUS"
}

case ${0:t} in
  swiftc)
    if [[ "$SCENARIO" == concurrent ]]; then
      if SCENARIO=healthy "$INSTALLER" "$HOME/unread.json" > "$HOME/second.log" 2>&1; then
        print succeeded > "$HOME/second"
      else
        print refused > "$HOME/second"
      fi
    fi
    while [[ "$1" != -o ]]; do shift; done
    exec /bin/cp "$FIXTURES/status-command" "$2"
    ;;
  sleep) print -r -- "$1" >> "$HOME/delays"; exit 0 ;;
  rm)
    if [[ "${argv[-1]}" == "$STATUS" && -e "$HOME/new-bootout" &&
        ( "$SCENARIO" == status_cleanup_stuck ||
          "$SCENARIO" == status_cleanup_retry && ! -e "$HOME/unlink-failed" ) ]]; then
      : > "$HOME/unlink-failed"
      exit 1
    elif [[ "$SCENARIO" == dispose_failure && -f "${argv[-1]}/previous.app/previous" ]]; then
      print -r -- "${argv[-1]}" > "$HOME/retained"
      exit 1
    fi
    exec /bin/rm "$@"
    ;;
  cp|mv)
    if [[ "${0:t}" == cp && "${argv[-2]}" == "$STATUS" ]]; then
      if [[ "$SCENARIO" == pending_vanished && -e "$HOME/copied-status" ]]; then
        /bin/rm -f "$STATUS"
        : > "$HOME/vanished"
        exit 1
      fi
      /bin/cp "$@"
      : > "$HOME/copied-status"
      if [[ "$SCENARIO" == replace_status ]]; then
        write_status 1001 other "/foreign.json"
        : > "$HOME/replaced"
      elif [[ "$SCENARIO" == pending_replaced_restart && -e "$HOME/delays" &&
              "$(wc -l < "$HOME/delays" | tr -d ' ')" == 40 ]]; then
        : > "$HOME/change-pid"
      fi
      exit 0
    fi
    # Both the RC's copy and the atomic replacement must survive the same injected failure.
    if [[ "$SCENARIO" == backup_failure && "${argv[-1]:t}" == previous.plist ||
          "$SCENARIO" == publish_failure && "${argv[-2]:t}" == agent.plist && "${argv[-1]}" == "$AGENT" ||
          "$SCENARIO" == restore_failure && "${argv[-2]:t}" == previous.app && "${argv[-1]}" == "$APP" ]]; then
      exit 1
    fi
    exec "/bin/${0:t}" "$@"
    ;;
esac

case "$1" in
  bootout)
    [[ -e "$HOME/job" ]] || exit 113
    : > "$HOME/booted-out"
    if [[ "$(<"$HOME/job")" == new && ! -e "$HOME/new-bootout" ]]; then
      : > "$HOME/new-bootout"
      if [[ "$SCENARIO" == unload_retry ]]; then exit 5; fi
    fi
    /bin/rm "$HOME/job"
    if [[ "$SCENARIO" == unload_race && -e "$HOME/new-bootout" ]]; then exit 5; fi
    if [[ "$SCENARIO" == interrupt_* && ! -e "$HOME/interrupted" ]]; then
      : > "$HOME/interrupted"
      kill -s "${SCENARIO#interrupt_}" "$PPID"
    fi
    ;;
  bootstrap)
    [[ ! -e "$HOME/job" && -f "$3" ]] || exit 1
    if [[ "$(<"$3")" == 'previous plist' ]]; then
      [[ -f "$APP/previous" ]] || exit 1
      print old > "$HOME/job"
    else
      [[ "$SCENARIO" != bootstrap_failure && "$SCENARIO" != restore_failure ]] || exit 5
      print new > "$HOME/job"
    fi
    ;;
  print|list)
    if [[ "$1" == print && "$2" != */*/* ]]; then exit 0; fi  # GUI domain lookup
    [[ "$SCENARIO" != lookup_failure ]] || exit 5
    if [[ ! -e "$HOME/job" ]]; then [[ "$1" == list ]] && exit 0; exit 113; fi
    if [[ "$(<"$HOME/job")" == old ]]; then
      if [[ "$1" == list ]]; then print "1001\t0\tlocal.$NAME"
      else print '\tstate = running\n\tpid = 1001\n\truns = 1'; fi
      exit 0
    fi
    if [[ "$SCENARIO" == pending_timeout && ! -e "$HOME/delays" ]]; then
      if [[ "$1" == list ]]; then print -- "-\t0\tlocal.$NAME"; fi
      exit 0
    fi
    pid=2001
    if [[ -e "$HOME/change-pid" || "$SCENARIO" == restart && -e "$HOME/copied-status" ||
          "$SCENARIO" == restart_before_status && -e "$HOME/polled" ]]; then pid=2002; fi
    if [[ "$SCENARIO" == exit_after_run && -e "$HOME/polled" ]]; then
      /bin/rm "$HOME/job"
      exit 113
    fi
    if [[ "$1" == list ]]; then
      print "PID\tStatus\tLabel\n5555\t0\tlocal.$NAME.other\n$pid\t0\tlocal.$NAME"
    else
      print "\tstate = running\n\tpid = $pid"
      case "$SCENARIO" in
        missing_runs) ;;
        invalid_runs) print '\truns = 1 extra' ;;
        nested_runs) print '\tresource coalition = {\n\t\truns = 1\n\t}' ;;
        *) print '\truns = 1' ;;
      esac
    fi
    case "$SCENARIO" in
      stale|exit_after_run) ;;
      restart_before_status) if [[ -e "$HOME/polled" ]]; then write_status "$pid" "$VERSION" "${HOME:A}/unread.json"; fi ;;
      *)
        version="$VERSION"
        data_file="${HOME:A}/unread.json"
        [[ "$SCENARIO" != wrong_version ]] || version="other"
        [[ "$SCENARIO" != wrong_pid ]] || pid=1001
        [[ "$SCENARIO" != wrong_path ]] || data_file="/foreign.json"
        if [[ ! -e "$HOME/vanished" ]]; then write_status "$pid" "$version" "$data_file"; fi
        ;;
    esac
    : > "$HOME/polled"
    ;;
  *) exit 64 ;;
esac
