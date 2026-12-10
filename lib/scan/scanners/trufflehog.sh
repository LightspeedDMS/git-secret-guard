# shellcheck shell=bash

# ^ why our own parse of Raw, not Redacted == Raw; 3.99.2 leaves pwd=, secret= and accessToken= values unredacted (#151)
# ^ security a form outside the strict shape (userinfo, @, %, a credential-named property) keeps its row
# ^ see test:test_real_formats_a07_jdbc_urls_with_any_credential_part_still_block
GSG_TRUFFLEHOG_JQ_NO_CREDENTIAL='def no_credential:
    type == "object" and .DetectorName == "JDBC" and ((.RawV2 // "") == "")
    and ((.Raw | type) == "string")
    and (.Raw | test("^jdbc:[a-z][a-z0-9]*(:[a-z][a-z0-9]*)*://[a-z0-9._-]+(:[0-9]+)?(/[a-z0-9._-]*)*([;?&][a-z0-9._-]+=[a-z0-9._-]*)*$"; "i"))
    and (.Raw | test("[;?&][a-z0-9._-]*(user|pass|pwd|secret|token|key|cred|auth|login)[a-z0-9._-]*="; "i") | not);
'

trufflehog_rows() {
    local results="$1" rows="$2" windows="$3" prefixes="$4" scope="$5"
    # ^ security unmatched paths go to the primary report => no scanner row is discarded
    # shellcheck disable=SC2016 # jq program, not shell
    "$JQ_BIN" -r --argjson prefixes "$prefixes" --argjson scope "$scope" --arg windows "$windows" "$GSG_JQ_CLEAN$GSG_TRUFFLEHOG_JQ_NO_CREDENTIAL"'
        (if type == "object" then . else error("not an object") end)
        | select(no_credential | not)
        | (.SourceMetadata.Data.Filesystem // {}) as $fs
        | ($fs.line // 0) as $line
        | ($fs.file // "?" | if $windows == "1" then gsub("\\\\"; "/") else . end) as $file
        | (first($prefixes | keys[] as $i | select($file | startswith($prefixes[$i])) | $i) // 0) as $source
        | select($source == $scope)
        | ["trufflehog", (.DetectorName // "?" | clean), "match",
           ($file | ltrimstr($prefixes[$scope]) | clean),
           (if ($line | type) == "number" and $line >= 1 then ($line | floor | tostring) else "?" end)]
        | @tsv' "$results" >"$rows" 2>/dev/null
}

# ^ invariant rc 0 only when the results file holds at least one result and every result passes no_credential
trufflehog_all_without_credential() {
    local verdict
    # shellcheck disable=SC2016 # jq program, not shell
    verdict="$("$JQ_BIN" -s "$GSG_TRUFFLEHOG_JQ_NO_CREDENTIAL"'length >= 1 and all(.[]; no_credential)' "$1" 2>/dev/null)" || return 1
    [ "$verdict" = true ]
}

scan_trufflehog() {
    local scan_dir="$1" out="$2"
    shift 2
    local errs="$out/trufflehog.errors"
    local results="$out/trufflehog.json" log="$out/trufflehog.log"
    local rc problem completed dir prefix prefixes i found=0 parse_failed=0 windows=0
    local -a dirs=("$scan_dir") outputs=("$out" "$@") prefix_list=()
    for dir in "$@"; do dirs+=("$dir/$GSG_SCAN_DIR_NAME"); done
    for dir in "${outputs[@]}"; do
        : >"$dir/trufflehog.rows" && : >"$dir/trufflehog.errors" || return 1
    done

    if problem="$(tool_unusable trufflehog "${TRUFFLEHOG_BIN:-}")" || problem="$(tool_unusable timeout "${TIMEOUT_BIN:-}")"; then
        printf 'trufflehog: %s; nothing was scanned\n' "$problem" >"$errs" || return 1
        return 0
    fi

    # ^ why timeout --foreground, not plain timeout; plain timeout makes its own process group => the hook's group kill misses it
    # ^ see test:test_int_signal_stops_the_scanners_and_removes_the_private_temp_dir

    # ^ why --local-dev, not the overseer wrapper; 3.99.2 overseer hashes and re-executes the binary => Go init twice, 1.29 vs 0.63 CPU-s per scan
    # ^ external overseer also answers its own sanity-check variable and takes the timeout's SIGTERM as a restart signal
    # ^ see test:test_real_trufflehog_runs_without_overseer_whatever_its_probe_variable_says

    # ^ why unverified in --results, not the old value; 3.99.2 still filters and every result is Verified=false, the old value returns nothing at rc 0
    # ^ security --no-verification => no credential is tested against a vendor; the dead proxy is the second line
    (
        scanner_dead_proxy_env || exit 1
        exec "$TIMEOUT_BIN" --foreground -k 5 "$SCAN_TIMEOUT_SECONDS" "$TRUFFLEHOG_BIN" filesystem "${dirs[@]}" \
            --results=verified,unverified,unknown --fail --fail-on-scan-errors --no-verification --no-update --json --no-color \
            --local-dev >"$results" 2>"$log"
    )
    rc=$?

    # ^ security jq stderr dropped everywhere below => its parse errors would quote the candidate value
    if [ -s "$results" ]; then
        if gsg_is_windows; then windows=1; fi
        for dir in "${dirs[@]}"; do
            prefix="$dir"
            # ^ external Windows results use native paths => match their mixed form after converting backslashes in jq
            if [ "$windows" -eq 1 ]; then prefix="$(cygpath -m "$dir")" || return 1; fi
            prefix_list+=("$prefix/")
        done
        # shellcheck disable=SC2016
        prefixes="$("$JQ_BIN" -nc '$ARGS.positional' --args "${prefix_list[@]}" 2>/dev/null)" || return 1
        for i in "${!outputs[@]}"; do
            dir="${outputs[$i]}"
            if ! trufflehog_rows "$results" "$dir/trufflehog.rows" "$windows" "$prefixes" "$i"; then
                : >"$dir/trufflehog.rows" || return 1
                parse_failed=1
            elif [ -s "$dir/trufflehog.rows" ]; then
                found=1
                if [ "$rc" -eq 183 ]; then : >"$dir/trufflehog.found" || return 1; fi
            fi
        done
        if [ "$parse_failed" -eq 1 ]; then
            printf 'trufflehog: could not parse its results; failing closed\n' >>"$errs" || return 1
        fi
    fi

    if [ "$rc" -eq 124 ]; then
        printf 'trufflehog: timed out after %ss; the scan did not complete\n' "$SCAN_TIMEOUT_SECONDS" >>"$errs" || return 1
    elif [ "$rc" -eq 183 ]; then
        # ^ security preserve the exit-status marker even if no scope received a finding => the report still blocks (#31)
        # ^ invariant no marker only when every result was read and none carries a credential (#151); an empty or unreadable file keeps it
        if [ "$found" -eq 0 ] && ! { [ "$parse_failed" -eq 0 ] && trufflehog_all_without_credential "$results"; }; then
            : >"$out/trufflehog.found" || return 1
            if [ "$parse_failed" -eq 0 ]; then
                printf 'trufflehog: reported findings (exit 183) but returned no readable results\n' >>"$errs" || return 1
            fi
        fi
    elif [ "$rc" -ne 0 ]; then
        printf 'trufflehog: scan failed (exit %s)\n' "$rc" >>"$errs" || return 1
    fi

    # ^ hazard a tool exiting 0 without scanning (wrong binary, /bin/true) => completion needs the "finished scanning" line with chunks >= 1
    # ^ external 3.99.2 logs chunks = 1 for blank-only content, 0 only for an empty tree
    # ^ see test:test_a_completion_line_with_zero_chunks_is_an_error_for_a_non_empty_tree
    if [ "$rc" -eq 0 ] || [ "$rc" -eq 183 ]; then
        # shellcheck disable=SC2016
        completed="$("$JQ_BIN" -Rs '[split("\n")[] | fromjson?
            | select(type == "object" and .msg == "finished scanning" and (.chunks | type) == "number" and .chunks >= 1)] | length' "$log" 2>/dev/null)"
        case "$completed" in
            [1-9]*) ;;
            *) printf 'trufflehog: did not report a completed scan (no "finished scanning" log line with chunks >= 1); failing closed\n' >>"$errs" || return 1 ;;
        esac
    fi

    # ^ hazard 3.99.2 --fail-on-scan-errors still exits 0 on an unreadable file => error-level log lines are scan errors too
    # ^ security only the log "msg" is printed; structured fields can carry verifier URLs holding the candidate value
    # shellcheck disable=SC2016
    if ! "$JQ_BIN" -rRs "$GSG_JQ_CLEAN"'
        [split("\n")[] | fromjson?
         | select(type == "object" and ((.level // "") | tostring | test("^(error|dpanic|panic|fatal)$")))
         | "trufflehog: " + ((.msg // "error-level log line without a message") | clean | .[0:300])]
        | unique | .[0:5][]' "$log" >>"$errs" 2>/dev/null; then
        printf 'trufflehog: could not read its log; failing closed\n' >>"$errs" || return 1
    fi
    return 0
}
