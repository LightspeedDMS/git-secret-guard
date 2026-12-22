# shellcheck shell=bash

SV_FOUND=0
SV_OK=0
SV_ID=""
SV_SHARE=""
SV_CMD=""
SV_CLI=""
SV_REASON=""

# ^ why an early return off Linux, macOS (#189) and Git for Windows (#190), not a git run; --system refuses elsewhere; a failed fill counts as Linux
# ^ why sys_is_windows, not GSG_UNAME_S; the Windows bodies run only under a bash of Git for Windows, as every --system command
sv_platform_off() { gsg_os_fill && [ "$GSG_UNAME_S" != Linux ] && [ "$GSG_UNAME_S" != Darwin ] && ! sys_is_windows; }

# ^ invariant sv_releases ROOT sets SYS_OPT, SYS_VAR and SYS_RELEASES (locals of sv_detect); rc 1 = the machine folders are unknown
sv_releases() {
    SYS_OPT="$1/opt/git-secret-guard" SYS_VAR=""
    if sys_is_windows && ! win_machine_paths "$1"; then return 1; fi
    SYS_RELEASES="$SYS_OPT/releases"
}

# ^ invariant SV_FOUND=1 = git's scoped listing holds a system-scope hook.git-secret-guard key; SV_OK=1 = it is exactly a protected generation's stanza
# ^ invariant the caller's env decides => GIT_CONFIG_NOSYSTEM=1 lists no system scope, SV_FOUND stays 0 and nothing new is printed (design §0.8)
# ^ security the machine globals are locals here; plain mode keeps its own SYS_* and GSG_RELEASE_KEY_RECORD, a seam counts only for a non-root uid
# shellcheck disable=SC2034 # SV_REASON is read by lib/inspect/status.sh and lib/inspect/doctor.sh
sv_detect() {
    local i root="" n_cmd=0 n_ev=0 pre=0 msg=0 cmd=""
    # shellcheck disable=SC2034 # SYS_DIRS_OK is read by lib/install/install_system_paths.sh:sys_entry_ok, called below
    local SYS_OPT SYS_VAR SYS_RELEASES SYS_DIRS_OK=""
    local -a SYS_TRUSTED_UIDS=(0)
    SV_FOUND=0 SV_OK=0 SV_ID="" SV_SHARE="" SV_CMD="" SV_REASON=""
    if sv_platform_off; then return 0; fi
    hp_records -C / config --show-scope --show-origin -z --get-regexp '^hook\.git-secret-guard\.' || return 0
    for ((i = 0; i + 2 < ${#GSG_HP_OUT[@]}; i += 3)); do
        if [ "${GSG_HP_OUT[i]}" != system ]; then continue; fi
        SV_FOUND=1
        doctor_split_record "${GSG_HP_OUT[i + 2]}"
        case "$REC_KEY" in
            hook.git-secret-guard.command) n_cmd=$((n_cmd + 1)) cmd="$REC_VALUE" ;;
            hook.git-secret-guard.event)
                n_ev=$((n_ev + 1))
                if [ "$REC_VALUE" = pre-commit ]; then pre=1; elif [ "$REC_VALUE" = commit-msg ]; then msg=1; fi
                ;;
        esac
    done
    if [ "$SV_FOUND" -eq 0 ]; then return 0; fi
    if sys_test_mode; then root="$GSG_SYSTEM_TEST_ROOT" && SYS_TRUSTED_UIDS+=("$EUID") && sys_seam_announce; fi
    if ! sv_releases "$root"; then SV_REASON="the machine folders are unknown: $REPLY" && return 0; fi
    if [ "$n_cmd" -ne 1 ]; then SV_REASON="the system config has $n_cmd hook commands, want one" && return 0; fi
    if [ "$n_ev" -ne 2 ] || [ "$pre" -ne 1 ] || [ "$msg" -ne 1 ]; then SV_REASON="the system config does not list exactly the events pre-commit and commit-msg" && return 0; fi
    if ! sys_cmd_generation "$cmd"; then SV_REASON="the system hook command names no protected generation in $SYS_RELEASES" && return 0; fi
    SV_ID="$REPLY" SV_SHARE="$SYS_RELEASES/$REPLY/share"
    if ! sys_gen_protected "${SV_SHARE%/share}"; then SV_REASON="generation $SV_ID is not protected: $REPLY" && return 0; fi
    if ! sys_cli_name "$SV_ID"; then SV_REASON="the command of generation $SV_ID cannot be named" && return 0; fi
    SV_CLI="$REPLY" SV_CMD="$cmd" SV_OK=1
}

# ^ invariant without a per-user state a recognised generation becomes GSG_SHARE => tools, settings, rule file and the wanted command are the generation's
# ^ order before DR_HOOK_CMD and before the record's config check (design §7.2); a broken per-user state stays the user's, doctor_check_state reports it
sv_adopt_share() {
    if sv_platform_off; then return 0; fi
    if [ -z "${GSG_GIT:-}" ]; then lifecycle_require_git 2>/dev/null || return 0; fi
    sv_detect
    if [ "$SV_OK" -eq 1 ] && [ ! -e "$GSG_STATE_FILE" ] && [ ! -L "$GSG_STATE_FILE" ]; then
        GSG_SHARE="$SV_SHARE"
        # shellcheck disable=SC2034 # read by lib/integrations/desktop/desktop_git_report.sh:desktop_git_state
        DG_SYSTEM_ONLY=1
    fi
}

# ^ invariant REPLY = the hook command git runs in the caller's env (the last scope wins); rc 1 = none or unreadable; the value is never printed
sv_winner_cmd() {
    REPLY=""
    hp_records -C / config -z --get hook.git-secret-guard.command || return 1
    REPLY="${GSG_HP_OUT[0]:-}"
}

# ^ invariant sv_coexist_lines CB, only with a per-user install (GSG_SHARE = the user's share); CB level label text gets one info line or none
# ^ invariant reads the SV_* of the caller's sv_detect in this run (doctor = sv_adopt_share) => one listing per command (W1)
# ^ invariant a winner equal to neither command gets no line here => the existing config and listing checks print its PROBLEM (design §7.2)
sv_coexist_lines() {
    local cb="$1" user_cmd winner
    if [ "$SV_OK" -ne 1 ]; then return 0; fi
    user_cmd="$(hook_command_text "$GSG_SHARE" "$(share_recorded_bash "$GSG_SHARE")" 2>/dev/null)" || return 0
    sv_winner_cmd || return 0
    winner="$REPLY"
    if [ "$winner" = "$user_cmd" ]; then
        "$cb" info "system install" "system generation $SV_ID also installed; the per-user command wins"
    elif [ "$winner" = "$SV_CMD" ]; then
        "$cb" info "system install" "system generation $SV_ID; the system command wins"
    fi
}

# ^ invariant one line after a plain install when a recognised system stanza also covers the account; rc 0 always => install's status never changes
system_coexist_note() {
    sv_detect
    if [ "$SV_OK" -eq 1 ]; then
        printf '%s: a system install (generation %s) also covers this account; the per-user command wins; to hand over: %s uninstall, then check with %s status\n' \
            "$GSG_NAME" "$SV_ID" "$GSG_NAME" "$SV_CLI"
    fi
    return 0
}

# ^ invariant sv_winner_line CB, for an account without a per-user install; a winner other than the system command is a PROBLEM
sv_winner_line() {
    local cb="$1"
    if sv_winner_cmd && [ "$REPLY" = "$SV_CMD" ]; then
        "$cb" ok command "the system command wins (generation $SV_ID)"
    else
        "$cb" PROBLEM command "MISMATCH (another hook.git-secret-guard.command wins over the system generation $SV_ID; remove it, then check with $SV_CLI status)"
    fi
}

# ^ invariant plain status of an account the system install alone covers; the git listing and the generation's tools decide, as for a per-user install
# ^ order install before git before tools before llm-scan before summary; clients, auto-update and release are per-user sections, none of this account
sv_status_user() {
    local git_ok=0
    GSG_SHARE="$SV_SHARE"
    status_section install
    status_line ok installed "system generation $SV_ID (no per-user install)"
    status_line info "share dir" "$GSG_SHARE"
    status_line info CLI "$SV_CLI"
    status_hook_command
    status_hook_files
    sv_winner_line status_line
    status_section git
    status_git || git_ok=1
    status_git_lines "$git_ok" || status_line PROBLEM git "the git config could not be read; the lines above are incomplete"
    status_tools || status_line PROBLEM tools "a tool setting could not be read; the lines above are incomplete"
    llm_status_lines
    status_summary
    [ "$STATUS_PROBLEMS" -eq 0 ]
}
