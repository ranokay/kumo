#!/bin/zsh
# PROTOTYPE runner for the search experiments. Run without arguments for usage.
set -uo pipefail; zmodload zsh/datetime
ROOT=${0:A:h}; APP=$ROOT/out/KumoSearchProto.app; EXT=$APP/Contents/PlugIns/KumoSearchExt.appex
BIN=$APP/Contents/MacOS/KumoSearchProto
LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
SUBSYSTEM=dev.ranokay.kumoproto.switchoff

# What Spotlight returns for a name: by file name, and by display name, which is what Finder's search matches.
spot() {
  { mdfind -name "$1"; mdfind "kMDItemDisplayName == '*$1*'c"; } 2>/dev/null | grep CloudStorage/KumoSearchProto | sort -u
}

# Polls Spotlight every 0.25 s until a name appears (found) or disappears (gone), and prints how long it took.
until_state() {
  local want=$1 needle=$2 limit=${3:-300} start=$EPOCHREALTIME now hits
  while true; do
    hits=$(spot $needle)
    now=$EPOCHREALTIME
    if [[ $want == found && -n $hits ]] || [[ $want == gone && -z $hits ]]; then
      printf '%s %s %s after %.2f s\n' $(date +%T) $needle $want $(( now - start )); [[ -n $hits ]] && echo $hits; return 0
    fi
    if (( now - start > limit )); then printf '%s %s still not %s after %d s\n' $(date +%T) $needle $want $limit; return 1; fi
    sleep 0.25
  done
}

case ${1:-} in
install)
  $LSREG -f -R $APP; pluginkit -a $EXT; sleep 2
  pluginkit -m -v -p com.apple.fileprovider-nonui | grep $SUBSYSTEM || echo "(extension not registered)" ;;
uninstall)
  for d in $($BIN domains | awk '/userEnabled/ {print $1}'); do $BIN remove $d; done
  pluginkit -r $EXT; $LSREG -u $APP ;;
find) shift; for n in "$@"; do echo "== $n"; spot $n; done ;;
until-found) until_state found $2 ${3:-300} ;;
until-gone) until_state gone $2 ${3:-300} ;;
logs) /usr/bin/log show --last ${2:-5m} --style compact --predicate "subsystem == \"$SUBSYSTEM\"" ;;
fplogs) /usr/bin/log show --last ${2:-5m} --style compact --predicate "process == \"fileproviderd\" AND eventMessage CONTAINS[c] \"$SUBSYSTEM\"" ;;
stream) /usr/bin/log stream --style compact --predicate "subsystem == \"$SUBSYSTEM\"" ;;
ext-pid) pgrep -fl KumoSearchExt || echo "extension not running" ;;
evaluate) shift; for p in "$@"; do echo "== $p"; fileproviderctl evaluate "$p"; done ;;
dump) fileproviderctl dump $SUBSYSTEM.ext 2>&1 | head -${2:-80} ;;
storage) ls -la ~/Library/CloudStorage/ ;;
add|remove|domains|signal|url|walk|evict|download|cloud-add|cloud-rename|cloud-delete|show) $BIN "$@" ;;
*) echo "usage: proto.sh install | uninstall | find <name>... | until-found <name> [s] | until-gone <name> [s]"
   echo "       logs [5m] | fplogs [5m] | stream | ext-pid | evaluate <path>... | dump [lines] | storage"
   $BIN ;;
esac
