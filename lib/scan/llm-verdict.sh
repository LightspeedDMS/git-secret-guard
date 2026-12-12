#!/usr/bin/env bash

# ^ security check integer spellings before jq can round; bound nesting before streaming can expand paths
_llm_verdict_integer_tokens() {
    LC_ALL=C awk '
        function end_atom() {
            if (atom != "" && atom !~ /^(true|false|null|-?(0|[1-9][0-9]*))$/) exit 10
            atom = ""
        }
        {
            size = length($0)
            for (offset = 1; offset <= size; offset += 1024) {
                block = substr($0, offset, 1024)
                width = length(block)
                if (!quoted && atom == "" && block ~ /^[ \t\r]*$/) continue
                for (i = 1; i <= width; i++) {
                    c = substr(block, i, 1)
                    if (quoted) {
                        if (escaped) escaped = 0
                        else if (c == "\\") escaped = 1
                        else if (c == "\"") quoted = 0
                    } else if (c ~ /[][{}:," \t\r]/) {
                        end_atom()
                        if (c == "\"") quoted = 1
                        else if (c == "{" || c == "[") {
                            if (++depth > 3) exit 10
                        } else if (c == "}" || c == "]") {
                            if (--depth < 0) exit 10
                        }
                    } else {
                        atom = atom c
                        if (length(atom) > 17) exit 10
                    }
                }
            }
            if (quoted) exit 10
            end_atom()
        }
    ' <"$1"
}

# ^ security compare raw stream events with a re-stream of the parsed object; normal parsing alone loses repeated decoded keys
_llm_verdict_decode() (
    local answer="$1" out="$2" catalogue="$3" size rc
    local filter="${BASH_SOURCE[0]%/*}/llm-verdict.jq"
    [ -f "$answer" ] && [ -r "$answer" ] && [ -x "${JQ_BIN:-}" ] &&
        [ -f "$catalogue" ] && [ -r "$catalogue" ] && [ -r "$filter" ] || return 2
    size="$(LC_ALL=C wc -c <"$answer")" || return 2
    size="${size//[[:space:]]/}"
    [[ $size != *[!0-9]* && -n $size ]] || return 2
    if [ "$size" -gt 1048576 ]; then return 1; fi
    _llm_verdict_integer_tokens "$answer" || {
        rc=$?
        if [ "$rc" -eq 10 ]; then return 1; fi
        return 2
    }
    umask 077
    mkdir -- "$out" || return 2
    # ^ security jq replaces invalid UTF-8 even in raw mode; compare the exact bytes before allowing it to decode fields
    "$JQ_BIN" -MRsj . <"$answer" >"$out/utf8" || return 2
    cmp -s -- "$answer" "$out/utf8" || {
        rc=$?
        if [ "$rc" -eq 1 ]; then return 1; fi
        return 2
    }
    rm -- "$out/utf8" || return 2
    "$JQ_BIN" -Mc --stream --stream-errors . <"$answer" >"$out/events" || return 2
    "$JQ_BIN" -MRsj --rawfile catalogue "$catalogue" --slurpfile events "$out/events" -f "$filter" \
        <"$answer" >"$out/candidates" || {
        rc=$?
        if [ "$rc" -eq 10 ]; then return 1; fi
        return 2
    }
    rm -- "$out/events" || return 2
)

# ^ coupled llm_payload_render writes NUL triples; unscanned uses kind, raw, line instead of kind, coordinate, raw
_llm_verdict_manifest() {
    local input="$1" record_type="" coordinate raw
    local -n files_by_wire="$2" names_by_index="$3"
    [ -f "$input" ] && [ -r "$input" ] || return 2
    while IFS= read -r -d '' record_type; do
        IFS= read -r -d '' coordinate && IFS= read -r -d '' raw || return 2
        [ -n "$coordinate" ] && [ -n "$raw" ] || return 2
        case "$record_type" in
            file)
                [ -z "${files_by_wire[$coordinate]+present}" ] || return 2
                files_by_wire["$coordinate"]="$raw"
                ;;
            path)
                _llm_verdict_coordinate "$coordinate" && [ -z "${names_by_index[$coordinate]+present}" ] || return 2
                names_by_index["$coordinate"]="$raw"
                ;;
            *) return 2 ;;
        esac
    done <"$input" && [ -z "$record_type" ] || return 2
}

# ^ coupled llm-payload.awk writes fixed headers and marks withheld and overlap rows as context; only plus rows enter the index
_llm_verdict_index() {
    local input="$1" record="" section="" coordinate key row_id rc
    local plus='^ *([1-9][0-9]*)  [+]  ' context='^ *[1-9][0-9]*     '
    local -n by_citation="$2" texts="$3" indexed_names="$4"
    [ -s "$input" ] && [ -f "$input" ] && [ -r "$input" ] || return 2
    while IFS= read -r record; do
        case "$record" in
            '=== '*)
                section="${record#'=== '}"
                case "$section" in
                    *'  [code]') section="${section%'  [code]'}" ;;
                    *'  [settings]') section="${section%'  [settings]'}" ;;
                    *) return 2 ;;
                esac
                [ -n "$section" ] || return 2
                ;;
            '@@'*) ;;
            *)
                [ -n "$section" ] || return 2
                if gsg_re "$record" "$plus"; then
                    coordinate="${BASH_REMATCH[1]}"
                    key="$coordinate:$section"
                    [ -z "${by_citation[$key]+present}" ] || return 2
                    row_id="${#texts[@]}"
                    by_citation["$key"]="$row_id"
                    texts[row_id]="${record#"${BASH_REMATCH[0]}"}"
                    if [ "$section" = :paths ]; then
                        [ -z "${indexed_names[$coordinate]+present}" ] || return 2
                        indexed_names["$coordinate"]=1
                    fi
                else
                    rc=$?
                    [ "$rc" -eq 1 ] && gsg_re "$record" "$context" || return 2
                fi
                ;;
        esac
    done <"$input" && [ -z "$record" ] || return 2
}

# ^ invariant REPLY = 0 accepted, 1 finding, 2 rejected; a higher disposition wins for repeated candidates
_llm_verdict_disposition() {
    local claim="$1" allow_line="$2" accepted="$3" raw="$4" kind="$5" rule="$6" row="$7" rc
    if [ "$claim" = finding ]; then REPLY=1; return 0; fi
    if [ "$accepted" = true ]; then
        if [ "$claim" = marker ]; then
            gsg_re "$row" 'gsg:sensitive-ok[[:blank:]]+[^[:space:]]'
            rc=$?
        else
            llm_allow_desc_verify "$allow_line" "$raw" "$kind" "$rule"
            rc=$?
        fi
        case "$rc" in
            0) REPLY=0; return 0 ;;
            1) ;;
            *) return 2 ;;
        esac
    fi
    REPLY=2
}

# ^ security keep the two git identities private; store only full fields and the address local part, folded under C
llm_verdict_identity_load() {
    local LC_ALL=C var email
    local GSG_IDENT_NAME GSG_IDENT_EMAIL GSG_IDENT_FULL
    local -a identities=()
    LLM_VERDICT_IDENTITY=()
    for var in GIT_AUTHOR_IDENT GIT_COMMITTER_IDENT; do
        git_identity_read "$var" || return 1
        email="${GSG_IDENT_EMAIL,,}"
        identities+=("${GSG_IDENT_NAME,,}" "$email" "${email%@*}" "${GSG_IDENT_FULL,,}")
    done
    LLM_VERDICT_IDENTITY=("${identities[@]}")
}

_llm_verdict_identity_drop() {
    local LC_ALL=C identity folded
    case "$1" in
        id-person-name | id-email-personal | id-account-name) ;;
        *) return 1 ;;
    esac
    folded="${2,,}"
    for identity in "${LLM_VERDICT_IDENTITY[@]}"; do
        if [ -n "$identity" ] && [ "$folded" = "$identity" ]; then return 0; fi
    done
    return 1
}

declare -ga LLM_VERDICT_IDENTITY=()

# ^ invariant args = rule, value, raw path, kind, row wire text; REPLY = keep or the C2 filter dropping it (identity organization literal star scope)
# ^ invariant one cascade for the hook and the scan, first match wins; rc 2 = rule not loaded by llm_verdict_rules_load
llm_verdict_filter_one() {
    local how=keep
    [ -n "${LLM_VERDICT_SCOPE[$1]:-}" ] || return 2
    # ^ hazard the allow helpers overwrite REPLY => decide in how, assign REPLY last
    if _llm_verdict_identity_drop "$1" "$2"; then
        how=identity
    elif llm_allow_org_drop "$1" "$2"; then
        how=organization
    elif llm_allow_drop_literal "$3" "$4" "$2" "$5"; then
        how=literal
    elif llm_allow_drop_star "$3" "$4" "$1"; then
        how=star
    elif [ "$4" = file ] && [ "${LLM_VERDICT_SCOPE[$1]}" = settings-only ] && llm_allow_is_settings "$3"; then
        how=scope
    fi
    REPLY="$how"
}

# ^ hazard rewrites LLM_ALLOW_A_VALUE => call only inside the _llm_verdict_collect subshell
# ^ coupled literal encoding with llm-payload.sh:_llm_payload_awk phase=header; apply the row wire transform to each line
# ^ perf batch only literals with non-ASCII bytes; the allow parser already rejects line breaks and other ASCII controls
_llm_verdict_wire_literals() {
    local LC_ALL=C out="$1" i
    local -a positions=() literals=() wire_literals=()
    for i in "${!LLM_ALLOW_A_KIND[@]}"; do
        if [ "${LLM_ALLOW_A_KIND[i]}" = lit ] && [[ ${LLM_ALLOW_A_VALUE[i]} == *[![:print:][:blank:]]* ]]; then
            positions+=("$i") literals+=("${LLM_ALLOW_A_VALUE[i]}")
        fi
    done
    if [ "${#positions[@]}" -eq 0 ]; then return 0; fi
    (
        set -o pipefail
        printf '%s\n' "${literals[@]}" | _llm_payload_awk -v phase=header >"$out/allow-wire"
    ) || return 2
    mapfile -t wire_literals <"$out/allow-wire" && [ "${#wire_literals[@]}" -eq "${#positions[@]}" ] &&
        rm -- "$out/allow-wire" || return 2
    for i in "${!positions[@]}"; do
        LLM_ALLOW_A_VALUE[positions[i]]="${wire_literals[i]}"
    done
}

# ^ security resolve model coordinates against one indexed chunk; only raw manifest paths may leave the checker
_llm_verdict_collect() (
    local payload="$1" chunk="$2" out="$3" catalogue="$4" LC_ALL=C
    local -A wired_files=() new_names=() added=() name_rows=() dispositions=()
    local -a wire_rows=() raw_rows=() kind_rows=() coordinates=()
    local file="" coordinate rule value claim allow_line accepted row_id raw kind key rest rejected accepted_count=0
    local identity_count=0 organization_count=0 literal_count=0 star_count=0 scope_count=0
    shopt -u nocasematch || return 2
    llm_verdict_rules_load "$catalogue" &&
        _llm_verdict_manifest "$payload/manifest" wired_files new_names &&
        _llm_verdict_index "$payload/body.$chunk" added wire_rows name_rows || return 2
    umask 077
    : >"$out/resolved" || return 2
    while IFS= read -r -d '' file; do
        IFS= read -r -d '' coordinate && IFS= read -r -d '' rule &&
            IFS= read -r -d '' value && IFS= read -r -d '' claim &&
            IFS= read -r -d '' allow_line && IFS= read -r -d '' accepted || return 2
        row_id="${added[$coordinate:$file]:-}"
        [ -n "$row_id" ] && [[ ${wire_rows[row_id]} == *"$value"* ]] || return 1
        if [ "$file" = :paths ]; then
            kind=paths raw="${new_names[$coordinate]:-}"
            name_rows["$coordinate"]=0
        else
            kind=file raw="${wired_files[$file]:-}"
        fi
        [ -n "$raw" ] || return 2
        raw_rows[row_id]="$raw" kind_rows[row_id]="$kind" coordinates[row_id]="$coordinate"
        key="$row_id:$rule:$value"
        _llm_verdict_disposition "$claim" "$allow_line" "$accepted" "$raw" "$kind" "$rule" "${wire_rows[row_id]}" || return 2
        # ^ coupled lib/audit/llm_dispatch.sh:_audit_llm_ckpt_save reads resolved; one record per candidate before the C2 filters, ten NUL-terminated fields
        printf '%s\0' "$file" "$raw" "$kind" "$coordinate" "$rule" "$value" "$REPLY" "$claim" "$allow_line" "${wire_rows[row_id]}" >>"$out/resolved" || return 2
        if [ "$REPLY" -gt "${dispositions[$key]:--1}" ]; then dispositions["$key"]="$REPLY"; fi
    done <"$out/candidates" && [ -z "$file" ] || return 2

    _llm_verdict_wire_literals "$out" || return 2
    for key in "${!dispositions[@]}"; do
        case "${dispositions[$key]}" in
            0) accepted_count=$((accepted_count + 1)); continue ;;
            1) rejected=0 ;;
            2) rejected=1 ;;
        esac
        row_id="${key%%:*}" rest="${key#*:}"
        rule="${rest%%:*}" value="${rest#*:}"
        raw="${raw_rows[row_id]}" kind="${kind_rows[row_id]}"
        llm_verdict_filter_one "$rule" "$value" "$raw" "$kind" "${wire_rows[row_id]}" || return 2
        case "$REPLY" in
            identity) identity_count=$((identity_count + 1)) ;;
            organization) organization_count=$((organization_count + 1)) ;;
            literal) literal_count=$((literal_count + 1)) ;;
            star) star_count=$((star_count + 1)) ;;
            scope) scope_count=$((scope_count + 1)) ;;
            *) printf '%s\0' "$raw" "$kind" "${coordinates[row_id]}" "$rule" "$value" "$rejected" || return 2 ;;
        esac
    done >"$out/findings" || return 2
    for coordinate in "${!name_rows[@]}"; do
        [ -n "${new_names[$coordinate]:-}" ] || return 2
        if [ "${name_rows[$coordinate]}" -eq 1 ]; then printf '%s\n' "$coordinate" || return 2; fi
    done >"$out/clean" || return 2
    printf 'accepted=%d\nidentity=%d\norganization=%d\nliteral=%d\nstar=%d\nscope=%d\n' \
        "$accepted_count" "$identity_count" "$organization_count" "$literal_count" "$star_count" "$scope_count" >"$out/counts" &&
        rm -- "$out/candidates" || return 2
)

# ^ invariant args = answer file, payload dir, chunk number, new result dir, rule catalogue; caller reads LLM_VERDICT_ERROR on rc 2
# shellcheck disable=SC2034 # the hook runner reads LLM_VERDICT_ERROR in the caller
llm_verdict_check() {
    _llm_verdict_coordinate "$3" || { LLM_VERDICT_ERROR='answer citations'; return 2; }
    LLM_VERDICT_ERROR='answer validation'
    _llm_verdict_decode "$1" "$4" "$5" 2>/dev/null || return "$?"
    LLM_VERDICT_ERROR='answer citations'
    _llm_verdict_collect "$2" "$3" "$4" "$5" 2>/dev/null || return "$?"
    LLM_VERDICT_ERROR=''
}

declare -gA LLM_VERDICT_CODE=() LLM_VERDICT_NAME=() LLM_VERDICT_SUMMARY=() LLM_VERDICT_SCOPE=()
declare -gA LLM_VERDICT_MASKED=()
LLM_VERDICT_MASK_READY=0

# ^ invariant load the shipped C1 catalogue for one reporting pass; the name column feeds only the prompt headings
llm_verdict_rules_load() {
    local catalogue="$1" header rule code name scope summary extra
    LLM_VERDICT_CODE=() LLM_VERDICT_NAME=() LLM_VERDICT_SUMMARY=() LLM_VERDICT_SCOPE=()
    [ -f "$catalogue" ] && [ -r "$catalogue" ] || return 2
    local -A codes=() names=() summaries=() scopes=()
    {
        IFS= read -r header && [ "$header" = $'rule_id\tcode\tname\tscope\tsummary' ] || return 2
        while IFS=$'\t' read -r rule code name scope summary extra; do
            [ -n "$rule" ] && [ -n "$code" ] && [ -n "$name" ] && [ -n "$summary" ] && [ -z "$extra" ] || return 2
            case "$scope" in settings-only | never) ;; *) return 2 ;; esac
            [ -z "${scopes[$rule]+present}" ] || return 2
            codes["$rule"]="$code" names["$rule"]="$name" summaries["$rule"]="$summary" scopes["$rule"]="$scope"
        done
    } <"$catalogue" 2>/dev/null || return 2
    [ "${#scopes[@]}" -gt 0 ] || return 2
    # shellcheck disable=SC2034 # LLM_VERDICT_NAME is read by lib/audit/report.sh
    for rule in "${!scopes[@]}"; do
        LLM_VERDICT_CODE["$rule"]="${codes[$rule]}" LLM_VERDICT_SUMMARY["$rule"]="${summaries[$rule]}"
        LLM_VERDICT_SCOPE["$rule"]="${scopes[$rule]}" LLM_VERDICT_NAME["$rule"]="${names[$rule]}"
    done
}

# ^ coupled T4 places oversized name rows only in unscanned; their raw paths must be masked too
_llm_verdict_unscanned_names() {
    local input="$1" record_type="" raw coordinate
    local -n omitted_names="$2"
    [ -f "$input" ] && [ -r "$input" ] || return 2
    while IFS= read -r -d '' record_type; do
        IFS= read -r -d '' raw && IFS= read -r -d '' coordinate || return 2
        [ -n "$raw" ] && _llm_verdict_coordinate "$coordinate" || return 2
        case "$record_type" in
            file) ;;
            path)
                [ -z "${omitted_names[$coordinate]+present}" ] || return 2
                omitted_names["$coordinate"]="$raw"
                ;;
            *) return 2 ;;
        esac
    done <"$input" && [ -z "$record_type" ] || return 2
}

_llm_verdict_coordinate() {
    [[ $1 == [1-9]* && $1 != *[!0-9]* ]]
}

# ^ invariant args = payload dir, union of clean indices (one decimal index per line); rc 2 leaves display disabled
llm_verdict_mask_load() {
    local payload="$1" clean_file="$2" coordinate=""
    # shellcheck disable=SC2034 # manifest_files receives the validated file records; masking uses only the names
    local -A manifest_files=() sent_names=() unsent_names=() clean_names=()
    LLM_VERDICT_MASK_READY=0 LLM_VERDICT_MASKED=()
    [ -f "$clean_file" ] && [ -r "$clean_file" ] || return 2
    _llm_verdict_manifest "$payload/manifest" manifest_files sent_names 2>/dev/null &&
        _llm_verdict_unscanned_names "$payload/unscanned" unsent_names 2>/dev/null || return 2
    {
        while IFS= read -r coordinate; do
            _llm_verdict_coordinate "$coordinate" && [ -n "${sent_names[$coordinate]:-}" ] &&
                [ -z "${unsent_names[$coordinate]:-}" ] || return 2
            clean_names["$coordinate"]=1
        done && [ -z "$coordinate" ] || return 2
    } <"$clean_file" 2>/dev/null || return 2
    for coordinate in "${!sent_names[@]}"; do
        if [ -z "${clean_names[$coordinate]:-}" ]; then
            LLM_VERDICT_MASKED["${sent_names[$coordinate]}"]="$coordinate"
        fi
    done
    for coordinate in "${!unsent_names[@]}"; do
        LLM_VERDICT_MASKED["${unsent_names[$coordinate]}"]="$coordinate"
    done
    LLM_VERDICT_MASK_READY=1
}

# ^ security use only a raw path from local scan records; REPLY is the original path or its verified alias
llm_verdict_display_path() {
    local raw="$1" coordinate
    REPLY=''
    [ "$LLM_VERDICT_MASK_READY" -eq 1 ] && [ -n "$raw" ] || return 2
    coordinate="${LLM_VERDICT_MASKED[$raw]:-}"
    if [ -n "$coordinate" ]; then REPLY="new file $coordinate"; else REPLY="${raw//${GSG_REPORT_CONTROL_CLASS}/?}"; fi
}

# ^ invariant args = raw path, coordinate, rule id, rejected bit; the model value has no argument here
# ^ invariant line 1 = path, line, rule id, code, scope; line 2 = the rule's catalogue summary, indented; #146
llm_verdict_report_line() {
    local raw="$1" coordinate="$2" rule="$3" rejected="$4" scope_text mark=''
    [ -n "$rule" ] && [ -n "${LLM_VERDICT_SUMMARY[$rule]:-}" ] && _llm_verdict_coordinate "$coordinate" || return 2
    case "${LLM_VERDICT_SCOPE[$rule]:-}" in
        settings-only) scope_text='hard-coded; move it to configuration' ;;
        never) scope_text='must not be in a repository' ;;
        *) return 2 ;;
    esac
    case "$rejected" in
        0) ;;
        1) mark='  exception rejected' ;;
        *) return 2 ;;
    esac
    llm_verdict_display_path "$raw" || return 2
    printf '%s:%s  %s (%s)  %s%s\n  %s\n' "$REPLY" "$coordinate" "$rule" "${LLM_VERDICT_CODE[$rule]}" \
        "$scope_text" "$mark" "${LLM_VERDICT_SUMMARY[$rule]}" || return 2
}
