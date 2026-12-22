# shellcheck shell=bash

# ^ coupled lib/install/install.sh GSG_SHARE_ITEMS; not loaded at the clean start; test:test_the_share_item_list_of_the_clean_start_equals_the_install_list
SYS_SHARE_ITEMS=(hooks lib bin tools.lock VERSION)
# ^ security fixed absolute paths, never PATH; these two judge the directories PATH is built from
SYS_LS=/usr/bin/ls
SYS_READLINK=/usr/bin/readlink
# ^ external GNU ls with --time-style=+T prints one literal T for the date => group 6 is the gid, group 7 the name
SYS_LS_RE='^([-dlcbps])([-rwxsStT]{9})([.+]?) +([0-9]+) +([0-9]+) +([0-9]+) +[0-9]+ T (.*)$'
SYS_MAX_TREE_ENTRIES=2000
SYS_MAX_TREE_LINES=10000
SYS_MAX_LINKS=40
SYS_MAX_PATH_STEPS=4096
SYS_MAX_TRUSTED_DIRS=32

# ^ external Git for Windows bash says *-pc-cygwin from 2.56 on, *-pc-msys before; BASH_VERSINFO is read-only => no environment value decides it
sys_is_windows() { [[ ${BASH_VERSINFO[5]} == *-cygwin || ${BASH_VERSINFO[5]} == *-msys ]]; }

# ^ invariant sys_privileged; rc 0 = root, on Windows an elevated administrator or SYSTEM; rc 1 = neither; rc 2 = Windows gave no answer
sys_privileged() {
    if ! sys_is_windows; then [ "$EUID" -eq 0 ]; return; fi
    win_identity || return 2
    [ "$WIN_PRIVILEGED" = 1 ]
}

# ^ security the seam needs both a non-root uid and the variable; root refused it at the start (bin/git-secret-guard)
# ^ security on Windows an unknown privilege (rc 2) is no seam; there the CLI refuses the variable for every account
sys_test_mode() {
    local rc=0
    [ -n "${GSG_SYSTEM_TEST_ROOT:-}" ] || return 1
    sys_privileged || rc=$?
    [ "$rc" -eq 1 ]
}

# ^ invariant sys_abs_path PATH; rc 0 = PATH is absolute; /x everywhere, on Windows also C:/x
sys_abs_path() { [[ $1 == /* ]] || { sys_is_windows && [[ $1 == [A-Za-z]:/* ]]; }; }

# ^ external MSYS mkdir -m makes the folder and returns 1 (measured); on Windows a new folder takes the access list of its private parent
sys_mkdir_private() { if sys_is_windows; then mkdir -- "$1"; else mkdir -m 0700 -- "$1"; fi; }

# ^ invariant sys_above_seam PATH; rc 0 = PATH lies above the seam's sandbox (the folder of GSG_SYSTEM_TEST_ROOT) => a host folder, not judged
# ^ security only under sys_test_mode; root refused the seam => a real run trusts nothing new and judges every component from /
sys_above_seam() { sys_test_mode && [[ ${GSG_SYSTEM_TEST_ROOT%/*} == "${1%/}"/* ]]; }

sys_say() { printf '%s: %s\n' "$GSG_NAME" "$1" >&2; }

# ^ invariant sys_admin_word sets REPLY = the account a --system command needs, for the texts of status
sys_admin_word() {
    REPLY=root
    if sys_is_windows; then REPLY="an administrator"; fi
}

SYS_SUDO=/usr/bin/sudo
SYS_DROP_GRACE=10
# ^ invariant sys_drop_cmd SETSID TIMEOUT SECONDS UID GID GROUPS sets SYS_DROP = the launch prefix up to the program; rc 1 sets REPLY
# ^ security Linux setpriv drops capabilities and sets no_new_privs; macOS sudo -n has no no_new_privs (design §7.2, documented)
# ^ why the inner bound inside sudo on macOS, not outside; sudo forks => a KILL of sudo alone would orphan the worker (design §7.2)
sys_drop_cmd() {
    local setsid="$1" timeout="$2" secs="$3" uid="$4" gid="$5" groups="$6"
    SYS_DROP=("$setsid" "$timeout" -k 5 "$secs")
    if sys_test_mode; then return 0; fi
    if sys_is_darwin; then
        sys_path_protected "$SYS_SUDO" exec || return 1
        SYS_DROP=("$timeout" -k 5 "$((secs + SYS_DROP_GRACE))" "$SYS_SUDO" -n -u "#$uid" -g "#$gid" -- "$setsid" "$timeout" -k 5 "$secs")
        return 0
    fi
    sys_find_tool setpriv || { REPLY="setpriv: $REPLY" && return 1; }
    SYS_DROP+=("$REPLY" "--reuid=$uid" "--regid=$gid")
    if [ -n "$groups" ]; then SYS_DROP+=("--groups=$groups"); else SYS_DROP+=(--clear-groups); fi
    SYS_DROP+=(--inh-caps=-all --bounding-set=-all --no-new-privs --)
}

SYS_FD_MAX=1024
# ^ security sys_close_fds closes every descriptor > 2 of the calling shell before sys_audit_launch and sys_gen_exec_check exec; rc 1 = over SYS_FD_MAX
# ^ external bash >= 4.1 exec {n}>&- closes the descriptor numbered n; exec $n>&- != it (runs exec 9 with stdout closed)
# ^ why close errors ignored, not checked; the glob's own directory descriptor is listed and already closed
sys_close_fds() {
    local f n c=0 dir=/proc/self/fd
    # ^ external macOS has no /proc; its /dev/fd lists the calling process's own descriptors (#189 probe P6)
    if sys_is_darwin; then dir=/dev/fd; fi
    for f in "$dir"/*; do
        c=$((c + 1)) n="${f##*/}"
        if [ "$c" -gt "$SYS_FD_MAX" ] || [[ ! $n =~ ^[0-9]{1,9}$ ]]; then return 1; fi
        # ^ hazard exec {n}>&- 2>/dev/null without the group => the 2>/dev/null stays and the child's stderr is lost
        if [ "$n" -gt 2 ]; then { exec {n}>&-; } 2>/dev/null || :; fi
    done
}

# ^ see lib/core/proc.sh:worker_signal_traps; loaded on use, not at CLI start, as install_release_key_run does; H1 of manual test E3
sys_signal_traps() {
    if ! declare -F worker_signal_traps >/dev/null; then
        # shellcheck source=/dev/null
        source "$GSG_ROOT/lib/core/proc.sh" || return 1
    fi
    worker_signal_traps
}

# ^ invariant sys_split_colon TEXT fills SYS_SPLIT with the non-empty fields of a colon list; rc 1 above SYS_MAX_TRUSTED_DIRS fields
sys_split_colon() {
    local rest="$1" field n=0
    SYS_SPLIT=()
    while [ -n "$rest" ]; do
        n=$((n + 1))
        [ "$n" -le "$SYS_MAX_TRUSTED_DIRS" ] || return 1
        field="${rest%%:*}"
        if [ "$field" = "$rest" ]; then rest=""; else rest="${rest#*:}"; fi
        if [ -n "$field" ]; then SYS_SPLIT+=("$field"); fi
    done
}

# ^ coupled bin/git-secret-guard --system start; its PATH, bash candidates and HOME must equal these, system_start_verify refuses a mismatch
# ^ invariant rc 0 = the running bash was built for macOS; BASH_VERSINFO is read-only => no environment value and no tool decides it
sys_is_darwin() { [[ ${BASH_VERSINFO[5]} == *-apple-darwin* ]]; }

# ^ security #189 sys_brew_init ROOT ARGS... acknowledges the prefix owner once per process (flag or record) and re-judges the chain with SIP tools
# ^ invariant rc 2 = refused (usage), rc 1 = a machine problem, both printed; sets SYS_BREW_PREFIX, _UID, _NAME, _ACK and _FLAG; a later call reuses them
sys_brew_init() {
    local root="$1" rc=0
    shift
    if [ -n "${SYS_BREW_PREFIX:-}" ]; then return 0; fi
    brew_system_prefix || { sys_say "$REPLY"; return 1; }
    # ^ security an ordinary account cannot read the 0700 owner record and reaches only read-only views => the prefix owner, ACK "" (review F1)
    # ^ invariant root and the seam always pass brew_system_owner_check; install, uninstall, update and doctor --system refuse non-root before this
    if [ "$EUID" -ne 0 ] && ! sys_test_mode; then
        brew_system_owner_of "$BREW_SYS_PREFIX/bin" || { sys_say "cannot read the owner of $BREW_SYS_PREFIX/bin"; return 1; }
        BREW_SYS_UID="$BREW_SYS_OWNER_UID" BREW_SYS_NAME="$BREW_SYS_OWNER_NAME" BREW_SYS_ACK="" BREW_SYS_FLAG=""
    else
        brew_system_owner_check "$root" "$@" || rc=$?
    fi
    if [ "$rc" -ne 0 ]; then sys_say "$REPLY"; return "$rc"; fi
    brew_system_chain_ok || { sys_say "$REPLY"; return 1; }
    # shellcheck disable=SC2034 # read by lib/install/install_system*.sh and lib/inspect/system_status.sh (design §8)
    SYS_BREW_UID="$BREW_SYS_UID" SYS_BREW_NAME="$BREW_SYS_NAME" SYS_BREW_ACK="$BREW_SYS_ACK" SYS_BREW_FLAG="$BREW_SYS_FLAG"
    SYS_BREW_PREFIX="$BREW_SYS_PREFIX"
}

# ^ invariant sys_paths_init [ARGS...]; ARGS = the CLI arguments, read only on macOS for --trust-homebrew-owner; rc 2 = refused
sys_paths_init() {
    local root="" d var=/var/lib/git-secret-guard units=/etc/systemd/system fifo=/run/fapolicyd/fapolicyd.fifo
    SYS_TRUSTED_UIDS=(0)
    SYS_TRUSTED_DIRS=(/usr/local/sbin /usr/local/bin /usr/sbin /usr/bin /sbin /bin)
    SYS_BASH_CANDS=(/usr/bin/bash /bin/bash)
    if sys_test_mode; then
        root="$GSG_SYSTEM_TEST_ROOT"
        if ! sys_abs_path "$root"; then sys_say "GSG_SYSTEM_TEST_ROOT must be an absolute path"; return 1; fi
        SYS_TRUSTED_UIDS+=("$EUID")
    fi
    if sys_is_darwin; then
        sys_brew_init "$root" "$@" || return "$?"
        brew_system_dirs "$SYS_BREW_PREFIX"
        sys_split_colon "$BREW_SYS_PATH" || return 1
        SYS_TRUSTED_DIRS=("${SYS_SPLIT[@]}")
        SYS_LS="$SYS_BREW_PREFIX/opt/coreutils/libexec/gnubin/ls" SYS_READLINK="$SYS_BREW_PREFIX/opt/coreutils/libexec/gnubin/readlink"
        var=/private/var/db/git-secret-guard units=/Library/LaunchDaemons fifo=""
    fi
    SYS_VAR="$root$var" SYS_OPT="$root/opt/git-secret-guard"
    if sys_is_windows; then win_paths "$root" || return 1; fi
    if sys_test_mode && [ -n "${GSG_SYSTEM_TEST_PATH:-}" ]; then
        sys_split_colon "$GSG_SYSTEM_TEST_PATH" || { sys_say "GSG_SYSTEM_TEST_PATH has more than $SYS_MAX_TRUSTED_DIRS folders"; return 1; }
        SYS_TRUSTED_DIRS=("${SYS_SPLIT[@]}") SYS_BASH_CANDS=()
        for d in "${SYS_TRUSTED_DIRS[@]}"; do SYS_BASH_CANDS+=("$d/bash"); done
    fi
    # ^ invariant stage 1 execs <prefix>/bin/bash itself => on macOS it is the one candidate, under the seam too
    if sys_is_darwin; then SYS_BASH_CANDS=("$SYS_BREW_PREFIX/bin/bash"); fi
    # shellcheck disable=SC2034 # read by lib/install/install_system_start.sh:sys_env_verdict
    SYS_START_PATH="$(IFS=: && printf '%s' "${SYS_TRUSTED_DIRS[*]}")"
    SYS_DIRS_OK=$'\n'
    # shellcheck disable=SC2034 # read by lib/install/install_system*.sh (design §2.1)
    SYS_RELEASES="$SYS_OPT/releases" SYS_STATE="$SYS_VAR/state" SYS_PENDING="$SYS_VAR/pending" SYS_LOCK="$SYS_VAR/lock" \
        SYS_GENRECS="$SYS_VAR/generations"
    # shellcheck disable=SC2034 # read by lib/install/install_system_start.sh:sys_env_verdict
    SYS_HOME="$SYS_VAR/home"
    # shellcheck disable=SC2034 # read by lib/autoupdate/sysupdate_job.sh (design §2)
    SYS_UNIT_DIR="$root$units"
    # shellcheck disable=SC2034 # read by lib/install/install_system_gen.sh:sys_exec_cause
    SYS_FAPOLICYD_FIFO="${fifo:+$root$fifo}"
    # shellcheck disable=SC2034 # read by lib/install/install_release_key.sh
    GSG_RELEASE_KEY_RECORD="$SYS_VAR/allowed_signers"
}

# ^ invariant sys_ls_line_ok LINE PATH WANT; WANT d = directory, f = regular file with one link, x = regular file with an x bit, t = directory or file
# ^ why any link count for x, not one; make install of git hard-links bin/git to libexec, fs.protected_hardlinks stops a foreign alias (review R1)
# ^ invariant rc 0 = SYS_BREW_PREFIX is set (macOS) and PATH is it or lies below it; Linux leaves it empty => never
sys_in_brew_prefix() { [ -n "${SYS_BREW_PREFIX:-}" ] && [[ $1 == "$SYS_BREW_PREFIX" || $1 == "$SYS_BREW_PREFIX"/* ]]; }

# ^ invariant rc 1 sets REPLY = the reason naming PATH; the owner must be a trusted uid, no group or other write, no ACL
# ^ security #189 the acknowledged Homebrew owner and admin group write (Q2) count only inside the prefix; everything else as on Linux
sys_ls_line_ok() {
    local line="$1" p="$2" want="$3" type perms acl nlink uid gid u ok=0
    if ! gsg_re "$line" "$SYS_LS_RE" SYS_LS_RE; then
        REPLY="$p cannot be judged (ls lists it in no known shape)"
        return 1
    fi
    type="${BASH_REMATCH[1]}" perms="${BASH_REMATCH[2]}" acl="${BASH_REMATCH[3]}" nlink="${BASH_REMATCH[4]}" uid="${BASH_REMATCH[5]}"
    gid="${BASH_REMATCH[6]}"
    if [ "$type" = l ]; then REPLY="$p is a link"; return 1; fi
    for u in "${SYS_TRUSTED_UIDS[@]}"; do if [ "$u" = "$uid" ]; then ok=1; fi; done
    if [ "$ok" -ne 1 ] && [ -n "${SYS_BREW_UID:-}" ] && [ "$uid" = "$SYS_BREW_UID" ] && sys_in_brew_prefix "$p"; then ok=1; fi
    if [ "$ok" -ne 1 ]; then REPLY="$p is owned by uid $uid"; return 1; fi
    if [ "${perms:7:1}" = w ]; then REPLY="$p is writable by group or other"; return 1; fi
    if [ "${perms:4:1}" = w ] && { [ "$gid" != "${BREW_SYS_ADMIN_GID:-}" ] || ! sys_in_brew_prefix "$p"; }; then
        REPLY="$p is writable by group or other"
        return 1
    fi
    if [ "$acl" = + ]; then REPLY="$p has an ACL"; return 1; fi
    case "$want$type" in
        dd | td | t-) return 0 ;;
        f- | x-) ;;
        d*) REPLY="$p is not a directory"; return 1 ;;
        *) REPLY="$p is not a regular file"; return 1 ;;
    esac
    if [ "$want" = f ] && [ "$nlink" != 1 ]; then REPLY="$p has $nlink hard links"; return 1; fi
    if [ "$want" = x ]; then
        case "${perms:2:1}${perms:5:1}${perms:8:1}" in
            *[xst]*) ;;
            *) REPLY="$p is not executable"; return 1 ;;
        esac
    fi
}

# ^ perf a protected folder is listed once per run; test:test_a_folder_judged_protected_is_listed_once_per_run_and_a_machine_folder_each_time
# ^ security each parent was judged too => only a trusted uid can change it; SYS_OPT and SYS_VAR change during the run => judged each time
sys_entry_ok() {
    local out
    if [ "$2" = d ] && [ -n "${SYS_DIRS_OK:-}" ] && [[ $SYS_DIRS_OK == *$'\n'"$1"$'\n'* ]]; then return 0; fi
    out="$(LC_ALL=C "$SYS_LS" -ldn --time-style=+T -- "$1" 2>/dev/null)" || {
        REPLY="$1 does not exist or cannot be read"
        return 1
    }
    sys_ls_line_ok "$out" "$1" "$2" || return 1
    if [ "$2" != d ] || [ -z "${SYS_DIRS_OK:-}" ]; then return 0; fi
    case "$1" in
        "$SYS_OPT" | "$SYS_OPT"/* | "$SYS_VAR" | "$SYS_VAR"/*) ;;
        *) SYS_DIRS_OK+="$1"$'\n' ;;
    esac
}

# ^ invariant sys_path_protected PATH dir|file|exec; rc 0 sets REPLY = the resolved path, rc 1 sets REPLY = the reason naming the component
# ^ security every component from / is judged, a link is resolved and its target judged again; at most SYS_MAX_LINKS links
sys_path_protected() {
    local path="$1" kind="$2" cur="" rest comp next target want links=0 steps=0
    case "$kind" in
        dir) want=d ;;
        file) want=f ;;
        exec) want=x ;;
        *) REPLY="unknown kind $kind"; return 1 ;;
    esac
    if sys_is_windows; then win_protected "$kind" "$path"; return; fi
    case "$path" in
        /*) ;;
        *) REPLY="[$path] is not an absolute path"; return 1 ;;
    esac
    if [[ $path == *[[:cntrl:]]* ]]; then REPLY="a path holds a control character"; return 1; fi
    if ! sys_above_seam /; then sys_entry_ok / d || return 1; fi
    rest="${path#/}"
    while [ -n "$rest" ]; do
        steps=$((steps + 1))
        if [ "$steps" -gt "$SYS_MAX_PATH_STEPS" ]; then REPLY="$path has too many components"; return 1; fi
        comp="${rest%%/*}"
        if [ "$comp" = "$rest" ]; then rest=""; else rest="${rest#*/}"; fi
        case "$comp" in
            "" | .) continue ;;
            ..) cur="${cur%/*}"; continue ;;
        esac
        next="$cur/$comp"
        if [ -L "$next" ]; then
            links=$((links + 1))
            if [ "$links" -gt "$SYS_MAX_LINKS" ]; then REPLY="$path: a link chain that does not end"; return 1; fi
            target="$("$SYS_READLINK" -- "$next")" || { REPLY="cannot read the link $next"; return 1; }
            case "$target" in /*) cur="" ;; esac
            target="${target#/}"
            if [ -n "$rest" ]; then rest="$target/$rest"; else rest="$target"; fi
            continue
        fi
        if sys_above_seam "$next"; then cur="$next"; continue; fi
        if [ -n "$rest" ]; then sys_entry_ok "$next" d || return 1; else sys_entry_ok "$next" "$want" || return 1; fi
        cur="$next"
    done
    REPLY="${cur:-/}"
}

# ^ invariant sys_tree_protected ROOT judges ROOT, each item of SYS_SHARE_ITEMS and every entry below them; no link, bounded entries and lines
sys_tree_protected() { sys_items_protected "$1" "${SYS_SHARE_ITEMS[@]}"; }

# ^ invariant sys_items_protected ROOT ITEM... judges ROOT, each ITEM (relative to ROOT) and every entry below them; rc 1 sets REPLY = the reason
# ^ external ls -R names a directory argument only in its header line => each item is judged with its own ls -ld first
sys_items_protected() {
    local root="$1" out line item dir="" n=0
    local -a lines=()
    if sys_is_windows; then win_protected tree "$@"; return; fi
    shift
    sys_path_protected "$root" dir || return 1
    for item in "$@"; do sys_entry_ok "$root/$item" t || return 1; done
    out="$(cd -- "$root" && LC_ALL=C "$SYS_LS" -lnRA --time-style=+T -- "$@" 2>&1)" || {
        REPLY="cannot list the tree below $root"
        return 1
    }
    mapfile -t -n $((SYS_MAX_TREE_LINES + 1)) lines < <(printf '%s\n' "$out")
    if [ "${#lines[@]}" -gt "$SYS_MAX_TREE_LINES" ]; then REPLY="the listing of $root has more than $SYS_MAX_TREE_LINES lines"; return 1; fi
    for line in "${lines[@]}"; do
        if gsg_re "$line" "$SYS_LS_RE" SYS_LS_RE; then
            n=$((n + 1))
            if [ "$n" -gt "$SYS_MAX_TREE_ENTRIES" ]; then REPLY="$root holds more than $SYS_MAX_TREE_ENTRIES entries"; return 1; fi
            # ^ invariant a top-level file has no header line => its name is relative to ROOT, like an entry below a header
            sys_ls_line_ok "$line" "$root/$dir${BASH_REMATCH[7]%% -> *}" t || return 1
            continue
        fi
        case "$line" in
            "" | "total "*) ;;
            *:) dir="${line%:}/" ;;
            *) REPLY="the listing of $root holds a line of no known shape"; return 1 ;;
        esac
    done
}

# ^ invariant sys_gen_protected GEN judges GEN/share as sys_tree_protected does, GEN/libexec and each scanner in it (manual test D MD2)
# ^ invariant rc 1 sets REPLY = the reason; at most SYS_MAX_TREE_ENTRIES libexec entries
sys_gen_protected() {
    local f n=0
    if sys_is_windows; then win_protected tree "$1" share libexec; return; fi
    sys_tree_protected "$1/share" || return 1
    sys_entry_ok "$1/libexec" d || return 1
    for f in "$1/libexec"/* "$1/libexec"/.[!.]*; do
        if [ ! -e "$f" ] && [ ! -L "$f" ]; then continue; fi
        n=$((n + 1))
        if [ "$n" -gt "$SYS_MAX_TREE_ENTRIES" ]; then REPLY="$1/libexec holds more than $SYS_MAX_TREE_ENTRIES entries"; return 1; fi
        sys_entry_ok "$f" f || return 1
    done
}

# ^ invariant drops each unprotected trusted directory with one note naming it; PATH = the joined survivors
sys_trusted_dirs_filter() {
    local d
    local -a kept=()
    for d in "${SYS_TRUSTED_DIRS[@]}"; do
        if [ ! -e "$d" ]; then continue; fi
        if sys_path_protected "$d" dir; then
            kept+=("$d")
        else
            printf '%s: note: %s is not searched: %s\n' "$GSG_NAME" "$d" "$REPLY" >&2
        fi
    done
    SYS_TRUSTED_DIRS=("${kept[@]}")
    PATH="$(IFS=: && printf '%s' "${SYS_TRUSTED_DIRS[*]}")"
}

# ^ invariant sys_find_tool NAME sets REPLY = the first executable NAME in the trusted directories when protected; rc 1 = not protected, 2 = none
# ^ security the first one, not the first protected one; a lookup by name through PATH runs the first => it must be the file judged
sys_find_tool() {
    local d
    for d in "${SYS_TRUSTED_DIRS[@]}"; do
        if [ ! -f "$d/$1" ] || [ ! -x "$d/$1" ]; then continue; fi
        if ! sys_path_protected "$d/$1" exec; then return 1; fi
        REPLY="$d/$1"
        return 0
    done
    REPLY="$1 was not found in ${SYS_TRUSTED_DIRS[*]}"
    return 2
}

# ^ invariant sys_gnubin_dir sets REPLY = the generation's GNUBIN_DIR; macOS = the judged coreutils gnubin of the prefix, else ""; rc 1 = not protected
# ^ coupled sys_paths_init sets SYS_LS = the coreutils gnubin ls on macOS; hooks/secret-scan and install_system_check.sh put the folder first on PATH
sys_gnubin_dir() {
    local d
    REPLY=""
    if ! sys_is_darwin; then return 0; fi
    d="${SYS_LS%/*}"
    sys_path_protected "$d" dir || return 1
    REPLY="$d"
}

SYS_GEN_ID_RE='^[0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9}\.[1-9][0-9]{0,8}$'

sys_gen_id_valid() { gsg_re "$1" "$SYS_GEN_ID_RE" SYS_GEN_ID_RE; }

# ^ invariant sys_cmd_generation TEXT; rc 0 sets REPLY = the id when TEXT equals byte for byte the command of the named generation and its recorded bash
# ^ security the settings are sourced only after the file is judged protected; a missing or foreign generation is no match
sys_cmd_generation() {
    local text="$1" rest id settings bash_bin want
    rest="${text#*"$SYS_RELEASES/"}"
    if [ "$rest" = "$text" ]; then return 1; fi
    id="${rest%%/*}"
    sys_gen_id_valid "$id" || return 1
    settings="$SYS_RELEASES/$id/share/settings"
    sys_path_protected "$settings" file || return 1
    bash_bin="$(load_settings "$settings" >/dev/null 2>&1 && printf '%s' "${BASH_BIN:-}")" || return 1
    want="$(hook_command_text "$SYS_RELEASES/$id/share" "$bash_bin" 2>/dev/null)" || return 1
    if [ -z "$bash_bin" ] || [ "$want" != "$text" ]; then return 1; fi
    REPLY="$id"
}
