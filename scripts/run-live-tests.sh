#!/usr/bin/env bash
# One live run: take the lock, build and install Kumo Dev from this worktree,
# run the live suite once, save its log window beside its results.
set -euo pipefail
script_dir="$(cd "$(dirname "$0")" && pwd)"
cd "$script_dir/.."

usage() {
  echo "usage: mise run live-tests [-- [--release-gate] [--only OPEN-1,FEED]]" >&2
  exit 2
}

# --only takes scenario IDs and areas from docs/testing.md, comma-separated.
# Keep this registry in step with the .scenario() IDs in LiveTests.
known_scenarios=(
  OPEN-1 OPEN-2 OPEN-3
  BROWSE-6 BROWSE-7
  FEED-1 FEED-2 FEED-3 FEED-4 FEED-5 FEED-14
  UPLOAD-1 UPLOAD-2 UPLOAD-3 UPLOAD-4 UPLOAD-6 UPLOAD-7 UPLOAD-8 UPLOAD-11 UPLOAD-13 UPLOAD-18
  TRANSFER-2 TRANSFER-4 TRANSFER-5
  MOVE-1 MOVE-2 MOVE-3
  CONF-1 CONF-2 CONF-7 CONF-8 CONF-9 CONF-10 CONF-11 CONF-12 CONF-13
  GFX-5 GFX-7
  NOTIF-5
  STREAM-6 STREAM-7
)
# THUMB names no live scenario: its rows are Logic and Extension. It stays in
# the list so `--only ... ,THUMB` from a change near images is accepted.
known_areas=(OPEN BROWSE FEED UPLOAD TRANSFER MOVE CONF GFX THUMB NOTIF STREAM)
release_gate=0
scenarios=()
arguments=("$@")
index=0
while ((index < ${#arguments[@]})); do
  case "${arguments[index]}" in
    --release-gate) release_gate=1 ;;
    --only)
      index=$((index + 1))
      ((index < ${#arguments[@]})) || usage
      IFS=',' read -r -a scenarios <<<"${arguments[index]}"
      ((${#scenarios[@]} > 0)) || usage
      for scenario in "${scenarios[@]}"; do
        [[ "$scenario" =~ ^[A-Z]+(-[0-9]+)?$ ]] || usage
        case " ${known_scenarios[*]} " in
          *" $scenario "*) ;;
          *)
            case " ${known_areas[*]} " in
              *" $scenario "*) ;;
              *)
                echo "live tests: --only names no live scenario or area: $scenario" >&2
                usage
                ;;
            esac
            ;;
        esac
      done
      ;;
    *) usage ;;
  esac
  index=$((index + 1))
done

# The whole run, including the build and the install, is one live run. The
# release gate's long measurement scenarios get a longer lock.
if [[ "${KUMO_LIVE_LOCKED:-0}" != "1" ]]; then
  lock_seconds=1800
  if ((release_gate == 1)); then
    lock_seconds=7200
  fi
  exec "$script_dir/with-live-lock.sh" "$lock_seconds" "$script_dir/run-live-tests.sh" "$@"
fi

scripts/build-mega-sdk.sh
xcodegen generate
mkdir -p build/logs

run_id="$(date -u +%Y-%m-%dT%H-%M-%SZ)-live"
results="build/live/$run_id"
mkdir -p "$results"
if ((release_gate == 1)); then
  gate_json=true
else
  gate_json=false
fi
if ((${#scenarios[@]} > 0)); then
  scenarios_json="$(printf '%s\n' "${scenarios[@]}" | jq -R . | jq -s -c .)"
else
  scenarios_json=null
fi
jq -n \
  --arg runID "$run_id" \
  --arg resultsDirectory "$PWD/$results" \
  --argjson releaseGate "$gate_json" \
  --arg accountService "kumo-test-mega" \
  --argjson scenarios "$scenarios_json" \
  '{runID: $runID, resultsDirectory: $resultsDirectory, releaseGate: $releaseGate, accountService: $accountService, scenarios: $scenarios}' \
  >build/live/run.json

: >build/logs/xcodebuild-kumo-dev.log
xcodebuild -project Kumo.xcodeproj -scheme "Kumo Dev" -configuration Debug \
  -derivedDataPath build/DerivedData/KumoDev build 2>&1 | tee -a build/logs/xcodebuild-kumo-dev.log

# The live suite uses the test CLI as a second writer.
: >build/logs/xcodebuild-cli.log
xcodebuild -project Kumo.xcodeproj -scheme kumo-mega -configuration Debug \
  -derivedDataPath build/DerivedData/CLI build 2>&1 | tee -a build/logs/xcodebuild-cli.log

install_dir="$HOME/Applications/Kumo Dev"
mkdir -p "$install_dir"
# Replace only the app under test; the folder's other contents stay.
rm -rf "$install_dir/Kumo.app"
ditto build/DerivedData/KumoDev/Build/Products/Debug/Kumo.app "$install_dir/Kumo.app"
echo "live tests: installed $install_dir/Kumo.app"

# fileproviderd keeps the previous extension process across an app reinstall.
# Stop only Kumo Dev's app and extension, so every scenario runs this build.
pkill -f "$install_dir/Kumo.app/Contents/MacOS/Kumo" 2>/dev/null || true
pkill -f "$install_dir/Kumo.app/Contents/PlugIns/Kumo.appex" 2>/dev/null || true
sleep 2

start_stamp="$(date '+%Y-%m-%d %H:%M:%S')"
# Crash reports newer than this marker belong to this run.
touch "$results/started"
status=0
: >build/logs/xcodebuild-live-tests.log
xcodebuild -project Kumo.xcodeproj -scheme KumoLiveTests -configuration Debug \
  -derivedDataPath build/DerivedData/LiveTests -destination 'platform=macOS' \
  test 2>&1 | tee -a build/logs/xcodebuild-live-tests.log || status=$?
end_stamp="$(date '+%Y-%m-%d %H:%M:%S')"

if [[ -e "$results/wait-unanswered" ]]; then
  echo "live tests: the first wait until stable went unanswered; run \`mise run live-reset\`, then repeat the live run" >&2
fi

log_file="$results/kumo-window.log"
# Kumo Dev is selected by its subsystem, not its process name: the user's Kumo
# runs under the same name and must never appear in a test's results.
log_status=0
/usr/bin/log show --info --start "$start_stamp" --end "$end_stamp" \
  --predicate 'subsystem == "dev.ranokay.kumo.dev" OR process == "fileproviderd"' \
  >"$log_file" || log_status=$?
chmod 600 "$log_file" 2>/dev/null || true
if ((log_status != 0)); then
  echo "live tests: log show failed with status $log_status" >&2
  status=1
fi

# A crash ends Kumo Dev as a quit does, so a scenario that only waits for the
# process to exit passes through one. Each crash report Kumo Dev or its
# extension wrote during the run is copied beside the results and fails it.
# The user's Kumo shares the process name, so the bundle ID tells them apart.
sleep 3
crashes=()
while IFS= read -r -d '' report; do
  if head -n 1 "$report" | grep -q '"bundleID":"dev\.ranokay\.kumo\.dev'; then
    cp "$report" "$results/"
    crashes+=("${report##*/}")
  fi
done < <(find "$HOME/Library/Logs/DiagnosticReports" -maxdepth 1 -name '*.ips' \
  -newer "$results/started" -print0)
if ((${#crashes[@]} > 0)); then
  echo "live tests: Kumo Dev crashed during the run: ${crashes[*]}" >&2
  status=1
fi

# The password reaches Kumo Dev in the debug frame and must not be logged. Only
# Kumo Dev's own subsystem lines count; fileproviderd is not Kumo Dev.
password_file=""
cleanup_password() {
  if [[ -n "$password_file" ]]; then
    rm -f "$password_file"
  fi
}
trap cleanup_password EXIT INT TERM
password_file="$(mktemp "${TMPDIR:-/tmp}/kumo-live-password.XXXXXX")"
chmod 600 "$password_file"
probe="$(/usr/bin/security find-generic-password -s kumo-test-mega -g 2>&1 || true)"
if [[ "$probe" =~ password:\ 0x([0-9a-fA-F]+) ]]; then
  printf '%s' "${BASH_REMATCH[1]}" | /usr/bin/xxd -r -p >"$password_file"
else
  /usr/bin/security find-generic-password -s kumo-test-mega -w | tr -d '\n' >"$password_file"
fi
if [[ -s "$password_file" ]] &&
  grep -F -f "$password_file" "$log_file" |
  grep -F "dev.ranokay.kumo.dev:" >/dev/null; then
  echo "live tests: the test account password appears in Kumo Dev's log lines" >&2
  rm -f "$log_file"
  status=1
fi

echo "live tests: results $PWD/$results"
echo "live tests: log $PWD/$log_file"
if ((status != 0)); then
  echo "live tests: the live suite failed; no test was retried" >&2
  exit "$status"
fi
