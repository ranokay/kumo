#!/bin/zsh
# PROTOTYPE runner. usage: proto.sh install | reset | republish | download-kept | logs | uninstall
set -uo pipefail
ROOT=${0:A:h}; APP=$ROOT/out/KumoBadgesProto.app; EXT=$APP/Contents/PlugIns/KumoBadgesExt.appex
BIN=$APP/Contents/MacOS/KumoBadgesProto
LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

case ${1:-} in
install)
  $LSREG -f -R $APP; pluginkit -a $EXT; sleep 2
  pluginkit -m -v -p com.apple.fileprovider-nonui | grep kumoproto || echo "(extension not registered)"
  $BIN add
  echo "If the Drive is new, turn on \"Kumo Badges Prototype\" in System Settings > General > Login Items & Extensions > File Providers."
  ;;
reset) $BIN reset ;;
republish) $BIN republish ;;
download-kept) $BIN download-kept ;;
logs) /usr/bin/log show --last ${2:-5m} --info --style compact --predicate 'subsystem == "dev.ranokay.kumoproto.badges"' ;;
uninstall)
  $BIN remove; pluginkit -r $EXT; $LSREG -u $APP ;;
# Exclusion experiments, see EXCLUDED.md
show|exclude-late|hide|unhide|block-upload|unblock-upload|rules|resolve-excluded|download|evict|signal) $BIN "$@" ;;
*) echo "usage: proto.sh install | reset | republish | download-kept | logs [5m] | uninstall"
   echo "       show [path] | exclude-late | hide | unhide | block-upload | unblock-upload <path> | rules on|off | resolve-excluded | download | evict <path>" ;;
esac
