#!/usr/bin/env bash
# ^ see doc:docs/scan.md#the-commit-msg-event; pre-commit leaves trufflehog to commit-msg only when git lists our hook enabled there (#161)
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/claude_standin.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/claude_standin.sh"
# shellcheck source=tests/scan/llm_hook_helpers.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/llm_hook_helpers.sh"

CALLS=""
DEFERRED_LABEL="(betterleaks $TEST_GL_VERSION; trufflehog $TEST_TF_VERSION at commit-msg): no findings"
PLAIN_LABEL="(trufflehog $TEST_TF_VERSION, betterleaks $TEST_GL_VERSION): no findings"

defer_log() {
    CALLS="$SANDBOX/calls.$1"
    : >"$CALLS" && set_env "STUB_LOG=$CALLS"
}

# ^ invariant launches primary|context prints the trufflehog starts of one scope in the stand-in log; a context start names llm-payload/context
launches() {
    local line n=0
    while IFS= read -r line; do
        [[ $line == 'trufflehog '* ]] || continue
        case "$1:$line" in
            context:*/llm-payload/context*) n=$((n + 1)) ;;
            primary:*/llm-payload/context*) ;;
            primary:*) n=$((n + 1)) ;;
        esac
    done <"$CALLS"
    printf '%s' "$n"
}

test_with_commit_msg_listed_pre_commit_runs_betterleaks_alone_and_names_the_deferral() {
    new_repo listed && enable_message_hook && defer_log listed && stage_file a.txt hello || return 1
    commit_cap clean
    assert_rc 0 "a clean commit passes"
    assert_pass_line_only "$ERR" "one line, both events"
    assert_contains "$ERR" "$DEFERRED_LABEL" "the pass line says trufflehog runs at commit-msg"
    assert_eq "$(launches primary)" 1 "one trufflehog launch per commit, at commit-msg"
}

test_without_the_commit_msg_event_pre_commit_runs_both_scanners() {
    new_repo unlisted && defer_log unlisted && stage_file a.txt hello || return 1
    commit_cap clean
    assert_rc 0 "a clean commit passes"
    assert_contains "$ERR" "$PLAIN_LABEL" "the pass line is unchanged"
    assert_eq "$(launches primary)" 1 "trufflehog ran at pre-commit"
}

# ^ invariant rows label|printf %b text|status of git hook list commit-msg; only status 0 with a line exactly git-secret-guard defers
test_pre_commit_keeps_trufflehog_unless_git_lists_the_hook_enabled_for_commit_msg() {
    local row label text rc want
    local -a rows=(
        'disabled|disabled\tgit-secret-guard\n|0'
        'event-disabled|event-disabled\tgit-secret-guard\n|0'
        'not registered||1'
        'git 2.52|unknown subcommand: list\n|129'
        'valueless enabled||128'
        'listed but failing|git-secret-guard\n|1'
        'another name|git-secret-guard-old\n|0'
        'listed among others|other\ngit-secret-guard\n|0'
    )
    # shellcheck disable=SC2016 # expanded by the hook's settings
    use_stubs 'git() { if [ "${1:-} ${2:-} ${3:-}" = "hook list commit-msg" ]; then printf "%b" "$HL_TEST_OUT"; return "$HL_TEST_RC"; fi; command git "$@"; }' &&
        new_repo outcomes && enable_message_hook || return 1
    for row in "${rows[@]}"; do
        IFS='|' read -r label text rc <<<"$row"
        EXTRA_ENV=()
        set_env "HL_TEST_OUT=$text" "HL_TEST_RC=$rc"
        defer_log "${label// /-}" && stage_file a.txt "$label" || return 1
        commit_cap "$label"
        assert_rc 0 "$label: a clean commit passes"
        want=2
        if [ "$label" = 'listed among others' ]; then
            assert_contains "$ERR" "$DEFERRED_LABEL" "$label: deferred"
            want=1
        else
            assert_contains "$ERR" "$PLAIN_LABEL" "$label: trufflehog stays at pre-commit"
        fi
        assert_eq "$(launches primary)" "$want" "$label: trufflehog launches over both events"
    done
}

test_a_betterleaks_finding_still_blocks_at_pre_commit_when_trufflehog_is_deferred() {
    new_repo glblock && enable_message_hook && defer_log glblock && stage_file a.txt hello || return 1
    set_env 'STUB_GL_FINDINGS=host-rule|a.txt|1'
    commit_cap blocked
    assert_rc 1 "betterleaks blocks"
    assert_contains "$ERR" "  betterleaks host-rule (match)  a.txt:1" "the betterleaks row"
    assert_not_contains "$ERR" "no findings" "no pass line"
    assert_not_contains "$ERR" "the scanner wrapper produced no result" "trufflehog was not expected at pre-commit"
    assert_eq "$(launches primary)" 0 "pre-commit blocked before commit-msg could run trufflehog"
}

defer_llm_begin() {
    llm_hook_begin && enable_message_hook && claude_standin_scenario clean &&
        llm_hook_base app.txt 'intro stays' 'old row' 'end stays' && stage_file app.txt 'intro stays' 'new row' 'end stays' || return 1
    defer_log "$1"
}

# ^ security a deferred trufflehog must judge the added lines before any of them reaches the CLI; a hit or an error blocks, nothing is sent
test_a_deferred_trufflehog_hit_or_error_blocks_before_the_cli_receives_anything() {
    local setting
    for setting in 'STUB_TF_FINDINGS=Github|false|app.txt|2' 'STUB_TF_RC=1'; do
        defer_llm_begin "${setting%%=*}" || return 1
        set_env "$setting"
        commit_cap llm-gate
        assert_rc 1 "${setting%%=*}: the commit is blocked"
        assert_eq "$(llm_hook_starts)" 0 "${setting%%=*}: the CLI received no chunk"
        assert_not_contains "$ERR" "no findings" "${setting%%=*}: no pass line"
        EXTRA_ENV=()
    done
    defer_llm_begin rows && set_env 'STUB_TF_FINDINGS=Github|false|app.txt|2' || return 1
    commit_cap llm-gate-rows
    assert_contains "$ERR" "  trufflehog  Github (match)  app.txt:2" "the trufflehog row of the added line"
    assert_contains "$ERR" "To bypass this check for one commit: git commit --no-verify" "the bypass line"
}

test_a_deferred_commit_that_dispatches_runs_trufflehog_first_and_keeps_the_plain_pass_line() {
    defer_llm_begin dispatch || return 1
    commit_cap dispatched
    assert_rc 0 "a clean commit passes"
    assert_eq "$(llm_hook_starts)" 1 "the CLI got the chunk"
    assert_contains "$ERR" "$PLAIN_LABEL" "trufflehog scanned the added lines at pre-commit"
    assert_eq "$(launches primary)" 2 "pre-commit for the LLM step, then commit-msg"
    assert_eq "$(launches context)" 1 "one private context scan"
}

# ^ invariant no CLI found, a later commit in its cooldown => no context scan; the fixture pins discovery to an unused binary name
test_no_located_cli_and_a_cooldown_start_no_context_scan() {
    llm_hook_begin && claude_standin_scenario clean && llm_hook_base app.txt 'intro stays' 'old row' || return 1
    use_stubs 'llm_cli_claude_describe() { LLM_CLI_DISPLAY=claude; LLM_CLI_NAMES=(claude-fixture-only); LLM_CLI_KNOWN_DIRS=(); }' || return 1
    local step
    for step in missing cooling; do
        defer_log "$step" && stage_file app.txt 'intro stays' "$step row" || return 1
        commit_cap "$step"
        assert_rc 0 "$step: the commit passes"
        assert_eq "$(launches context)" 0 "$step: no context scan"
        assert_eq "$(launches primary)" 1 "$step: the primary scan alone"
    done
    assert_contains "$(<"$SANDBOX/home/.local/state/git-secret-guard/llm-scan.last")" $'outcome=cooldown\ncause=not-installed' "the second commit was in the cooldown"
}

# ^ invariant clock_jump <seconds> <caller> moves the shell clock after each wait of the named caller; a run_scanners jump only in trufflehog_before_dispatch
clock_jump() {
    set_env "CJ_TEST_BY=$1" "CJ_TEST_IN=$2"
    # shellcheck disable=SC2016 # expanded by the hook's settings
    use_stubs 'wait() {
    local rc=0
    builtin wait "$@" || rc=$?
    case "${FUNCNAME[1]:-}:${FUNCNAME[2]:-}" in
        "$CJ_TEST_IN":* | run_scanners:"$CJ_TEST_IN") SECONDS=$((SECONDS + CJ_TEST_BY)) ;;
    esac
    return "$rc"
}'
}

# ^ invariant the dispatch deadline starts after the deferred trufflehog and the context wait; a 75 s jump there exceeds the 60 s default
test_deferred_trufflehog_and_context_scan_time_does_not_consume_the_llm_deadline() {
    local caller
    for caller in trufflehog_before_dispatch llm_context_finish; do
        defer_llm_begin "slow-$caller" && clock_jump 75 "$caller" || return 1
        commit_cap "slow-$caller"
        assert_rc 0 "$caller: a clean commit passes"
        assert_eq "$(llm_hook_starts)" 1 "$caller: the chunk still started"
        assert_not_contains "$ERR" 'LLM check skipped' "$caller: no timeout"
        EXTRA_ENV=()
    done
}

# ^ security a backward clock reading before the re-arm still ends dispatch for good; see lib/scan/llm-scan.sh:llm_scan_rearm
test_a_backward_clock_before_the_dispatch_deadline_sends_nothing() {
    defer_llm_begin backward && clock_jump -100 trufflehog_before_dispatch || return 1
    commit_cap backward
    assert_rc 0 "an unavailable check passes"
    assert_contains "$ERR" 'WARNING: LLM check skipped (claude: no answer within 60 s)' "the timeout warning"
    assert_eq "$(llm_hook_starts)" 0 "nothing was dispatched"
}

test_a_context_scan_that_cannot_start_sends_nothing_and_warns_local() {
    defer_llm_begin nostart || return 1
    # shellcheck disable=SC2016 # expanded by the hook's settings
    use_stubs 'mkdir() { if [ "${FUNCNAME[1]:-}" = llm_context_start ]; then return 1; fi; command mkdir "$@"; }' || return 1
    commit_cap nostart
    assert_rc 0 "an unavailable check passes"
    assert_contains "$ERR" 'WARNING: LLM check skipped (claude: local problem: context scan); not checked: this commit' "the local warning"
    assert_eq "$(llm_hook_starts)" 0 "nothing was dispatched"
}

run_file_tests
