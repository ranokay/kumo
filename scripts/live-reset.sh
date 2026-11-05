#!/usr/bin/env bash
# Removes Kumo Dev's Drives and relaunches it, so a fresh Account Drive can
# answer waitUntilStable after the wedge in docs/testing.md.
set -euo pipefail

app="$HOME/Applications/Kumo Dev/Kumo.app"
executable="$app/Contents/MacOS/Kumo"
appex="$app/Contents/PlugIns/Kumo.appex"
container="$HOME/Library/Group Containers/2W2K6387KJ.group.dev.ranokay.kumo.dev"
accounts="$container/Accounts.json"

if [[ ! -x $executable ]]; then
  echo "live-reset: Kumo Dev is not installed at $app" >&2
  exit 1
fi

identifiers=("kumo-debug")
if [[ -e $accounts ]]; then
  if ! account_identifiers=$(jq -r 'if type == "array" then .[] else . end | objects | .domainIdentifier // empty' "$accounts"); then
    echo "live-reset: cannot read $accounts" >&2
    exit 1
  fi
  while IFS= read -r identifier; do
    if [[ -n $identifier ]]; then
      identifiers+=("$identifier")
    fi
  done <<<"$account_identifiers"
fi

# A removal launch adds kumo-debug again, so deduplicate the list and keep one
# launch per domain.
unique=()
for identifier in "${identifiers[@]}"; do
  duplicate=0
  if ((${#unique[@]} > 0)); then
    for seen in "${unique[@]}"; do
      if [[ $identifier == "$seen" ]]; then
        duplicate=1
        break
      fi
    done
  fi
  if ((duplicate == 0)); then
    unique+=("$identifier")
  fi
done
identifiers=("${unique[@]}")
account_count=$((${#identifiers[@]} - 1))

quit_app() {
  osascript -e 'tell application id "dev.ranokay.kumo.dev" to quit' >/dev/null 2>&1 || true
  for _ in $(seq 1 30); do
    if ! pgrep -f "$executable" >/dev/null; then
      return 0
    fi
    sleep 1
  done
  # A copy busy in a resume or transfer can ignore the Apple Event longer than
  # this command should wait, as LiveApp's own teardown allows for.
  pkill -f "$executable" 2>/dev/null || true
  pkill -f "$appex" 2>/dev/null || true
  sleep 2
  pkill -KILL -f "$executable" 2>/dev/null || true
  pkill -KILL -f "$appex" 2>/dev/null || true
  for _ in $(seq 1 10); do
    if ! pgrep -f "$executable" >/dev/null; then
      return 0
    fi
    sleep 1
  done
  echo "live-reset: Kumo Dev did not quit" >&2
  return 1
}

# 0 means the removal was confirmed, 1 means it failed, and 2 means the log
# never named either outcome.
await_removal() {
  local identifier=$1 start=$2 output
  for _ in $(seq 1 30); do
    output=$(
      /usr/bin/log show --info --start "$start" \
        --predicate 'subsystem == "dev.ranokay.kumo.dev" AND process == "Kumo"' \
        2>/dev/null || true
    )
    if [[ $output == *"remove domain done"* ]]; then
      return 0
    fi
    if [[ $output == *"remove domain failed"* ]]; then
      return 1
    fi
    sleep 2
  done
  return 2
}

# 0 means the debug Drive and every Account Drive returned, 1 means an
# Account resume failed, and 2 means the log never confirmed them.
wait_for_drives() {
  local start=$1 accounts=$2 output resumed
  for _ in $(seq 1 30); do
    output=$(
      /usr/bin/log show --info --start "$start" \
        --predicate 'subsystem == "dev.ranokay.kumo.dev" AND process == "Kumo"' \
        2>/dev/null || true
    )
    if [[ $output == *"app resume failed"* ]]; then
      return 1
    fi
    if [[ $output == *"debug drive added"* || $output == *"debug drive present"* ]]; then
      if ((accounts == 0)); then
        return 0
      fi
      resumed=$(grep -c 'app resumed an Account' <<<"$output" || true)
      if ((resumed >= accounts)); then
        return 0
      fi
    fi
    sleep 2
  done
  return 2
}

failed=()
unconfirmed=()
if ! quit_app; then
  echo "live-reset: Kumo Dev was still running; no Drive was removed" >&2
  exit 1
fi

for identifier in "${identifiers[@]}"; do
  # Separate this launch from the previous removal's log line.
  sleep 2
  start=$(date '+%Y-%m-%d %H:%M:%S')
  open -n "$app" --args --remove-domain "$identifier"
  if await_removal "$identifier" "$start"; then
    echo "live-reset: removed $identifier"
  else
    result=$?
    if ((result == 1)); then
      failed+=("$identifier")
      echo "live-reset: removal failed for $identifier" >&2
    else
      unconfirmed+=("$identifier")
      echo "live-reset: no removal log for $identifier within 60 seconds" >&2
    fi
  fi
  if ! quit_app; then
    echo "live-reset: Kumo Dev did not quit after $identifier" >&2
    exit 1
  fi
done

# The relaunch starts DebugDrive.start and resume, which adds kumo-debug and
# every Account's domain back as a fresh Drive.
sleep 2
start=$(date '+%Y-%m-%d %H:%M:%S')
open -n "$app"
for _ in $(seq 1 30); do
  if pgrep -f "$executable" >/dev/null; then
    break
  fi
  sleep 1
done
if ! pgrep -f "$executable" >/dev/null; then
  echo "live-reset: Kumo Dev did not relaunch" >&2
  exit 1
fi
if wait_for_drives "$start" "$account_count"; then
  :
else
  result=$?
  if ((result == 1)); then
    echo "live-reset: an Account resume failed; its Drive did not return" >&2
  else
    echo "live-reset: not every Drive returned within 60 seconds" >&2
  fi
  exit 1
fi

if ((${#failed[@]})); then
  echo "live-reset: removals failed for ${failed[*]}" >&2
  exit 1
fi
if ((${#unconfirmed[@]})); then
  echo "live-reset: removals unconfirmed for ${unconfirmed[*]}" >&2
  exit 1
fi

echo "live-reset: removed ${identifiers[*]} and relaunched Kumo Dev"
