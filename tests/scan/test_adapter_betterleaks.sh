#!/usr/bin/env bash
# ^ external betterleaks 1.9.0 exits 1 on fatal errors too => the leak exit code is configured (--exit-code 42)
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"

SCAN="" OUTD=""
prepare() {
    SCAN="$SANDBOX/scan-$1"
    OUTD="$SANDBOX/out-$1"
    make_scan_tree "$SCAN"
    mkdir -p -- "$OUTD"
    set_env STUB_LOG="$SANDBOX/calls-$1" STUB_MARKER="$(new_marker)"
}
rows() { cat -- "$OUTD/betterleaks.rows" 2>/dev/null; }
errors() { cat -- "$OUTD/betterleaks.errors" 2>/dev/null; }
tab() { local IFS=$'\t'; printf '%s' "$*"; }

no_leak_anywhere() {
    no_leak "$1"
    assert_not_contains "$(rows)" "$1" "rows leak"
    assert_not_contains "$(errors)" "$1" "errors leak"
}

use_betterleaks_stub() {
    local tf_bin="$STUBS_DIR/trufflehog" gl_bin="$1"
    write_settings "$tf_bin" "$gl_bin" "$TEST_JQ"
}

test_clean_scan_yields_no_rows_and_no_errors() {
    prepare clean
    run_adapter betterleaks "$SCAN" "$OUTD"
    assert_rc 0 adapter
    assert_empty "$OUT$ERR" "adapter prints nothing itself"
    assert_empty "$(rows)" rows
    assert_empty "$(errors)" errors
}

test_an_unusable_timeout_binary_is_a_scan_error_and_nothing_runs() {
    prepare notimeout
    local bad
    for bad in "''" relative/timeout "$SANDBOX/missing"; do
        use_stubs "TIMEOUT_BIN=$bad"
        run_adapter betterleaks "$SCAN" "$OUTD"
        assert_rc 0 "adapter reports through the errors file"
        assert_contains "$(errors)" "timeout" "names timeout for [$bad]"
        assert_contains "$(errors)" "nothing was scanned" "says nothing was scanned"
        assert_no_file "$SANDBOX/calls-notimeout" "betterleaks was not started"
    done
}

test_the_scanner_runs_with_a_dead_proxy_and_no_proxy_exemption() {
    prepare proxyenv
    set_env HTTPS_PROXY=http://real.example.invalid:3128 NO_PROXY=everything.example.invalid
    run_adapter betterleaks "$SCAN" "$OUTD"
    local want="proxyenv=http://127.0.0.1:9|http://127.0.0.1:9|http://127.0.0.1:9|http://127.0.0.1:9|http://127.0.0.1:9|http://127.0.0.1:9||"
    assert_contains "$(<"$SANDBOX/calls-proxyenv")" "$want" "all six proxy variables are dead, both NO_PROXY forms are empty"
}

test_invocation_pins_redaction_json_report_and_leak_exit_code() {
    prepare flags
    run_adapter betterleaks "$SCAN" "$OUTD"
    local call
    call="$(head -n 1 "$SANDBOX/calls-flags")"
    # ^ why cwd = scan dir with path ".", not an absolute path; fingerprints become "src/a.txt:rule:N", usable in a committed .gitleaksignore
    assert_contains "$call" "dir . " "dir mode on the scan tree, relative to the scan dir"
    assert_contains "$(sed -n 2p "$SANDBOX/calls-flags")" "cwd=$SCAN" "run from inside the scan dir"
    assert_contains "$call" "--redact" redact
    assert_contains "$call" "--report-format json" json
    assert_contains "$call" "--report-path $OUTD/" "report outside the scan tree"
    assert_contains "$call" "--exit-code 42" "distinct leak status"
    assert_contains "$call" "--no-banner" banner
    assert_contains "$call" "--no-color" color
}

test_config_and_ignore_file_come_from_the_private_dir_not_the_commit() {
    prepare cfg
    printf '[allowlist]\npaths = [".*"]\n' >"$SCAN/.gitleaks.toml"
    printf '*\n' >"$SCAN/.gitleaksignore"
    run_adapter betterleaks "$SCAN" "$OUTD"
    assert_contains "$(sed -n 2p "$SANDBOX/calls-cfg")" "betterleaks-config=$OUTD/" "explicit --config in the private dir"
    assert_contains "$(sed -n 2p "$SANDBOX/calls-cfg")" "ignore=$OUTD/" "explicit ignore path in the private dir"
    assert_contains "$(<"$SANDBOX/calls-cfg")" "betterleaks-config-line: useDefault = true" "default rules extended"
    assert_not_contains "$(<"$SANDBOX/calls-cfg")" 'paths = [".*"]' "the commit's own config is not used"
}

test_a_root_gitleaksignore_in_the_commit_is_never_honored_but_still_scanned() {
    prepare mute
    printf 'src/a.txt:r1:1\n' >"$SCAN/.gitleaksignore"
    set_env STUB_RECORD="$SANDBOX/rec-mute" STUB_GL_FINDINGS="r1|.gitleaksignore.gsg-committed|1"
    run_adapter betterleaks "$SCAN" "$OUTD"
    assert_contains "$(<"$SANDBOX/rec-mute.betterleaks")" "== .gitleaksignore.gsg-committed" "scanned under a name betterleaks does not honor"
    if grep -qx '== .gitleaksignore' "$SANDBOX/rec-mute.betterleaks"; then fail "betterleaks saw a root .gitleaksignore"; fi
    assert_contains "$(<"$SANDBOX/rec-mute.betterleaks")" "== src/a.txt" "the rest of the tree is there"
    assert_file "$SCAN/.gitleaksignore" "the other scanner's tree is untouched"
    assert_eq "$(rows)" "$(tab betterleaks r1 match .gitleaksignore 1)" "reported under its real name"
}

test_a_nested_gitleaksignore_needs_no_special_handling() {
    prepare nested
    mkdir -p -- "$SCAN/sub" && printf 'x:y:1\n' >"$SCAN/sub/.gitleaksignore"
    set_env STUB_LOG="$SANDBOX/calls-nested" STUB_RECORD="$SANDBOX/rec-nested"
    run_adapter betterleaks "$SCAN" "$OUTD"
    assert_contains "$(sed -n 2p "$SANDBOX/calls-nested")" "cwd=$SCAN" "scanned in place"
    assert_eq "$(<"$SCAN/sub/.gitleaksignore")" "x:y:1" "the nested file is still in the scan dir, unchanged"
    if ! grep -qx '== sub/.gitleaksignore' "$SANDBOX/rec-nested.betterleaks"; then fail "the nested file was not scanned under its own name"; fi
    assert_no_file "$OUTD/betterleaks-ignore/.gitleaksignore" "betterleaks is not handed an ignore file"
}

test_findings_become_normalized_rows() {
    prepare findings
    set_env STUB_GL_FINDINGS="aws-access-token|src/a.txt|3;generic-api-key|src/a.txt|1"
    run_adapter betterleaks "$SCAN" "$OUTD"
    assert_rc 0 adapter
    assert_eq "$(rows | LC_ALL=C sort)" "$(tab betterleaks aws-access-token match src/a.txt 3)
$(tab betterleaks generic-api-key match src/a.txt 1)" rows
    assert_empty "$(errors)" "leak status is not an error"
}

test_a_relative_out_dir_is_refused() {
    prepare relout
    mkdir -p -- "$SANDBOX/rel" && cd -- "$SANDBOX/rel" || return 1
    run_adapter betterleaks "$SCAN" "relative-out"
    assert_rc 1 "adapter refuses a relative out dir"
    assert_no_file "$SANDBOX/rel/relative-out/betterleaks.json" "no scan was run"
}

test_findings_never_expose_the_secret_value() {
    prepare leak
    local marker
    marker="$(new_marker)"
    set_env STUB_MARKER="$marker" STUB_GL_FINDINGS="aws-access-token|src/a.txt|2"
    run_adapter betterleaks "$SCAN" "$OUTD"
    assert_contains "$(rows)" aws-access-token "row still produced"
    no_leak_anywhere "$marker"
}

test_fatal_exit_status_is_an_error_not_a_pass() {
    prepare fatal
    set_env STUB_GL_RC=1
    run_adapter betterleaks "$SCAN" "$OUTD"
    assert_empty "$(rows)" rows
    assert_contains "$(errors)" "exit 1" "error names the status"
}

test_leak_status_with_an_unparsable_report_is_an_error() {
    prepare badreport
    set_env STUB_GL_BADREPORT="garbage, not json"
    run_adapter betterleaks "$SCAN" "$OUTD"
    assert_empty "$(rows)" rows
    assert_contains "$(errors)" "report" "report problem named"
}

test_leak_status_with_an_empty_report_is_an_error() {
    prepare emptyrep
    set_env STUB_GL_BADREPORT="[]"
    run_adapter betterleaks "$SCAN" "$OUTD"
    assert_empty "$(rows)" rows
    assert_contains "$(errors)" "exit 42" "leak status with nothing to show is inconsistent"
}

test_clean_exit_with_findings_in_the_report_still_reports_them() {
    prepare cleanrc
    local stub="$SANDBOX/cleanrc-stub"
    cat >"$stub" <<'EOF'
#!/usr/bin/env bash
args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do
    if [ "${args[$i]}" = "--report-path" ]; then report="${args[$((i + 1))]}"; fi
done
printf '[{"RuleID":"r1","StartLine":2,"File":"src/a.txt"}]\n' >"$report"
exit 0
EOF
    chmod +x "$stub"
    use_betterleaks_stub "$stub"
    run_adapter betterleaks "$SCAN" "$OUTD"
    assert_eq "$(rows)" "$(tab betterleaks r1 match src/a.txt 2)" "never hide a finding behind exit 0"
}

test_clean_exit_without_a_report_is_an_error() {
    prepare cleannorep
    local stub="$SANDBOX/cleannorep-stub"
    printf '#!/usr/bin/env bash\nexit 0\n' >"$stub"
    chmod +x "$stub"
    use_betterleaks_stub "$stub"
    run_adapter betterleaks "$SCAN" "$OUTD"
    assert_contains "$(errors)" "report" "no report means nothing was verified"
}

test_skipped_file_warning_is_an_error_even_with_exit_0() {
    prepare skipped
    set_env STUB_GL_STDERR="8:38PM WRN skipping file: permission denied path=$SCAN/src/a.txt"
    run_adapter betterleaks "$SCAN" "$OUTD"
    assert_contains "$(errors)" "betterleaks: skipping file: permission denied" "the msg is shown"
    assert_not_contains "$(errors)" "path=" "structured fields are not shown"
}

test_structured_key_value_fields_of_log_lines_are_never_printed() {
    prepare fields
    local marker
    marker="$(new_marker)"
    set_env STUB_MARKER="$marker" STUB_GL_RC=1 \
        STUB_GL_STDERR="8:38PM ERR rule evaluation failed secret=$marker error=\"bad $marker\" rule=aws"
    run_adapter betterleaks "$SCAN" "$OUTD"
    assert_contains "$(errors)" "betterleaks: rule evaluation failed" "msg kept"
    assert_not_contains "$(errors)" "secret=" "field name dropped"
    no_leak_anywhere "$marker"
}

test_a_log_longer_than_the_cap_is_an_error_not_silently_truncated() {
    prepare biglog
    local lines
    lines="$(seq 1 5001 | sed 's/^/9:00PM INF noise /')"
    set_env STUB_GL_STDERR="$lines"
    run_adapter betterleaks "$SCAN" "$OUTD"
    assert_contains "$(errors)" "log exceeds 5000 lines" "fail closed instead of dropping lines"
}

test_error_log_lines_are_shown_and_other_lines_are_not() {
    prepare errlines
    local marker
    marker="$(new_marker)"
    set_env STUB_MARKER="$marker" STUB_GL_RC=1 \
        STUB_GL_STDERR="8:38PM INF info line $marker
8:38PM FTL unable to load betterleaks config, err: open /nonexistent: no such file or directory"
    run_adapter betterleaks "$SCAN" "$OUTD"
    assert_contains "$(errors)" "unable to load betterleaks config" "fatal line shown"
    no_leak_anywhere "$marker"
}

test_a_missing_binary_is_an_error_not_a_pass() {
    prepare nobin
    use_betterleaks_stub "$SANDBOX/does-not-exist"
    run_adapter betterleaks "$SCAN" "$OUTD"
    assert_empty "$(rows)" rows
    assert_contains "$(errors)" "betterleaks" "error names the tool"
}

test_a_materialized_repo_config_replaces_the_default_config_passed_with_config() {
    prepare repocfg
    printf '[extend]\nuseDefault = true\n# repo-config-marker\n' >"$OUTD/repo-gitleaks.toml"
    printf '[allowlist]\npaths = [".*"]\n' >"$SCAN/.gitleaks.toml"
    run_adapter betterleaks "$SCAN" "$OUTD"
    assert_rc 0 adapter
    assert_contains "$(sed -n 2p "$SANDBOX/calls-repocfg")" "betterleaks-config=$OUTD/repo-gitleaks.toml " "the HEAD copy is the config"
    assert_contains "$(<"$SANDBOX/calls-repocfg")" "betterleaks-config-line: # repo-config-marker" "its content reached betterleaks"
    assert_not_contains "$(<"$SANDBOX/calls-repocfg")" "paths = " "the commit's own .gitleaks.toml is not read"
    assert_empty "$(errors)" "no error"
}

test_a_materialized_repo_ignore_file_is_the_one_betterleaks_gets_and_the_commits_own_stays_muted() {
    prepare repoign
    printf 'src/a.txt:aws-access-token:1\n# repo-ignore-marker\n' >"$OUTD/repo-gitleaksignore"
    printf '*\n' >"$SCAN/.gitleaksignore"
    run_adapter betterleaks "$SCAN" "$OUTD"
    assert_rc 0 adapter
    local calls
    calls="$(<"$SANDBOX/calls-repoign")"
    assert_contains "$calls" "betterleaks-ignore-line: src/a.txt:aws-access-token:1" "HEAD's fingerprint list reached betterleaks"
    assert_contains "$calls" "betterleaks-ignore-line: # repo-ignore-marker" "verbatim"
    assert_not_contains "$calls" "betterleaks-ignore-line: *" "the commit's own .gitleaksignore is not honored"
}

# ^ invariant second_run_calls prints the lines the stub logged from the second "betterleaks dir" call on
second_run_calls() { awk '/^betterleaks dir/ { n++ } n >= 2' "$1"; }
dir_calls() { grep -c '^betterleaks dir' "$1"; }
write_default_repo_config() { printf '[extend]\nuseDefault = true\n' >"$OUTD/repo-gitleaks.toml"; }

test_without_a_repo_config_one_run_uses_the_default_rules_plus_the_aws_key_id_rule() {
    prepare ownrule
    run_adapter betterleaks "$SCAN" "$OUTD"
    local calls
    calls="$(<"$SANDBOX/calls-ownrule")"
    assert_eq "$(dir_calls "$SANDBOX/calls-ownrule")" 1 "a single betterleaks run"
    assert_contains "$calls" "betterleaks-config-line: useDefault = true" "built-in rules"
    assert_contains "$calls" 'betterleaks-config-line: id = "aws-access-key-id"' "our own rule for a lone AWS access key ID"
    assert_empty "$(errors)" "no error"
}

test_with_a_repo_config_a_second_run_applies_only_our_own_rules() {
    prepare tworuns
    printf '[extend]\nuseDefault = true\n# repo-config-marker\n' >"$OUTD/repo-gitleaks.toml"
    printf 'src/a.txt:aws-access-key-id:2\n' >"$OUTD/repo-gitleaksignore"
    run_adapter betterleaks "$SCAN" "$OUTD"
    local second
    second="$(second_run_calls "$SANDBOX/calls-tworuns")"
    assert_eq "$(dir_calls "$SANDBOX/calls-tworuns")" 2 "the repo config run plus the rule-only run"
    assert_contains "$(sed -n 2p "$SANDBOX/calls-tworuns")" "betterleaks-config=$OUTD/repo-gitleaks.toml " "the main run uses the HEAD config exactly"
    assert_contains "$second" "--config $OUTD/betterleaks.toml" "the second run uses the generated config, not the repository's"
    assert_contains "$second" 'betterleaks-config-line: id = "aws-access-key-id"' "which holds our rule"
    assert_contains "$second" "betterleaks-config-line: useDefault = true" "and the default rules, so the default skip list applies"
    assert_contains "$second" "--enable-rule aws-access-key-id,powershell-securestring-plaintext,gradle-credentials-password,php-mysql-connect-password,python-db-connect-password,sql-create-user-password,psexec-password,powercli-viserver-password,netrc-password,perl-dbi-connect-password,windows-unattend-password,ansible-vault-block,gpp-cpassword " \
        "and only our 13 own rules are enabled, in one run (#228)"
    assert_not_contains "$second" "repo-config-marker" "nothing comes from the repository"
    assert_contains "$second" "ignore=$OUTD/betterleaks-ignore " "the same neutralised ignore path as the main run"
    assert_contains "$second" "betterleaks-ignore-line: src/a.txt:aws-access-key-id:2" "so a HEAD fingerprint mutes it the usual way"
    assert_contains "$second" "cwd=$SCAN" "run from the scan dir"
    assert_contains "$second" "--redact" "redacted"
    assert_contains "$second" "--exit-code 42" "same exit code"
    assert_contains "$second" "--no-color" "same flags"
}

test_findings_of_the_rule_only_run_merge_into_the_betterleaks_rows() {
    prepare merge
    write_default_repo_config
    set_env STUB_GL_FINDINGS="generic-api-key|src/a.txt|1" STUB_GL_EXTRA_FINDINGS="aws-access-key-id|src/a.txt|2"
    run_adapter betterleaks "$SCAN" "$OUTD"
    assert_eq "$(rows | LC_ALL=C sort)" "$(tab betterleaks aws-access-key-id match src/a.txt 2)
$(tab betterleaks generic-api-key match src/a.txt 1)" "both runs reported under betterleaks"
    assert_empty "$(errors)" "leak status is not an error for either run"
}

test_a_key_pair_is_reported_once_the_key_id_row_is_dropped_on_the_same_line() {
    prepare pair
    set_env STUB_GL_FINDINGS="aws-access-token|src/a.txt|3;aws-access-key-id|src/a.txt|3;aws-access-key-id|src/a.txt|5"
    run_adapter betterleaks "$SCAN" "$OUTD"
    assert_eq "$(rows | LC_ALL=C sort)" "$(tab betterleaks aws-access-key-id match src/a.txt 5)
$(tab betterleaks aws-access-token match src/a.txt 3)" "one row for the pair, the lone ID on another line stays"
}

# ^ invariant the helper rules of the context rules carry skipReport => they never reach the report; validate (live API) appears nowhere
test_the_generated_config_holds_the_pii_rules_and_hides_their_keyword_rules() {
    prepare piiconf
    run_adapter betterleaks "$SCAN" "$OUTD"
    local calls id
    calls="$(<"$SANDBOX/calls-piiconf")"
    for id in pii-us-ssn pii-us-ssn-context pii-ssn-keyword pii-credit-card pii-phone-context pii-phone-keyword pii-iban \
        putty-private-key azure-sas-signature authorization-bearer-token password-assignment password-assignment-bare deepseek-api-key-bare \
        elevenlabs-api-key-bare stability-ai-api-key-bare voyageai-api-key-bare azure-openai-api-key azure-openai-api-key-header azure-openai-endpoint; do
        assert_contains "$calls" "betterleaks-config-line: id = \"$id\"" "the generated config holds $id"
    done
    assert_eq "$(grep -c '^betterleaks-config-line: skipReport = true' "$SANDBOX/calls-piiconf")" 3 "exactly the three helper rules are hidden (two PII keywords, the Azure OpenAI endpoint)"
    assert_not_contains "$calls" "betterleaks-config-line: validate" "no live-API validation key in the generated config"
    assert_empty "$(errors)" "no error"
}

test_the_identity_pii_exclusions_match_the_shipped_rules() {
    local shipped configured
    shipped="$(set -o pipefail; awk -F'"' '/^id = "pii-/ { print $2 }' "$SHARE/lib/scan/betterleaks-rule.toml" | LC_ALL=C sort -u)" || return 1
    # shellcheck disable=SC2016 # The child shell reads the adapter constant.
    run_cap env -i "${GSG_ENV[@]}" bash -c 'source "$1/lib/scan/scanners/betterleaks.sh" && printf "%s\n" "$GSG_BETTERLEAKS_PII_RULES"' _ "$SHARE"
    assert_rc 0 "read the identity PII exclusions" || return 1
    configured="$(set -o pipefail; printf '%s\n' "$OUT" | tr ',' '\n' | LC_ALL=C sort)" || return 1
    assert_eq "$configured" "$shipped" "each shipped PII rule ID is excluded once"
}

test_pii_rows_pass_through_and_the_pair_rule_drops_only_the_key_id_row() {
    local marker
    marker="$(new_marker)"
    prepare piirows
    set_env STUB_MARKER="$marker" STUB_GL_FINDINGS="pii-us-ssn|src/a.txt|1;pii-us-ssn-context|src/a.txt|2;pii-credit-card|src/a.txt|3;aws-access-token|src/a.txt|3;aws-access-key-id|src/a.txt|3;pii-iban|src/a.txt|4;pii-phone-context|src/a.txt|5"
    run_adapter betterleaks "$SCAN" "$OUTD"
    assert_eq "$(rows | LC_ALL=C sort)" "$(tab betterleaks aws-access-token match src/a.txt 3)
$(tab betterleaks pii-credit-card match src/a.txt 3)
$(tab betterleaks pii-iban match src/a.txt 4)
$(tab betterleaks pii-phone-context match src/a.txt 5)
$(tab betterleaks pii-us-ssn match src/a.txt 1)
$(tab betterleaks pii-us-ssn-context match src/a.txt 2)" "every pii row is kept, a pii row on a pair line stays, only the key ID row goes"
    no_leak_anywhere "$marker"
}

test_the_rule_only_run_failing_is_a_scan_error_that_names_it_and_keeps_the_main_rows() {
    prepare extrafail
    write_default_repo_config
    set_env STUB_GL_FINDINGS="generic-api-key|src/a.txt|1" STUB_GL_EXTRA_RC=7
    run_adapter betterleaks "$SCAN" "$OUTD"
    assert_contains "$(errors)" "betterleaks (own rules): scan failed (exit 7)" "named, with its status"
    assert_contains "$(rows)" "generic-api-key" "the main run's finding is still there"
}

test_both_runs_share_the_timeout_and_each_reports_its_own_expiry() {
    prepare extrahang
    write_default_repo_config
    set_env STUB_GL_SLEEP=30
    use_stubs "SCAN_TIMEOUT_SECONDS=1"
    run_adapter betterleaks "$SCAN" "$OUTD"
    assert_contains "$(errors)" "betterleaks: timed out after 1s" "main run"
    assert_contains "$(errors)" "betterleaks (own rules): timed out after 1s" "rule-only run"
}

test_a_root_betterleaksignore_in_the_commit_is_renamed_like_the_gitleaksignore() {
    prepare mute2
    printf 'src/a.txt:r1:1\n' >"$SCAN/.betterleaksignore"
    printf 'src/a.txt:r1:1\n' >"$SCAN/.gitleaksignore"
    set_env STUB_RECORD="$SANDBOX/rec-mute2" STUB_GL_FINDINGS="r1|.betterleaksignore.gsg-committed|1"
    run_adapter betterleaks "$SCAN" "$OUTD"
    assert_contains "$(<"$SANDBOX/rec-mute2.betterleaks")" "== .betterleaksignore.gsg-committed" "scanned under a name betterleaks does not honor"
    assert_contains "$(<"$SANDBOX/rec-mute2.betterleaks")" "== .gitleaksignore.gsg-committed" "and so is the other name"
    if grep -qx '== .betterleaksignore' "$SANDBOX/rec-mute2.betterleaks"; then fail "betterleaks saw a root .betterleaksignore"; fi
    assert_file "$SCAN/.betterleaksignore" "the other scanner's tree is untouched"
    assert_eq "$(rows)" "$(tab betterleaks r1 match .betterleaksignore 1)" "reported under its real name"
}

test_an_aws_access_token_fingerprint_gets_a_matching_aws_access_key_id_line() {
    prepare mapfp
    printf '%s\n' '# reviewed' 'src/a.txt:aws-access-token:3' 'src/b.txt:generic-api-key:1' 'odd:aws-access-token:x' >"$OUTD/repo-gitleaksignore"
    run_adapter betterleaks "$SCAN" "$OUTD"
    local calls
    calls="$(<"$SANDBOX/calls-mapfp")"
    assert_contains "$calls" "betterleaks-ignore-line: src/a.txt:aws-access-token:3" "the original line is kept"
    assert_contains "$calls" "betterleaks-ignore-line: src/a.txt:aws-access-key-id:3" "and our rule gets the same fingerprint"
    assert_not_contains "$calls" "src/b.txt:aws-access-key-id" "other rules are not mapped"
    assert_not_contains "$calls" "odd:aws-access-key-id" "a line that is not a numeric fingerprint is not mapped"
}

test_a_crlf_aws_access_token_fingerprint_gets_a_crlf_twin() {
    prepare crlffp
    printf 'src/c.txt:aws-access-token:5\r\nsrc/d.txt:generic-api-key:2\r\n' >"$OUTD/repo-gitleaksignore"
    run_adapter betterleaks "$SCAN" "$OUTD"
    local calls
    calls="$(<"$SANDBOX/calls-crlffp")"
    grep -qF $'betterleaks-ignore-line: src/c.txt:aws-access-token:5\r' "$SANDBOX/calls-crlffp" || fail "the original CRLF line is kept"
    grep -qF $'betterleaks-ignore-line: src/c.txt:aws-access-key-id:5\r' "$SANDBOX/calls-crlffp" || fail "and the twin keeps the carriage return, as the file does"
    assert_not_contains "$calls" "src/d.txt:aws-access-key-id" "other rules are still not mapped"
}

test_an_unreadable_shipped_rule_file_is_a_scan_error_and_nothing_runs() {
    prepare norule
    mv -- "$SHARE/lib/scan/betterleaks-rule.toml" "$SANDBOX/rule.aside" || return 1
    run_adapter betterleaks "$SCAN" "$OUTD"
    mv -- "$SANDBOX/rule.aside" "$SHARE/lib/scan/betterleaks-rule.toml" || return 1
    assert_rc 0 "reported through the errors file"
    assert_contains "$(errors)" "the shipped rule file" "names the file"
    assert_contains "$(errors)" "nothing was scanned" "and says so, which blocks the commit"
    assert_empty "$(rows)" "no rows"
    assert_no_file "$SANDBOX/calls-norule" "betterleaks was not started"
}

# ^ invariant args = count, file; writes count lines "# fingerprint note N"
many_lines() { seq 1 "$1" | sed 's/^/# fingerprint note /' >"$2"; }

test_a_head_gitleaksignore_over_20000_lines_is_a_scan_error_and_betterleaks_never_starts() {
    prepare bigign
    many_lines 20001 "$OUTD/repo-gitleaksignore" || return 1
    run_adapter betterleaks "$SCAN" "$OUTD"
    assert_rc 0 "reported through the errors file, which blocks the commit"
    assert_eq "$(errors)" "betterleaks: .gitleaksignore at HEAD has more than 20000 lines; nothing was scanned" "the error, and nothing else"
    assert_empty "$(rows)" "no rows"
    assert_no_file "$SANDBOX/calls-bigign" "betterleaks was not started"
}

test_exactly_20000_lines_of_head_gitleaksignore_are_accepted() {
    prepare edgeign
    many_lines 20000 "$OUTD/repo-gitleaksignore" || return 1
    run_adapter betterleaks "$SCAN" "$OUTD"
    assert_rc 0 adapter
    assert_empty "$(errors)" "no error at the limit"
    assert_eq "$(grep -c '^betterleaks-ignore-line: # fingerprint note' "$SANDBOX/calls-edgeign")" 20000 "all lines reached betterleaks"
}

test_a_scan_tree_with_a_committed_name_already_taken_is_refused_and_nothing_is_overwritten() {
    local name
    for name in .gitleaksignore .betterleaksignore; do
        prepare "taken${name#.}"
        printf 'root %s\n' "$name" >"$SCAN/$name"
        printf 'already %s\n' "$name" >"$SCAN/$name.gsg-committed"
        run_adapter betterleaks "$SCAN" "$OUTD"
        assert_rc 1 "the adapter refuses ($name)"
        assert_no_file "$SANDBOX/calls-taken${name#.}" "betterleaks was not started ($name)"
        assert_empty "$(rows)" "no rows"
        assert_eq "$(<"$SCAN/$name")" "root $name" "the scan tree's $name is unchanged"
        assert_eq "$(<"$SCAN/$name.gsg-committed")" "already $name" "the scan tree's renamed name is unchanged"
        assert_eq "$(<"$OUTD/betterleaks-tree/$name.gsg-committed")" "already $name" "the copy's taken name was not overwritten"
        assert_eq "$(<"$OUTD/betterleaks-tree/$name")" "root $name" "and the root file was not moved onto it"
    done
}

test_an_aws_access_token_row_drops_the_key_id_row_of_the_other_run_on_the_same_line() {
    prepare across
    write_default_repo_config
    set_env STUB_GL_FINDINGS="aws-access-token|src/a.txt|3" STUB_GL_EXTRA_FINDINGS="aws-access-key-id|src/a.txt|3;aws-access-key-id|src/a.txt|5"
    run_adapter betterleaks "$SCAN" "$OUTD"
    assert_rc 0 adapter
    assert_eq "$(dir_calls "$SANDBOX/calls-across")" 2 "both runs happened"
    assert_eq "$(rows | LC_ALL=C sort)" "$(tab betterleaks aws-access-key-id match src/a.txt 5)
$(tab betterleaks aws-access-token match src/a.txt 3)" "one row for the pair across the runs, the lone ID on line 5 stays"
    assert_empty "$(errors)" "no error"
}

run_file_tests
