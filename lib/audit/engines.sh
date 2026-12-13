# shellcheck shell=bash disable=SC2034 # AUDIT_ENGINES and the occurrence arrays are read by lib/audit/report.sh

AUDIT_ENGINES=(trufflehog betterleaks)
# ^ security occurrence i holds its value in AUDIT_OCC_VALUE[i], in memory only; nothing writes it to a file, stdout or stderr
AUDIT_OCC_VARIANT=()
AUDIT_OCC_ENGINE=()
AUDIT_OCC_RULE=()
AUDIT_OCC_SCOPE=()
AUDIT_OCC_UNIT=()
AUDIT_OCC_PATH=()
AUDIT_OCC_LINE=()
AUDIT_OCC_VALUE=()
# ^ security AUDIT_OCC_MORE[i] set = trufflehog occurrence i has a secret part outside Raw or a multi-line Raw; value = its parts, LF-joined; memory only
declare -gA AUDIT_OCC_MORE=()
declare -gA AUDIT_ENGINE_ERR=()

# ^ invariant args = engine, text; the text comes from an adapter's errors file or names a mapping failure, never a value
audit_engine_error() {
    AUDIT_ENGINE_ERR["$1"]+="${AUDIT_ENGINE_ERR[$1]:+$'\n'}${2//[[:cntrl:]]/?}"
}

# ^ invariant args = work dir; rc 1 = a write or an adapter failed internally; an engine unable to scan is recorded as its own error
audit_engines_run() {
    local w="$1" v rc
    scan_tree_has_file "$w/base/scan"
    rc=$?
    if [ "$rc" -eq 1 ]; then scan_tree_has_file "$w/base/identity"; rc=$?; fi
    case "$rc" in
        0) ;;
        1) return 0 ;;
        *) return 1 ;;
    esac
    _audit_trufflehog "$w" || return 1
    for v in with without; do _audit_betterleaks "$w" "$v" || return 1; done
}

# ^ why one trufflehog run over both variants, not two; it reads no repository policy, only the blanked markers differ
# ^ invariant prefix i of the run = 0 with/scan, 1 with/identity/scan, 2 without/scan, 3 without/identity/scan
_audit_trufflehog() {
    local w="$1" out f s file line rule value whole more n=0 rows=0 windows=0 prefixes
    local -a outs=("$w/with" "$w/with/identity" "$w/without" "$w/without/identity") prefix_list=() run_variant=(with with without without) run_root=(scan identity scan identity)
    if ! scan_trufflehog "$w/with/scan" "${outs[0]}" "${outs[@]:1}"; then
        audit_engine_error trufflehog "trufflehog: its scan step failed internally"
        return 0
    fi
    for out in "${outs[@]}"; do
        _audit_errors_file trufflehog "$out/trufflehog.errors" || return 1
        if [ -s "$out/trufflehog.rows" ]; then rows=$((rows + $(wc -l <"$out/trufflehog.rows"))); fi
    done
    if [ ! -s "$w/with/trufflehog.json" ]; then
        if [ "$rows" -ne 0 ]; then audit_engine_error trufflehog "trufflehog: its results could not be read again"; fi
        return 0
    fi
    if gsg_is_windows; then windows=1; fi
    for out in "${outs[@]}"; do
        f="$out/scan"
        if [ "$windows" -eq 1 ]; then f="$(cygpath -m "$f")" || return 1; fi
        prefix_list+=("$f/")
    done
    # shellcheck disable=SC2016 # jq program, not shell
    prefixes="$("$JQ_BIN" -nc '$ARGS.positional' --args "${prefix_list[@]}" 2>/dev/null)" || return 1
    # ^ security jq stderr dropped => a parse error would quote the value; NUL in a value becomes ? (no contains( or inside(, see #143)
    # ^ security RawV2/SecretParts outside Raw, a multi-line Raw or a decoded finding (DecoderName != PLAIN) have no exact row => field 6 = 1, 7 = parts
    # ^ see test:test_the_whole_history_the_work_tree_and_head_exemptions_are_scanned_and_no_value_is_printed
    # shellcheck disable=SC2016 # jq program, not shell
    "$JQ_BIN" -j --argjson prefixes "$prefixes" --arg windows "$windows" "$GSG_JQ_CLEAN$GSG_TRUFFLEHOG_JQ_NO_CREDENTIAL"'
        select(type == "object") | select(no_credential | not)
        | (.Raw // "" | tostring) as $raw
        | [(.RawV2, (.SecretParts | if type == "object" or type == "array" then .[] else empty end))
           | select(. != null) | (if type == "string" then . else tojson end) | select(. != "")
           | select(. as $p | $raw | index($p) | not)] as $off
        | (.SourceMetadata.Data.Filesystem // {}) as $fs
        | ($fs.file // "" | tostring | if $windows == "1" then gsub("\\\\"; "/") else . end) as $file
        | (first($prefixes | keys[] as $i | select($file | startswith($prefixes[$i])) | $i) // -1) as $s
        | [($s | tostring), (if $s >= 0 then $file | ltrimstr($prefixes[$s]) else "" end),
           (if ($fs.line | type) == "number" and $fs.line >= 1 then ($fs.line | floor | tostring) else "?" end),
           (.DetectorName // "?" | clean), ($raw | explode | map(if . == 0 then 63 else . end) | implode),
           (if ($off | length) > 0 or ($raw | test("\n")) or ((.DecoderName // "PLAIN") != "PLAIN") then "1" else "0" end),
           ([$off[] | ., ((if $raw == "" then . else split($raw)[] end) | splits("[\\s:;,|@]+"))] | join("\n")
            | explode | map(if . == 0 then 63 else . end) | implode)]
        | map(. + "\u0000") | add' "$w/with/trufflehog.json" >"$w/trufflehog.values" 2>/dev/null || {
        audit_engine_error trufflehog "trufflehog: its results could not be read again"
        return 0
    }
    while IFS= read -r -d '' s && IFS= read -r -d '' file && IFS= read -r -d '' line && IFS= read -r -d '' rule && IFS= read -r -d '' value &&
        IFS= read -r -d '' whole && IFS= read -r -d '' more; do
        n=$((n + 1))
        if [[ ! $s =~ ^[0-3]$ ]] || ! _audit_occ_add "${run_variant[s]}" trufflehog "$rule" "${run_root[s]}" "$file" "$line" "$value"; then
            audit_engine_error trufflehog "trufflehog: a finding could not be traced to a commit or a file"
            continue
        fi
        # ^ coupled _audit_occ_add appends one element => last index
        if [ "$whole" != 0 ]; then AUDIT_OCC_MORE["$((${#AUDIT_OCC_VALUE[@]} - 1))"]="$more"; fi
    done <"$w/trufflehog.values"
    if [ "$n" -ne "$rows" ]; then audit_engine_error trufflehog "trufflehog: $n results read again, $rows reported"; fi
    return 0
}

# ^ invariant args = engine, errors file; each line = one error of the engine
_audit_errors_file() {
    local line
    if [ ! -s "$2" ]; then return 0; fi
    while IFS= read -r line || [ -n "$line" ]; do audit_engine_error "$1" "$line"; done <"$2"
}

# ^ invariant args = work dir, variant; scans each root holding a file with the variant dir as policy (HEAD's files only in with/)
_audit_betterleaks() {
    local w="$1" v="$1/$2" j
    if [ "$2" = with ] && [ "$AUDIT_POLICY_BL" -eq 1 ]; then
        for ((j = 0; j < AUDIT_LAYERS; j++)); do _audit_betterleaks_root "$2" "$v" "$v/layers/L$j" "layer:$j" || return 1; done
        _audit_betterleaks_root "$2" "$v" "$v/rest" scan || return 1
    else
        _audit_betterleaks_root "$2" "$v" "$v" scan || return 1
    fi
    _audit_betterleaks_root "$2" "$v" "$v/identity" identity
}

# ^ invariant args = variant, policy dir, out dir (its scan/ is scanned), root kind; the identity root is $policy/identity => the adapter turns PII rules off
_audit_betterleaks_root() {
    local variant="$1" policy="$2" out="$3" root="$4" rc
    scan_tree_has_file "$out/scan"
    rc=$?
    if [ "$rc" -eq 1 ]; then return 0; fi
    if [ "$rc" -ne 0 ]; then return 1; fi
    if ! scan_betterleaks "$out/scan" "$out" "$policy"; then
        audit_engine_error betterleaks "betterleaks: its scan step failed internally"
        return 0
    fi
    _audit_errors_file betterleaks "$out/betterleaks.errors" || return 1
    _audit_betterleaks_values "$variant" "$out" "$root"
}

# ^ why the redacted report's columns, not its Secret; the adapter passes --redact => the value is cut from the scanned file at the reported bytes
# ^ external 1.9.0 columns are 1-based, inclusive and count bytes; a match over several lines ends at EndColumn of EndLine
_audit_betterleaks_values() {
    local variant="$1" out="$2" root="$3" report rule file line sl sc el ec i q key windows=0
    local -a sls=() scs=() els=() ecs=()
    local -A queue=()
    if gsg_is_windows; then windows=1; fi
    for report in "$out/betterleaks.json" "$out/betterleaks-extra.json"; do
        if [ ! -s "$report" ]; then continue; fi
        # ^ coupled lib/scan/scanners/betterleaks.sh:betterleaks_collect builds the row's rule, file and line the same way; the join key relies on it
        # shellcheck disable=SC2016 # jq program, not shell
        "$JQ_BIN" -j --arg suffix "$GSG_BETTERLEAKS_RENAMED_SUFFIX" --arg names "${GSG_BETTERLEAKS_IGNORE_NAMES[*]}" --arg windows "$windows" "$GSG_JQ_CLEAN"'
            (if type == "array" then .[] else empty end) | select(type == "object")
            | (.File // "?" | tostring | if $windows == "1" then gsub("\\\\"; "/") else . end) as $file
            | ($file | rtrimstr($suffix)) as $base
            | [(.RuleID // "?" | clean),
               ((if ($file | endswith($suffix)) and (($names | split(" ")) | index($base)) then $base else $file end) | clean),
               (if (.StartLine | type) == "number" and .StartLine >= 1 then (.StartLine | floor | tostring) else "?" end),
               ((.StartColumn // 0) | tostring), ((.EndLine // 0) | tostring), ((.EndColumn // 0) | tostring)]
            | map(. + "\u0000") | add' "$report" >"$out/betterleaks.positions" 2>/dev/null || {
            audit_engine_error betterleaks "betterleaks: its report could not be read again"
            return 0
        }
        while IFS= read -r -d '' rule && IFS= read -r -d '' file && IFS= read -r -d '' sl && IFS= read -r -d '' sc &&
            IFS= read -r -d '' el && IFS= read -r -d '' ec; do
            queue["$rule"$'\t'"$file"$'\t'"$sl"]+="${#sls[@]} "
            sls+=("$sl") scs+=("$sc") els+=("$el") ecs+=("$ec")
        done <"$out/betterleaks.positions"
    done
    if [ ! -s "$out/betterleaks.rows" ]; then return 0; fi
    # ^ invariant queue[rule TAB file TAB line] = unused position indexes of the key in report order => each position serves one row
    while IFS=$'\t' read -r _ rule _ file line; do
        key="$rule"$'\t'"$file"$'\t'"$line"
        q="${queue[$key]:-}" i="${q%% *}"
        if [ -z "$q" ] || ! audit_cut_value "$out/scan/$file" "${sls[i]}" "${scs[i]}" "${els[i]}" "${ecs[i]}" ||
            ! _audit_occ_add "$variant" betterleaks "$rule" "$root" "$file" "$AUDIT_CUT_LINE" "$REPLY"; then
            audit_engine_error betterleaks "betterleaks: a finding could not be traced to a commit or a file"
            continue
        fi
        queue["$key"]="${q#* }"
    done <"$out/betterleaks.rows"
    return 0
}

# ^ invariant args = file, start line, start column, end line, end column (1-based, inclusive, bytes); REPLY = the bytes between, lines joined by LF
# ^ invariant AUDIT_CUT_LINE = the line the value starts on; rc 1 = a position outside the file or past the end of its line
# ^ external 1.9.0 puts a match opening with line N's newline at column length + 1 of N, EndColumn one short (#179) => cut from N+1 column 1
audit_cut_value() {
    local -x LC_ALL=C
    local file="$1" sl="$2" sc="$3" el="$4" ec="$5" line n=0 out=""
    [[ $sl =~ ^[1-9][0-9]*$ && $sc =~ ^[1-9][0-9]*$ && $el =~ ^[1-9][0-9]*$ && $ec =~ ^[1-9][0-9]*$ ]] && [ "$el" -ge "$sl" ] && [ -f "$file" ] || return 1
    while [ "$n" -lt "$el" ] && IFS= read -r line; do
        n=$((n + 1))
        if [ "$n" -lt "$sl" ]; then continue; fi
        if [ "$n" -eq "$sl" ] && [ "$sl" -lt "$el" ] && [ "$sc" -eq "$((${#line} + 1))" ]; then
            sl=$((sl + 1)) sc=1 ec=$((ec + 1))
            continue
        fi
        if { [ "$n" -eq "$sl" ] && [ "$sc" -gt "${#line}" ]; } || { [ "$n" -eq "$el" ] && [ "$ec" -gt "${#line}" ]; } ||
            { [ "$sl" -eq "$el" ] && [ "$sc" -gt "$ec" ]; }; then
            return 1
        fi
        if [ "$sl" -eq "$el" ]; then
            out="${line:sc-1:ec-sc+1}"
        elif [ "$n" -eq "$sl" ]; then
            out="${line:sc-1}"
        elif [ "$n" -lt "$el" ]; then
            out+=$'\n'"$line"
        else
            out+=$'\n'"${line:0:ec}"
        fi
    done <"$file"
    [ "$n" -eq "$el" ] || return 1
    REPLY="$out" AUDIT_CUT_LINE="$sl"
}

# ^ invariant args = variant, engine, rule, root (scan, identity, layer:<j>), file below the root, line, value; rc 1 = the file maps to no unit
_audit_occ_add() {
    local variant="$1" engine="$2" rule="$3" root="$4" file="$5" line="$6" value="$7" k scope path=""
    case "$root:$file" in
        layer:*)
            k="${AUDIT_LAYER_UNIT[${root#layer:}/$file]:-}" scope=file path="$file"
            ;;
        scan:u*/*)
            k="${file%%/*}" k="${k#u}" scope=file path="${file#*/}"
            ;;
        scan:m*)
            k="${file#m}" scope=message
            ;;
        scan:p*)
            k="${file#p}" scope=path
            [[ $line =~ ^[0-9]+$ ]] || return 1
            path="${AUDIT_NAME[$k/$line]:-}"
            [ -n "$path" ] || return 1
            ;;
        identity:i*)
            k="${file#i}"
            case "$line" in 1) scope=author ;; 2) scope=committer ;; *) return 1 ;; esac
            ;;
        *) return 1 ;;
    esac
    [[ $k =~ ^[0-9]+$ ]] && [ -n "${AUDIT_UNIT_ID[k]:-}" ] || return 1
    AUDIT_OCC_VARIANT+=("$variant") AUDIT_OCC_ENGINE+=("$engine") AUDIT_OCC_RULE+=("$rule") AUDIT_OCC_SCOPE+=("$scope")
    AUDIT_OCC_UNIT+=("$k") AUDIT_OCC_PATH+=("$path") AUDIT_OCC_LINE+=("$line") AUDIT_OCC_VALUE+=("$value")
}
