#!/usr/bin/env bash
# ^ invariant #190 started by an ephemeral task of bin/gsg-system.ps1 as an account of the machine; args OUT NONCE SCRIPT ARGS...
# ^ invariant OUT = begin NONCE, the stdout of bash SCRIPT ARGS, end NONCE STATUS; a frame without its end line is no answer
# ^ security set -C opens OUT as a new file => a file or link another process put there first ends the worker
set -u
out="$1" nonce="$2"
shift 2
set -C
exec >"$out" || exit 1
printf 'begin %s\n' "$nonce" || exit 1
rc=0
/usr/bin/bash --norc --noprofile "$@" </dev/null 2>/dev/null || rc=$?
printf '\nend %s %s\n' "$nonce" "$rc"
