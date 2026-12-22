# shellcheck shell=bash

# ^ security assigned at load, never read from the environment; bin/git-secret-guard loads this file for every command (#188 Q5 A)
# ^ invariant only sys_update_letin sets 1; install_release_key_action and install_release_record_write read it
SYS_UPDATE_CHILD=0

# ^ invariant sys_update_digest DIR sets REPLY = the SHA-256 of sys_tree_digest DIR; rc 1 = a tool failed
# ^ coupled lib/autoupdate/sysupdate*.sh writes the update-auth digest of its export with this function (#188 step A2)
sys_update_digest() {
    local out
    out="$(set -o pipefail && sys_tree_digest "$1" | sha256sum)" || return 1
    out="${out%% *}"
    gsg_re "$out" '^[0-9a-f]{64}$' SYS_SHA256_RE || return 1
    REPLY="$out"
}

# ^ invariant sys_update_auth_ok HELD; rc 0 = update-auth is protected, mode 600, names lock HELD, this physical GSG_ROOT, its version and its digest
# ^ invariant rc 1 sets REPLY = why in fixed words; SR holds the record after rc 0
# ^ order lock, export and version before the digest; it reads every file of the tree
sys_update_auth_ok() {
    local auth="$SYS_VAR/update-auth" mode root version
    if ! sys_path_protected "$auth" file; then REPLY="the authorization is not protected: $REPLY"; return 1; fi
    # ^ external MSYS stat prints 644 for every file; on Windows the private state folder keeps other accounts out (win_machine_dirs)
    if ! sys_is_windows && { ! mode="$(stat -c %a -- "$auth")" || [ "$mode" != 600 ]; }; then REPLY="the authorization $auth is not mode 600"; return 1; fi
    sys_record_read "$auth" "$SYS_UPDATE_AUTH_MAGIC" lock tag commit export digest || return 1
    if [ "${SR[lock]}" != "$1" ]; then REPLY="the authorization names another lock holder"; return 1; fi
    if ! root="$(cd -P -- "$GSG_ROOT" && pwd -P)" || [ "${SR[export]}" != "$root" ]; then
        REPLY="the authorization names another export"
        return 1
    fi
    if ! version="$(<"$GSG_ROOT/VERSION")" || [ "${SR[tag]}" != "v$version" ]; then REPLY="the authorization names another version"; return 1; fi
    if ! sys_update_digest "$GSG_ROOT" || [ "$REPLY" != "${SR[digest]}" ]; then REPLY="the export differs from the one update checked"; return 1; fi
}

# ^ security let in = the lock names a live parent or grandparent by pid and start time; update-auth names the same lock, this export, digest, version
# ^ invariant rc 0 = this process holds the lock as its own (SYS_LOCK_ID), SYS_UPDATE_CHILD=1; rc 1 = the normal path (sys_lock_take) follows
# ^ why the lock moves to the child, not a shared lock; a child outliving a killed parent would work under a dead lock others break (review F5)
sys_update_letin() {
    local held own aside="$SYS_LOCK.handover.$$" other
    SYS_UPDATE_CHILD=0
    if [ ! -L "$SYS_LOCK" ]; then return 1; fi
    held="$("$SYS_LOCK_READLINK" -- "$SYS_LOCK" 2>/dev/null)" || return 1
    gsg_re "$held" "$SYS_IDENTITY_RE" SYS_IDENTITY_RE || return 1
    if sys_is_windows; then
        win_is_ancestor "${held%%:*}" "${held#*:}" || return 1
    else
        autoupdate_is_ancestor "${held%%:*}" "${held#*:}" || return 1
    fi
    if ! sys_update_auth_ok "$held"; then
        sys_say "not let in as the child of update --system (pid ${held%%:*}): $REPLY"
        return 1
    fi
    sys_self_identity || return 1
    own="$REPLY"
    # ^ invariant the handover moves the lock aside, keeps it only if it names the parent, takes SYS_LOCK by ln -sT (sys_lock_take's stale break)
    # ^ security ln -sT fails on a lock a third command took after the move => never two holders (review F4); sys_stage_prune removes a left aside
    if ! mv -T -- "$SYS_LOCK" "$aside"; then
        sys_say "cannot hand the lock $SYS_LOCK over to this process"
        return 1
    fi
    other="$("$SYS_LOCK_READLINK" -- "$aside" 2>/dev/null)" || other=""
    if [ "$other" != "$held" ]; then
        if [ -n "$other" ] && sys_link "$other" "$SYS_LOCK"; then rm -f -- "$aside" || :; fi
        sys_say "the lock $SYS_LOCK changed during the handover"
        return 1
    fi
    if ! sys_link "$own" "$SYS_LOCK"; then
        rm -f -- "$aside" || :
        sys_say "the lock $SYS_LOCK was taken during the handover"
        return 1
    fi
    if ! rm -f -- "$aside"; then sys_say "warning: cannot remove $aside; the next install removes it"; fi
    # shellcheck disable=SC2034 # read by lib/install/install_release_record.sh:install_release_record_write and the state reader
    SYS_LOCK_ID="$own" SYS_UPDATE_CHILD=1 GSG_UPDATE_SIGNED_TAG="${SR[tag]}" ST_VERSION=""
    sys_say "let in as the child of update --system (pid ${held%%:*}); the lock is handed over to this process"
}
