# shellcheck shell=bash

GSG_LLM_PAYLOAD_AWK="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/llm-payload.awk" || return 2

# ^ coupled with extract.awk payload keys; encode % before tab and LF
_llm_payload_key() {
    REPLY="${1//%/%25}"
    REPLY="${REPLY//$'\t'/%09}"
    REPLY="${REPLY//$'\n'/%0A}"
}

# ^ coupled with llm-payload.awk:unkey; decode %25 after %0A and %09
_llm_payload_path() {
    REPLY="${1//%0A/$'\n'}"
    REPLY="${REPLY//%09/$'\t'}"
    REPLY="${REPLY//%25/%}"
}

# ^ invariant args = private dir [-- pathspecs]; append the patch and names from the same staged trees; rc 1 on a git or write error
_llm_payload_diff() {
    local dir="$1"
    shift
    if [ "${#GSG_MERGE_TREES[@]}" -gt 0 ]; then
        staged_diff "$@" >>"$dir/patch" || return 1
    else
        _staged_git_diff ACMRT -U3 --full-index "$@" >>"$dir/patch" || return 1
    fi
    staged_new_paths "$@" >>"$dir/names" || return 1
    # ^ hazard numstat with rename detection reports 0 added and 0 removed for an identical binary rename
    _staged_git_diff ACMRT --no-renames --numstat -z "$@" >>"$dir/numstat"
}

# ^ invariant args = numstat file; sets binary[path] for entries git classifies as binary; rc 1 on a malformed record
_llm_payload_binary() {
    local rec="" path added removed tab=$'\t'
    while IFS= read -r -d '' rec; do
        [[ $rec == *"$tab"*"$tab"* ]] || return 1
        added="${rec%%"$tab"*}" path="${rec#*"$tab"}"
        removed="${path%%"$tab"*}" path="${path#*"$tab"}"
        [ -n "$path" ] || return 1
        if [ "$added" = - ] && [ "$removed" = - ]; then binary["$path"]=1; fi
    done <"$1"
    [ -z "$rec" ]
}

# ^ hazard BWK awk truncates records at NUL; escape percent first, encode NUL outside awk, and keep the raw bytes recoverable
_llm_payload_extract() (
    set -o pipefail
    local dir="$1" parents="$2"
    local -x LC_ALL=C
    local -a sed_mode=()
    gsg_os_fill || return 1
    if gsg_is_windows; then sed_mode=(-b); fi
    sed "${sed_mode[@]}" -e 's/%/%25/g' -e $'s/[^\001-\377]/%00/g' "$dir/patch" |
        GSG_EXTRACT_PAYLOAD_ROWS="$dir/rows" GSG_MERGE_PARENT_COUNT="$parents" \
        GSG_EXTRACT_SCRATCH='' GSG_EXTRACT_COUNTS='' GSG_MERGE_PATH_COUNTS='' \
        awk -v BINMODE=3 -v payload=1 -f "$GSG_EXTRACT_AWK"
)

# ^ invariant args = fresh absolute dir under hook work dir; rc 0 sets LLM_PAYLOAD_CANDIDATES before HEAD allow lookup; rc 1 no payload
# ^ invariant rc 2 = the private folder cannot be made (scratch, unavailable:local); any later failure is rc 1
llm_payload_collect() {
    local LC_ALL=C dir="$1" parents=0 kind key path="" n complete=0
    local -A added=() names=() binary=() selected=() lfs=()
    LLM_PAYLOAD_CANDIDATES=0
    (umask 077 && mkdir -- "$dir") || return 2
    if [ "${#GSG_EXCLUDES[@]}" -eq 0 ]; then
        _llm_payload_diff "$dir" 2>"$dir/git-errors" || return 1
    else
        # ^ why excludes alone, not exempt_extract_tree's forced ignore-file pass; a HEAD pattern matching it keeps it out of the payload
        _llm_payload_diff "$dir" -- "${GSG_EXCLUDES[@]}" 2>"$dir/git-errors" || return 1
    fi
    if [ "${#GSG_MERGE_TREES[@]}" -gt 0 ]; then parents=$(("${#GSG_MERGE_TREES[@]}" + 1)); fi
    _llm_payload_extract "$dir" "$parents" 2>"$dir/parse-errors" || return 1
    rm -- "$dir/patch" || return 1
    LC_ALL=C awk '/^A\t/ { print substr($0, 3) }' "$dir/rows" >"$dir/active" &&
        LC_ALL=C awk '/^C\t/ || $0 == "S"' "$dir/rows" >"$dir/added" || return 1
    _llm_payload_binary "$dir/numstat" || return 1
    while IFS=$'\t' read -r kind n key; do
        if [ "$kind" = S ]; then complete=1; break; fi
        [[ $kind = C && $n =~ ^[1-9][0-9]*$ && -n $key ]] || return 1
        _llm_payload_path "$key"
        added["$REPLY"]="$n"
        selected["$REPLY"]=1
    done <"$dir/added"
    [ "$complete" -eq 1 ] || return 1
    while IFS= read -r -d '' path; do
        [ -n "$path" ] || return 1
        names["$path"]=1 selected["$path"]=1
    done <"$dir/names"
    [ -z "$path" ] || return 1
    _lfs_staged_blobs "$dir/metadata" selected 2>>"$dir/git-errors" &&
        _lfs_find_pointers "$dir/metadata" 2>>"$dir/git-errors" || return 1
    for path in "${LFS_P_PATHS[@]}"; do lfs["$path"]=1; done
    for path in "${!selected[@]}"; do
        if [ -n "${binary[$path]:-}${lfs[$path]:-}" ] || llm_allow_builtin_skip "$path"; then
            unset 'selected[$path]'
            continue
        fi
        LLM_PAYLOAD_CANDIDATES=$((LLM_PAYLOAD_CANDIDATES + ${added[$path]:-0} + ${names[$path]:-0}))
    done
    {
        while IFS=$'\t' read -r kind n key; do
            if [ "$kind" = S ]; then break; fi
            _llm_payload_path "$key"
            if [ -n "${selected[$REPLY]:-}" ]; then printf 'file\t%s\n' "$key" || return 1; fi
        done <"$dir/added"
        while IFS= read -r -d '' path; do
            if [ -n "${selected[$path]:-}" ]; then
                _llm_payload_key "$path"
                printf 'path\t%s\n' "$REPLY" || return 1
            fi
        done <"$dir/names"
    } >"$dir/candidates" || return 1
    printf '%d\n' "$parents" >"$dir/parents"
}

# ^ invariant args = collected dir; rc 0 writes the offline context tree before HEAD allow lookup; rc 1 no prepared scope
# ^ invariant rc 2 = its folder or empty scratch files cannot be made (unavailable:local); a bad parents file or awk failure is rc 1
llm_payload_context() (
    local LC_ALL=C dir="$1" windows=0 macos=0 parents
    umask 077 || return 2
    read -r parents <"$dir/parents" || return 1
    mkdir -- "$dir/context" || return 2
    : >"$dir/local-failed" && : >"$dir/positions" || return 2
    if gsg_is_windows; then
        windows=1
    elif gsg_os_fill && [ "$GSG_UNAME_S" = Darwin ]; then
        macos=1
    fi
    if [ "$parents" -eq 0 ]; then
        LP_DIR="$dir" _llm_payload_awk -v phase=context -v windows="$windows" -v macos="$macos" \
            "$dir/rows" 2>"$dir/context-errors" || return 1
        [ -s "$dir/context-complete" ] || return 1
    fi
    : >"$dir/prepared"
)

# ^ invariant args = collected dir after HEAD allow lookup; stdout = outbound class and name selection; rc 1 on invalid input or a write error
_llm_payload_select() {
    local kind key path class
    local -A skipped=() checked=()
    while IFS=$'\t' read -r kind key; do
        # ^ coupled lib/audit/llm_payload.sh writes kind message for a commit message; the hook never does, no allow glob reaches it
        if [ "$kind" = message ]; then
            printf 'code\t%s\n' "$key" || return 1
            continue
        fi
        _llm_payload_path "$key"
        path="$REPLY"
        if [ -z "${checked[$path]:-}" ]; then
            checked["$path"]=1
            if llm_allow_is_skipped "$path"; then skipped["$path"]=1; fi
        fi
        if [ -n "${skipped[$path]:-}" ]; then continue; fi
        case "$kind" in
            file)
                class=code
                if llm_allow_is_settings "$path"; then class=settings; fi
                printf '%s\t%s\n' "$class" "$key" || return 1 ;;
            path) printf 'path\t%s\n' "$key" || return 1 ;;
            *) return 1 ;;
        esac
    done <"$1/candidates"
}

# ^ invariant args = awk settings and inputs; extract.awk supplies the one shell quoting routine
# ^ invariant byte ranges and lengths require C even with UTF-8 LANG and no exported LC_ALL in the caller
_llm_payload_awk() {
    LC_ALL=C awk -v BINMODE=3 -v payload_aux=1 -f "$GSG_LLM_PAYLOAD_AWK" -f "$GSG_EXTRACT_AWK" "$@"
}

# ^ invariant args = one literal; stdout = exactly its C3 wire bytes without an added newline; rc 1 on error
llm_payload_wire_text() (
    set -o pipefail
    printf '%s.' "$1" | _llm_payload_awk -v phase=literal
)

# ^ invariant args = hits NUL pairs, failed NUL paths, dir; rc 1 on invalid input
# ^ security HITS lists every line of each finding's range; unknown end line => list the path in FAILED to withhold all context
_llm_payload_results() {
    local path="" line
    : >"$3/failed" || return 1
    {
        while IFS= read -r -d '' path; do
            [ -n "$path" ] || return 1
            IFS= read -r -d '' line || return 1
            [[ $line =~ ^[1-9][0-9]*$ ]] || return 1
            _llm_payload_key "$path"
            printf '%s\t%s\n' "$REPLY" "$line" || return 1
        done
    } <"$1" >"$3/hits" || return 1
    [ -z "$path" ] || return 1
    {
        while IFS= read -r -d '' path; do
            [ -n "$path" ] || return 1
            _llm_payload_key "$path"
            printf '%s\n' "$REPLY" || return 1
        done
    } <"$2" >>"$3/failed" || return 1
    [ -z "$path" ]
}

# ^ security args = header text, body text, new block; draw a 128-bit token from stdin until absent from the payload; rc 1 after 8 collisions or an error
_llm_payload_block() {
    local LC_ALL=C token i angle='<'
    for ((i = 0; i < 8; i++)); do
        token="$(od -An -N16 -tx1)" || return 1
        token="${token//[[:space:]]/}"
        [[ $token =~ ^[a-f0-9]{32}$ ]] || return 1
        if [[ $1$2 == *"$token"* ]]; then continue; fi
        printf '%sDATA-%s>>>>\n%s%s%sEND-DATA-%s>>>>\n' "$angle$angle$angle" "$token" "$1" "$2" \
            "$angle$angle$angle" "$token" >"$3"
        return "$?"
    done
    return 1
}

# ^ invariant args = prepared dir, hit NUL pairs, failed NUL paths; rc 0 writes block.N and chunk-count; rc 1 never send any output
llm_payload_render() (
    local -x LC_ALL=C
    local dir="$1" parents count i header body
    set -o pipefail
    umask 077 || return 1
    [ -f "$dir/prepared" ] && [ ! -e "$dir/chunk-count" ] && read -r parents <"$dir/parents" || return 1
    if ! {
        _llm_payload_results "$2" "$3" "$dir" &&
            _llm_payload_select "$dir" >"$dir/selection" &&
            llm_allow_descriptions_header | _llm_payload_awk -v phase=header >"$dir/header" &&
            LP_DIR="$dir" _llm_payload_awk -v phase=render -v parents="$parents" "$dir/rows"
    } 2>"$dir/render-errors"; then
        printf '%s\n' 'git-secret-guard: internal error: LLM payload rendering failed' >&2
        return 1
    fi
    read -r count <"$dir/chunk-count" && [[ $count =~ ^[0-9]+$ ]] || return 1
    header="$(<"$dir/header")"
    if [ -n "$header" ]; then header+=$'\n'; fi
    for ((i = 1; i <= count; i++)); do
        # ^ security NUL cannot appear in wire text; EOF after the terminal LF is the only complete chunk
        if IFS= read -r -d '' body <"$dir/body.$i"; then return 1; fi
        [[ $body == *$'\n' ]] || return 1
        _llm_payload_block "$header" "$body" "$dir/block.$i" </dev/urandom || return 1
    done
)
