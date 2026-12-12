# shellcheck shell=bash disable=SC2153

uninstall_say() {
    printf '%s: %s\n' "$GSG_NAME" "$1"
    GSG_UNINSTALL_ACTIONS=$((GSG_UNINSTALL_ACTIONS + 1))
}

uninstall_hook_section() {
    local rc
    hp_records config --global -z --get-regexp '^hook\.git-secret-guard\.'
    rc=$?
    if [ "$rc" -eq 1 ]; then return 0; fi
    if [ "$rc" -ne 0 ]; then
        hp_report_failure "git config" "$rc"
        return 1
    fi
    "$GSG_GIT" config --global --remove-section hook.git-secret-guard || {
        printf '%s: the hook.git-secret-guard section could not be removed from the global git config; run uninstall again\n' "$GSG_NAME" >&2
        return 1
    }
    uninstall_say "removed the hook.git-secret-guard section from the global git config"
}

# ^ invariant core.hooksPath is restored over an unset value only; a different current value is the user's newer choice and stays
uninstall_restore_hooks_path() {
    if [ "$ST_EXISTS" -ne 1 ] || [ "$ST_PREV_SET" != yes ]; then return 0; fi
    lifecycle_read_hooks_path || return 1
    if [ "${#GSG_HP_FOREIGN_FILE[@]}" -gt 0 ]; then
        printf '%s: core.hooksPath is set to [%s] in %s, not the recorded [%s]; left as it is\n' \
            "$GSG_NAME" "${GSG_HP_FOREIGN_VALUE[0]}" "${GSG_HP_FOREIGN_FILE[0]}" "$ST_PREV" >&2
        return 0
    fi
    if [ "${#GSG_HP_OWN[@]}" -gt 0 ]; then
        if [ "${#GSG_HP_OWN[@]}" -ne 1 ] || [ "${GSG_HP_OWN[0]}" != "$ST_PREV" ]; then
            printf '%s: core.hooksPath is now [%s], not the recorded [%s]; left as it is\n' "$GSG_NAME" "${GSG_HP_OWN[*]}" "$ST_PREV" >&2
        fi
        return 0
    fi
    "$GSG_GIT" config --global core.hooksPath "$ST_PREV" || {
        printf '%s: core.hooksPath not restored (git could not set it to [%s]); the hook config is left in place so commits stay scanned; fix the cause and run uninstall again\n' \
            "$GSG_NAME" "$ST_PREV" >&2
        return 1
    }
    uninstall_say "restored the previous core.hooksPath [$ST_PREV]"
}

# ^ security removes only a symlink whose text is our timer unit path and no longer resolves => links to anything else, live links and files stay
# ^ external systemctl --user enable links timers.target.wants/<timer> to the unit file; with the file gone disable is skipped and the link stays
uninstall_dangling_link() {
    local link="$GSG_UNIT_DIR/timers.target.wants/$1"
    if [ ! -L "$link" ] || [ -e "$link" ]; then return 0; fi
    if [ "$(readlink -- "$link")" != "$GSG_UNIT_DIR/$1" ]; then return 0; fi
    rm -f -- "$link" || return 1
    uninstall_say "removed the dangling enable link $link"
}

# ^ order uninstall_timer before uninstall_share_dir => the settings naming systemctl still exist; a failure keeps units, share dir and state for a rerun
# ^ order the update pair goes first => the updater is stopped before anything else of the install is removed
uninstall_timer() {
    if tools_is_windows; then
        schtasks_uninstall
        return
    fi
    uninstall_units update "$ST_AUTO_UPDATE" || return 1
    uninstall_units doctor "$ST_TIMER"
}

# ^ invariant $1 = doctor or update (timer_unit_set), $2 = yes when the state records the pair; anything else leaves the pair alone
# ^ security only units carrying the pair's marker are disabled or removed; systemctl comes from the settings file, never from PATH
uninstall_units() {
    local unit msg bin rc timer_mine=0 service_mine=0
    local -a mine=()
    if [ "$ST_EXISTS" -ne 1 ] || [ "$2" != yes ]; then return 0; fi
    timer_unit_set "$1" || return 1
    uninstall_dangling_link "$TU_TIMER" || return 1
    for unit in "$GSG_UNIT_DIR/$TU_TIMER" "$GSG_UNIT_DIR/$TU_SERVICE"; do
        if [ ! -e "$unit" ] && [ ! -L "$unit" ]; then continue; fi
        if timer_unit_is_ours "$unit" "$TU_MARKER"; then
            mine+=("$unit")
            if [ "${unit##*/}" = "$TU_TIMER" ]; then timer_mine=1; fi
            if [ "${unit##*/}" = "$TU_SERVICE" ]; then service_mine=1; fi
        else
            printf '%s: %s was not written by git-secret-guard; left in place\n' "$GSG_NAME" "$unit" >&2
        fi
    done
    if [ "${#mine[@]}" -eq 0 ]; then return 0; fi
    if ! load_settings "$GSG_SHARE/settings" || msg="$(tool_unusable systemctl "${SYSTEMCTL_BIN:-}")"; then
        printf '%s: %s; the units, the share dir and the state are kept; run systemctl --user disable --now %s yourself, delete the unit files in %s and run uninstall again\n' \
            "$GSG_NAME" "${msg:-cannot read the settings}" "$TU_TIMER" "$GSG_UNIT_DIR" >&2
        return 1
    fi
    bin="$SYSTEMCTL_BIN"
    if [ "$timer_mine" -eq 1 ]; then
        "$bin" --user disable --now "$TU_TIMER"
        rc=$?
        if [ "$rc" -ne 0 ]; then
            printf '%s: could not disable %s (systemctl exit %s); the units, the share dir and the state are kept; fix the cause and run uninstall again\n' \
                "$GSG_NAME" "$TU_TIMER" "$rc" >&2
            return 1
        fi
        # ^ hazard disable --now leaves a run the timer just started => it writes skipped/locked after uninstall_state (VM platform E2E step 9)
        # ^ invariant stop waits for the started run; test:test_uninstall_stops_a_service_run_the_timer_just_started
        if [ "$service_mine" -eq 1 ]; then
            "$bin" --user stop "$TU_SERVICE"
            rc=$?
            if [ "$rc" -ne 0 ]; then
                printf '%s: could not stop %s (systemctl exit %s); the units, the share dir and the state are kept; fix the cause and run uninstall again\n' \
                    "$GSG_NAME" "$TU_SERVICE" "$rc" >&2
                return 1
            fi
        fi
    fi
    rm -f -- "${mine[@]}" || return 1
    "$bin" --user daemon-reload
    rc=$?
    if [ "$rc" -ne 0 ]; then
        printf '%s: removed the unit files but systemctl --user daemon-reload failed (exit %s); run it yourself, then run uninstall again\n' "$GSG_NAME" "$rc" >&2
        return 1
    fi
    if [ "$timer_mine" -eq 1 ]; then
        uninstall_say "disabled and removed the $TU_LONG (${mine[*]})"
    else
        uninstall_say "removed the $TU_LONG unit file(s) (${mine[*]}); there was no $TU_TIMER of ours to disable, so nothing was disabled"
    fi
}

# ^ order uninstall_agent before uninstall_share_dir => the settings naming launchctl still exist; a failure keeps plist, share dir and state for a rerun
# ^ security only a plist carrying the marker is unloaded or removed; launchctl comes from the settings file, never from PATH
# ^ invariant $1 = doctor or update (launchd_job_set), $2 = yes when the state records the job; any other value leaves the agent alone
uninstall_agent() {
    local msg uid target rc present=1 unloaded=0 usable=1 kept="the plist, the share dir and the state"
    if [ "$ST_EXISTS" -ne 1 ] || [ "$2" != yes ]; then return 0; fi
    launchd_job_set "$1" || return 1
    if [ ! -e "$LJ_PLIST" ] && [ ! -L "$LJ_PLIST" ]; then
        present=0
        kept="the share dir and the state"
    elif ! launchd_plist_is_ours "$LJ_PLIST" "$LJ_MARKER"; then
        printf '%s: %s was not written by git-secret-guard; left in place\n' "$GSG_NAME" "$LJ_PLIST" >&2
        return 0
    fi
    uid="$(id -u)" || {
        printf '%s: cannot read the user id (id -u failed); %s are kept\n' "$GSG_NAME" "$kept" >&2
        return 1
    }
    target="gui/$uid/$LJ_LABEL"
    if ! load_settings "$GSG_SHARE/settings" || msg="$(tool_unusable launchctl "${LAUNCHCTL_BIN:-}")"; then
        # ^ why go on without a plist, not keep everything; nothing is left to remove and the loaded check cannot run; a rerun would stop the same way
        if [ "$present" -eq 1 ]; then
            printf '%s: %s; %s are kept; run launchctl bootout %s yourself, delete %s and run uninstall again\n' \
                "$GSG_NAME" "${msg:-cannot read the settings}" "$kept" "$target" "$LJ_PLIST" >&2
            return 1
        fi
        printf '%s: %s; cannot check whether %s is still loaded; run launchctl bootout %s yourself if it is\n' \
            "$GSG_NAME" "${msg:-cannot read the settings}" "$LJ_LABEL" "$target" >&2
        usable=0
    fi
    # ^ why print before bootout, not bootout alone; bootout of an agent the user already unloaded fails, and uninstall would never finish
    if [ "$usable" -eq 1 ] && "$LAUNCHCTL_BIN" print "$target" >/dev/null 2>&1; then
        "$LAUNCHCTL_BIN" bootout "$target"
        rc=$?
        if [ "$rc" -ne 0 ]; then
            printf '%s: could not unload %s (launchctl exit %s); %s are kept; run launchctl bootout %s yourself or fix the cause, then run uninstall again\n' \
                "$GSG_NAME" "$LJ_LABEL" "$rc" "$kept" "$target" >&2
            return 1
        fi
        unloaded=1
    fi
    if [ "$present" -eq 1 ]; then rm -f -- "$LJ_PLIST" || return 1; fi
    # ^ invariant the 00 outcome (no plist, not loaded) says nothing; uninstall_say would count an action and hide the final "nothing to do" line
    case "$present$unloaded" in
        11) uninstall_say "unloaded and removed the $LJ_LONG ($LJ_PLIST)" ;;
        10) uninstall_say "removed the $LJ_LONG plist $LJ_PLIST (the agent was not loaded)" ;;
        01) uninstall_say "unloaded the $LJ_LONG $LJ_LABEL (its plist $LJ_PLIST was already gone)" ;;
    esac
    if [ -f "$LJ_LOG" ] && [ ! -L "$LJ_LOG" ]; then
        rm -f -- "$LJ_LOG" || return 1
        uninstall_say "removed the $LJ_LONG log $LJ_LOG"
    fi
    # ^ coupled lib/autoupdate/autoupdate.sh (autoupdate_log_rotate) keeps one previous log of the update job as update.log.1; the doctor agent has none
    if [ "$1" = update ] && [ -f "$LJ_LOG.1" ] && [ ! -L "$LJ_LOG.1" ]; then
        rm -f -- "$LJ_LOG.1" || return 1
        uninstall_say "removed the $LJ_LONG log $LJ_LOG.1"
    fi
}

# ^ order the update agent goes first => the updater is stopped before anything else of the install is removed, as with the systemd pair
uninstall_agents() {
    uninstall_agent update "$ST_AUTO_UPDATE" || return 1
    uninstall_agent doctor "$ST_TIMER"
}

# ^ invariant only a running git-secret-guard.cmd sets GSG_CMD_ENTRY; it deletes itself once the share dir is gone
uninstall_cli_cmd() {
    local cmd="$GSG_BIN_DIR/git-secret-guard.cmd"
    if ! tools_is_windows || [ ! -e "$cmd" ]; then return 0; fi
    if ! install_cli_cmd_is_ours "$cmd"; then
        printf '%s: %s is not the wrapper install created; left in place\n' "$GSG_NAME" "$cmd" >&2
    elif [ -n "${GSG_CMD_ENTRY:-}" ]; then
        uninstall_say "$cmd removes itself as this command ends"
    else
        rm -f -- "$cmd" || return 1
        uninstall_say "removed $cmd"
    fi
}

uninstall_cli_link() {
    local link="$GSG_BIN_DIR/git-secret-guard"
    uninstall_cli_cmd || return 1
    if [ ! -e "$link" ] && [ ! -L "$link" ]; then return 0; fi
    # ^ coupled lib/install/install.sh:install_cli_wrapper_text; the Windows CLI entry is this wrapper, never a symlink
    if { tools_is_windows && [ ! -L "$link" ] && [ "$(<"$link")" = "$(install_cli_wrapper_text)" ]; } \
        || { [ -L "$link" ] && [ "$(readlink -- "$link")" = "$GSG_SHARE/bin/git-secret-guard" ]; }; then
        rm -f -- "$link" || return 1
        uninstall_say "removed the CLI link $link"
    else
        printf '%s: %s is not the link install created; left in place\n' "$GSG_NAME" "$link" >&2
    fi
}

# ^ invariant rm -rf only on an absolute path whose last component is git-secret-guard => a wrong XDG_DATA_HOME cannot point it at a user directory
uninstall_share_dir() {
    if [ ! -e "$GSG_SHARE" ]; then return 0; fi
    if [ "${GSG_SHARE#/}" = "$GSG_SHARE" ] || [ "${GSG_SHARE##*/}" != git-secret-guard ]; then
        printf '%s: refusing to remove %s: it is not an absolute path ending in git-secret-guard\n' "$GSG_NAME" "$GSG_SHARE" >&2
        return 1
    fi
    rm -rf -- "$GSG_SHARE" || return 1
    uninstall_say "removed the share dir $GSG_SHARE"
}

# ^ invariant UN_PLACED[tool] = every valid sha256 recorded for the tool, several after an unconfirmed placement; bad entries are reported
uninstall_read_placed() {
    local w
    local -a words=()
    declare -gA UN_PLACED=()
    read -r -a words <<<"$ST_PLACED"
    for w in "${words[@]}"; do
        if [[ $w =~ ^([a-z][a-z0-9-]*):([0-9a-f]{64})$ ]] && [[ " ${GSG_STATE_TOOL_NAMES[*]} " == *" ${BASH_REMATCH[1]} "* ]]; then
            UN_PLACED[${BASH_REMATCH[1]}]+="${UN_PLACED[${BASH_REMATCH[1]}]:+ }${BASH_REMATCH[2]}"
        else
            printf '%s: invalid tools_placed entry [%s] in the state file; ignored\n' "$GSG_NAME" "${w:0:80}" >&2
        fi
    done
}

# ^ security true only for a regular file (never a symlink) whose SHA-256 is one of the hashes in $2 => only a file install placed
uninstall_file_has_hash() {
    local path="$1" got h
    local -a want=()
    if [ -L "$path" ] || [ ! -f "$path" ]; then return 1; fi
    read -r -a want <<<"$2"
    got="$(sha256sum -- "$path" | cut -d' ' -f1)"
    if [ -z "$got" ]; then return 1; fi
    for h in "${want[@]}"; do
        if [ "$h" = "$got" ]; then return 0; fi
    done
    return 1
}

# ^ invariant records are "<tool>.gsg-replaced-<UTC stamp>:<sha256>" oldest first; the FIRST valid record per tool settles it, later ones are only reported
# ^ invariant guard = every tools_placed hash of the tool (the record hash in older states) => only install's own file or nothing is overwritten
# ^ invariant sets UN_HANDLED = " <tool> " for each tool with a valid record => uninstall_tools never deletes a tool whose original was restored or kept
uninstall_restore_replaced() {
    local entry aside sha tool path src guard decided=" "
    local -a words=()
    UN_HANDLED=" "
    read -r -a words <<<"$ST_REPLACED"
    for entry in "${words[@]}"; do
        aside="${entry%:*}"
        sha="${entry##*:}"
        tool="${aside%%.gsg-replaced-*}"
        if [[ $entry != *:* ]] || [[ ! $aside =~ $GSG_ASIDE_RE ]] || [[ ! $sha =~ ^[0-9a-f]{64}$ ]] \
            || [[ " ${GSG_STATE_TOOL_NAMES[*]} " != *" $tool "* ]]; then
            printf '%s: invalid tools_replaced entry [%s] in the state file; ignored\n' "$GSG_NAME" "${entry:0:80}" >&2
            continue
        fi
        path="$GSG_BIN_DIR/$(tools_binary_name "$tool")"
        src="$GSG_BIN_DIR/$aside"
        UN_HANDLED+="$tool "
        if [[ $decided == *" $tool "* ]]; then
            printf '%s: another original of %s is kept at %s\n' "$GSG_NAME" "$tool" "$src"
            continue
        fi
        decided+="$tool "
        guard="${UN_PLACED[$tool]:-$sha}"
        if [ ! -e "$src" ] && [ ! -L "$src" ]; then
            # ^ order state is written before the move => a record without an aside beside a foreign file = the move never ran
            if { [ -e "$path" ] || [ -L "$path" ]; } && ! uninstall_file_has_hash "$path" "$guard"; then
                printf '%s: the planned move of %s never happened; it is still in place\n' "$GSG_NAME" "$path" >&2
            else
                printf '%s: your original %s is missing; %s is left as it is\n' "$GSG_NAME" "$src" "$path" >&2
            fi
            continue
        fi
        # ^ security install only ever places a regular file => a symlink or a different hash at the path is the user's newer choice, never overwritten
        if { [ -e "$path" ] || [ -L "$path" ]; } && ! uninstall_file_has_hash "$path" "$guard"; then
            printf '%s: %s is not the file install put there; left in place, your original stays at %s\n' "$GSG_NAME" "$path" "$src" >&2
            continue
        fi
        mv -T -f -- "$src" "$path" || {
            printf '%s: could not move your original %s back to %s\n' "$GSG_NAME" "$src" "$path" >&2
            return 1
        }
        uninstall_say "restored $path from $src (the file you had before install)"
    done
}

uninstall_tools() {
    local name path
    local -a words=()
    if [ "$ST_EXISTS" -ne 1 ]; then
        printf '%s: no state file: cannot tell which tools install downloaded; none removed\n' "$GSG_NAME" >&2
        return 0
    fi
    read -r -a words <<<"$ST_TOOLS"
    for name in "${words[@]}"; do
        if [[ " ${GSG_STATE_TOOL_NAMES[*]} " != *" $name "* ]]; then
            printf '%s: unknown tool [%s] in the state file; not removed\n' "$GSG_NAME" "$name" >&2
            continue
        fi
        if [[ $UN_HANDLED == *" $name "* ]]; then continue; fi
        path="$GSG_BIN_DIR/$(tools_binary_name "$name")"
        if [ ! -e "$path" ] && [ ! -L "$path" ]; then continue; fi
        # ^ security a tool is deleted only when its hash is one install recorded => a same-version build of the user's, a symlink or an unprovable file stays
        if [ -z "${UN_PLACED[$name]:-}" ] && [ -n "$ST_PLACED" ]; then
            printf '%s: the tools_placed entry for %s in the state file is invalid or missing; %s left in place\n' \
                "$GSG_NAME" "$name" "$path" >&2
        elif [ -z "${UN_PLACED[$name]:-}" ]; then
            printf '%s: %s has no recorded hash of a file install placed (state written by an older install); left in place\n' \
                "$GSG_NAME" "$path" >&2
        elif ! uninstall_file_has_hash "$path" "${UN_PLACED[$name]}"; then
            printf '%s: %s is not the file install put there; left in place\n' "$GSG_NAME" "$path" >&2
        else
            rm -f -- "$path" || return 1
            uninstall_say "removed $path (downloaded by install)"
        fi
    done
}

# ^ invariant doctor's record and temp files go with the state; the caller holds the findings lock, taken at the start of uninstall_run
# ^ coupled with lib/inspect/doctor_findings.sh owner of the record and the lock
uninstall_findings() {
    local f
    for f in "$GSG_FINDINGS_FILE" "$GSG_STATE_DIR"/findings.??????; do
        if [ -e "$f" ] || [ -L "$f" ]; then
            rm -f -- "$f" || {
                printf '%s: cannot remove %s\n' "$GSG_NAME" "$f" >&2
                return 1
            }
        fi
    done
}

# ^ invariant the update record and what a killed update run left beside it go with the state => the state dir's rmdir succeeds
# ^ coupled lib/autoupdate/autoupdate.sh makes update-tmp.XXXXXX (the record before its rename) and update-work.XXXXXX (a directory holding the export)
# ^ security rm -rf only on a real directory named update-work.?????? in the state dir, never through a link; the caller holds the update lock
uninstall_update_record() {
    local f logf="" logf1=""
    # ^ coupled GSG_UPDATE_AGENT_LOG is this same path on macOS; uninstall_agent update owns it there (it leaves a foreign plist's or a linked log)
    # ^ coupled the wrapper of schtasks.sh moves a long log to update.log.1; it goes with the log
    if tools_is_windows; then logf="$GSG_UPDATE_LOG" logf1="$GSG_UPDATE_LOG.1"; fi
    # ^ coupled install_release_key.sh records the release key (#104), install_release_record.sh the release (#128), beside the update record; they go with it
    # ^ coupled install_release_key_stage makes allowed_signers.staged.XXXXXX, the release record release.tmp.XXXXXX; a KILL can leave either (review r6 N1)
    # ^ security the staged shape only => a user's allowed_signers.backup is never taken (review r7 N3)
    for f in "$GSG_UPDATE_RECORD" "$GSG_RELEASE_KEY_RECORD" "$GSG_STATE_DIR/$GSG_RELREC_NAME" "$logf" "$logf1" "$GSG_STATE_DIR"/update-tmp.?????? \
        "$GSG_STATE_DIR"/allowed_signers.staged.?????? "$GSG_STATE_DIR/$GSG_RELREC_NAME".tmp.??????; do
        [ -n "$f" ] || continue
        if [ -f "$f" ] || [ -L "$f" ]; then
            rm -f -- "$f" || {
                printf '%s: cannot remove %s\n' "$GSG_NAME" "$f" >&2
                return 1
            }
        fi
    done
    # ^ coupled lib/platform/winupdate.sh makes update-copy.XXXXXX (the private copy of the share update runs from on Windows)
    for f in "$GSG_STATE_DIR"/update-work.?????? "$GSG_STATE_DIR"/update-copy.??????; do
        if [ ! -e "$f" ] && [ ! -L "$f" ]; then continue; fi
        if [ -L "$f" ] || [ ! -d "$f" ]; then
            printf '%s: %s is not a directory an update run made; left in place\n' "$GSG_NAME" "$f" >&2
            continue
        fi
        rm -rf -- "$f" || {
            printf '%s: cannot remove %s\n' "$GSG_NAME" "$f" >&2
            return 1
        }
    done
}

# ^ coupled lib/audit/llm_dispatch.sh:audit_llm_ckpt_open makes <state dir>/scan (checkpoints) and lib/audit/llm.sh its notice record; they go with the state
# ^ security rm -rf only on a real directory; a link is left, never followed or removed; the scan never makes one, its target may be a user's folder
uninstall_scan_dir() {
    local d="$GSG_STATE_DIR/scan"
    if [ ! -e "$d" ] && [ ! -L "$d" ]; then return 0; fi
    if [ -L "$d" ] || [ ! -d "$d" ]; then
        printf '%s: %s is not a folder the scan made; left in place\n' "$GSG_NAME" "$d" >&2
        return 0
    fi
    rm -rf -- "$d" || {
        printf '%s: cannot remove %s\n' "$GSG_NAME" "$d" >&2
        return 1
    }
}

# ^ invariant names each entry in the state dir named like a gsg_exec_dir folder (#101); rc 1 when one is there, nothing is removed
# ^ why name, not remove; a name proves no owner, a live run or the user can hold such a folder (doc:install.md known limits)
# ^ order runs before any change => the CLI and the state with its record of created folders stay for the rerun
uninstall_exec_dirs() {
    local f rc=0
    for f in "$GSG_STATE_DIR"/gsg-stage.* "$GSG_STATE_DIR"/gsg-verify.* "$GSG_STATE_DIR"/gsg-git-build.* "$GSG_STATE_DIR"/gsg-desktop-check.*; do
        if [ ! -e "$f" ] && [ ! -L "$f" ]; then continue; fi
        printf '%s: %s may be a folder an install left\n' "$GSG_NAME" "${f//[[:cntrl:]]/?}" >&2
        rc=1
    done
    if [ "$rc" -eq 1 ]; then
        printf '%s: uninstall changed nothing; remove the folders named above once no install runs, then run the same uninstall command again, with the same options\n' \
            "$GSG_NAME" >&2
    fi
    return "$rc"
}

uninstall_state() {
    if [ "$ST_EXISTS" -ne 1 ]; then return 0; fi
    # ^ order uninstall_findings before the state file goes => a refused lock or a failed delete leaves the state, and a rerun of uninstall finds work to do
    uninstall_findings || return 1
    uninstall_update_record || return 1
    uninstall_llm_files || return 1
    uninstall_scan_dir || return 1
    uninstall_reenable_record || return 1
    rm -f -- "$GSG_STATE_FILE" || return 1
    ui_prefix 1 ok
    printf '%s%s: removed the state\n' "$REPLY" "$GSG_NAME"
    GSG_UNINSTALL_ACTIONS=$((GSG_UNINSTALL_ACTIONS + 1))
    if [ -n "$ST_BACKUP" ] && [ -e "$ST_BACKUP" ]; then
        printf '%s: the backup of your old hooks directory is kept at %s\n' "$GSG_NAME" "$ST_BACKUP"
    fi
}

# ^ order the update lock, the findings lock, and only after both a removal => a refused lock changes nothing, the installed CLI stays for the rerun
# ^ invariant uninstall_steps returns on many paths; both locks are released here, once, on all of them, and the state dir goes after them
# ^ why rmdir, not rm -r; a non-empty state dir holds the user's backup tarballs and must stay
uninstall_run() {
    local remove_tools="$1" keep_system_git="${2:-0}" rc locked=0
    GSG_UNINSTALL_ACTIONS=0
    paths_init || return 1
    lifecycle_note_global_config
    lifecycle_require_git || return 1
    state_read || return 1
    if [ "$ST_EXISTS" -eq 1 ]; then gitup_takeover_guard "$keep_system_git" || return 1; fi
    # ^ coupled lib/autoupdate/autoupdate.sh owns the update lock; an update run holds it for its whole cycle, uninstall never waits for one
    if [ "$ST_EXISTS" -eq 1 ]; then
        if ! autoupdate_lock_take; then
            printf '%s: uninstall changed nothing: it did not get the update lock %s; run %s uninstall again once no other run is active\n' "$GSG_NAME" "$GSG_UPDATE_LOCK" "$GSG_NAME" >&2
            return 1
        fi
        locked=1
        if ! doctor_rec_lock; then
            autoupdate_lock_release || printf '%s: could not release the update lock %s; remove it once no update run is active\n' "$GSG_NAME" "$GSG_UPDATE_LOCK" >&2
            printf '%s: uninstall changed nothing; run %s uninstall again once no doctor run is active\n' "$GSG_NAME" "$GSG_NAME" >&2
            return 1
        fi
    fi
    uninstall_steps "$remove_tools"
    rc=$?
    doctor_rec_unlock || rc=1
    if [ "$locked" -eq 1 ]; then autoupdate_lock_release || rc=1; fi
    if [ "$rc" -eq 0 ]; then
        rmdir -- "$GSG_STATE_DIR" 2>/dev/null || true
        uninstall_created_dirs
    fi
    return "$rc"
}

# ^ invariant removes the files an upgrade hand-off leaves (handoff.txt, Git-*-64-bit.exe) from its two places, and the empty directories after them
# ^ security only files named like ours go, and a git-upgrade directory held by a link stays => nothing outside the hand-off directory can be deleted
uninstall_gitup_handoff() {
    local d f local_app="" removed=0
    if ! tools_is_windows; then return 0; fi
    if [ -n "${LOCALAPPDATA:-}" ]; then local_app="$(gsg_posix_path "$LOCALAPPDATA")/git-secret-guard"; fi
    for d in "$GSG_STATE_DIR/git-upgrade" ${local_app:+"$local_app/git-upgrade"}; do
        if [ ! -d "$d" ] || [ -L "$d" ]; then continue; fi
        for f in "$d"/handoff.txt "$d"/handoff.txt.* "$d"/Git-*-64-bit.exe; do
            if [ -f "$f" ] && [ ! -L "$f" ]; then
                rm -f -- "$f" || return 1
                removed=1
            fi
        done
        rmdir -- "$d" 2>/dev/null || true
    done
    if [ -n "$local_app" ]; then rmdir -- "$local_app" 2>/dev/null || true; fi
    if [ "$removed" -eq 1 ]; then uninstall_say "removed the files of a git upgrade hand-off"; fi
}

uninstall_steps() {
    local remove_tools="$1" had_records=0
    # ^ order before every change, with or without a state file, inside the locks of uninstall_run => a folder named here leaves everything as it was
    uninstall_exec_dirs || return 1
    if smartgit_has_records; then had_records=1; fi
    # ^ order the SmartGit restore runs before every change; a refusal (SmartGit running) leaves the installed CLI in place to run again
    # ^ coupled read by the restore refusals of smartgit_apply.sh and smartgit_lfs.sh in lib/integrations/smartgit to name uninstall as the command to rerun
    # shellcheck disable=SC2034
    SMARTGIT_AGAIN="$GSG_NAME uninstall"
    smartgit_restore_all || {
        printf '%s: uninstall stopped before removing anything else; fix what is said above and run %s uninstall again\n' "$GSG_NAME" "$GSG_NAME" >&2
        return 1
    }
    if [ "$had_records" -eq 1 ]; then uninstall_say "SmartGit was restored from the records of install (details above)"; fi
    # ^ order the Desktop link goes before the hooks path and the share dir => Desktop is not left pointing at a directory about to vanish
    desktop_git_uninstall_step || return 1
    # ^ order uninstall_restore_hooks_path before uninstall_hook_section => a failed restore leaves the hook config scanning, never a machine with neither
    uninstall_restore_hooks_path || return 1
    uninstall_hook_section || return 1
    # ^ order after uninstall_hook_section => a config file holding only our section is empty now; a restored core.hooksPath keeps it (#74)
    uninstall_created_files || return 1
    if brew_is_macos; then uninstall_agents || return 1; else uninstall_timer || return 1; fi
    uninstall_cli_link || return 1
    uninstall_path_entry || return 1
    uninstall_share_dir || return 1
    uninstall_read_placed || return 1
    uninstall_restore_replaced || return 1
    if [ "$remove_tools" -eq 1 ]; then uninstall_tools || return 1; fi
    uninstall_gitup_handoff || return 1
    uninstall_state || return 1
    if [ "$GSG_UNINSTALL_ACTIONS" -eq 0 ]; then
        ui_prefix 1 ok
        printf '%s%s: nothing to do, git-secret-guard is not installed\n' "$REPLY" "$GSG_NAME"
    fi
}
