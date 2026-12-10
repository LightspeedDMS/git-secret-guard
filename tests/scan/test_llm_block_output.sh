#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/claude_standin.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/claude_standin.sh"
# shellcheck source=tests/scan/llm_hook_helpers.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/llm_hook_helpers.sh"

LBO_BYPASS='To bypass this check for one commit: git commit --no-verify'
LBO_HEADER='git-secret-guard: 1 finding(s) from the LLM check (claude) in lines this commit adds:'
LBO_GUIDANCE_LINES=(
    'What to do:'
    '  1. A real value: move it to configuration or to a file git ignores, and rotate it if it is a credential.'
    '  2. A false positive, one line: put gsg:sensitive-ok <reason> on that same line, the reason saying what the value is.'
    '     A marker works in this commit.'
    '  3. A false positive across files or repeated: add an entry to .sensitive-info-allow at the repository root (docs/llm-allow.md).'
    '     .sensitive-info-allow is read from the last commit, never from the commit being made:'
    '     commit the entry by itself first (git add <file> && git commit -m "<message>" <file>), then commit this change.'
    '  4. To turn the check off: git config --local gsg.llmScan false (this repository), git-secret-guard llm-scan disable (every repository).'
    'An automated agent asks its user before adding an exemption or using --no-verify.'
    "$LBO_BYPASS"
)

# ^ invariant lbo_lines fills LBO_LINES with the lines of $ERR
lbo_lines() { mapfile -t LBO_LINES <<<"$ERR"; }

test_a_finding_block_prints_pass_line_header_rows_count_guidance_and_bypass_in_order() {
    local value expected
    value="$(new_marker)"
    llm_hook_begin && claude_standin_scenario findings && llm_hook_base app.txt old && stage_file app.txt "endpoint $value" || return 1
    commit_cap findings
    assert_rc 1 "the LLM finding blocks"
    lbo_lines
    [[ ${LBO_LINES[0]} =~ $PASS_LINE_RE ]] || fail "line 1 is the pattern pass line: [${LBO_LINES[0]}]"
    assert_contains "${LBO_LINES[0]}" 'scanned 1 file, 1 added line (' "the pass line has the clean path's counts"
    assert_eq "${LBO_LINES[1]}" "$LBO_HEADER" "the header names the count and the CLI"
    assert_eq "${LBO_LINES[2]}" '  app.txt:1  host-name (T1592)  hard-coded; move it to configuration' "indented row: rule id, code, scope"
    assert_eq "${LBO_LINES[3]}" '    the name of a specific internal host, server, cluster or database instance' "the rule's catalogue summary under it"
    assert_eq "${LBO_LINES[4]}" '  0 exceptions accepted, 0 findings dropped by allow entries or scope' "indented count line"
    expected="$(printf '%s\n' "${LBO_GUIDANCE_LINES[@]}")"
    assert_eq "$(printf '%s\n' "${LBO_LINES[@]:5}")" "$expected" "What to do, the agent line, then the bypass line last"
    assert_eq "$(printf '%s\n' "$ERR" | grep -c '^To bypass')" 1 "the bypass line is printed once"
    assert_not_contains "$ERR" $'\e' "plain output has no escape byte"
    no_leak "$value"
}

test_terminal_mode_draws_icons_only_on_the_pass_line_and_the_llm_header() {
    local esc=$'\e' ok problem
    ok="${esc}[32m✓${esc}[0m " problem="${esc}[31m✗${esc}[0m "
    llm_hook_begin && claude_standin_scenario findings && stage_file app.txt 'endpoint sample' || return 1
    ui_force_terminal
    commit_cap terminal
    assert_rc 1 "the LLM finding blocks"
    lbo_lines
    assert_eq "${LBO_LINES[0]:0:${#ok}}" "$ok" "the pass line has the ok icon"
    assert_eq "${LBO_LINES[1]}" "$problem$LBO_HEADER" "the header has the PROBLEM icon"
    assert_not_contains "$(printf '%s\n' "${LBO_LINES[@]:2}")" "$esc" "rows, guidance and bypass stay plain"
}

# ^ invariant lbo_block_case NAME FIRST LAST commits; FIRST and LAST prefix the lines between the pass line and the bypass line
lbo_block_case() {
    commit_cap "$1"
    assert_rc 1 "$1 blocks"
    lbo_lines
    local n="${#LBO_LINES[@]}"
    [[ ${LBO_LINES[0]} =~ $PASS_LINE_RE ]] || fail "$1: line 1 is the pattern pass line: [${LBO_LINES[0]}]"
    [[ ${LBO_LINES[1]} == "$2"* ]] || fail "$1: the diagnostic follows the pass line: [${LBO_LINES[1]}]"
    [[ ${LBO_LINES[n - 2]} == "$3"* ]] || fail "$1: the diagnostic ends before the bypass line: [${LBO_LINES[n - 2]}]"
    assert_eq "${LBO_LINES[n - 1]}" "$LBO_BYPASS" "$1: the bypass line is last"
    assert_not_contains "$ERR" 'What to do:' "$1: no finding, no guidance"
    assert_not_contains "$ERR" 'from the LLM check (' "$1: no finding, no header"
}

test_the_pass_line_precedes_an_answer_that_breaks_its_contract() {
    local text answer="$SANDBOX/answer.json" line
    text="$(new_marker)"
    line='git-secret-guard: the LLM answer from claude broke its contract; commit blocked, retry or disable llm-scan'
    printf '{"findings":[],"exceptions":[],"note":"%s"}\n' "$text" >"$answer" &&
        llm_hook_begin && claude_standin_scenario answer "answer=$answer" && stage_file app.txt 'ordinary content' || return 1
    lbo_block_case invalid-answer "$line" "$line"
    no_leak "$text"
}

test_the_pass_line_precedes_a_failure_inside_the_hook() {
    local prompt line
    line='git-secret-guard: the LLM check failed inside git-secret-guard (shipped LLM assets); commit blocked, run git-secret-guard doctor'
    llm_hook_begin && claude_standin_scenario clean && stage_file app.txt hello || return 1
    prompt="$SHARE/lib/scan/llm-prompt.md"
    cp -- "$prompt" "$SANDBOX/prompt.saved" && printf '\n' >>"$prompt" || return 1
    lbo_block_case hook-error "$line" "$line"
    mv -f -- "$SANDBOX/prompt.saved" "$prompt" || fail "the shipped prompt was not restored"
}

test_the_pass_line_precedes_the_errors_of_a_bad_head_allow_file() {
    llm_hook_begin && claude_standin_scenario clean && llm_hook_base .sensitive-info-allow 'bad-entry' && stage_file app.txt added || return 1
    lbo_block_case allow-invalid 'git-secret-guard: .sensitive-info-allow line 1:' \
        'git-secret-guard: .sensitive-info-allow at HEAD is invalid (see above); the LLM check did not run; commit blocked'
}

test_a_retired_rule_in_the_head_allow_file_neither_blocks_nor_allows() {
    llm_hook_begin && claude_standin_scenario findings &&
        llm_hook_base .sensitive-info-allow '[allow]' 'conduct-unprofessional app.txt sample # old' \
            'conduct-unprofessional ** * # old' 'conduct-unprofessional app.txt ~old tone rule # old' &&
        stage_file app.txt 'endpoint sample' || return 1
    commit_cap retired
    assert_rc 1 "the finding of another rule still blocks"
    lbo_lines
    assert_eq "${LBO_LINES[1]}" "$LBO_HEADER" "the finding block, not an allow-file error"
    assert_eq "${LBO_LINES[2]}" '  app.txt:1  host-name (T1592)  hard-coded; move it to configuration' "the finding is reported"
    assert_eq "${LBO_LINES[4]}" '  0 exceptions accepted, 0 findings dropped by allow entries or scope' "no retired entry dropped it"
    assert_not_contains "$ERR" '.sensitive-info-allow line' "no line of the allow file is refused"
}

test_a_clean_or_unavailable_llm_check_keeps_its_lines() {
    llm_hook_begin && claude_standin_scenario clean && stage_file app.txt 'ordinary content' || return 1
    commit_cap clean
    assert_rc 0 clean
    assert_pass_line_only "$ERR" "a clean commit prints one line"
    claude_standin_scenario not-logged-in && stage_file app.txt 'other content' || return 1
    commit_cap unavailable
    assert_rc 0 "an unavailable check passes"
    lbo_lines
    assert_eq "${#LBO_LINES[@]}" 2 "the pass line and one warning"
    [[ ${LBO_LINES[0]} =~ $PASS_LINE_RE ]] || fail "line 1 is the pattern pass line: [${LBO_LINES[0]}]"
    assert_contains "${LBO_LINES[1]}" 'git-secret-guard: WARNING: LLM check skipped (claude: not logged in)' "the warning follows"
}

run_file_tests
