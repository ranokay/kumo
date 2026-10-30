#!/usr/bin/env bash
# Serialize live runs on this Mac. The holder file names its PID and worktree so
# a second session can say who it is waiting for.
#
# Usage: with-live-lock.sh <timeout-seconds> <command> [args...]
set -euo pipefail

if [[ $# -lt 2 ]]; then
  echo "usage: $0 <timeout-seconds> <command> [args...]" >&2
  exit 2
fi

timeout="$1"
shift
lock="$HOME/Library/Caches/dev.ranokay.kumo/live.lock"
holder="$lock/holder"
mkdir -p "$(dirname "$lock")"

deadline=$((SECONDS + timeout))
announced=0
while ! mkdir "$lock" 2>/dev/null; do
  pid="unknown"
  worktree="unknown"
  if [[ -f "$holder" ]]; then
    # PID first, so a worktree path containing spaces stays in one field.
    read -r pid worktree <"$holder" || true
  fi
  if [[ "$pid" =~ ^[0-9]+$ ]] && ! kill -0 "$pid" 2>/dev/null; then
    echo "live tests: clearing the lock left by dead pid $pid ($worktree)"
    rm -rf "$lock"
    continue
  fi
  if ((SECONDS >= deadline)); then
    echo "live tests: $worktree (pid $pid) held the live-test lock for $timeout seconds; giving up" >&2
    exit 1
  fi
  if ((announced == 0)); then
    echo "live tests: waiting for $worktree (pid $pid) to release $lock"
    announced=1
  fi
  sleep 10
done

cleanup() {
  rm -rf "$lock"
}
trap cleanup EXIT INT TERM

printf '%s %s\n' "$$" "$PWD" >"$holder"
"$@"
