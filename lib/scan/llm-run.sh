# shellcheck shell=bash
# ^ invariant the generic LLM CLI runner (#132 C7); hook only, after lib/core/common.sh, lib/core/proc.sh and every lib/scan/llm-cli/<name>.sh
# ^ invariant one chunk = one job; prints valid, invalid-answer, unavailable <cause> [<reset epoch>] or hook-error; policy belongs to the caller
# ^ see doc:llm-scan.md#the-cli-runner

if ! declare -F gsg_is_windows >/dev/null; then
    printf 'lib/scan/llm-run.sh: lib/core/common.sh must be sourced first\n' >&2
    return 1
fi

LLM_RUN_SELF="${BASH_SOURCE[0]}"
if [[ $LLM_RUN_SELF != /* ]]; then LLM_RUN_SELF="$PWD/$LLM_RUN_SELF"; fi
LLM_RUN_COMMON="${LLM_RUN_SELF%/scan/llm-run.sh}/core/common.sh"
LLM_RUN_OUT_CAP=1048576
# ^ invariant stdout and stderr are each stored up to this many bytes; a stream reaching it = unavailable broken (truncated, not one document)
LLM_RUN_STORE_CAP=16777216
LLM_RUN_ENV_BIN=/usr/bin/env
LLM_RUN_TICK_S=0.1
LLM_RUN_TICKS_PER_S=10
LLM_RUN_HOLD_START=0
LLM_RUN_HOLD_TICKS=100
LLM_RUN_VERSION_SECONDS=10
LLM_RUN_VERSION_MAX_BYTES=256
LLM_RUN_CLASS_RE='^(valid|invalid-answer|unavailable (login|quota|rate-limit|provider-down|network|broken)( [0-9]{1,12})?)$'
LLM_RUN_NAME_RE='^[A-Za-z_][A-Za-z0-9_]*$'
# ^ security every launcher stage turns xtrace off first => no pass-through value reaches a trace file; test:test_no_pass_through_value_reaches_an_xtrace_file
# shellcheck disable=SC2016 # the launcher's own positional parameters
LLM_RUN_LAUNCH='{ set +x; } 2>/dev/null; set -u && lr_common="$1" lr_runner="$2" && source "$lr_common" && source "$lr_runner" && shift 2 && llm_run_launcher "$@"'
# ^ invariant LLM_RUN_CHILD JOB NPASS ENV CMD... reads at most NPASS NAME=value pairs from fd 3, exports them and runs CMD under ENV -u SHLVL
# ^ external bash's exec writes SHLVL=0 into the new environment => env -u drops it; PWD and OLDPWD are bash's own, unset first
# ^ invariant rc file = the CLI ran and ended; nostart = the exec failed; neither = the child stopped before the exec (local)
# shellcheck disable=SC2016 # the child shell's own variables
LLM_RUN_CHILD='{ set +x; } 2>/dev/null
set -u
lr_job="$1" lr_n="$2" lr_env="$3"
shift 3
for ((lr_i = 0; lr_i <= lr_n; lr_i++)); do
    IFS= read -r -d "" lr_pair <&3 || break
    [ "$lr_i" -lt "$lr_n" ] && export -- "$lr_pair" || exit 1
done
exec 3<&-
unset PWD OLDPWD lr_pair
(
    shopt -s execfail
    exec "$lr_env" -u SHLVL "$@"
    : >"$lr_job/nostart"
    exit 1
)
printf "rc %s\n" "$?" >"$lr_job/rc"'

# ^ invariant llm_run_call ADAPTER STEP ARG... runs the adapter's C7 function; rc 2 = not a registered adapter or step
# ^ coupled lib/core/llm-cli/registry.sh GSG_LLM_CLIS; a new adapter adds its own arms here, a plain case, no name built from a string
llm_run_call() {
    local adapter="$1" step="$2"
    shift 2
    case "$adapter/$step" in
        claude/version_ok) llm_cli_claude_version_ok "$@" ;;
        claude/argv) llm_cli_claude_argv "$@" ;;
        claude/env) llm_cli_claude_env ;;
        claude/classify) llm_cli_claude_classify "$@" ;;
        claude/extract) llm_cli_claude_extract "$@" ;;
        claude/estimate) llm_cli_claude_estimate "$@" ;;
        *) return 2 ;;
    esac
}

# ^ invariant sets REPLY = the CLI's own folder plus the platform's system folders, POSIX form; rc 1 = BIN has no folder or cygpath failed
# ^ external Windows recipe of T0 = <CLI dir>:/usr/bin:<System32>; MSYS converts the list for a native program
llm_run_child_path() {
    local dir="${1%/*}" sys
    if [ -z "$dir" ] || [ "$dir" = "$1" ]; then return 1; fi
    if gsg_is_windows; then
        dir="$(cygpath -u -- "$dir")" && sys="$(cygpath -u -- "${SYSTEMROOT:-}")/System32" && [ -n "${SYSTEMROOT:-}" ] || return 1
        REPLY="$dir:/usr/bin:$sys"
    elif [ "$GSG_UNAME_S" = Darwin ]; then
        REPLY="$dir:/usr/bin:/bin:/usr/sbin:/sbin"
    else
        REPLY="$dir:/usr/bin:/bin"
    fi
}

# ^ invariant fills LLM_RUN_CMD with what runs BIN; a Windows .cmd goes through cmd.exe /d /c (bash cannot run it), anything else runs directly
# ^ external MSYS turns a lone /d or /c into a drive path for a native program => //d //c reach cmd.exe as /d /c
# ^ hazard env reads a leading NAME=value word as an assignment => a program path with = is refused, never run as something else
llm_run_command() {
    LLM_RUN_CMD=("$1")
    if gsg_is_windows && [[ ${1,,} == *.cmd ]]; then
        [ -n "${SYSTEMROOT:-}" ] || return 1
        LLM_RUN_CMD=("$(cygpath -u -- "$SYSTEMROOT")/System32/cmd.exe" //d //c "$1") || return 1
    fi
    [[ ${LLM_RUN_CMD[0]} != *=* ]]
}

# ^ invariant rc 0 = $1 is a count of digits no larger than $2 (the arguments left after it)
llm_run_count_ok() { [[ $1 =~ ^[0-9]{1,4}$ ]] && [ "$((10#$1))" -le "$2" ]; }

# ^ security llm_run_feed NAME... writes NAME=value NUL-terminated to stdout for each set NAME; values reach only this pipe, never argv or a file
llm_run_feed() {
    local - name
    { set +x; } 2>/dev/null
    for name in "$@"; do
        if [ -n "${!name+x}" ]; then printf '%s=%s\0' "$name" "${!name}" || return 1; fi
    done
}

# ^ invariant a held launcher stays outside the job cwd until the worker allows it to start
llm_run_launch_allowed() {
    local job="$1" tick
    [ -f "$job/hold-launch" ] || return 0
    for ((tick = 0; tick < LLM_RUN_HOLD_TICKS; tick++)); do
        [ -d "$job" ] || return 1
        if [ -f "$job/start-launch" ]; then return 0; fi
        sleep "$LLM_RUN_TICK_S" || return 1
    done
    return 1
}

# ^ invariant llm_run_launcher BASH JOB REG BLOCK NPASS PASS... NSET NAME=value... CMD... runs in its own bash (LLM_RUN_LAUNCH), the group leader
# ^ order its pid goes into REG before the CLI starts => no CLI runs unregistered; status "local" = the CLI was never started
# ^ security env -i => the CLI's environment starts empty; argv holds fixed pairs alone, values come through fd 3; head -c caps out and err
llm_run_launcher() {
    local bash="$1" job="$2" reg="$3" block="$4" n status=local line
    local -a pass=() set=()
    shift 4
    n="${1:-x}"
    llm_run_count_ok "$n" $(($# - 1)) || return 1
    pass=("${@:2:n}")
    shift $((n + 1))
    n="${1:-x}"
    llm_run_count_ok "$n" $(($# - 1)) || return 1
    set=("${@:2:n}")
    shift $((n + 1))
    [ "$#" -gt 0 ] || return 1
    if printf '%s\n' "$$" >>"$reg" && llm_run_launch_allowed "$job"; then
        local rc=0 sinks
        (
            cd -- "$job/cwd" || exit 1
            { { llm_run_feed "${pass[@]}" | "$LLM_RUN_ENV_BIN" -i "${set[@]}" "$bash" --norc --noprofile -c "$LLM_RUN_CHILD" _ \
                "$job" "${#pass[@]}" "$LLM_RUN_ENV_BIN" "$@" 3<&0 <"$block" 2>&1 >&4 4>&-; } |
                head -c "$LLM_RUN_STORE_CAP" >"$job/err" 4>&-; } 4>&1 | head -c "$LLM_RUN_STORE_CAP" >"$job/out"
            # ^ invariant PIPESTATUS = err sink, out sink; head stopping at the cap exits 0 => non-zero = lost output, marked, never the CLI's status
            sinks=("${PIPESTATUS[@]}")
            if [ "${sinks[0]}" != 0 ] || [ "${sinks[1]}" != 0 ]; then : >"$job/capture-failed" || exit 2; fi
        ) || rc=$?
        # ^ invariant rc 1 = cd failed, no CLI ran => no rc file, status stays local; rc 2 = the marker was lost => no status, read as broken
        if [ "$rc" = 2 ]; then return 1; fi
        if [ ! -e "$job/nostart" ] && [ -f "$job/rc" ]; then
            line="$(<"$job/rc")" && [[ $line =~ ^rc\ [0-9]{1,3}$ ]] && status="$line"
        fi
    fi
    # ^ invariant a failed status write leaves no status => the runner reads the job as broken, never as a pass
    printf '%s\n' "$status" >"$job/status" || return 1
}

# ^ external jq keeps the last of two equal keys => only --stream events show both; -n plus inputs reads the file; [p] closes the container at p[0:-1]
# ^ invariant state maps tojson(object path) to its finished keys; a leaf naming a finished key of any enclosing object = duplicate
# ^ hazard a closing event repeats the last key's path => checking it flags every object; only leaf events are checked
# shellcheck disable=SC2016 # a jq program, $ev, $s, $p and $q are jq variables
LLM_RUN_DUP_JQ='reduce inputs as $ev ({};
  if .dup then . else
    . as $s | $ev[0] as $p
    | if ($ev | length) == 2 then
        if any(range(0; $p | length); ($p[.] | type) == "string" and $s[$p[0:.] | tojson][$p[.]] == true) then {dup: true}
        elif ($p[-1] | type) == "string" then .[$p[0:-1] | tojson][$p[-1]] = true
        else . end
      else $p[0:-1] as $q | (if ($q | length) > 0 and ($q[-1] | type) == "string" then .[$q[0:-1] | tojson][$q[-1]] = true else . end)
      end
  end) | .dup == true'

# ^ invariant rc 0 = FILE repeats a key within one object, on the raw bytes (escapes decoded); rc 1 = none; rc 2 = jq failed or printed no verdict
llm_run_duplicate_keys() {
    local verdict
    verdict="$("$JQ_BIN" -n --stream "$LLM_RUN_DUP_JQ" "$1" 2>/dev/null)" || return 2
    case "$verdict" in
        true) return 0 ;;
        false) return 1 ;;
        *) return 2 ;;
    esac
}

# ^ invariant llm_run_classify ADAPTER JOB KILLED prints the job's one line; order = deadline, lost capture, never started, storage cap, classify, cap, dups
# ^ security a classify output other than one line of LLM_RUN_CLASS_RE plus LF, or a lost capture (capture-failed), is a hook-error => no answer
# ^ invariant answer.json appears only by rename after a whole extract; answer.part is never read
llm_run_classify() {
    local adapter="$1" job="$2" status="" line size errsize rc
    if [ "$3" = 1 ]; then printf 'unavailable timeout\n'; return 0; fi
    if [ -e "$job/capture-failed" ]; then printf 'hook-error\n'; return 0; fi
    if [ -f "$job/status" ]; then status="$(<"$job/status")" || status=""; fi
    case "$status" in
        local) printf 'unavailable local\n'; return 0 ;;
        "rc "[0-9]*) rc="${status#rc }" ;;
        *) printf 'unavailable broken\n'; return 0 ;;
    esac
    if ! size="$(wc -c <"$job/out")" || ! errsize="$(wc -c <"$job/err")"; then printf 'hook-error\n'; return 0; fi
    size="${size//[[:space:]]/}" errsize="${errsize//[[:space:]]/}"
    if [ "$size" -ge "$LLM_RUN_STORE_CAP" ] || [ "$errsize" -ge "$LLM_RUN_STORE_CAP" ]; then printf 'unavailable broken\n'; return 0; fi
    # ^ hazard $(...) drops every trailing LF => a sentinel x keeps a blank line after the token visible
    line="$(llm_run_call "$adapter" classify "$job/out" "$job/err" "$rc" && printf x)" || line=""
    if [[ $line != *$'\n'x ]]; then printf 'hook-error\n'; return 0; fi
    line="${line%$'\n'x}"
    if ! gsg_re "$line" "$LLM_RUN_CLASS_RE" 2>/dev/null; then printf 'hook-error\n'; return 0; fi
    if [ "$line" != valid ]; then printf '%s\n' "$line"; return 0; fi
    if [ "$size" -gt "$LLM_RUN_OUT_CAP" ]; then printf 'invalid-answer\n'; return 0; fi
    llm_run_duplicate_keys "$job/out"
    case $? in
        0) printf 'invalid-answer\n'; return 0 ;;
        1) ;;
        *) printf 'hook-error\n'; return 0 ;;
    esac
    if llm_run_call "$adapter" extract "$job/out" "$job/answer.part" && mv -f -- "$job/answer.part" "$job/answer.json"; then
        printf 'valid\n'
    else
        printf 'hook-error\n'
    fi
}

# ^ invariant rc 0 = the job is over; its launcher wrote a status or is gone (MSYS ps cannot tell a zombie => kill -0 there)
llm_run_finished() {
    if [ -s "$2/status" ]; then return 0; fi
    if gsg_is_windows; then
        ! kill -0 "$1" 2>/dev/null
    else
        ! proc_running "$1"
    fi
}

# ^ invariant llm_run_spawn JOB REG BLOCK NPASS PASS... NSET NAME=value... CMD... makes JOB and starts its launcher; sets LLM_RUN_PID, LLM_RUN_PGID
# ^ invariant JOB is absolute and must not exist yet; it gets an empty cwd and a private tmp; rc 1 = local trouble, nothing runs
llm_run_spawn() {
    local job="$1"
    LLM_RUN_PID="" LLM_RUN_PGID=""
    [[ $job == /* ]] && [ -n "${BASH_BIN:-}" ] || return 1
    # ^ why umask 077, not mkdir -m 700; Git for Windows mkdir -m fails its chmod => every Windows job would be local (see lib/core/state.sh:gsg_exec_mkdir)
    (umask 077 && mkdir -- "$job" && mkdir -- "$job/cwd" "$job/tmp") || return 1
    if [ "$LLM_RUN_HOLD_START" = 1 ]; then : >"$job/hold-launch" || return 1; fi
    # ^ security BASH_ENV, ENV, SHELLOPTS, BASHOPTS and BASH_XTRACEFD dropped => the launcher runs no startup file and starts untraced; env execs, pid kept
    proc_start_group LLM_RUN_PID LLM_RUN_PGID "$LLM_RUN_ENV_BIN" -u BASH_ENV -u ENV -u SHELLOPTS -u BASHOPTS -u BASH_XTRACEFD \
        "$BASH_BIN" -c "$LLM_RUN_LAUNCH" _ "$LLM_RUN_COMMON" "$LLM_RUN_SELF" "$BASH_BIN" "$@" \
        </dev/null >/dev/null 2>&1 || return 1
    [ -n "$LLM_RUN_PID" ]
}

# ^ invariant llm_run_wait JOB DEADLINE polls until the job is over or DEADLINE and stops its group; LLM_RUN_KILLED = 0 over in time, 1 not
# ^ invariant the poll is bounded by the ticks left to DEADLINE; rc 1 = the poll sleep failed (group stopped too), never a spin
llm_run_wait() {
    local job="$1" deadline="$2" i ticks rc=0
    LLM_RUN_KILLED=1
    ticks=$(((deadline - SECONDS + 1) * LLM_RUN_TICKS_PER_S))
    for ((i = 0; i < ticks; i++)); do
        if llm_run_finished "$LLM_RUN_PID" "$job"; then LLM_RUN_KILLED=0; break; fi
        if [ "$SECONDS" -ge "$deadline" ]; then break; fi
        sleep "$LLM_RUN_TICK_S" 2>/dev/null || { rc=1; break; }
    done
    proc_stop_group "$LLM_RUN_PGID" "$LLM_RUN_PID"
    return "$rc"
}

# ^ invariant prints BIN --version's stdout less one final LF; rc != 0 = it failed, ran past LLM_RUN_VERSION_SECONDS or wrote over the byte limit
# ^ why the job launcher and its group, not timeout plus a pipe; a child holding stdout kept the wait open; HOME and PATH alone, no login read (T0)
# ^ hazard $(...) drops trailing LFs => a sentinel x after the bytes keeps the length check exact; LC_ALL=C => ${#out} counts bytes
llm_run_version_line() {
    local job="$2" deadline=$((SECONDS + LLM_RUN_VERSION_SECONDS)) path out status="" LC_ALL=C
    llm_run_child_path "$1" || return 1
    path="$REPLY"
    llm_run_command "$1" || return 1
    llm_run_spawn "$job" "$3" /dev/null 1 HOME 2 "TMPDIR=$job/tmp" "PATH=$path" "${LLM_RUN_CMD[@]}" --version || return 1
    llm_run_wait "$job" "$deadline" || return 1
    [ "$LLM_RUN_KILLED" = 0 ] && [ ! -e "$job/capture-failed" ] && [ -f "$job/status" ] && status="$(<"$job/status")" && [ "$status" = "rc 0" ] || return 1
    out="$(head -c "$((LLM_RUN_VERSION_MAX_BYTES + 1))" -- "$job/out" && printf x)" || return 1
    out="${out%x}"
    [ "${#out}" -le "$LLM_RUN_VERSION_MAX_BYTES" ] || return 1
    printf '%s' "${out%$'\n'}"
}

# ^ invariant llm_run_start ADAPTER BIN BLOCK PROMPT SCHEMA JOB REG DEADLINE starts the job; rc 1 = local trouble, 2 = adapter defect, 3 = deadline passed
# ^ invariant the CLI's stdin is BLOCK, its stdout and stderr stay in JOB; the deadline is checked last before dispatch, nothing made past it
# ^ security the child gets HOME, TMPDIR, PATH and the adapter's names alone, from an empty environment; every GIT_* variable stays out
llm_run_start() {
    local adapter="$1" bin="$2" block="$3" job="$6" reg="$7" deadline="$8" name pair path
    LLM_CLI_ARGV=() LLM_CLI_ENV_PASS=() LLM_CLI_ENV_SET=() LLM_RUN_PID="" LLM_RUN_PGID=""
    [[ $deadline =~ ^[0-9]{1,12}$ ]] || return 2
    llm_run_call "$adapter" argv "$4" "$5" && llm_run_call "$adapter" env || return 2
    for name in "${LLM_CLI_ENV_PASS[@]}"; do
        gsg_re "$name" "$LLM_RUN_NAME_RE" || return 2
    done
    for pair in "${LLM_CLI_ENV_SET[@]}"; do
        [[ $pair == *=* ]] && gsg_re "${pair%%=*}" "$LLM_RUN_NAME_RE" || return 2
    done
    [ -n "${HOME:-}" ] && [ -f "$block" ] || return 1
    llm_run_child_path "$bin" || return 1
    path="$REPLY"
    llm_run_command "$bin" || return 1
    if [ "$SECONDS" -ge "$deadline" ]; then return 3; fi
    llm_run_spawn "$job" "$reg" "$block" "$((${#LLM_CLI_ENV_PASS[@]} + 1))" HOME "${LLM_CLI_ENV_PASS[@]}" \
        "$((${#LLM_CLI_ENV_SET[@]} + 2))" "TMPDIR=$job/tmp" "PATH=$path" "${LLM_CLI_ENV_SET[@]}" "${LLM_RUN_CMD[@]}" "${LLM_CLI_ARGV[@]}"
}

# ^ invariant llm_run_chunk ADAPTER BIN BLOCK PROMPT SCHEMA JOB REG DEADLINE prints one line; DEADLINE = an absolute $SECONDS of this shell
# ^ invariant the group is stopped after every run => a wrapper's leftover child dies too; a failing poll sleep = unavailable local
llm_run_chunk() {
    local adapter="$1" job="$6" deadline="$8" rc
    if ! [[ $deadline =~ ^[0-9]{1,12}$ ]]; then printf 'hook-error\n'; return 0; fi
    if [ "$SECONDS" -ge "$deadline" ]; then printf 'unavailable timeout\n'; return 0; fi
    llm_run_start "$@"
    rc=$?
    case $rc in
        0) ;;
        1) printf 'unavailable local\n'; return 0 ;;
        3) printf 'unavailable timeout\n'; return 0 ;;
        *) printf 'hook-error\n'; return 0 ;;
    esac
    if ! llm_run_wait "$job" "$deadline"; then printf 'unavailable local\n'; return 0; fi
    llm_run_classify "$adapter" "$job" "$LLM_RUN_KILLED"
}
