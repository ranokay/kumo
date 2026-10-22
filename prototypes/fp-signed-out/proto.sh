#!/bin/zsh
# PROTOTYPE runner for the signed-out experiments. Run without arguments for usage.
set -uo pipefail
ROOT=${0:A:h}; APP=$ROOT/out/KumoSignedOutProto.app; EXT=$APP/Contents/PlugIns/KumoSignedOutExt.appex
BIN=$APP/Contents/MacOS/KumoSignedOutProto
LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
SUBSYSTEM=dev.ranokay.kumoproto.signedout

case ${1:-} in
install)
  $LSREG -f -R $APP; pluginkit -a $EXT; sleep 2
  pluginkit -m -v -p com.apple.fileprovider-nonui | grep $SUBSYSTEM || echo "(extension not registered)"
  $BIN add
  echo "If the Drive is new, turn on \"Kumo Signed-out Prototype\" in System Settings > General > Login Items & Extensions > File Providers."
  ;;
uninstall)
  $BIN remove remove-all; pluginkit -r $EXT; $LSREG -u $APP ;;
reinstall-domain) $BIN add ;;
logs) /usr/bin/log show --last ${2:-5m} --style compact --predicate "subsystem == \"$SUBSYSTEM\"" ;;
fplogs) /usr/bin/log show --last ${2:-5m} --style compact --predicate "process == \"fileproviderd\" AND eventMessage CONTAINS[c] \"$SUBSYSTEM\"" ;;
stream) /usr/bin/log stream --style compact --predicate "subsystem == \"$SUBSYSTEM\"" ;;
kill-ext) pkill -f KumoSignedOutExt && echo "killed extension" || echo "extension not running" ;;
evaluate) shift; for p in "$@"; do echo "== $p"; fileproviderctl evaluate "$p"; done ;;
add|remove|auth-fail|signal-resolved|disconnect|reconnect|domains|root|signal|reset|download|evict|stabilize|show|cat) $BIN "$@" ;;
*) echo "usage: proto.sh install | uninstall | reinstall-domain | logs [5m] | fplogs [5m] | stream | kill-ext | evaluate <path>..."
   echo "       auth-fail on|off | signal-resolved | disconnect [--temporary] [reason] | reconnect"
   echo "       remove preserve-dirty|preserve-downloaded|remove-all | domains | root | signal | reset"
   echo "       download <path> | evict <path> | stabilize | show | cat <path>   (paths relative to the Drive root)" ;;
esac
