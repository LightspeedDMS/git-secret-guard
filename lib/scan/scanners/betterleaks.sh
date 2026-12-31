# shellcheck shell=bash

GSG_BETTERLEAKS_RENAMED_SUFFIX=.gsg-committed
GSG_BETTERLEAKS_IGNORE_NAMES=(.gitleaksignore .betterleaksignore)
GSG_BETTERLEAKS_LOG_LINES=5000
GSG_BETTERLEAKS_SHOWN_MAX=5
GSG_BETTERLEAKS_MSG_MAX=300
GSG_BETTERLEAKS_KILL_AFTER_SECONDS=5
GSG_BETTERLEAKS_TIMEOUT_RC=124
GSG_BETTERLEAKS_KEY_RULE=aws-access-key-id
# ^ coupled the 12 ported rules of betterleaks-rule.toml (#228); a HEAD .gitleaks.toml turns our other rules off, never these 13
GSG_BETTERLEAKS_OWN_RULES="$GSG_BETTERLEAKS_KEY_RULE,powershell-securestring-plaintext,gradle-credentials-password,php-mysql-connect-password"
GSG_BETTERLEAKS_OWN_RULES+=",python-db-connect-password,sql-create-user-password,psexec-password,powercli-viserver-password,netrc-password"
GSG_BETTERLEAKS_OWN_RULES+=",perl-dbi-connect-password,windows-unattend-password,ansible-vault-block,gpp-cpassword"
# ^ coupled keep these IDs with the pii-* rules of betterleaks-rule.toml; they are disabled only for the commit identity input
GSG_BETTERLEAKS_PII_RULES=pii-us-ssn,pii-us-ssn-context,pii-ssn-keyword,pii-credit-card,pii-phone-context,pii-phone-keyword,pii-iban
GSG_BETTERLEAKS_IGNORE_MAX_LINES=20000
GSG_BETTERLEAKS_IGNORE_TOO_LONG_RC=2
# ^ external lib/scan/betterleaks-rule.toml sits beside lib/scan/scanners => the path comes from this file, never from settings or the environment
GSG_BETTERLEAKS_RULE_FILE="${BASH_SOURCE[0]%/*}/../betterleaks-rule.toml"

betterleaks_scan_inputs() {
    local scan_dir="$1" work="$2" extra_work rc
    shift 2
    if [ "$#" -gt 0 ]; then
        betterleaks_scan_bundle "$scan_dir" "$work" "$@"
        rc=$?
        if [ "$rc" -ne 2 ]; then return "$rc"; fi
    fi
    scan_betterleaks "$scan_dir" "$work" || return "$?"
    for extra_work in "$@"; do
        scan_betterleaks "$extra_work/$GSG_SCAN_DIR_NAME" "$extra_work" "$work" || return "$?"
    done
}

# ^ invariant rc 2 requests separate scans for HEAD policy or a staged path collision; other failures block
# ^ why keep original paths at the root, not prefix staged paths; Betterleaks rules can use anchored path patterns
betterleaks_scan_bundle() {
    local scan_dir="$1" work="$2" bundle="$2/betterleaks-bundle" staged="" message="" identity="" i dir out
    local staged_root="$work/$GSG_STAGED_SCOPE/$GSG_SCAN_DIR_NAME"
    local message_root="$work/$GSG_SCAN_DIR_NAME" identity_root="$work/$GSG_IDENTITY_SCOPE/$GSG_SCAN_DIR_NAME"
    local bundle_root="$bundle/$GSG_SCAN_DIR_NAME"
    shift 2
    if [ -f "$work/$GSG_REPO_GITLEAKS_TOML" ] || [ -f "$work/$GSG_REPO_GITLEAKS_IGNORE" ]; then return 2; fi
    local -a dirs=("$scan_dir") outputs=("$work" "$@")
    for dir in "$@"; do dirs+=("$dir/$GSG_SCAN_DIR_NAME"); done
    for i in "${!dirs[@]}"; do
        case "${dirs[$i]}" in
            "$staged_root") staged="${outputs[$i]}" ;;
            "$message_root") message="${outputs[$i]}" ;;
            "$identity_root") identity="${outputs[$i]}" ;;
            *) return 1 ;;
        esac
    done
    if [ -n "$staged" ]; then
        if { [ -n "$message" ] && [ -e "$staged_root/$GSG_MESSAGE_SCAN_NAME" ]; } ||
            { [ -n "$identity" ] && [ -e "$staged_root/$GSG_IDENTITY_SCOPE" ]; }; then return 2; fi
    fi
    mkdir -- "$bundle" || return 1
    if [ -n "$staged" ]; then
        cp -a -- "$staged_root" "$bundle_root" || return 1
    else
        mkdir -- "$bundle_root" || return 1
    fi
    [ -d "$bundle_root" ] || return 1
    if [ -n "$message" ]; then
        cp -- "$message_root/$GSG_MESSAGE_SCAN_NAME" "$bundle_root/$GSG_MESSAGE_SCAN_NAME" &&
            [ -s "$bundle_root/$GSG_MESSAGE_SCAN_NAME" ] || return 1
    fi
    if [ -n "$identity" ]; then
        cp -- "$identity_root/$GSG_IDENTITY_SCOPE" "$bundle_root/$GSG_IDENTITY_SCOPE" &&
            [ -s "$bundle_root/$GSG_IDENTITY_SCOPE" ] || return 1
    fi
    scan_betterleaks "$bundle_root" "$bundle" "$work" "${identity:+bundled}" || return 1

    for out in "${outputs[@]}"; do
        : >"$out/betterleaks.rows" && : >"$out/betterleaks.errors" || return 1
    done
    mv -- "$bundle/betterleaks.errors" "$work/betterleaks.errors" && [ ! -e "$bundle/betterleaks.errors" ] || return 1
    betterleaks_route_rows "$bundle" "$work" "$staged" "$message" "$identity"
}

# ^ security builtins route redacted rows and their findings markers => a lost report still blocks
betterleaks_route_rows() {
    local bundle="$1" work="$2" staged="$3" message="$4" identity="$5" row path dest routed=0
    while IFS= read -r row || [ -n "$row" ]; do
        path="${row%$'\t'*}"
        path="${path##*$'\t'}"
        case "$path" in
            "$GSG_MESSAGE_SCAN_NAME") dest="${message:-$staged}" ;;
            "$GSG_IDENTITY_SCOPE") dest="${identity:-$staged}" ;;
            *) dest="$staged" ;;
        esac
        dest="${dest:-$work}"
        printf '%s\n' "$row" >>"$dest/betterleaks.rows" || return 1
        if [ -e "$bundle/betterleaks.found" ]; then : >"$dest/betterleaks.found" || return 1; fi
        routed=1
    done <"$bundle/betterleaks.rows" || return 1
    if [ -e "$bundle/betterleaks.found" ] && [ "$routed" -eq 0 ]; then : >"$work/betterleaks.found" || return 1; fi
}

# ^ why our own rule, not the built-ins alone; 1.9.0 reports an AWS key ID only with its secret within 5 lines; a lone ID needs our rule
# ^ invariant no HEAD config = one run with built-in rules plus our rule; a HEAD config = its own run exactly as written plus a rule-only run
scan_betterleaks() {
    local scan_dir="$1" out="$2" policy="${3:-$2}" identity_mode="${4:-}"
    local rows="$out/betterleaks.rows" errs="$out/betterleaks.errors"
    local conf="$out/betterleaks.toml" ignore_dir="$out/betterleaks-ignore"
    local problem tree rc extra=0 run_conf="$out/betterleaks.toml"
    local -a rule_flags=()
    # ^ invariant out and scan dirs absolute => the cd in betterleaks_scan_once cannot invalidate the config/report/ignore paths
    case "$out" in /*) ;; *) return 1 ;; esac
    case "$scan_dir" in /*) ;; *) return 1 ;; esac
    [ -d "$scan_dir" ] || return 1
    : >"$rows" && : >"$errs" || return 1

    if problem="$(tool_unusable betterleaks "${BETTERLEAKS_BIN:-}")" || problem="$(tool_unusable timeout "${TIMEOUT_BIN:-}")"; then
        printf 'betterleaks: %s; nothing was scanned\n' "$problem" >"$errs" || return 1
        return 0
    fi
    if [ ! -r "$GSG_BETTERLEAKS_RULE_FILE" ]; then
        printf 'betterleaks: the shipped rule file %s is unreadable; nothing was scanned\n' "$GSG_BETTERLEAKS_RULE_FILE" >"$errs" || return 1
        return 0
    fi
    # ^ security only rc 0 (match) and rc 2 (no record, an old install keeps scanning) scan; rc 1 (differs) and any other code block, as status does
    # ^ order before betterleaks_stage_tree and any scan => betterleaks never starts on an edited rule file
    problem="$(rule_file_hash_check "$GSG_BETTERLEAKS_RULE_FILE")"
    rc=$?
    if [ "$rc" -ne 0 ] && [ "$rc" -ne 2 ]; then
        if [ "$rc" -ne 1 ]; then problem="cannot be checked (the hash check returned $rc)"; fi
        printf 'betterleaks: the shipped rule file %s %s; nothing was scanned; reinstall git-secret-guard from a checkout or a release (bin/git-secret-guard install)\n' \
            "$GSG_BETTERLEAKS_RULE_FILE" "$problem" >"$errs" || return 1
        return 0
    fi

    # ^ security explicit --config and --gitleaks-ignore-path => a commit cannot mute itself with its own .gitleaks.toml, .betterleaks.toml or ignore file
    # ^ security only copies the hook took from HEAD are honored; the staged or working-tree versions never reach --config / --gitleaks-ignore-path
    mkdir -p -- "$ignore_dir" || return 1
    { printf '[extend]\nuseDefault = true\n\n' && cat -- "$GSG_BETTERLEAKS_RULE_FILE"; } >"$conf" || return 1
    run_conf="$conf"
    # ^ security the identity scope is outside the file scan roots => repo paths and rule overrides cannot change its credential-only policy
    if [ "$identity_mode" = bundled ]; then
        printf '\n[[allowlists]]\ntargetRules = ["%s"]\npaths = ["^%s$"]\n' \
            "${GSG_BETTERLEAKS_PII_RULES//,/\",\"}" "$GSG_IDENTITY_SCOPE" >>"$conf" || return 1
    elif [ "$scan_dir" = "$policy/$GSG_IDENTITY_SCOPE/$GSG_SCAN_DIR_NAME" ]; then
        rule_flags=(--disable-rule "$GSG_BETTERLEAKS_PII_RULES")
    else
        if [ -f "$policy/$GSG_REPO_GITLEAKS_TOML" ]; then
            run_conf="$policy/$GSG_REPO_GITLEAKS_TOML"
            extra=1
        fi
        if [ -f "$policy/$GSG_REPO_GITLEAKS_IGNORE" ]; then
            betterleaks_write_ignore "$policy/$GSG_REPO_GITLEAKS_IGNORE" "$ignore_dir/.gitleaksignore" "$errs"
            rc=$?
            if [ "$rc" -eq "$GSG_BETTERLEAKS_IGNORE_TOO_LONG_RC" ]; then return 0; fi
            if [ "$rc" -ne 0 ]; then return 1; fi
        fi
    fi
    tree="$(betterleaks_stage_tree "$scan_dir" "$out")" || return 1

    betterleaks_scan_once betterleaks "$tree" "$run_conf" "$ignore_dir" "$out/betterleaks" "$scan_dir" "$errs" "$rows" "${rule_flags[@]}" || return 1
    if [ "$extra" -eq 1 ]; then
        betterleaks_scan_once "betterleaks (own rules)" "$tree" "$conf" "$ignore_dir" "$out/betterleaks-extra" \
            "$scan_dir" "$errs" "$out/betterleaks-extra.rows" --enable-rule "$GSG_BETTERLEAKS_OWN_RULES" || return 1
        cat -- "$out/betterleaks-extra.rows" >>"$rows" || return 1
    fi
    betterleaks_drop_pair_key_rows "$rows"
}

# ^ security betterleaks honors root .gitleaksignore and .betterleaksignore whatever --gitleaks-ignore-path says; nested ones are ignored (probed on 1.9.0)
# ^ why rename in a copy, not delete; the added lines of the file stay scanned
# ^ invariant prints the tree to scan, the scan dir itself when no root ignore file exists, else a copy with each one renamed
betterleaks_stage_tree() {
    local scan_dir="$1" out="$2" name tree="$1"
    local -a renamed=()
    for name in "${GSG_BETTERLEAKS_IGNORE_NAMES[@]}"; do
        if [ -e "$scan_dir/$name" ]; then renamed+=("$name"); fi
    done
    if [ "${#renamed[@]}" -gt 0 ]; then
        tree="$out/betterleaks-tree"
        cp -a -- "$scan_dir" "$tree" || return 1
        for name in "${renamed[@]}"; do
            if [ -e "$tree/$name$GSG_BETTERLEAKS_RENAMED_SUFFIX" ]; then return 1; fi
            mv -- "$tree/$name" "$tree/$name$GSG_BETTERLEAKS_RENAMED_SUFFIX" || return 1
        done
    fi
    printf '%s\n' "$tree"
}

# ^ invariant args = label, scan tree, config, ignore dir, file stem (<stem>.json and <stem>.log), scan dir, errors file (appended), rows file (overwritten)
# ^ security --validation is never passed => betterleaks makes no network request (probed on 1.9.0, off by default and one request with the flag)
# ^ why cwd = scan dir with path ".", not an absolute path; fingerprints become "src/a.txt:rule:N", usable in a committed .gitleaksignore
betterleaks_scan_once() {
    local label="$1" tree="$2" conf="$3" ignore_dir="$4" stem="$5" scan_dir="$6" errs="$7" rows="$8" rc
    shift 8
    (
        cd -- "$tree" || exit 1
        scanner_dead_proxy_env || exit 1
        exec "$TIMEOUT_BIN" --foreground -k "$GSG_BETTERLEAKS_KILL_AFTER_SECONDS" "$SCAN_TIMEOUT_SECONDS" "$BETTERLEAKS_BIN" dir . \
            --config "$conf" "$@" --gitleaks-ignore-path "$ignore_dir" --redact \
            --report-format json --report-path "$stem.json" --exit-code "$GSG_BETTERLEAKS_LEAK_RC" \
            --no-banner --no-color >/dev/null 2>"$stem.log"
    )
    rc=$?
    betterleaks_collect "$label" "$rc" "$stem.json" "$scan_dir" "$rows" "$errs" || return 1
    betterleaks_log_errors "$label" "$stem.log" >>"$errs"
}

# ^ why add a mapped line, not rename the rule; an aws-access-token fingerprint must also mute a lone key ID (our aws-access-key-id rule reports it)
# ^ invariant pure data transform, no TOML; the file is bounded and every other line is copied verbatim; rc 0 ok, TOO_LONG_RC = error recorded in ERRS
betterleaks_write_ignore() {
    local src="$1" dst="$2" errs="$3" line cr=$'\r'
    local -a lines=()
    mapfile -t -n "$((GSG_BETTERLEAKS_IGNORE_MAX_LINES + 1))" lines <"$src" || return 1
    if [ "${#lines[@]}" -gt "$GSG_BETTERLEAKS_IGNORE_MAX_LINES" ]; then
        printf 'betterleaks: .gitleaksignore at HEAD has more than %s lines; nothing was scanned\n' "$GSG_BETTERLEAKS_IGNORE_MAX_LINES" >"$errs" || return 1
        return "$GSG_BETTERLEAKS_IGNORE_TOO_LONG_RC"
    fi
    : >"$dst" || return 1
    for line in "${lines[@]}"; do
        printf '%s\n' "$line" >>"$dst" || return 1
        if [[ $line =~ ^(.+):aws-access-token:([0-9]+)(${cr}?)$ ]]; then
            printf '%s:%s:%s%s\n' "${BASH_REMATCH[1]}" "$GSG_BETTERLEAKS_KEY_RULE" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}" >>"$dst" || return 1
        fi
    done
}

# ^ invariant args = label, run status, report, scan dir, rows file (overwritten), errors file (appended); rows are scanner, rule, status, file, line
# shellcheck disable=SC2016
betterleaks_collect() {
    local label="$1" rc="$2" report="$3" scan_dir="$4" rows="$5" errs="$6" nrows windows=0
    if gsg_is_windows; then windows=1; fi
    : >"$rows" || return 1
    # ^ security the exit status said findings; a builtin records it in the out dir (both runs share the marker) for report_results (#31)
    if [ "$rc" -eq "$GSG_BETTERLEAKS_LEAK_RC" ]; then : >"${rows%/*}/betterleaks.found" || return 1; fi
    if [ "$rc" -eq "$GSG_BETTERLEAKS_TIMEOUT_RC" ]; then
        printf '%s: timed out after %ss; the scan did not complete\n' "$label" "$SCAN_TIMEOUT_SECONDS" >>"$errs" || return 1
    elif [ "$rc" -ne 0 ] && [ "$rc" -ne "$GSG_BETTERLEAKS_LEAK_RC" ]; then
        printf '%s: scan failed (exit %s)\n' "$label" "$rc" >>"$errs" || return 1
    elif [ ! -s "$report" ]; then
        printf '%s: no report was written (exit %s); failing closed\n' "$label" "$rc" >>"$errs" || return 1
    # ^ external betterleaks.exe is assumed to write backslashes into File (unverified) => they become "/" before the prefix is trimmed
    # ^ security jq stderr dropped => parse errors quote the input
    elif ! "$JQ_BIN" -r --arg prefix "$scan_dir/" --arg suffix "$GSG_BETTERLEAKS_RENAMED_SUFFIX" --arg names "${GSG_BETTERLEAKS_IGNORE_NAMES[*]}" --arg windows "$windows" \
        "$GSG_JQ_CLEAN"'
            (if type == "array" then .[] else error("not an array") end)
            | (if type == "object" then . else error("not an object") end)
            | (.StartLine // 0) as $line
            | (.File // "?" | (if $windows == "1" then gsub("\\\\"; "/") else . end) | ltrimstr($prefix)) as $file
            | ($file | rtrimstr($suffix)) as $base
            | ["betterleaks", (.RuleID // "?" | clean), "match",
               ((if ($file | endswith($suffix)) and (($names | split(" ")) | index($base)) then $base else $file end) | clean),
               (if ($line | type) == "number" and $line >= 1 then ($line | floor | tostring) else "?" end)]
            | @tsv' "$report" >"$rows" 2>/dev/null; then
        : >"$rows" || return 1
        printf '%s: could not parse its report; failing closed\n' "$label" >>"$errs" || return 1
    else
        nrows="$(wc -l <"$rows")" || return 1
        if [ "$rc" -eq "$GSG_BETTERLEAKS_LEAK_RC" ] && [ "$nrows" -eq 0 ]; then
            printf '%s: reported leaks (exit %s) but its report holds none\n' "$label" "$rc" >>"$errs" || return 1
        fi
    fi
    return 0
}

# ^ why drop the key-ID row, not the token row; aws-access-token and our rule both match the ID line of a pair, one finding must not print twice
# ^ invariant only a key-ID row sharing file and line with an aws-access-token row goes; a lone ID on any other line stays
betterleaks_drop_pair_key_rows() {
    local rows="$1" tmp="$1.pairs"
    awk -F'\t' -v key="$GSG_BETTERLEAKS_KEY_RULE" '
        NR == FNR { if ($2 == "aws-access-token") seen[$4 "\t" $5] = 1; next }
        !($2 == key && (($4 "\t" $5) in seen))' "$rows" "$rows" >"$tmp" || return 1
    mv -f -- "$tmp" "$rows"
}

# ^ hazard 1.9.0 exits 0 or 42 after "WRN skipping file" (unreadable input) => skipped files are scan errors
# ^ invariant output of this function is appended to the errors file; any line printed here blocks the commit via report_results
betterleaks_log_errors() {
    local label="$1" log="$2" line msg shown=0
    local -a lines=()
    mapfile -t -n "$((GSG_BETTERLEAKS_LOG_LINES + 1))" lines <"$log" || return 1
    if [ "${#lines[@]}" -gt "$GSG_BETTERLEAKS_LOG_LINES" ]; then
        printf '%s: its log exceeds %s lines; failing closed\n' "$label" "$GSG_BETTERLEAKS_LOG_LINES" || return 1
    fi
    for line in "${lines[@]:0:$GSG_BETTERLEAKS_LOG_LINES}"; do
        if [[ $line == *$'\e'* ]]; then line="$(strip_ansi "$line")"; fi
        if [[ $line =~ ^[^[:space:]]+[[:space:]]+(ERR|FTL)[[:space:]]+(.*)$ ]]; then
            msg="${BASH_REMATCH[2]}"
        elif [[ $line =~ ^[^[:space:]]+[[:space:]]+WRN[[:space:]]+(skipping[[:space:]].*)$ ]]; then
            msg="${BASH_REMATCH[1]}"
        else
            continue
        fi
        msg="$(msg_words "$msg")"
        msg="${msg:0:$GSG_BETTERLEAKS_MSG_MAX}"
        printf '%s: %s\n' "$label" "${msg//[^[:print:]]/?}" || return 1
        shown=$((shown + 1))
        if [ "$shown" -ge "$GSG_BETTERLEAKS_SHOWN_MAX" ]; then break; fi
    done
    return 0
}
