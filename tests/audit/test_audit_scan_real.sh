#!/usr/bin/env bash
# ^ perf one real scan per test, each repository seeds several scenarios; a new scenario joins a repository here, not a new scan
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/real_helpers.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/real_helpers.sh"
# shellcheck source=tests/support/lfs_fixture.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lfs_fixture.sh"
# shellcheck source=tests/support/claude_standin.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/claude_standin.sh"
# shellcheck source=tests/audit/audit_scan_helpers.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/audit_scan_helpers.sh"

MASKED_TOKEN='ghp_**********************************J6'

# ^ see doc:docs/audit.md#exit-status; before #179 a report or the next scanner still came after a Ctrl-C, the worker unit stops both
# ^ external a background job starts with SIGINT ignored, env --default-signal restores it; INT goes to the whole group like a terminal's Ctrl-C
# ^ security the sleep has this test's own random length => a stand-in of a concurrent run is never counted
test_ctrl_c_while_the_first_scanner_runs_exits_130_with_no_report_and_starts_no_other_scanner() {
    local dur pid rc t0 ms tries=0 slow wpid
    new_repo sigint && printf 'one\n' >a.txt && gitx add a.txt && ncommit "one" || return 1
    use_stubs "" && scan_share || return 1
    dur="30.$RANDOM" && slow="^sleep ${dur//./\\.}\$"
    "$TEST_SETSID" env --default-signal=INT,TERM,HUP -i "${GSG_ENV[@]}" XDG_DATA_HOME="$SANDBOX/xdg-data" STUB_TF_SLEEP="$dur" STUB_TF_INT_EXIT=0 STUB_LOG="$SANDBOX/stub.log" \
        "$GSG_PROJECT/bin/git-secret-guard" scan "$REPO" >"$SANDBOX/int.out" 2>"$SANDBOX/int.err" &
    pid=$!
    while ! pgrep -f -- "$slow" >/dev/null && [ "$tries" -lt 150 ]; do sleep 0.1; tries=$((tries + 1)); done
    if ! pgrep -f -- "$slow" >/dev/null; then
        fail "sanity: the first scanner never started: $(cat -- "$SANDBOX/int.err")"
        kill -KILL -- "-$pid" 2>/dev/null
        wait "$pid" 2>/dev/null
        return 1
    fi
    # ^ why TERM to the worker alone, not its group; the Windows stop sends one before taskkill ends its descendants (lib/core/proc.sh:proc_stop_worker)
    # ^ why a fixed 0.3 s window, not a poll; it proves an absence, a worker without its trap dies at once
    wpid="$(ps -eo pid=,pgid=,args= | awk -v r="bin/git-secret-guard scan $REPO" -v outer="$pid" '$1 == $2 && $1 != outer && index($0, r) { print $1 }')"
    [ -n "$wpid" ] || fail "sanity: no worker leads its own process group"
    [ -z "$wpid" ] || kill -TERM "$wpid"
    sleep 0.3
    { [ -n "$wpid" ] && kill -0 "$wpid" 2>/dev/null; } || fail "the worker died on a TERM to its pid alone while its child ran"
    t0="$(date +%s%N)"
    kill -INT -- "-$pid" || { fail "could not send SIGINT to the group"; return 1; }
    wait "$pid"
    rc=$?
    ms=$((($(date +%s%N) - t0) / 1000000))
    assert_eq "$rc" "130" "Ctrl-C exits 130"
    [ "$ms" -lt 3000 ] || fail "the scan took $ms ms to stop"
    assert_empty "$(cat -- "$SANDBOX/int.out")" "no report on stdout, not even part of one"
    assert_contains "$(cat -- "$SANDBOX/stub.log")" "trufflehog " "the first scanner ran"
    assert_not_contains "$(cat -- "$SANDBOX/stub.log")" "betterleaks " "the second scanner never started"
    assert_eq "$(pgrep -f -- "$slow" | wc -l)" "0" "the scanner is gone"
    assert_eq "$(pgrep -f -- "bin/git-secret-guard scan $REPO" | wc -l)" "0" "no scan process, supervisor or worker, is left"
    assert_empty "$(find "$TEST_WORK_BASE" -maxdepth 1 -name 'gsg-scan.*')" "the work dir is removed"
}

# ^ invariant prints one TSV row per finding (per suppressed entry with $1 = suppressed) = engine, scope, path, first label, in work tree
rows_of() {
    # shellcheck disable=SC2016 # jq program, not shell
    printf '%s' "$OUT" | "$TEST_JQ" -r --arg key "${1:-findings}" '.[$key][] | [.engine, .scope, (.path // "-"), .first.label, (.in_worktree | tostring)] | @tsv'
}

# ^ invariant prints jq program $1 applied to the JSON in OUT
json_of() { printf '%s' "$OUT" | "$TEST_JQ" -r "$1"; }

ncommit() { gitx commit -q --no-verify -m "$1"; }

# ^ invariant commits fixtures/k.txt under a .secret-scan-ignore entry and a.txt holding both inline markers => 4 suppressed findings
exempt_commit() {
    mkdir -p fixtures && token_line >fixtures/k.txt && token_line "# trufflehog:ignore gitleaks:allow" >a.txt || return 1
    printf 'fixtures/**  # test fixtures, fake values\n' >.secret-scan-ignore && gitx add . && ncommit "fixtures"
}

# ^ invariant r.txt token, removed later, rp.txt token behind a replace ref, a message token, author token, committer key, a token in a file name,
# ^ invariant side's s.txt token, a merge adding m.txt (token line 2), o.txt key on orphan pages, staged.txt key, unstaged w.txt key line 2, untracked u.txt
# ^ invariant HEAD = exempt_commit, vendor/ allowlisted, b.txt line 1 of 2 fingerprinted; t.txt, g.txt, a2.txt = trufflehog, gitleaks, both markers
history_repo() {
    local tok key
    tok="$(fake_github_token)" key="$(fake_aws_key)"
    # ^ invariant creds.env holds a pw= value on lines 1 and 2; the line-2 match opens with line 1's newline (#179)
    printf -v PW_LINES 'pw=%s\npw=%s\n' "Zq9""xK7m-Wp3r" "Hb4y""T8n-Qs2vL"
    # ^ invariant aws.env = key id line 1, its secret line 2 (trufflehog reports line 1 only), a clean line 3
    # ^ invariant b64.txt = a token line in base64 on line 1 (trufflehog DecoderName BASE64), a clean line 2
    AWS_PAIR_SECRET="$(fake_aws_secret)"
    new_repo hist || return 1
    printf 'clean\n' >w.txt && printf 'token = "%s"\n' "$tok" >r.txt && gitx add w.txt r.txt && ncommit "root" || return 1
    gitx rm -q r.txt && ncommit "drop r" || return 1
    token_line >rp.txt && gitx add rp.txt && ncommit "rp" && gitx rm -q rp.txt && ncommit "drop rp" || return 1
    gitx replace HEAD~1 "$(gitx commit-tree -p HEAD~2 -m "clean" "HEAD~2^{tree}")" || return 1
    printf 'x\n' >note.txt && gitx add note.txt && ncommit "deploy with $tok" || return 1
    printf 'y\n' >"n-$tok.txt" && gitx add . || return 1
    env -i "${GSG_ENV[@]}" GIT_AUTHOR_NAME="dev $tok" GIT_COMMITTER_NAME="ci $key" "$GIT" commit -q --no-verify -m "names" || return 1
    gitx checkout -q -b side && token_line >s.txt && gitx add s.txt && ncommit "side" || return 1
    gitx checkout -q main && gitx merge -q --no-ff --no-commit side >/dev/null 2>&1
    printf 'x\ntoken = "%s"\n' "$tok" >m.txt && gitx add m.txt && ncommit "merge side" || return 1
    gitx checkout -q --orphan pages && gitx rm -rqf . && printf 'id = %s\n' "$key" >o.txt && gitx add o.txt && ncommit "pages" || return 1
    gitx checkout -q main && exempt_commit || return 1
    mkdir -p vendor && token_line >vendor/x.txt && printf '%s\n%s\n' "$(token_line)" "$(token_line)" >b.txt && printf '%s' "$PW_LINES" >creds.env || return 1
    printf 'AWS_ACCESS_KEY_ID=%s\nAWS_SECRET_ACCESS_KEY=%s\nregion_tail=pairtail\n' "$key" "$AWS_PAIR_SECRET" >aws.env || return 1
    printf '%s\nb64tail\n' "$(printf 'token = "%s"' "$tok" | base64 | tr -d '\n')" >b64.txt || return 1
    token_line "# trufflehog:ignore" >t.txt && token_line "# gitleaks:allow" >g.txt && token_line "// gitleaks:allow trufflehog:ignore" >a2.txt || return 1
    gitx add . && ncommit "vendor" || return 1
    printf '[extend]\nuseDefault = true\n\n[[allowlists]]\npaths = [%s]\n' "'''^vendor/'''" >.gitleaks.toml && printf 'b.txt:github-pat:1\n' >.gitleaksignore || return 1
    printf 'more\n%s\n' "$(token_line)" >>vendor/x.txt && gitx add . && ncommit "betterleaks files" || return 1
    printf 'id = %s\n' "$key" >staged.txt && gitx add staged.txt || return 1
    printf 'clean\nid = %s\n' "$key" >w.txt && printf 'token = "%s"\n' "$tok" >u.txt
}

# ^ invariant the CLI start loads audit/scan alone of lib/scan and lib/audit => status and doctor still run on a damaged share
# ^ perf the sandbox share already holds lib/, only bin/ and VERSION are copied (a whole lib/ copy is slow on NTFS); each damage is undone
test_a_library_the_scan_loads_that_is_missing_or_unreadable_is_named_and_nothing_is_scanned() {
    local d="$SHARE"
    new_repo libs || return 1
    cp -a -- "$GSG_PROJECT/bin" "$GSG_PROJECT/VERSION" "$d/" || return 1
    mv -- "$d/lib/audit/engines.sh" "$SANDBOX/engines.sh" || return 1
    run_cap env -i "${GSG_ENV[@]}" "$d/bin/git-secret-guard" scan "$REPO"
    mv -- "$SANDBOX/engines.sh" "$d/lib/audit/engines.sh" || return 1
    assert_rc 3 "a missing library leaves the scan undone"
    assert_contains "$ERR" "lib/audit/engines.sh" "the missing file is named"
    assert_empty "$OUT" "no partial report"
    chmod 000 "$d/lib/scan/extract.sh" || return 1
    if [ ! -r "$d/lib/scan/extract.sh" ]; then
        run_cap env -i "${GSG_ENV[@]}" "$d/bin/git-secret-guard" scan "$REPO"
        assert_rc 3 "an unreadable library leaves the scan undone"
        assert_contains "$ERR" "lib/scan/extract.sh" "the unreadable file is named"
    fi
    chmod 644 "$d/lib/scan/extract.sh"
}

test_the_whole_history_the_work_tree_and_head_exemptions_are_scanned_and_no_value_is_printed() {
    need_real_tools
    history_repo || { fail "the repository could not be built"; return 1; }
    llm_on && claude_standin_scenario clean || return 1
    local before rows sent
    before="$(gitx for-each-ref; sha256sum <"$REPO/.git/index"; gitx status --porcelain)"
    scan_cli --format json "$REPO"
    assert_rc 1 "findings in a complete scan"
    sent="$(cat -- "$CLAUDE_STANDIN_LOG"/*.stdin)"
    llm_no_leak "$(fake_github_token)"
    llm_no_leak "$(fake_aws_key)"
    llm_no_leak "$AWS_PAIR_SECRET"
    assert_not_contains "$sent" "pairtail" "a credential with a secret part off its reported line withholds its file section whole"
    assert_not_contains "$sent" "b64tail" "a decoded trufflehog finding withholds its file section whole"
    assert_contains "$sent" "[withheld]" "a flagged or exemption-hidden row goes as [withheld]"
    assert_contains "$sent" "=== :message " "each commit message is a section"
    assert_not_contains "$sent" "=== fixtures/" "a path HEAD's .secret-scan-ignore excludes is not sent"
    assert_eq "$(gitx for-each-ref; sha256sum <"$REPO/.git/index"; gitx status --porcelain)" "$before" "refs, index and status are unchanged"
    no_leak "$(fake_github_token)"
    no_leak "$(fake_aws_key)"
    no_leak "$AWS_PAIR_SECRET"
    rows="$(rows_of)" || { fail "the JSON does not parse"; return 1; }
    assert_contains "$rows" $'trufflehog\tfile\tr.txt\tfirst\tfalse' "added then removed: not in the work tree"
    assert_contains "$rows" $'trufflehog\tfile\trp.txt\tfirst\tfalse' "a replace ref hides nothing"
    assert_contains "$rows" $'betterleaks\tfile\to.txt\tfirst\tfalse' "the orphan root, not in main's work tree"
    assert_contains "$rows" $'trufflehog\tmessage\t-\tfirst\tnull' "the commit message"
    assert_contains "$rows" $'betterleaks\tauthor\t-\tfirst\tnull' "the author"
    assert_contains "$rows" $'betterleaks\tcommitter\t-\tfirst\tnull' "the committer"
    assert_contains "$rows" $'trufflehog\tpath\tn-'"$MASKED_TOKEN"$'.txt\tfirst\tnull' "the file name, masked"
    assert_contains "$rows" $'betterleaks\tfile\tm.txt\tfirst\ttrue' "the merge resolution"
    assert_contains "$rows" $'betterleaks\tfile\tstaged.txt\tstaged\ttrue' "the staged file"
    assert_contains "$rows" $'betterleaks\tfile\tw.txt\twork tree\ttrue' "the unstaged line"
    assert_contains "$rows" $'trufflehog\tfile\tu.txt\twork tree\ttrue' "the untracked file"
    assert_contains "$rows" $'trufflehog\tfile\tvendor/x.txt\tfirst\ttrue' "trufflehog reads no betterleaks file"
    assert_contains "$rows" $'betterleaks\tfile\tt.txt\tfirst\ttrue' "trufflehog:ignore mutes trufflehog only"
    assert_contains "$rows" $'trufflehog\tfile\tg.txt\tfirst\ttrue' "gitleaks:allow mutes betterleaks only"
    assert_contains "$rows" $'betterleaks\tfile\tb.txt\tfirst\ttrue' "a fingerprint mutes its own line only"
    assert_eq "$(json_of '[.findings[] | select(.engine == "betterleaks" and (.path == "b.txt" or .path == "m.txt" or .path == "s.txt" or .path == "w.txt")) | "\(.path):\(.line):\(.commits | length)"] | sort | join(" ")')" \
        "b.txt:2:1 m.txt:2:1 s.txt:1:1 w.txt:2:0" "an added line N stays at line N; a merge adds no row it inherits"
    # ^ why .suppressed, not .findings; HEAD's .gitleaks.toml turns our rules off in the with variant, the without variant still cuts the value
    assert_eq "$(json_of '[.suppressed[] | select(.path == "creds.env" and .rule == "password-assignment-bare") | "\(.line):\(.value)"] | sort | join(" ")')" \
        "1:pw=Z*********3r 2:pw=H**********vL" "a match opening with the newline before it is cut whole from its own line (#179)"
    no_leak "${PW_LINES%%$'\n'*}"
    no_leak "${PW_LINES#*$'\n'}"
    assert_eq "$(json_of '[.schema, .version, .status, .coverage.roots, .coverage.work_tree, (.gaps | length)] | map(tostring) | join(" ")')" \
        "git-secret-guard-scan 1 findings 2 scanned 0" "schema, status and coverage"
    assert_eq "$(json_of '[.findings[] | select(.path == "o.txt") | .refs[]] | unique | join(",")')" "refs/heads/pages" "the refs holding the orphan root"
    assert_eq "$(json_of '[.findings[] | select(.path == "r.txt") | .value] | unique | join(",")')" "$MASKED_TOKEN" "the value, masked"
    assert_eq "$(json_of '[.findings[] | .engine + ":" + (.path // "-")] | map(select(. == "betterleaks:vendor/x.txt" or . == "betterleaks:a.txt" or . == "betterleaks:a2.txt" or . == "betterleaks:g.txt" or . == "trufflehog:a.txt" or . == "trufflehog:a2.txt" or . == "trufflehog:t.txt" or test(":fixtures/"))) | length')" \
        "0" "no engine reports what the HEAD files or its own markers mute"
    assert_eq "$(json_of '.suppressed[] | [.engine, .path, .suppressed_by.kind, .suppressed_by.file, (.suppressed_by.line // "-"), .suppressed_by.reason] | @tsv' | sort)" \
        "$(printf '%s\n' $'betterleaks\ta.txt\tmarker\ta.txt\t1\tinline gitleaks:allow' \
            $'betterleaks\ta2.txt\tmarker\ta2.txt\t1\tinline gitleaks:allow' \
            $'betterleaks\tb.txt\tgitleaksignore\t.gitleaksignore\t1\tfingerprint in .gitleaksignore' \
            $'betterleaks\tcreds.env\tallowlist\t.gitleaks.toml\t-\tallowlist in .gitleaks.toml' \
            $'betterleaks\tcreds.env\tallowlist\t.gitleaks.toml\t-\tallowlist in .gitleaks.toml' \
            $'betterleaks\tfixtures/k.txt\tignore-file\t.secret-scan-ignore\t1\ttest fixtures, fake values' \
            $'betterleaks\tg.txt\tmarker\tg.txt\t1\tinline gitleaks:allow' \
            $'betterleaks\tvendor/x.txt\tallowlist\t.gitleaks.toml\t-\tallowlist in .gitleaks.toml' \
            $'trufflehog\ta.txt\tmarker\ta.txt\t1\tinline trufflehog:ignore' \
            $'trufflehog\ta2.txt\tmarker\ta2.txt\t1\tinline trufflehog:ignore' \
            $'trufflehog\tfixtures/k.txt\tignore-file\t.secret-scan-ignore\t1\ttest fixtures, fake values' \
            $'trufflehog\tt.txt\tmarker\tt.txt\t1\tinline trufflehog:ignore' | sort)" \
        "each suppressed finding names the HEAD entry or marker that hid it"
}

test_a_clean_bare_repository_exits_0_with_no_work_tree_and_counts_what_head_exempts() {
    need_real_tools
    new_repo origin && exempt_commit || return 1
    gitx clone -q --bare "$REPO" "$SANDBOX/repos/bare.git" || return 1
    scan_cli "$SANDBOX/repos/bare.git"
    assert_rc 0 "every finding is exempt"
    assert_contains "$OUT" "1 roots, work tree none)" "a bare repository has no work tree"
    assert_contains "$OUT" "suppressed by the repository's exemptions: 4" "text prints the count"
    assert_not_contains "$OUT" "GAP" "no work tree is not a gap"
    assert_contains "$OUT" "the scan is complete" "complete"
    no_leak "$(fake_github_token)"
}

# ^ see test:test_a_repository_without_commits_becomes_one_work_tree_unit_with_its_untracked_file (test_audit_walk.sh), the unit it scans
test_a_repository_without_commits_and_nothing_to_scan_is_clean_without_a_scanner() {
    new_repo empty || return 1
    scan_cli "$REPO"
    assert_rc 0 "an unborn HEAD is no error"
    assert_contains "$OUT" "(0 commits, 0 roots, work tree scanned)" "the work tree of a repository without commits"
    assert_contains "$OUT" "the scan is complete" "complete"
    if [ -w /dev/full ]; then
        env -i "${GSG_ENV[@]}" XDG_DATA_HOME="$SANDBOX/xdg-data" "$GSG_PROJECT/bin/git-secret-guard" scan "$REPO" >/dev/full 2>"$SANDBOX/full.err"
        assert_eq "$?" "3" "a report that cannot be written is no result"
        assert_contains "$(cat -- "$SANDBOX/full.err")" "could not be written" "said on stderr"
    fi
}

test_a_shallow_sha256_clone_with_grafts_lfs_an_invalid_ignore_file_and_a_missing_engine_is_incomplete_and_names_each() {
    need_real_tools
    # ^ see tests/support/lib.sh:write_settings; args = trufflehog, betterleaks, jq => only betterleaks points at a missing file
    write_settings "$REAL_TRUFFLEHOG" "$SANDBOX/no-such-betterleaks" "$TEST_JQ"
    mkdir -p -- "$SANDBOX/repos/deep" && cd -- "$SANDBOX/repos/deep" && gitx init -q --object-format=sha256 . || return 1
    REPO="$SANDBOX/repos/deep"
    printf 'one\n' >a.txt && gitx add a.txt && ncommit "one" || return 1
    token_line >b.txt && printf 'b.txt\n' >.secret-scan-ignore && gitx add . && ncommit "two" || return 1
    gitx clone -q --depth 1 "file://$REPO" "$SANDBOX/repos/shallow" || return 1
    REPO="$SANDBOX/repos/shallow"
    cd -- "$REPO" || return 1
    token_line >"$SANDBOX/obj-here" && printf 'other content\n' >"$SANDBOX/obj-gone" || return 1
    lfs_store data/here.bin "$SANDBOX/obj-here" && lfs_store data/gone.bin "$SANDBOX/obj-gone" || return 1
    gitx add data && ncommit "lfs" || return 1
    rm -rf -- "$REPO/.git/lfs/objects/${LFS_OID:0:2}" && : >"$REPO/.git/info/grafts" || return 1
    scan_cli "$REPO"
    assert_rc 3 "gaps and an engine that did not run leave the scan incomplete"
    assert_contains "$OUT" "GAP  exemptions: " "the invalid ignore file is a gap"
    assert_contains "$OUT" ".secret-scan-ignore line 1" "its line is named"
    assert_contains "$OUT" "GAP  grafts: " "grafts"
    assert_contains "$OUT" "GAP  lfs: " "the missing LFS object"
    assert_contains "$OUT" "data/gone.bin" "named by path"
    assert_contains "$OUT" "GAP  shallow: " "the shallow clone"
    assert_contains "$OUT" "$(gitx rev-parse HEAD~1)" "the boundary commit is named"
    assert_contains "$OUT" "ENGINE  betterleaks did not run" "the engine that did not run is named"
    assert_contains "$OUT" "FINDING  trufflehog Github  file data/here.bin:1" "the other engine still reports the local object at its pointer path"
    assert_contains "$OUT" "FINDING  trufflehog Github  file b.txt:1" "the SHA-256 boundary commit is scanned in full, without the invalid exemptions"
    assert_contains "$OUT" "first: boundary $(gitx rev-parse HEAD~1)" "labelled boundary"
    assert_contains "$OUT" "the scan is incomplete (exit 3)" "incomplete"
    no_leak "$(fake_github_token)"
    # ^ perf the SARIF proof with real scanners rescans this repository, the cheapest one with findings and gaps; see doc:docs/audit.md#sarif---format-sarif
    scan_cli --format sarif "$REPO"
    assert_rc 3 "sarif: the same exit status"
    no_leak "$(fake_github_token)"
    sarif_shape
    assert_eq "$(json_of '.runs[0] | .tool.driver.version, .invocations[0].executionSuccessful, ([.invocations[0].toolExecutionNotifications[].message.text | split(":")[0]] | unique | join(",")),
        (.results[] | "\(.ruleId) \(.locations[0].physicalLocation.artifactLocation.uri):\(.locations[0].physicalLocation.region.startLine) \(.properties.first.label) \(.message.text)")' | sort)" \
        "$(printf '%s\n' "$(<"$GSG_PROJECT/VERSION")" false "engine betterleaks did not run or did not finish,gap exemptions,gap grafts,gap lfs,gap shallow" \
            "trufflehog/Github b.txt:1 boundary trufflehog Github: value $MASKED_TOKEN" "trufflehog/Github data/here.bin:1 first trufflehog Github: value $MASKED_TOKEN" | sort)" \
        "sarif: the version, a failed run with one notification per gap and engine, each finding at its path and line with its masked value"
}

test_usage_errors_exit_2() {
    scan_cli --format xml
    assert_rc 2 "an unknown format"
    assert_contains "$ERR" "--format is text, json or sarif" "names the formats"
    scan_cli "$SANDBOX/no-such-dir"
    assert_rc 2 "a missing directory"
    scan_cli a b
    assert_rc 2 "two repositories"
    scan_cli --no-llm --dry-run
    assert_rc 2 "--no-llm with --dry-run"
    assert_contains "$ERR" "--no-llm cannot be combined" "names the conflict"
    scan_cli --no-llm --fresh
    assert_rc 2 "--no-llm with --fresh"
    assert_contains "$ERR" "--no-llm cannot be combined" "names the conflict"
}

run_file_tests
