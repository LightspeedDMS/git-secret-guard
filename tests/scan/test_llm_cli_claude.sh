#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/claude_standin.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/claude_standin.sh"
# shellcheck source=tests/scan/llm_run_helpers.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/llm_run_helpers.sh"

test_the_version_gate_admits_2_1_336_and_later_only() {
    local v
    claude_standin_install && lr_prepare || return 1
    for v in 2.1.336 2.1.339 2.2.0 2.10.1 3.0.0 10.0.0; do
        claude_standin_scenario clean "version=$v" || return 1
        lr_version "$CLAUDE_STANDIN_BIN"
        assert_rc 0 "version $v admitted"
        assert_empty "$OUT" "version $v prints nothing"
    done
    for v in 2.1.335 2.0.999 1.9.400 0.0.1; do
        claude_standin_scenario clean "version=$v" || return 1
        lr_version "$CLAUDE_STANDIN_BIN"
        assert_rc 1 "version $v refused"
        assert_eq "$OUT" "version $v not supported" "version $v reason"
    done
    for v in 2.1 2.1.336-beta x.y.z; do
        claude_standin_scenario clean "version=$v" || return 1
        lr_version "$CLAUDE_STANDIN_BIN"
        assert_rc 1 "version $v refused"
        assert_eq "$OUT" "version unknown not supported" "version $v reason"
    done
}

# ^ invariant the probe is bounded as a whole tree => a wrapper's child holding stdout neither extends the wait nor outlives it
test_the_version_gate_refuses_a_broken_or_hanging_install() {
    local dir="$SANDBOX/hangbin" start child
    claude_standin_install && claude_standin_scenario broken-install && lr_prepare || return 1
    lr_version "$CLAUDE_STANDIN_BIN"
    assert_rc 1 "a broken install"
    assert_eq "$OUT" "version unknown not supported" "the broken install's reason"
    mkdir -p -- "$dir" && chmod 755 -- "$dir" || return 1
    printf '#!%s\nexec sleep %s\n' "$TEST_RECORDED_BASH" "$LR_CHILD_SLEEP_S" >"$dir/claude" && chmod 755 -- "$dir/claude" || return 1
    start=$SECONDS
    lr_version "$dir/claude" "$LR_VERSION_LIMIT_S"
    assert_rc 1 "a hanging --version"
    assert_eq "$OUT" "version unknown not supported" "the hanging install's reason"
    [ $((SECONDS - start)) -le "$LR_VERSION_BOUND_S" ] || fail "the version gate waited $((SECONDS - start)) s"
    {
        printf '#!%s\n' "$TEST_RECORDED_BASH"
        printf 'sleep %s &\n' "$LR_CHILD_SLEEP_S"
        printf 'printf "%%s\\n" "$!" >%q\n' "$SANDBOX/version-child"
        printf 'wait\n'
    } >"$dir/claude" || return 1
    start=$SECONDS
    lr_version "$dir/claude" "$LR_VERSION_LIMIT_S"
    assert_rc 1 "a waiting wrapper"
    assert_eq "$OUT" "version unknown not supported" "the waiting wrapper's reason"
    [ $((SECONDS - start)) -le "$LR_VERSION_BOUND_S" ] || fail "a child holding stdout kept the gate waiting $((SECONDS - start)) s"
    child="$(<"$SANDBOX/version-child")" || return 1
    lr_gone "$child" "the wrapper's child holding stdout"
}

# ^ external reduced T0 credit-balance envelope with only the fields C7 uses
test_the_observed_credit_balance_envelope_maps_to_quota() {
    local envelope="$SANDBOX/credit-envelope" status is_error expected
    while read -r status is_error expected; do
        printf '{"type":"result","is_error":%s,"api_error_status":%s,"api_error_type":"invalid_request_error","terminal_reason":"api_error"}\n' \
            "$is_error" "$status" >"$envelope" || return 1
        lr_lib - - llm_cli_claude_classify "$envelope" "$SANDBOX/unused-stderr" 0
        lr_expect "unavailable $expected" "HTTP $status with is_error=$is_error"
    done <<'CASES'
400 true quota
400 false broken
429 true rate-limit
CASES
}

test_a_classify_line_outside_the_vocabulary_is_a_hook_error() {
    local bad
    claude_standin_install && claude_standin_scenario clean || return 1
    for bad in "" "valid extra" "unavailable timeout" "unavailable quota soon" "unavailable local" "VALID" $'valid\nvalid' "unavailable cooling" \
        $'valid\n' $'\nvalid'; do
        lr_prepare || return 1
        lr_run_bin "$CLAUDE_STANDIN_BIN" "$LR_DEADLINE_S" "$bad"
        lr_expect hook-error "classify printed [$bad]"
    done
    lr_prepare || return 1
    lr_run_bin "$CLAUDE_STANDIN_BIN" "$LR_DEADLINE_S" "unavailable quota 1767225600"
    lr_expect "unavailable quota 1767225600" "a reset epoch passes through"
}

test_an_unregistered_adapter_is_refused_and_starts_nothing() {
    claude_standin_install && claude_standin_scenario clean && lr_prepare || return 1
    lr_lib - - lr_rel "$LR_DEADLINE_S" codex "$CLAUDE_STANDIN_BIN" "$LR_WORK/block.1" "$SHARE/lib/scan/llm-prompt.md" \
        "$SHARE/lib/scan/llm-schema.json" "$LR_JOB" "$LR_REG"
    lr_expect hook-error "an unregistered adapter"
    compgen -G "$CLAUDE_STANDIN_LOG/*.log" >/dev/null && fail "an unregistered adapter started a CLI"
    return 0
}

run_file_tests
