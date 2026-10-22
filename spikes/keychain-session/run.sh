#!/bin/zsh
# usage: run.sh <variant> <mode> <op> [flags]   (see src/main.swift)
# Runs the variant's executable directly, so output reaches the terminal. A 20 s timeout stops a
# run that hangs on a keychain dialog; exit 124 means it timed out.
V=$1; shift
timeout 20 ${0:A:h}/out/$V/KCSpike.app/Contents/MacOS/KCSpike "$@"
S=$?; [[ $S -le 1 ]] || echo "exit=$S"
exit $S
