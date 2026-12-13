# shellcheck shell=bash disable=SC2034 # the GSG_* trees set here are read by lib/scan/extract.sh
# ^ invariant CLI only; builds one unit's C3 payload with the hook's own lib/scan/llm-payload.sh, after audit_engines_run; doc:docs/audit.md#the-llm-pass

# ^ security keys and parts hold scanned values => memory only, never written to a file, stdout or stderr
declare -gA AUDIT_LLM_POS=() AUDIT_LLM_WHOLE=() AUDIT_LLM_MSG=() AUDIT_LLM_NAME=()
AUDIT_LLM_PARTS=()
# ^ invariant a value part shorter than this is not matched inside other rows; the row of its own occurrence is withheld by position
AUDIT_LLM_PART_MIN=4

# ^ invariant adds each line of $1 of AUDIT_LLM_PART_MIN or more, %-encoded, to AUDIT_LLM_PARTS; SPLIT_LINES stays the lines of $1
_audit_llm_add_parts() {
    local part
    split_lines "$1"
    for part in "${SPLIT_LINES[@]}"; do
        if [ "${#part}" -ge "$AUDIT_LLM_PART_MIN" ]; then AUDIT_LLM_PARTS+=("${part//%/%25}"); fi
    done
}

# ^ invariant every scanner occurrence, finding or suppressed, withholds its row (decision 6 of #137); a HEAD exemption never lets a row reach the LLM
# ^ security a secret part with no exact row (AUDIT_OCC_MORE) => matched in every row and its unit's whole file section or message withheld, never less
audit_llm_flags() {
    local i k line n value
    AUDIT_LLM_POS=() AUDIT_LLM_WHOLE=() AUDIT_LLM_MSG=() AUDIT_LLM_NAME=() AUDIT_LLM_PARTS=()
    for i in "${!AUDIT_OCC_VALUE[@]}"; do
        k="${AUDIT_OCC_UNIT[i]}" line="${AUDIT_OCC_LINE[i]}" value="${AUDIT_OCC_VALUE[i]}"
        if [ -n "${AUDIT_OCC_MORE[$i]+set}" ]; then
            _audit_llm_add_parts "${AUDIT_OCC_MORE[$i]}"
            case "${AUDIT_OCC_SCOPE[i]}" in
                file) AUDIT_LLM_WHOLE["$k"$'\t'"${AUDIT_OCC_PATH[i]}"]=1 ;;
                message) AUDIT_LLM_MSG["$k"$'\t'all]=1 ;;
            esac
        fi
        _audit_llm_add_parts "$value"
        case "${AUDIT_OCC_SCOPE[i]}" in
            file)
                if [[ ! $line =~ ^[1-9][0-9]*$ ]]; then
                    AUDIT_LLM_WHOLE["$k"$'\t'"${AUDIT_OCC_PATH[i]}"]=1
                    continue
                fi
                for ((n = 0; n < ${#SPLIT_LINES[@]} || n == 0; n++)); do
                    AUDIT_LLM_POS["$k"$'\t'"${AUDIT_OCC_PATH[i]}"$'\t'"$((line + n))"]=1
                done
                ;;
            message)
                if [[ ! $line =~ ^[1-9][0-9]*$ ]]; then line=0; fi
                for ((n = 0; n < ${#SPLIT_LINES[@]} || n == 0; n++)); do AUDIT_LLM_MSG["$k"$'\t'"$((line + n))"]=1; done
                if [ "$line" -eq 0 ]; then AUDIT_LLM_MSG["$k"$'\t'all]=1; fi
                ;;
            path) AUDIT_LLM_NAME["$k"$'\t'"${AUDIT_OCC_PATH[i]}"]=1 ;;
        esac
    done
}

# ^ invariant rc 0 = $1 (still %-encoded payload text) holds a flagged value part; rc 1 = none
_audit_llm_text_flagged() {
    local part
    for part in "${AUDIT_LLM_PARTS[@]}"; do
        if [[ $1 == *"$part"* ]]; then return 0; fi
    done
    return 1
}

# ^ coupled lib/scan/llm-payload.awk renders a row with marker space as context => a [withheld] row is never citable, like the hook's withheld context
_audit_llm_withhold_rows() {
    local k="$1" rows="$2/rows" rec raw="" rest n body
    while IFS= read -r rec || [ -n "$rec" ]; do
        case "$rec" in
            F$'\t'*)
                _llm_payload_path "${rec#F$'\t'}"
                raw="$REPLY"
                ;;
            R$'\t'*)
                rest="${rec#R$'\t'}" n="${rest%%$'\t'*}" body="${rest#*$'\t'}"
                if [ -n "${AUDIT_LLM_WHOLE[$k$'\t'$raw]:-}" ] || _audit_llm_text_flagged "${body:1}" ||
                    { [ "${body:0:1}" = + ] && [ -n "${AUDIT_LLM_POS[$k$'\t'$raw$'\t'$n]:-}" ]; }; then
                    rec="R"$'\t'"$n"$'\t'" [withheld]"
                fi
                ;;
        esac
        printf '%s\n' "$rec" || return 1
    done <"$rows" >"$rows.kept" || return 1
    mv -f -- "$rows.kept" "$rows"
}

# ^ invariant a flagged name leaves the candidates as a name row and as a file section => never sent; a section header always names its file
_audit_llm_withhold_names() {
    local k="$1" dir="$2" kind key
    while IFS=$'\t' read -r kind key || [ -n "$kind" ]; do
        if [ "$kind" = path ] || [ "$kind" = file ]; then
            _llm_payload_path "$key"
            if [ -n "${AUDIT_LLM_NAME[$k$'\t'$REPLY]:-}" ] || _audit_llm_text_flagged "$key"; then continue; fi
        fi
        printf '%s\t%s\n' "$kind" "$key" || return 1
    done <"$dir/candidates" >"$dir/candidates.kept" || return 1
    mv -f -- "$dir/candidates.kept" "$dir/candidates"
}

# ^ invariant appends the message of commit unit $1 as section key AUDIT_LLM_MSG_KEY, hunk id msg, line N = message line N (the scanned base/scan/m<k>)
# ^ coupled lib/scan/llm-payload.awk records F (file key), H (hunk id, header), R (line, marker and text); %25 and %00 as _llm_payload_extract writes them
_audit_llm_message() {
    local k="$1" dir="$2" msg="$AUDIT_WORK/base/scan/m$1" line n=0 text
    local -a lines=()
    if [ "$k" -ge "$AUDIT_COMMITS" ] || [ ! -s "$msg" ]; then return 0; fi
    mapfile -t lines <"$msg" || return 1
    {
        printf 'F\t%s\nH\tmsg\t@@ -0,0 +1,%d @@\n' "$AUDIT_LLM_MSG_KEY" "${#lines[@]}"
        for line in "${lines[@]}"; do
            n=$((n + 1))
            text="+${line//%/%25}"
            if [ -n "${AUDIT_LLM_MSG[$k$'\t'$n]:-}${AUDIT_LLM_MSG[$k$'\t'all]:-}" ] || _audit_llm_text_flagged "${text:1}"; then
                text=" [withheld]"
            fi
            printf 'R\t%d\t%s\n' "$n" "$text"
        done
    } >>"$dir/rows" || return 1
    printf 'msg\n' >>"$dir/active" && printf 'message\t%s\n' "$AUDIT_LLM_MSG_KEY" >>"$dir/candidates"
}

# ^ why rename after render, not a new awk mode; quoted() prefixes ./ to every name starting with a colon => no real file renders as the bare section
_audit_llm_message_section() {
    local dir="$1" count="$2" i f raw kind written
    local from="=== ./$AUDIT_LLM_MSG_KEY  [code]" to="=== $AUDIT_LLM_MSG_KEY  [code]"
    for ((i = 1; i <= count; i++)); do
        for f in "$dir/body.$i" "$dir/block.$i"; do
            LC_ALL=C awk -v a="$from" -v b="$to" '$0 == a { print b; next } { print }' "$f" >"$f.kept" && mv -f -- "$f.kept" "$f" || return 1
        done
    done
    while IFS= read -r -d '' kind && IFS= read -r -d '' written && IFS= read -r -d '' raw; do
        if [ "$kind" = file ] && [ "$raw" = "$AUDIT_LLM_MSG_KEY" ]; then written="$AUDIT_LLM_MSG_KEY"; fi
        printf '%s\0%s\0%s\0' "$kind" "$written" "$raw" || return 1
    done <"$dir/manifest" >"$dir/manifest.kept" || return 1
    mv -f -- "$dir/manifest.kept" "$dir/manifest"
}

# ^ invariant args = unit, fresh payload dir; rc 0 sets REPLY = chunk count (0 = nothing to send); rc 1 = REPLY names the failure (a gap)
# ^ security the trees, excludes and allow file are the scanners' own => every row sent was seen and passed by both scanners
audit_llm_unit_payload() {
    local k="$1" dir="$2" rc=0 count pat t
    local -a GSG_MERGE_TREES=() GSG_EXCLUDES=()
    local GSG_BASE_TREE="${AUDIT_UNIT_BASE[$1]}" GSG_STAGED_TREE="${AUDIT_UNIT_TARGET[$1]}"
    AUDIT_LLM_MSG_KEY=":message ${AUDIT_UNIT_ID[k]}"
    for t in ${AUDIT_UNIT_MERGES[k]}; do GSG_MERGE_TREES+=("$t"); done
    for pat in "${AUDIT_IGN_PAT[@]}"; do GSG_EXCLUDES+=("$(scan_ignore_pathspec "$pat")"); done
    llm_payload_collect "$dir" 2>/dev/null || rc=$?
    case "$rc" in
        0) ;;
        2) REPLY='its scratch folder could not be made'; return 1 ;;
        *) REPLY='its payload could not be prepared'; return 1 ;;
    esac
    if LC_ALL=C grep -qxF -e "file"$'\t'"$AUDIT_LLM_MSG_KEY" -e "path"$'\t'"$AUDIT_LLM_MSG_KEY" -- "$dir/candidates"; then
        REPLY='a file is named like its message section'
        return 1
    fi
    if ! { _audit_llm_withhold_rows "$k" "$dir" && _audit_llm_withhold_names "$k" "$dir" && _audit_llm_message "$k" "$dir"; } 2>/dev/null; then
        REPLY='its flagged rows could not be withheld'
        return 1
    fi
    if [ ! -s "$dir/candidates" ]; then REPLY=0; return 0; fi
    if ! { llm_payload_context "$dir" && : >"$dir/no-hits" && llm_payload_render "$dir" "$dir/no-hits" "$dir/no-hits" &&
        read -r count <"$dir/chunk-count" && _audit_llm_message_section "$dir" "$count"; } 2>/dev/null; then
        REPLY='its payload could not be rendered'
        return 1
    fi
    REPLY="$count"
}
