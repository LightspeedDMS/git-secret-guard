# shellcheck shell=bash

SYS_MAX_INCLUDES=32
SYS_MAX_INCLUDE_DEPTH=10
# ^ coupled lib/core/common.sh GSG_HOOK_EVENTS; hook.<event>.enabled false => git hook list drops the event, the probe sees no hook
SYS_SWITCH_KEYS=(hook.pre-commit.enabled hook.commit-msg.enabled hook.git-secret-guard.enabled)

# ^ invariant sys_git_candidate PATH; rc 0 sets REPLY = its version, rc 1 sets REPLY = why it is not used
# ^ order the version before --exec-path; a non-git stand-in fails as too old, never as an odd exec path
sys_git_candidate() {
    local c="$1" ver xp
    if ! sys_path_protected "$c" exec; then return 1; fi
    if ! ver="$(install_git_version "$c")"; then REPLY="$c does not report a git version"; return 1; fi
    if ! install_git_is_new_enough "$c"; then REPLY="$c is git $ver, older than $GSG_MIN_GIT_MAJOR.$GSG_MIN_GIT_MINOR"; return 1; fi
    # ^ external git reads the system config and its includes on every start => a broken target chain is judged by sys_target_resolve, not here
    if ! xp="$(GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null "$c" --exec-path 2>/dev/null)"; then REPLY="$c --exec-path failed"; return 1; fi
    if ! sys_path_protected "$xp" dir; then REPLY="the exec path of $c is not protected: $REPLY"; return 1; fi
    REPLY="$ver"
}

# ^ invariant sets SYS_GIT and GSG_GIT to the first passing candidate; rc 1 = none, each candidate named with its reason
# ^ invariant sys_git_dirs sets SYS_GIT_DIRS = the folders a managed git comes from; macOS = the Homebrew bin alone (design §4)
# ^ security /usr/bin/git on macOS is the xcrun shim => never run as root (the CLT install prompt), never a candidate
sys_git_dirs() {
    SYS_GIT_DIRS=("${SYS_TRUSTED_DIRS[@]}")
    if sys_is_darwin; then SYS_GIT_DIRS=("$SYS_BREW_PREFIX/bin"); fi
    if sys_is_windows; then SYS_GIT_DIRS=("$WIN_GIT_BIN"); fi
}

# ^ invariant sys_apple_git_row sets SYS_APPLE_LEVEL (ok, info or WARNING) and REPLY = the text of the row labelled Apple Git; never runs the shim
# shellcheck disable=SC2034 # SYS_APPLE_LEVEL is read by lib/inspect/system_status.sh:sys_status_mac_rows
sys_apple_git_row() {
    local root="" dir g ver cfg
    if sys_test_mode; then root="$GSG_SYSTEM_TEST_ROOT"; fi
    dir="$root/Library/Developer/CommandLineTools"
    if [ -L "$root/var/db/xcode_select_link" ]; then dir="$("$SYS_READLINK" -- "$root/var/db/xcode_select_link" 2>/dev/null)" || dir=""; fi
    g="$dir/usr/bin/git" SYS_APPLE_LEVEL=WARNING
    if [ -z "$dir" ] || [ ! -e "$g" ]; then SYS_APPLE_LEVEL=info REPLY="not installed (only the /usr/bin/git shim)" && return 0; fi
    if ! sys_path_protected "$g" exec; then REPLY="cannot be judged: $REPLY; its commits may not be scanned" && return 0; fi
    if ! ver="$(install_git_version "$g")"; then REPLY="$g does not report a version; its commits may not be scanned" && return 0; fi
    if ! install_git_is_new_enough "$g"; then
        REPLY="$ver (/usr/bin/git, Xcode and tools that call it) ignores config hooks: its commits are not scanned; use $SYS_BREW_PREFIX/bin/git"
        return 0
    fi
    cfg="$(GIT_CONFIG_GLOBAL=/dev/null "$g" var GIT_CONFIG_SYSTEM 2>/dev/null)" || cfg="?"
    if [ "$cfg" = "$SYS_TARGET" ]; then SYS_APPLE_LEVEL=ok REPLY="$ver: scanned through the same system config" && return 0; fi
    REPLY="$ver reads $cfg, which this install does not manage"
}

sys_git_select() {
    local d c real seen=" " why="" name=git
    SYS_GIT=""
    if sys_is_windows; then
        name=git.exe
        win_git_machine_wide || { sys_say "$REPLY"; return 1; }
    fi
    sys_git_dirs
    for d in "${SYS_GIT_DIRS[@]}"; do
        c="$d/$name"
        if [ ! -e "$c" ]; then continue; fi
        real="$c"
        # ^ see install_system_paths.sh:sys_path_protected; rc 0 => REPLY = the resolved path, the key /bin/git and /usr/bin/git share
        if sys_path_protected "$c" exec; then real="$REPLY"; fi
        if [[ $seen == *" $real "* ]]; then continue; fi
        seen+="$real "
        if [ -n "$SYS_GIT" ]; then
            sys_git_candidate "$c" || printf '%s: note: %s is not used: %s\n' "$GSG_NAME" "$c" "$REPLY" >&2
        elif sys_git_candidate "$c"; then
            SYS_GIT="$c"
            printf '%s: git: %s (git %s)\n' "$GSG_NAME" "$c" "$REPLY"
        else
            why+="; $REPLY"
        fi
    done
    if [ -z "$SYS_GIT" ]; then
        sys_say "no trusted git $GSG_MIN_GIT_MAJOR.$GSG_MIN_GIT_MINOR or newer: ${why#; }${why:+; }searched ${SYS_TRUSTED_DIRS[*]}"
        if sys_is_darwin; then sys_say "Homebrew Git is needed at $SYS_BREW_PREFIX/bin/git; as $SYS_BREW_NAME: brew upgrade git; nothing changed"; fi
        return 1
    fi
    # shellcheck disable=SC2034 # read by lib/install/install_release_key.sh and lib/install/hookspath.sh:hp_records
    GSG_GIT="$SYS_GIT"
}

# ^ invariant sets SYS_TARGET = the system config the selected git reads; no file is created here
sys_target_resolve() {
    local t dir
    SYS_TARGET=""
    if ! GSG_GIT="$SYS_GIT" hp_records var GIT_CONFIG_SYSTEM; then
        sys_say "$SYS_GIT cannot read the system config and its includes: $GSG_HP_ERR"
        return 1
    fi
    t="${GSG_HP_OUT[0]:-}"
    t="${t%$'\n'}"
    if [ -z "$t" ] || [ "${#GSG_HP_OUT[@]}" -ne 1 ]; then
        sys_say "$SYS_GIT var GIT_CONFIG_SYSTEM reported no system config"
        return 1
    fi
    if sys_is_windows && win_canon "$t"; then t="$REPLY"; fi
    if ! sys_abs_path "$t"; then sys_say "the system config [${t//[[:cntrl:]]/?}] is not an absolute path"; return 1; fi
    dir="${t%/*}"
    dir="${dir:-/}"
    if [ ! -d "$dir" ]; then
        sys_say "the folder of the system config $dir does not exist; create it as the packaged Git expects"
        return 1
    fi
    if ! sys_path_protected "$dir" dir; then sys_say "the folder of the system config is not protected: $REPLY"; return 1; fi
    if [ -e "$t" ] || [ -L "$t" ]; then
        if ! sys_path_protected "$t" file; then
            sys_say "the system config is not protected: $REPLY"
            # ^ security refused, never repaired here; a weakening of ours and a foreign one look alike => the person runs the line (#190 r9 R3)
            if sys_is_windows && win_acl_restore_text "$t"; then
                sys_say "if it was protected before, an administrator's Command Prompt gives it the owner and access list of its folder back: $REPLY"
            fi
            return 1
        fi
        # ^ invariant a linked target is written, identified and compared by its resolved path, never through the link (review R7)
        t="$REPLY"
    fi
    SYS_TARGET="$t"
    printf '%s: system config: %s\n' "$GSG_NAME" "$t"
}

# ^ invariant sys_include_path_ok VALUE FILE; rc 1 = refused with the reason printed; a literal absolute path only, git expands ~ and %( itself
sys_include_path_ok() {
    local v="$1" f="$2"
    # ^ external native git takes /x as a path of its current drive, bash as one below the Git folder => refused on Windows, only C:/x is one file
    if ! sys_abs_path "$v" || { sys_is_windows && [[ $v == /* ]]; }; then sys_say "include.path in $f must be an absolute literal path"; return 1; fi
    if [[ $v == *[[:cntrl:]]* || $v == *[*?[]* || $v == *'%('* ]]; then
        sys_say "include.path in $f must be an absolute literal path"
        return 1
    fi
    if [ ! -e "$v" ]; then sys_say "the include $v in $f does not exist"; return 1; fi
    if ! sys_path_protected "$v" file; then sys_say "the include $v in $f is not protected: $REPLY"; return 1; fi
}

# ^ invariant sys_config_file_check FILE target|include DEPTH; appends each include to SYS_INC_FILES at DEPTH+1; values are never printed
sys_config_file_check() {
    local f="$1" role="$2" depth="$3" rec key val k out rc
    if ! GSG_GIT="$SYS_GIT" hp_records config --file "$f" --no-includes -z --list; then
        sys_say "cannot read $f with git config: $GSG_HP_ERR"
        return 1
    fi
    for rec in "${GSG_HP_OUT[@]}"; do
        key="${rec%%$'\n'*}" val=""
        if [ "$key" != "$rec" ]; then val="${rec#*$'\n'}"; fi
        case "$key" in
            includeif.*) sys_say "conditional include in $f; machine includes must be unconditional"; return 1 ;;
            include.path)
                if [ $((depth + 1)) -gt "$SYS_MAX_INCLUDE_DEPTH" ]; then
                    sys_say "includes nest deeper than $SYS_MAX_INCLUDE_DEPTH below $SYS_TARGET"
                    return 1
                fi
                sys_include_path_ok "$val" "$f" || return 1
                SYS_INC_FILES+=("$val") SYS_INC_DEPTHS+=($((depth + 1)))
                ;;
            hook.git-secret-guard.*)
                if [ "$role" = include ]; then sys_say "a managed key in the include $f"; return 1; fi
                case "${key#hook.git-secret-guard.}" in
                    event) ;;
                    command)
                        if ! sys_cmd_generation "$val"; then sys_say "a hook.git-secret-guard.command in $f that no system install wrote"; return 1; fi
                        ;;
                    *) sys_say "foreign managed key $key in $f"; return 1 ;;
                esac
                ;;
        esac
    done
    for k in "${SYS_SWITCH_KEYS[@]}"; do
        rc=0
        out="$("$SYS_GIT" config --file "$f" --no-includes --type=bool --get "$k" 2>/dev/null)" || rc=$?
        if [ "$rc" -eq 1 ] && [ -z "$out" ]; then continue; fi
        if [ "$rc" -ne 0 ] || [ "$out" != true ]; then
            sys_say "a machine switch that would prevent the two-event probe: $k in $f"
            return 1
        fi
    done
}

# ^ invariant walks the target and every include breadth first; at most SYS_MAX_INCLUDES files, depth checked when an include is queued
sys_includes_check() {
    local i=0
    SYS_INC_FILES=() SYS_INC_DEPTHS=()
    if [ ! -e "$SYS_TARGET" ]; then return 0; fi
    SYS_INC_FILES=("$SYS_TARGET") SYS_INC_DEPTHS=(0)
    while [ "$i" -lt "${#SYS_INC_FILES[@]}" ]; do
        if [ "$i" -ge "$SYS_MAX_INCLUDES" ]; then sys_say "more than $SYS_MAX_INCLUDES files are included below $SYS_TARGET"; return 1; fi
        if [ "$i" -eq 0 ]; then
            sys_config_file_check "${SYS_INC_FILES[0]}" target 0 || return 1
        else
            sys_config_file_check "${SYS_INC_FILES[$i]}" include "${SYS_INC_DEPTHS[$i]}" || return 1
        fi
        i=$((i + 1))
    done
}
