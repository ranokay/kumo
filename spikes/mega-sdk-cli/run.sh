#!/bin/zsh
# usage: run.sh login | resume [--lru <nodes>] [--walk] | seed <folders> <files> | unseed | tree | quota
#        | stream <path | handle> <offset>:<length> ... [options] | serve <path | handle> <seconds> | logout
# Wraps MegaSpike in /usr/bin/time -l. login reads the test account from the keychain
# and passes it on stdin, so the password stays out of argv and the environment.
# MEGA_SDK=cmake runs the build that links the CMake and vcpkg SDK.
set -uo pipefail
# secinitd can't resolve an executable under ~/Downloads, and the sandboxed tool then dies at
# launch with SIGTRAP, so this runs a copy from a temporary directory.
RUN=$(mktemp -d); cp ${0:A:h}/out-cli${MEGA_SDK:+-$MEGA_SDK}/MegaSpike $RUN/
BIN=$RUN/MegaSpike; T=$(mktemp)
if [[ $1 == login ]]; then
  EMAIL=$(security find-generic-password -s kumo-test-mega | sed -n 's/.*"acct"<blob>="\(.*\)"/\1/p')
  { print -r -- $EMAIL; security find-generic-password -s kumo-test-mega -w; } | /usr/bin/time -l -o $T $BIN login
else
  /usr/bin/time -l -o $T $BIN "$@"
fi
STATUS=$?
grep -E 'real|maximum resident|peak memory' $T; rm -rf $T $RUN
exit $STATUS
