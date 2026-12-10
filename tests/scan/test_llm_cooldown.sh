#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/claude_standin.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/claude_standin.sh"
# shellcheck source=tests/scan/llm_hook_helpers.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/llm_hook_helpers.sh"

LC_COOL_STATE_REL=home/.local/state/git-secret-guard

# ^ why the captured envelope through the stand-in, not a stubbed classify; the dead-proxy path must reach the cooldown end to end (#132 T15)
test_a_refused_connection_cools_down_five_minutes_and_the_next_commit_starts_no_cli() {
    local state="$SANDBOX/$LC_COOL_STATE_REL" before after calls end
    llm_hook_begin && claude_standin_scenario connection-failed && stage_file app.txt 'first row' || return 1
    printf -v before '%(%s)T' -1
    commit_cap refused
    printf -v after '%(%s)T' -1
    assert_rc 0 "a refused connection fails open"
    assert_contains "$ERR" 'WARNING: LLM check skipped (claude: network unreachable)' "network diagnostic"
    llm_hook_assert_cooldown "$state" network 300 "$before" "$after"
    assert_eq "$(llm_hook_starts)" 1 "the first commit reached the CLI"
    calls="$(ls -A -- "$CLAUDE_STANDIN_LOG")"
    end="$(sed -n 's/^cooldown\.claude=\([0-9]*\) network$/\1/p' "$state/llm-scan")"
    [ -n "$end" ] || { fail "no network cooldown end in the settings"; return 1; }
    stage_file app.txt 'second row' || return 1
    commit_cap cooling
    assert_rc 0 "a commit inside the cooldown passes"
    assert_contains "$ERR" 'LLM check skipped (claude: network unreachable)' "the cooldown names its cause"
    assert_contains "$ERR" "retrying after $(llm_hook_until "$end"), or now with git-secret-guard llm-scan enable" "the cooldown line"
    assert_eq "$(ls -A -- "$CLAUDE_STANDIN_LOG")" "$calls" "no CLI start inside the cooldown, not even the version probe"
}

test_a_cooldown_ending_on_another_day_shows_its_date_in_the_cooldown_line() {
    local state="$SANDBOX/$LC_COOL_STATE_REL" now end
    printf -v now '%(%s)T' -1
    end=$((now + 86000))
    llm_hook_begin && claude_standin_scenario clean && stage_file app.txt 'a row' || return 1
    printf '%s\n' enabled=1 "notice_rev=$(notice_rev_current)" "cooldown.claude=$end quota" >"$state/llm-scan" || return 1
    commit_cap dated
    assert_rc 0 "a commit inside the cooldown passes"
    assert_contains "$ERR" "retrying after $(llm_hook_until "$end"), or now with git-secret-guard llm-scan enable" "the cooldown end with its date"
    assert_empty "$(ls -A -- "$CLAUDE_STANDIN_LOG")" "the cooldown starts no CLI"
}

# ^ coupled the install self-check repositories set gsg.llmScan false (desktop_git_check_init, smartgit_verify_commits); this is what they rely on
test_a_repository_opted_out_with_gsg_llmscan_false_claims_no_notice_and_starts_no_cooldown() {
    local state="$SANDBOX/$LC_COOL_STATE_REL"
    llm_hook_begin && rm -f -- "$state/llm-scan" && gitx config --local gsg.llmScan false && stage_file app.txt 'probe row' || return 1
    set_env "PATH=$TEST_BASE_PATH"
    commit_cap opted-out
    assert_rc 0 "an opted-out commit passes"
    assert_not_contains "$ERR" 'new LLM check' "no first-use notice"
    assert_not_contains "$ERR" 'WARNING' "no warning, not even the not-installed one"
    if [ -f "$state/llm-scan" ]; then
        assert_not_contains "$(<"$state/llm-scan")" 'notice_rev=' "the notice is not claimed"
        assert_not_contains "$(<"$state/llm-scan")" 'cooldown.' "no cooldown starts"
    fi
}

run_file_tests
