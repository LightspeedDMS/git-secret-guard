#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"

# ^ coupled tests/support/lib.sh:detail_text, the one cut every failure message of an assertion goes through
# ^ why 2100, not a tighter cap; the default head (300) and tail (1500) plus the marker and the label of the message stay under it
MAX_MESSAGE_CHARS=2100

# ^ invariant failure_of CMD... runs the assertion in a subshell with its own SANDBOX and prints what fail wrote; the test's own .fails stays empty
failure_of() {
    (
        : "${SANDBOX:?}"
        SANDBOX="$SANDBOX/assert-probe"
        rm -rf -- "${SANDBOX:?}" && mkdir -p -- "$SANDBOX" || exit 1
        "$@" || true
        cat -- "$SANDBOX/.fails"
    )
}

test_assert_rc_shows_a_short_stderr_whole() {
    local msg
    RC=3 ERR="one notice line
the real error"
    msg="$(failure_of assert_rc 0 "install")"
    assert_contains "$msg" "install: expected exit 0 got 3" "the label and codes"
    assert_contains "$msg" "$ERR" "the whole stderr"
    assert_not_contains "$msg" "chars cut" "nothing is cut"
}

test_assert_rc_keeps_the_head_and_the_tail_of_a_long_stderr() {
    local msg filler
    printf -v filler '%*s' 5000 ''
    RC=1 ERR="HEADMARK ${filler// /x} TAILMARK"
    msg="$(failure_of assert_rc 0 "install")"
    assert_contains "$msg" "HEADMARK" "the head"
    assert_contains "$msg" "TAILMARK" "the tail, where the real error is"
    [[ $msg =~ \[\.\.\.\ [0-9]+\ chars\ cut\ \.\.\.\] ]] || fail "no cut marker with its size in [${msg:0:200}]"
    [ "${#msg}" -lt "$MAX_MESSAGE_CHARS" ] || fail "the message is not bounded: ${#msg} chars"
}

test_the_knobs_set_the_head_and_the_tail() {
    local msg head=10 tail=5
    RC=1 ERR="AAAAAAAAAAbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbZZZZZ"
    msg="$(GSG_TEST_DETAIL=$head GSG_TEST_DETAIL_TAIL=$tail failure_of assert_rc 0 x)"
    assert_contains "$msg" "${ERR:0:head}[... $((${#ERR} - head - tail)) chars cut ...]${ERR: -tail}" "head 10, tail 5"
}

test_assert_empty_uses_the_same_cut() {
    local msg filler
    printf -v filler '%*s' 3000 ''
    msg="$(failure_of assert_empty "HEADMARK${filler// /y}TAILMARK" "out")"
    assert_contains "$msg" "HEADMARK" "the head"
    assert_contains "$msg" "TAILMARK" "the tail"
}

test_assert_path_only_pass_line_checks_the_whole_line_and_both_counts() {
    local good='git-secret-guard: scanned 1 file, 0 added lines (trufflehog 1.2.3, betterleaks 4.5.6): no findings, 0s' wrong msg
    assert_path_only_pass_line "$good" "path-only success" || return 1
    for wrong in "${good/1 file/2 files}" "${good/0 added lines/1 added line}" "$good"$'\nextra output'; do
        msg="$(failure_of assert_path_only_pass_line "$wrong" "path-only failure")" || return 1
        assert_contains "$msg" "path-only failure: expected exactly the path-only pass line" "the strict assertion rejects the input"
    done
}

leak_rc() { local rc=0; no_leak "$1" || rc=$?; printf 'rc=%s\n' "$rc"; }

# ^ security the runner prints .fails => a leak message holding the value would publish it in CI logs
# ^ invariant failure_of fails when no .fails was written => the clean case proves fail never ran
test_no_leak_fails_with_fixed_lines_and_never_the_value() {
    local value got
    local -r out_line="stdout leak: the forbidden value is in stdout (not printed)"
    local -r err_line="stderr leak: the forbidden value is in stderr (not printed)"
    value="LEAKPROBE$RANDOM$RANDOM"
    OUT="clean" ERR="clean"
    if got="$(failure_of leak_rc "$value" 2>/dev/null)"; then fail "a clean capture wrote a failure file"; return 1; fi
    assert_eq "$got" "rc=0" "a clean capture returns 0 and never calls fail" || return 1
    OUT="a $value b" ERR="clean"
    got="$(failure_of leak_rc "$value")" || return 1
    assert_eq "$got" "rc=1"$'\n'"$out_line" "a stdout leak: rc 1 and the fixed line only" || return 1
    OUT="clean" ERR="c $value d"
    got="$(failure_of leak_rc "$value")" || return 1
    assert_eq "$got" "rc=1"$'\n'"$err_line" "a stderr leak alone still returns 1" || return 1
    OUT="a $value b" ERR="c $value d"
    got="$(failure_of leak_rc "$value")" || return 1
    assert_eq "$got" "rc=1"$'\n'"$out_line"$'\n'"$err_line" "both streams: both fixed lines" || return 1
    OUT="" ERR=""
}

run_file_tests
