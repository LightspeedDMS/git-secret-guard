# shellcheck shell=bash

if ! declare -F gsg_is_windows >/dev/null; then
    printf 'lib/core/llm-locate.sh: lib/core/common.sh must be sourced first\n' >&2
    return 1
fi

llm_locate_absolute() {
    case "$1" in
        /*) return 0 ;;
        [A-Za-z]:[\\/]* | \\\\*) [ "$windows" -eq 1 ]; return "$?" ;;
    esac
    return 1
}

llm_locate_physical_dir() (
    local dir="$1"
    if [ "$windows" -eq 1 ] && [[ $dir != /* ]]; then dir="${dir//\\//}"; fi
    [ -d "$dir" ] || return 1
    CDPATH='' cd -P -e -- "$dir" && pwd -P && printf x || return 2
)

llm_locate_comparison() {
    local comparison_path="$1" parent="${2:-}"
    REPLY="$1"
    if [ "$windows" -eq 1 ]; then
        # ^ external cygpath -m -l follows the final link before llm_locate_candidate can check the hop
        if [ -n "$parent" ]; then comparison_path="${parent%/}/"; fi
        REPLY="$(/usr/bin/cygpath -m -l -- "$comparison_path")" || return 1
        if [ -n "$parent" ]; then REPLY="${REPLY%/}/${1##*/}"; fi
        REPLY="${REPLY,,}"
    fi
}

llm_locate_inside() {
    local root ancestor
    for root in "${roots[@]}"; do
        case "$1" in "$root" | "${root%/}/"*) return 0 ;; esac
    done
    # ^ security a Unix volume may ignore case and report different spellings for the same directory
    if [ "$windows" -eq 0 ] && [ "${#roots[@]}" -gt 0 ]; then
        ancestor="$1"
        while [[ $ancestor == */?* ]]; do
            for root in "${roots[@]}"; do
                if [ "$ancestor" -ef "$root" ]; then return 0; fi
            done
            ancestor="${ancestor%/*}"
        done
    fi
    return 1
}

llm_locate_refuse() {
    REPLY="${1//[[:cntrl:]]/?} $2"
    return 2
}

llm_locate_primary_group_accounts() {
    local account count=0 owner_seen=0 shared=0 max_accounts=65536
    while IFS= read -r account || [ -n "$account" ]; do
        count=$((count + 1))
        [ "$count" -le "$max_accounts" ] && gsg_re "$account" "$passwd_re" || return 2
        if [ "${BASH_REMATCH[1]}" = "$login" ] && [ "${BASH_REMATCH[2]}" = "$owner" ]; then
            [ "$owner_seen" -eq 0 ] && [ "${BASH_REMATCH[3]}" = "$gid" ] || return 2
            owner_seen=1
        elif [ "${BASH_REMATCH[3]}" = "$gid" ]; then
            shared=1
        fi
    done
    [ "$owner_seen" -eq 1 ] || return 2
    return "$shared"
}

# ^ invariant rc 0 means private, rc 1 means shared or non-primary, rc 2 means unverified
llm_locate_private_group() {
    local owner="$1" gid="$2" account group login primary_gid members
    local passwd_re='^([^:[:cntrl:]]+):[^:]*:([0-9]+):([0-9]+):[^:]*:[^:]*:[^:]*$'
    local group_re='^[^:[:cntrl:]]+:[^:]*:([0-9]+):([^:[:cntrl:]]*)$'
    local -a lookup_status
    # ^ security pin getent and restrict NSS to local files
    account="$(/usr/bin/getent -s files passwd "$owner" 2>/dev/null)" || return 2
    [[ $account != *$'\n'* ]] && gsg_re "$account" "$passwd_re" && [ "${BASH_REMATCH[2]}" = "$owner" ] || return 2
    login="${BASH_REMATCH[1]}" primary_gid="${BASH_REMATCH[3]}"
    group="$(/usr/bin/getent -s files group "$gid" 2>/dev/null)" || return 2
    [[ $group != *$'\n'* ]] && gsg_re "$group" "$group_re" && [ "${BASH_REMATCH[1]}" = "$gid" ] || return 2
    members="${BASH_REMATCH[2]}"
    [ "$gid" = "$primary_gid" ] && [[ -z $members || $members = "$login" ]] || return 1

    /usr/bin/getent -s files passwd 2>/dev/null | llm_locate_primary_group_accounts
    lookup_status=("${PIPESTATUS[@]}")
    [ "${lookup_status[0]}" -eq 0 ] || return 2
    return "${lookup_status[1]}"
}

llm_locate_trust() {
    local path="$1" metadata mode owner gid group_rc
    local metadata_re='^([d-][rwxstST-]{9})[+.@]?[[:blank:]]+[0-9]+[[:blank:]]+([0-9]+)[[:blank:]]+([0-9]+)[[:blank:]]'
    # ^ security the directory of a candidate may plant utilities on PATH; read permission data with the system ls
    if ! metadata="$(LC_ALL=C /bin/ls -ldn "$path" 2>/dev/null)" || ! gsg_re "$metadata" "$metadata_re"; then
        llm_locate_refuse "$path" "has unreadable ownership or permissions"
        return "$?"
    fi
    mode="${BASH_REMATCH[1]}" owner="${BASH_REMATCH[2]}" gid="${BASH_REMATCH[3]}"
    if [ "$owner" != 0 ] && [ "$owner" != "$EUID" ]; then
        llm_locate_refuse "$path" "is owned by uid $owner"
        return "$?"
    fi
    if [ "${mode:8:1}" = w ]; then
        llm_locate_refuse "$path" "is world-writable"
        return "$?"
    fi
    if [ "${mode:5:1}" = w ]; then
        if [ "$GSG_UNAME_S" != Linux ]; then
            llm_locate_refuse "$path" "is group-writable (group privacy cannot be determined on this platform)"
            return "$?"
        fi
        group_rc=0
        llm_locate_private_group "$owner" "$gid" || group_rc=$?
        case "$group_rc" in
            0) return 0 ;;
            1) llm_locate_refuse "$path" "is group-writable by a shared or non-primary group" ;;
            *) llm_locate_refuse "$path" "is group-writable by a group that cannot be checked" ;;
        esac
        return "$?"
    fi
}

llm_locate_candidate() {
    local original="$1" path="$1" dir="${1%/*}" target hop checked_dir=""
    dir="${dir:-/}"
    for ((hop = 0; hop <= 40; hop++)); do
        if ! llm_locate_comparison "$path" "$dir" 2>/dev/null; then
            llm_locate_refuse "$path" "cannot be compared"
            return "$?"
        fi
        if llm_locate_inside "$REPLY"; then
            llm_locate_refuse "$path" "is inside the repository"
            return "$?"
        fi
        if [ ! -L "$path" ]; then
            if [ "$windows" -eq 0 ] && [ -f "$path" ]; then
                llm_locate_trust "$path" || return 2
                if [ "$dir" != "$checked_dir" ]; then llm_locate_trust "$dir" || return 2; fi
            fi
            # ^ external Git for Windows can report a regular npm batch shim as non-executable
            if [[ ! -f $path || ( ! -x $path && ( $windows -eq 0 || ${path,,} != *.cmd ) ) ]]; then
                llm_locate_refuse "$path" "is not a regular executable file"
                return "$?"
            fi
            REPLY="$path"
            return 0
        fi
        if [ "$hop" -eq 40 ]; then break; fi
        if [ "$windows" -eq 0 ] && [ "$dir" != "$checked_dir" ]; then
            llm_locate_trust "$dir" || return 2
            checked_dir="$dir"
        fi
        # ^ security a link target can end in a newline; the sentinel preserves it during command substitution
        if ! target="$(/usr/bin/readlink "$path" 2>/dev/null && printf x)"; then
            llm_locate_refuse "$path" "cannot be read as a link"
            return "$?"
        fi
        target="${target%$'\nx'}"
        if [ "$windows" -eq 1 ]; then target="${target//\\//}"; fi
        if ! llm_locate_absolute "$target"; then target="${dir%/}/$target"; fi
        if [ "${target%/*}" != "$dir" ]; then
            if ! dir="$(llm_locate_physical_dir "${target%/*}/" 2>/dev/null)"; then
                llm_locate_refuse "$target" "cannot be resolved"
                return "$?"
            fi
            dir="${dir%$'\nx'}"
        fi
        path="${dir%/}/${target##*/}"
    done
    llm_locate_refuse "link chain of $original" "is longer than 40 links"
}

llm_locate_in_dir() {
    local dir="$1" physical name candidate rc=0
    llm_locate_absolute "$dir" || return 1
    physical="$(llm_locate_physical_dir "$dir" 2>/dev/null)" || rc=$?
    if [ "$rc" -eq 1 ]; then return 1; fi
    if [ "$rc" -ne 0 ]; then
        llm_locate_refuse "$dir" "cannot be resolved"
        return "$?"
    fi
    physical="${physical%$'\nx'}"
    if ! llm_locate_comparison "$physical" 2>/dev/null; then
        llm_locate_refuse "$dir" "cannot be compared"
        return "$?"
    fi
    if llm_locate_inside "$REPLY"; then return 1; fi
    if [ "$windows" -eq 0 ] && [ ! -x "$physical" ]; then
        llm_locate_refuse "$physical" "cannot be searched"
        return "$?"
    fi
    for name in "${LLM_CLI_NAMES[@]}"; do
        candidate="${physical%/}/$name"
        if [ -e "$candidate" ] || [ -L "$candidate" ]; then
            llm_locate_candidate "$candidate"
            return "$?"
        fi
    done
    return 1
}

# ^ invariant llm_locate_describe NAME = the adapter's descriptor fills the caller's local LLM_CLI_* variables; rc 1 = none registered
# ^ coupled the one dispatch table over adapters; a new adapter adds one arm here, llm_locate and llm_adapter_display (llm-settings.sh) both go through it
llm_locate_describe() {
    local rc=0
    case "$1" in
        claude) declare -F llm_cli_claude_describe >/dev/null && llm_cli_claude_describe || rc=$? ;;
        *) rc=1 ;;
    esac
    return "$rc"
}

# ^ invariant rc 0 returns the path in REPLY; rc 1 or 2 returns the absence or refusal reason
llm_locate() {
    local name="${1:-}" windows=0 dir physical base rc=0
    local LLM_CLI_DISPLAY=""
    local -a roots=() LLM_CLI_NAMES=() LLM_CLI_KNOWN_DIRS=()
    if ! llm_cli_registered "$name"; then
        llm_locate_refuse "adapter '$name'" "is not registered (registered adapters: ${GSG_LLM_CLIS[*]:-none})"
        return "$?"
    fi
    shift
    # ^ security platform detection must not run a program from a directory under consideration
    if ! PATH=/usr/bin:/bin gsg_os_fill; then
        REPLY="cannot determine the operating system"
        return 2
    fi
    llm_locate_describe "$name" || rc=$?
    if [ "$rc" -ne 0 ] || [ "${#LLM_CLI_NAMES[@]}" -eq 0 ]; then
        llm_locate_refuse "adapter '$name'" "has no usable discovery descriptor"
        return "$?"
    fi
    if gsg_is_windows; then windows=1; fi
    for dir in "$@"; do
        [ -n "$dir" ] || continue
        if ! llm_locate_absolute "$dir" || ! physical="$(llm_locate_physical_dir "$dir" 2>/dev/null)" ||
            ! llm_locate_comparison "${physical%$'\nx'}" 2>/dev/null; then
            llm_locate_refuse "$dir" "cannot be resolved as a repository directory"
            return "$?"
        fi
        roots+=("$REPLY")
    done
    local path_left="${PATH:-}:"
    # ^ invariant each iteration consumes a colon and the entry before it
    while [ -n "$path_left" ]; do
        dir="${path_left%%:*}"
        path_left="${path_left#*:}"
        if [ "$windows" -eq 1 ] && [[ $dir == [A-Za-z] && $path_left == [\\/]* ]]; then
            dir+=":${path_left%%:*}"
            path_left="${path_left#*:}"
        fi
        rc=0
        llm_locate_in_dir "$dir" || rc=$?
        if [ "$rc" -ne 1 ]; then return "$rc"; fi
    done
    for dir in "${LLM_CLI_KNOWN_DIRS[@]}"; do
        case "$dir" in
            HOME/*) base="${HOME:-}" ;;
            APPDATA/*) base="${APPDATA:-}" ;;
            *) base="" ;;
        esac
        if [[ $dir != /* ]]; then
            llm_locate_absolute "$base" || continue
            # ^ coupled llm_locate_physical_dir normalizes native backslashes before entering the joined directory
            dir="${base%/}/${dir#*/}"
        fi
        rc=0
        llm_locate_in_dir "$dir" || rc=$?
        if [ "$rc" -ne 1 ]; then return "$rc"; fi
    done
    REPLY="$LLM_CLI_DISPLAY not found"
    return 1
}
