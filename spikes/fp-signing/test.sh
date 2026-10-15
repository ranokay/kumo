#!/bin/zsh
# usage: test.sh <adhoc|team> [--remove]
V=$1; APP=${0:A:h}/out-$V/FPSpike-$V.app; EXT=$APP/Contents/PlugIns/FPSpikeExt.appex
LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
if [[ ${2:-} == --remove ]]; then
  $APP/Contents/MacOS/FPSpike --remove; pluginkit -r $EXT; $LSREG -u $APP; exit
fi
$LSREG -f -R $APP; pluginkit -a $EXT; sleep 3
echo "== pluginkit"; pluginkit -m -v -p com.apple.fileprovider-nonui | grep fpspike || echo "(not registered)"
echo "== add domain"; timeout 60 $APP/Contents/MacOS/FPSpike; echo "exit=$?"
sleep 5
echo "== CloudStorage"; ls ~/Library/CloudStorage | grep -i spike || echo "(no domain folder)"
D=$(ls -d ~/Library/CloudStorage/*FPSpike* 2>/dev/null | grep -i $V | head -1)
if [[ -n $D ]]; then
  echo "== list $D"; timeout 30 ls -lO $D
  echo "== read (hydrate)"; timeout 30 cat $D/hello.txt; echo "cat exit=$?"
  ls -lO $D/hello.txt
fi
echo "== logs"; /usr/bin/log show --last 3m --style compact --predicate 'subsystem == "dev.ranokay.fpspike" OR (process == "fileproviderd" AND eventMessage CONTAINS[c] "fpspike")' 2>/dev/null | tail -25
