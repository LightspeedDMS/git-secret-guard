#!/usr/bin/env bash
# shellcheck shell=bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/lifecycle.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lifecycle.sh"

test_each_subcommand_saves_its_setting_and_leaves_the_main_state_file_alone() {
    local state
    fresh_install
    state="$(cat -- "$LC_STATE/state")" || return 1
    printf 'mystery=7\ncooldown.claude=9999999999 quota\n' >"$LC_STATE/llm-scan" || return 1
    gsg llm-scan disable
    assert_rc 0 "disable"
    assert_contains "$(cat -- "$LC_STATE/llm-scan")" "enabled=0" "disable"
    gsg llm-scan timeout 120
    assert_rc 0 "timeout"
    assert_contains "$(cat -- "$LC_STATE/llm-scan")" "timeout=120" "timeout"
    gsg llm-scan cli claude
    assert_rc 0 "cli"
    assert_contains "$(cat -- "$LC_STATE/llm-scan")" "cli=claude" "cli"
    gsg llm-scan enable
    assert_rc 0 "enable"
    assert_eq "$(cat -- "$LC_STATE/llm-scan")" $'mystery=7\nenabled=1\ntimeout=120\ncli=claude' "enable sets 1, drops every cooldown, keeps the unknown key"
    assert_eq "$(cat -- "$LC_STATE/state")" "$state" "the main state file is byte-identical"
}

test_a_rejected_argument_changes_nothing() {
    local arg
    fresh_install
    printf 'timeout=30\n' >"$LC_STATE/llm-scan" || return 1
    for arg in 9 601 5 abc 010 ""; do
        gsg llm-scan timeout "$arg"
        assert_rc 2 "timeout [$arg]"
        assert_contains "$ERR" "10 to 600" "[$arg] names the allowed range"
    done
    for arg in 10 600; do
        gsg llm-scan timeout "$arg"
        assert_rc 0 "timeout [$arg] is inside the range"
    done
    printf 'timeout=30\n' >"$LC_STATE/llm-scan" || return 1
    gsg llm-scan cli codex
    assert_rc 1 "an unregistered adapter"
    assert_contains "$ERR" "claude" "names the registered adapters"
    gsg llm-scan timeout
    assert_rc 2 "timeout without a value"
    gsg llm-scan enable now
    assert_rc 2 "enable takes no argument"
    gsg llm-scan
    assert_rc 2 "no subcommand"
    gsg llm-scan frobnicate
    assert_rc 2 "unknown subcommand"
    assert_eq "$(cat -- "$LC_STATE/llm-scan")" "timeout=30" "the file is as it was"
}

test_a_setting_that_cannot_be_saved_exits_1_and_says_so() {
    fresh_install
    printf 'timeout=30\n' >"$LC_STATE/llm-scan" || return 1
    mkdir -- "$LC_STATE/llm-scan.lock" || return 1
    gsg llm-scan disable
    assert_rc 1 "lock held"
    assert_contains "$ERR" "was not saved" "says so"
    assert_eq "$(cat -- "$LC_STATE/llm-scan")" "timeout=30" "file unchanged"
    rmdir -- "$LC_STATE/llm-scan.lock" || return 1
    printf 'timeout=5\n' >"$LC_STATE/llm-scan" || return 1
    gsg llm-scan timeout 90
    assert_rc 1 "an unclear file"
    assert_contains "$ERR" "was not saved" "says so"
    assert_contains "$ERR" "llm-scan enable" "names the fix"
    assert_eq "$(cat -- "$LC_STATE/llm-scan")" "timeout=5" "file unchanged"
    : >"$SANDBOX/plainfile" || return 1
    set_env XDG_STATE_HOME="$SANDBOX/plainfile/x"
    gsg llm-scan disable
    assert_rc 1 "a state dir that cannot be made"
    assert_contains "$ERR" "was not saved" "says so"
}

run_file_tests
