# shellcheck shell=bash

SYS_CMD_KEY=hook.git-secret-guard.command
SYS_EV_KEY=hook.git-secret-guard.event

# ^ invariant sys_cfg_git FILE ARGS... runs the selected git on FILE alone; no global config
sys_cfg_git() {
    local f="$1"
    shift
    GIT_CONFIG_GLOBAL=/dev/null "$SYS_GIT" config --file "$f" "$@"
}

# ^ invariant sets SYS_LIVE_CMD and SYS_LIVE_EV from FILE; -z => a newline in a value cannot fake two; rc 1 = git failed, said
sys_cfg_values() {
    local f="$1" key rc
    SYS_LIVE_CMD=() SYS_LIVE_EV=()
    if [ ! -e "$f" ]; then return 0; fi
    for key in "$SYS_CMD_KEY" "$SYS_EV_KEY"; do
        rc=0
        GIT_CONFIG_GLOBAL=/dev/null GSG_GIT="$SYS_GIT" hp_records config --file "$f" --no-includes -z --get-all "$key" || rc=$?
        case "$rc" in
            0) ;;
            1) GSG_HP_OUT=() ;;
            *) sys_say "cannot read $key from $f: $GSG_HP_ERR"; return 1 ;;
        esac
        if [ "$key" = "$SYS_CMD_KEY" ]; then SYS_LIVE_CMD=("${GSG_HP_OUT[@]}"); else SYS_LIVE_EV=("${GSG_HP_OUT[@]}"); fi
    done
}

# ^ invariant sys_cfg_is CMD EVENT...; rc 0 = the live values are exactly CMD ("" = none) and the events in the given order
sys_cfg_is() {
    local cmd="$1" i
    shift
    if [ -z "$cmd" ]; then
        [ "${#SYS_LIVE_CMD[@]}" -eq 0 ] || return 1
    elif [ "${#SYS_LIVE_CMD[@]}" -ne 1 ] || [ "${SYS_LIVE_CMD[0]}" != "$cmd" ]; then
        return 1
    fi
    [ "${#SYS_LIVE_EV[@]}" -eq "$#" ] || return 1
    for ((i = 0; i < $#; i++)); do [ "${SYS_LIVE_EV[i]}" = "${*:i+1:1}" ] || return 1; done
}

sys_target_identity() { REPLY="$(stat -c '%d:%i' -- "$1")"; }

# ^ invariant REPLY = mode, owner, group and SELinux context of FILE; rc 1 = mode, owner or group unreadable
# ^ why /sys/fs/selinux/enforce, not selinuxenabled; kernel state, no tool to trust => no SELinux active = the label reads as ?
# ^ external stat %C prints ? and exits 1 on an unlabelled file; a label left by an earlier SELinux boot != git's new file => compared only with SELinux active
sys_cfg_meta() {
    local m c="?"
    # ^ perf on Windows only the live target has metadata to keep; a preview copy is compared by its bytes alone, 0.3 s per PowerShell start saved
    if sys_is_windows; then
        if [ "$1" != "$SYS_TARGET" ]; then REPLY=copy; return 0; fi
        win_acl_read "$1"
        return
    fi
    m="$(stat -c '%a:%u:%g' -- "$1" 2>/dev/null)" || return 1
    if [ -e /sys/fs/selinux/enforce ]; then c="$(stat -c '%C' -- "$1" 2>/dev/null)" || c="?"; fi
    REPLY="$m:$c"
}

# ^ invariant sys_cfg_meta_verdict BEFORE AFTER over sys_cfg_meta texts; rc 0 = kept, 2 = only the SELinux type differs, 1 = anything else differs
# ^ invariant text = mode:uid:gid:user:role:type[:level] or mode:uid:gid:?; *_ctx = user:role:type[:level]; *_rtl = role:type[:level]
# ^ why role, type and level, not the SELinux user; git's new file takes its writer's (unconfined_u admin, system_u update service); access goes by type
sys_cfg_meta_verdict() {
    local b_ctx="${1#*:*:*:}" a_ctx="${2#*:*:*:}" b_rtl a_rtl b_tl a_tl b_role a_role b_type a_type b_level a_level
    if [ "${1%"$b_ctx"}" != "${2%"$a_ctx"}" ]; then return 1; fi
    b_rtl="${b_ctx#*:}" a_rtl="${a_ctx#*:}"
    if [ "$b_rtl" = "$a_rtl" ]; then return 0; fi
    b_role="${b_rtl%%:*}" b_tl="${b_rtl#*:}"
    a_role="${a_rtl%%:*}" a_tl="${a_rtl#*:}"
    b_type="${b_tl%%:*}" a_type="${a_tl%%:*}"
    b_level="${b_tl#"$b_type"}" a_level="${a_tl#"$a_type"}"
    if [ "$b_role" != "$a_role" ] || [ "$b_level" != "$a_level" ]; then return 1; fi
    return 2
}

# ^ invariant sys_cfg_meta_kept FILE BEFORE; rc 0 = FILE matches BEFORE, after restorecon when only the type differed; rc 1 = differs or said
# ^ why restorecon, not chcon to BEFORE; the policy decides => a hand-set type restorecon cannot keep still refuses (#188 A4)
# ^ invariant one domain writing => git keeps the type => verdict != 2 => no restorecon; an install never enrolled runs no new tool
sys_cfg_meta_kept() {
    local rc=0 rc_bin
    # ^ external git writes a new file and renames it over the old one => it holds the rights of its folder and its writer as owner
    if sys_is_windows; then
        if [ "$2" = copy ]; then return 0; fi
        win_acl_keep "$1" "$2" || { sys_say "$REPLY"; return 1; }
        return 0
    fi
    sys_cfg_meta "$1" || return 1
    sys_cfg_meta_verdict "$2" "$REPLY" || rc=$?
    if [ "$rc" -ne 2 ]; then return "$rc"; fi
    sys_find_tool restorecon || { sys_say "restorecon: $REPLY"; return 1; }
    # ^ invariant REPLY = the protected restorecon path sys_find_tool just set
    rc_bin="$REPLY"
    "$rc_bin" -- "$1" || { sys_say "restorecon cannot label $1"; return 1; }
    sys_cfg_meta "$1" && sys_cfg_meta_verdict "$2" "$REPLY"
}

# ^ invariant sys_cfg_owner_plan sets SYS_CFG_OWNER = uid:gid of an existing target, or the Homebrew owner and its folder's group; "" off macOS
# ^ invariant on Windows it sets SYS_CFG_ACL = the SDDL of an existing target instead ("" for none); the rollback gives it back (#190 r9 R2)
# ^ see lib/platform/brew_system.sh:brew_system_dirs; coreutils gnubin leads PATH on macOS => stat is GNU stat, as in sys_cfg_meta
sys_cfg_owner_plan() {
    local f="$SYS_TARGET" g
    SYS_CFG_OWNER=""
    SYS_CFG_ACL=""
    if sys_is_windows; then
        if [ -e "$f" ]; then win_acl_read "$f" || { sys_say "$REPLY"; return 1; }; SYS_CFG_ACL="$REPLY"; fi
        return 0
    fi
    if ! sys_is_darwin; then return 0; fi
    if [ -e "$f" ]; then
        SYS_CFG_OWNER="$(stat -c '%u:%g' -- "$f")" || { sys_say "cannot read the owner of $f"; return 1; }
        return 0
    fi
    g="$(stat -c '%g' -- "${f%/*}")" || { sys_say "cannot read the group of ${f%/*}"; return 1; }
    SYS_CFG_OWNER="$SYS_BREW_UID:$g"
}

# ^ invariant sys_cfg_acl_restore [tell] gives the live target the access list SYS_CFG_ACL holds (Windows); rc 1 = said, with the line an administrator runs
# ^ invariant tell writes nothing, names the line only => a run keeping its pending record changes nothing more (docs/system-install.md, #190 r9b N22)
# ^ security the restored list is judged like the start judged the config; a recorded list the check refuses keeps the record, its line is never printed (N21)
sys_cfg_acl_restore() {
    if ! sys_is_windows || [ -z "${SYS_CFG_ACL:-}" ] || [ ! -e "$SYS_TARGET" ]; then return 0; fi
    if [ "${1:-}" = tell ]; then
        sys_say "kept the access list of $SYS_TARGET as it is"
    elif ! win_acl_keep "$SYS_TARGET" "$SYS_CFG_ACL"; then
        sys_say "the access list of $SYS_TARGET cannot be given back: $REPLY"
    elif sys_path_protected "$SYS_TARGET" file; then
        return 0
    else
        sys_say "the access list recorded for $SYS_TARGET leaves it unprotected: $REPLY; kept the pending record"
        if win_acl_restore_text "$SYS_TARGET"; then sys_say "if it was protected before, an administrator's Command Prompt gives it the owner and access list of its folder back: $REPLY"; fi
        return 1
    fi
    if win_acl_restore_text "$SYS_TARGET" "$SYS_CFG_ACL"; then sys_say "give it back as an administrator in a Command Prompt: $REPLY"; fi
    return 1
}

# ^ invariant sys_cfg_chown FILE gives the live target back to SYS_CFG_OWNER (uid:gid, macOS only, #189 design §6); a copy or "" = no action; rc 1 = said
# ^ why after every write, not once at the end; git's rename leaves a root-owned file => Homebrew's own git upgrade fails until fixed
sys_cfg_chown() {
    local bin=/usr/sbin/chown
    if [ -z "${SYS_CFG_OWNER:-}" ] || [ "$1" != "$SYS_TARGET" ] || [ ! -e "$1" ]; then return 0; fi
    # ^ external BSD chown reads a -- after the owner as a file (exit 1, #189 D5); an absolute FILE starts with / => never an option, no -- needed
    case "$1" in
        /*) ;;
        *) sys_say "cannot give $1 back to $SYS_CFG_OWNER: not an absolute path"; return 1 ;;
    esac
    if sys_test_mode; then
        sys_find_tool chown || { sys_say "chown: $REPLY"; return 1; }
        bin="$REPLY"
    elif ! sys_path_protected "$bin" exec; then
        sys_say "$bin is not protected: $REPLY"
        return 1
    fi
    "$bin" "$SYS_CFG_OWNER" "$1" || { sys_say "cannot give $1 back to $SYS_CFG_OWNER"; return 1; }
}

# ^ invariant sys_cfg_step FILE STEP OURS PREVIOUS; one git config call, the managed values checked before and after, metadata kept; rc 1 = said
sys_cfg_step() {
    local f="$1" step="$2" ours="$3" prev="$4" before="" existed=0
    local -a pre=() post=() args=()
    case "$step" in
        command) pre=("") args=("$SYS_CMD_KEY" "$ours") post=("$ours") ;;
        pre-commit) pre=("$ours") args=(--add "$SYS_EV_KEY" pre-commit) post=("$ours" pre-commit) ;;
        commit-msg) pre=("$ours" pre-commit) args=(--add "$SYS_EV_KEY" commit-msg) post=("$ours" pre-commit commit-msg) ;;
        switched) pre=("$prev" pre-commit commit-msg) args=(--fixed-value "$SYS_CMD_KEY" "$ours" "$prev") post=("$ours" pre-commit commit-msg) ;;
        undo-commit-msg) pre=("$ours" pre-commit commit-msg) args=(--fixed-value --unset "$SYS_EV_KEY" commit-msg) post=("$ours" pre-commit) ;;
        undo-pre-commit) pre=("$ours" pre-commit) args=(--fixed-value --unset "$SYS_EV_KEY" pre-commit) post=("$ours") ;;
        undo-command) pre=("$ours") args=(--fixed-value --unset "$SYS_CMD_KEY" "$ours") post=("") ;;
        undo-switched) pre=("$ours" pre-commit commit-msg) args=(--fixed-value "$SYS_CMD_KEY" "$prev" "$ours") post=("$prev" pre-commit commit-msg) ;;
        *) sys_say "unknown config step $step"; return 1 ;;
    esac
    sys_cfg_values "$f" || return 1
    if ! sys_cfg_is "${pre[@]}"; then sys_say "foreign drift in $f before the step $step: the managed keys are not as expected"; return 1; fi
    if [ -e "$f" ]; then existed=1 && sys_cfg_meta "$f" && before="$REPLY"; fi
    if ! sys_cfg_git "$f" "${args[@]}" 2>/dev/null; then sys_say "git config could not apply the step $step to $f"; return 1; fi
    # ^ external git 2.56 drops the emptied section on --unset itself (probed) => its "no such section" answer is the one accepted failure
    if [ "$step" = undo-command ] && ! sys_cfg_git "$f" --no-includes --get-regexp '^hook\.git-secret-guard\.' >/dev/null 2>&1 &&
        ! GIT_CONFIG_GLOBAL=/dev/null GSG_GIT="$SYS_GIT" hp_records config --file "$f" --remove-section hook.git-secret-guard &&
        [ "$GSG_HP_ERR" != "fatal: no such section: hook.git-secret-guard" ]; then
        sys_say "git config could not remove the empty section from $f"
        return 1
    fi
    sys_cfg_chown "$f" || return 1
    # ^ invariant meta text = mode:uid:gid:context; a planned owner replaces uid:gid => a root-owned file a killed run left is expected back as planned
    if [ "$existed" -eq 1 ] && [ -n "${SYS_CFG_OWNER:-}" ] && [ "$f" = "$SYS_TARGET" ]; then before="${before%%:*}:$SYS_CFG_OWNER:${before#*:*:*:}"; fi
    sys_cfg_values "$f" || return 1
    if ! sys_cfg_is "${post[@]}"; then sys_say "foreign drift or Git did not write the step $step to $f as expected"; return 1; fi
    if [ "$existed" -eq 1 ] && ! sys_cfg_meta_kept "$f" "$before"; then
        sys_say "Git did not preserve the mode, owner or label of $f in the step $step"
        return 1
    fi
}

# ^ invariant sys_cfg_preview WORK fresh|upgrade OURS PREVIOUS; forward steps plus the reverse ones on a copy give back the original bytes
sys_cfg_preview() {
    local work="$1" kind="$2" ours="$3" prev="$4" orig="$1/preview.orig" copy="$1/preview.cfg" step
    local -a steps=(command pre-commit commit-msg undo-commit-msg undo-pre-commit undo-command)
    if [ "$kind" = upgrade ]; then steps=(switched undo-switched); fi
    if [ -e "$SYS_TARGET" ]; then cp -- "$SYS_TARGET" "$orig" || return 1; else : >"$orig" || return 1; fi
    cp -- "$orig" "$copy" || return 1
    for step in "${steps[@]}"; do sys_cfg_step "$copy" "$step" "$ours" "$prev" || return 1; done
    if ! cmp -s -- "$orig" "$copy"; then
        sys_say "Git cannot write the managed keys into $SYS_TARGET without changing other bytes; tidy the file"
        return 1
    fi
}

# ^ invariant both events effective for a hand-built repository in the real system scope, no global or local config, and the winning command is ours
sys_cfg_probe() {
    local work="$1" ours="$2" line got
    sys_mkdir_private "$work" || return 1
    line="$(export GIT_CONFIG_GLOBAL=/dev/null && hooklist_probe_line "$work")"
    if [ "$line" != "ok"$'\t'"effective"$'\t'"effective" ]; then
        sys_say "the live probe did not see both events of the system install as effective (${line//[[:cntrl:]]/ })"
        return 1
    fi
    got="$(GIT_CONFIG_GLOBAL=/dev/null "$SYS_GIT" --git-dir="$work/repo" config --get "$SYS_CMD_KEY" 2>/dev/null)" || got=""
    if [ "$got" != "$ours" ]; then sys_say "another hook.git-secret-guard.command wins over the system install's"; return 1; fi
}

# ^ security only a file this install created, still the same inode, still empty; git's own lock taken with O_EXCL => no git writer races the rm
sys_cfg_delete_created() {
    local f="$1" ident="$2" rc=0
    if [ ! -e "$f" ]; then return 0; fi
    if ! (set -C && : >"$f.lock") 2>/dev/null; then sys_say "kept $f: git holds its lock"; return 1; fi
    sys_target_identity "$f"
    if [ "$REPLY" != "$ident" ] || [ -s "$f" ]; then
        sys_say "kept $f: it is not the empty file this install created"
        rc=1
    elif ! rm -f -- "$f"; then
        rc=1
    fi
    rm -f -- "$f.lock" || rc=1
    return "$rc"
}

# ^ invariant sys_gen_named ID; rc 0 = the state names ID as generation or previous
sys_gen_named() {
    [ -n "$1" ] && { [ "$1" = "${SYS_ST_GENERATION:-}" ] || [ "$1" = "${SYS_ST_PREVIOUS:-}" ]; }
}

# ^ invariant undoes a pending install from the live values; rc 1 = something could not be proven safe, every kept item named, pending kept
# ^ why the live values decide, not the phase list; a kill between a git write and the pending update leaves a phase unrecorded
sys_rollback_pending() {
    local ours prev proposed ident step live_gen=""
    # ^ hazard SYS_ST_* of the pre-lock read => a run finished meanwhile is rolled back, its generation deleted (review R2-F9)
    sys_state_load || return 1
    sys_pending_load || { sys_say "the pending record cannot be used: $REPLY; nothing changed"; return 1; }
    if [ "${SR[op]}" = uninstall ]; then sys_say "finish the pending uninstall first: run uninstall --system"; return 1; fi
    if [ "${SR[target]}" != "$SYS_TARGET" ]; then sys_say "the pending record names the system config ${SR[target]}, the selected git reads $SYS_TARGET"; return 1; fi
    ours="${SR[command]}" prev="${SR[previous_command]}" proposed="${SR[proposed]}" ident="${SR[target_identity]}"
    sys_cfg_values "$SYS_TARGET" || return 1
    # ^ hazard rolling back once the state names the generation => keys gone, state kept, every account unscanned (review F1)
    # ^ invariant state = proposed and live keys = its command => the install finished before pending was removed; finish forward
    if [ -n "$proposed" ] && [ "${SYS_ST_GENERATION:-}" = "$proposed" ] && [ "${SYS_ST_COMMAND:-}" = "$ours" ] && sys_cfg_is "$ours" pre-commit commit-msg; then
        printf '%s: finishing the install of generation %s (its state was written); nothing to roll back\n' "$GSG_NAME" "$proposed" >&2
        IRK_RECORD_TMP="" install_release_key_tidy
        rm -f -- "$SYS_PENDING" || return 1
        return 0
    fi
    printf '%s: rolling back the unfinished install of generation %s\n' "$GSG_NAME" "${proposed:-none}" >&2
    if [ -n "$ours" ] && sys_cfg_is "$ours" pre-commit commit-msg && [ -n "$prev" ]; then
        sys_cmd_generation "$prev" || { sys_say "kept $SYS_TARGET: the previous generation of $prev is gone"; return 1; }
        sys_cfg_step "$SYS_TARGET" undo-switched "$ours" "$prev" || { sys_cfg_acl_restore tell || :; return 1; }
    elif [ -n "$ours" ] && [ -z "$prev" ]; then
        for step in undo-commit-msg undo-pre-commit undo-command; do
            sys_cfg_values "$SYS_TARGET" || return 1
            case "$step" in
                undo-commit-msg) sys_cfg_is "$ours" pre-commit commit-msg || continue ;;
                undo-pre-commit) sys_cfg_is "$ours" pre-commit || continue ;;
                undo-command) sys_cfg_is "$ours" || continue ;;
            esac
            sys_cfg_step "$SYS_TARGET" "$step" "$ours" "" || { sys_cfg_acl_restore tell || :; return 1; }
            if [ -e "$SYS_TARGET" ]; then sys_target_identity "$SYS_TARGET" && ident="$REPLY"; fi
        done
    fi
    sys_cfg_values "$SYS_TARGET" || return 1
    if ! sys_cfg_is "" && ! { [ -n "$prev" ] && sys_cfg_is "$prev" pre-commit commit-msg; }; then
        sys_say "kept the pending record: the managed keys in $SYS_TARGET are neither this install's nor the previous ones"
        sys_cfg_acl_restore tell || :
        return 1
    fi
    # ^ hazard each undo step keeps the list it finds; a failed step left another one (#190 r9) => the recorded list, after the keys check
    sys_cfg_acl_restore || return 1
    if [ "${SR[target_existed]}" = no ] && [ -n "$ident" ]; then sys_cfg_delete_created "$SYS_TARGET" "$ident" || :; fi
    if [ "${#SYS_LIVE_CMD[@]}" -eq 1 ] && sys_cmd_generation "${SYS_LIVE_CMD[0]}"; then live_gen="$REPLY"; fi
    if [ -n "$proposed" ] && ! sys_gen_named "$proposed" && [ "$proposed" != "$live_gen" ]; then
        if ! sys_gen_drop "$SYS_RELEASES" "$proposed" || ! rm -rf -- "$SYS_RELEASES/.$proposed.build" "${SYS_GENRECS:?}/$proposed"; then
            sys_say "kept generation $proposed: it cannot be removed"
            return 1
        fi
    fi
    IRK_RECORD_TMP="" install_release_key_tidy
    rm -f -- "$SYS_PENDING" || return 1
}
