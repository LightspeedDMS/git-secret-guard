# shellcheck shell=bash disable=SC2034 # AUDIT_LLM_ACTIVE and AUDIT_OCC_SUPP are read by lib/audit/report.sh
# ^ invariant CLI only; the LLM pass of the scan runs after audit_engines_run and before the report; doc:docs/audit.md#the-llm-pass

# ^ invariant AUDIT_LLM_MODE = on or off (--no-llm); AUDIT_LLM_DRY = 1 for --dry-run; AUDIT_LLM_FRESH = 1 for --fresh
AUDIT_LLM_MODE=on
AUDIT_LLM_DRY=0
AUDIT_LLM_FRESH=0
# ^ invariant AUDIT_LLM_ACTIVE = 1 once the pass checked any unit => the report lists the llm engine
AUDIT_LLM_ACTIVE=0
# ^ invariant AUDIT_OCC_SUPP[i] = kind US file US line US reason of suppressed llm occurrence i; report.sh reads it before its own explanations
declare -gA AUDIT_OCC_SUPP=()
# ^ invariant AUDIT_LLM_KEYLOC[key] = "unit chunk" of every chunk of this run; AUDIT_LLM_NCHUNKS = their count
declare -gA AUDIT_LLM_KEYLOC=()
# ^ invariant AUDIT_LLM_UNIT_NCH[k] = the chunk count of unit k; _audit_llm_gaps names chunk n of it
declare -gA AUDIT_LLM_UNIT_NCH=()
AUDIT_LLM_NCHUNKS=0
AUDIT_LLM_NOTICE_REV=1
AUDIT_LLM_GAP_PREFIX='the LLM pass did not run'
AUDIT_LLM_US=$'\x1f'

# ^ invariant rc 0 = the pass may run; rc 1 = it may not and REPLY says why (a gap, or the dry run's exit 3)
_audit_llm_switches() {
    if ! llm_settings_read; then REPLY='the LLM settings cannot be read (fix with git-secret-guard llm-scan enable or disable)'; return 1; fi
    if [ "$LLM_S_ENABLED" -ne 1 ]; then REPLY='the LLM check is switched off (git-secret-guard llm-scan enable)'; return 1; fi
    llm_optout_read
    case "$LLM_OPTOUT" in
        false) REPLY='the LLM check is switched off for this repository (git config --local gsg.llmScan false)'; return 1 ;;
        unset | true) ;;
        *) REPLY='git config --local gsg.llmScan cannot be read as a boolean'; return 1 ;;
    esac
    LLM_SCAN_CLI="$LLM_S_CLI" LLM_SCAN_TIMEOUT="$LLM_S_TIMEOUT"
    LLM_SCAN_PROMPT="$GSG_ROOT/lib/scan/llm-prompt.md" LLM_SCAN_SCHEMA="$GSG_ROOT/lib/scan/llm-schema.json"
    LLM_SCAN_CATALOGUE="$GSG_ROOT/lib/scan/llm-rules.tsv"
    if ! llm_scan_assets_ok 2>/dev/null || ! llm_verdict_rules_load "$LLM_SCAN_CATALOGUE"; then REPLY='the shipped LLM assets do not match their pinned digests'; return 1; fi
    if [ "${#AUDIT_ENGINE_ERR[@]}" -gt 0 ]; then REPLY='a scanner did not finish, so the rows it passed are not known'; return 1; fi
    if [[ " ${AUDIT_GAP_KIND[*]} " == *" exemptions "* ]]; then REPLY='an exemption file at HEAD could not be applied'; return 1; fi
    return 0
}

# ^ invariant rc 0 = the notice was shown before; rc 1 = it is shown now and nothing is sent this run; rc 2 = its record cannot be read or written
# ^ coupled lib/install/uninstall.sh removes <state dir>/scan, this record with it; the hook's own notice record is never read here
_audit_llm_notice() {
    local record="${AUDIT_LLM_CKPT%/*}/notice" rev="" text
    if [ -f "$record" ] && [ ! -L "$record" ]; then
        { IFS= read -r rev <"$record"; } 2>/dev/null || return 2
        if [ "$rev" = "$AUDIT_LLM_NOTICE_REV" ]; then return 0; fi
    fi
    text="$(<"$GSG_ROOT/lib/audit/llm-notice.md")" || return 2
    llm_adapter_display "$LLM_SCAN_CLI" || return 2
    printf '%s\n' "${text//"{adapter}"/$REPLY}" >&2 || return 2
    (umask 077 && printf '%s\n' "$AUDIT_LLM_NOTICE_REV" >"$record.$$") && mv -f -- "$record.$$" "$record" || return 2
    return 1
}

# ^ invariant one gap per unit and one per chunk the pass did not check, each with its cause; a unit with no material is checked by definition
_audit_llm_gaps() {
    local k n m where
    for k in "${!AUDIT_UNIT_ID[@]}"; do
        where="$(_audit_unit_text "$k")"
        if [ -n "${AUDIT_LLM_CAUSE[$k]:-}" ]; then audit_gap llm "$where was not checked by the LLM: ${AUDIT_LLM_CAUSE[$k]}"; fi
        m="${AUDIT_LLM_UNIT_NCH[$k]:-0}"
        for ((n = 1; n <= m; n++)); do
            if [ -z "${AUDIT_LLM_CAUSE[$k $n]:-}" ]; then continue; fi
            if [ "$m" -gt 1 ]; then
                audit_gap llm "$where (chunk $n of $m) was not checked by the LLM: ${AUDIT_LLM_CAUSE[$k $n]}"
            else
                audit_gap llm "$where was not checked by the LLM: ${AUDIT_LLM_CAUSE[$k $n]}"
            fi
        done
    done
}

# ^ invariant every chunk gets a key; a chunk with no checkpoint line (any chunk in a --fresh dry run) gets a job; a failure is a cause, never an end
_audit_llm_build() {
    local w="$1" k n count dir
    if ! (umask 077 && mkdir -p -- "$w/llm"); then
        for k in "${!AUDIT_UNIT_ID[@]}"; do
            if [ -n "${AUDIT_UNIT_TARGET[k]:-}" ]; then audit_llm_cause "$k" 'its payload folder could not be made'; fi
        done
        return 0
    fi
    for k in "${!AUDIT_UNIT_ID[@]}"; do
        if [ -z "${AUDIT_UNIT_TARGET[k]:-}" ]; then continue; fi
        if [ -n "${AUDIT_UNIT_GAP[k]:-}" ]; then audit_llm_cause "$k" 'its added lines could not be extracted'; continue; fi
        dir="$w/llm/u$k"
        if ! audit_llm_unit_payload "$k" "$dir"; then audit_llm_cause "$k" "$REPLY"; continue; fi
        count="$REPLY"
        AUDIT_LLM_UNIT_NCH["$k"]="$count"
        for ((n = 1; n <= count; n++)); do
            if ! audit_llm_chunk_key "$dir" "$n"; then audit_llm_cause "$k" 'its chunk key could not be computed' "$n"; continue; fi
            AUDIT_LLM_KEYLOC["$REPLY"]="$k $n"
            AUDIT_LLM_NCHUNKS=$((AUDIT_LLM_NCHUNKS + 1))
            if [ "$AUDIT_LLM_FRESH" -eq 0 ] && [ -n "${AUDIT_LLM_DONE[$REPLY]:-}" ]; then continue; fi
            AUDIT_LLM_JOB_UNIT+=("$k") AUDIT_LLM_JOB_DIR+=("$dir") AUDIT_LLM_JOB_N+=("$n") AUDIT_LLM_JOB_KEY+=("$REPLY")
        done
    done
}

# ^ invariant prints the dry run's estimate on stdout from the adapter's estimate constants; rc 1 = the constants are unreadable (exit 3)
# ^ invariant input tokens per open chunk = passes x (prompt tokens + bytes / bytes per token); cost at list price, an upper bound (no cache discount)
_audit_llm_estimate() {
    local line t bpt call passes out pin pout p95 j bytes in=0 todo cost secs
    local -a f=()
    line="$(llm_run_call "$LLM_SCAN_CLI" estimate)" || return 1
    for t in $line; do f+=("$t"); done
    [ "${#f[@]}" -eq 7 ] || return 1
    for t in "${f[@]}"; do [[ $t =~ ^[1-9][0-9]{0,6}$ ]] || return 1; done
    bpt="${f[0]}" call="${f[1]}" passes="${f[2]}" out="${f[3]}" pin="${f[4]}" pout="${f[5]}" p95="${f[6]}"
    todo="${#AUDIT_LLM_JOB_UNIT[@]}"
    for j in "${!AUDIT_LLM_JOB_UNIT[@]}"; do
        bytes="$(wc -c <"${AUDIT_LLM_JOB_DIR[j]}/block.${AUDIT_LLM_JOB_N[j]}")" || return 1
        in=$((in + passes * (call * 10 + ${bytes//[[:space:]]/} * 100 / bpt) / 100))
    done
    out=$((out * todo))
    cost=$(((in * pin + out * pout + 999999) / 1000000))
    secs=$((((todo + AUDIT_LLM_PARALLEL - 1) / AUDIT_LLM_PARALLEL) * p95 / 10))
    printf '%s scan: dry run, nothing was sent\n' "$GSG_NAME" &&
        printf 'LLM pass: %s chunks, %s already checked, %s to send in %s calls\n' "$AUDIT_LLM_NCHUNKS" "$((AUDIT_LLM_NCHUNKS - todo))" "$todo" "$todo" &&
        printf 'estimate: about %s input and %s output tokens, at most $%d.%02d at list price, about %s minutes at %s calls at a time\n' \
            "$in" "$out" "$((cost / 100))" "$((cost % 100))" "$(((secs + 59) / 60))" "$AUDIT_LLM_PARALLEL"
}

# ^ invariant rc 0 = the CLI is found and its version is supported; rc 1 = REPLY names the cause (no chunk is sent)
_audit_llm_locate() {
    local roots git_dir common rc=0 probe="$AUDIT_WORK/llm-probe"
    if ! git_dir="$(git rev-parse --absolute-git-dir)" || ! common="$(git rev-parse --path-format=absolute --git-common-dir)"; then
        REPLY='the repository cannot be located'
        return 1
    fi
    roots="$(git rev-parse --show-toplevel 2>/dev/null)" || roots="$common"
    llm_locate "$LLM_SCAN_CLI" "$roots" "$git_dir" "$common" 2>/dev/null || rc=$?
    case "$rc" in
        0) LLM_SCAN_BIN="$REPLY" ;;
        1) REPLY="the $LLM_SCAN_CLI CLI is not installed"; return 1 ;;
        *) REPLY="the $LLM_SCAN_CLI CLI was refused"; return 1 ;;
    esac
    if ! (umask 077 && mkdir -p -- "$probe") || ! : >"$probe/registry"; then
        REPLY='its scratch folder could not be made'
        return 1
    fi
    if ! llm_run_call "$LLM_SCAN_CLI" version_ok "$LLM_SCAN_BIN" "$probe/job" "$probe/registry" >/dev/null 2>&1; then
        REPLY="the $LLM_SCAN_CLI CLI version is not supported or did not answer"
        return 1
    fi
}

# ^ invariant args = unit; loads the identities dropped for the unit (a commit's recorded author and committer, else git's own)
_audit_llm_identity() {
    local k="$1" author committer an ae cn ce
    if [ "$k" -ge "$AUDIT_COMMITS" ]; then llm_verdict_identity_load; return; fi
    { IFS= read -r author && IFS= read -r committer; } <"$AUDIT_WORK/base/identity/scan/i$k" || return 1
    an="${author% <*}" ae="${author##*<}" cn="${committer% <*}" ce="${committer##*<}"
    GIT_AUTHOR_NAME="$an" GIT_AUTHOR_EMAIL="${ae%>}" GIT_COMMITTER_NAME="$cn" GIT_COMMITTER_EMAIL="${ce%>}" llm_verdict_identity_load
}

# ^ invariant sets REPLY = kind US file US line US reason for a C2 filter or an accepted exception
_audit_llm_why() {
    local how="$1" raw="$2" coord="$3" allow_line="$4" claim="$5" i us="$AUDIT_LLM_US"
    case "$how" in
        accepted)
            if [ "$claim" = marker ]; then
                REPLY="marker$us$raw$us$coord${us}inline gsg:sensitive-ok"
                return 0
            fi
            REPLY="sensitive-info-allow$us$GSG_LLM_ALLOW_FILE$us$allow_line${us}accepted allow description"
            for i in "${!LLM_ALLOW_A_LINE[@]}"; do
                if [ "${LLM_ALLOW_A_LINE[i]}" = "$allow_line" ]; then REPLY="${REPLY%"$us"*}$us${LLM_ALLOW_A_REASON[i]}"; fi
            done
            ;;
        identity) REPLY="identity$us$us${us}the commit's own author or committer" ;;
        organization) REPLY="sensitive-info-allow$us$GSG_LLM_ALLOW_FILE$us${LLM_ALLOW_ORG_LINE[LLM_ALLOW_HIT]}$us${LLM_ALLOW_ORG_REASON[LLM_ALLOW_HIT]}" ;;
        literal | star) REPLY="sensitive-info-allow$us$GSG_LLM_ALLOW_FILE$us${LLM_ALLOW_A_LINE[LLM_ALLOW_HIT]}$us${LLM_ALLOW_A_REASON[LLM_ALLOW_HIT]}" ;;
        scope)
            if llm_allow_settings_entry "$raw" && [ "$LLM_ALLOW_HIT" -ge 0 ]; then
                REPLY="sensitive-info-allow$us$GSG_LLM_ALLOW_FILE$us${LLM_ALLOW_SETTINGS_LINE[LLM_ALLOW_HIT]}$us${LLM_ALLOW_SETTINGS_REASON[LLM_ALLOW_HIT]}"
            else
                REPLY="settings-location$us$us${us}a configuration location of the built-in list, where the rule allows the value"
            fi
            ;;
        *) return 1 ;;
    esac
}

# ^ invariant args = unit, scope, path, line, rule, value, variant, why; appends one occurrence of engine llm
_audit_llm_occ() {
    AUDIT_OCC_VARIANT+=("$7") AUDIT_OCC_ENGINE+=(llm) AUDIT_OCC_RULE+=("$5") AUDIT_OCC_SCOPE+=("$2")
    AUDIT_OCC_UNIT+=("$1") AUDIT_OCC_PATH+=("$3") AUDIT_OCC_LINE+=("$4") AUDIT_OCC_VALUE+=("$6")
    if [ -n "$8" ]; then AUDIT_OCC_SUPP["$((${#AUDIT_OCC_VALUE[@]} - 1))"]="$8"; fi
}

# ^ invariant args = unit, joined candidate (raw kind line rule value), its disposition, joined claim (claim allow line row); appends one occurrence
_audit_llm_place() {
    local k="$1" d="$2" disp="$3" c="$4" us="$AUDIT_LLM_US" raw kind coord rule value claim allow_line row scope=file path line n
    # ^ why split from the right, not the left; wire text has no control byte, a raw path may hold \x1f
    value="${d##*"$us"}" d="${d%"$us"*}" rule="${d##*"$us"}" d="${d%"$us"*}" coord="${d##*"$us"}" d="${d%"$us"*}"
    kind="${d##*"$us"}" raw="${d%"$us"*}"
    claim="${c%%"$us"*}" c="${c#*"$us"}" allow_line="${c%%"$us"*}" row="${c#*"$us"}"
    path="$raw" line="$coord"
    if [ "$kind" = paths ]; then
        scope=path
        for n in "${!AUDIT_NAME[@]}"; do
            if [ "${n%%/*}" = "$k" ] && [ "${AUDIT_NAME[$n]}" = "$raw" ]; then line="${n#*/}"; fi
        done
    elif [ "$raw" = ":message ${AUDIT_UNIT_ID[k]}" ]; then
        scope=message path=""
    fi
    if [ "$disp" -eq 0 ]; then
        _audit_llm_why accepted "$raw" "$coord" "$allow_line" "$claim"
        _audit_llm_occ "$k" "$scope" "$path" "$line" "$rule" "$value" without "$REPLY"
        return 0
    fi
    llm_verdict_filter_one "$rule" "$value" "$raw" "$kind" "$row" || return 1
    if [ "$REPLY" = keep ]; then
        _audit_llm_occ "$k" "$scope" "$path" "$line" "$rule" "$value" with ""
        return 0
    fi
    _audit_llm_why "$REPLY" "$raw" "$coord" "$allow_line" "$claim" || return 1
    _audit_llm_occ "$k" "$scope" "$path" "$line" "$rule" "$value" without "$REPLY"
}

# ^ invariant args = work dir, unit, the record indexes of the unit; resolves raw path and row from the rebuilt chunks, keeps the highest disposition
# ^ coupled lib/scan/llm-verdict.sh:_llm_verdict_collect keeps the highest disposition per candidate (0 accepted < 1 finding < 2 rejected); same rule here
_audit_llm_merge_unit() {
    local w="$1" k="$2" dir="$1/llm/u$2" i raw row id d us="$AUDIT_LLM_US"
    # ^ hazard a name the helpers' namerefs use (texts, files_by_wire, ...) => circular name reference; keep the au_ prefix
    local -A au_files=() au_names=() best=() rec=() loaded=() au_cites=() au_seen=()
    local -a au_texts=()
    shift 2
    _llm_verdict_manifest "$dir/manifest" au_files au_names || return 1
    for i in "$@"; do
        if [ -z "${loaded[${R_N[i]}]:-}" ]; then
            au_cites=() au_texts=() au_seen=()
            _llm_verdict_index "$dir/body.${R_N[i]}" au_cites au_texts au_seen || return 1
            loaded=(["${R_N[i]}"]=1)
        fi
        id="${au_cites[${R_COORD[i]}:${R_FILE[i]}]:-}"
        if [ "${R_KIND[i]}" = paths ]; then raw="${au_names[${R_COORD[i]}]:-}"; else raw="${au_files[${R_FILE[i]}]:-}"; fi
        [ -n "$id" ] && [ -n "$raw" ] || return 1
        row="${au_texts[id]}"
        d="$raw$us${R_KIND[i]}$us${R_COORD[i]}$us${R_RULE[i]}$us${R_VALUE[i]}"
        if [ -z "${best[$d]+set}" ] || [ "${R_DISP[i]}" -gt "${best[$d]}" ]; then best["$d"]="${R_DISP[i]}" rec["$d"]="${R_CLAIM[i]}$us${R_ALLOW[i]}$us$row"; fi
    done
    _audit_llm_identity "$k" || { audit_llm_cause "$k" 'its author and committer could not be read'; return 0; }
    for d in "${!best[@]}"; do _audit_llm_place "$k" "$d" "${best[$d]}" "${rec[$d]}" || return 1; done
}

# ^ invariant the C2 filters run here, after every chunk, with HEAD's allow file of this run => a resumed chunk follows today's exceptions
# ^ invariant only records of the first line of a key count (first[key] = its line number); a later line of the same key is ignored whole
_audit_llm_merge() {
    local w="$1" key lineno file kind coord rule value disp claim allow_line loc k snap="$1/llm-ckpt"
    local -A first=() by_unit=()
    R_N=() R_FILE=() R_KIND=() R_COORD=() R_RULE=() R_VALUE=() R_DISP=() R_CLAIM=() R_ALLOW=()
    _llm_verdict_wire_literals "$w/llm" || return 1
    : >"$snap" || return 1
    if [ -f "$AUDIT_LLM_CKPT/chunks.jsonl" ]; then cp -- "$AUDIT_LLM_CKPT/chunks.jsonl" "$snap" || return 1; fi
    audit_llm_ckpt_keys "$snap" >"$w/llm-keys" || return 1
    while read -r key lineno; do
        if [ -z "${first[$key]:-}" ]; then first["$key"]="$lineno"; fi
    done <"$w/llm-keys"
    # ^ security a checked chunk with no line left (uninstall, a concurrent --fresh) => a gap, never a silent pass
    # ^ see test:test_ctrl_c_during_the_llm_pass_exits_130_with_no_report_ends_the_cli_and_the_rerun_resumes
    for key in "${!AUDIT_LLM_KEYLOC[@]}"; do
        if [ -n "${AUDIT_LLM_DONE[$key]:-}" ] && [ -z "${first[$key]:-}" ]; then
            loc="${AUDIT_LLM_KEYLOC[$key]}"
            audit_llm_cause "${loc% *}" 'its saved answer is no longer in the checkpoint' "${loc#* }"
        fi
    done
    audit_llm_ckpt_records "$snap" >"$w/llm-records" || return 1
    while IFS= read -r -d '' key && IFS= read -r -d '' lineno && IFS= read -r -d '' file && IFS= read -r -d '' kind &&
        IFS= read -r -d '' coord && IFS= read -r -d '' rule && IFS= read -r -d '' value && IFS= read -r -d '' disp &&
        IFS= read -r -d '' claim && IFS= read -r -d '' allow_line; do
        if [ "${first[$key]:-}" != "$lineno" ]; then continue; fi
        loc="${AUDIT_LLM_KEYLOC[$key]:-}"
        if [ -z "$loc" ]; then continue; fi
        k="${loc% *}"
        # ^ invariant an unmergeable record or unit => a gap of its unit only; every other unit's findings still reach the report
        if ! [[ $disp =~ ^[012]$ ]]; then audit_llm_cause "$k" 'its saved answers could not be merged'; continue; fi
        R_N+=("${loc#* }") R_FILE+=("$file") R_KIND+=("$kind") R_COORD+=("$coord") R_RULE+=("$rule") R_VALUE+=("$value")
        R_DISP+=("$disp") R_CLAIM+=("$claim") R_ALLOW+=("$allow_line")
        by_unit["$k"]+="$((${#R_N[@]} - 1)) "
    done <"$w/llm-records"
    for k in "${!by_unit[@]}"; do
        # shellcheck disable=SC2086 # the record indexes are words by design
        _audit_llm_merge_unit "$w" "$k" ${by_unit[$k]} || audit_llm_cause "$k" 'its saved answers could not be merged'
    done
}

# ^ invariant args = work dir; rc 0, or rc 3 for a dry run unable to run or estimate; any other failure = a gap of kind llm, never an end without report
# ^ security nothing is sent in a dry run, on the first run (the notice), or before the scanners' verdicts are known and free of errors
audit_llm_run() {
    local w="$1" rc=0
    if [ "$AUDIT_LLM_MODE" = off ]; then return 0; fi
    if ! _audit_llm_switches; then
        if [ "$AUDIT_LLM_DRY" -eq 1 ]; then printf '%s: scan: dry run: %s\n' "$GSG_NAME" "$REPLY" >&2; return 3; fi
        audit_gap llm "$AUDIT_LLM_GAP_PREFIX: $REPLY"
        return 0
    fi
    if ! llm_allow_load "$w" "$LLM_SCAN_CATALOGUE" 2>"$w/llm-allow.err"; then
        first_message "$w/llm-allow.err"
        audit_gap llm "$AUDIT_LLM_GAP_PREFIX: $GSG_LLM_ALLOW_FILE at HEAD is invalid (${REPLY:-no message})"
        if [ "$AUDIT_LLM_DRY" -eq 1 ]; then printf '%s: scan: dry run: %s\n' "$GSG_NAME" "${AUDIT_GAP_TEXT[${#AUDIT_GAP_TEXT[@]} - 1]}" >&2; return 3; fi
        return 0
    fi
    audit_llm_flags
    if ! audit_llm_signature || ! audit_llm_ckpt_open; then
        audit_gap llm "$AUDIT_LLM_GAP_PREFIX: its checkpoint under the state directory cannot be used"
        if [ "$AUDIT_LLM_DRY" -eq 1 ]; then printf '%s: scan: dry run: the checkpoint cannot be read\n' "$GSG_NAME" >&2; return 3; fi
        return 0
    fi
    if [ "$AUDIT_LLM_FRESH" -eq 1 ] && [ "$AUDIT_LLM_DRY" -eq 0 ] && ! audit_llm_ckpt_drop; then
        audit_gap llm "$AUDIT_LLM_GAP_PREFIX: --fresh could not remove the checkpoint"
        return 0
    fi
    _audit_llm_build "$w"
    if [ "$AUDIT_LLM_DRY" -eq 1 ]; then
        _audit_llm_estimate && return 0
        printf '%s: scan: dry run: the estimate basis of the %s adapter cannot be read\n' "$GSG_NAME" "$LLM_SCAN_CLI" >&2
        return 3
    fi
    if [ "${#AUDIT_LLM_JOB_UNIT[@]}" -gt 0 ]; then
        _audit_llm_notice || rc=$?
        case "$rc" in
            0) ;;
            1)
                audit_gap llm "$AUDIT_LLM_GAP_PREFIX: the first scan that would send to the LLM shows the notice above and sends nothing; run the scan again"
                return 0
                ;;
            *) audit_gap llm "$AUDIT_LLM_GAP_PREFIX: its notice record cannot be read or written"; return 0 ;;
        esac
        if ! _audit_llm_locate; then
            audit_gap llm "$AUDIT_LLM_GAP_PREFIX: $REPLY"
            return 0
        fi
        audit_llm_dispatch
    fi
    AUDIT_LLM_ACTIVE=1
    _audit_llm_merge "$w" || audit_gap llm "the LLM verdicts could not be merged into the report"
    _audit_llm_gaps
}
