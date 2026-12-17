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
    status_line info CLI "$share/bin/$GSG_NAME"
    load_settings "$share/settings" 2>/dev/null || :
}

# ^ invariant sys_status_records_rows ROOT ID; the private records are read with ROOT = 1 only, an ordinary account gets one info row
sys_status_records_rows() {
    local root="$1" id="$2" phases
    if [ "$root" != 1 ]; then
        status_line info "machine records" "unavailable (needs root): state, pending, release key, account audit"
        return 0
    fi
    if [ "$SYS_ST_EXISTS" -eq 1 ]; then
        status_line info installed "version $SYS_ST_VERSION, generation $SYS_ST_GENERATION"
        if [ "$SYS_ST_TARGET" != "$SYS_TARGET" ]; then
            status_line WARNING "system config" "target drift: the machine state names $SYS_ST_TARGET; to rebind run uninstall --system, then install --system"
        fi
    elif [ ! -e "$SYS_PENDING" ]; then
        status_line PROBLEM installed "no system install (no machine state at $SYS_STATE)"
    fi
    if [ -e "$SYS_PENDING" ] || [ -L "$SYS_PENDING" ]; then
        if sys_record_read "$SYS_PENDING" "$SYS_PENDING_MAGIC" "${SYS_PENDING_KEYS[@]}"; then
            phases="${SR[phases]%"${SR[phases]##*[! ]}"}"
            status_line PROBLEM pending "pending recovery: ${SR[op]} stopped after ${phases##* }; the live command names ${SYSST_LIVE_ID:-no generation}; run install --system or uninstall --system"
        else
            status_line PROBLEM pending "the pending record cannot be used: $REPLY"
        fi
    fi
    if [ -n "$id" ] && [ "$SYS_ST_EXISTS" -eq 1 ]; then
        GSG_STATE_DIR="$SYS_GENRECS/$id" ST_VERSION="$SYS_ST_VERSION" ST_AUTO_UPDATE=no release_record_lines status_line
    fi
}

# ^ invariant status --system; rc 0 = no PROBLEM line, 1 = one or more, 2 = an ordinary account cannot read the system config or its generation
# ^ invariant GSG_SYSTEM_MODE=1 (root or the seam) reads the machine records; any other caller gets the public rows and one unavailable row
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
        printf '%s: the system config cannot be read or judged by this account; run status --system as root\n' "$GSG_NAME" >&2
        return 2
    else
        status_line PROBLEM "system config" "refused (run install --system for the reason)"
    fi
    if [ "$root" = 1 ] && ! sys_state_load 2>/dev/null; then status_line PROBLEM installed "the machine state cannot be used: $REPLY"; fi
    sys_status_hook_rows "$root"
    id="$SYSST_LIVE_ID"
    if [ "$root" = 1 ] && [ -n "${SYS_ST_GENERATION:-}" ]; then id="$SYS_ST_GENERATION"; fi
    if [ -n "$id" ]; then sys_status_generation_rows "$id" || gen_rc=$?; fi
    sys_status_records_rows "$root" "$id"
    if [ -n "$id" ] && [ "$gen_rc" -eq 0 ]; then
        GSG_SHARE="$SYS_RELEASES/$id/share" status_tools || status_line PROBLEM tools "a tool setting could not be read; the lines above are incomplete"
    fi
    if [ "$root" = 1 ] && [ "${SYS_ST_EXISTS:-0}" -eq 1 ]; then sys_snapshot_rows; fi
    status_summary
    if [ "$gen_rc" -eq 2 ] && [ "$root" != 1 ]; then return 2; fi
    [ "$STATUS_PROBLEMS" -eq 0 ]
}
