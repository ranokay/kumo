#!/usr/bin/env bash
# Serialize live runs on this Mac. lockf holds a BSD file lock for the life of
# the command, so a process that exits releases it and no stale lock can block
# the next run. A sidecar names the holder's PID and worktree for waiters.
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
holder="$lock.holder"
mkdir -p "$(dirname "$lock")"

if [[ "${KUMO_LIVE_LOCKED:-0}" != "1" ]]; then
  deadline=$((SECONDS + timeout))
  while true; do
    lock_status=0
    /usr/bin/lockf -s -t 0 -k "$lock" true || lock_status=$?
    if ((lock_status == 0)); then
      break
    fi
    if ((lock_status != 75)); then
      echo "live tests: lockf failed with status $lock_status for $lock" >&2
      exit 1
    fi
    pid="$(awk '{print $1}' "$holder" 2>/dev/null || true)"
    worktree="$(cut -d' ' -f2- "$holder" 2>/dev/null || true)"
    pid="${pid:-unknown}"
    worktree="${worktree:-unknown}"
    if ((SECONDS >= deadline)); then
      echo "live tests: $worktree (pid $pid) held the live-test lock for $timeout seconds; giving up" >&2
      exit 1
    fi
    echo "live tests: waiting for $worktree (pid $pid) to release $lock"
    sleep 10
  done
  remaining=$((deadline - SECONDS))
  if ((remaining < 0)); then
    remaining=0
  fi
  export KUMO_LIVE_LOCKED=1
  status=0
  /usr/bin/lockf -s -t "$remaining" -k "$lock" "$0" "$timeout" "$@" || status=$?
  if ((status == 75)); then
    echo "live tests: the live-test lock did not free before the timeout" >&2
    exit 1
  fi
  exit "$status"
fi

cleanup() {
  rm -f "$holder"
}
trap cleanup EXIT INT TERM

printf '%s %s\n' "$$" "$PWD" >"$holder"
"$@"
