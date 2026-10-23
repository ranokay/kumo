#!/bin/zsh
# PROTOTYPE runner for the thumbnail experiments. Run without arguments for usage.
set -uo pipefail
ROOT=${0:A:h}; APP=$ROOT/out/KumoThumbProto.app; EXT=$APP/Contents/PlugIns/KumoThumbExt.appex
BIN=$APP/Contents/MacOS/KumoThumbProto
LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
SUBSYSTEM=dev.ranokay.kumoproto.switchoff

case ${1:-} in
install)
  $LSREG -f -R $APP; pluginkit -a $EXT; sleep 2
  pluginkit -m -v -p com.apple.fileprovider-nonui | grep $SUBSYSTEM || echo "(extension not registered)" ;;
uninstall)
  for d in $($BIN domains | awk '/userEnabled/ {print $1}'); do $BIN remove $d; done
  pluginkit -r $EXT; $LSREG -u $APP ;;
# Thumbnails through QuickLook's own service, at a chosen size, as Finder would ask for them.
ql-thumb) mkdir -p /tmp/kumo-ql; qlmanage -t -s ${3:-128} -o /tmp/kumo-ql "$2" 2>&1 | tail -3 ;;
ql-preview) qlmanage -p "$2" 2>&1 | tail -3 ;;
# Whether a file is a Placeholder: dataless files carry the SF_DATALESS flag ("dataless" in ls -lO).
state) shift; for p in "$@"; do ls -lO "$p" | awk '{print $5, $6, $NF}'; done ;;
logs) /usr/bin/log show --last ${2:-5m} --style compact --predicate "subsystem == \"$SUBSYSTEM\"" ;;
fplogs) /usr/bin/log show --last ${2:-5m} --style compact --predicate "process == \"fileproviderd\" AND eventMessage CONTAINS[c] \"thumbnail\"" ;;
stream) /usr/bin/log stream --style compact --predicate "subsystem == \"$SUBSYSTEM\"" ;;
ext-pid) pgrep -fl KumoThumbExt || echo "extension not running" ;;
evaluate) shift; for p in "$@"; do echo "== $p"; fileproviderctl evaluate "$p"; done ;;
dump) fileproviderctl dump $SUBSYSTEM.ext 2>&1 | head -${2:-80} ;;
storage) ls -la ~/Library/CloudStorage/ ;;
add|remove|domains|signal|url|show|mode|policy|pad|rate|version|images|rename|touch|download|evict) $BIN "$@" ;;
*) echo "usage: proto.sh install | uninstall | ql-thumb <path> [size] | ql-preview <path> | state <path>..."
   echo "       logs [5m] | fplogs [5m] | stream | ext-pid | evaluate <path>... | dump [lines] | storage"
   $BIN ;;
esac
