# shellcheck shell=bash
# ^ see doc:llm-scan.md; contract C2 of #132, HEAD's .sensitive-info-allow and the bash-side filters
# ^ security only HEAD counts => llm_allow_load fills the LLM_ALLOW_* tables through exempt_head_blob, a commit cannot allow itself
# ^ invariant KIND = file (a row path) or paths (a new-name row) => an ordinary glob never matches paths, :paths only matches paths

# ^ invariant llm_allow_load WORKDIR CATALOGUE rc 0 = tables filled, 1 = blocked and said; needs core/common.sh and scan/exempt.sh
# ^ invariant llm_allow_parse FILE CATALOGUE rc 1 = every bad line named on stderr; lookups rc 0 = yes, never print

# ^ invariant lookups = is_settings PATH, builtin_skip PATH, is_skipped PATH, rule_covers FIELD RULE, drop_star PATH KIND RULE, org_drop RULE VALUE
# ^ invariant lookups = drop_literal PATH KIND VALUE ROW, desc_verify LINE PATH KIND RULE, llm_glob_match GLOB PATH KIND, descriptions_header prints
# ^ invariant lookups = builtin_owner PATH KIND RULE CODE VALUE ROW; rc 2 = a regex cannot compile

GSG_LLM_ALLOW_FILE=.sensitive-info-allow
GSG_LLM_ALLOW_MAX_LINES=1000
GSG_LLM_ALLOW_HEADER_MAX=16384

# ^ invariant every settings and skip pattern is written **/<pattern> => it applies at any depth; the lists are the one copy of C2
GSG_LLM_BUILTIN_SETTINGS=('**/*.tfvars' '**/*.auto.tfvars' '**/*.tfvars.json' '**/values*.yaml' '**/values*.yml' '**/global.yaml' '**/configs/**' '**/overlays/*/**')
GSG_LLM_BUILTIN_SKIP=('**/package-lock.json' '**/yarn.lock' '**/pnpm-lock.yaml' '**/go.sum' '**/Cargo.lock' '**/poetry.lock' '**/Gemfile.lock' '**/composer.lock' '**/*.min.js' '**/*.min.css')
# ^ invariant owner files = exact root paths compared byte for byte, never globs; see doc:llm-allow.md#walkthrough; #145
GSG_LLM_BUILTIN_OWNERS=(CODEOWNERS .github/CODEOWNERS .gitlab/CODEOWNERS docs/CODEOWNERS)
GSG_LLM_BUILTIN_OWNERS_FIELD=T1589
# ^ invariant a retired rule id or code is a known field => an old entry parses; _la_allow_value never stores it, it allows nothing
GSG_LLM_RETIRED_RULES=(conduct-unprofessional)

LLM_ALLOW_SPLIT=()
LLM_ALLOW_PATTERN=""
# ^ invariant the A_ arrays run in parallel, one slot per [allow] entry => A_KIND = lit, star or desc
LLM_ALLOW_SETTINGS=()
LLM_ALLOW_SKIP=()
LLM_ALLOW_ORG_KIND=()
LLM_ALLOW_ORG_VALUE=()
LLM_ALLOW_A_LINE=()
LLM_ALLOW_A_FIELD=()
LLM_ALLOW_A_GLOB=()
LLM_ALLOW_A_KIND=()
LLM_ALLOW_A_VALUE=()
LLM_ALLOW_DESC_HEADER=""
LLM_ALLOW_CAT_ID=()
LLM_ALLOW_CAT_CODE=()

# ^ invariant _la_split TEXT sets LLM_ALLOW_SPLIT = the "/" parts, empty parts kept; the loop ends as each pass shortens rest
_la_split() {
    local rest="$1"
    LLM_ALLOW_SPLIT=()
    while :; do
        if [[ $rest == */* ]]; then
            LLM_ALLOW_SPLIT+=("${rest%%/*}")
            rest="${rest#*/}"
        else
            LLM_ALLOW_SPLIT+=("$rest")
            break
        fi
    done
}

# ^ security _la_is WORD LIST... rc 0 = WORD equals one item, byte for byte => grammar tokens never go through case = a caller's nocasematch cannot change them
_la_is() {
    local word="$1" item
    shift
    for item in "$@"; do
        if [ "$word" = "$item" ]; then return 0; fi
    done
    return 1
}

# ^ invariant llm_glob_valid GLOB [PATHS_OK]; rc 0 = well formed, 1 = malformed; :paths is well formed only with PATHS_OK=1
llm_glob_valid() {
    local LC_ALL=C glob="$1" paths_ok="${2:-0}" seg i
    if [ "$glob" = ":paths" ]; then [ "$paths_ok" = 1 ]; return; fi
    if [ -z "$glob" ] || [[ $glob == /* || $glob == *[[:cntrl:]]* ]]; then return 1; fi
    _la_split "$glob"
    for ((i = 0; i < ${#LLM_ALLOW_SPLIT[@]}; i++)); do
        seg="${LLM_ALLOW_SPLIT[i]}"
        case "$seg" in '' | . | ..) return 1 ;; esac
        if [[ $seg == *'**'* && $seg != '**' ]]; then return 1; fi
    done
}

# ^ security every byte of a glob segment except * and ? is escaped => extglob, nocasematch and [ ] never make a glob match more than written
_la_segment_pattern() {
    local LC_ALL=C seg="$1" c i
    LLM_ALLOW_PATTERN=""
    for ((i = 0; i < ${#seg}; i++)); do
        c="${seg:i:1}"
        case "$c" in
            '*' | '?') LLM_ALLOW_PATTERN+="$c" ;;
            *) LLM_ALLOW_PATTERN+="\\$c" ;;
        esac
    done
}

# ^ perf a glob is compiled once per process, keyed "g:"+text => lookups never split or escape a glob again; the path is split once per path
declare -A LLM_ALLOW_COFF=() LLM_ALLOW_CN=() LLM_ALLOW_CFIXED=()
LLM_ALLOW_CSEGS=()
LLM_ALLOW_PSEG=("")
LLM_ALLOW_PSEG_OF=""

_la_compile() {
    local seg fixed=0 key="g:$1" i n
    local -a parts=()
    if [ -n "${LLM_ALLOW_CN[$key]+x}" ]; then return 0; fi
    _la_split "$1"
    parts=("${LLM_ALLOW_SPLIT[@]}")
    n=${#parts[@]}
    LLM_ALLOW_COFF[$key]=${#LLM_ALLOW_CSEGS[@]}
    for ((i = 0; i < ${#parts[@]}; i++)); do
        seg="${parts[i]}"
        if [ "$seg" = '**' ]; then
            # ^ invariant a ** after another segment and last = one or more segments => compiled as * followed by **, counted in fixed and n
            if [ "$i" -gt 0 ] && [ "$i" -eq "$((${#parts[@]} - 1))" ]; then
                LLM_ALLOW_CSEGS+=('*')
                fixed=$((fixed + 1))
                n=$((n + 1))
            fi
            LLM_ALLOW_CSEGS+=('**')
        else
            fixed=$((fixed + 1))
            _la_segment_pattern "$seg"
            LLM_ALLOW_CSEGS+=("$LLM_ALLOW_PATTERN")
        fi
    done
    LLM_ALLOW_CN[$key]=$n
    LLM_ALLOW_CFIXED[$key]=$fixed
}

_la_set_path() {
    if [ "$LLM_ALLOW_PSEG_OF" = "$1" ]; then return 0; fi
    _la_split "$1"
    LLM_ALLOW_PSEG=("${LLM_ALLOW_SPLIT[@]}")
    LLM_ALLOW_PSEG_OF="$1"
}

# ^ perf no ** = exact segment count and a linear compare, last segment first; with ** = count bound first, the DP stops once no state is reachable
# ^ invariant _la_try GLOB matches the path of _la_set_path; the caller has set LC_ALL=C and switched nocasematch off
_la_try() {
    local key="g:$1" off n fixed pn="${#LLM_ALLOW_PSEG[@]}" i j g nv carry any
    local -a reach=()
    _la_compile "$1"
    off="${LLM_ALLOW_COFF[$key]}" n="${LLM_ALLOW_CN[$key]}" fixed="${LLM_ALLOW_CFIXED[$key]}"
    if [ "$fixed" -eq 0 ]; then return 0; fi
    if [ "$pn" -lt "$fixed" ]; then return 1; fi
    if [ "$fixed" -eq "$n" ]; then
        if [ "$n" -ne "$pn" ]; then return 1; fi
        for ((i = n - 1; i >= 0; i--)); do
            # shellcheck disable=SC2254 # the pattern is built by _la_segment_pattern with every literal byte escaped
            case "${LLM_ALLOW_PSEG[i]}" in ${LLM_ALLOW_CSEGS[off + i]}) ;; *) return 1 ;; esac
        done
        return 0
    fi
    g="${LLM_ALLOW_CSEGS[off + n - 1]}"
    if [ "$g" != '**' ]; then
        # shellcheck disable=SC2254 # the pattern is built by _la_segment_pattern with every literal byte escaped
        case "${LLM_ALLOW_PSEG[pn - 1]}" in $g) ;; *) return 1 ;; esac
    fi
    reach=(1)
    for ((j = 1; j <= pn; j++)); do reach[j]=0; done
    for ((i = 0; i < n; i++)); do
        g="${LLM_ALLOW_CSEGS[off + i]}"
        any=0
        if [ "$g" = '**' ]; then
            carry=0
            for ((j = 0; j <= pn; j++)); do
                if [ "${reach[j]}" = 1 ]; then carry=1; fi
                reach[j]="$carry"
            done
            any="$carry"
        else
            for ((j = pn - 1; j >= 0; j--)); do
                nv=0
                if [ "${reach[j]}" = 1 ]; then
                    # shellcheck disable=SC2254 # the pattern is built by _la_segment_pattern with every literal byte escaped
                    case "${LLM_ALLOW_PSEG[j]}" in $g) nv=1 any=1 ;; esac
                fi
                reach[j + 1]="$nv"
            done
            reach[0]=0
        fi
        if [ "$any" -eq 0 ]; then return 1; fi
    done
    [ "${reach[pn]}" = 1 ]
}

# ^ invariant llm_glob_match GLOB PATH KIND; rc 0 = match, 1 = no match, 2 = KIND is neither file nor paths
# ^ order nocasematch is switched off before the match and restored after it => the caller's shell option never changes the answer
# ^ invariant ** = zero or more segments, a last ** after another segment = one or more => docs/** never matches the file docs
llm_glob_match() {
    local LC_ALL=C
    if ! _la_is "$3" file paths; then return 2; fi
    if [ "$1" = ":paths" ]; then [ "$3" = paths ]; return; fi
    if [ "$3" != file ]; then return 1; fi
    _la_shielded _la_match_raw "$1" "$2"
}

# ^ invariant _la_shielded CMD... is the one place nocasematch is saved, switched off and restored => nested calls are safe, the saved state is local
_la_shielded() {
    local nc=0 rc
    if shopt -q nocasematch; then nc=1; fi
    shopt -u nocasematch
    "$@"
    rc=$?
    if [ "$nc" -eq 1 ]; then shopt -s nocasematch; fi
    return "$rc"
}

_la_match_raw() {
    _la_set_path "$2"
    _la_try "$1"
}

_la_any_raw() {
    local path="$1" glob
    shift
    _la_set_path "$path"
    for glob in "$@"; do
        if _la_try "$glob"; then return 0; fi
    done
    return 1
}

# ^ invariant _la_any_glob_matches PATH GLOB... rc 0 = at least one ordinary glob matches the file row PATH
_la_any_glob_matches() {
    local LC_ALL=C
    _la_shielded _la_any_raw "$@"
}

# ^ invariant is_settings = built-in settings list or a [settings] entry of the loaded file; rc 0 = a settings file
llm_allow_is_settings() {
    if _la_any_glob_matches "$1" "${GSG_LLM_BUILTIN_SETTINGS[@]}"; then return 0; fi
    if [ "${#LLM_ALLOW_SETTINGS[@]}" -eq 0 ]; then return 1; fi
    _la_any_glob_matches "$1" "${LLM_ALLOW_SETTINGS[@]}"
}

# ^ security _la_err names the line, never echoes the user's text => no control character reaches the terminal; sets LLM_ALLOW_BAD
_la_err() {
    LLM_ALLOW_BAD=1
    printf '%s: %s line %s: %s\n' "$GSG_NAME" "$GSG_LLM_ALLOW_FILE" "$1" "$2" >&2
}

_la_clear() {
    LLM_ALLOW_SETTINGS=() LLM_ALLOW_SKIP=() LLM_ALLOW_ORG_KIND=() LLM_ALLOW_ORG_VALUE=()
    LLM_ALLOW_A_LINE=() LLM_ALLOW_A_FIELD=() LLM_ALLOW_A_GLOB=() LLM_ALLOW_A_KIND=() LLM_ALLOW_A_VALUE=()
    LLM_ALLOW_DESC_HEADER=""
    LLM_ALLOW_CAT_ID=() LLM_ALLOW_CAT_CODE=()
}

# ^ coupled _la_catalogue_load with lib/scan/llm-rules.tsv; one header line, column 1 = rule id, column 2 = code; rc 1 = missing or malformed
_la_catalogue_load() {
    local -a rows=()
    local row id rest code i
    LLM_ALLOW_CAT_ID=()
    LLM_ALLOW_CAT_CODE=()
    { mapfile -t rows <"$1"; } 2>/dev/null || rows=()
    for ((i = 1; i < ${#rows[@]}; i++)); do
        row="${rows[i]%$'\r'}"
        if [ -z "$row" ]; then continue; fi
        id="${row%%$'\t'*}"
        rest="${row#*$'\t'}"
        code="${rest%%$'\t'*}"
        if [ "$id" = "$row" ] || [ -z "$id" ] || [ -z "$code" ]; then
            printf '%s: the rule catalogue is malformed\n' "$GSG_NAME" >&2
            return 1
        fi
        LLM_ALLOW_CAT_ID+=("$id")
        LLM_ALLOW_CAT_CODE+=("$code")
    done
    if [ "${#LLM_ALLOW_CAT_ID[@]}" -eq 0 ]; then
        printf '%s: the rule catalogue is missing or empty\n' "$GSG_NAME" >&2
        return 1
    fi
}

# ^ invariant _la_reason_at LINE I rc 0 = index I is the "#" opening the reason = after a blank, before one space or the end; a tab after it is no delimiter
_la_reason_at() {
    local line="$1" i="$2"
    [ "${line:i:1}" = "#" ] && [ "$i" -gt 0 ] && [[ ${line:i-1:1} == [[:blank:]] ]] && { [ "$((i + 1))" -ge "${#line}" ] || [ "${line:i+1:1}" = " " ]; }
}

# ^ invariant _la_tokenize LINE DESC_AT sets LLM_ALLOW_TOK, _TOKQ (0 plain, 1 quoted, 2 ~ description), _REASON, _HAS_REASON and _TERR (a complaint, "" = none)
# ^ invariant the reason opens where _la_reason_at says, outside quotes; DESC_AT = index of the ~ field, -1 none
_la_tokenize() {
    local line="$1" desc_at="$2" len="${#1}" i=0 c tok
    LLM_ALLOW_TOK=() LLM_ALLOW_TOKQ=() LLM_ALLOW_REASON="" LLM_ALLOW_HAS_REASON=0 LLM_ALLOW_TERR=""
    while [ "$i" -lt "$len" ]; do
        c="${line:i:1}"
        if [[ $c == [[:blank:]] ]]; then
            i=$((i + 1))
        elif _la_reason_at "$line" "$i"; then
            _trim_ws "${line:i+1}"
            LLM_ALLOW_REASON="$REPLY"
            LLM_ALLOW_HAS_REASON=1
            return 0
        elif [ "$c" = '"' ]; then
            _la_quoted "$line" "$i" || return 0
            LLM_ALLOW_TOK+=("$LLM_ALLOW_QVAL")
            LLM_ALLOW_TOKQ+=(1)
            i="$LLM_ALLOW_QEND"
        elif [ "$c" = "~" ] && [ "${#LLM_ALLOW_TOK[@]}" -eq "$desc_at" ]; then
            _la_desc "${line:i}"
            return 0
        else
            tok="${line:i}"
            tok="${tok%%[[:blank:]]*}"
            LLM_ALLOW_TOK+=("$tok")
            LLM_ALLOW_TOKQ+=(0)
            i=$((i + ${#tok}))
        fi
    done
}

# ^ invariant _la_entry N SECTION TEXT validates one entry line and appends it to its table, or says why not; every complaint names line N
_la_entry() {
    local n="$1" section="$2" desc_at=-1
    if [ "$section" = allow ]; then desc_at=2; fi
    _la_tokenize "$3" "$desc_at"
    if [ -n "$LLM_ALLOW_TERR" ]; then
        _la_err "$n" "$LLM_ALLOW_TERR"
        return 0
    fi
    if [ "$LLM_ALLOW_HAS_REASON" -eq 0 ] || [ -z "$LLM_ALLOW_REASON" ]; then
        _la_err "$n" 'a reason is required, written as "entry  # why it is allowed" (a # and a space)'
        return 0
    fi
    if _la_is "$section" settings skip; then
        _la_add_glob "$n" "$section"
    elif [ "$section" = organization ]; then
        _la_add_org "$n"
    elif [ "$section" = allow ]; then
        _la_add_allow "$n"
    fi
}

# ^ invariant _la_quoted LINE I sets LLM_ALLOW_QVAL and _QEND = the index after the closing quote, or _TERR with rc 1 = bad quoting
_la_quoted() {
    local line="$1" j="$(($2 + 1))" len="${#1}" c nx v="" bs="\\"
    while [ "$j" -lt "$len" ]; do
        c="${line:j:1}"
        if [ "$c" = "$bs" ]; then
            nx="${line:j+1:1}"
            if [ "$nx" != '"' ] && [ "$nx" != "$bs" ]; then
                LLM_ALLOW_TERR='bad quoting, only \" and \\ are escapes inside a quoted literal'
                return 1
            fi
            v+="$nx"
            j=$((j + 2))
        elif [ "$c" = '"' ]; then
            j=$((j + 1))
            if [ "$j" -lt "$len" ] && [[ ${line:j:1} != [[:blank:]] ]]; then
                LLM_ALLOW_TERR="bad quoting, text follows the closing quote"
                return 1
            fi
            LLM_ALLOW_QVAL="$v"
            LLM_ALLOW_QEND="$j"
            return 0
        else
            v+="$c"
            j=$((j + 1))
        fi
    done
    LLM_ALLOW_TERR="bad quoting, the closing quote is missing"
    return 1
}

# ^ invariant _la_desc TEXT takes the ~ description (TEXT = the rest of the line from the ~) up to the reason; it is trimmed, never empty and never quoted
_la_desc() {
    local rest="$1" text="$1" i
    for ((i = 1; i < ${#rest}; i++)); do
        if _la_reason_at "$rest" "$i"; then
            text="${rest:0:i}"
            _trim_ws "${rest:i+1}"
            LLM_ALLOW_REASON="$REPLY"
            LLM_ALLOW_HAS_REASON=1
            break
        fi
    done
    _trim_ws "${text#\~}"
    if [ -z "$REPLY" ]; then
        LLM_ALLOW_TERR="the ~ description is empty"
        return 0
    fi
    LLM_ALLOW_TOK+=("$REPLY")
    LLM_ALLOW_TOKQ+=(2)
}

# ^ invariant _la_add_glob N SECTION appends the one plain, well formed glob of a [settings] or [skip] entry; any other shape is named
_la_add_glob() {
    local n="$1" section="$2"
    if [ "${#LLM_ALLOW_TOK[@]}" -ne 1 ]; then
        _la_err "$n" "a [$section] entry is one glob and a reason"
    elif [ "${LLM_ALLOW_TOKQ[0]}" -ne 0 ]; then
        _la_err "$n" "a glob cannot be quoted"
    elif ! llm_glob_valid "${LLM_ALLOW_TOK[0]}" 0; then
        _la_err "$n" "malformed glob: no leading /, no empty, . or .. part, ** only as a whole part, no control character, :paths only in [allow]"
    elif [ "$section" = settings ]; then
        LLM_ALLOW_SETTINGS+=("${LLM_ALLOW_TOK[0]}")
    else
        LLM_ALLOW_SKIP+=("${LLM_ALLOW_TOK[0]}")
    fi
}

# ^ invariant _la_add_org N stores the value as written => llm_allow_org_drop compares it case-insensitively
_la_add_org() {
    local n="$1"
    if ! _la_is "${LLM_ALLOW_TOK[0]:-}" public-domain public-host public-email; then
        _la_err "$n" "expected a public-domain, public-host or public-email entry with one plain value"
        return 0
    fi
    if [ "${#LLM_ALLOW_TOK[@]}" -ne 2 ] || [ "${LLM_ALLOW_TOKQ[0]}" -ne 0 ] || [ "${LLM_ALLOW_TOKQ[1]}" -ne 0 ] || [[ ${LLM_ALLOW_TOK[1]} == *'#'* ]]; then
        _la_err "$n" "expected a public-domain, public-host or public-email entry with one plain value"
        return 0
    fi
    LLM_ALLOW_ORG_KIND+=("${LLM_ALLOW_TOK[0]}")
    LLM_ALLOW_ORG_VALUE+=("${LLM_ALLOW_TOK[1]}")
}

# ^ invariant a field is a known rule when it equals a rule id or a code of the loaded catalogue, or a retired one; rc 0 = known
_la_rule_known() {
    local i
    if _la_is "$1" "${GSG_LLM_RETIRED_RULES[@]}"; then return 0; fi
    for ((i = 0; i < ${#LLM_ALLOW_CAT_ID[@]}; i++)); do
        if [ "$1" = "${LLM_ALLOW_CAT_ID[i]}" ] || [ "$1" = "${LLM_ALLOW_CAT_CODE[i]}" ]; then return 0; fi
    done
    return 1
}

# ^ invariant _la_add_allow N checks the three fields of an [allow] entry (rule or code, glob or :paths, value) and appends it
_la_add_allow() {
    local n="$1"
    if [ "${#LLM_ALLOW_TOK[@]}" -ne 3 ]; then
        _la_err "$n" "an [allow] entry has three fields: a rule id or code, a glob or :paths, and a value, then a reason"
    elif [ "${LLM_ALLOW_TOKQ[0]}" -ne 0 ] || [ "${LLM_ALLOW_TOKQ[1]}" -ne 0 ]; then
        _la_err "$n" "the rule and the glob cannot be quoted"
    elif ! _la_rule_known "${LLM_ALLOW_TOK[0]}"; then
        _la_err "$n" "unknown rule or code"
    elif ! llm_glob_valid "${LLM_ALLOW_TOK[1]}" 1; then
        _la_err "$n" "malformed glob: no leading /, no empty, . or .. part, ** only as a whole part, no control character"
    else
        _la_allow_value "$n"
    fi
}

# ^ invariant an unquoted * is star and a quoted "*" is a literal => only the star kind drops a whole rule
_la_allow_value() {
    local n="$1" value="${LLM_ALLOW_TOK[2]}" kind=lit
    if [ "${LLM_ALLOW_TOKQ[2]}" -eq 2 ]; then
        kind=desc
    elif [ "${LLM_ALLOW_TOKQ[2]}" -eq 1 ]; then
        if [ -z "$value" ]; then
            _la_err "$n" "empty field: a quoted value must hold at least one character"
            return 0
        fi
    elif [ "$value" = '*' ]; then
        kind=star
    elif [[ $value == *'#'* ]]; then
        _la_err "$n" 'a value holding # must be quoted ("a # b"); # opens the reason only after whitespace and before whitespace'
        return 0
    fi
    # ^ security a literal ignores its rule field => a stored retired entry would allow every rule's value
    if _la_is "${LLM_ALLOW_TOK[0]}" "${GSG_LLM_RETIRED_RULES[@]}"; then return 0; fi
    LLM_ALLOW_A_LINE+=("$n")
    LLM_ALLOW_A_FIELD+=("${LLM_ALLOW_TOK[0]}")
    LLM_ALLOW_A_GLOB+=("${LLM_ALLOW_TOK[1]}")
    LLM_ALLOW_A_KIND+=("$kind")
    LLM_ALLOW_A_VALUE+=("$value")
}

# ^ invariant _la_read FILE sets LLM_ALLOW_LINES = the file's lines, at most the bound plus one; rc 1 = unreadable, too long or holds NUL, said on stderr
_la_read() {
    LLM_ALLOW_LINES=()
    if [ ! -f "$1" ] || [ ! -r "$1" ] || ! { mapfile -t -n "$((GSG_LLM_ALLOW_MAX_LINES + 1))" LLM_ALLOW_LINES <"$1"; } 2>/dev/null; then
        printf '%s: cannot read %s\n' "$GSG_NAME" "$GSG_LLM_ALLOW_FILE" >&2
        return 1
    fi
    local _
    # ^ invariant read -d '' returns 0 only when it met a NUL delimiter, 1 at the end of a file without one
    if IFS= read -r -d '' _ 2>/dev/null <"$1"; then
        printf '%s: %s holds a NUL byte\n' "$GSG_NAME" "$GSG_LLM_ALLOW_FILE" >&2
        return 1
    fi
    if [ "${#LLM_ALLOW_LINES[@]}" -gt "$GSG_LLM_ALLOW_MAX_LINES" ]; then
        printf '%s: %s has more than %s lines\n' "$GSG_NAME" "$GSG_LLM_ALLOW_FILE" "$GSG_LLM_ALLOW_MAX_LINES" >&2
        return 1
    fi
}

# ^ invariant _la_line N TEXT handles one file line; LLM_ALLOW_SECTION is "" before the first header and ? after an unknown one => no flood of follow-up errors
_la_line() {
    local n="$1" line="${2%$'\r'}" first
    first="${line//$'\t'/}"
    if [[ $first == *[[:cntrl:]]* ]]; then
        _la_err "$n" "the line holds a control character"
        return 0
    fi
    _trim_ws "$line"
    line="$REPLY"
    case "$line" in '' | '#'*) return 0 ;; esac
    first="${line%%[[:space:]]*}"
    if [[ $first != \[*\] ]]; then
        if [ -z "$LLM_ALLOW_SECTION" ]; then
            _la_err "$n" "an entry before the first section header"
            LLM_ALLOW_SECTION="?"
        elif [ "$LLM_ALLOW_SECTION" != "?" ]; then
            _la_entry "$n" "$LLM_ALLOW_SECTION" "$line"
        fi
        return 0
    fi
    _trim_ws "${line#"$first"}"
    if [ -n "$REPLY" ]; then
        _la_err "$n" "a section header stands alone on its line, without a reason"
        return 0
    fi
    first="${first#\[}"
    LLM_ALLOW_SECTION="${first%\]}"
    if ! _la_is "$LLM_ALLOW_SECTION" settings organization skip allow; then
        _la_err "$n" "unknown section, expected [settings], [organization], [skip] or [allow]"
        LLM_ALLOW_SECTION="?"
    fi
}

# ^ invariant an invalid file leaves every LLM_ALLOW_* table empty => no caller can use half a file
llm_allow_parse() {
    local LC_ALL=C line n=0
    LLM_ALLOW_BAD=0
    LLM_ALLOW_SECTION=""
    _la_clear
    if ! _la_catalogue_load "$2" || ! _la_read "$1"; then
        _la_clear
        return 1
    fi
    for line in "${LLM_ALLOW_LINES[@]}"; do
        n=$((n + 1))
        _la_line "$n" "$line"
    done
    if [ "$LLM_ALLOW_BAD" -ne 0 ] || ! _la_render_header; then
        _la_clear
        return 1
    fi
}

_la_code_of() {
    local i
    for ((i = 0; i < ${#LLM_ALLOW_CAT_ID[@]}; i++)); do
        if [ "${LLM_ALLOW_CAT_ID[i]}" = "$1" ]; then
            REPLY="${LLM_ALLOW_CAT_CODE[i]}"
            return 0
        fi
    done
    return 1
}

# ^ invariant a dotless FIELD covers every rule whose code starts with FIELD and a dot => T1590 covers T1590.005
llm_allow_rule_covers() {
    if [ -z "$1" ]; then return 1; fi
    _la_code_of "$2" || return 1
    _la_field_covers "$1" "$2" "$REPLY"
}

# ^ invariant _la_field_covers FIELD RULE CODE; rc 0 = FIELD is RULE, CODE or a dotless parent of CODE
_la_field_covers() {
    local field="$1" rule="$2" code="$3"
    if [ -z "$field" ] || [ -z "$code" ]; then return 1; fi
    if [ "$field" = "$rule" ] || [ "$field" = "$code" ]; then return 0; fi
    [[ $field != *.* ]] && [ "${code#"$field".}" != "$code" ]
}

# ^ invariant drop = glob matches, VALUE inside the literal (equal counts), literal on ROW => corp.internal never allows db7.corp.internal
# ^ invariant bytes and case as written; the rule field is ignored, an empty VALUE never drops; ROW = wire text, for :paths the new name
llm_allow_drop_literal() {
    local LC_ALL=C
    if [ -z "$3" ]; then return 1; fi
    _la_shielded _la_drop_literal_raw "$@"
}

_la_drop_literal_raw() {
    local path="$1" kind="$2" value="$3" row="$4" i lit
    for ((i = 0; i < ${#LLM_ALLOW_A_KIND[@]}; i++)); do
        if [ "${LLM_ALLOW_A_KIND[i]}" != lit ]; then continue; fi
        lit="${LLM_ALLOW_A_VALUE[i]}"
        if [ "${lit#*"$value"}" = "$lit" ] || [ "${row#*"$lit"}" = "$row" ]; then continue; fi
        if llm_glob_match "${LLM_ALLOW_A_GLOB[i]}" "$path" "$kind"; then return 0; fi
    done
    return 1
}

# ^ invariant llm_allow_drop_star PATH KIND RULE_ID; rc 0 = drop the finding => a star entry whose field covers the rule and whose glob matches
llm_allow_drop_star() {
    local i
    for ((i = 0; i < ${#LLM_ALLOW_A_KIND[@]}; i++)); do
        if [ "${LLM_ALLOW_A_KIND[i]}" != star ]; then continue; fi
        if llm_allow_rule_covers "${LLM_ALLOW_A_FIELD[i]}" "$3" && llm_glob_match "${LLM_ALLOW_A_GLOB[i]}" "$1" "$2"; then return 0; fi
    done
    return 1
}

# ^ invariant _la_owner_tokens ROW sets LLM_ALLOW_OWNERS = words after the path pattern or a GitLab section header, up to an inline #
# ^ invariant rc 1 = blank, comment or malformed section row; 2 = the regex cannot compile; each pass shortens rest => the loop ends
_la_owner_tokens() {
    local LC_ALL=C rest="$1" word rc
    local section='^\^?\[[^]]+\](\[[1-9][0-9]*\])?([[:blank:]]|$)'
    LLM_ALLOW_OWNERS=()
    rest="${rest#"${rest%%[![:blank:]]*}"}"
    case "$rest" in '' | '#'*) return 1 ;; esac
    gsg_re "$rest" "$section"
    rc=$?
    if [ "$rc" -eq 0 ]; then
        rest="${rest:${#BASH_REMATCH[0]}}"
    elif [ "$rc" -eq 1 ]; then
        case "$rest" in '['* | '^['*) return 1 ;; esac
        word="${rest%%[[:blank:]]*}"
        rest="${rest:${#word}}"
    else
        return 2
    fi
    while :; do
        rest="${rest#"${rest%%[![:blank:]]*}"}"
        if [ -z "$rest" ]; then break; fi
        word="${rest%%[[:blank:]]*}"
        rest="${rest:${#word}}"
        if [[ $word == '#'* ]]; then break; fi
        LLM_ALLOW_OWNERS+=("$word")
    done
}

# ^ invariant _la_owner_shape WORD rc 0 = @handle, @org/team, @group/subgroup or an email address; 2 = the regex cannot compile
_la_owner_shape() {
    local LC_ALL=C rc
    gsg_re "$1" '^@[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*$'
    rc=$?
    if [ "$rc" -ne 1 ]; then return "$rc"; fi
    gsg_re "$1" '^[^@[:space:]]+@[^@[:space:]]+[.][^@[:space:]]+$'
}

# ^ invariant llm_allow_builtin_owner PATH KIND RULE CODE VALUE ROW rc 0 = drop, 1 = keep, 2 = a regex cannot compile; ROW = the sent row
# ^ security VALUE or @VALUE must equal an owner-shaped word of ROW => the model's word alone never drops a finding
llm_allow_builtin_owner() {
    local path="$1" kind="$2" rule="$3" code="$4" value="$5" row="$6" word rc
    [ "$kind" = file ] && [ -n "$value" ] || return 1
    _la_is "$path" "${GSG_LLM_BUILTIN_OWNERS[@]}" && _la_field_covers "$GSG_LLM_BUILTIN_OWNERS_FIELD" "$rule" "$code" || return 1
    _la_owner_tokens "$row" || return "$?"
    for word in "${LLM_ALLOW_OWNERS[@]}"; do
        if [ "$value" != "$word" ] && [ "@$value" != "$word" ]; then continue; fi
        _la_owner_shape "$word"
        rc=$?
        if [ "$rc" -ne 1 ]; then return "$rc"; fi
    done
    return 1
}

# ^ invariant desc_verify = line N is a ~ entry whose field covers the rule and whose glob matches => the model's drop is real
llm_allow_desc_verify() {
    local i
    for ((i = 0; i < ${#LLM_ALLOW_A_KIND[@]}; i++)); do
        if [ "${LLM_ALLOW_A_KIND[i]}" != desc ] || [ "${LLM_ALLOW_A_LINE[i]}" != "$1" ]; then continue; fi
        if llm_allow_rule_covers "${LLM_ALLOW_A_FIELD[i]}" "$4" && llm_glob_match "${LLM_ALLOW_A_GLOB[i]}" "$2" "$3"; then return 0; fi
        return 1
    done
    return 1
}

# ^ invariant is_skipped = a [skip] entry of the loaded file only; the built-in list is llm_allow_builtin_skip
llm_allow_is_skipped() {
    if [ "${#LLM_ALLOW_SKIP[@]}" -eq 0 ]; then return 1; fi
    _la_any_glob_matches "$1" "${LLM_ALLOW_SKIP[@]}"
}

# ^ invariant url host = text after scheme:// up to the first / ? or #, minus user@ and :port, an [IPv6] literal kept whole; rc 1 = no host
_la_url_host() {
    local v="$1" scheme rest rc
    REPLY=""
    if [[ $v != *://* ]]; then return 1; fi
    scheme="${v%%://*}"
    gsg_re "$scheme" '^[a-z][a-z0-9+.-]*$'
    rc=$?
    if [ "$rc" -ne 0 ]; then return 1; fi
    rest="${v#*://}"
    rest="${rest%%[/?#]*}"
    rest="${rest##*@}"
    if [[ $rest == \[* ]]; then
        rest="${rest#\[}"
        rest="${rest%%\]*}"
    else
        rest="${rest%%:*}"
    fi
    REPLY="$rest"
    [ -n "$rest" ]
}

# ^ invariant _la_in_domain HOST DOMAIN; rc 0 = HOST is DOMAIN or ends with .DOMAIN, both already lower case; an empty HOST never matches
_la_in_domain() {
    [ -n "$1" ] && { [ "$1" = "$2" ] || [[ $1 == *".$2" ]]; }
}

# ^ invariant org_drop applies only to net-internal-domain, host-name, internal-url, id-email-role, id-email-personal; case-insensitive
# ^ invariant public-domain d = value, email domain or URL host is d or *.d; public-host h = value or URL host is h; public-email m = value is m
llm_allow_org_drop() {
    local LC_ALL=C v d i url_host="" mail_dom=""
    # ^ security the fold runs after LC_ALL=C is set, in its own statement => a local expansion in the same command would still use the caller's locale
    v="${2,,}"
    if ! _la_is "$1" net-internal-domain host-name internal-url id-email-role id-email-personal; then return 1; fi
    if [ -z "$v" ]; then return 1; fi
    if _la_url_host "$v"; then
        url_host="$REPLY"
    elif [[ $v == *@* && $v != *://* ]]; then
        mail_dom="${v##*@}"
    fi
    for ((i = 0; i < ${#LLM_ALLOW_ORG_KIND[@]}; i++)); do
        d="${LLM_ALLOW_ORG_VALUE[i]}"
        d="${d,,}"
        if [ "${LLM_ALLOW_ORG_KIND[i]}" = public-domain ]; then
            if _la_in_domain "$v" "$d" || _la_in_domain "$url_host" "$d" || _la_in_domain "$mail_dom" "$d"; then return 0; fi
        elif [ "${LLM_ALLOW_ORG_KIND[i]}" = public-host ]; then
            if [ "$v" = "$d" ] || { [ -n "$url_host" ] && [ "$url_host" = "$d" ]; }; then return 0; fi
        elif [ "${LLM_ALLOW_ORG_KIND[i]}" = public-email ]; then
            if [ "$v" = "$d" ]; then return 0; fi
        fi
    done
    return 1
}

# ^ invariant header = "allow-descriptions:" plus per ~ entry "line N:" FIELD GLOB ~TEXT, empty without one; control characters become ?
# ^ invariant header bytes, newlines included, <= GSG_LLM_ALLOW_HEADER_MAX (16 KB = 16384) => rc 1 naming the file
_la_render_header() {
    local LC_ALL=C i text="" row
    LLM_ALLOW_DESC_HEADER=""
    for ((i = 0; i < ${#LLM_ALLOW_A_KIND[@]}; i++)); do
        if [ "${LLM_ALLOW_A_KIND[i]}" != desc ]; then continue; fi
        row="line ${LLM_ALLOW_A_LINE[i]}: ${LLM_ALLOW_A_FIELD[i]} ${LLM_ALLOW_A_GLOB[i]} ~${LLM_ALLOW_A_VALUE[i]}"
        text+="${row//[[:cntrl:]]/?}"$'\n'
    done
    if [ -z "$text" ]; then return 0; fi
    text="allow-descriptions:"$'\n'"$text"
    if [ "${#text}" -gt "$GSG_LLM_ALLOW_HEADER_MAX" ]; then
        printf '%s: %s: the allow-descriptions header would be %s bytes, above %s; shorten the ~ descriptions or the globs\n' "$GSG_NAME" "$GSG_LLM_ALLOW_FILE" "${#text}" "$GSG_LLM_ALLOW_HEADER_MAX" >&2
        return 1
    fi
    LLM_ALLOW_DESC_HEADER="$text"
}

# ^ invariant llm_allow_descriptions_header prints the rendered header exactly as it is sent, nothing for a file without ~ entries
llm_allow_descriptions_header() {
    printf '%s' "$LLM_ALLOW_DESC_HEADER"
}

GSG_LLM_ALLOW_BLOCKED='the LLM check did not run; commit blocked'

# ^ security only HEAD counts, read through exempt_head_blob (lib/scan/exempt.sh must be loaded) => a commit cannot allow itself
# ^ invariant no HEAD or no file at HEAD = rc 0 with empty tables; every failure is rc 1 and its last line ends with GSG_LLM_ALLOW_BLOCKED
llm_allow_load() {
    local blob="$1/allow-head" rc
    _la_clear
    exempt_head_blob "$GSG_LLM_ALLOW_FILE" "$blob"
    rc=$?
    case "$rc" in
        0) ;;
        1) return 0 ;;
        2)
            printf '%s: cannot read %s at HEAD%s; %s\n' "$GSG_NAME" "$GSG_LLM_ALLOW_FILE" "${EXEMPT_GIT_ERR:+ (git said: $EXEMPT_GIT_ERR)}" "$GSG_LLM_ALLOW_BLOCKED" >&2
            return 1
            ;;
        *)
            printf '%s: %s at HEAD must be a regular file (a symlink or directory is refused); %s\n' "$GSG_NAME" "$GSG_LLM_ALLOW_FILE" "$GSG_LLM_ALLOW_BLOCKED" >&2
            return 1
            ;;
    esac
    if ! llm_allow_parse "$blob" "$2"; then
        printf '%s: %s at HEAD is invalid (see above); %s\n' "$GSG_NAME" "$GSG_LLM_ALLOW_FILE" "$GSG_LLM_ALLOW_BLOCKED" >&2
        return 1
    fi
}

# ^ order builtin_skip needs no file => T6 asks it before HEAD's file is read; the allow file itself is skipped at the root only
llm_allow_builtin_skip() {
    if [ "$1" = "$GSG_LLM_ALLOW_FILE" ]; then return 0; fi
    _la_any_glob_matches "$1" "${GSG_LLM_BUILTIN_SKIP[@]}"
}
