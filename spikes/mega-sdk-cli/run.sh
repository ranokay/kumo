#!/bin/zsh
# usage: run.sh login | resume [--lru <nodes>] [--walk] | seed <folders> <files> | unseed | logout
# Wraps MegaSpike in /usr/bin/time -l. login reads the test account from the keychain
# and passes it on stdin, so the password stays out of argv and the environment.
set -uo pipefail
BIN=${0:A:h}/out-cli/MegaSpike; T=$(mktemp)
if [[ $1 == login ]]; then
  EMAIL=$(security find-generic-password -s kumo-test-mega | sed -n 's/.*"acct"<blob>="\(.*\)"/\1/p')
  { print -r -- $EMAIL; security find-generic-password -s kumo-test-mega -w; } | /usr/bin/time -l -o $T $BIN login
else
  /usr/bin/time -l -o $T $BIN "$@"
fi
STATUS=$?
grep -E 'real|maximum resident|peak memory' $T; rm -f $T
exit $STATUS
