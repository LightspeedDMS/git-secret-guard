#!/usr/bin/env bash
# ^ see doc:docs/scan.md#the-commit-msg-event; pre-commit leaves trufflehog to commit-msg only when git lists our hook enabled there (#161)
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/claude_standin.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/claude_standin.sh"
# shellcheck source=tests/scan/llm_hook_helpers.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/llm_hook_helpers.sh"

CALLS=""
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

# ^ invariant rows label|printf %b text|status of git hook list commit-msg; a status other than 0 or no line exactly git-secret-guard keeps trufflehog
# ^ see test_message.sh:test_a_clean_message_is_scanned_as_one_file_and_prints_only_the_pass_line for real git's enabled line and the deferred pass line
test_pre_commit_keeps_trufflehog_unless_git_lists_the_hook_enabled_for_commit_msg() {
    local row label text rc
    local -a rows=(
        'near names|disabled\tgit-secret-guard\nevent-disabled\tgit-secret-guard\ngit-secret-guard-old\n|0'
        'listed but failing|git-secret-guard\n|1'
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
        assert_contains "$ERR" "$PLAIN_LABEL" "$label: trufflehog stays at pre-commit"
        assert_eq "$(launches primary)" 2 "$label: trufflehog launches over both events"
    done
    # ^ why a betterleaks block on the deferring row, not a clean commit; 0 launches = deferred, and a betterleaks-only run expects no trufflehog files
    EXTRA_ENV=()
    set_env 'HL_TEST_OUT=other\ngit-secret-guard\n' 'HL_TEST_RC=0' 'STUB_GL_FINDINGS=host-rule|a.txt|1'
    defer_log among && stage_file a.txt among || return 1
    commit_cap among
    assert_rc 1 "listed among others: betterleaks blocks at pre-commit"
    assert_contains "$ERR" "  betterleaks host-rule (match)  a.txt:1" "listed among others: the betterleaks row"
    assert_not_contains "$ERR" "no findings" "listed among others: no pass line"
    assert_not_contains "$ERR" "the scanner wrapper produced no result" "listed among others: trufflehog was not expected at pre-commit"
    assert_eq "$(launches primary)" 0 "listed among others: deferred, and the block came before commit-msg"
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
        if [ "${setting%%=*}" = STUB_TF_FINDINGS ]; then
            assert_contains "$ERR" "  trufflehog  Github (match)  app.txt:2" "the trufflehog row of the added line"
            assert_contains "$ERR" "To bypass this check for one commit: git commit --no-verify" "the bypass line"
        fi
        EXTRA_ENV=()
    done
}

# ^ invariant clock_jump <seconds> <callers> <tag> moves the shell clock after each wait of a listed caller and logs it; run_scanners counts as its caller
clock_jump() {
    set_env "CJ_TEST_BY=$1" "CJ_TEST_IN=$2" "CJ_TEST_LOG=$SANDBOX/clock.$3"
    # shellcheck disable=SC2016 # expanded by the hook's settings
    use_stubs 'wait() {
    local rc=0 by="${FUNCNAME[1]:-}"
    builtin wait "$@" || rc=$?
    if [ "$by" = run_scanners ]; then by="${FUNCNAME[2]:-}"; fi
    case " $CJ_TEST_IN " in
        *" $by "*) SECONDS=$((SECONDS + CJ_TEST_BY)); printf "%s\n" "$by" >>"$CJ_TEST_LOG" ;;
    esac
    return "$rc"
}'
}

# ^ invariant the dispatch deadline starts after the primary scan (main), the deferred trufflehog and the context wait; 75 s after each > the 60 s default
# ^ why two commits, not one; one re-arm under test per commit => a failure names the clock it hit (context withheld, or dispatch timed out)
test_a_deferred_commit_runs_trufflehog_before_dispatch_and_its_scan_time_leaves_the_llm_deadline() {
    local callers tag caller input
    for callers in 'main trufflehog_before_dispatch' llm_context_finish; do
        tag="${callers// /-}"
        defer_llm_begin "$tag" && clock_jump 75 "$callers" "$tag" || return 1
        commit_cap "$tag"
        assert_rc 0 "$tag: a clean commit passes"
        assert_eq "$(llm_hook_starts)" 1 "$tag: the CLI got the chunk"
        assert_not_contains "$ERR" 'LLM check skipped' "$tag: no timeout"
        input="$(claude_standin_one_log stdin)" || { fail "$tag: the stand-in received no chunk"; return 1; }
        assert_contains "$(<"$input")" 'intro stays' "$tag: the context row was sent, not withheld"
        for caller in $callers; do
            grep -qx -- "$caller" "$SANDBOX/clock.$tag" || fail "$tag: the clock did not jump after the wait of $caller"
        done
        EXTRA_ENV=()
    done
    assert_contains "$ERR" "$PLAIN_LABEL" "trufflehog scanned the added lines at pre-commit"
    assert_eq "$(launches primary)" 2 "pre-commit for the LLM step, then commit-msg"
    assert_eq "$(launches context)" 1 "one private context scan"
}

# ^ security a backward clock reading before the re-arm still ends dispatch for good; see lib/scan/llm-scan.sh:llm_scan_rearm
test_a_backward_clock_before_the_dispatch_deadline_sends_nothing() {
    defer_llm_begin backward && clock_jump -100 trufflehog_before_dispatch backward || return 1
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
