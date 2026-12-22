# shellcheck shell=bash

# ^ invariant update --system = design §3.3 steps 0-12; a doubtful case is a recorded skip; exit 0 for current, updated, skipped and off, 1 for failed
# ^ security the update record holds codes only (sys_record_value_ok); git stderr and the child's output go to stdout and stderr, the journal
# ^ coupled lib/install/install_system_update.sh:sys_update_letin reads the update-auth and the lock this file writes (design §3.5)

# ^ invariant pending_seen >= this count of failed runs started with a pending install => the next run skips (pending) without a child
SYS_UPDATE_SEEN_MAX=3
SU_PEND="" SU_SEEN_PREV=0 SU_SEEN=0 SU_AUTH=0 SU_GEN_BEFORE="" SU_WINDOW_PREV=""
# ^ invariant the keys of the update record PR A wrote; window_start (B4) follows them, read by sys_update_record_read
SYS_UPDATE_KEYS=(checked_at result reason from to generation pending_seen)

# ^ invariant sys_update_record_read FILE fills SR; a PR A record without window_start is read with SR[window_start] = ""; rc 1 = REPLY says why
sys_update_record_read() {
    if sys_record_read "$1" "$SYS_UPDATE_MAGIC" "${SYS_UPDATE_KEYS[@]}" window_start; then return 0; fi
    if [ "$REPLY" != "$1 has no window_start" ]; then return 1; fi
    sys_record_read "$1" "$SYS_UPDATE_MAGIC" "${SYS_UPDATE_KEYS[@]}" || return 1
    SR["window_start"]=""
}

# ^ invariant REPLY = the generation id this CLI runs from (GSG_ROOT = SYS_RELEASES/<id>/share, links resolved), "" when it is no generation
sys_update_running_gen() {
    local root rel id
    REPLY=""
    root="$(cd -P -- "$GSG_ROOT" 2>/dev/null && pwd -P)" && rel="$(cd -P -- "$SYS_RELEASES" 2>/dev/null && pwd -P)" || return 0
    id="${root#"$rel"/}"
    if [ "$id" = "$root" ] || [ "${id%/share}" = "$id" ]; then return 0; fi
    id="${id%/share}"
    if sys_gen_id_valid "$id"; then REPLY="$id"; fi
}

# ^ invariant SU_SEEN_PREV = pending_seen of the last outcome; 0 without a usable record => at most SYS_UPDATE_SEEN_MAX more failed runs
# ^ invariant SU_WINDOW_PREV = window_start of the last outcome; "" without a usable record or in a PR A record => this run starts the window
sys_update_seen_read() {
    SU_SEEN_PREV=0 SU_WINDOW_PREV=""
    if [ ! -f "$SYS_VAR/update" ]; then return 0; fi
    if sys_update_record_read "$SYS_VAR/update"; then SU_SEEN_PREV="${SR[pending_seen]}" SU_WINDOW_PREV="${SR[window_start]}"; fi
}

# ^ invariant step 2; the tools of install --system, its git and system config; each refusal is said on stderr
sys_update_tools() {
    # shellcheck disable=SC2034 # read by lib/install/install_system.sh:sys_install_tools_check
    SYS_TOOLS_FROM=""
    install_check_platform && sys_git_select && sys_target_resolve && sys_install_tools_check
}

# ^ invariant step 5 (design §3.3); SU_PEND = none, install or uninstall; rc 1 = the outcome is set
# ^ hazard calling sys_rollback_pending unless state and live keys name the proposed generation => it rolls back instead (the child's job)
sys_update_pending() {
    SU_PEND=none
    if [ ! -e "$SYS_PENDING" ] && [ ! -L "$SYS_PENDING" ]; then return 0; fi
    SU_PEND=install
    if ! sys_pending_load; then
        autoupdate_outcome skipped pending "the pending record cannot be used: $REPLY; run install --system"
        return 1
    fi
    if [ "${SR[op]}" = uninstall ]; then
        SU_PEND=uninstall
        autoupdate_outcome skipped pending "an uninstall --system did not finish; run uninstall --system"
        return 1
    fi
    if [ "${SR[proposed]}" = "$SYS_ST_GENERATION" ] && [ "${SR[command]}" = "$SYS_ST_COMMAND" ] && sys_cfg_values "$SYS_TARGET" &&
        sys_cfg_is "$SYS_ST_COMMAND" pre-commit commit-msg; then
        if ! sys_rollback_pending || [ -e "$SYS_PENDING" ]; then
            autoupdate_outcome failed pending "the pending record of the finished install cannot be removed"
            return 1
        fi
        SU_PEND=none
        return 0
    fi
    if [ "$SU_SEEN_PREV" -ge "$SYS_UPDATE_SEEN_MAX" ]; then
        autoupdate_outcome skipped pending "$SU_SEEN_PREV runs in a row ended failed with an unfinished install; run install --system"
        return 1
    fi
}

# ^ invariant step 6, only without pending; any difference is a skip, never a write (Q4 A); the target is compared by path, git config renames it
sys_update_drift() {
    if [ "$SYS_ST_TARGET" != "$SYS_TARGET" ]; then
        autoupdate_outcome skipped config-drift "the machine state names another system config than the one git reads"
        return 1
    fi
    if ! sys_cfg_values "$SYS_TARGET"; then
        autoupdate_outcome failed tools "the system config cannot be read"
        return 1
    fi
    if ! sys_cfg_is "$SYS_ST_COMMAND" pre-commit commit-msg; then
        autoupdate_outcome skipped config-drift "the managed keys in $SYS_TARGET differ from the machine state; restore them (docs/system-install.md)"
        return 1
    fi
}

# ^ invariant step 11 (design §3.5); rc = the child's exit status; update-auth is written first, SU_AUTH=1 marks it ours
# ^ why a subshell execing timeout, not timeout from the main shell; sys_close_fds there closes the script's fd 255; exec keeps $$ the grandparent
# ^ security env -i and no argument besides install --system; the seam variables pass only under sys_test_mode (root refuses every seam)
sys_update_child() {
    local tree rc=0 v
    local -a seam=()
    if ! tree="$(cd -P -- "$AU_WORK/tree" && pwd -P)" || ! sys_update_digest "$tree"; then
        autoupdate_outcome failed install-failed "the export cannot be digested"
        return 1
    fi
    if ! sys_record_write "$SYS_VAR/update-auth" "$SYS_UPDATE_AUTH_MAGIC" "lock=$SYS_LOCK_ID" "tag=$AU_SIGNED" "commit=$AU_SIGNED_COMMIT" \
        "export=$tree" "digest=$REPLY"; then
        autoupdate_outcome failed install-failed "the authorization of the child cannot be written"
        return 1
    fi
    SU_AUTH=1
    if sys_test_mode; then
        # ^ coupled lib/install/install_system_start.sh:SYS_ENV_SEAM; the coverage pair left out => BASH_ENV never runs a file in the child
        for v in $SYS_ENV_SEAM; do
            if [ "$v" != BASH_ENV ] && [ "$v" != GSG_TRACE_FILE ] && [ -n "${!v+x}" ]; then seam+=("$v=${!v}"); fi
        done
    fi
    # ^ security the value bin/git-secret-guard took from cygpath at the clean start, never the caller's
    if sys_is_windows; then seam+=("SYSTEMROOT=$SYSTEMROOT"); fi
    printf '%s: update --system: installing %s from the checked tag (the child install takes the lock over)\n' "$GSG_NAME" "$AU_SIGNED"
    (cd / && sys_close_fds && exec "$TIMEOUT_BIN" -k "$GSG_UPDATE_INSTALL_KILL_SECONDS" "$GSG_UPDATE_INSTALL_SECONDS" "$SYS_EXEC_ENV" -i "${seam[@]}" \
        "$SYS_BASH" --norc --noprofile "$tree/bin/$GSG_NAME" install --system) </dev/null || rc=$?
    if autoupdate_rc_timed_out "$rc" && [ -z "$AU_TIMED_OUT" ]; then AU_TIMED_OUT="install --system timed out after $GSG_UPDATE_INSTALL_SECONDS s"; fi
    return "$rc"
}

# ^ invariant sys_update_verify RC; design §3.6; updated only with every condition, else failed install-failed naming the first failed condition
sys_update_verify() {
    local gen why="" pend=""
    if ! sys_state_load; then autoupdate_outcome failed install-failed "the machine state cannot be read after the install"; return 1; fi
    gen="$SYS_ST_GENERATION"
    if [ -e "$SYS_PENDING" ] || [ -L "$SYS_PENDING" ]; then pend="; an unfinished install is pending, the next run rolls it back"; fi
    if [ "$1" -ne 0 ]; then
        why="install --system exited with status $1"
    elif [ "$gen" = "$SU_GEN_BEFORE" ] || [ "$SYS_ST_VERSION" != "$AU_TO" ] || [ -n "$pend" ]; then
        why="the machine state does not name a new generation of $AU_TO"
    elif ! GSG_STATE_DIR="$SYS_GENRECS/$gen" release_record_read || [ "$RR_VERDICT" != verified ] || [ "$RR_BY" != update ] || [ "$RR_TAG" != "v$AU_TO" ]; then
        why="the release record of generation $gen does not say verified at update for v$AU_TO"
    elif ! sys_cfg_values "$SYS_TARGET" || [ "${#SYS_LIVE_CMD[@]}" -ne 1 ] || ! sys_cmd_generation "${SYS_LIVE_CMD[0]}" || [ "$REPLY" != "$gen" ]; then
        why="the system config does not name generation $gen"
    fi
    if [ -n "$why" ]; then
        autoupdate_outcome failed install-failed "$why$pend"
        return 1
    fi
    autoupdate_outcome updated
}

# ^ invariant sys_update_reclaim RC; the lock back first (OQ5, R2-1); a lost lock = failed, the outcome the only write, the holder's lock untouched
# ^ invariant a lock still naming this run (the child left before its handover) is kept => sys_lock_take is not re-entrant (review F3)
sys_update_reclaim() {
    local held=""
    held="$("$SYS_LOCK_READLINK" -- "$SYS_LOCK" 2>/dev/null)" || held=""
    if [ -n "$SYS_LOCK_ID" ] && [ "$held" = "$SYS_LOCK_ID" ]; then
        sys_update_verify "$1"
        return
    fi
    if ! sys_lock_take 1; then
        SU_AUTH=0
        autoupdate_outcome failed install-failed "another command took the lock after the child install; nothing but this outcome was written"
        return 1
    fi
    sys_update_verify "$1"
}

# ^ invariant SU_SEEN = 0 after a run without pending or an update, +1 after a failed run started with one, kept by a skip (review F6)
sys_update_seen() {
    SU_SEEN="$SU_SEEN_PREV"
    case "$SU_PEND" in
        none) SU_SEEN=0 ;;
        install)
            if [ "$AU_RESULT" = failed ]; then
                SU_SEEN=$((SU_SEEN_PREV + 1))
            elif [ "$AU_RESULT" = updated ]; then
                SU_SEEN=0
            fi
            ;;
    esac
}

# ^ security update-auth removed only with the lock naming this run => a later holder's authorization is never touched
sys_update_auth_drop() {
    local held=""
    if [ "$SU_AUTH" -ne 1 ]; then return 0; fi
    SU_AUTH=0
    held="$("$SYS_LOCK_READLINK" -- "$SYS_LOCK" 2>/dev/null)" || held=""
    if [ -z "$SYS_LOCK_ID" ] || [ "$held" != "$SYS_LOCK_ID" ]; then return 0; fi
    rm -f -- "$SYS_VAR/update-auth"
}

# ^ invariant the EXIT trap; after a signal it removes what the run made under the lock; a finished run finds nothing left
sys_update_exit() {
    local rc=$? bad=0
    sys_update_auth_drop || bad=1
    autoupdate_work_remove
    sys_lock_release || bad=1
    if [ "$rc" -eq 0 ] && [ "$bad" -eq 1 ]; then exit 1; fi
}

# ^ order step 12; auth and work dir removed before the record; the line (stderr for failed) after it; the lock released last
# ^ invariant rc 0 for current, updated and skipped, 1 for failed and for a record or lock problem
sys_update_finish() {
    local rc=0 text reason=install-failed now ws
    if [ -n "$AU_TIMED_OUT" ]; then
        if [ "$AU_RESULT" = failed ] && [ -n "$AU_REASON" ]; then reason="$AU_REASON"; fi
        autoupdate_outcome failed "$reason" "$AU_TIMED_OUT"
    fi
    if [ -z "$AU_RESULT" ]; then autoupdate_outcome failed install-failed "the cycle ended without an outcome"; fi
    sys_update_seen
    sys_update_auth_drop || rc=1
    autoupdate_work_remove
    if [ -z "$SYS_ST_GENERATION" ]; then sys_state_load 2>/dev/null || :; fi
    now="$(date -u +%Y-%m-%dT%H:%M:%SZ)" ws="$SU_WINDOW_PREV"
    # ^ why one key, not a last-success time plus an enrolment time; window_start = last current or updated run, else the first recorded run
    if [ "$AU_RESULT" = current ] || [ "$AU_RESULT" = updated ] || [ -z "$ws" ]; then ws="$now"; fi
    if ! sys_record_write "$SYS_VAR/update" "$SYS_UPDATE_MAGIC" "checked_at=$now" "result=$AU_RESULT" "reason=$AU_REASON" \
        "from=$AU_FROM" "to=$AU_TO" "generation=$SYS_ST_GENERATION" "pending_seen=$SU_SEEN" "window_start=$ws"; then
        rc=1
    fi
    case "$AU_RESULT" in
        updated) text="updated $AU_FROM -> $AU_TO (generation $SYS_ST_GENERATION)" ;;
        current) text="current, $AU_FROM is installed (generation $SYS_ST_GENERATION)" ;;
        *) text="$AU_RESULT${AU_REASON:+ ($AU_REASON)}${AU_DETAIL:+: $AU_DETAIL}" ;;
    esac
    if [ "$AU_RESULT" = failed ]; then
        ui_prefix 2 PROBLEM
        printf '%s%s: update --system: %s\n' "$REPLY" "$GSG_NAME" "$text" >&2
        rc=1
    else
        if [ "$AU_RESULT" = skipped ]; then ui_prefix 1 info; else ui_prefix 1 ok; fi
        printf '%s%s: update --system: %s\n' "$REPLY" "$GSG_NAME" "$text"
    fi
    sys_lock_release || rc=1
    return "$rc"
}

# ^ order steps 4 to 11, after sys_lock_take; rc 1 = a step stopped with its outcome set; sys_update_finish reads AU_RESULT
sys_update_cycle() {
    local rc=0 share
    if ! sys_state_load; then autoupdate_outcome failed tools "the machine state cannot be read"; return 1; fi
    SU_GEN_BEFORE="$SYS_ST_GENERATION" AU_FROM="$SYS_ST_VERSION"
    sys_update_running_gen
    if [ "$SYS_ST_EXISTS" -ne 1 ] || [ "$REPLY" != "$SYS_ST_GENERATION" ]; then
        autoupdate_outcome skipped generation-changed "this CLI is not the active generation ${SYS_ST_GENERATION:-(none)}; the next run starts from it"
        return 1
    fi
    sys_update_pending || return 1
    if [ "$SU_PEND" = none ]; then sys_update_drift || return 1; fi
    if ! sys_checkout_trusted "$SYS_AU_CHECKOUT" "$SYS_AU_ORIGIN" "$SYS_AU_IDENTITY"; then
        autoupdate_outcome skipped untrusted-checkout "$REPLY"
        return 1
    fi
    share="$SYS_RELEASES/$SYS_ST_GENERATION/share"
    if ! sys_path_protected "$share/settings" file; then
        autoupdate_outcome failed tools "the settings of generation $SYS_ST_GENERATION are not protected: $REPLY"
        return 1
    fi
    # shellcheck disable=SC2034 # read by lib/autoupdate/autoupdate.sh:autoupdate_prepare and autoupdate_needs_install
    GSG_SHARE="$share" ST_VERSION="$SYS_ST_VERSION" AU_ROLE=owner
    autoupdate_prepare "$SYS_AU_CHECKOUT" || return 1
    if ! sys_checkout_git "$SYS_AU_CHECKOUT"; then autoupdate_outcome failed tools "the isolated git cannot be set up"; return 1; fi
    autoupdate_owner_advance || rc=1
    if [ -z "$AU_TIMED_OUT" ] && ! sys_checkout_repack "$SYS_AU_CHECKOUT"; then autoupdate_outcome failed tools "git repack of the checkout failed"; return 1; fi
    if [ "$rc" -eq 0 ]; then autoupdate_install_ready || rc=$?; fi
    if [ "$AU_RESULT" = current ] && [ "$SU_PEND" = install ]; then
        autoupdate_outcome skipped pending "an unfinished install is pending and no newer release is offered; run install --system"
    fi
    if [ "$rc" -ne 0 ]; then return 1; fi
    rc=0
    sys_update_child || rc=$?
    sys_update_reclaim "$rc"
}

# ^ invariant the entry of update --system; without the autoupdate record it prints one line, takes no lock and writes nothing (design §3.3 step 1)
system_update_run() {
    umask 022
    AU_RESULT="" AU_REASON="" AU_DETAIL="" AU_FROM="" AU_TO="" AU_WORK="" AU_TIMED_OUT="" AU_SIGNED="" AU_SIGNED_COMMIT=""
    SU_PEND="" SU_AUTH=0 SYS_ST_GENERATION=""
    sys_paths_init || return 1
    if [ ! -e "$SYS_VAR/autoupdate" ] && [ ! -L "$SYS_VAR/autoupdate" ]; then
        ui_prefix 1 ok
        printf '%s%s: auto-update is off (install --system --auto-update turns it on)\n' "$REPLY" "$GSG_NAME"
        return 0
    fi
    # ^ invariant on macOS and Windows a run whose stdout and stderr are both update.log (the LaunchDaemon, the task) stamps it; Linux logs to the journal
    # ^ see autoupdate_logged_child; macOS rotates the log before the run, the wrapper of the Windows task after it
    if sys_is_darwin || sys_is_windows; then
        # shellcheck disable=SC2034 # read by lib/autoupdate/autoupdate.sh:autoupdate_log_target and autoupdate_log_rotate
        GSG_UPDATE_LOG="$SYS_VAR/update.log"
        if autoupdate_log_target; then
            if sys_is_windows; then sys_wt_update_logged; else sys_ld_update_logged; fi
            return
        fi
    fi
    local state="$SYS_VAR"
    # ^ coupled lib/autoupdate/autoupdate.sh:autoupdate_work_remove takes only a path starting with / => C:/ would leave every work folder behind
    if sys_is_windows && ! state="$(/usr/bin/cygpath -u -- "$SYS_VAR")"; then sys_say "cygpath cannot name $SYS_VAR"; return 1; fi
    # shellcheck disable=SC2034 # read by lib/autoupdate/autoupdate.sh and lib/install/install_release_key.sh
    GSG_STATE_DIR="$state"
    trap sys_update_exit EXIT
    sys_update_seen_read
    if ! sys_autoupdate_load; then
        autoupdate_outcome failed tools "the auto-update record $SYS_VAR/autoupdate cannot be used: $REPLY"
    elif ! sys_update_tools || ! sys_signal_traps; then
        autoupdate_outcome failed tools "a tool of install --system is missing or not protected (said above)"
    elif ! sys_lock_take 1; then
        autoupdate_outcome skipped locked "another lifecycle command holds $SYS_LOCK"
    else
        sys_stage_prune || :
        sys_update_cycle || :
    fi
    sys_update_finish
}
