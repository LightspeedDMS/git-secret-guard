# shellcheck shell=bash
# ^ invariant the hook owns the process lifetime; these functions only run in the worker's pre-commit event
# ^ see doc:llm-scan.md#orchestrator

LLM_SCAN_CAUSES=(quota rate-limit login provider-down network timeout broken version refused not-installed local)
LLM_SCAN_PARALLEL=4
LLM_SCAN_MIN_START=2
LLM_SCAN_ACTIVE=0 LLM_SCAN_STARTED=0 LLM_SCAN_VERSION_ACTIVE=0 LLM_SCAN_REG='' LLM_SCAN_VERSION_ROOT=''

LLM_SCAN_COUNT=0 LLM_SCAN_CLEAN=0 LLM_SCAN_UNAVAILABLE=0 LLM_SCAN_FINISHED=0 LLM_SCAN_FINDINGS=0
LLM_SCAN_COOLDOWN=none LLM_SCAN_RESET=0 LLM_SCAN_CAUSE=none LLM_SCAN_ERROR='' LLM_SCAN_INVALID=0
LLM_SCAN_PAYLOAD='' LLM_SCAN_ALLOW_ERRORS=''
# ^ security GSG_TRUFFLEHOG_CLEAN = 1 only after a clean trufflehog verdict on the added lines (hooks/secret-scan:run_scanners)
GSG_TRUFFLEHOG_CLEAN=0
declare -ga LLM_SCAN_VALID=()
# shellcheck disable=SC2034 # LLM_SCAN_MISSING is read by the report library
declare -gA LLM_SCAN_PIDS=() LLM_SCAN_GROUPS=() LLM_SCAN_DETAILS=() LLM_SCAN_UNCHECKED=() LLM_SCAN_MISSING=()

# ^ invariant one boundary for the shared settings, notice, cooldown and outcome helpers
# shellcheck disable=SC2034 # state warnings are read by the hook report
llm_scan_state() {
    local action="$1" now rc=0
    shift
    case "$action" in
        init)
            if ! llm_settings_read; then
                LLM_SCAN_STATE_WARNING='llm-scan settings unreadable or malformed; fix with git-secret-guard llm-scan enable or disable'
                return 1
            fi
            [ "$LLM_S_ENABLED" -eq 1 ] || return 1
            llm_optout_read || return 1
            case "$LLM_OPTOUT" in
                false) return 1 ;;
                unset | true) ;;
                *) LLM_SCAN_STATE_WARNING='cannot read git config --local gsg.llmScan as a boolean'; return 1 ;;
            esac
            LLM_SCAN_CLI="$LLM_S_CLI" LLM_SCAN_TIMEOUT="$LLM_S_TIMEOUT"
            llm_adapter_display "$LLM_SCAN_CLI" || return 1
            LLM_SCAN_DISPLAY="$REPLY"
            ;;
        notice)
            [ "$LLM_S_NOTICE_REV" -lt "$GSG_LLM_NOTICE_REV" ] || return 1
            llm_settings_apply notice-claim 2>/dev/null || rc=$?
            case "$rc" in
                0)
                    if ! llm_notice_text "$LLM_SCAN_DISPLAY" >&2; then return 2; fi
                    llm_scan_state record notice || LLM_SCAN_STATE_WARNING='could not save the LLM check outcome'
                    ;;
                4) ;;
                *) LLM_SCAN_STATE_WARNING='could not save the LLM first-use notice';;
            esac
            ;;
        cooldown)
            llm_cooldown_get "$LLM_SCAN_CLI" || return 1
            LLM_SCAN_CAUSE="$LLM_COOL_CAUSE" LLM_SCAN_COOLDOWN="$LLM_COOL_UNTIL"
            ;;
        set-cooldown)
            llm_settings_apply cooldown-set "$LLM_SCAN_CLI" "$LLM_SCAN_COOLDOWN" "$1" 2>/dev/null ||
                LLM_SCAN_STATE_WARNING='could not save the LLM cooldown'
            ;;
        record)
            printf -v now '%(%s)T' -1 || return 1
            llm_record_write "$now" "$LLM_SCAN_CLI" "$1" "$LLM_SCAN_CAUSE" "$LLM_SCAN_FINDINGS" \
                "$LLM_SCAN_COUNT" "$LLM_SCAN_CLEAN" "$LLM_SCAN_UNAVAILABLE" "$LLM_SCAN_COOLDOWN" 2>/dev/null
            ;;
        cause) llm_cause_text "$@" ;;
        cleanup) llm_settings_cleanup 2>/dev/null ;;
        *) return 1 ;;
    esac
}

# ^ invariant a deadline from LLM step entry, re-armed after the deferred trufflehog and before dispatch; a backward clock reading ends dispatch for good
llm_scan_time_left() {
    local now="$SECONDS"
    if [ "$now" -lt "$LLM_SCAN_LAST" ]; then LLM_SCAN_EXPIRED=1; fi
    LLM_SCAN_LAST="$now"
    [ "$LLM_SCAN_EXPIRED" -eq 0 ] && [ "$((LLM_SCAN_DEADLINE - now))" -ge "$1" ]
}

# ^ security keeps LLM_SCAN_EXPIRED => a backward reading before it still ends dispatch; test:test_a_backward_clock_before_the_dispatch_deadline_sends_nothing
llm_scan_rearm() {
    local now="$SECONDS"
    if [ "$now" -lt "$LLM_SCAN_LAST" ]; then LLM_SCAN_EXPIRED=1; fi
    LLM_SCAN_LAST="$now"
    LLM_SCAN_DEADLINE=$((now + LLM_SCAN_TIMEOUT))
}

llm_scan_configure() {
    llm_scan_state init || return 0
    LLM_SCAN_ACTIVE=1
    LLM_SCAN_PROMPT="$SHARE/lib/scan/llm-prompt.md"
    LLM_SCAN_SCHEMA="$SHARE/lib/scan/llm-schema.json"
    LLM_SCAN_CATALOGUE="$SHARE/lib/scan/llm-rules.tsv"
}

# ^ why scratch alone is unavailable:local, not every preparation failure; a git or parse failure can be ours => hook-error (doc:llm-scan.md)
llm_scan_prep_failed() {
    if [ "$1" -eq 2 ]; then llm_scan_unavailable local scratch; else LLM_SCAN_ERROR="$2"; fi
}

llm_scan_prepare() {
    local scan_work="$1"
    [ "$LLM_SCAN_ACTIVE" -eq 1 ] || return 0
    LLM_SCAN_PAYLOAD="$scan_work/llm-payload"
    llm_payload_collect "$LLM_SCAN_PAYLOAD" || { llm_scan_prep_failed "$?" 'payload preparation'; return 0; }
    if [ "$LLM_PAYLOAD_CANDIDATES" -eq 0 ]; then return 0; fi
    LLM_SCAN_STARTED=1
    llm_payload_context "$LLM_SCAN_PAYLOAD" || { llm_scan_prep_failed "$?" 'context preparation'; return 0; }
}

# ^ security hashes pin the shipped prompt, rule catalogue, and answer schema; no adapted data may be dispatched with changed assets
llm_scan_assets_ok() {
    local file got
    for file in "$LLM_SCAN_PROMPT" "$LLM_SCAN_CATALOGUE" "$LLM_SCAN_SCHEMA"; do
        got="$(sha256sum <"$file")" || return 1
        case "${file##*/}:${got%% *}" in
            llm-prompt.md:bd6306d2198948c89268578b26127053325a37b480f32af363f6d0b42e9e610b | \
            llm-rules.tsv:c2ca725dc5c54fcdfac328efc76d2cddac144476f369e8501feeb734a9925520 | \
            llm-schema.json:18439ca6e2feb5153048afdd4d7b2c67e2bd125c0401cf11eb7c1a7ec5d5846d) ;;
            *) return 1 ;;
        esac
    done
}

# ^ invariant the registry covers the nested version launcher; the worker also owns the currently active chunk PIDs, even before launcher registration
# ^ invariant args = grace ticks plus optional pgid/pid pairs for one shared stop and wait
llm_scan_stop() {
    local ticks="$1" pid i
    shift
    local -a groups=("$@")
    if [ "$LLM_SCAN_VERSION_ACTIVE" -eq 1 ]; then
        local registry="$LLM_SCAN_VERSION_ROOT/registry"
        # ^ order move the probe directory before reading the registry => a later registration cannot enter the original job cwd
        if mv -- "$LLM_SCAN_VERSION_ROOT" "$LLM_SCAN_VERSION_ROOT.stopped" 2>/dev/null; then
            registry="$LLM_SCAN_VERSION_ROOT.stopped/registry"
        fi
        while IFS= read -r pid; do
            [[ $pid =~ ^[1-9][0-9]*$ ]] || continue
            groups+=("$pid" "$pid")
        done <"$registry"
    fi
    if [ -n "${LLM_RUN_PID:-}" ] && [ -n "${LLM_RUN_PGID:-}" ]; then
        groups+=("$LLM_RUN_PGID" "$LLM_RUN_PID")
    fi
    for i in "${!LLM_SCAN_PIDS[@]}"; do
        if [ "${LLM_SCAN_PIDS[$i]}" != "${LLM_RUN_PID:-}" ]; then
            groups+=("${LLM_SCAN_GROUPS[$i]}" "${LLM_SCAN_PIDS[$i]}")
        fi
    done
    for ((i = 0; i < ${#groups[@]}; i += 2)); do
        proc_signal_group "${groups[i]}" "${groups[i + 1]}"
    done
    proc_wait_groups "$ticks" "${groups[@]}"
    LLM_RUN_PID='' LLM_RUN_PGID='' LLM_SCAN_VERSION_ACTIVE=0
    LLM_SCAN_PIDS=() LLM_SCAN_GROUPS=()
}

llm_scan_unavailable() {
    local cause="$1" detail="${2:-}" reset="${3:-0}"
    if [ -z "${LLM_SCAN_DETAILS[$cause]+set}" ]; then LLM_SCAN_DETAILS[$cause]="$detail"; fi
    case "$cause" in
        quota | rate-limit | provider-down | network)
            if [ "$((10#$reset))" -gt "$LLM_SCAN_RESET" ]; then LLM_SCAN_RESET="$((10#$reset))"; fi ;;
    esac
}

# ^ invariant failed chunk paths come from its index joined to the local manifest
llm_scan_missing_chunk() {
    local n="$1" coordinate citation raw
    # shellcheck disable=SC2034 # index fills names and texts by reference
    local -A citations=() names=() manifest_files=() manifest_names=()
    # shellcheck disable=SC2034 # index fills texts by reference
    local -a row_texts=()
    _llm_verdict_manifest "$LLM_SCAN_PAYLOAD/manifest" manifest_files manifest_names &&
        _llm_verdict_index "$LLM_SCAN_PAYLOAD/body.$n" citations row_texts names || return 1
    for citation in "${!citations[@]}"; do
        coordinate="${citation%%:*}"
        if [ "${citation#*:}" = :paths ]; then
            raw="${manifest_names[$coordinate]:-}"
        else
            raw="${manifest_files[${citation#*:}]:-}"
        fi
        [ -n "$raw" ] || return 1
        # shellcheck disable=SC2034 # paths are printed by llm_report_warning
        LLM_SCAN_MISSING["$raw"]=1
    done
}

llm_scan_chunk_unavailable() {
    LLM_SCAN_UNAVAILABLE=$((LLM_SCAN_UNAVAILABLE + 1))
    llm_scan_unavailable "${@:2}"
    llm_scan_missing_chunk "$1" || LLM_SCAN_ERROR='unscanned chunk index'
}

llm_scan_classify() {
    local i="$1" job="$LLM_SCAN_JOBS/job.$1" class cause reset rest detail='' status rc=0
    class="$(llm_run_classify "$LLM_SCAN_CLI" "$job" "$2")" || class=hook-error
    case "$class" in
        valid)
            LLM_SCAN_FINISHED=$((LLM_SCAN_FINISHED + 1))
            llm_verdict_check "$job/answer.json" "$LLM_SCAN_PAYLOAD" "$i" "$LLM_SCAN_JOBS/result.$i" "$LLM_SCAN_CATALOGUE" || rc=$?
            case "$rc" in
                0)
                    # shellcheck disable=SC2034 # the report library uses completed and verified result directories
                    LLM_SCAN_VALID+=("$i")
                    if [ ! -s "$LLM_SCAN_JOBS/result.$i/findings" ]; then LLM_SCAN_CLEAN=$((LLM_SCAN_CLEAN + 1)); fi ;;
                1) LLM_SCAN_INVALID=1 ;;
                *) LLM_SCAN_ERROR="$LLM_VERDICT_ERROR" ;;
            esac
            ;;
        invalid-answer)
            LLM_SCAN_FINISHED=$((LLM_SCAN_FINISHED + 1)) LLM_SCAN_INVALID=1 ;;
        unavailable\ *)
            rest="${class#* }" cause="${rest%% *}" reset=0
            if [[ $rest == *' '* ]]; then reset="${rest#* }"; fi
            case "$cause" in
                timeout) detail="$LLM_SCAN_TIMEOUT" ;;
                local) detail=scratch ;;
                broken)
                    status=''
                    if [ -f "$job/status" ]; then IFS= read -r status <"$job/status" || status=''; fi
                    if [[ $status =~ ^rc\ ([0-9]{1,3})$ ]]; then detail="${BASH_REMATCH[1]}"; fi
                    ;;
            esac
            if [ "$cause" != timeout ] && [ "$cause" != local ]; then LLM_SCAN_FINISHED=$((LLM_SCAN_FINISHED + 1)); fi
            llm_scan_chunk_unavailable "$i" "$cause" "$detail" "$reset"
            ;;
        *) LLM_SCAN_ERROR='engine answer collection' ;;
    esac
}

# ^ order defer signals only across the spawn and pid handoff; a pending signal exits through worker cleanup after the pid is visible
llm_scan_start_chunk() {
    local n="$1" rc=0 LLM_RUN_HOLD_START=0
    local job="$LLM_SCAN_JOBS/job.$1"
    # ^ hazard a Windows tree walk can miss children forked during handoff => hold the pipeline until the worker owns the launcher
    if proc_is_windows; then LLM_RUN_HOLD_START=1; fi
    LLM_SCAN_LAUNCH_SIGNAL=0
    trap 'LLM_SCAN_LAUNCH_SIGNAL=129' HUP
    trap 'LLM_SCAN_LAUNCH_SIGNAL=130' INT
    trap 'LLM_SCAN_LAUNCH_SIGNAL=143' TERM
    llm_run_start "$LLM_SCAN_CLI" "$LLM_SCAN_BIN" "$LLM_SCAN_PAYLOAD/block.$n" "$LLM_SCAN_PROMPT" "$LLM_SCAN_SCHEMA" \
        "$job" "$LLM_SCAN_REG" "$((LLM_SCAN_DEADLINE - 1))" || rc=$?
    if [ "$rc" -eq 0 ]; then
        LLM_SCAN_PIDS[$n]="$LLM_RUN_PID" LLM_SCAN_GROUPS[$n]="$LLM_RUN_PGID"
        LLM_RUN_PID='' LLM_RUN_PGID=''
    fi
    worker_signal_traps
    if [ "$LLM_SCAN_LAUNCH_SIGNAL" -ne 0 ]; then
        trap '' HUP INT TERM
        exit "$LLM_SCAN_LAUNCH_SIGNAL"
    fi
    if [ "$rc" -eq 0 ] && [ "$LLM_RUN_HOLD_START" -eq 1 ] && ! : >"$job/start-launch"; then
        proc_stop_group "${LLM_SCAN_GROUPS[$n]}" "${LLM_SCAN_PIDS[$n]}"
        unset 'LLM_SCAN_PIDS[$n]' 'LLM_SCAN_GROUPS[$n]'
        return 1
    fi
    return "$rc"
}

# ^ invariant grace for an already finished job ends by the dispatch deadline; deadline cleanup gives the remaining groups one shared grace
llm_scan_wait_finished() {
    local remaining_ticks=$(((LLM_SCAN_DEADLINE - LLM_SCAN_LAST) * LLM_RUN_TICKS_PER_S))
    local GSG_PROC_GRACE_TICKS="$GSG_PROC_GRACE_TICKS"
    if [ "$remaining_ticks" -lt "$GSG_PROC_GRACE_TICKS" ]; then GSG_PROC_GRACE_TICKS="$remaining_ticks"; fi
    llm_run_wait "$1" "$LLM_SCAN_DEADLINE"
}

# ^ invariant dispatch always leaves two seconds for a new job; only finished jobs enter answer verification
llm_scan_schedule() {
    local next=1 i rc i_poll=0 made_progress
    local -a finished=() local_failures=() unfinished=()
    while [ "$next" -le "$LLM_SCAN_COUNT" ] || [ "${#LLM_SCAN_PIDS[@]}" -gt 0 ]; do
        llm_scan_time_left 1 || break
        made_progress=0
        for i in "${!LLM_SCAN_PIDS[@]}"; do
            llm_scan_time_left 1 || break
            LLM_RUN_PID="${LLM_SCAN_PIDS[$i]}" LLM_RUN_PGID="${LLM_SCAN_GROUPS[$i]}"
            if ! llm_run_finished "$LLM_RUN_PID" "$LLM_SCAN_JOBS/job.$i"; then continue; fi
            if llm_scan_wait_finished "$LLM_SCAN_JOBS/job.$i"; then finished+=("$i")
            else local_failures+=("$i")
            fi
            unset 'LLM_SCAN_PIDS[$i]' 'LLM_SCAN_GROUPS[$i]'
            LLM_RUN_PID='' LLM_RUN_PGID=''
            made_progress=1
        done
        while [ "$next" -le "$LLM_SCAN_COUNT" ] && [ "${#LLM_SCAN_PIDS[@]}" -lt "$LLM_SCAN_PARALLEL" ]; do
            llm_scan_time_left "$LLM_SCAN_MIN_START" || break
            rc=0
            llm_scan_start_chunk "$next" || rc=$?
            case "$rc" in
                0) ;;
                1) local_failures+=("$next") ;;
                2) LLM_SCAN_ERROR='engine dispatch' ;;
                3) break ;;
            esac
            next=$((next + 1))
            made_progress=1
        done
        if [ "$made_progress" -eq 0 ]; then
            if [ "${#LLM_SCAN_PIDS[@]}" -eq 0 ]; then break; fi
            i_poll=$((i_poll + 1))
            if [ "$i_poll" -gt "$(((LLM_SCAN_TIMEOUT + 1) * LLM_RUN_TICKS_PER_S))" ] || ! sleep "$LLM_RUN_TICK_S"; then break; fi
        fi
    done
    # ^ order check completion before stopping the remaining groups => the last poll gap cannot discard a completed answer
    for i in "${!LLM_SCAN_PIDS[@]}"; do
        if llm_run_finished "${LLM_SCAN_PIDS[$i]}" "$LLM_SCAN_JOBS/job.$i"; then
            finished+=("$i")
        else
            unfinished+=("$i")
        fi
    done
    llm_scan_stop "$GSG_PROC_GRACE_TICKS"
    # ^ order citation checking runs after dispatch => checking an early answer cannot consume a later job's dispatch window
    for i in "${finished[@]}"; do
        llm_scan_classify "$i" 0
    done
    for i in "${local_failures[@]}"; do
        llm_scan_chunk_unavailable "$i" local scratch
    done
    for i in "${unfinished[@]}"; do
        llm_scan_chunk_unavailable "$i" timeout "$LLM_SCAN_TIMEOUT"
    done
    for ((i = next; i <= LLM_SCAN_COUNT; i++)); do
        llm_scan_chunk_unavailable "$i" timeout "$LLM_SCAN_TIMEOUT"
    done
}

# ^ invariant highest-precedence cause supplies the warning; a separate eligible cause can still start the cooldown
llm_scan_cooldown() {
    local cause now seconds
    for cause in "${LLM_SCAN_CAUSES[@]}"; do
        if [ -z "${LLM_SCAN_DETAILS[$cause]+set}" ]; then continue; fi
        if [ "$LLM_SCAN_CAUSE" = none ]; then LLM_SCAN_CAUSE="$cause"; fi
    done
    for cause in "${LLM_SCAN_CAUSES[@]}"; do
        if [ -z "${LLM_SCAN_DETAILS[$cause]+set}" ]; then continue; fi
        case "$cause" in
            quota) seconds=1800 ;;
            rate-limit | provider-down | network) seconds=300 ;;
            not-installed) seconds=86400 ;;
            timeout)
                [ "$LLM_SCAN_FINISHED" -eq 0 ] || continue
                seconds=1800 ;;
            *) continue ;;
        esac
        printf -v now '%(%s)T' -1 || return 1
        LLM_SCAN_COOLDOWN=$((now + seconds))
        if [ "$LLM_SCAN_RESET" -gt "$now" ]; then
            LLM_SCAN_COOLDOWN="$LLM_SCAN_RESET"
            if [ "$LLM_SCAN_COOLDOWN" -gt "$((now + 86400))" ]; then LLM_SCAN_COOLDOWN=$((now + 86400)); fi
        fi
        llm_scan_state set-cooldown "$cause"
        return 0
    done
}

# ^ invariant map unverified names before dispatch too; the selector already removed HEAD skips
llm_scan_selection() {
    local kind key raw i=0
    _llm_payload_select "$LLM_SCAN_PAYLOAD" >"$LLM_SCAN_PAYLOAD/eligible" || return 1
    # shellcheck disable=SC2034 # consumed by llm_verdict_display_path
    LLM_VERDICT_MASK_READY=1 LLM_VERDICT_MASKED=()
    while IFS=$'\t' read -r kind key; do
        _llm_payload_path "$key"
        raw="$REPLY"
        LLM_SCAN_UNCHECKED["$raw"]=1
        if [ "$kind" = path ]; then
            i=$((i + 1))
            # shellcheck disable=SC2034 # consumed by llm_verdict_display_path
            LLM_VERDICT_MASKED["$raw"]="$i"
        fi
    done <"$LLM_SCAN_PAYLOAD/eligible"
}

llm_scan_before_dispatch() {
    local scan_work="$1" roots git_dir common rc=0 version='' remaining
    llm_scan_time_left "$LLM_SCAN_MIN_START" || return 3
    if ! { roots="$(git rev-parse --show-toplevel)" && git_dir="$(git rev-parse --absolute-git-dir)" &&
        common="$(git rev-parse --path-format=absolute --git-common-dir)"; }; then
        LLM_SCAN_ERROR='repository location'
        return 2
    fi
    llm_locate "$LLM_SCAN_CLI" "$roots" "$git_dir" "$common" || rc=$?
    LLM_SCAN_BIN="$REPLY"
    llm_scan_time_left "$LLM_SCAN_MIN_START" || return 3
    case "$rc" in
        1) llm_scan_unavailable not-installed; return 1 ;;
        2)
            # ^ security a resolved repository target can be an unverified new path
            if [[ $REPLY == *' is inside the repository' ]]; then REPLY='CLI path is inside the repository'; fi
            llm_scan_unavailable refused "$REPLY"
            return 1 ;;
        0) ;;
        *) LLM_SCAN_ERROR='engine lookup'; return 2 ;;
    esac
    LLM_SCAN_JOBS="$scan_work/llm-jobs"
    LLM_SCAN_REG="$LLM_SCAN_JOBS/registry"
    if ! mkdir -- "$LLM_SCAN_JOBS" || ! : >"$LLM_SCAN_REG"; then llm_scan_unavailable local scratch; return 1; fi
    LLM_SCAN_VERSION_ROOT="$LLM_SCAN_JOBS/probe"
    if ! mkdir -- "$LLM_SCAN_VERSION_ROOT" || ! : >"$LLM_SCAN_VERSION_ROOT/registry"; then
        llm_scan_unavailable local scratch
        return 1
    fi
    LLM_SCAN_VERSION_ACTIVE=1
    remaining=$((LLM_SCAN_DEADLINE - SECONDS))
    # shellcheck disable=SC2034 # scoped timeout read inside llm_run_version_line
    local LLM_RUN_VERSION_SECONDS="$LLM_RUN_VERSION_SECONDS"
    if [ "$remaining" -lt "$LLM_RUN_VERSION_SECONDS" ]; then LLM_RUN_VERSION_SECONDS="$remaining"; fi
    version="$(llm_run_call "$LLM_SCAN_CLI" version_ok "$LLM_SCAN_BIN" "$LLM_SCAN_VERSION_ROOT/job" "$LLM_SCAN_VERSION_ROOT/registry")" || rc=$?
    LLM_SCAN_VERSION_ACTIVE=0
    llm_scan_time_left "$LLM_SCAN_MIN_START" || return 3
    case "$rc" in
        0) ;;
        1) version="${version#version }"; llm_scan_unavailable version "${version% not supported}"; return 1 ;;
        *) LLM_SCAN_ERROR='engine version probe'; return 2 ;;
    esac
    if ! "$JQ_BIN" -en 'true' >/dev/null; then llm_scan_unavailable local jq; return 1; fi
    return 0
}

# ^ order the allow-file errors wait in a file => llm_scan_finish prints the pass line before them; no file => they go to stderr at once
llm_scan_allow_load() {
    local err="$LLM_SCAN_PAYLOAD/allow.errors" rc=0
    if ! : >"$err" 2>/dev/null; then
        llm_allow_load "$LLM_SCAN_PAYLOAD" "$LLM_SCAN_CATALOGUE"
        return
    fi
    llm_allow_load "$LLM_SCAN_PAYLOAD" "$LLM_SCAN_CATALOGUE" 2>"$err" || rc=$?
    if [ "$rc" -ne 0 ]; then
        # shellcheck disable=SC2034 # read by llm_scan_finish in the report library
        LLM_SCAN_ALLOW_ERRORS="$err"
    elif [ -s "$err" ]; then
        _report_replay "$err" '' || return 1
    fi
    return "$rc"
}

# ^ order the clock starts after the clean primary verdict for lookup and version probe, restarts after the deferred trufflehog, again before dispatch
llm_scan_step() {
    local scan_work="$1" rc=0 outcome=clean
    [ "$LLM_SCAN_ACTIVE" -eq 1 ] || return 0
    LLM_SCAN_LAST="$SECONDS" LLM_SCAN_EXPIRED=0
    LLM_SCAN_DEADLINE=$((LLM_SCAN_LAST + LLM_SCAN_TIMEOUT))
    if [ -n "$LLM_SCAN_ERROR" ]; then llm_scan_finish hook-error; return 1; fi
    if [ -n "${LLM_SCAN_DETAILS[local]+set}" ]; then llm_scan_finish unavailable; return 0; fi
    [ "$LLM_PAYLOAD_CANDIDATES" -gt 0 ] || return 0
    LLM_SCAN_STARTED=1
    if ! llm_scan_assets_ok 2>/dev/null; then
        LLM_SCAN_ERROR='shipped LLM assets'
        llm_scan_finish hook-error
        return 1
    fi
    if ! llm_scan_allow_load; then
        llm_scan_finish allow-invalid
        return 1
    fi
    if ! llm_scan_selection 2>/dev/null; then
        LLM_SCAN_ERROR='payload selection'
        llm_scan_finish hook-error
        return 1
    fi
    [ "${#LLM_SCAN_UNCHECKED[@]}" -gt 0 ] || { LLM_SCAN_STARTED=0; return 0; }
    llm_scan_state notice || rc=$?
    case "$rc" in
        0)
            # shellcheck disable=SC2034 # read by the worker EXIT trap
            LLM_SCAN_STARTED=0
            return 0 ;;
        1) ;;
        *) LLM_SCAN_ERROR='first-use notice'; llm_scan_finish hook-error; return 1 ;;
    esac
    if ! llm_verdict_identity_load; then
        LLM_SCAN_ERROR='commit identity'
        llm_scan_finish hook-error
        return 1
    fi
    # ^ why silent during a not-installed cooldown, not the cooldown WARNING; a user without the CLI is told once a day (decision 2026-12-09)
    if llm_scan_state cooldown; then
        llm_scan_finish cooldown
        if [ "$LLM_SCAN_CAUSE" = not-installed ]; then LLM_SCAN_WARNING=''; fi
        return 0
    fi

    rc=0
    llm_scan_before_dispatch "$scan_work" 2>/dev/null || rc=$?
    case "$rc" in
        0) ;;
        1)
            llm_scan_finish unavailable
            # ^ invariant any state warning => the cooldown may be lost => the next commit warns again => no once-a-day claim
            if [ "$LLM_SCAN_CAUSE" = not-installed ] && [ -n "$LLM_SCAN_WARNING" ] && [ -z "$LLM_SCAN_STATE_WARNING" ]; then
                LLM_SCAN_WARNING+='; shown again at most once a day; turn the check off with git-secret-guard llm-scan disable'
            fi
            return 0 ;;
        2) llm_scan_finish hook-error; return 1 ;;
        3)
            llm_scan_unavailable timeout "$LLM_SCAN_TIMEOUT"
            llm_scan_finish unavailable
            return 0 ;;
    esac
    # ^ order llm_context_start after a usable CLI outside cooldown => a commit sending nothing launches no context scanner (#161)
    if ! llm_context_start "$scan_work" 2>/dev/null; then
        llm_scan_unavailable local 'context scan'
        llm_scan_finish unavailable
        return 0
    fi
    # ^ coupled hooks/secret-scan:trufflehog_before_dispatch prints its own block; the hook adds --no-verify, no LLM outcome is recorded
    if ! trufflehog_before_dispatch; then
        # shellcheck disable=SC2034 # read by the worker EXIT trap
        LLM_SCAN_STARTED=0
        return 1
    fi
    # ^ order re-arm after the deferred trufflehog, before the context wait => its time is taken from no LLM clock (#161)
    llm_scan_rearm
    if ! llm_context_finish 2>/dev/null; then
        LLM_SCAN_ERROR='context results'
        llm_scan_finish hook-error
        return 1
    fi
    llm_context_stop
    # ^ order re-arm after the deferred trufflehog and the context wait => their time is not taken from dispatch (#161)
    llm_scan_rearm
    if ! llm_scan_time_left "$LLM_SCAN_MIN_START"; then
        llm_scan_unavailable timeout "$LLM_SCAN_TIMEOUT"
        llm_scan_finish unavailable
        return 0
    fi
    if ! { llm_payload_render "$LLM_SCAN_PAYLOAD" "$LLM_SCAN_PAYLOAD/context.hits" "$LLM_SCAN_PAYLOAD/context.failed" &&
        read -r LLM_SCAN_COUNT <"$LLM_SCAN_PAYLOAD/chunk-count"; } 2>/dev/null; then
        LLM_SCAN_ERROR='payload rendering'
        llm_scan_finish hook-error
        return 1
    fi

    # ^ security no chunk leaves without a clean trufflehog verdict on the added lines; only hooks/secret-scan:run_scanners sets GSG_TRUFFLEHOG_CLEAN
    if [ "$GSG_TRUFFLEHOG_CLEAN" -ne 1 ]; then
        LLM_SCAN_ERROR='trufflehog verdict missing'
        llm_scan_finish hook-error
        return 1
    fi
    llm_scan_schedule 2>/dev/null
    if ! llm_report_merge 2>/dev/null; then LLM_SCAN_ERROR='finding report'; fi
    if [ -n "$LLM_SCAN_ERROR" ]; then outcome=hook-error
    elif [ "$LLM_SCAN_INVALID" -eq 1 ]; then outcome=invalid-answer
    elif [ "$LLM_SCAN_FINDINGS" -gt 0 ]; then outcome=findings
    elif [ "${#LLM_SCAN_DETAILS[@]}" -gt 0 ]; then outcome=unavailable
    fi
    llm_scan_finish "$outcome"
    case "$outcome" in hook-error | invalid-answer | findings) return 1 ;; esac
}
