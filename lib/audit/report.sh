# shellcheck shell=bash disable=SC2153 # AUDIT_GAP_* and AUDIT_OCC_* come from lib/audit/walk.sh and engines.sh

# ^ invariant per group g AUDIT_G_KIND[g] = finding or suppressed; AUDIT_G_OCC[g] = its first occurrence; AUDIT_G_UNITS[g] = its units, ascending
AUDIT_G_KIND=()
AUDIT_G_OCC=()
AUDIT_G_UNITS=()
declare -gA AUDIT_REFS_OF=()
declare -gA AUDIT_WT_TEXT=()
AUDIT_PATH_VALUES=()
# ^ perf a work-tree file is read up to this many bytes for the "still in the work tree" check; a value past it reads as no
AUDIT_WORKTREE_READ_MAX=33554432

# ^ invariant every with-variant occurrence is a finding; a without occurrence absent from with is suppressed; key = engine, rule, scope, path, value
# ^ security keys hold values => memory only, never printed or written
# ^ order the refs of every commit are listed here, before audit_report_status => a refs gap is counted
audit_report_build() {
    local i g u key sep=$'\x1f' kind
    local -A with_key=() group=()
    for i in "${!AUDIT_OCC_VALUE[@]}"; do
        if [ "${AUDIT_OCC_VARIANT[i]}" = with ]; then
            with_key["${AUDIT_OCC_ENGINE[i]}$sep${AUDIT_OCC_RULE[i]}$sep${AUDIT_OCC_SCOPE[i]}$sep${AUDIT_OCC_UNIT[i]}$sep${AUDIT_OCC_PATH[i]}$sep${AUDIT_OCC_LINE[i]}$sep${AUDIT_OCC_VALUE[i]}"]=1
        fi
        # ^ security an llm value is model text => never printed; its path finding masks the whole name instead
        if [ "${AUDIT_OCC_SCOPE[i]}" = path ] && [ "${AUDIT_OCC_ENGINE[i]}" = llm ]; then
            AUDIT_PATH_VALUES+=("${AUDIT_OCC_PATH[i]}")
        elif [ "${AUDIT_OCC_SCOPE[i]}" = path ]; then
            AUDIT_PATH_VALUES+=("${AUDIT_OCC_VALUE[i]}")
        fi
    done
    for i in "${!AUDIT_OCC_VALUE[@]}"; do
        kind=finding
        if [ "${AUDIT_OCC_VARIANT[i]}" = without ]; then
            key="${AUDIT_OCC_ENGINE[i]}$sep${AUDIT_OCC_RULE[i]}$sep${AUDIT_OCC_SCOPE[i]}$sep${AUDIT_OCC_UNIT[i]}$sep${AUDIT_OCC_PATH[i]}$sep${AUDIT_OCC_LINE[i]}$sep${AUDIT_OCC_VALUE[i]}"
            if [ -n "${with_key[$key]:-}" ]; then continue; fi
            kind=suppressed
        fi
        key="$kind$sep${AUDIT_OCC_ENGINE[i]}$sep${AUDIT_OCC_RULE[i]}$sep${AUDIT_OCC_SCOPE[i]}$sep${AUDIT_OCC_PATH[i]}$sep${AUDIT_OCC_VALUE[i]}"
        g="${group[$key]:-}"
        if [ -z "$g" ]; then
            g="${#AUDIT_G_KIND[@]}"
            group["$key"]="$g"
            AUDIT_G_KIND+=("$kind") AUDIT_G_OCC+=("$i") AUDIT_G_UNITS+=("")
        fi
        _audit_group_add "$g" "$i"
    done
    for g in "${!AUDIT_G_UNITS[@]}"; do
        for u in ${AUDIT_G_UNITS[g]}; do
            if [ "$u" -lt "$AUDIT_COMMITS" ]; then _audit_refs_of "${AUDIT_UNIT_ID[u]}"; fi
        done
    done
}

# ^ invariant keeps AUDIT_G_UNITS[g] ascending and unique and AUDIT_G_OCC[g] at the occurrence of its lowest unit
_audit_group_add() {
    local g="$1" i="$2" k="${AUDIT_OCC_UNIT[$2]}" u out="" placed=0
    for u in ${AUDIT_G_UNITS[g]}; do
        if [ "$u" -eq "$k" ]; then return 0; fi
        if [ "$placed" -eq 0 ] && [ "$k" -lt "$u" ]; then out+=" $k" placed=1; fi
        out+=" $u"
    done
    if [ "$placed" -eq 0 ]; then out+=" $k"; fi
    AUDIT_G_UNITS[g]="${out# }"
    if [ "$k" -lt "${AUDIT_OCC_UNIT[${AUDIT_G_OCC[g]}]}" ]; then AUDIT_G_OCC[g]="$i"; fi
}

# ^ invariant returns the exit code (0 clean, 1 findings, 3 incomplete) and sets AUDIT_STATUS; a gap or an engine error outranks findings
audit_report_status() {
    local g n=0
    for g in "${!AUDIT_G_KIND[@]}"; do
        if [ "${AUDIT_G_KIND[g]}" = finding ]; then n=$((n + 1)); fi
    done
    AUDIT_FINDINGS="$n" AUDIT_SUPPRESSED=$((${#AUDIT_G_KIND[@]} - n))
    if [ "${#AUDIT_GAP_KIND[@]}" -gt 0 ] || [ "${#AUDIT_ENGINE_ERR[@]}" -gt 0 ]; then
        AUDIT_STATUS=incomplete
        return 3
    fi
    if [ "$n" -gt 0 ]; then
        AUDIT_STATUS=findings
        return 1
    fi
    AUDIT_STATUS=clean
    return 0
}

# ^ invariant sets REPLY = the refs containing commit $1, space separated, cached; a git failure is a gap
_audit_refs_of() {
    local c="$1" ref out=""
    if [ -n "${AUDIT_REFS_OF[$c]+set}" ]; then
        REPLY="${AUDIT_REFS_OF[$c]}"
        return 0
    fi
    if ! git for-each-ref --contains "$c" --format='%(refname)' >"$AUDIT_WORK/refs.out" 2>/dev/null; then
        audit_gap refs "the refs containing commit $c could not be listed"
        AUDIT_REFS_OF["$c"]=""
        REPLY=""
        return 0
    fi
    while IFS= read -r ref || [ -n "$ref" ]; do
        if [ -n "$ref" ]; then out+="${out:+ }${ref//[[:cntrl:]]/?}"; fi
    done <"$AUDIT_WORK/refs.out"
    AUDIT_REFS_OF["$c"]="$out"
    REPLY="$out"
}

# ^ invariant sets REPLY = true, false or null (not a file finding, or a bare repository) for occurrence $1
# ^ security the file is read into memory only, up to AUDIT_WORKTREE_READ_MAX bytes; a NUL ends the read (bash cannot hold one)
_audit_in_worktree() {
    local -x LC_ALL=C
    local i="$1" path="${AUDIT_OCC_PATH[$1]}" text=""
    REPLY=null
    if [ "${AUDIT_OCC_SCOPE[i]}" != file ] || [ "$AUDIT_BARE" -eq 1 ]; then return 0; fi
    if [ -z "${AUDIT_WT_TEXT[$path]+set}" ]; then
        if [ -f "$AUDIT_TOP/$path" ] && [ ! -L "$AUDIT_TOP/$path" ]; then
            IFS= read -r -d '' -n "$AUDIT_WORKTREE_READ_MAX" text <"$AUDIT_TOP/$path"
        fi
        AUDIT_WT_TEXT["$path"]="$text"
    fi
    REPLY=false
    if [[ ${AUDIT_WT_TEXT[$path]} == *"${AUDIT_OCC_VALUE[i]}"* ]]; then REPLY=true; fi
}

# ^ invariant sets REPLY = the shown path of occurrence $1 (every value flagged in a path name masked), empty for message and identity scopes
_audit_shown_path() {
    REPLY=""
    case "${AUDIT_OCC_SCOPE[$1]}" in
        file | path) audit_path_shown "${AUDIT_OCC_PATH[$1]}" "${AUDIT_PATH_VALUES[@]}" ;;
    esac
}

# ^ invariant sets S_KIND, S_FILE, S_LINE (empty = none), S_REASON for suppressed occurrence $1; the first explanation found wins
_audit_suppressed_by() {
    local i="$1" engine="${AUDIT_OCC_ENGINE[$1]}" scope="${AUDIT_OCC_SCOPE[$1]}" path="${AUDIT_OCC_PATH[$1]}" k="${AUDIT_OCC_UNIT[$1]}" row file line marker n=0
    S_KIND=other S_FILE="" S_LINE="" S_REASON="not reported once the exemptions at HEAD apply"
    # ^ coupled lib/audit/llm.sh:_audit_llm_why writes kind US file US line US reason; an llm occurrence carries its own explanation
    if [ -n "${AUDIT_OCC_SUPP[$i]:-}" ]; then
        row="${AUDIT_OCC_SUPP[$i]}"
        S_KIND="${row%%$'\x1f'*}" row="${row#*$'\x1f'}" S_FILE="${row%%$'\x1f'*}" row="${row#*$'\x1f'}"
        S_LINE="${row%%$'\x1f'*}" S_REASON="${row#*$'\x1f'}"
        _audit_shown_path "$i"
        if [ "$S_KIND" = marker ]; then S_FILE="${REPLY:-$scope}"; fi
        S_REASON="${S_REASON//[[:cntrl:]]/?}"
        return 0
    fi
    row="${AUDIT_EXCLUDED[$path]:-}"
    if [ -n "$path" ] && [ -n "$row" ]; then
        S_KIND=ignore-file S_FILE="$GSG_IGNORE_FILE" S_LINE="${AUDIT_IGN_LINE[row]}" S_REASON="${AUDIT_IGN_REASON[row]}"
        return 0
    fi
    case "$scope" in
        file) file="$AUDIT_WORK/base/scan/u$k/$path" ;;
        message) file="$AUDIT_WORK/base/scan/m$k" ;;
        path) file="$AUDIT_WORK/base/scan/p$k" ;;
        *) file="$AUDIT_WORK/base/identity/scan/i$k" ;;
    esac
    if audit_marker_on "$engine" "$file" "${AUDIT_OCC_LINE[i]}"; then
        marker="$REPLY"
        _audit_shown_path "$i"
        S_KIND=marker S_FILE="${REPLY:-$scope}" S_LINE="${AUDIT_OCC_LINE[i]}" S_REASON="inline $marker"
        return 0
    fi
    if [ "$engine" != betterleaks ]; then return 0; fi
    if [ -f "$AUDIT_WORK/with/$GSG_REPO_GITLEAKS_IGNORE" ]; then
        while IFS= read -r line || [ -n "$line" ]; do
            n=$((n + 1))
            if [ "${line%$'\r'}" = "$path:${AUDIT_OCC_RULE[i]}:${AUDIT_OCC_LINE[i]}" ]; then
                S_KIND=gitleaksignore S_FILE=.gitleaksignore S_LINE="$n" S_REASON="fingerprint in .gitleaksignore"
                return 0
            fi
        done <"$AUDIT_WORK/with/$GSG_REPO_GITLEAKS_IGNORE"
    fi
    if [ -f "$AUDIT_WORK/with/$GSG_REPO_GITLEAKS_TOML" ]; then
        S_KIND=allowlist S_FILE=.gitleaks.toml S_REASON="allowlist in .gitleaks.toml"
    fi
    return 0
}

# ^ invariant sets G_FIRST_LABEL, G_FIRST_COMMIT (empty if uncommitted), G_COMMITS, G_REFS (space separated), G_NCOMMITS, G_UNCOMMITTED (comma separated)
_audit_group_sources() {
    local u ref
    local -A refs=()
    G_COMMITS="" G_NCOMMITS=0 G_UNCOMMITTED="" G_REFS=""
    u="${AUDIT_OCC_UNIT[${AUDIT_G_OCC[$1]}]}"
    G_FIRST_LABEL="${AUDIT_UNIT_LABEL[u]}" G_FIRST_COMMIT=""
    if [ "$u" -lt "$AUDIT_COMMITS" ]; then G_FIRST_COMMIT="${AUDIT_UNIT_ID[u]}"; fi
    for u in ${AUDIT_G_UNITS[$1]}; do
        if [ "$u" -ge "$AUDIT_COMMITS" ]; then
            G_UNCOMMITTED+="${G_UNCOMMITTED:+,}${AUDIT_UNIT_LABEL[u]}"
            continue
        fi
        G_COMMITS+="${G_COMMITS:+ }${AUDIT_UNIT_ID[u]}"
        G_NCOMMITS=$((G_NCOMMITS + 1))
        _audit_refs_of "${AUDIT_UNIT_ID[u]}"
        for ref in $REPLY; do refs["$ref"]=1; done
    done
    if [ "${#refs[@]}" -gt 0 ]; then
        G_REFS="$(printf '%s\n' "${!refs[@]}" | LC_ALL=C sort | tr '\n' ' ')"
        G_REFS="${G_REFS% }"
    fi
}

# ^ invariant prints the text report on stdout = a block per finding, the suppressed count, gaps, engine errors, the summary line last; rc 1 = a write failed
audit_report_text() {
    local g i where engine shown_wt rule
    printf '%s scan: %s (%s commits, %s roots, work tree %s)\n' "$GSG_NAME" "${AUDIT_REPO_SHOWN//[[:cntrl:]]/?}" "$AUDIT_COMMITS" "$AUDIT_ROOTS" "$AUDIT_WORKTREE" || return 1
    for g in "${!AUDIT_G_KIND[@]}"; do
        if [ "${AUDIT_G_KIND[g]}" != finding ]; then continue; fi
        i="${AUDIT_G_OCC[g]}"
        _audit_shown_path "$i"
        case "${AUDIT_OCC_SCOPE[i]}" in
            file) where="file $REPLY:${AUDIT_OCC_LINE[i]}" ;;
            path) where="path name $REPLY" ;;
            message) where="message line ${AUDIT_OCC_LINE[i]}" ;;
            *) where="${AUDIT_OCC_SCOPE[i]}" ;;
        esac
        audit_mask "${AUDIT_OCC_VALUE[i]}"
        rule="${AUDIT_OCC_RULE[i]}"
        if [ "${AUDIT_OCC_ENGINE[i]}" = llm ]; then rule+=" (${LLM_VERDICT_CODE[$rule]:-?})" REPLY=-; fi
        printf '\nFINDING  %s %s  %s  value %s\n' "${AUDIT_OCC_ENGINE[i]}" "$rule" "$where" "$REPLY" || return 1
        _audit_group_sources "$g"
        _audit_in_worktree "$i"
        case "$REPLY" in true) shown_wt=yes ;; false) shown_wt=no ;; *) shown_wt=- ;; esac
        printf '  first: %s%s; commits: %s%s; refs: %s; in work tree: %s\n' "$G_FIRST_LABEL" "${G_FIRST_COMMIT:+ $G_FIRST_COMMIT}" \
            "$G_NCOMMITS" "${G_UNCOMMITTED:+ (and ${G_UNCOMMITTED//,/, })}" "${G_REFS:--}" "$shown_wt" || return 1
    done
    printf '\n' || return 1
    if [ "$AUDIT_SUPPRESSED" -gt 0 ]; then
        printf "suppressed by the repository's exemptions: %s (--format json lists each with the entry that hid it)\n" "$AUDIT_SUPPRESSED" || return 1
    fi
    for i in "${!AUDIT_GAP_KIND[@]}"; do printf 'GAP  %s: %s\n' "${AUDIT_GAP_KIND[i]}" "${AUDIT_GAP_TEXT[i]}" || return 1; done
    for engine in "${AUDIT_ENGINES[@]}"; do
        if [ -n "${AUDIT_ENGINE_ERR[$engine]:-}" ]; then
            printf 'ENGINE  %s did not run or did not finish:\n' "$engine" || return 1
            split_lines "${AUDIT_ENGINE_ERR[$engine]}"
            printf '  %s\n' "${SPLIT_LINES[@]}" || return 1
        fi
    done
    printf '%s finding(s), %s suppressed; the scan is %s\n' "$AUDIT_FINDINGS" "$AUDIT_SUPPRESSED" \
        "$([ "$AUDIT_STATUS" = incomplete ] && printf 'incomplete (exit 3)' || printf complete)" || return 1
}

# ^ invariant sets REPLY = $1 as a JSON string; control characters are already ?; the jq pass fixes a byte not valid UTF-8
_audit_json_str() {
    local s="${1//\\/\\\\}"
    s="${s//\"/\\\"}"
    REPLY="\"${s//[[:cntrl:]]/?}\""
}

# ^ invariant sets REPLY = a JSON array of the items of $1 split at $2 (one character)
_audit_json_list() {
    local rest="$1" item out=""
    # ^ invariant each pass drops one item => at most as many passes as items
    while [ -n "$rest" ]; do
        item="${rest%%"$2"*}"
        if [ "$item" = "$rest" ]; then rest=""; else rest="${rest#*"$2"}"; fi
        _audit_json_str "$item"
        out+="${out:+,}$REPLY"
    done
    REPLY="[$out]"
}

# ^ invariant sets REPLY = the object of group $1 (findings and suppressed share the fields; suppressed adds suppressed_by)
_audit_json_group() {
    local g="$1" i="${AUDIT_G_OCC[$1]}" o line
    _audit_json_str "${AUDIT_OCC_ENGINE[i]}" && o="{\"engine\":$REPLY"
    _audit_json_str "${AUDIT_OCC_RULE[i]}" && o+=",\"rule\":$REPLY"
    _audit_json_str "${AUDIT_OCC_SCOPE[i]}" && o+=",\"scope\":$REPLY"
    _audit_shown_path "$i"
    if [ -n "$REPLY" ]; then _audit_json_str "$REPLY" && o+=",\"path\":$REPLY"; else o+=',"path":null'; fi
    line="${AUDIT_OCC_LINE[i]}"
    if [[ $line =~ ^[0-9]+$ ]]; then o+=",\"line\":$line"; else o+=',"line":null'; fi
    if [ "${AUDIT_OCC_ENGINE[i]}" = llm ]; then
        o+=',"value":null'
        _audit_json_str "${LLM_VERDICT_CODE[${AUDIT_OCC_RULE[i]}]:-?}" && o+=",\"code\":$REPLY"
        _audit_json_str "${LLM_VERDICT_NAME[${AUDIT_OCC_RULE[i]}]:-?}" && o+=",\"name\":$REPLY"
    else
        audit_mask "${AUDIT_OCC_VALUE[i]}"
        _audit_json_str "$REPLY" && o+=",\"value\":$REPLY"
    fi
    _audit_group_sources "$g"
    _audit_json_str "$G_FIRST_LABEL" && o+=",\"first\":{\"label\":$REPLY"
    if [ -n "$G_FIRST_COMMIT" ]; then _audit_json_str "$G_FIRST_COMMIT" && o+=",\"commit\":$REPLY}"; else o+=',"commit":null}'; fi
    _audit_json_list "$G_COMMITS" " " && o+=",\"commits\":$REPLY"
    _audit_json_list "$G_UNCOMMITTED" "," && o+=",\"uncommitted\":$REPLY"
    _audit_json_list "$G_REFS" " " && o+=",\"refs\":$REPLY"
    _audit_in_worktree "$i" && o+=",\"in_worktree\":$REPLY"
    if [ "${AUDIT_G_KIND[g]}" = suppressed ]; then
        _audit_suppressed_by "$i"
        _audit_json_str "$S_KIND" && o+=",\"suppressed_by\":{\"kind\":$REPLY"
        if [ -n "$S_FILE" ]; then _audit_json_str "$S_FILE" && o+=",\"file\":$REPLY"; else o+=',"file":null'; fi
        if [ -n "$S_LINE" ]; then o+=",\"line\":$S_LINE"; else o+=',"line":null'; fi
        _audit_json_str "$S_REASON" && o+=",\"reason\":$REPLY}"
    fi
    REPLY="$o}"
}

# ^ invariant prints the versioned JSON document of docs/audit.md, checked and indented by jq; rc 1 = a write failed or jq refused it
audit_report_json() {
    audit_report_json_write || return 1
    "$JQ_BIN" . "$AUDIT_WORK/report.json" 2>/dev/null
}

# ^ invariant writes the JSON document, unchecked, to $AUDIT_WORK/report.json; rc 1 = the write failed; see lib/audit/sarif.sh, its other reader
audit_report_json_write() {
    local g i engine errs findings="" suppressed="" gaps="" engines="" complete
    for g in "${!AUDIT_G_KIND[@]}"; do
        _audit_json_group "$g"
        if [ "${AUDIT_G_KIND[g]}" = finding ]; then findings+="${findings:+,}$REPLY"; else suppressed+="${suppressed:+,}$REPLY"; fi
    done
    for i in "${!AUDIT_GAP_KIND[@]}"; do
        _audit_json_str "${AUDIT_GAP_KIND[i]}" && gaps+="${gaps:+,}{\"kind\":$REPLY"
        _audit_json_str "${AUDIT_GAP_TEXT[i]}" && gaps+=",\"text\":$REPLY}"
    done
    for engine in "${AUDIT_ENGINES[@]}"; do
        _audit_json_list "${AUDIT_ENGINE_ERR[$engine]:-}" $'\n'
        errs="$REPLY" complete=true
        if [ "$errs" != "[]" ]; then complete=false; fi
        engines+="${engines:+,}{\"name\":\"$engine\",\"complete\":$complete,\"errors\":$errs}"
    done
    if [ "$AUDIT_LLM_ACTIVE" -eq 1 ]; then
        complete=true
        if [[ " ${AUDIT_GAP_KIND[*]} " == *" llm "* ]]; then complete=false; fi
        engines+="${engines:+,}{\"name\":\"llm\",\"complete\":$complete,\"errors\":[]}"
    fi
    _audit_json_str "$AUDIT_REPO_SHOWN"
    printf '{"schema":"git-secret-guard-scan","version":1,"repository":%s,"status":"%s","coverage":{"commits":%s,"roots":%s,"work_tree":"%s"},"engines":[%s],"findings":[%s],"suppressed":[%s],"gaps":[%s]}\n' \
        "$REPLY" "$AUDIT_STATUS" "$AUDIT_COMMITS" "$AUDIT_ROOTS" "$AUDIT_WORKTREE" "$engines" "$findings" "$suppressed" "$gaps" >"$AUDIT_WORK/report.json" || return 1
    return 0
}
