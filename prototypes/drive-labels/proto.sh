#!/bin/zsh
# PROTOTYPE runner for the Drive label experiments. Run without arguments for usage.
set -uo pipefail
ROOT=${0:A:h}
APP=$(print -l $ROOT/out/*.app(N) | head -1)
[[ -n $APP ]] || { echo "nothing built; run ./build.sh first"; exit 1; }
EXT=$APP/Contents/PlugIns/KumoLabelsExt.appex
BIN=$APP/Contents/MacOS/KumoLabelsProto
LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
SUBSYSTEM=dev.ranokay.kumoproto.labels

case ${1:-} in
install)
  $LSREG -f -R "$APP"; pluginkit -a "$EXT"; sleep 2
  pluginkit -m -v -p com.apple.fileprovider-nonui | grep $SUBSYSTEM || echo "(extension not registered)"
  ;;
uninstall)
  "$BIN" remove-all; pluginkit -r "$EXT"; $LSREG -u "$APP" ;;
storage) ls -la ~/Library/CloudStorage/ ;;
logs) /usr/bin/log show --last ${2:-5m} --style compact --predicate "subsystem == \"$SUBSYSTEM\"" ;;
fplogs) /usr/bin/log show --last ${2:-5m} --style compact --predicate "process == \"fileproviderd\" AND eventMessage CONTAINS[c] \"$SUBSYSTEM\"" ;;
add|add-hidden|remove|remove-all|domains) "$BIN" "$@" ;;
*) echo "usage: proto.sh install | uninstall | storage | logs [5m] | fplogs [5m]"
   echo "       add [-hidden] <identifier> <display name> | remove <identifier> | remove-all | domains" ;;
esac
