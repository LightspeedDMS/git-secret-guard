# shellcheck shell=bash

SYSST_LIVE_ID=""

# ^ invariant line 1 = the probe line of hooklist_probe_line; line 2 = "class TAB id" (gen none foreign hidden; fail = no probe); the command is never printed
# ^ invariant hidden = the command names a valid generation whose settings this account cannot read (review D-N1); id only, never a value
# ^ security the system scope alone (GIT_CONFIG_GLOBAL=/dev/null) in a throwaway bare repository; the temp dir goes with the subshell's EXIT trap
sys_status_probe() {
    (
        work="$(mktemp -d)" || {
            printf 'fail\tmktemp\t1\tcannot create a temp directory\nfail\t\n'
            exit 0
        }
        trap 'rm -rf -- "$work"' EXIT
        sys_signal_traps || { printf 'fail\tproc\t1\tcannot load lib/core/proc.sh\nfail\t\n'; exit 0; }
        export GIT_CONFIG_GLOBAL=/dev/null
        hooklist_probe_line "$work"
        got="$("$SYS_GIT" --git-dir="$work/repo" config --get "$SYS_CMD_KEY" 2>/dev/null)" || got=""
        if [ -z "$got" ]; then
            printf 'none\t\n'
        elif sys_cmd_generation "$got"; then
            printf 'gen\t%s\n' "$REPLY"
        else
            rest="${got#*"$SYS_RELEASES/"}" id="${rest%%/*}"
            if [ "$rest" != "$got" ] && sys_gen_id_valid "$id" && [ ! -r "$SYS_RELEASES/$id/share/settings" ]; then
                printf 'hidden\t%s\n' "$id"
            else
                printf 'foreign\t\n'
            fi
        fi
    )
}

# ^ invariant sys_status_hook_rows ROOT; one row per event and one for the winning command; SYSST_LIVE_ID = the generation it names ("" = none of ours)
# ^ invariant ROOT = 1 compares the command with the state's generation; any other value = an ordinary account; it sees the class alone
sys_status_hook_rows() {
    local root="$1" out probe class kind rest pre msg ev st
    SYSST_LIVE_ID=""
    out="$(sys_status_probe)"
    probe="${out%%$'\n'*}" class="${out#*$'\n'}"
    kind="${probe%%$'\t'*}" rest="${probe#*$'\t'}"
    pre="${rest%%$'\t'*}" rest="${rest#*$'\t'}"
    msg="${rest%%$'\t'*}"
    if [ "$kind" != ok ]; then
        status_line PROBLEM events "the neutral git hook list failed (${probe//[[:cntrl:]]/ }); commits may be unscanned"
    else
        for ev in pre-commit commit-msg; do
            st="$pre"
            if [ "$ev" = commit-msg ]; then st="$msg"; fi
            case "$st" in
                effective) status_line ok "event $ev" effective ;;
                absent) status_line PROBLEM "event $ev" "MISSING (git-secret-guard is not in git hook list $ev of the system scope)" ;;
                *) status_line PROBLEM "event $ev" "$st (git hook list $ev of the system scope)" ;;
            esac
        done
    fi
    case "${class%%$'\t'*}" in
        gen)
            SYSST_LIVE_ID="${class#*$'\t'}"
            if [ "$root" = 1 ] && [ "$SYSST_LIVE_ID" != "${SYS_ST_GENERATION:-}" ]; then
                status_line PROBLEM command "MISMATCH (ours, other generation $SYSST_LIVE_ID; the machine state names ${SYS_ST_GENERATION:-none})"
            else
                status_line ok command "ours, generation $SYSST_LIVE_ID"
            fi
            ;;
        hidden) SYSST_LIVE_ID="${class#*$'\t'}"; status_line info command "generation $SYSST_LIVE_ID (this account cannot read it)" ;;
        none) status_line PROBLEM command "MISSING (no hook.git-secret-guard.command in the system scope)" ;;
        foreign) status_line PROBLEM command "MISMATCH (foreign: the winning hook.git-secret-guard.command names no protected generation)" ;;
        *) status_line PROBLEM command "UNKNOWN (the system-scope probe could not run)" ;;
    esac
}

# ^ invariant sys_status_generation_rows ID; rc 2 = this account cannot read the generation (machine baseline not judged), else rc 0
sys_status_generation_rows() {
    local id="$1" share="$SYS_RELEASES/$1/share"
    if [ ! -r "$share/settings" ]; then
        status_line info generation "$id ($share cannot be read by this account)"
        return 2
    fi
    if sys_gen_protected "$SYS_RELEASES/$id"; then
        status_line ok generation "$id ($share, protected)"
    else
        status_line PROBLEM generation "$id (not protected: $REPLY)"
    fi
    if sys_glob_names "$SYS_RELEASES" 2>/dev/null; then status_line info "generations on disk" "${SYS_NAMES[*]}"; fi
    sys_cli_name "$id"
    status_line info CLI "$REPLY"
    load_settings "$share/settings" 2>/dev/null || :
}

# ^ invariant Windows only; the Git for Windows now installed against the one the state recorded (git_binding); a Git setup replaces its files
# ^ why WARNING, not PROBLEM; the hook of the generation still runs after an upgrade, install and update refuse until the change is accepted
sys_status_git_row() {
    local root
    if ! win_git_binding; then status_line WARNING "Git for Windows" "not checked: $REPLY"; return 0; fi
    if [ "$REPLY" = "$SYS_ST_BINDING" ]; then status_line ok "Git for Windows" "git ${REPLY%% *}, unchanged since the install"; return 0; fi
    root="${WIN_GIT_BIN%/*/bin}"
    status_line WARNING "Git for Windows" \
        "changed since the install (git ${SYS_ST_BINDING%% *} then, git ${REPLY%% *} now); if you changed it, run install --system --git \"$root\""
}

# ^ invariant sys_status_records_rows ROOT ID; the private records are read with ROOT = 1 only, an ordinary account gets one info row
sys_status_records_rows() {
    local root="$1" id="$2" phases au=no
    if [ "$root" != 1 ]; then
        sys_admin_word
        status_line info "machine records" "unavailable (needs $REPLY): state, pending, release key, account audit, auto-update"
        return 0
    fi
    if [ "$SYS_ST_EXISTS" -eq 1 ]; then
        status_line info installed "version $SYS_ST_VERSION, generation $SYS_ST_GENERATION"
        if sys_is_windows; then sys_status_git_row; fi
        if [ "$SYS_ST_TARGET" != "$SYS_TARGET" ]; then
            status_line WARNING "system config" "target drift: the machine state names $SYS_ST_TARGET; to rebind run uninstall --system, then install --system"
        fi
    elif [ ! -e "$SYS_PENDING" ]; then
        status_line PROBLEM installed "no system install (no machine state at $SYS_STATE)"
    fi
    if [ -e "$SYS_PENDING" ] || [ -L "$SYS_PENDING" ]; then
        if sys_pending_load; then
            phases="${SR[phases]%"${SR[phases]##*[! ]}"}"
            status_line PROBLEM pending "pending recovery: ${SR[op]} stopped after ${phases##* }; the live command names ${SYSST_LIVE_ID:-no generation}; run install --system or uninstall --system"
        else
            status_line PROBLEM pending "the pending record cannot be used: $REPLY"
        fi
    fi
    if [ -n "$id" ] && [ "$SYS_ST_EXISTS" -eq 1 ]; then
        if [ "$SYS_AU_ENROLLED" -eq 1 ]; then au=yes; fi
        GSG_STATE_DIR="$SYS_GENRECS/$id" ST_VERSION="$SYS_ST_VERSION" ST_AUTO_UPDATE="$au" release_record_lines status_line
    fi
}

# ^ invariant #188 design §5; the rows of status --system and doctor --system for the machine auto-update; codes, versions, ids and our paths only
SYSST_AU_WHY=""
SYSST_STALE_SECONDS=$((7 * 86400))
SYSST_STATE_RE='^[a-z-]{1,32}$'
SYSST_SPAN_RE='^([0-9]{1,9})(\.[0-9]{1,9})?(y|month|w|d|h|min|s|ms|us)$'
SYSST_SPAN_MAX=12

# ^ invariant SYSST_AU_WHY = "" after a usable or missing autoupdate record, else why it cannot be used; SYS_AU_* hold the record
sys_status_au_load() {
    SYSST_AU_WHY=""
    sys_autoupdate_load || SYSST_AU_WHY="$REPLY"
}

# ^ external systemctl show prints a USec property as a timespan ("2w 17h 17min 51.691619s"), never a number (systemd 252 and 259, probe P6)
# ^ invariant sys_status_span TEXT sets REPLY = whole seconds; rc 1 = empty, infinity, more than SYSST_SPAN_MAX parts or any other text
sys_status_span() {
    local rest="$1" part n s=0 i
    if [ -z "$rest" ] || [ "${#rest}" -gt 200 ]; then return 1; fi
    for ((i = 0; i < SYSST_SPAN_MAX; i++)); do
        part="${rest%% *}"
        gsg_re "$part" "$SYSST_SPAN_RE" SYSST_SPAN_RE || return 1
        n=$((10#${BASH_REMATCH[1]}))
        case "${BASH_REMATCH[3]}" in
            y) n=$((n * 31557600)) ;;
            month) n=$((n * 2629800)) ;;
            w) n=$((n * 604800)) ;;
            d) n=$((n * 86400)) ;;
            h) n=$((n * 3600)) ;;
            min) n=$((n * 60)) ;;
            s) ;;
            *) n=0 ;;
        esac
        s=$((s + n))
        if [ "$part" = "$rest" ]; then
            REPLY="$s"
            return 0
        fi
        rest="${rest#* }"
    done
    return 1
}

# ^ external NextElapseUSecMonotonic counts from boot (Realtime is empty with OnActiveSec, probe P6) => minus /proc/uptime gives the wait
sys_status_next() {
    local at up=""
    sys_status_span "$1" || return 1
    at="$REPLY"
    { read -r up _ </proc/uptime; } 2>/dev/null || return 1
    up="${up%%.*}"
    gsg_re "$up" '^[0-9]{1,12}$' SYSST_UPTIME_RE || return 1
    at=$((at - 10#$up))
    if [ "$at" -le 0 ]; then
        REPLY="next run due now"
    elif [ "$at" -lt 7200 ]; then
        REPLY="next run in about $(((at + 59) / 60)) min"
    else
        REPLY="next run in about $((at / 3600)) h"
    fi
}

# ^ invariant one show of the timer bounded by SYS_JOB_PROBE_SECONDS; SYSST_LOAD, _FILE and _ACTIVE stay "" unless [a-z-]; SYSST_NEXT is only parsed
sys_status_timer() {
    local out line n=0 v
    SYSST_LOAD="" SYSST_FILE="" SYSST_ACTIVE="" SYSST_NEXT=""
    out="$("$SYS_JOB_TIMEOUT" --foreground -k "$SYS_JOB_KILL_SECONDS" "$SYS_JOB_PROBE_SECONDS" "$SYS_JOB_SYSTEMCTL" show \
        --property=LoadState,UnitFileState,ActiveState,NextElapseUSecMonotonic "$SYS_JOB_TIMER" 2>/dev/null)" || return 1
    while [ -n "$out" ] && [ "$n" -lt "$SYS_JOB_SHOW_MAX" ]; do
        n=$((n + 1))
        line="${out%%$'\n'*}"
        if [ "$line" = "$out" ]; then out=""; else out="${out#*$'\n'}"; fi
        v="${line#*=}"
        if [ "${line%%=*}" = NextElapseUSecMonotonic ]; then SYSST_NEXT="$v" && continue; fi
        gsg_re "$v" "$SYSST_STATE_RE" SYSST_STATE_RE || continue
        case "${line%%=*}" in
            LoadState) SYSST_LOAD="$v" ;;
            UnitFileState) SYSST_FILE="$v" ;;
            ActiveState) SYSST_ACTIVE="$v" ;;
        esac
    done
}

# ^ invariant sys_status_job_row ROOT TOOLS; PROBLEM only for ROOT = 1 on an enrolled machine; any other account gets info at most (it cannot read the record)
# ^ invariant sys_status_ld_row ROOT TOOLS = the macOS form of sys_status_job_row; launchd has no next-run time (design §9a)
# ^ security the file another job of our label loads is never printed (#87 values rule); last exit and runs only as digits
sys_status_ld_row() {
    local bad=info last runs rc=0
    if [ "$1" = 1 ]; then bad=PROBLEM; fi
    if [ "$1" = 1 ] && [ "$SYS_AU_JOB" = pending ]; then
        status_line WARNING job "setup incomplete; run install --system --auto-update"
        return 0
    fi
    if [ "$2" != 1 ]; then
        status_line "$bad" job "not checked (launchctl, sha256sum or timeout is not a protected program in the trusted folders)"
        return 0
    fi
    if ! sys_ld_print; then status_line "$bad" job "not checked ($REPLY)" && return 0; fi
    if [ "$SYS_LD_LOADED" -ne 1 ] && [ "$1" = 1 ]; then
        status_line "$bad" job "missing ($SYS_LD_LABEL is not loaded); run install --system --auto-update"
        return 0
    fi
    if [ "$SYS_LD_LOADED" -ne 1 ]; then status_line info job "none ($SYS_LD_LABEL is not loaded)" && return 0; fi
    if [ "$SYS_LD_PATH" != "${SYS_JOB_PATHS[1]}" ]; then
        status_line "$bad" job "loaded from another file (launchctl print system/$SYS_LD_LABEL names it)"
        return 0
    fi
    sys_ld_disabled || rc=$?
    case "$rc" in
        0) status_line "$bad" job "disabled ($SYS_LD_LABEL in launchctl print-disabled system); no update runs" && return 0 ;;
        2) status_line "$bad" job "not checked (launchctl print-disabled system failed)" && return 0 ;;
    esac
    last=unknown runs=unknown
    if [ "$SYS_LD_LAST" = "(never exited)" ] || gsg_re "$SYS_LD_LAST" '^-?[0-9]{1,10}$' SYSST_LD_NUM_RE; then last="$SYS_LD_LAST"; fi
    if gsg_re "$SYS_LD_RUNS" '^[0-9]{1,10}$' SYSST_LD_RUNS_RE; then runs="$SYS_LD_RUNS"; fi
    status_line ok job "LaunchDaemon $SYS_LD_LABEL, every hour; last exit $last ($runs runs)"
}

# ^ invariant sys_status_wt_row ROOT TOOLS = the Windows form of sys_status_job_row; the last result is Windows' own code, 0x00000000 = the update ended well
# ^ security no text of a foreign task is printed (#87 values rule); the job identity row names what differs
sys_status_wt_row() {
    local bad=info last=unknown next=unknown
    if [ "$1" = 1 ]; then bad=PROBLEM; fi
    if [ "$1" = 1 ] && [ "$SYS_AU_JOB" = pending ]; then
        status_line WARNING job "setup incomplete; run install --system --auto-update"
    elif [ "$2" != 1 ]; then
        status_line "$bad" job "not checked (schtasks, sha256sum or timeout is not a protected program in the trusted folders)"
    elif ! sys_wt_read; then
        status_line "$bad" job "not checked ($REPLY)"
    elif [ "${SYS_WT[job]}" = absent ] && [ "$1" = 1 ]; then
        status_line "$bad" job "missing (no task $SYS_WT_NAME); run install --system --auto-update"
    elif [ "${SYS_WT[job]}" = absent ]; then
        status_line info job "none (no task $SYS_WT_NAME is visible to this account)"
    elif [ "${SYS_WT[enabled]}" != yes ]; then
        status_line "$bad" job "disabled ($SYS_WT_NAME); no update runs"
    else
        if gsg_re "${SYS_WT[last]}" '^(never|0x[0-9A-F]{8})$' SYSST_WT_LAST_RE; then last="${SYS_WT[last]}"; fi
        if gsg_re "${SYS_WT[next]}" '^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}$' SYSST_WT_NEXT_RE; then next="${SYS_WT[next]}"; fi
        status_line ok job "task $SYS_WT_NAME, every hour; last result $last, next run $next"
    fi
}

sys_status_job_row() {
    local bad=info
    if sys_is_darwin; then sys_status_ld_row "$@"; return; fi
    if sys_is_windows; then sys_status_wt_row "$@"; return; fi
    if [ "$1" = 1 ]; then bad=PROBLEM; fi
    if [ "$1" = 1 ] && [ "$SYS_AU_JOB" = pending ]; then
        status_line WARNING job "setup incomplete; run install --system --auto-update"
    elif [ "$2" != 1 ]; then
        status_line "$bad" job "not checked (systemctl, sha256sum or timeout is not a protected program in the trusted folders)"
    elif ! sys_status_timer; then
        status_line "$bad" job "not checked (systemctl show $SYS_JOB_TIMER failed or gave no answer within $SYS_JOB_PROBE_SECONDS seconds)"
    elif [ "$SYSST_LOAD" = masked ] || [ "${SYSST_FILE%-runtime}" = masked ]; then
        status_line "$bad" job "masked ($SYS_JOB_TIMER); no update runs"
    elif [ "$SYSST_LOAD" != loaded ] && [ "$1" = 1 ]; then
        status_line "$bad" job "missing ($SYS_JOB_TIMER is ${SYSST_LOAD:-unknown}); run install --system --auto-update"
    elif [ "$SYSST_LOAD" != loaded ]; then
        status_line info job "none ($SYS_JOB_TIMER is ${SYSST_LOAD:-unknown})"
    elif [ "$SYSST_FILE" != enabled ]; then
        status_line "$bad" job "${SYSST_FILE:-unknown} ($SYS_JOB_TIMER); systemctl enable --now $SYS_JOB_TIMER turns it on"
    elif [ "$SYSST_ACTIVE" != active ]; then
        status_line "$bad" job "enabled, timer ${SYSST_ACTIVE:-unknown}; no update runs"
    else
        sys_status_next "$SYSST_NEXT" || REPLY="next run not known"
        status_line ok job "enabled, timer active, $REPLY"
    fi
}

# ^ security a drop-in path or fragment systemd reports is never printed (#87 values rule); the row names the unit and the show to run
# ^ invariant sys_status_job_words sets SYSST_LOG_HINT (where a run's output goes), SYSST_OURS (the job's parts), SYSST_FIRST_RUN for the platform
# ^ external launchd's StartInterval has no next-run time => the macOS first-run text names none (review R2-7)
sys_status_job_words() {
    SYSST_LOG_HINT="journalctl -u $SYS_JOB_SERVICE"
    SYSST_OURS="ours (service, timer and action unchanged, no drop-in)"
    SYSST_FIRST_RUN="the first run is 5 to 15 minutes after the timer starts; the job row gives the next run"
    if sys_is_darwin; then
        SYSST_LOG_HINT="$SYS_VAR/update.log"
        SYSST_OURS="ours (plist and action unchanged, loaded from the plist)"
        SYSST_FIRST_RUN="the first run is within an hour after the job loads"
    fi
    if sys_is_windows; then
        SYSST_LOG_HINT="$SYS_VAR/update.log"
        SYSST_OURS="ours (task, wrapper and action unchanged)"
        SYSST_FIRST_RUN="the first run is 5 to 15 minutes after the install; the job row gives the next run"
    fi
}

sys_status_identity_row() {
    local i u
    sys_status_job_words
    for i in 0 1 2; do
        if [ ! -f "${SYS_JOB_PATHS[$i]}" ]; then
            status_line PROBLEM "job identity" "${SYS_JOB_PATHS[$i]} is missing; run install --system --auto-update"
            return 0
        fi
    done
    if sys_job_owned remove; then
        status_line ok "job identity" "$SYSST_OURS"
        return 0
    fi
    u="${REPLY#the unit }"
    u="${u%% *}"
    case "$REPLY" in
        "the unit $u has drop-ins ("*) REPLY="the unit $u has drop-ins (systemctl show $u lists them)" ;;
        "the unit $u is loaded from "*) REPLY="the unit $u is loaded from another file (systemctl show $u names it)" ;;
    esac
    status_line PROBLEM "job identity" "$REPLY"
}

sys_status_capture() { SYSST_CAP="$3"; }

# ^ invariant sys_status_epoch YYYY-MM-DDTHH:MM:SSZ sets REPLY = its Unix time (shape checked by the record); see install_system_lock.sh:sys_civil_epoch
sys_status_epoch() {
    sys_civil_epoch $((10#${1:0:4})) $((10#${1:5:2})) $((10#${1:8:2})) $((10#${1:11:2})) $((10#${1:14:2})) $((10#${1:17:2}))
}

# ^ invariant verified at update only for the live generation whose release record says verified by update; else the record's own verdict (#128)
# ^ invariant checked_at older than SYSST_STALE_SECONDS = no run for 7 days; else window_start older = no current or updated run for 7 days; one row
# ^ invariant a PR A record without window_start (ws = "") => the checked_at rule alone judges its age
sys_status_last_row() {
    local f="$SYS_VAR/update" lvl=info text res reason at g now stamp ws
    if [ ! -e "$f" ] && [ ! -L "$f" ]; then
        sys_status_job_words
        status_line info "last update" "none recorded yet ($SYSST_FIRST_RUN)"
        return 0
    fi
    if ! sys_update_record_read "$f"; then
        status_line WARNING "last update" "$REPLY"
        return 0
    fi
    res="${SR[result]}" reason="${SR[reason]}" at="${SR[checked_at]}" g="${SR[generation]}" ws="${SR[window_start]}"
    case "$res" in
        updated) lvl=ok text="updated ${SR[from]} -> ${SR[to]} at $at" ;;
        current) lvl=ok text="current ${SR[from]} at $at" ;;
        *)
            text="$res${reason:+ ($reason)} at $at"
            if [ "$res" = failed ] || AR_RESULT="$res" AR_REASON="$reason" autoupdate_report_refused; then lvl=WARNING; fi
            ;;
    esac
    if [ "$lvl" = ok ] && [ "$g" != "${SYS_ST_GENERATION:-}" ]; then
        text+=" (generation $g; the live generation is ${SYS_ST_GENERATION:-none})"
    elif [ "$lvl" = ok ] && GSG_STATE_DIR="$SYS_GENRECS/$g" release_record_read && [ "$RR_VERDICT" = verified ] && [ "$RR_BY" = update ]; then
        text+=" (generation $g, verified at update)"
    elif [ "$lvl" = ok ]; then
        GSG_STATE_DIR="$SYS_GENRECS/$g" ST_VERSION="$SYS_ST_VERSION" release_record_verdict_line sys_status_capture
        text+=" (generation $g; release: $SYSST_CAP)"
    fi
    sys_status_job_words
    sys_status_epoch "$at"
    stamp="$REPLY"
    printf -v now '%(%s)T' -1
    if [ $((now - stamp)) -gt "$SYSST_STALE_SECONDS" ]; then
        lvl=WARNING text+="; no run recorded for more than 7 days ($SYSST_LOG_HINT)"
    elif [ -n "$ws" ] && sys_status_epoch "$ws" && [ $((now - REPLY)) -gt "$SYSST_STALE_SECONDS" ]; then
        lvl=WARNING text+="; no current or updated run for more than 7 days ($SYSST_LOG_HINT)"
    fi
    status_line "$lvl" "last update" "$text"
}

# ^ invariant the checkout is read as data (its VERSION by bash), no git runs on it; update --system judges it with the D9 check
sys_status_checkout_row() {
    local co="$SYS_AU_CHECKOUT" v=""
    if ! sys_path_protected "$co" dir; then
        status_line WARNING checkout "$co (not protected: $REPLY; updates skip it as untrusted-checkout)"
        return 0
    fi
    { IFS= read -r v <"$co/VERSION"; } 2>/dev/null || v=""
    if gsg_re "$v" "$SYS_VERSION_RE" SYS_VERSION_RE; then v="v$v"; else v="no readable VERSION"; fi
    status_line info checkout "$co at $v (protected)"
}

# ^ security REPLY = TEXT in single quotes for a shell paste; a quote inside is closed, escaped and reopened
sys_status_quote() { REPLY="'${1//\'/\'\\\'\'}'"; }

# ^ invariant sys_status_drift_rows MODE; root only; none with a pending record (recovery first) or a state naming another system config
# ^ security MODE doctor prints the restore lines of doc:system-install#restore-the-system-config-by-hand with the state's command; never a live value
sys_status_drift_rows() {
    local why="the managed keys differ from the machine state; automatic updates skip (config-drift) until they are restored" g
    if [ "${SYS_ST_EXISTS:-0}" -ne 1 ] || [ -e "$SYS_PENDING" ] || [ -L "$SYS_PENDING" ] || [ "$SYS_ST_TARGET" != "$SYS_TARGET" ]; then return 0; fi
    sys_cfg_values "$SYS_TARGET" 2>/dev/null || return 0
    if sys_cfg_is "$SYS_ST_COMMAND" pre-commit commit-msg; then return 0; fi
    if [ "$1" != doctor ]; then
        status_line PROBLEM "system config" "$why; run doctor --system for the lines to restore them"
        return 0
    fi
    g="as root"
    if sys_is_windows; then g="in Git Bash opened as administrator"; fi
    status_line PROBLEM "system config" "$why; $g run:"
    sys_status_quote "$SYS_GIT"
    g="$REPLY"
    sys_status_quote "$SYS_ST_COMMAND"
    printf '    %s config --system --replace-all %s %s\n' "$g" "$SYS_CMD_KEY" "$REPLY"
    printf '    %s config --system --replace-all %s pre-commit\n' "$g" "$SYS_EV_KEY"
    printf '    %s config --system --add %s commit-msg\n' "$g" "$SYS_EV_KEY"
}

# ^ invariant sys_status_update_rows ROOT MODE (status, doctor); ROOT = 1 after sys_status_au_load; the section never feeds doctor's exit status
sys_status_update_rows() {
    local tools=0
    status_section auto-update
    if [ "$1" != 1 ]; then
        if sys_job_tools 2>/dev/null; then tools=1; fi
        sys_status_job_row 0 "$tools"
        return 0
    fi
    if [ -n "$SYSST_AU_WHY" ]; then
        status_line PROBLEM auto-update "the record $SYS_VAR/autoupdate cannot be used: $SYSST_AU_WHY"
    elif [ "$SYS_AU_ENROLLED" -ne 1 ]; then
        status_line info auto-update "off (install --system --auto-update turns it on)"
    else
        if sys_job_tools 2>/dev/null; then tools=1; fi
        sys_status_job_row 1 "$tools"
        if [ "$tools" -eq 1 ]; then sys_status_identity_row; fi
        sys_status_last_row
        sys_status_checkout_row
    fi
    sys_status_drift_rows "$2"
}

# ^ invariant status --system; rc 0 = no PROBLEM line, 1 = one or more, 2 = an ordinary account cannot read the system config or its generation
# ^ invariant GSG_SYSTEM_MODE=1 (root or the seam) reads the machine records; any other caller gets the public rows and one unavailable row
SYS_ST_GW_RE='^.{5}w.{4}[.+]? +[0-9]+ +[0-9]+ +([0-9]+) '
# ^ invariant sys_status_mac_rows prints the macOS rows of design §8 (owner, admin group write, config owner, Apple Git); runs no brew and no /usr/bin/git
sys_status_mac_rows() {
    local line u ack="not acknowledged by this account (a read-only view)"
    if [ -n "${SYS_BREW_ACK:-}" ]; then ack="acknowledged by $SYS_BREW_ACK"; fi
    status_line info "Homebrew owner" "$SYS_BREW_NAME (uid $SYS_BREW_UID), $ack; it can act as root through $SYS_BREW_PREFIX"
    line="$(LC_ALL=C "$SYS_LS" -ldn -- "$SYS_BREW_PREFIX" 2>/dev/null)" || line=""
    if gsg_re "$line" "$SYS_ST_GW_RE" SYS_ST_GW_RE && [ "${BASH_REMATCH[1]}" = "${BREW_SYS_ADMIN_GID:-}" ]; then
        status_line info "admin group" "$SYS_BREW_PREFIX is writable by the admin group (accepted: admins can already use sudo)"
    fi
    # ^ why the Homebrew owner, not a recorded owner; the state keeps none => a root-owned file a killed run left is what this row finds
    if [ -n "${SYS_TARGET:-}" ] && [ -e "$SYS_TARGET" ] && u="$(stat -c %u -- "$SYS_TARGET" 2>/dev/null)" && [ "$u" != "$SYS_BREW_UID" ]; then
        status_line WARNING "config owner" \
            "$SYS_TARGET is owned by uid $u, not the Homebrew owner (uid $SYS_BREW_UID); Homebrew cannot update it: sudo chown $SYS_BREW_UID $SYS_TARGET"
    fi
    sys_apple_git_row
    status_line "$SYS_APPLE_LEVEL" "Apple Git" "$REPLY"
}

# ^ invariant sys_status_tools ID; the tools rows of generation ID from its own settings
# ^ hazard status_launchctl reads the per-user ST_TIMER, never set here => set -u ends status --system on macOS (#189 D7); no = no LaunchAgent row
sys_status_tools() {
    GSG_SHARE="$SYS_RELEASES/$1/share" ST_TIMER=no status_tools || status_line PROBLEM tools "a tool setting could not be read; the lines above are incomplete"
}

system_status_run() {
    local root=0 id gen_rc=0
    # shellcheck disable=SC2034 # read by lib/inspect/status.sh:status_line and status_summary
    STATUS_PROBLEMS=0 STATUS_WARNINGS=0 STATUS_SECTION=""
    if [ "${GSG_SYSTEM_MODE:-0}" = 1 ]; then root=1; fi
    sys_paths_init || return 1
    status_section system
    if ! sys_git_select >/dev/null 2>&1; then
        status_line PROBLEM git "no trusted git $GSG_MIN_GIT_MAJOR.$GSG_MIN_GIT_MINOR or newer in ${SYS_TRUSTED_DIRS[*]}"
        status_summary
        return 1
    fi
    status_line ok git "$SYS_GIT"
    # ^ external git var GIT_CONFIG_SYSTEM fails on a system config this account cannot read => SYS_TARGET stays empty, nothing can be judged
    if sys_target_resolve >/dev/null 2>&1; then
        status_line ok "system config" "$SYS_TARGET"
    elif [ "$root" != 1 ]; then
        sys_admin_word
        printf '%s: the system config cannot be read or judged by this account; run status --system as %s\n' "$GSG_NAME" "$REPLY" >&2
        return 2
    else
        status_line PROBLEM "system config" "refused (run install --system for the reason)"
    fi
    if sys_is_darwin; then sys_status_mac_rows; fi
    if [ "$root" = 1 ] && ! sys_state_load 2>/dev/null; then status_line PROBLEM installed "the machine state cannot be used: $REPLY"; fi
    if [ "$root" = 1 ]; then sys_status_au_load; fi
    sys_status_hook_rows "$root"
    id="$SYSST_LIVE_ID"
    if [ "$root" = 1 ] && [ -n "${SYS_ST_GENERATION:-}" ]; then id="$SYS_ST_GENERATION"; fi
    if [ -n "$id" ]; then sys_status_generation_rows "$id" || gen_rc=$?; fi
    sys_status_records_rows "$root" "$id"
    if [ -n "$id" ] && [ "$gen_rc" -eq 0 ]; then
        sys_status_tools "$id"
    fi
    sys_status_update_rows "$root" status
    if [ "$root" = 1 ] && [ "${SYS_ST_EXISTS:-0}" -eq 1 ]; then sys_snapshot_rows; fi
    status_summary
    if [ "$gen_rc" -eq 2 ] && [ "$root" != 1 ]; then return 2; fi
    [ "$STATUS_PROBLEMS" -eq 0 ]
}
