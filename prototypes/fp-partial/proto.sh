#!/bin/zsh
# PROTOTYPE runner for the partial content experiments. Run without arguments for usage.
set -uo pipefail
ROOT=${0:A:h}; APP=$ROOT/out/KumoPartialProto.app; EXT=$APP/Contents/PlugIns/KumoPartialExt.appex
BIN=$APP/Contents/MacOS/KumoPartialProto; PROBE=$ROOT/out/probe
LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
SUBSYSTEM=dev.ranokay.kumoproto.switchoff

case ${1:-} in
install)
  $LSREG -f -R $APP; pluginkit -a $EXT; sleep 2
  pluginkit -m -v -p com.apple.fileprovider-nonui | grep $SUBSYSTEM || echo "(extension not registered)" ;;
uninstall)
  for d in $($BIN domains | awk '/userEnabled/ {print $1}'); do $BIN remove $d; done
  pluginkit -r $EXT; $LSREG -u $APP ;;
logs) /usr/bin/log show --last ${2:-5m} --style compact --predicate "subsystem == \"$SUBSYSTEM\"" ;;
fplogs) /usr/bin/log show --last ${2:-5m} --style compact --predicate "process == \"fileproviderd\" AND (eventMessage CONTAINS[c] \"partial\" OR eventMessage CONTAINS[c] \"materializ\")" ;;
# The extension's fetch lines since a time (HH:MM:SS today, default the last 2 minutes), shortened.
calls) if [[ -n ${2:-} ]]; then W=(--start "$(date +%Y-%m-%d) $2"); else W=(--last 2m); fi
  /usr/bin/log show $W --style compact --predicate "subsystem == \"$SUBSYSTEM\"" \
  | grep -E '#[0-9]+|materialized|enumerateChanges' | sed -E 's/^[0-9-]+ ([0-9:.]+) .*\[p\] /\1 /; s/ \(([0-9.]+ MiB)\+([0-9.]+ MiB)\)/ [\1+\2]/g' ;;
mark) date +%H:%M:%S ;;
# mpv (IINA's engine) playing a file in the background with no window, driven over its IPC socket.
mpv) mpv --vo=null --ao=null --input-ipc-server=/tmp/kumo-mpv.sock --term-status-msg='${time-pos}' "$2" > /tmp/kumo-mpv.log 2>&1 &
  echo "mpv pid $!" ;;
mpvcmd) echo "$2" | nc -U /tmp/kumo-mpv.sock ;;
mpvget) for k in ${@:2}; do printf '%s ' "$k"; echo "{\"command\":[\"get_property\",\"$k\"]}" | nc -U /tmp/kumo-mpv.sock; done ;;
stream) /usr/bin/log stream --style compact --predicate "subsystem == \"$SUBSYSTEM\"" ;;
ext-pid) pgrep -fl KumoPartialExt || echo "extension not running" ;;
evaluate) shift; for p in "$@"; do echo "== $p"; fileproviderctl evaluate "$p"; done ;;
dump) fileproviderctl dump $SUBSYSTEM.ext 2>&1 | head -${2:-80} ;;
probe) shift; $PROBE "$@" ;;
add|remove|domains|signal|url|show|policy|latency|rate|mode|version|keep|download|evict|materialized) $BIN "$@" ;;
*) echo "usage: proto.sh install | uninstall | logs [5m] | fplogs [5m] | stream | ext-pid | evaluate <path>... | dump [lines]"
   echo "       probe stat <path>... | probe ranges <path> | probe read <path> <offset> <length>"
   $BIN ;;
esac
