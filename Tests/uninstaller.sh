#!/bin/zsh
set -euo pipefail

repo="${0:A:h:h}"
root="$(mktemp -d)"
trap 'rm -rf "$root"' EXIT
export HOME="$root/home" CFFIXED_USER_HOME="$root/home" PATH="$root/bin:$PATH"
mkdir -p "$root/bin"
cat > "$root/bin/launchctl" <<'STUB'
#!/bin/zsh
case "$1" in
  print) print -u2 "lookup diagnostic"; exit "$LOOKUP_RESULT" ;;
  bootout) touch "$HOME/bootout"; print -u2 "bootout diagnostic"; exit "$BOOTOUT_RESULT" ;;
  *) exit 99 ;;
esac
STUB
cat > "$root/bin/defaults" <<'STUB'
#!/bin/zsh
touch "$HOME/defaults"
STUB
chmod +x "$root/bin/launchctl" "$root/bin/defaults"

name=macos-outlook-unread-menubar
agent="$HOME/Library/LaunchAgents/local.$name.plist"
app="$HOME/Applications/$name.app"
data="$HOME/Library/Application Support/$name"

check_uninstall() {
  export LOOKUP_RESULT="$1" BOOTOUT_RESULT="$2"
  local expected="$3" message="$4" result=0
  mkdir -p "${agent:h}" "$app" "$data"
  touch "$agent" "$app/old" "$data/status.json"
  rm -f "$HOME/bootout" "$HOME/defaults"
  zsh "$repo/uninstall.sh" >"$root/log" 2>&1 || result=$?
  if (( result != expected )) || ! grep -Fq "$message" "$root/log"; then
    cat "$root/log" >&2
    exit 1
  fi
  if (( expected == 0 )); then
    [[ ! -e "$agent" && ! -e "$app" && ! -e "$data" && -e "$HOME/defaults" ]]
  else
    [[ -f "$agent" && -f "$app/old" && -f "$data/status.json" && ! -e "$HOME/defaults" ]]
  fi
  if (( LOOKUP_RESULT == 0 )); then
    [[ -e "$HOME/bootout" ]]
  else
    [[ ! -e "$HOME/bootout" ]]
  fi
}

check_uninstall 77 0 77 "lookup diagnostic"
check_uninstall 113 0 0 "Removed"
check_uninstall 0 5 1 "bootout diagnostic"
check_uninstall 0 0 0 "Removed"

# Start an uninstall while the real installer holds the lock during compilation.
export UNINSTALLER="$repo/uninstall.sh" LOOKUP_RESULT=0 BOOTOUT_RESULT=0
cat > "$root/bin/swiftc" <<'STUB'
#!/bin/zsh
result=0
"$UNINSTALLER" > "$HOME/concurrent.log" 2>&1 || result=$?
print -r -- "$result" > "$HOME/concurrent-result"
exit 1
STUB
chmod +x "$root/bin/swiftc"
mkdir -p "${agent:h}" "$app" "$data"
touch "$agent" "$app/old" "$data/status.json" "$HOME/unread.json"
rm -f "$HOME/bootout" "$HOME/defaults"
if "$repo/install.sh" "$HOME/unread.json" > "$root/build.log" 2>&1; then exit 1; fi
[[ -f "$HOME/concurrent-result" && "$(<"$HOME/concurrent-result")" == 1 ]]
grep -q 'in progress' "$HOME/concurrent.log"
[[ -f "$agent" && -f "$app/old" && -f "$data/status.json" && ! -e "$HOME/bootout" && ! -e "$HOME/defaults" ]]
print "5 uninstall scenarios passed"
