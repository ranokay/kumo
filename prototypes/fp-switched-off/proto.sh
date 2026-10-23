#!/bin/zsh
# PROTOTYPE runner for the switched-off experiments. Run without arguments for usage.
set -uo pipefail
ROOT=${0:A:h}; APP=$ROOT/out/KumoSwitchProto.app; EXT=$APP/Contents/PlugIns/KumoSwitchExt.appex
BIN=$APP/Contents/MacOS/KumoSwitchProto
LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
SUBSYSTEM=dev.ranokay.kumoproto.switchoff

case ${1:-} in
install)
  $LSREG -f -R $APP; pluginkit -a $EXT; sleep 2
  pluginkit -m -v -p com.apple.fileprovider-nonui | grep $SUBSYSTEM || echo "(extension not registered)" ;;
uninstall)
  for d in $($BIN domains | awk '/userEnabled/ {print $1}'); do $BIN remove $d remove-all; done
  pluginkit -r $EXT; $LSREG -u $APP ;;
election) pluginkit -m -v -p com.apple.fileprovider-nonui | grep $SUBSYSTEM ;;
storage) ls -la ~/Library/CloudStorage/ ;;
logs) /usr/bin/log show --last ${2:-5m} --style compact --predicate "subsystem == \"$SUBSYSTEM\"" ;;
fplogs) /usr/bin/log show --last ${2:-5m} --style compact --predicate "process == \"fileproviderd\" AND eventMessage CONTAINS[c] \"$SUBSYSTEM\"" ;;
stream) /usr/bin/log stream --style compact --predicate "subsystem == \"$SUBSYSTEM\"" ;;
ext-pid) pgrep -fl KumoSwitchExt || echo "extension not running" ;;
evaluate) shift; for p in "$@"; do echo "== $p"; fileproviderctl evaluate "$p"; done ;;
dump) fileproviderctl dump $SUBSYSTEM.ext 2>&1 | head -${2:-80} ;;
snapshot)
  # One phase's readings: what the app is told, what is on disk, and the state of each item that matters.
  echo "### snapshot ${2:-} at $(date +%T)"
  $BIN domains; pgrep -fl KumoSwitchExt | awk '{print "extension pid", $1}' || echo "extension not running"
  fileproviderctl dump $SUBSYSTEM.ext 2>&1 | grep -E '^domain:|user-disabled|enabled|process observed' | sed 's/\x1b\[[0-9;]*m//g'
  ls ~/Library/CloudStorage/ | grep KumoSwitch
  for d in ~/Library/CloudStorage/KumoSwitchProto-*(N/); do
    echo "== ${d:t}"
    for f in Kept/read-me.txt Kept/edit-me.txt Kept/open-me.txt Waiting/refused.txt Waiting/held.txt; do
      [[ -e $d/$f ]] || continue
      printf '%-20s ' $f; fileproviderctl evaluate $d/$f 2>&1 | grep -E '^\s*(isDownloaded|isUploaded|isUploading|isSyncPaused|uploadingError|downloadingError) ' | tr -s ' ' | tr '\n' ' '; echo
    done
  done
  for d in $($BIN domains | awk '/userEnabled/ {print $1}'); do $BIN pending $d; done ;;
add|remove|domains|watch|url|signal|signal-resolved|stabilize|pending|download|evict|refuse|hold|cloud-edit|show|cat) $BIN "$@" ;;
*) echo "usage: proto.sh install | uninstall | election | storage | logs [5m] | fplogs [5m] | stream | ext-pid | evaluate <path>... | dump [lines]"
   $BIN ;;
esac
