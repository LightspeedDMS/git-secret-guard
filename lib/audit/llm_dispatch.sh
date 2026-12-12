# shellcheck shell=bash disable=SC2034 # the job, cause and done tables are read by lib/audit/llm.sh
# ^ invariant CLI only; one job per chunk, each chunk holds one unit; doc:docs/audit.md#the-llm-pass

AUDIT_LLM_PARALLEL=4
# ^ invariant job j = chunk AUDIT_LLM_JOB_N[j] of payload dir AUDIT_LLM_JOB_DIR[j] of unit AUDIT_LLM_JOB_UNIT[j]; key = its checkpoint key
AUDIT_LLM_JOB_UNIT=()
AUDIT_LLM_JOB_DIR=()
AUDIT_LLM_JOB_N=()
AUDIT_LLM_JOB_KEY=()
# ^ invariant AUDIT_LLM_CAUSE[k] or [k n] = the first reason unit k or its chunk n is not checked; AUDIT_LLM_STOP = the cause ending dispatch, empty = none
declare -gA AUDIT_LLM_CAUSE=()
AUDIT_LLM_STOP=""
# ^ invariant AUDIT_LLM_DONE[key] = 1 for every key with a valid line in chunks.jsonl; AUDIT_LLM_CKPT = its folder
declare -gA AUDIT_LLM_DONE=()
AUDIT_LLM_CKPT=""
AUDIT_LLM_SIG=""
declare -gA AUDIT_LLM_RUN_PID=() AUDIT_LLM_RUN_PGID=() AUDIT_LLM_RUN_END=()
# ^ coupled lib/scan/llm-verdict.sh:_llm_verdict_collect writes resolved records of ten fields; a line keeps eight (no raw path, no row)
AUDIT_LLM_JQ_RECORDS='try fromjson catch empty | select(type == "object" and (.key | type) == "string" and (.records | type) == "array")
    | select(.records | all(type == "array" and length == 8 and all(type == "string")))'

# ^ invariant args = unit, cause text, chunk (none = the whole unit); the first cause of a unit or a chunk wins
audit_llm_cause() {
    local id="$1"
    if [ -n "${3:-}" ]; then id="$1 $3"; fi
    if [ -z "${AUDIT_LLM_CAUSE[$id]:-}" ]; then AUDIT_LLM_CAUSE["$id"]="$2"; fi
}

# ^ invariant sets AUDIT_LLM_SIG = adapter, its argv (model and effort) and the digest of the three pinned assets; with the chunk they decide an answer
audit_llm_signature() {
    local sums
    LLM_CLI_ARGV=()
    llm_run_call "$LLM_SCAN_CLI" argv "$LLM_SCAN_PROMPT" "$LLM_SCAN_SCHEMA" || return 1
    sums="$(cat -- "$LLM_SCAN_PROMPT" "$LLM_SCAN_CATALOGUE" "$LLM_SCAN_SCHEMA" | sha256sum)" || return 1
    AUDIT_LLM_SIG="$LLM_SCAN_CLI ${LLM_CLI_ARGV[*]} ${sums%% *}"
}

# ^ invariant args = payload dir, chunk; REPLY = the checkpoint key; header (the allow descriptions) and body, never the random delimiter
audit_llm_chunk_key() {
    local sum
    sum="$({ printf '%s\n' "$AUDIT_LLM_SIG" && cat -- "$1/header" && printf '\0' && cat -- "$1/body.$2"; } | sha256sum)" || return 1
    REPLY="${sum%% *}"
    [[ $REPLY =~ ^[0-9a-f]{64}$ ]]
}

# ^ security owner-only folders and file; a link at any level is refused => the records (values the model cited) never land outside the state dir
# ^ invariant sets AUDIT_LLM_CKPT = <state dir>/scan/<sha256 of the common dir> and reads its done keys; rc 1 = it cannot be used (a gap, nothing is sent)
audit_llm_ckpt_open() {
    local state common sum d key
    AUDIT_LLM_DONE=()
    state="$(state_dir_path)" && common="$(git rev-parse --path-format=absolute --git-common-dir)" || return 1
    sum="$(printf '%s' "$common" | sha256sum)" || return 1
    AUDIT_LLM_CKPT="$state/scan/${sum%% *}"
    for d in "$state" "$state/scan" "$AUDIT_LLM_CKPT"; do
        if [ -L "$d" ]; then return 1; fi
        if [ ! -d "$d" ]; then (umask 077 && mkdir -- "$d") || return 1; fi
    done
    if [ -L "$AUDIT_LLM_CKPT/chunks.jsonl" ]; then return 1; fi
    if [ ! -f "$AUDIT_LLM_CKPT/chunks.jsonl" ]; then return 0; fi
    "$JQ_BIN" -rR "$AUDIT_LLM_JQ_RECORDS | .key" "$AUDIT_LLM_CKPT/chunks.jsonl" >"$AUDIT_WORK/llm-done" 2>/dev/null || return 1
    while IFS= read -r key; do
        if [[ $key =~ ^[0-9a-f]{64}$ ]]; then AUDIT_LLM_DONE["$key"]=1; fi
    done <"$AUDIT_WORK/llm-done"
}

# ^ invariant --fresh drops only this repository's chunks.jsonl; a link is never followed (audit_llm_ckpt_open refused it)
audit_llm_ckpt_drop() {
    rm -f -- "$AUDIT_LLM_CKPT/chunks.jsonl" || return 1
    AUDIT_LLM_DONE=()
}

# ^ order line built in a temporary file before the append under the lock => a reader sees a whole line or a torn last one; jq skips a torn one
# ^ invariant args = key, resolved records file; a torn last line gets its LF first => the new line never joins it
_audit_llm_ckpt_save() {
    local key="$1" file="$AUDIT_LLM_CKPT/chunks.jsonl" tmp="$AUDIT_WORK/llm-line.$1" f i last="" rc=0
    local LLM_LOCK_DIR="$AUDIT_LLM_CKPT/chunks.lock" LLM_LOCK_HELD=0
    local -a fields=() kept=()
    while IFS= read -r -d '' f; do fields+=("$f"); done <"$2"
    [ "$((${#fields[@]} % 10))" -eq 0 ] || return 1
    # ^ invariant keep fields 0 and 2 to 8 of each record (raw path 1 and row 9 dropped) => every kept field is wire text, valid UTF-8 for jq
    for ((i = 0; i < ${#fields[@]}; i += 10)); do kept+=("${fields[i]}" "${fields[@]:i+2:7}"); done
    # shellcheck disable=SC2016 # jq program, not shell
    "$JQ_BIN" -cn --arg key "$key" '{key: $key, records: ($ARGS.positional | [range(0; length; 8) as $i | .[$i:$i + 8]])}' \
        --args "${kept[@]}" >"$tmp" 2>/dev/null || return 1
    llm_lock_take || return 1
    if [ -s "$file" ]; then last="$(tail -c 1 -- "$file" | od -An -c)" || rc=1; fi
    if [ "$rc" -eq 0 ] && [ -n "$last" ] && [[ $last != *'\n'* ]]; then printf '\n' >>"$file" || rc=1; fi
    if [ "$rc" -eq 0 ]; then (umask 077 && cat -- "$tmp" >>"$file") || rc=1; fi
    llm_lock_release || rc=1
    rm -f -- "$tmp"
    return "$rc"
}

# ^ invariant args = the merge's snapshot of chunks.jsonl; prints key, line number and eight fields, each NUL-terminated, for every record of every valid line
audit_llm_ckpt_records() {
    # shellcheck disable=SC2016 # jq program, not shell
    "$JQ_BIN" -jR '(input_line_number | tostring) as $l | '"$AUDIT_LLM_JQ_RECORDS"' | .key as $k | .records[] | [$k, $l] + . | map(. + "\u0000") | add' \
        "$1" 2>/dev/null
}

# ^ invariant args = the merge's snapshot of chunks.jsonl; prints "key line" for every valid line, one with no record too
audit_llm_ckpt_keys() {
    # shellcheck disable=SC2016 # jq program, not shell
    "$JQ_BIN" -rR '(input_line_number | tostring) as $l | '"$AUDIT_LLM_JQ_RECORDS"' | "\(.key) \($l)"' "$1" 2>/dev/null
}

# ^ invariant args = job, killed bit; a valid answer is checked against its own chunk; rc 0 always, every failure is the unit's cause
_audit_llm_job_done() {
    local j="$1" job="$AUDIT_LLM_JOBS/job.$1" class cause rc=0 k="${AUDIT_LLM_JOB_UNIT[$1]}" n="${AUDIT_LLM_JOB_N[$1]}"
    class="$(llm_run_classify "$LLM_SCAN_CLI" "$job" "$2")" || class=hook-error
    case "$class" in
        valid)
            llm_verdict_check "$job/answer.json" "${AUDIT_LLM_JOB_DIR[j]}" "$n" "$AUDIT_LLM_JOBS/result.$j" "$LLM_SCAN_CATALOGUE" || rc=$?
            case "$rc" in
                0)
                    if _audit_llm_ckpt_save "${AUDIT_LLM_JOB_KEY[j]}" "$AUDIT_LLM_JOBS/result.$j/resolved"; then
                        AUDIT_LLM_DONE["${AUDIT_LLM_JOB_KEY[j]}"]=1
                    else
                        audit_llm_cause "$k" 'its result could not be saved' "$n"
                    fi
                    ;;
                1) audit_llm_cause "$k" 'the LLM answer broke its contract (invalid-answer)' "$n" ;;
                *) audit_llm_cause "$k" "the LLM answer could not be checked (${LLM_VERDICT_ERROR:-answer validation})" "$n" ;;
            esac
            ;;
        invalid-answer) audit_llm_cause "$k" 'the LLM answer broke its contract (invalid-answer)' "$n" ;;
        unavailable\ *)
            cause="${class#unavailable }" cause="${cause%% *}"
            audit_llm_cause "$k" "the LLM was unavailable ($cause)" "$n"
            case "$cause" in
                quota | rate-limit | provider-down | network) if [ -z "$AUDIT_LLM_STOP" ]; then AUDIT_LLM_STOP="$cause"; fi ;;
            esac
            ;;
        *) audit_llm_cause "$k" 'the LLM run gave no trustworthy verdict (hook-error)' "$n" ;;
    esac
    return 0
}

# ^ invariant stops every running job's group, waits a bounded grace, forgets them
_audit_llm_stop_all() {
    local j
    local -a groups=()
    for j in "${!AUDIT_LLM_RUN_PID[@]}"; do groups+=("${AUDIT_LLM_RUN_PGID[$j]}" "${AUDIT_LLM_RUN_PID[$j]}"); done
    for ((j = 0; j < ${#groups[@]}; j += 2)); do proc_signal_group "${groups[j]}" "${groups[j + 1]}"; done
    if [ "${#groups[@]}" -gt 0 ]; then proc_wait_groups "$GSG_PROC_GRACE_TICKS" "${groups[@]}"; fi
    AUDIT_LLM_RUN_PID=() AUDIT_LLM_RUN_PGID=() AUDIT_LLM_RUN_END=()
}

# ^ invariant args = job; rc 0 = started; rc 1 = not started (the unit's cause is set)
_audit_llm_job_start() {
    local j="$1" rc=0 LLM_RUN_HOLD_START=0
    if proc_is_windows; then LLM_RUN_HOLD_START=1; fi
    AUDIT_LLM_RUN_END["$j"]=$((SECONDS + LLM_SCAN_TIMEOUT))
    llm_run_start "$LLM_SCAN_CLI" "$LLM_SCAN_BIN" "${AUDIT_LLM_JOB_DIR[j]}/block.${AUDIT_LLM_JOB_N[j]}" "$LLM_SCAN_PROMPT" "$LLM_SCAN_SCHEMA" \
        "$AUDIT_LLM_JOBS/job.$j" "$AUDIT_LLM_JOBS/registry" "${AUDIT_LLM_RUN_END[$j]}" || rc=$?
    if [ "$rc" -ne 0 ]; then
        unset 'AUDIT_LLM_RUN_END[$j]'
        audit_llm_cause "${AUDIT_LLM_JOB_UNIT[j]}" "the LLM run could not start (local)" "${AUDIT_LLM_JOB_N[j]}"
        return 1
    fi
    AUDIT_LLM_RUN_PID["$j"]="$LLM_RUN_PID" AUDIT_LLM_RUN_PGID["$j"]="$LLM_RUN_PGID"
    LLM_RUN_PID='' LLM_RUN_PGID=''
    if [ "$LLM_RUN_HOLD_START" -eq 1 ] && ! : >"$AUDIT_LLM_JOBS/job.$j/start-launch"; then
        proc_stop_group "${AUDIT_LLM_RUN_PGID[$j]}" "${AUDIT_LLM_RUN_PID[$j]}"
        unset 'AUDIT_LLM_RUN_PID[$j]' 'AUDIT_LLM_RUN_PGID[$j]' 'AUDIT_LLM_RUN_END[$j]'
        audit_llm_cause "${AUDIT_LLM_JOB_UNIT[j]}" "the LLM run could not start (local)" "${AUDIT_LLM_JOB_N[j]}"
        return 1
    fi
}

# ^ invariant runs every job of AUDIT_LLM_JOB_* at most AUDIT_LLM_PARALLEL at a time, each with its own deadline of LLM_SCAN_TIMEOUT seconds
# ^ invariant each pass starts, finishes or sleeps one tick; the passes are bounded by the jobs times their deadline in ticks plus one per job
# ^ security HUP, INT and TERM stop every running group first => no CLI keeps running after the scan
audit_llm_dispatch() {
    local total="${#AUDIT_LLM_JOB_UNIT[@]}" next=0 j progress passes=0 max killed
    max=$(((total + 1) * (LLM_SCAN_TIMEOUT + 2) * LLM_RUN_TICKS_PER_S + total + 1))
    AUDIT_LLM_JOBS="$AUDIT_WORK/llm-jobs"
    if ! { (umask 077 && mkdir -p -- "$AUDIT_LLM_JOBS") && : >"$AUDIT_LLM_JOBS/registry"; }; then
        for ((j = 0; j < total; j++)); do audit_llm_cause "${AUDIT_LLM_JOB_UNIT[j]}" 'not sent: the LLM jobs folder could not be made' "${AUDIT_LLM_JOB_N[j]}"; done
        return 0
    fi
    # ^ see lib/core/proc.sh:worker_signal_traps; ignoring further signals first => a second one never cuts the stop of the CLI groups short
    trap 'trap "" HUP INT TERM; _audit_llm_stop_all; exit 129' HUP
    trap 'trap "" HUP INT TERM; _audit_llm_stop_all; exit 130' INT
    trap 'trap "" HUP INT TERM; _audit_llm_stop_all; exit 143' TERM
    while { [ "$next" -lt "$total" ] && [ -z "$AUDIT_LLM_STOP" ]; } || [ "${#AUDIT_LLM_RUN_PID[@]}" -gt 0 ]; do
        passes=$((passes + 1))
        if [ "$passes" -gt "$max" ]; then break; fi
        progress=0
        for j in "${!AUDIT_LLM_RUN_PID[@]}"; do
            killed=0
            if ! llm_run_finished "${AUDIT_LLM_RUN_PID[$j]}" "$AUDIT_LLM_JOBS/job.$j"; then
                if [ "$SECONDS" -lt "${AUDIT_LLM_RUN_END[$j]}" ]; then continue; fi
                killed=1
            fi
            proc_stop_group "${AUDIT_LLM_RUN_PGID[$j]}" "${AUDIT_LLM_RUN_PID[$j]}"
            unset 'AUDIT_LLM_RUN_PID[$j]' 'AUDIT_LLM_RUN_PGID[$j]' 'AUDIT_LLM_RUN_END[$j]'
            _audit_llm_job_done "$j" "$killed"
            progress=1
        done
        while [ "$next" -lt "$total" ] && [ -z "$AUDIT_LLM_STOP" ] && [ "${#AUDIT_LLM_RUN_PID[@]}" -lt "$AUDIT_LLM_PARALLEL" ]; do
            _audit_llm_job_start "$next"
            next=$((next + 1))
            progress=1
        done
        if [ "$progress" -eq 0 ] && ! sleep "$LLM_RUN_TICK_S"; then break; fi
    done
    for j in "${!AUDIT_LLM_RUN_PID[@]}"; do
        audit_llm_cause "${AUDIT_LLM_JOB_UNIT[j]}" 'stopped: the LLM pass ran out of time' "${AUDIT_LLM_JOB_N[j]}"
    done
    _audit_llm_stop_all
    trap - HUP INT TERM
    for ((j = next; j < total; j++)); do
        audit_llm_cause "${AUDIT_LLM_JOB_UNIT[j]}" "not sent: the LLM pass stopped after ${AUDIT_LLM_STOP:-its time ran out}" "${AUDIT_LLM_JOB_N[j]}"
    done
}
