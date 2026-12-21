# shellcheck shell=bash
# ^ invariant bash 3.2 syntax (/bin/bash of macOS runs it first); no mapfile, assoc arrays, ${v,,}, [[ -v ]], local -n, ;& or += on arrays
# ^ security #189 stage 1 of the macOS --system start; the Homebrew chain is judged with SIP tools before any Homebrew program runs as root
# ^ coupled lib/install/install_system_paths.sh:sys_paths_darwin repeats the verdict in stage 2 with GNU ls; both read brew_system_dirs

BREW_SYS_MAGIC="git-secret-guard system brew-owner 1"
BREW_SYS_VAR_REL=/private/var/db/git-secret-guard
# ^ why the admin group may write below the prefix, not refused; its members can sudo under the default sudoers (#189 Q2)
BREW_SYS_ADMIN_GID=80
BREW_SYS_NAME_RE='^[A-Za-z_][A-Za-z0-9_.-]{0,63}$'
BREW_SYS_UID_RE='^[0-9]{1,10}$'
BREW_SYS_PATH_RE='^/[A-Za-z0-9._/+@-]+$'
BREW_SYS_STAMP_RE='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$'
# ^ external BSD ls pads with two spaces and adds @ (xattr) or + (ACL); GNU ls adds + or . => one shape for both, group 1 = type and mode
BREW_SYS_LS_RE='^([-dlcbps][-rwxsStT]{9}[.+@]?) +[0-9]+ +([0-9]+) +([0-9]+) '
BREW_SYS_RECORD_MAX_LINES=8
BREW_SYS_MAX_LINKS=40
BREW_SYS_MAX_STEPS=4096
BREW_SYS_NL='
'
BREW_SYS_FLAG="" BREW_SYS_ACK="" BREW_SYS_PREFIX="" BREW_SYS_UID="" BREW_SYS_NAME=""

# ^ invariant brew_system_flag ARGS... sets BREW_SYS_FLAG = the account of --trust-homebrew-owner ("" = none); rc 2 = no value, a bad name or the flag twice
# ^ security data only; nothing else of the arguments is parsed here
brew_system_flag() {
    local a want=0 n=0
    BREW_SYS_FLAG=""
    for a in "$@"; do
        if [ "$want" -eq 1 ]; then
            want=0
            if ! [[ $a =~ $BREW_SYS_NAME_RE ]]; then return 2; fi
            BREW_SYS_FLAG="$a"
            continue
        fi
        if [ "$a" = --trust-homebrew-owner ]; then n=$((n + 1)) want=1; fi
    done
    if [ "$want" -eq 1 ] || [ "$n" -gt 1 ]; then BREW_SYS_FLAG="" && return 2; fi
}

# ^ invariant brew_system_record_read FILE sets BREW_SYS_REC_UID, _NAME, _PREFIX and _AT; rc 1 = not exactly the magic and the four keys once each
brew_system_record_read() {
    local line k v n=0 seen=" "
    BREW_SYS_REC_UID="" BREW_SYS_REC_NAME="" BREW_SYS_REC_PREFIX="" BREW_SYS_REC_AT=""
    while IFS= read -r line || [ -n "$line" ]; do
        n=$((n + 1))
        if [ "$n" -gt "$BREW_SYS_RECORD_MAX_LINES" ]; then return 1; fi
        if [ "$n" -eq 1 ]; then
            if [ "$line" != "$BREW_SYS_MAGIC" ]; then return 1; fi
            continue
        fi
        k="${line%%=*}" v="${line#*=}"
        if [ "$k" = "$line" ]; then return 1; fi
        case "$seen" in *" $k "*) return 1 ;; esac
        seen="$seen$k "
        case "$k" in
            uid) [[ $v =~ $BREW_SYS_UID_RE ]] && BREW_SYS_REC_UID="$v" ;;
            name) [[ $v =~ $BREW_SYS_NAME_RE ]] && BREW_SYS_REC_NAME="$v" ;;
            prefix) [[ $v =~ $BREW_SYS_PATH_RE ]] && BREW_SYS_REC_PREFIX="$v" ;;
            acknowledged) [[ $v =~ $BREW_SYS_STAMP_RE ]] && BREW_SYS_REC_AT="$v" ;;
            *) false ;;
        esac || return 1
    done <"$1"
    [ -n "$BREW_SYS_REC_UID" ] && [ -n "$BREW_SYS_REC_NAME" ] && [ -n "$BREW_SYS_REC_PREFIX" ] && [ -n "$BREW_SYS_REC_AT" ]
}

# ^ invariant brew_system_record_write FILE UID NAME PREFIX STAMP replaces FILE (mode 600) with a record the reader accepts; rc 1 = FILE unchanged
brew_system_record_write() {
    local f="$1" tmp
    [[ $2 =~ $BREW_SYS_UID_RE ]] && [[ $3 =~ $BREW_SYS_NAME_RE ]] && [[ $4 =~ $BREW_SYS_PATH_RE ]] && [[ $5 =~ $BREW_SYS_STAMP_RE ]] || return 1
    tmp="$(umask 077 && mktemp "$f.tmp.XXXXXX")" || return 1
    if printf '%s\nuid=%s\nname=%s\nprefix=%s\nacknowledged=%s\n' "$BREW_SYS_MAGIC" "$2" "$3" "$4" "$5" >"$tmp" && chmod 600 -- "$tmp" && mv -f -- "$tmp" "$f"; then
        return 0
    fi
    rm -f -- "$tmp"
    return 1
}

# ^ invariant brew_system_decide ACTUAL-UID FLAG-NAME FLAG-UID RECORD-UID RECORD-PREFIX PREFIX; rc 0 sets BREW_SYS_ACK = flag or record, rc 2 = refused
# ^ security a flag counts only when its account is the prefix owner; without one the record must name the same uid and prefix (#189 decision 2)
brew_system_decide() {
    local actual="$1" flag_name="$2" flag_uid="$3" rec_uid="$4" rec_prefix="$5" prefix="$6"
    BREW_SYS_ACK=""
    if [ -n "$flag_name" ]; then
        if [ -z "$flag_uid" ] || [ "$flag_uid" != "$actual" ]; then return 2; fi
        BREW_SYS_ACK=flag
        return 0
    fi
    if [ -n "$actual" ] && [ "$rec_uid" = "$actual" ] && [ -n "$rec_prefix" ] && [ "$rec_prefix" = "$prefix" ]; then
        # shellcheck disable=SC2034 # read by lib/install/install_system_paths.sh:sys_brew_init and lib/inspect/system_status.sh (owner row)
        BREW_SYS_ACK=record
        return 0
    fi
    return 2
}

# ^ invariant brew_system_ls_fields LINE sets BREW_SYS_LS_MODE (type, mode, marker), _UID and _GID from one ls -ln line; rc 1 = no ls shape
brew_system_ls_fields() {
    if ! [[ $1 =~ $BREW_SYS_LS_RE ]]; then return 1; fi
    BREW_SYS_LS_MODE="${BASH_REMATCH[1]}" BREW_SYS_LS_UID="${BASH_REMATCH[2]}" BREW_SYS_LS_GID="${BASH_REMATCH[3]}"
}

# ^ invariant rc 0 = PATH is BREW_SYS_PREFIX or lies below it; an empty prefix holds nothing
brew_system_inside() {
    if [ -z "$BREW_SYS_PREFIX" ]; then return 1; fi
    case "$1" in "$BREW_SYS_PREFIX" | "$BREW_SYS_PREFIX"/*) return 0 ;; esac
    return 1
}

# ^ invariant BREW_SYS_PATH = the trusted folders of PREFIX in order; GNU coreutils, GNU findutils, util-linux, the prefix bin, the SIP folders last
# ^ coupled lib/install/install_system_paths.sh:sys_paths_darwin; stage 2 checks PATH equals this text (sys_env_verdict)
brew_system_dirs() {
    BREW_SYS_PATH="$1/opt/coreutils/libexec/gnubin:$1/opt/findutils/libexec/gnubin:$1/opt/util-linux/bin:$1/bin:/usr/bin:/bin:/usr/sbin:/sbin"
}

# ^ security the one seam entry of this file; REPLY = the caller's uid only for a non-root caller with GSG_SYSTEM_TEST_ROOT; root never has it
# ^ coupled bin/git-secret-guard refuses every GSG_SYSTEM_TEST_* as root; lib/install/install_system_paths.sh:sys_test_mode is the same rule
brew_system_seam_uid() {
    REPLY=""
    if [ "$EUID" -ne 0 ] && [ -n "${GSG_SYSTEM_TEST_ROOT:-}" ]; then REPLY="$EUID"; fi
}

# ^ invariant rc 0 = PATH lies above the seam's sandbox (a host folder, not judged); never for root
# ^ coupled lib/install/install_system_paths.sh:sys_above_seam; a macOS home carries a default ACL above every seam sandbox
brew_system_above_seam() {
    [ "$EUID" -ne 0 ] && [ -n "${GSG_SYSTEM_TEST_ROOT:-}" ] && [[ ${GSG_SYSTEM_TEST_ROOT%/*} == "${1%/}"/* ]]
}

# ^ invariant brew_system_entry_ok PATH d|f|x; one /bin/ls -ldne line; owner root, the seam uid or (below the prefix) BREW_SYS_UID; rc 1 sets REPLY
# ^ security -e prints a line per ACL entry; BSD ls shows @ instead of + when an xattr sits beside an ACL => more than one line = an ACL
brew_system_entry_ok() {
    local p="$1" out mode uid gid inside=0 ok=0
    out="$(/bin/ls -ldne -- "$p" 2>/dev/null)" || { REPLY="$p does not exist or cannot be read"; return 1; }
    case "$out" in *"$BREW_SYS_NL"*) REPLY="$p has an ACL"; return 1 ;; esac
    brew_system_ls_fields "$out" || { REPLY="$p cannot be judged (ls lists it in no known shape)"; return 1; }
    mode="$BREW_SYS_LS_MODE" uid="$BREW_SYS_LS_UID" gid="$BREW_SYS_LS_GID"
    if brew_system_inside "$p"; then inside=1; fi
    if [ "${mode:10:1}" = + ]; then REPLY="$p has an ACL"; return 1; fi
    brew_system_seam_uid
    if [ "$uid" = 0 ] || [ "$uid" = "$REPLY" ]; then ok=1; fi
    if [ "$inside" -eq 1 ] && [ -n "$BREW_SYS_UID" ] && [ "$uid" = "$BREW_SYS_UID" ]; then ok=1; fi
    if [ "$ok" -ne 1 ]; then REPLY="$p is owned by uid $uid"; return 1; fi
    if [ "${mode:8:1}" = w ]; then REPLY="$p is writable by other; fix: chmod o-w $p"; return 1; fi
    if [ "${mode:5:1}" = w ] && { [ "$inside" -ne 1 ] || [ "$gid" != "$BREW_SYS_ADMIN_GID" ]; }; then
        REPLY="$p is writable by group $gid; fix: chmod g-w $p"
        return 1
    fi
    case "$2${mode:0:1}" in
        dd | f- | x-) ;;
        d*) REPLY="$p is not a directory"; return 1 ;;
        *) REPLY="$p is not a regular file"; return 1 ;;
    esac
    if [ "$2" = x ]; then
        case "${mode:3:1}${mode:6:1}${mode:9:1}" in
            *[xst]*) ;;
            *) REPLY="$p is not executable"; return 1 ;;
        esac
    fi
}

# ^ invariant brew_system_path_ok PATH d|f|x judges every component from /, each link resolved by the SIP readlink; rc 0 sets REPLY = the resolved path
brew_system_path_ok() {
    local rest="${1#/}" cur="" comp next target links=0 steps=0
    if ! brew_system_above_seam /; then brew_system_entry_ok / d || return 1; fi
    while [ -n "$rest" ]; do
        steps=$((steps + 1))
        if [ "$steps" -gt "$BREW_SYS_MAX_STEPS" ]; then REPLY="$1 has too many components"; return 1; fi
        comp="${rest%%/*}"
        if [ "$comp" = "$rest" ]; then rest=""; else rest="${rest#*/}"; fi
        case "$comp" in
            "" | .) continue ;;
            ..) cur="${cur%/*}"; continue ;;
        esac
        next="$cur/$comp"
        if [ -L "$next" ]; then
            links=$((links + 1))
            if [ "$links" -gt "$BREW_SYS_MAX_LINKS" ]; then REPLY="$1: a link chain that does not end"; return 1; fi
            target="$(/usr/bin/readlink "$next")" || { REPLY="cannot read the link $next"; return 1; }
            case "$target" in /*) cur="" ;; esac
            target="${target#/}"
            if [ -n "$rest" ]; then rest="$target/$rest"; else rest="$target"; fi
            continue
        fi
        if [ -z "$rest" ]; then
            brew_system_entry_ok "$next" "$2" || return 1
        elif ! brew_system_above_seam "$next"; then
            brew_system_entry_ok "$next" d || return 1
        fi
        cur="$next"
    done
    REPLY="${cur:-/}"
}

# ^ invariant brew_system_missing sets REPLY = the formulae whose program is missing below BREW_SYS_PREFIX, in install order; nothing is run
brew_system_missing() {
    local p="$BREW_SYS_PREFIX" row
    REPLY=""
    for row in bash:bin/bash coreutils:opt/coreutils/libexec/gnubin/timeout util-linux:opt/util-linux/bin/setsid jq:bin/jq \
        findutils:opt/findutils/libexec/gnubin/find git:bin/git; do
        if [ ! -x "$p/${row#*:}" ]; then REPLY="$REPLY ${row%%:*}"; fi
    done
    REPLY="${REPLY# }"
}

# ^ invariant sets BREW_SYS_PREFIX = /opt/homebrew on Apple silicon, else /usr/local; rc 1 sets REPLY = the refusal
# ^ why hw.optional.arm64, not uname -m; a Rosetta shell reports x86_64 on Apple silicon (#189 Q9)
brew_system_prefix() {
    local arm=""
    arm="$(/usr/sbin/sysctl -n hw.optional.arm64 2>/dev/null)" || arm=""
    BREW_SYS_PREFIX=/usr/local
    if [ "$arm" = 1 ]; then
        BREW_SYS_PREFIX=/opt/homebrew
        if [ ! -e /opt/homebrew/bin/git ] && [ -e /usr/local/bin/git ]; then
            REPLY="--system on Apple silicon needs the native Homebrew at /opt/homebrew; the Intel (Rosetta) Homebrew at /usr/local is not supported; nothing changed"
            return 1
        fi
    fi
    if [ ! -e "$BREW_SYS_PREFIX/bin/git" ]; then
        REPLY="--system on macOS needs Homebrew Git at $BREW_SYS_PREFIX; see docs/system-install-macos.md; nothing changed"
        return 1
    fi
}

# ^ invariant brew_system_owner_of PATH sets BREW_SYS_OWNER_UID and _NAME with the SIP stat; rc 1 = unreadable or a value of no known shape
brew_system_owner_of() {
    local out
    out="$(/usr/bin/stat -f '%u %Su' -- "$1" 2>/dev/null)" || return 1
    BREW_SYS_OWNER_UID="${out%% *}" BREW_SYS_OWNER_NAME="${out#* }"
    [[ $BREW_SYS_OWNER_UID =~ $BREW_SYS_UID_RE ]] && [[ $BREW_SYS_OWNER_NAME =~ $BREW_SYS_NAME_RE ]]
}

# ^ invariant brew_system_name_uid NAME sets REPLY = the UniqueID of the local account NAME (dscl, local node only); rc 1 = none
brew_system_name_uid() {
    local out
    REPLY=""
    if ! [[ $1 =~ $BREW_SYS_NAME_RE ]]; then return 1; fi
    out="$(/usr/bin/dscl . -read "/Users/$1" UniqueID 2>/dev/null)" || return 1
    case "$out" in "UniqueID: "*) REPLY="${out#UniqueID: }" ;; *) return 1 ;; esac
    # ^ coupled lib/platform/dscl.sh:DSCL_NOBODY_ID; stage 1 runs before dscl.sh and any Homebrew timeout => the -2 mapping, not sys_dscl_ids (review F10)
    if [ "$REPLY" = -2 ]; then REPLY=4294967294; fi
    [[ $REPLY =~ $BREW_SYS_UID_RE ]]
}

# ^ invariant brew_system_record_ok ROOT; rc 0 = the record is protected, mode 600 and reads; rc 1 = no record; rc 2 sets REPLY
brew_system_record_ok() {
    local f="$1$BREW_SYS_VAR_REL/brew-owner"
    if [ ! -e "$f" ] && [ ! -L "$f" ]; then return 1; fi
    if ! brew_system_path_ok "$f" f; then REPLY="the owner record is not protected: $REPLY"; return 2; fi
    if [ "${BREW_SYS_LS_MODE:0:10}" != -rw------- ]; then REPLY="the owner record $f is not mode 600"; return 2; fi
    if ! brew_system_record_read "$f"; then REPLY="the owner record $f cannot be used"; return 2; fi
}

# ^ invariant brew_system_owner_check ROOT ARGS...; rc 0 sets BREW_SYS_UID and _NAME; rc 2 = refused (usage), rc 1 = a machine problem; REPLY = why
# ^ security nothing below the prefix runs here; stat, dscl and ls are SIP programs
brew_system_owner_check() {
    local root="$1" fu="" ru="" rp="" rn=none rc=0
    shift
    BREW_SYS_UID="" BREW_SYS_NAME=""
    brew_system_flag "$@" || { REPLY="--trust-homebrew-owner needs one local account name; nothing changed"; return 2; }
    brew_system_owner_of "$BREW_SYS_PREFIX/bin" || { REPLY="cannot read the owner of $BREW_SYS_PREFIX/bin; nothing changed"; return 1; }
    if [ -n "$BREW_SYS_FLAG" ]; then
        brew_system_name_uid "$BREW_SYS_FLAG" || { REPLY="--trust-homebrew-owner: no local account $BREW_SYS_FLAG; nothing changed"; return 2; }
        fu="$REPLY"
    fi
    brew_system_record_ok "$root" || rc=$?
    case "$rc" in
        0) ru="$BREW_SYS_REC_UID" rp="$BREW_SYS_REC_PREFIX" rn="$BREW_SYS_REC_NAME (uid $BREW_SYS_REC_UID)" ;;
        1) ;;
        *) REPLY="$REPLY; nothing changed" && return 1 ;;
    esac
    if ! brew_system_decide "$BREW_SYS_OWNER_UID" "$BREW_SYS_FLAG" "$fu" "$ru" "$rp" "$BREW_SYS_PREFIX"; then
        REPLY="--system on macOS needs --trust-homebrew-owner <account>: $BREW_SYS_PREFIX belongs to $BREW_SYS_OWNER_NAME (uid $BREW_SYS_OWNER_UID), and the record names $rn; that account can then act as root through the Homebrew tools; nothing changed"
        return 2
    fi
    BREW_SYS_UID="$BREW_SYS_OWNER_UID" BREW_SYS_NAME="$BREW_SYS_OWNER_NAME"
}

# ^ invariant rc 0 = the Homebrew bash and the GNU ls and readlink stage 2 judges with are protected, and the bash is 4.4 or newer; rc 1 sets REPLY
# ^ order every path is judged before brew_bash_ok runs the first Homebrew program
brew_system_chain_ok() {
    local p="$BREW_SYS_PREFIX" v
    for v in "$p/bin/bash:x" "$p/opt/coreutils/libexec/gnubin:d" "$p/opt/coreutils/libexec/gnubin/ls:x" "$p/opt/coreutils/libexec/gnubin/readlink:x"; do
        if ! brew_system_path_ok "${v%:*}" "${v##*:}"; then REPLY="the Homebrew prefix is not protected: $REPLY; nothing changed"; return 1; fi
    done
    if ! brew_bash_ok "$p/bin/bash"; then
        REPLY="$p/bin/bash is not bash 4.4 or newer; as $BREW_SYS_NAME: brew upgrade bash; nothing changed"
        return 1
    fi
}

# ^ invariant brew_system_reexec SELF ARGS... never returns; it execs the judged Homebrew bash with the clean environment, or exits with the refusal
# ^ coupled bin/git-secret-guard stage 0 builds the same environment for /bin/bash; lib/install/install_system_start.sh:sys_env_verdict checks it
brew_system_reexec() {
    local self="$1" root="" v rc=0 path home
    local -a seam=()
    shift
    if [ "$EUID" -ne 0 ]; then root="${GSG_SYSTEM_TEST_ROOT:-}"; fi
    brew_system_prefix || { printf '%s: %s\n' "$GSG_NAME" "$REPLY" >&2; exit 1; }
    brew_system_owner_of "$BREW_SYS_PREFIX/bin" || { printf '%s: cannot read the owner of %s/bin; nothing changed\n' "$GSG_NAME" "$BREW_SYS_PREFIX" >&2; exit 1; }
    brew_system_missing
    if [ -n "$REPLY" ]; then
        printf '%s: --system needs Homebrew formulae: %s; as %s: brew install %s; nothing changed\n' "$GSG_NAME" "$REPLY" "$BREW_SYS_OWNER_NAME" "$REPLY" >&2
        exit 1
    fi
    brew_system_owner_check "$root" "$@" || { rc=$?; printf '%s: %s\n' "$GSG_NAME" "$REPLY" >&2; exit "$rc"; }
    brew_system_chain_ok || { printf '%s: %s\n' "$GSG_NAME" "$REPLY" >&2; exit 1; }
    brew_system_dirs "$BREW_SYS_PREFIX"
    path="$BREW_SYS_PATH" home="$root$BREW_SYS_VAR_REL/home"
    if [ -n "$root" ]; then
        path="${GSG_SYSTEM_TEST_PATH:-$path}"
        for v in GSG_SYSTEM_TEST_ROOT GSG_SYSTEM_TEST_PATH GIT_CONFIG_SYSTEM GSG_SYSTEM_TEST_FAIL_AT GSG_TOOLS_BASE_URL GSG_TOOLS_LOCK; do
            if [ -n "${!v+x}" ]; then seam[${#seam[@]}]="$v=${!v}"; fi
        done
    fi
    cd / || exit 1
    exec /usr/bin/env -i GSG_SYSTEM_CLEAN=1 LC_ALL=C PATH="$path" HOME="$home" GSG_SYSTEM_CALLER_TMPDIR="${GSG_SYSTEM_CALLER_TMPDIR-}" \
        ${TERM:+"TERM=$TERM"} ${NO_COLOR+"NO_COLOR=$NO_COLOR"} ${seam[0]+"${seam[@]}"} "$BREW_SYS_PREFIX/bin/bash" --norc --noprofile -- "$self" "$@"
    exit 1
}
