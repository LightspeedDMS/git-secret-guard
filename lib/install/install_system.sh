# shellcheck shell=bash

# ^ invariant every program install --system runs by name; each is the first in the trusted folders and protected (sys_find_tool)
SYS_REQUIRED_TOOLS=(sha256sum tar gzip ls stat setpriv cp mv install find chmod mkdir rm ln cmp mktemp sort env readlink sleep setsid)

# ^ invariant every tool install --system runs comes from the protected trusted folders; rc 1 = each missing one named
sys_install_tools_check() {
    local t p bad=0
    local -a want=("${SYS_REQUIRED_TOOLS[@]}")
    install_resolve_bins || return 1
    # shellcheck disable=SC2034 # read by lib/install/install.sh:install_write_settings (design §4.4 step 2)
    INSTALL_BASH_BIN="$SYS_BASH"
    local -a hook_tools=("$INSTALL_JQ_BIN" "$INSTALL_SETSID_BIN" "$INSTALL_TIMEOUT_BIN")
    # ^ invariant on Windows the hook runs the jq of the generation (sys_plan_lock), whatever jq is on PATH
    if sys_is_windows; then
        hook_tools=("$INSTALL_TASKKILL_BIN" "$INSTALL_TIMEOUT_BIN")
        want=()
        for t in "${SYS_REQUIRED_TOOLS[@]}"; do if [ "$t" != setpriv ] && [ "$t" != setsid ]; then want+=("$t"); fi; done
    fi
    # ^ security these paths go into the settings every account's hook runs => each is judged like git (review R2)
    for p in "${hook_tools[@]}"; do
        if ! sys_path_protected "$p" exec; then sys_say "a tool the hook runs is not protected: $REPLY"; bad=1; fi
    done
    if sys_is_darwin; then
        want=()
        for t in "${SYS_REQUIRED_TOOLS[@]}"; do if [ "$t" != setpriv ]; then want+=("$t"); fi; done
        if ! sys_path_protected "$SYS_SUDO" exec; then sys_say "sudo: $REPLY"; bad=1; fi
    fi
    if sys_find_tool selinuxenabled && "$REPLY" >/dev/null 2>&1; then want+=(restorecon); fi
    for t in "${want[@]}"; do
        if ! sys_find_tool "$t"; then
            sys_say "$t was not found as a protected program in ${SYS_TRUSTED_DIRS[*]}"
            bad=1
            continue
        fi
        # shellcheck disable=SC2034 # read by lib/install/install_system_lock.sh and lib/install/install_system_gen.sh:sys_gen_exec_check
        case "$t" in
            readlink) SYS_LOCK_READLINK="$REPLY" ;;
            sleep) SYS_LOCK_SLEEP="$REPLY" ;;
            env) SYS_EXEC_ENV="$REPLY" ;;
            setsid) SYS_EXEC_SETSID="$REPLY" ;;
        esac
    done
    if [ -n "$SYS_TOOLS_FROM" ] && ! sys_path_protected "$SYS_TOOLS_FROM" dir; then
        sys_say "--tools-from: $REPLY"
        bad=1
    fi
    return "$bad"
}

# ^ security root runs git on the source for the release check => its .git and config must be protected too (review R3)
sys_source_git_check() {
    if [ ! -e "$GSG_ROOT/.git" ] && [ ! -L "$GSG_ROOT/.git" ]; then return 0; fi
    if ! sys_path_protected "$GSG_ROOT/.git" dir; then sys_say "the repository of the source is not protected: $REPLY"; return 1; fi
    if [ -e "$GSG_ROOT/.git/config" ] && ! sys_path_protected "$GSG_ROOT/.git/config" file; then
        sys_say "the repository of the source is not protected: $REPLY"
        return 1
    fi
}

# ^ invariant the EXIT trap of install --system; a refusal or signal status stays, a failed cleanup or lock release turns 0 into 1
sys_install_exit() {
    local rc=$? bad=0
    if [ -n "${IRK_RUN_PID:-}${IRK_DIR:-}" ] || [ "${IRK_RUN_SPAWN:-0}" -eq 1 ]; then install_release_key_abort || :; fi
    gsg_exec_cleanup || bad=1
    if [ -n "${IRK_RECORD_TMP:-}" ]; then rm -f -- "$IRK_RECORD_TMP" || bad=1; fi
    if [ -n "${SYS_ENROL_BUILD:-}" ]; then rm -rf -- "$SYS_ENROL_BUILD" || bad=1; fi
    sys_lock_release || bad=1
    if sys_is_windows; then win_tmp_drop || bad=1; fi
    if [ "$rc" -eq 0 ] && [ "$bad" -eq 1 ]; then exit 1; fi
}

# ^ security a machine folder behind a link or writable by an account => its owner swaps the hook of every account (review F2)
# ^ invariant each machine folder, or its nearest existing parent, is protected and reached with no link; judged before any mkdir or chmod
sys_machine_dirs_check() {
    local d a n
    if sys_is_windows; then win_machine_dirs check || { sys_say "a machine folder is not protected: $REPLY; nothing changed"; return 1; }; return 0; fi
    for d in "$SYS_VAR" "$SYS_GENRECS" "$SYS_OPT" "$SYS_RELEASES"; do
        a="$d"
        for ((n = 0; n < SYS_MAX_PATH_STEPS; n++)); do
            if [ -e "$a" ] || [ -L "$a" ]; then break; fi
            a="${a%/*}"
            a="${a:-/}"
        done
        if ! sys_path_protected "$a" dir; then sys_say "a machine folder is not protected: $REPLY; nothing changed"; return 1; fi
        if [ "$REPLY" != "$a" ]; then sys_say "the machine folder $a is reached through a link ($REPLY); nothing changed"; return 1; fi
    done
}

# ^ invariant makes the private state (0700) and the generation root (0755) with explicit modes; under umask 022 their parents are 0755
sys_machine_dirs() {
    if sys_is_windows; then win_machine_dirs make || { sys_say "cannot create the machine folders: $REPLY"; return 1; }; return 0; fi
    if ! mkdir -p -- "${SYS_VAR%/*}" "${SYS_OPT%/*}" || ! { [ -d "$SYS_VAR" ] || mkdir -m 0700 -- "$SYS_VAR"; } || ! chmod 0700 -- "$SYS_VAR"; then
        sys_say "cannot create $SYS_VAR"
        return 1
    fi
    if ! mkdir -p -- "$SYS_RELEASES" "$SYS_GENRECS" || ! chmod 0755 -- "$SYS_OPT" "$SYS_RELEASES" || ! chmod 0700 -- "$SYS_GENRECS"; then
        sys_say "cannot create $SYS_RELEASES (a read-only mount?)"
        return 1
    fi
}

# ^ invariant sets SYS_KIND = fresh or upgrade from the state and the live managed values; anything else refuses, naming why
sys_classify() {
    sys_cfg_values "$SYS_TARGET" || return 1
    if [ "$SYS_ST_EXISTS" -eq 1 ]; then
        if [ "$SYS_ST_TARGET" != "$SYS_TARGET" ]; then
            sys_say "the machine state names the system config $SYS_ST_TARGET, the selected git reads $SYS_TARGET; nothing changed"
            return 1
        fi
        if ! sys_cfg_is "$SYS_ST_COMMAND" pre-commit commit-msg; then
            sys_say "the managed keys in $SYS_TARGET differ from the machine state (a command or an event changed by hand); nothing changed"
            return 1
        fi
        SYS_KIND=upgrade
        return 0
    fi
    if ! sys_cfg_is ""; then
        sys_say "$SYS_TARGET holds hook.git-secret-guard keys that no system install recorded; ownership is never guessed from the hook name; nothing changed"
        return 1
    fi
    SYS_KIND=fresh
}

# ^ invariant one git config call per key, the pending phase recorded after each; a created target gets mode 0644 right after its first write
sys_config_writes() {
    local step
    local -a steps=(command pre-commit commit-msg)
    if [ "$SYS_KIND" = upgrade ]; then steps=(switched); fi
    for step in "${steps[@]}"; do
        sys_cfg_step "$SYS_TARGET" "$step" "$SYS_PEND_COMMAND" "$SYS_PEND_PREVIOUS_COMMAND" || return 1
        if [ "$step" = command ] && [ "$SYS_PEND_EXISTED" = no ]; then
            if sys_is_windows; then
                win_seal "$SYS_TARGET" || { sys_say "$REPLY"; return 1; }
            else
                chmod 0644 -- "$SYS_TARGET" || return 1
            fi
        fi
        sys_target_identity "$SYS_TARGET" || return 1
        SYS_PEND_IDENTITY="$REPLY"
        sys_pending_phase "$step" || return 1
    done
}

# ^ invariant sys_state_save VERSION ID PREVIOUS CREATED IDENTITY COMMAND replaces the state record; git, target and on Windows the Git binding = this run's
sys_state_save() {
    local -a extra=()
    if sys_is_windows; then extra=("git_binding=$SYS_GIT_BINDING"); fi
    sys_record_write "$SYS_STATE" "$SYS_STATE_MAGIC" "version=$1" "generation=$2" "previous=$3" "git=$SYS_GIT" \
        "target=$SYS_TARGET" "target_created=$4" "target_identity=$5" "command=$6" "${extra[@]}"
}

# ^ order key record before the release record, release record before the state; pending removed after all => a kill before it is rolled back
sys_finalize() {
    local id="$1" created="$SYS_ST_CREATED"
    if [ "$SYS_KIND" = fresh ]; then created=yes; fi
    if [ "$SYS_PEND_EXISTED" = yes ] && [ "$SYS_KIND" = fresh ]; then created=no; fi
    install_release_key_promote || return 1
    sys_mkdir_private "$SYS_GENRECS/$id" || return 1
    SYS_REPORT="$(GSG_STATE_DIR="$SYS_GENRECS/$id" install_release_key_report)" || return 1
    sys_state_save "$SYS_VERSION" "$id" "$SYS_PEND_PREVIOUS" "$created" "$SYS_PEND_IDENTITY" "$SYS_PEND_COMMAND" || return 1
    sys_test_stop recorded || return 1
    rm -f -- "$SYS_PENDING" || return 1
    install_release_key_tidy
}

# ^ invariant sys_cli_name ID sets REPLY = the CLI of generation ID as an administrator types it
sys_cli_name() {
    REPLY="$SYS_RELEASES/$1/share/bin/git-secret-guard"
    if sys_is_windows; then REPLY="\"${REPLY//\//\\}.cmd\""; fi
}

sys_summary() {
    local id="$1" i src cli
    sys_cli_name "$id"
    cli="$REPLY"
    printf '%s: installed generation %s (version %s) for every account through %s\n' "$GSG_NAME" "$id" "$SYS_VERSION" "$SYS_TARGET"
    printf '%s: CLI: %s\n' "$GSG_NAME" "$cli"
    printf '%s: to audit the accounts: %s doctor --system [--with-repos]\n' "$GSG_NAME" "$cli"
    for i in "${!GSG_TOOL_NAMES[@]}"; do
        src="${SYS_TOOL_SRC[$i]}"
        case "$src" in
            kept:*) src="kept from ${src#kept:}" ;;
            from) src="from --tools-from $SYS_TOOLS_FROM" ;;
            *) src=downloaded ;;
        esac
        printf '%s: %s %s: %s\n' "$GSG_NAME" "${GSG_TOOL_NAMES[$i]}" "${GSG_TOOL_VER[$i]}" "$src"
    done
    local checker="a later install --system checks the release"
    if [ "$ST_AUTO_UPDATE" = yes ] || [ "$SYS_ENROL" -eq 1 ]; then checker="update --system checks every release"; fi
    # ^ coupled lib/install/install_release_key.sh:install_release_key_report; its per-user phrase names the per-user updater => replaced here
    printf '%s\n' "${SYS_REPORT//auto-update checks every release against the recorded key/$checker against the recorded key}"
}

# ^ invariant sys_brew_record_save writes SYS_VAR/brew-owner when this run's flag acknowledged the Homebrew owner (macOS); rc 1 = said
# ^ order under the lock and before the config writes (design §9); a record never names an owner no flag gave
sys_brew_record_save() {
    local stamp f="$SYS_VAR/brew-owner"
    local -x TZ=UTC0
    if ! sys_is_darwin || [ "${SYS_BREW_ACK:-}" != flag ]; then return 0; fi
    printf -v stamp '%(%Y-%m-%dT%H:%M:%SZ)T' -1
    brew_system_record_write "$f" "$SYS_BREW_UID" "$SYS_BREW_NAME" "$SYS_BREW_PREFIX" "$stamp" || { sys_say "cannot record the Homebrew owner in $f"; return 1; }
}

# ^ order refusable checks and the tools plan before the lock; rollback, classify, stage, publish, check, config, probe after it, records last (design §4.4)
# ^ invariant nothing below the machine root changes before sys_machine_dirs; a refusal after it leaves no generation, config or pending
system_install_run() {
    local plan_active id
    umask 022
    install_check_platform || return 1
    sys_git_select || return 1
    sys_target_resolve || return 1
    if sys_is_darwin; then sys_apple_git_row && printf '%s: note: Apple Git: %s\n' "$GSG_NAME" "$REPLY"; fi
    # ^ order machine folders judged before the live command and any record below them is read (review R2-N4, manual test M2)
    sys_machine_dirs_check || return 1
    sys_includes_check || return 1
    sys_install_tools_check || return 1
    sys_source_git_check || return 1
    # ^ security an enrolled machine keeps the keygen requirement on every install (design §3.7, decision B); the record is read before the precheck
    if ! sys_autoupdate_load; then sys_say "the auto-update record $SYS_VAR/autoupdate cannot be used: $REPLY; nothing changed"; return 1; fi
    # ^ why --no-auto-update keeps no, not the record's yes; a broken ssh-keygen never stops an admin from turning it off (design §7)
    ST_AUTO_UPDATE=no
    if [ "$SYS_AU_ENROLLED" -eq 1 ] && [ "$SYS_UNENROL" -ne 1 ]; then ST_AUTO_UPDATE=yes; fi
    # shellcheck disable=SC2034 # read by lib/install/install_release_key.sh and lib/install/install_release_record.sh
    ST_EXISTS=1 AUTO_UPDATE_FLAG="$SYS_ENROL" AU_LET_IN=0 GSG_STATE_DIR="$SYS_VAR"
    install_release_key_precheck || return 1
    install_release_key_tag_check || return 1
    if [ -n "${IRK_KEYGEN:-}" ] && ! sys_path_protected "$IRK_KEYGEN" exec; then sys_say "ssh-keygen is not protected: $REPLY"; return 1; fi
    # ^ why an empty share, not the per-user one; GSG_ROOT -ef GSG_SHARE false => the rule hash comes from the source tree
    # shellcheck disable=SC2034 # read by lib/install/install_tools.sh:install_record_rule_hash
    GSG_SHARE=""
    sys_plan_lock || return 1
    tools_announce_overrides
    install_record_rule_hash || return 1
    SYS_VERSION="$(<"$GSG_ROOT/VERSION")" || return 1
    if [ "$SYS_ENROL" -eq 1 ]; then sys_enrol_check && sys_job_probe write || return 1; fi
    if [ "$SYS_UNENROL" -eq 1 ] && [ "$SYS_AU_ENROLLED" -eq 1 ]; then sys_job_probe remove || return 1; fi
    sys_state_load || return 1
    if sys_is_windows; then win_git_rebind_check "$SYS_ST_BINDING" || return 1; fi
    plan_active="$SYS_ST_GENERATION"
    sys_tools_plan || return 1
    if [ "$SYS_NEED_CURL" -eq 1 ] && ! sys_find_tool curl; then sys_say "curl was not found as a protected program; use --tools-from"; return 1; fi
    sys_signal_traps || return 1
    trap sys_install_exit EXIT
    sys_machine_dirs || return 1
    # ^ order design §7; the job is stopped after every refusable check and before the lock => Linux refuses a running update, macOS waits (sys_ld_idle)
    if [ "$SYS_UNENROL" -eq 1 ] && [ "$SYS_AU_ENROLLED" -eq 1 ]; then sys_job_pause || return 1; fi
    sys_update_letin || sys_lock_take || { sys_job_lock_note "install --system --no-auto-update"; return 1; }
    sys_stage_prune || return 1
    if [ -e "$SYS_PENDING" ] || [ -L "$SYS_PENDING" ]; then sys_rollback_pending || return 1; fi
    sys_state_load || return 1
    if [ "$SYS_ST_GENERATION" != "$plan_active" ]; then sys_say "the system install changed during this run; run install --system again"; return 1; fi
    sys_includes_check || return 1
    sys_classify || return 1
    gsg_exec_dir gsg-stage existing || return 1
    GSG_STAGE="$REPLY"
    sys_tools_stage || return 1
    if [ "$SYS_ENROL" -eq 1 ]; then sys_enrol_build || return 1; fi
    if [ "$SYS_KIND" = upgrade ] && sys_gen_healthy "$SYS_ST_GENERATION"; then
        printf '%s: already installed: generation %s unchanged\n' "$GSG_NAME" "$SYS_ST_GENERATION"
        if [ "${SYS_REBIND:-0}" -eq 1 ]; then
            sys_state_save "$SYS_ST_VERSION" "$SYS_ST_GENERATION" "$SYS_ST_PREVIOUS" "$SYS_ST_CREATED" "$SYS_ST_IDENTITY" "$SYS_ST_COMMAND" || return 1
            printf '%s: recorded the Git now installed: %s (git %s)\n' "$GSG_NAME" "$SYS_GIT" "${SYS_GIT_BINDING%% *}"
        fi
        sys_brew_record_save || return 1
        sys_job_finish "$SYS_ST_GENERATION"
        return
    fi
    install_release_key_judge || return 1
    sys_gen_next_id "$SYS_VERSION" || return 1
    id="$REPLY"
    # shellcheck disable=SC2034 # read by lib/install/install_system_lock.sh:sys_pending_save
    SYS_PEND_OP=install SYS_PEND_EXISTED=no SYS_PEND_IDENTITY="" SYS_PEND_PREVIOUS="$SYS_ST_GENERATION" SYS_PEND_PROPOSED="$id"
    # shellcheck disable=SC2034 # read by lib/install/install_system_lock.sh:sys_pending_save
    SYS_PEND_PREVIOUS_COMMAND="$SYS_ST_COMMAND" SYS_PEND_PHASES=""
    SYS_PEND_COMMAND="$(hook_command_text "$SYS_RELEASES/$id/share" "$SYS_BASH")" || return 1
    if [ -e "$SYS_TARGET" ]; then SYS_PEND_EXISTED=yes && sys_target_identity "$SYS_TARGET" && SYS_PEND_IDENTITY="$REPLY"; fi
    sys_cfg_owner_plan || return 1
    sys_cfg_preview "$GSG_STAGE" "$SYS_KIND" "$SYS_PEND_COMMAND" "$SYS_PEND_PREVIOUS_COMMAND" || return 1
    sys_pending_phase planned || return 1
    sys_gen_build "$id" || { sys_rollback_pending || :; return 1; }
    sys_pending_phase published || return 1
    sys_gen_exec_check "$id" || { sys_rollback_pending || :; return 1; }
    sys_pending_phase checked || return 1
    install_release_key_stage || { sys_rollback_pending || :; return 1; }
    sys_brew_record_save || { sys_rollback_pending || :; return 1; }
    sys_config_writes || { sys_rollback_pending || :; return 1; }
    sys_cfg_probe "$GSG_STAGE/probe" "$SYS_PEND_COMMAND" || { sys_rollback_pending || :; return 1; }
    sys_pending_phase probed || return 1
    sys_finalize "$id" || return 1
    # shellcheck disable=SC2034 # read by lib/install/install_system_gen.sh:sys_gen_prune
    SYS_ST_GENERATION="$id" SYS_ST_PREVIOUS="$SYS_PEND_PREVIOUS"
    sys_gen_prune || :
    sys_summary "$id"
    sys_job_finish "$id"
}
