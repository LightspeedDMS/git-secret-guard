# shellcheck shell=bash
# ^ invariant sourced after tests/support/lib.sh and tests/support/claude_standin.sh by the tests of lib/scan/llm-run.sh and lib/scan/llm-cli/claude.sh
# ^ invariant every library call runs in a fresh bash under env -i GSG_ENV + EXTRA_ENV => no variable of the machine running the suite reaches the CLI

LR_DEADLINE_S=30
LR_POLL_TRIES=200
LR_POLL_STEP=0.05
LR_START_TRIES=1200
# ^ why a version limit of 6 s on Windows, not 1 s; a stop in a job's first second misses children forked after the tree walk (doc:rarities.md, F-N1)
# shellcheck disable=SC2034 # read by the tests sourcing this file
LR_SHORT_DEADLINE_S=2 LR_KILL_BOUND_S=10 LR_VERSION_LIMIT_S=$((TEST_IS_WINDOWS ? 6 : 1)) LR_VERSION_BOUND_S=$((TEST_IS_WINDOWS ? 13 : 8)) \
    LR_ABOVE_CAP_BYTES=1100000 LR_CHILD_SLEEP_S=300 \
    LR_ENV_HEAD='{"type":"result","subtype":"success","terminal_reason":"completed"' LR_ANSWER_EMPTY='{"findings":[],"exceptions":[]}' \
    LR_STORE_CAP_BYTES=16777216
LR_VERSION_N=0

# ^ invariant arg 2 sets LLM_RUN_VERSION_SECONDS, arg 3 replaces llm_cli_claude_classify's line ("-" = neither); lr_rel N ... = llm_run_chunk ... SECONDS+N
# ^ invariant LR_TICK_OVERRIDE in EXTRA_ENV replaces LLM_RUN_TICK_S (a bad value makes the poll sleep fail)
# shellcheck disable=SC2016 # the child shell expands its own positional parameters
LR_SCRIPT='set -u
source "$1/lib/core/common.sh" && source "$1/lib/core/proc.sh" && source "$1/lib/scan/llm-run.sh" &&
    source "$1/lib/scan/llm-cli/claude.sh" && load_settings "$1/settings" && gsg_os_fill || exit 99
if [ "$2" != - ]; then LLM_RUN_VERSION_SECONDS="$2"; fi
if [ -n "${LR_TICK_OVERRIDE:-}" ]; then LLM_RUN_TICK_S="$LR_TICK_OVERRIDE"; fi
if [ "$3" != - ]; then
    LR_FAKE="$3"
    llm_cli_claude_classify() { printf "%s\n" "$LR_FAKE"; }
fi
lr_rel() {
    local n="$1"
    shift
    llm_run_chunk "$@" "$((SECONDS + n))"
}
lr_armed() {
    local secs="$1" marker="$2" logs="$3" tries="$4" step="$5" job="${11}" i f armed seen=""
    shift 5
    llm_run_start "$@" "$((SECONDS + 3600))" || { printf "start rc %s\n" "$?"; return 0; }
    for ((i = 0; i < tries; i++)); do
        for f in "$logs"/*.log; do
            if [ -f "$f" ] && [[ $(<"$f") == *"$marker"* ]]; then seen=1; fi
        done
        if [ -n "$seen" ]; then break; fi
        sleep "$step" || break
    done
    if [ -z "$seen" ]; then printf "never started\n"; fi
    armed=$SECONDS
    llm_run_wait "$job" "$((SECONDS + secs))" || { printf "wait failed\n"; return 0; }
    llm_run_classify "$1" "$job" "$LLM_RUN_KILLED"
    printf "stop %s\n" "$((SECONDS - armed))"
}
shift 3
"$@"'

LR_WORK=""
LR_JOB=""
LR_REG=""

# ^ invariant lr_lib VERSION_SECS FAKE CMD... runs CMD with the runner, the adapter and the settings loaded; RC, OUT and ERR as run_cap sets them
lr_lib() { run_cap env -i "${GSG_ENV[@]}" "${EXTRA_ENV[@]}" "$TEST_RECORDED_BASH" -c "$LR_SCRIPT" _ "$SHARE" "$@"; }

# ^ invariant lr_prepare writes block.1 (first + row app/config.py line 2) into an empty private work dir; job.1 and the registry live there
lr_prepare() {
    LR_WORK="$SANDBOX/work"
    LR_JOB="$LR_WORK/job.1"
    LR_REG="$LR_WORK/registry"
    rm -rf -- "$LR_WORK" && (umask 077 && mkdir -- "$LR_WORK") || return 1
    printf '%s\n' '<<<DATA-q7t2>>>>' '=== app/config.py  [code]' '@@ -1,2 +1,3 @@' '    1     import os' \
        '    2  +  DB_HOST = "db1.corp.example"' '    3     PORT = 5432' '<<<END-DATA-q7t2>>>>' >"$LR_WORK/block.1"
}

# ^ invariant lr_run_bin BIN [SECONDS [FAKE]] runs one chunk of block.1 through BIN with the shipped prompt and schema, deadline SECONDS from now
lr_run_bin() {
    lr_lib - "${3--}" lr_rel "${2:-$LR_DEADLINE_S}" claude "$1" "$LR_WORK/block.1" "$SHARE/lib/scan/llm-prompt.md" \
        "$SHARE/lib/scan/llm-schema.json" "$LR_JOB" "$LR_REG"
}

# ^ order the stand-in's log holds MARKER before the SECONDS deadline is armed => no stop inside a job's first second (doc:rarities.md)
# ^ invariant lr_run_armed MARKER SECONDS prints the job's line and a last line stop <seconds since arming>; no MARKER => "never started" first
lr_run_armed() {
    lr_lib - - lr_armed "$2" "$1" "$CLAUDE_STANDIN_LOG" "$LR_START_TRIES" "$LR_POLL_STEP" claude "$CLAUDE_STANDIN_BIN" "$LR_WORK/block.1" \
        "$SHARE/lib/scan/llm-prompt.md" "$SHARE/lib/scan/llm-schema.json" "$LR_JOB" "$LR_REG"
}

# ^ invariant lr_version BIN [SECONDS] runs llm_cli_claude_version_ok on BIN with a fresh job dir in the work dir; needs lr_prepare first
lr_version() {
    LR_VERSION_N=$((LR_VERSION_N + 1))
    lr_lib "${2:--}" - llm_cli_claude_version_ok "$1" "$LR_WORK/version.$LR_VERSION_N" "$LR_REG"
}

# ^ invariant lr_chunk MODE [KEY=VALUE...] installs the stand-in, writes its scenario and runs one chunk through it
lr_chunk() {
    claude_standin_install && claude_standin_scenario "$@" && lr_prepare || return 1
    lr_run_bin "$CLAUDE_STANDIN_BIN"
}

# ^ invariant lr_expect LINE LABEL asserts the runner printed exactly LINE and returned 0
lr_expect() {
    assert_rc 0 "$2: exit status"
    assert_eq "$OUT" "$1" "$2"
}

# ^ invariant lr_raw LABEL EXIT CONTENT runs the raw mode with CONTENT as its stdout bytes (no newline added)
lr_raw() {
    mkdir -p -- "$SANDBOX/raw" && printf '%s' "$3" >"$SANDBOX/raw/$1" || return 1
    lr_chunk raw "exit=$2" "stdout=$SANDBOX/raw/$1"
}

# ^ invariant lr_standin_pid sets LR_SELF to the stand-in's own pid, from its one log name; rc 1 without exactly one log
lr_standin_pid() {
    local log
    log="$(claude_standin_one_log log)" || return 1
    LR_SELF="${log##*/}"
    LR_SELF="${LR_SELF%.log}"
}

# ^ invariant lr_gone PID LABEL polls (LR_POLL_TRIES x LR_POLL_STEP) until PID is gone, else fails the test
lr_gone() {
    local i
    for ((i = 0; i < LR_POLL_TRIES; i++)); do
        kill -0 "$1" 2>/dev/null || return 0
        sleep "$LR_POLL_STEP"
    done
    fail "$2: pid $1 still runs"
}

# ^ invariant lr_tree lists every path under the sandbox outside the work dir and the stand-in's log folder, the harness's own files left out
lr_tree() {
    (cd -- "$SANDBOX" && find . -path ./work -prune -o -path ./claude-log -prune -o -print) | LC_ALL=C sort |
        grep -v -x -e './.out' -e './.err' -e './.testout' -e './.fails' -e './.skip'
}
