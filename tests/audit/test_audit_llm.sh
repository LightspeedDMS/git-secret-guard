#!/usr/bin/env bash
# ^ perf scanner stand-ins and the claude stand-in only; the scanner gate ([withheld]) runs in the real-scanner history scan of test_audit_scan_real.sh
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/claude_standin.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/claude_standin.sh"
# shellcheck source=tests/audit/audit_scan_helpers.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/audit_scan_helpers.sh"

# ^ perf one call per commit = the quota test; === :message sections = the real-scanner history test of test_audit_scan_real.sh
test_the_notice_run_sends_nothing_then_an_llm_finding_is_reported_without_its_value_and_a_rerun_resumes() {
    local host="zorblax""db07" ckpt line
    local -a sent=()
    llm_on notice && claude_standin_scenario findings && new_repo finding || return 1
    printf 'host %s\n' "$host" >a.txt && gitx add a.txt && gitx commit -q --no-verify -m "add host" || return 1
    scan_cli "$REPO"
    assert_rc 3 "the notice run leaves the LLM pass undone"
    assert_contains "$ERR" "the message of each commit" "the notice names what is sent"
    assert_contains "$OUT" "GAP  llm:" "the LLM pass is a gap"
    assert_no_file "$CLAUDE_STANDIN_LOG/"*.stdin "nothing is sent on the notice run"
    assert_file "$LLM_STATE/scan/notice" "the scan's notice record"
    scan_cli --format json "$REPO"
    assert_rc 1 "an LLM finding"
    assert_eq "$(printf '%s' "$OUT" | "$TEST_JQ" -r '.findings[] | [.engine, .path, (.value // "null"), .code, (.name | length > 0)] | @tsv')" \
        $'llm\ta.txt\tnull\tT1592\ttrue' "engine llm, no value, the catalogue code and name"
    no_leak "$host"
    ckpt="$(llm_ckpt_file)" || return 1
    # ^ hazard NTFS reports 644 for every file => no unix mode to check on Windows
    if [ "$TEST_IS_WINDOWS" -ne 1 ]; then assert_eq "$(stat -c %a -- "$ckpt")" 600 "the checkpoint is private"; fi
    # ^ invariant a second line of the same key names rule org-codename (catalogue code T1591); the merge keeps the first line's records only
    line="$("$TEST_JQ" -c '.records |= map(.[3] = "org-codename")' -- "$ckpt")" && printf '%s\n' "$line" >>"$ckpt" || return 1
    claude_standin_scenario error-exit || return 1
    scan_cli "$REPO"
    assert_rc 1 "the finding comes from the checkpoint"
    assert_contains "$OUT" "host-name" "the resumed finding"
    assert_not_contains "$OUT" "T1591" "a later line of the same key is ignored"
    assert_no_file "$CLAUDE_STANDIN_LOG/"*.stdin "no call on a resumed chunk"
    no_leak "$host"
    claude_standin_scenario clean || return 1
    scan_cli --fresh "$REPO"
    assert_rc 0 "--fresh checks again"
    sent=("$CLAUDE_STANDIN_LOG"/*.stdin)
    assert_eq "${#sent[@]}" 1 "--fresh sends the chunk again"
}

# ^ perf both switches go through _audit_llm_switches => one scan for one, one dry run for the other; --no-llm runs in every test_audit_scan_real scan
# ^ see test_audit_scan_real.sh:test_a_library_the_scan_loads_that_is_missing_or_unreadable_is_named_and_nothing_is_scanned, the same share copy
test_a_switched_off_llm_pass_and_an_unreadable_estimate_basis_send_nothing() {
    local adapter="$SHARE/lib/scan/llm-cli/claude.sh"
    llm_on && claude_standin_scenario clean && new_repo switches && scan_share || return 1
    printf 'alpha row\n' >a.txt && gitx add a.txt && gitx commit -q --no-verify -m "one" || return 1
    gitx config --local gsg.llmScan false || return 1
    scan_cli "$REPO"
    assert_rc 3 "opt-out: the switched-off LLM pass is a gap"
    assert_contains "$OUT" "switched off" "opt-out: the report names the LLM pass as skipped"
    gitx config --local --unset-all gsg.llmScan && printf 'enabled=0\n' >"$LLM_STATE/llm-scan" || return 1
    scan_cli --dry-run "$REPO"
    assert_rc 3 "disable: a dry run says so and exits 3"
    assert_contains "$ERR" "switched off" "disable: names the switch"
    assert_not_contains "$OUT" "LLM pass:" "disable: no estimate"
    llm_on || return 1
    cp -a -- "$GSG_PROJECT/bin" "$GSG_PROJECT/VERSION" "$SHARE/" && cp -- "$adapter" "$SANDBOX/claude-adapter.sh" || return 1
    printf 'LLM_CLI_CLAUDE_EST_P95_X10=unknown\n' >>"$adapter" || return 1
    run_cap env -i "${GSG_ENV[@]}" PATH="$CLAUDE_STANDIN_DIR:$TEST_BASE_PATH" XDG_DATA_HOME="$SANDBOX/xdg-data" "$SHARE/bin/git-secret-guard" scan --dry-run "$REPO"
    cp -- "$SANDBOX/claude-adapter.sh" "$adapter" || return 1
    assert_rc 3 "an estimate that cannot be made"
    assert_contains "$ERR" "estimate basis" "names the basis"
    assert_no_file "$CLAUDE_STANDIN_LOG/"*.log "the CLI is never started"
}

test_the_allow_file_at_head_names_a_bad_line_and_exports_each_llm_suppression() {
    local host="zorblax""db09" name="Quen""tin Vorbeck" msg_commit
    llm_on && claude_standin_scenario findings && new_repo allow || return 1
    printf 'host %s\n' "$host" >a.txt && gitx add a.txt && gitx commit -q --no-verify -m "add host" || return 1
    printf '[allow]\nno-such-rule a.txt %s  # bad rule\n' "$host" >.sensitive-info-allow && gitx add .sensitive-info-allow && gitx commit -q --no-verify -m "allow" || return 1
    scan_cli --format json "$REPO"
    assert_rc 3 "an invalid allow file at HEAD"
    assert_contains "$(printf '%s' "$OUT" | "$TEST_JQ" -r '.gaps[] | select(.kind == "llm") | .text')" ".sensitive-info-allow line 2" "the gap names the line"
    assert_no_file "$CLAUDE_STANDIN_LOG/"*.log "nothing is sent"
    printf '[allow]\nhost-name a.txt %s  # approved test host\n' "$host" >.sensitive-info-allow && gitx add .sensitive-info-allow && gitx commit -q --no-verify -m "fix allow" || return 1
    # ^ invariant a commit with no file change => its :message section is the stand-in's first citable + row; other chunks may cite a message too
    gitx commit -q --no-verify --allow-empty -m "pinged $name about it" && msg_commit="$(gitx rev-parse HEAD)" || return 1
    # ^ why SARIF, not JSON; the SARIF is a jq rewrite of the same report.json => one scan proves both (lib/audit/sarif.sh)
    scan_cli --format sarif "$REPO"
    no_leak "$name"
    no_leak "$host"
    sarif_shape
    assert_contains "$(printf '%s' "$OUT" | "$TEST_JQ" -r '.runs[0].results[] | select((.ruleId | startswith("llm/")) and .properties.scope == "message") | .properties.first.commit')" "$msg_commit" \
        "a finding in a commit message is reported as that commit's message"
    assert_eq "$(printf '%s' "$OUT" | "$TEST_JQ" -r '.runs[0].results[] | select(.properties.scope == "message") | .locations[0] | [(.physicalLocation // "none"), .logicalLocations[0].name] | map(tostring) | join(" ")' | sort -u)" \
        "none message" "sarif: a message finding has a logical location only"
    assert_eq "$(printf '%s' "$OUT" | "$TEST_JQ" -r '.runs[0].results[] | select((.ruleId | startswith("llm/")) and .locations[0].physicalLocation.artifactLocation.uri == "a.txt") | .suppressions[]
        | (.properties | [.kind, .file, .line, .reason] | @tsv), .kind + " " + .justification')" \
        $'sensitive-info-allow\t.sensitive-info-allow\t2\tapproved test host\nexternal sensitive-info-allow .sensitive-info-allow:2: approved test host' \
        "the suppression is exported with its line and reason, the allow entry as its justification"
    assert_empty "$(printf '%s' "$OUT" | "$TEST_JQ" -r '.runs[0].results[] | select((.ruleId | startswith("llm/")) and .locations[0].physicalLocation.artifactLocation.uri == "a.txt" and .suppressions == null) | .ruleId')" \
        "the allowed host is no finding"
    local rules
    cut -f1-3 -- "$GSG_PROJECT/lib/scan/llm-rules.tsv" >"$SANDBOX/catalogue.tsv" || return 1
    rules="$(printf '%s' "$OUT" | "$TEST_JQ" -r '.runs[0].tool.driver.rules[] | select(.properties.engine == "llm") | [(.id | ltrimstr("llm/")), .properties.code, .name] | @tsv')"
    assert_eq "$(printf '%s\n' "$rules" | grep -cxF -f "$SANDBOX/catalogue.tsv")" "$(printf '%s\n' "$rules" | grep -c .)" "sarif: each llm rule is a catalogue row (id, code, name)"
    # shellcheck disable=SC2016 # a jq program, $r and $i are jq's
    assert_eq "$(printf '%s' "$OUT" | "$TEST_JQ" -r '. as $r | [.runs[0].results[] | select(.ruleId | startswith("llm/"))
        | .message.text == (.ruleIndex as $i | $r.runs[0].tool.driver.rules[$i] | "\(.name) (\(.properties.code)); the LLM pass shows no value")] | length > 1 and all')" \
        true "sarif: each llm result's message is its catalogue name and code, never model text"
}

# ^ invariant prints the llm findings' sorted paths and the llm gaps in unit order of the JSON report in OUT
llm_paths_and_gaps() {
    printf '%s' "$OUT" | "$TEST_JQ" -r '([.findings[] | select(.engine == "llm") | .path] | sort | .[]), (.gaps[] | select(.kind == "llm") | .text)'
}

# ^ see doc:docs/audit.md#the-llm-pass; #137 maintainer rule = every chunk processed, a failed one a gap, only quota or an outage stops
# ^ invariant one commit = one chunk; dispatch starts commits 1 to 4 together => commit 1's instant rate limit stops 5 and 6, never 2 to 4
test_a_failed_chunk_is_a_gap_between_findings_and_a_quota_stop_lets_running_chunks_finish() {
    local i msg nl=$'\n' gap=' was not checked by the LLM: '
    local -a c=() sent=()
    llm_on && new_repo chunks || return 1
    for i in 1 2 3 4 5 6; do
        msg="change $i"
        if [ "$i" -eq 1 ]; then msg="$msg quotamark"; fi
        if [ "$i" -eq 3 ]; then msg="$msg failmark"; fi
        printf 'host %s\n' "zorblax""db0$i" >"f$i.txt" && gitx add "f$i.txt" && gitx commit -q --no-verify -m "$msg" || return 1
        c+=("$(gitx rev-parse HEAD)") || return 1
    done
    claude_standin_scenario findings switch_on=failmark switch_mode=bad-citation || return 1
    scan_cli --format json "$REPO"
    assert_rc 3 "findings plus a gap = incomplete"
    assert_eq "$(llm_paths_and_gaps)" "f1.txt${nl}f2.txt${nl}f4.txt${nl}f5.txt${nl}f6.txt${nl}commit ${c[2]}${gap}the LLM answer broke its contract (invalid-answer)" \
        "the findings before and after the failed chunk, and its gap"
    sent=("$CLAUDE_STANDIN_LOG"/*.stdin)
    assert_eq "${#sent[@]}" 6 "every chunk is sent"
    no_leak "zorblax""db0"
    claude_standin_scenario findings delay=2 switch_on=quotamark switch_mode=usage-limit || return 1
    scan_cli --fresh --format json "$REPO"
    assert_rc 3 "a quota stop is incomplete"
    assert_eq "$(llm_paths_and_gaps)" "f2.txt${nl}f3.txt${nl}f4.txt${nl}commit ${c[0]}${gap}the LLM was unavailable (rate-limit)${nl}commit ${c[4]}${gap}not sent: the LLM pass stopped after rate-limit${nl}commit ${c[5]}${gap}not sent: the LLM pass stopped after rate-limit" \
        "the running chunks finish and report; every unsent chunk is a gap"
    sent=("$CLAUDE_STANDIN_LOG"/*.stdin)
    assert_eq "${#sent[@]}" 4 "nothing starts after the stop"
    no_leak "zorblax""db0"
}

# ^ see test_audit_scan_real.sh:test_ctrl_c_while_the_first_scanner_runs_exits_130_with_no_report_and_starts_no_other_scanner, the same start and signal
# ^ invariant commits 1 and 3 answer at once, 2 and 4 wait 30 s => the Ctrl-C lands with 2 checkpoint lines written and 2 CLI calls running
test_ctrl_c_during_the_llm_pass_exits_130_with_no_report_ends_the_cli_and_the_rerun_resumes() {
    local i msg pid rc t0 ms tries=0 tries2=0 ckpt sum line lost bad broken f want="" nl=$'\n'
    local -a sent=() c=()
    llm_on && new_repo interrupt && scan_share || return 1
    for i in 1 2 3 4; do
        msg="change $i"
        if [ "$((i % 2))" -eq 1 ]; then msg="$msg fastmark"; fi
        printf 'host %s\n' "zorblax""db0$i" >"f$i.txt" && gitx add "f$i.txt" && gitx commit -q --no-verify -m "$msg" && c[i]="$(gitx rev-parse HEAD)" || return 1
    done
    claude_standin_scenario findings delay=30 switch_on=fastmark switch_mode=findings || return 1
    "$TEST_SETSID" env --default-signal=INT,TERM,HUP -i "${GSG_ENV[@]}" PATH="$CLAUDE_STANDIN_DIR:$TEST_BASE_PATH" XDG_DATA_HOME="$SANDBOX/xdg-data" \
        "$GSG_PROJECT/bin/git-secret-guard" scan "$REPO" >"$SANDBOX/int.out" 2>"$SANDBOX/int.err" &
    pid=$!
    ckpt="$(llm_ckpt_file)" || return 1
    while [ "$tries" -lt 150 ]; do
        if [ "$(cat -- "$ckpt" 2>/dev/null | wc -l)" -eq 2 ] && [ "$(grep -l '^wait=start$' -- "$CLAUDE_STANDIN_LOG"/*.log 2>/dev/null | wc -l)" -eq 2 ]; then break; fi
        sleep 0.1
        tries=$((tries + 1))
    done
    t0="$(date +%s%N)"
    kill -INT -- "-$pid" || { fail "could not send SIGINT to the group"; return 1; }
    wait "$pid"
    rc=$?
    ms=$((($(date +%s%N) - t0) / 1000000))
    [ "$tries" -lt 150 ] || fail "sanity: the fast chunks never finished or the slow ones never started: $(cat -- "$SANDBOX/int.err")"
    assert_eq "$rc" "130" "Ctrl-C exits 130"
    [ "$ms" -lt 3000 ] || fail "the scan took $ms ms to stop"
    assert_empty "$(cat -- "$SANDBOX/int.out")" "no report on stdout, not even part of one"
    assert_eq "$(pgrep -f -- "$CLAUDE_STANDIN_DIR/claude" | wc -l)" "0" "no CLI call is left running"
    assert_eq "$("$TEST_JQ" -c .key -- "$ckpt" | wc -l)" "2" "the checkpoint holds the 2 finished chunks, each a whole line"
    claude_standin_scenario findings || return 1
    scan_cli --dry-run "$REPO"
    assert_rc 0 "the dry run after the interrupt"
    assert_contains "$OUT" "LLM pass: 4 chunks, 2 already checked, 2 to send in 2 calls" "it estimates only the chunks not yet done"
    assert_no_file "$CLAUDE_STANDIN_LOG/"*.log "a dry run never starts the CLI"
    assert_not_contains "$OUT" "roots," "a dry run prints no scanner report"
    sum="$(sha256sum <"$ckpt")" || return 1
    scan_cli --dry-run --fresh "$REPO"
    assert_rc 0 "a fresh dry run"
    assert_contains "$OUT" "LLM pass: 4 chunks, 0 already checked, 4 to send in 4 calls" "--fresh estimates every chunk"
    assert_eq "$(sha256sum <"$ckpt")" "$sum" "a dry run keeps the checkpoint"
    assert_no_file "$CLAUDE_STANDIN_LOG/"*.log "still no CLI start"
    # ^ security a checked chunk whose line vanishes before the report (uninstall, a concurrent --fresh) => a gap, never a silent pass
    # ^ invariant a saved record with a bad disposition => a gap of its unit only; the other units' findings are still reported
    claude_standin_scenario findings delay=2 || return 1
    env -i "${GSG_ENV[@]}" PATH="$CLAUDE_STANDIN_DIR:$TEST_BASE_PATH" XDG_DATA_HOME="$SANDBOX/xdg-data" \
        "$GSG_PROJECT/bin/git-secret-guard" scan --format json "$REPO" >"$SANDBOX/resume.out" 2>"$SANDBOX/resume.err" &
    pid=$!
    while [ "$tries2" -lt 150 ] && ! grep -qs '^wait=start$' -- "$CLAUDE_STANDIN_LOG"/*.log; do
        sleep 0.1
        tries2=$((tries2 + 1))
    done
    line="$(head -n 1 -- "$ckpt")" && lost="$(printf '%s' "$line" | "$TEST_JQ" -r '.records[0][0]')" || return 1
    bad="$(sed -n 2p -- "$ckpt" | "$TEST_JQ" -c '.records[0][5] = "9"')" && broken="$(printf '%s' "$bad" | "$TEST_JQ" -r '.records[0][0]')" || return 1
    printf '%s\n' "$bad" >"$ckpt.tmp" && mv -- "$ckpt.tmp" "$ckpt" || return 1
    wait "$pid"
    rc=$?
    [ "$tries2" -lt 150 ] || fail "sanity: the rerun sent nothing: $(cat -- "$SANDBOX/resume.err")"
    assert_eq "$rc" 3 "the resumed run completes; the vanished and the unmergeable chunk make it incomplete"
    sent=("$CLAUDE_STANDIN_LOG"/*.stdin)
    assert_eq "${#sent[@]}" 2 "only the chunks not yet done are sent"
    OUT="$(cat -- "$SANDBOX/resume.out")"
    for f in f1.txt f2.txt f3.txt f4.txt; do if [ "$f" != "$lost" ] && [ "$f" != "$broken" ]; then want+="$f$nl"; fi; done
    want+="commit ${c[${lost//[!0-9]/}]} was not checked by the LLM: its saved answer is no longer in the checkpoint$nl"
    want+="commit ${c[${broken//[!0-9]/}]} was not checked by the LLM: its saved answers could not be merged"
    assert_eq "$(llm_paths_and_gaps | LC_ALL=C sort)" "$(printf '%s\n' "$want" | LC_ALL=C sort)" \
        "the new findings, the vanished chunk and the unmergeable chunk named as not checked"
    no_leak "zorblax""db0"
}

run_file_tests
