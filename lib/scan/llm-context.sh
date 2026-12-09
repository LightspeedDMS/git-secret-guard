# shellcheck shell=bash

LLM_CONTEXT_OUT=''
LLM_CONTEXT_TPID='' LLM_CONTEXT_TPGID='' LLM_CONTEXT_BPID='' LLM_CONTEXT_BPGID=''

# ^ security this scope uses the same staged snapshot and HEAD policies as the primary scan; its outputs never enter report_results
llm_context_start() {
    local scan_work="$1" policy
    [ -s "$LLM_SCAN_PAYLOAD/positions" ] || return 0
    LLM_CONTEXT_OUT="$scan_work/llm-context"
    mkdir -- "$LLM_CONTEXT_OUT" || return 1
    for policy in "$GSG_REPO_GITLEAKS_TOML" "$GSG_REPO_GITLEAKS_IGNORE"; do
        if [ -f "$scan_work/$policy" ]; then
            cp -- "$scan_work/$policy" "$LLM_CONTEXT_OUT/$policy" || return 1
        fi
    done
    proc_start_runner trufflehog "$LLM_SCAN_PAYLOAD/context" "$LLM_CONTEXT_OUT" LLM_CONTEXT_TPID LLM_CONTEXT_TPGID &&
        proc_start_runner betterleaks "$LLM_SCAN_PAYLOAD/context" "$LLM_CONTEXT_OUT" LLM_CONTEXT_BPID LLM_CONTEXT_BPGID
}

# ^ security use metadata from the private reports; common scanner display rows have already lost the raw path and the end line
# ^ invariant emits only raw path, first and last line as NUL fields; an unknown or unrepresentable path fails the whole private scope
llm_context_report() {
    local source="$1" shape="$2" root="$3" windows="$4"
    # shellcheck disable=SC2016 # jq variables
    "$JQ_BIN" -j --arg shape "$shape" --arg root "$root/" --argjson windows "$windows" '
        def position: if type == "number" and . >= 1 and . <= 2147483647 and floor == . then tostring else "?" end;
        def row($file; $first; $last):
            if ($file | type) != "string" or ($file | index("\u0000") != null or index("\ufffd") != null) then error("path") else
                ($file | if $windows == 1 then gsub("\\\\"; "/") else . end
                    | ltrimstr($root) | ltrimstr("./")) as $raw
                | $raw, "\u0000", ($first | position), "\u0000", ($last | position), "\u0000"
            end;
        if $shape == "betterleaks" then
            if type == "array" then .[] else error("shape") end
            | row(.File; .StartLine; .EndLine)
        else
            .SourceMetadata.Data.Filesystem | row(.file; .line; .end_line)
        end' "$source"
}

# ^ invariant all matching lines of a range are withheld; a missing end withholds the complete file
# ^ security intersect with the prepared line index instead of trusting a scanner number as a loop bound
llm_context_hits() {
    local file first last key line path scanner
    local -A scope_paths=() scope_lines=() failed_paths=() starts=() ends=()
    local -a paths=()
    while IFS=$'\t' read -r key line; do
        _llm_payload_path "$key"
        scope_paths["$REPLY"]=1
        scope_lines["$key:$line"]=1
    done <"$LLM_SCAN_PAYLOAD/positions" || return 1
    for scanner in "${GSG_SCANNERS[@]}"; do
        while IFS= read -r -d '' file; do
            IFS= read -r -d '' first && IFS= read -r -d '' last || return 1
            case "$file" in
                .gitleaksignore.gsg-committed | .betterleaksignore.gsg-committed)
                    if [ -d "$LLM_CONTEXT_OUT/betterleaks-tree" ]; then file="${file%.gsg-committed}"; fi ;;
            esac
            [ -n "$file" ] && [ -n "${scope_paths[$file]:-}" ] || return 1
            if [[ $first == '?' || $last == '?' ]] || [ "$last" -lt "$first" ]; then
                failed_paths["$file"]=1
            else
                paths+=("$file")
                starts[${#paths[@]}]="$first" ends[${#paths[@]}]="$last"
            fi
        done <"$LLM_CONTEXT_OUT/$scanner.private" || return 1
        [ -z "$file" ] || return 1
    done

    # ^ security only actual prepared positions can become hits, including all context positions between StartLine and EndLine
    local i
    local -A by_path=()
    local -a previous=()
    for i in "${!paths[@]}"; do
        path="${paths[i]}"
        previous[i + 1]="${by_path[$path]:-0}"
        by_path["$path"]="$((i + 1))"
    done
    for key in "${!scope_lines[@]}"; do
        line="${key##*:}"
        _llm_payload_path "${key%:*}"
        path="$REPLY"
        for ((i = ${by_path[$path]:-0}; i > 0; i = previous[i])); do
            if [ "$line" -ge "${starts[$i]}" ] && [ "$line" -le "${ends[$i]}" ]; then
                printf '%s\0%s\0' "$path" "$line" || return 1
                break
            fi
        done
    done >"$LLM_SCAN_PAYLOAD/context.hits" || return 1
    for file in "${!failed_paths[@]}"; do
        printf '%s\0' "$file" || return 1
    done >"$LLM_SCAN_PAYLOAD/context.failed"
}

# ^ security an incomplete or unattributable scanner result withholds the whole private scope, including any otherwise clean context
llm_context_withhold() {
    local key line='' prior_path=''
    : >"$LLM_SCAN_PAYLOAD/context.hits" || return 1
    while IFS=$'\t' read -r key line; do
        if [ "$key" = "$prior_path" ]; then continue; fi
        _llm_payload_path "$key"
        printf '%s\0' "$REPLY" || return 1
        prior_path="$key"
    done <"$LLM_SCAN_PAYLOAD/positions" >"$LLM_SCAN_PAYLOAD/context.failed"
}

llm_context_collect() {
    local root="$LLM_SCAN_PAYLOAD/context" windows=0 file scanner
    if proc_is_windows; then
        windows=1
        root="$(cygpath -m "$root")" || return 1
    fi
    [ -f "$LLM_CONTEXT_OUT/trufflehog.errors" ] && [ ! -s "$LLM_CONTEXT_OUT/trufflehog.errors" ] &&
        [ -f "$LLM_CONTEXT_OUT/betterleaks.errors" ] && [ ! -s "$LLM_CONTEXT_OUT/betterleaks.errors" ] &&
        [ -f "$LLM_CONTEXT_OUT/trufflehog.json" ] && [ -s "$LLM_CONTEXT_OUT/betterleaks.json" ] || return 1
    llm_context_report "$LLM_CONTEXT_OUT/trufflehog.json" trufflehog "$root" "$windows" >"$LLM_CONTEXT_OUT/trufflehog.private" ||
        return 1
    {
        for file in "$LLM_CONTEXT_OUT"/betterleaks{,-extra}.json; do
            if [ -f "$file" ]; then llm_context_report "$file" betterleaks "$root" "$windows" || return 1; fi
        done
    } >"$LLM_CONTEXT_OUT/betterleaks.private" || return 1
    # ^ security a found marker without a row of its own scanner => its report was lost; rc 1 withholds all; see report.sh:_report_cross_check
    for scanner in "${GSG_SCANNERS[@]}"; do
        if [ -e "$LLM_CONTEXT_OUT/$scanner.found" ] && [ ! -s "$LLM_CONTEXT_OUT/$scanner.private" ]; then return 1; fi
    done
    [ -s "$LLM_CONTEXT_OUT/trufflehog.private" ] || [ -s "$LLM_CONTEXT_OUT/betterleaks.private" ] || return 0
    llm_context_hits
}

# ^ invariant waits for both private results without forwarding stderr or letting a context failure affect the primary verdict
llm_context_finish() {
    local rc=0 i
    : >"$LLM_SCAN_PAYLOAD/context.hits" && : >"$LLM_SCAN_PAYLOAD/context.failed" || return 1
    [ -s "$LLM_SCAN_PAYLOAD/positions" ] || return 0
    [ -n "$LLM_CONTEXT_TPID" ] && [ -n "$LLM_CONTEXT_BPID" ] || { llm_context_withhold; return; }
    for ((i = 0; i < (LLM_SCAN_TIMEOUT + 1) * LLM_RUN_TICKS_PER_S; i++)); do
        llm_scan_time_left 1 || break
        if ! kill -0 "$LLM_CONTEXT_TPID" 2>/dev/null && ! kill -0 "$LLM_CONTEXT_BPID" 2>/dev/null; then
            wait "$LLM_CONTEXT_TPID" || rc=1
            LLM_CONTEXT_TPID=''
            wait "$LLM_CONTEXT_BPID" || rc=1
            LLM_CONTEXT_BPID=''
            if [ "$rc" -eq 0 ] && llm_context_collect; then return 0; fi
            break
        fi
        sleep "$LLM_RUN_TICK_S" || break
    done
    llm_context_withhold
}

llm_context_stop() {
    proc_signal_group "$LLM_CONTEXT_TPGID" "$LLM_CONTEXT_TPID"
    proc_signal_group "$LLM_CONTEXT_BPGID" "$LLM_CONTEXT_BPID"
    proc_wait_groups "$GSG_PROC_GRACE_TICKS" "$LLM_CONTEXT_TPGID" "$LLM_CONTEXT_TPID" "$LLM_CONTEXT_BPGID" "$LLM_CONTEXT_BPID"
    LLM_CONTEXT_TPID='' LLM_CONTEXT_TPGID='' LLM_CONTEXT_BPID='' LLM_CONTEXT_BPGID=''
}
