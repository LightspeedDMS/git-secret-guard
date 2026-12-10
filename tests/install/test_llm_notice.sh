#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/lifecycle.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lifecycle.sh"

NOTICE_HEAD="git-secret-guard: new LLM check"

test_install_prints_the_notice_until_the_settings_file_says_it_was_shown_and_writes_nothing() {
    local state
    local LC_KEEP_LLM_DEFAULT=1
    lc_begin && lc_make_fixtures && lc_use_fixtures || return 1
    gsg install
    assert_rc 0 "first install"
    assert_contains "$OUT" "$NOTICE_HEAD" "the notice is printed"
    assert_contains "$OUT" "git-secret-guard llm-scan disable" "with the way to switch it off"
    assert_no_file "$LC_STATE/llm-scan" "install writes no settings file"
    state="$(cat -- "$LC_STATE/state")" || return 1
    gsg install
    assert_rc 0 "second install"
    assert_contains "$OUT" "$NOTICE_HEAD" "a second install shows it again, nothing recorded it"
    assert_eq "$(cat -- "$LC_STATE/state")" "$state" "the main state file is byte-identical across the repeat"
    printf 'notice_rev=0\n' >"$LC_STATE/llm-scan" || return 1
    gsg install
    assert_rc 0 "install with a revision below the current one"
    assert_contains "$OUT" "$NOTICE_HEAD" "a revision below the current one"
    assert_eq "$(cat -- "$LC_STATE/llm-scan")" "notice_rev=0" "the file is as it was"
    assert_eq "$(cat -- "$LC_STATE/state")" "$state" "the main state file is still byte-identical"
    printf 'notice_rev=%s\nenabled=0\n' "$(notice_rev_current)" >"$LC_STATE/llm-scan" || return 1
    gsg install
    assert_rc 0 "install at the current revision"
    assert_not_contains "$OUT" "$NOTICE_HEAD" "silent once the revision is current, also when disabled"
}

test_uninstall_removes_exactly_the_two_llm_files_the_spec_lists() {
    local left
    fresh_install
    printf 'enabled=1\n' >"$LC_STATE/llm-scan" || return 1
    printf 'time=1\n' >"$LC_STATE/llm-scan.last" || return 1
    mkdir -- "$LC_STATE/llm-scan.lock" || return 1
    for left in llm-scan.tmp.abc123 llm-scan.last.tmp.abc123 llm-scan.tmp.backup; do
        printf 'mine\n' >"$LC_STATE/$left" || return 1
    done
    gsg uninstall
    assert_rc 0 "uninstall"
    assert_no_file "$LC_STATE/llm-scan" "settings file"
    assert_no_file "$LC_STATE/llm-scan.last" "outcome record"
    for left in llm-scan.tmp.abc123 llm-scan.last.tmp.abc123 llm-scan.tmp.backup; do
        assert_eq "$(cat -- "$LC_STATE/$left")" "mine" "$left is not provably ours: kept"
    done
    assert_file "$LC_STATE/llm-scan.lock" "the lock folder may belong to a live save: kept"
    rm -rf -- "${LC_STATE:?}/llm-scan.lock" "${LC_STATE:?}/llm-scan.tmp.abc123" "${LC_STATE:?}/llm-scan.last.tmp.abc123" "${LC_STATE:?}/llm-scan.tmp.backup" || return 1
    gsg install
    assert_rc 0 "reinstall"
    assert_contains "$OUT" "$NOTICE_HEAD" "a reinstall shows the notice again"
}

run_file_tests
