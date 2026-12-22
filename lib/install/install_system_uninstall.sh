# shellcheck shell=bash

# ^ invariant every program uninstall --system runs by name; each is the first in the trusted folders and protected (sys_find_tool)
SYS_UNINSTALL_TOOLS=(readlink sleep rm rmdir stat mv ln mktemp chmod)

# ^ invariant the EXIT trap of uninstall --system; the lock is always released, a failed release turns status 0 into 1
sys_uninstall_exit() {
    local rc=$? bad=0
    sys_lock_release || bad=1
    if [ "$rc" -eq 0 ] && [ "$bad" -eq 1 ]; then exit 1; fi
}

# ^ invariant SYS_LOCK_READLINK and SYS_LOCK_SLEEP come from the protected trusted folders; rc 1 = each missing one named
sys_uninstall_tools_check() {
    local t bad=0
    for t in "${SYS_UNINSTALL_TOOLS[@]}"; do
        if ! sys_find_tool "$t"; then sys_say "$t was not found as a protected program in ${SYS_TRUSTED_DIRS[*]}"; bad=1; continue; fi
        # shellcheck disable=SC2034 # read by lib/install/install_system_lock.sh:sys_lock_take and sys_lock_release
        case "$t" in
            readlink) SYS_LOCK_READLINK="$REPLY" ;;
            sleep) SYS_LOCK_SLEEP="$REPLY" ;;
        esac
    done
    return "$bad"
}

# ^ invariant rc 0 = SYS_RELEASES holds an entry (a generation of ours or a foreign one)
sys_releases_used() { [ -d "$SYS_RELEASES" ] && sys_glob_names "$SYS_RELEASES" && [ "${#SYS_NAMES[@]}" -gt 0 ]; }

# ^ invariant loads the pending uninstall of SR into SYS_PEND_*; the command removed is the one the record names
sys_uninstall_resume() {
    # shellcheck disable=SC2034 # read by lib/install/install_system_lock.sh:sys_pending_save
    SYS_PEND_OP=uninstall SYS_PEND_EXISTED="${SR[target_existed]}" SYS_PEND_IDENTITY="${SR[target_identity]}" SYS_PEND_PREVIOUS="${SR[previous]}" \
        SYS_PEND_PROPOSED="" SYS_PEND_COMMAND="${SR[command]}" SYS_PEND_PREVIOUS_COMMAND="" SYS_PEND_PHASES="${SR[phases]}"
}

# ^ invariant starts a pending uninstall from the state; live keys other than exactly the state's = foreign drift, refused with nothing removed
sys_uninstall_plan() {
    local existed=yes
    if [ "$SYS_ST_TARGET" != "$SYS_TARGET" ]; then
        sys_say "the machine state names the system config $SYS_ST_TARGET, the selected git reads $SYS_TARGET; nothing changed"
        return 1
    fi
    sys_cfg_values "$SYS_TARGET" || return 1
    if ! sys_cfg_is "$SYS_ST_COMMAND" pre-commit commit-msg; then
        sys_say "the managed keys in $SYS_TARGET differ from the machine state (a command or an event changed by hand); nothing changed"
        return 1
    fi
    if [ "$SYS_ST_CREATED" = yes ]; then existed=no; fi
    # shellcheck disable=SC2034 # read by lib/install/install_system_lock.sh:sys_pending_save
    SYS_PEND_OP=uninstall SYS_PEND_EXISTED="$existed" SYS_PEND_IDENTITY="$SYS_ST_IDENTITY" SYS_PEND_PREVIOUS="$SYS_ST_GENERATION" \
        SYS_PEND_PROPOSED="" SYS_PEND_COMMAND="$SYS_ST_COMMAND" SYS_PEND_PREVIOUS_COMMAND="" SYS_PEND_PHASES=""
    sys_cfg_owner_plan || return 1
    sys_pending_phase planned
}

# ^ invariant one git config call per key, a phase recorded after each; a resumed run skips what is gone already
# ^ security only the command the record names and its two events go; any other live value = foreign drift, nothing more is removed
sys_uninstall_keys() {
    local ours="$SYS_PEND_COMMAND" step phase
    for step in undo-commit-msg undo-pre-commit undo-command; do
        sys_cfg_values "$SYS_TARGET" || return 1
        case "$step" in
            undo-commit-msg) phase=commit-msg-gone && sys_cfg_is "$ours" pre-commit commit-msg ;;
            undo-pre-commit) phase=pre-commit-gone && sys_cfg_is "$ours" pre-commit ;;
            undo-command) phase=command-gone && sys_cfg_is "$ours" ;;
        esac || {
            if sys_cfg_is "" || sys_cfg_is "$ours" || sys_cfg_is "$ours" pre-commit; then continue; fi
            sys_say "the managed keys in $SYS_TARGET are not the ones this uninstall removes (changed by hand); kept the pending record"
            return 1
        }
        sys_cfg_step "$SYS_TARGET" "$step" "$ours" "" || return 1
        if [ -e "$SYS_TARGET" ]; then
            sys_target_identity "$SYS_TARGET" || { sys_say "cannot read the identity of $SYS_TARGET; kept the pending record"; return 1; }
            SYS_PEND_IDENTITY="$REPLY"
        fi
        sys_pending_phase "$phase" || return 1
    done
}

# ^ invariant a created target goes only when empty and still the same inode; one holding other settings is kept, said
sys_uninstall_created() {
    if [ "$SYS_PEND_EXISTED" = no ] && [ -e "$SYS_TARGET" ]; then
        sys_target_identity "$SYS_TARGET" || { sys_say "cannot read the identity of $SYS_TARGET; kept the pending record"; return 1; }
        if [ -s "$SYS_TARGET" ] || [ "$REPLY" != "$SYS_PEND_IDENTITY" ]; then
            printf '%s: kept %s: it holds other settings now\n' "$GSG_NAME" "$SYS_TARGET"
        else
            sys_cfg_delete_created "$SYS_TARGET" "$SYS_PEND_IDENTITY" || return 1
        fi
    fi
    sys_pending_phase config-deleted
}

# ^ invariant removes our generations and their records (valid ids, .<id>.build), the key records, the state and the daemon logs; a foreign entry stays
sys_uninstall_files() {
    local name id dir f
    for dir in "$SYS_RELEASES" "$SYS_GENRECS"; do
        if [ ! -d "$dir" ]; then continue; fi
        sys_glob_names "$dir" || return 1
        for name in "${SYS_NAMES[@]}"; do
            id="$name"
            if [[ $name == .*.build ]]; then id="${name#.}" id="${id%.build}"; fi
            sys_gen_id_valid "$id" || continue
            sys_gen_drop "$dir" "$name" || { sys_say "cannot remove $dir/$name; kept the pending record"; return 1; }
            if [ "$dir" = "$SYS_RELEASES" ] && [ "$id" = "$name" ]; then printf '%s: removed generation %s\n' "$GSG_NAME" "$id"; fi
        done
    done
    IRK_RECORD_TMP="" GSG_STATE_DIR="$SYS_VAR" install_release_key_tidy || { sys_say "cannot remove a staged key record in $SYS_VAR; kept the pending record"; return 1; }
    # ^ order the autoupdate record after the job removal => an interrupted run still knows the job and the checkout it removes
    rm -f -- "$SYS_VAR/allowed_signers" "$SYS_VAR/accounts" "$SYS_STATE" "$SYS_VAR/update" "$SYS_VAR/update-auth" "$SYS_VAR/autoupdate" ||
        { sys_say "cannot remove the records in $SYS_VAR; kept the pending record"; return 1; }
    # ^ invariant the LaunchDaemon's log and its rotation are ours (sysupdate_launchd.sh, #189 D8); only a regular file goes, a link stays with the folder
    for f in "$SYS_VAR/update.log" "$SYS_VAR/update.log.1"; do
        if [ -f "$f" ] && [ ! -L "$f" ]; then rm -f -- "$f" || { sys_say "cannot remove $f; kept the pending record"; return 1; }; fi
    done
}

# ^ invariant removes each empty machine folder, deepest first; a folder holding files uninstall does not remove is kept and named, the uninstall still complete
sys_uninstall_dirs() {
    local d
    for d in "$SYS_RELEASES" "$SYS_OPT" "$SYS_GENRECS" "$SYS_HOME" "$SYS_VAR"; do
        if [ ! -d "$d" ]; then continue; fi
        if ! rmdir -- "$d" 2>/dev/null; then printf '%s: kept %s: it holds files uninstall --system does not remove\n' "$GSG_NAME" "$d"; fi
    done
}

# ^ invariant without the private state folder there is no lock to take; rc 0 = nothing to do, rc 1 = refused, rc 2 = the folder exists, go on
sys_uninstall_precheck() {
    if [ -d "$SYS_VAR" ]; then return 2; fi
    sys_cfg_values "$SYS_TARGET" || return 1
    if sys_cfg_is "" && ! sys_releases_used; then printf '%s: nothing to do: no system install found\n' "$GSG_NAME"; return 0; fi
    sys_say "found hook.git-secret-guard keys in $SYS_TARGET or entries in $SYS_RELEASES but no machine state in $SYS_VAR; ownership is never guessed; nothing changed"
    return 1
}

# ^ invariant under the lock with no state and no pending; foreign keys refuse; generations of ours left by a rollback go, else nothing to do
sys_uninstall_orphans() {
    sys_cfg_values "$SYS_TARGET" || return 1
    if ! sys_cfg_is ""; then
        sys_say "$SYS_TARGET holds hook.git-secret-guard keys that no system install recorded; ownership is never guessed; nothing changed"
        return 1
    fi
    if sys_releases_used; then sys_uninstall_files || return 1; else printf '%s: nothing to do: no system install found\n' "$GSG_NAME"; fi
    # ^ security a rolled-back first install leaves its Homebrew owner record => the next install would trust the owner without the flag (#189 D6)
    if [ -e "$SYS_VAR/brew-owner" ] || [ -L "$SYS_VAR/brew-owner" ]; then
        rm -f -- "$SYS_VAR/brew-owner" || { sys_say "cannot remove $SYS_VAR/brew-owner"; return 1; }
        printf '%s: removed the Homebrew owner record %s\n' "$GSG_NAME" "$SYS_VAR/brew-owner"
    fi
    sys_lock_release || return 1
    sys_uninstall_dirs
}

# ^ order takeover guard and refusable checks before the lock; keys before files, the state before pending, pending last (design §4.9)
# ^ invariant a refusal before the first key leaves every key and file; an interrupted run keeps pending and the next uninstall finishes it
system_uninstall_run() {
    local keep="$1" rc=0
    umask 022
    install_check_platform || return 1
    # ^ security the seam moves the takeover's system paths under the test root; root never has the seam (sys_test_mode)
    # shellcheck disable=SC2034 # read by lib/gitup/gitup.sh:gitup_paths and lib/install/install.sh:install_os_family
    if sys_test_mode; then GSG_GITUP_ROOT="$GSG_SYSTEM_TEST_ROOT" GSG_OS_RELEASE="$GSG_SYSTEM_TEST_ROOT/etc/os-release"; fi
    # ^ order the machine folders are judged before the takeover guard reads its record below SYS_VAR (review C-N1)
    sys_machine_dirs_check || return 1
    gitup_takeover_guard "$keep" || return 1
    sys_git_select || return 1
    sys_target_resolve || return 1
    sys_uninstall_tools_check || return 1
    sys_uninstall_precheck || rc=$?
    if [ "$rc" -ne 2 ]; then return "$rc"; fi
    if ! sys_autoupdate_load; then sys_say "the auto-update record $SYS_VAR/autoupdate cannot be used: $REPLY; nothing changed"; return 1; fi
    # ^ order design §7; every job check before the timer stops, the timer stopped before the lock => a refusal changes nothing
    if [ "$SYS_AU_ENROLLED" -eq 1 ]; then sys_job_probe remove || return 1; fi
    sys_signal_traps || return 1
    trap sys_uninstall_exit EXIT
    if [ "$SYS_AU_ENROLLED" -eq 1 ]; then sys_job_pause || return 1; fi
    sys_lock_take || { sys_job_lock_note "uninstall --system"; return 1; }
    sys_stage_prune || return 1
    # shellcheck disable=SC2034 # read by lib/install/install_release_key.sh:install_release_key_tidy in sys_rollback_pending
    GSG_STATE_DIR="$SYS_VAR"
    if [ -e "$SYS_PENDING" ] || [ -L "$SYS_PENDING" ]; then
        sys_pending_load || { sys_say "the pending record cannot be used: $REPLY; nothing changed"; return 1; }
        if [ "${SR[op]}" = install ]; then sys_rollback_pending || return 1; fi
    fi
    sys_state_load || return 1
    if [ -e "$SYS_PENDING" ]; then
        # ^ hazard sys_state_load refills SR with the state => the pending record is read again here
        sys_pending_load || { sys_say "the pending record cannot be used: $REPLY; nothing changed"; return 1; }
        if [ "${SR[target]}" != "$SYS_TARGET" ]; then sys_say "the pending record names the system config ${SR[target]}, the selected git reads $SYS_TARGET"; return 1; fi
        printf '%s: finishing the pending uninstall\n' "$GSG_NAME"
        sys_uninstall_resume
    elif [ "$SYS_ST_EXISTS" -eq 1 ]; then
        printf '%s: note: %s doctor --system lists the accounts it covered; after this uninstall none of them is scanned by it\n' \
            "$GSG_NAME" "$SYS_RELEASES/$SYS_ST_GENERATION/share/bin/$GSG_NAME"
        sys_uninstall_plan || return 1
    else
        sys_uninstall_orphans
        return
    fi
    if [ "$SYS_AU_ENROLLED" -eq 1 ] && ! sys_job_remove 1; then sys_say "$REPLY; kept the pending record"; return 1; fi
    sys_uninstall_keys && sys_uninstall_created && sys_uninstall_files || return 1
    rm -f -- "$SYS_PENDING" || { sys_say "cannot remove $SYS_PENDING"; return 1; }
    # ^ order the Homebrew owner record after the pending record => a stopped uninstall still passes the macOS stage 1 without the flag (#189)
    rm -f -- "$SYS_VAR/brew-owner" || { sys_say "cannot remove $SYS_VAR/brew-owner"; return 1; }
    sys_lock_release || return 1
    printf '%s: removed the system install from %s\n' "$GSG_NAME" "$SYS_TARGET"
    sys_uninstall_dirs
}
