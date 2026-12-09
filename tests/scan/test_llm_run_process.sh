#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/claude_standin.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/claude_standin.sh"
# shellcheck source=tests/scan/llm_run_helpers.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/llm_run_helpers.sh"

# ^ why the deadline armed after the start record, not counted from dispatch; Windows parallel load stopped the job in its first second (F-N1)
test_a_hang_past_the_deadline_is_unavailable_timeout_and_leaves_no_process() {
    local mode marker stop launcher
    for mode in hang retry-429; do
        marker='secret=ANTHROPIC_AUTH_TOKEN'
        if [ "$mode" = retry-429 ]; then marker='wait=start'; fi
        claude_standin_install && claude_standin_scenario "$mode" && lr_prepare || return 1
        lr_run_armed "$marker" "$LR_SHORT_DEADLINE_S"
        assert_rc 0 "$mode: exit status"
        assert_eq "${OUT%%$'\n'*}" "unavailable timeout" "$mode"
        stop="${OUT##*$'\n'stop }"
        [[ $stop =~ ^[0-9]+$ ]] && [ "$stop" -le "$LR_KILL_BOUND_S" ] || fail "$mode: the deadline kill took [$stop] s"
        lr_standin_pid || { fail "$mode: the stand-in never started"; continue; }
        lr_gone "$LR_SELF" "$mode stand-in"
        launcher="$(head -n 1 -- "$LR_REG")"
        [[ $launcher =~ ^[0-9]+$ ]] || { fail "$mode: no launcher pid in the registry"; continue; }
        lr_gone "$launcher" "$mode launcher"
        if [ -n "$TEST_SETSID" ] && kill -0 -- "-$launcher" 2>/dev/null; then fail "$mode: its process group is still alive"; fi
        assert_no_file "$LR_JOB/answer.json" "$mode wrote no answer"
    done
}

test_a_wrapper_that_exits_early_leaves_no_child_behind() {
    local dir="$SANDBOX/wrapbin" child start
    lr_prepare && mkdir -p -- "$dir" && chmod 755 -- "$dir" || return 1
    printf '%s\n' "$LR_ENV_HEAD"',"is_error":false,"result":"{}","structured_output":'"$LR_ANSWER_EMPTY"'}' >"$SANDBOX/wrap-env.json" || return 1
    {
        printf '#!%s\n' "$TEST_RECORDED_BASH"
        printf 'sleep %s </dev/null >/dev/null 2>&1 &\n' "$LR_CHILD_SLEEP_S"
        printf 'printf "%%s\\n" "$!" >%q\n' "$SANDBOX/wrap-child"
        printf 'cat %q\n' "$SANDBOX/wrap-env.json"
    } >"$dir/claude" && chmod 755 -- "$dir/claude" || return 1
    start=$SECONDS
    lr_run_bin "$dir/claude"
    lr_expect valid "the wrapper's envelope"
    [ $((SECONDS - start)) -le "$LR_KILL_BOUND_S" ] || fail "the runner waited $((SECONDS - start)) s for the wrapper's child"
    child="$(<"$SANDBOX/wrap-child")" || return 1
    lr_gone "$child" "the wrapper's child"
}

test_a_deadline_already_passed_starts_nothing() {
    claude_standin_install && claude_standin_scenario clean && lr_prepare || return 1
    lr_run_bin "$CLAUDE_STANDIN_BIN" 0
    lr_expect "unavailable timeout" "deadline now"
    compgen -G "$CLAUDE_STANDIN_LOG/*.log" >/dev/null && fail "the CLI started after the deadline"
    return 0
}

test_a_deadline_passed_at_dispatch_starts_nothing() {
    claude_standin_install && claude_standin_scenario clean && lr_prepare || return 1
    lr_lib - - llm_run_start claude "$CLAUDE_STANDIN_BIN" "$LR_WORK/block.1" "$SHARE/lib/scan/llm-prompt.md" \
        "$SHARE/lib/scan/llm-schema.json" "$LR_JOB" "$LR_REG" 0
    assert_rc 3 "llm_run_start past the deadline"
    assert_no_file "$LR_JOB" "no job dir made past the deadline"
    compgen -G "$CLAUDE_STANDIN_LOG/*.log" >/dev/null && fail "the CLI started past the deadline"
    return 0
}

test_a_failing_poll_sleep_stops_the_job_as_unavailable_local() {
    local start
    claude_standin_install && claude_standin_scenario hang && lr_prepare || return 1
    set_env LR_TICK_OVERRIDE=not-a-number
    start=$SECONDS
    lr_run_bin "$CLAUDE_STANDIN_BIN"
    lr_expect "unavailable local" "a poll sleep that fails"
    [ $((SECONDS - start)) -le "$LR_KILL_BOUND_S" ] || fail "a failing sleep kept the runner $((SECONDS - start)) s"
    lr_standin_pid || return 0
    lr_gone "$LR_SELF" "the stand-in after a failing sleep"
}

LR_PASSED_NAMES="ANTHROPIC_API_KEY CLAUDE_CODE_DISABLE_AUTO_MEMORY CLAUDE_CODE_MAX_RETRIES CLAUDE_CODE_OAUTH_TOKEN CLAUDE_CONFIG_DIR HOME HTTPS_PROXY"
LR_PASSED_NAMES="$LR_PASSED_NAMES NODE_EXTRA_CA_CERTS PATH TMPDIR USER no_proxy"
LR_REMOVED_NAMES="GIT_DIR GIT_INDEX_FILE ANTHROPIC_BASE_URL ANTHROPIC_AUTH_TOKEN CLAUDE_CODE_USE_BEDROCK LC_ALL PYTHONUSERBASE GIT_CONFIG_GLOBAL STUB_JQ"

# ^ security pass-through values are fresh markers; neither the runner's output nor any job file may hold one
test_the_cli_gets_the_adapter_argv_and_only_allow_listed_variables() {
    local m1 m2 log f expected names name prev=""
    local -a want=()
    m1="$(new_marker)" m2="$(new_marker)"
    set_env CLAUDE_CODE_OAUTH_TOKEN="$m1" ANTHROPIC_API_KEY="$m2" USER=tester HTTPS_PROXY=http://127.0.0.1:9 no_proxy=localhost \
        NODE_EXTRA_CA_CERTS=/nonexistent CLAUDE_CONFIG_DIR="$SANDBOX/home/.claude" GIT_DIR=/nonexistent GIT_INDEX_FILE=/nonexistent \
        ANTHROPIC_BASE_URL=http://127.0.0.1:9 ANTHROPIC_AUTH_TOKEN=x CLAUDE_CODE_USE_BEDROCK=1
    lr_chunk clean || return 1
    lr_expect valid "clean"
    no_leak "$m1"
    no_leak "$m2"
    for f in "$LR_WORK"/* "$LR_JOB"/*; do
        if [ -f "$f" ] && grep -q -e "$m1" -e "$m2" -- "$f"; then fail "a pass-through value is in ${f##*/} (not printed)"; fi
    done
    log="$(claude_standin_one_log log)" || { fail "not exactly one log"; return 1; }
    claude_standin_flags "$SHARE/lib/scan/llm-schema.json" || return 1
    for f in "${CLAUDE_STANDIN_ARGV[@]}"; do
        if [ "$prev" = --system-prompt-file ]; then
            f="$SHARE/lib/scan/llm-prompt.md"
            if [ "$TEST_IS_WINDOWS" -eq 1 ]; then f="$(cygpath -m "$f")"; fi
        fi
        want+=("$f") prev="$f"
    done
    expected="argc=${#want[@]}"
    for f in "${want[@]}"; do expected="$expected"$'\n'"argv=${f//\\/\\\\}"; done
    assert_eq "$(grep -e '^argc=' -e '^argv=' -- "$log")" "$expected" "argv exactly as the adapter builds it"
    names=" $(sed -n 's/^env=//p' -- "$log" | LC_ALL=C sort | tr '\n' ' ')"
    for name in $LR_PASSED_NAMES; do assert_contains "$names" " $name " "variable $name reaches the CLI"; done
    for name in $LR_REMOVED_NAMES; do assert_not_contains "$names" " $name " "variable $name is removed"; done
    assert_contains "$(<"$log")" "secret=CLAUDE_CODE_OAUTH_TOKEN set" "the token is passed"
    assert_contains "$(<"$log")" "secret=ANTHROPIC_AUTH_TOKEN unset" "an auth-token override is removed"
}

# ^ security BASH_ENV, SHELLOPTS and BASH_XTRACEFD turn xtrace on in every bash inheriting them => a value expanded there lands in the trace file
test_no_pass_through_value_reaches_an_xtrace_file() {
    local m f trace="$SANDBOX/xtrace.log"
    m="$(new_marker)"
    printf 'exec 9>>%q\nexport BASH_XTRACEFD=9\nset -x\nexport SHELLOPTS\n' "$trace" >"$SANDBOX/trace-env.sh" || return 1
    set_env BASH_ENV="$SANDBOX/trace-env.sh" CLAUDE_CODE_OAUTH_TOKEN="$m"
    lr_chunk clean || return 1
    lr_expect valid "clean, traced"
    [ -s "$trace" ] || fail "the trace file is empty: tracing never ran, the test proves nothing"
    if grep -q -e "$m" -- "$trace"; then fail "the pass-through value is in the xtrace file (not printed)"; fi
    no_leak "$m"
    for f in "$LR_WORK"/* "$LR_JOB"/*; do
        if [ -f "$f" ] && grep -q -e "$m" -- "$f"; then fail "the pass-through value is in ${f##*/} (not printed)"; fi
    done
}

LR_PRINTER_NAMES="CLAUDE_CODE_DISABLE_AUTO_MEMORY CLAUDE_CODE_MAX_RETRIES HOME PATH TMPDIR USER"
LR_PRINTER_CHECKS=$'auto-memory=1\nmax-retries=0\npath=cli-dir-first\ntmpdir=job'
# shellcheck disable=SC2016 # the printer's own expansions, written into its script
LR_PRINTER_CHECK_LINES='[ "${CLAUDE_CODE_DISABLE_AUTO_MEMORY-}" = 1 ] && echo auto-memory=1
[ "${CLAUDE_CODE_MAX_RETRIES-}" = 0 ] && echo max-retries=0
[ "${PATH%%:*}" -ef "${0%/*}" ] && echo path=cli-dir-first
[ "${TMPDIR-}" -ef ../tmp ] && echo tmpdir=job'

# ^ security bash drops names it cannot hold from its variables, never from a child's environment => only awk's ENVIRON sees them
# ^ security the printer writes names and fixed check words alone, never a value
test_the_cli_environment_starts_empty_whatever_the_parent_holds() {
    local dir="$SANDBOX/envbin" names name
    lr_prepare && mkdir -p -- "$dir" && chmod 755 -- "$dir" || return 1
    printf '%s\n' "$LR_ENV_HEAD"',"is_error":false,"result":"{}","structured_output":'"$LR_ANSWER_EMPTY"'}' >"$SANDBOX/printer-env.json" || return 1
    {
        printf '#!%s\n' "$TEST_RECORDED_BASH"
        printf 'awk %q | LC_ALL=C sort >%q\n' 'BEGIN { for (k in ENVIRON) print k }' "$SANDBOX/printer-names"
        printf '{\n%s\n} >%q\n' "$LR_PRINTER_CHECK_LINES" "$SANDBOX/printer-checks"
        printf 'cat %q\n' "$SANDBOX/printer-env.json"
    } >"$dir/claude" && chmod 755 -- "$dir/claude" || return 1
    set_env USER=tester 'EXTRA.NAME=x' 'GIT_BAD-NAME=y' 'BASH_FUNC_lr_probe%%=() {  true; }' GIT_DIR=/nonexistent
    lr_run_bin "$dir/claude"
    lr_expect valid "the printer's envelope"
    names=" $(tr '\n' ' ' <"$SANDBOX/printer-names")"
    for name in EXTRA.NAME GIT_BAD-NAME 'BASH_FUNC_lr_probe%%' GIT_DIR LC_ALL STUB_JQ; do
        assert_not_contains "$names" " $name " "inherited $name stays out"
    done
    # ^ external the printer is a bash plus awk => PWD, SHLVL, OLDPWD, _ and gawk's AWKPATH, AWKLIBPATH are its own; MSYS adds Windows names
    if [ "$TEST_IS_WINDOWS" -ne 1 ]; then
        for name in PWD SHLVL OLDPWD _ AWKPATH AWKLIBPATH; do names="${names/ $name / }"; done
        assert_eq "$names" " $LR_PRINTER_NAMES " "exactly the allow-listed names"
    fi
    assert_eq "$(<"$SANDBOX/printer-checks")" "$LR_PRINTER_CHECKS" "the forced values"
}

test_the_cli_runs_in_an_empty_private_cwd_and_nothing_is_written_outside_the_work_dir() {
    local before log cwd
    claude_standin_install && claude_standin_scenario findings && lr_prepare || return 1
    before="$(lr_tree)"
    lr_run_bin "$CLAUDE_STANDIN_BIN"
    lr_expect valid "findings"
    assert_eq "$(lr_tree)" "$before" "the tree outside the work dir"
    log="$(claude_standin_one_log log)" || return 1
    cwd="$(cd -- "$LR_JOB/cwd" && pwd -P)" || return 1
    assert_contains "$(<"$log")" "cwd=$cwd" "the CLI ran in the job's cwd"
    assert_eq "$(ls -A -- "$LR_JOB/cwd")" "" "the cwd stays empty"
    [ -d "$LR_JOB/tmp" ] || fail "no private TMPDIR in the job"
    cmp -s "$LR_WORK/block.1" "$(claude_standin_one_log stdin)" || fail "stdin is not the block file"
}

test_the_launcher_records_its_pid_before_it_starts_the_cli() {
    lr_chunk clean || return 1
    lr_expect valid "clean"
    [[ $(<"$LR_REG") =~ ^[0-9]+$ ]] || fail "the registry holds no single launcher pid"
    claude_standin_scenario clean && lr_prepare || return 1
    mkdir -- "$LR_REG" || return 1
    lr_run_bin "$CLAUDE_STANDIN_BIN"
    lr_expect "unavailable local" "an unwritable registry"
    compgen -G "$CLAUDE_STANDIN_LOG/*.log" >/dev/null && fail "the CLI started without a registered launcher"
    return 0
}

run_file_tests
