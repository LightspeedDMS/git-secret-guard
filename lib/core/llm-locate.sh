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

llm_locate_trust() {
    local path="$1" metadata mode owner
    local metadata_re='^([d-][rwxstST-]{9})[+.@]?[[:blank:]]+[0-9]+[[:blank:]]+([0-9]+)[[:blank:]]'
    # ^ security the directory of a candidate may plant utilities on PATH; read permission data with the system ls
    if ! metadata="$(LC_ALL=C /bin/ls -ldn "$path" 2>/dev/null)" || ! gsg_re "$metadata" "$metadata_re"; then
        llm_locate_refuse "$path" "has unreadable ownership or permissions"
        return "$?"
    fi
    mode="${BASH_REMATCH[1]}" owner="${BASH_REMATCH[2]}"
    if [ "$owner" != 0 ] && [ "$owner" != "$EUID" ]; then
        llm_locate_refuse "$path" "is owned by uid $owner"
        return "$?"
    fi
    if [ "${mode:5:1}" = w ]; then
        llm_locate_refuse "$path" "is group-writable"
        return "$?"
    fi
    if [ "${mode:8:1}" = w ]; then
        llm_locate_refuse "$path" "is world-writable"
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

# ^ invariant rc 0 returns the path in REPLY; rc 1 or 2 returns the absence or refusal reason
llm_locate() {
    local name="${1:-}" adapter registered=0 windows=0 dir physical base rc=0
    local LLM_CLI_DISPLAY=""
    local -a roots=() LLM_CLI_NAMES=() LLM_CLI_KNOWN_DIRS=()
    for adapter in "${GSG_LLM_CLIS[@]}"; do
        if [ "$name" = "$adapter" ]; then registered=1; break; fi
    done
    if [ "$registered" -eq 0 ]; then
        llm_locate_refuse "adapter '$name'" "is not registered (registered adapters: ${GSG_LLM_CLIS[*]:-none})"
        return "$?"
    fi
    shift
    # ^ security platform detection must not run a program from a directory under consideration
    if ! PATH=/usr/bin:/bin gsg_os_fill; then
        REPLY="cannot determine the operating system"
        return 2
    fi
    case "$name" in
        claude) declare -F llm_cli_claude_describe >/dev/null && llm_cli_claude_describe || rc=$? ;;
        *) rc=1 ;;
    esac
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
