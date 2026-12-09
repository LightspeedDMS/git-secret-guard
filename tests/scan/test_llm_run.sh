#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/claude_standin.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/claude_standin.sh"
# shellcheck source=tests/scan/llm_run_helpers.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/llm_run_helpers.sh"

test_a_clean_or_findings_answer_is_valid_and_its_answer_object_is_extracted() {
    lr_chunk clean || return 1
    lr_expect valid "clean"
    assert_eq "$("$TEST_JQ" -c . "$LR_JOB/answer.json")" "$LR_ANSWER_EMPTY" "the clean answer object"
    lr_chunk findings || return 1
    lr_expect valid "findings"
    assert_eq "$("$TEST_JQ" -c . "$LR_JOB/answer.json")" \
        '{"findings":[{"file":"app/config.py","line":2,"rule":"host-name","value":"\"db1.corp.example\""}],"exceptions":[]}' "the findings answer"
}

test_a_refused_login_is_unavailable_login_whatever_the_exit_status() {
    local mode
    for mode in not-logged-in expired-login; do
        lr_chunk "$mode" || return 1
        lr_expect "unavailable login" "$mode"
        assert_no_file "$LR_JOB/answer.json" "$mode wrote no answer"
    done
    lr_raw nologin0 0 "$LR_ENV_HEAD"',"is_error":true,"api_error_status":null,"api_error":"no_credential","result":"x"}' || return 1
    lr_expect "unavailable login" "no_credential with exit 0"
}

# ^ external T0 saw no engine-written field telling a usage limit from a rate limit, and no reset time in any envelope
test_a_429_is_unavailable_rate_limit_with_any_exit_status_and_never_a_reset_read_from_text() {
    local mode
    for mode in usage-limit usage-limit-exit0; do
        lr_chunk "$mode" || return 1
        lr_expect "unavailable rate-limit" "$mode"
    done
    lr_raw reset 1 "$LR_ENV_HEAD"',"is_error":true,"api_error_status":429,"api_error_type":"rate_limit_error","resetsAt":1767225600,"result":"resets at 1767225600"}' ||
        return 1
    lr_expect "unavailable rate-limit" "a 429 with reset-looking text and an unknown field"
}

test_an_overloaded_or_5xx_provider_is_unavailable_provider_down() {
    lr_chunk provider-down delay=0 || return 1
    lr_expect "unavailable provider-down" "529 overloaded"
    lr_raw s503 1 "$LR_ENV_HEAD"',"is_error":true,"api_error_status":503,"api_error_type":"api_error","result":"x"}' || return 1
    lr_expect "unavailable provider-down" "503"
}

# ^ invariant an engine error naming no status and no known cause = network (#132 T15); a cause we do not know stays broken
test_a_connection_failure_is_unavailable_network_and_other_statusless_errors_stay_broken() {
    local head='{"type":"result","subtype":"success","terminal_reason":"api_error","is_error":true,"api_error_status":null'
    lr_chunk connection-failed || return 1
    lr_expect "unavailable network" "connection_failed"
    lr_raw nocause 1 "$head"',"result":"x"}' || return 1
    lr_expect "unavailable network" "no status and no cause"
    lr_raw othercause 1 "$head"',"api_error":"something_else","result":"x"}' || return 1
    lr_expect "unavailable broken" "an api_error we do not know"
    lr_raw othertype 1 "$head"',"api_error_type":"invalid_request_error","result":"x"}' || return 1
    lr_expect "unavailable broken" "an error type without a status"
    lr_raw aborted 1 '{"type":"result","subtype":"success","terminal_reason":"aborted_streaming","is_error":true,"api_error_status":null,"result":"x"}' ||
        return 1
    lr_expect "unavailable broken" "an engine error that is no API error"
}

# ^ invariant maintainer decision (#132) no answer object fails open => answerless envelopes and engine errors not of network = unavailable broken
test_engine_errors_and_answerless_envelopes_are_unavailable_broken() {
    local mode subtype
    for mode in bad-model error-exit broken-install is-error off-schema; do
        lr_chunk "$mode" || return 1
        lr_expect "unavailable broken" "$mode"
    done
    for subtype in error_max_structured_output_retries error_max_turns error_during_execution; do
        lr_raw "$subtype" 0 '{"type":"result","subtype":"'"$subtype"'","is_error":true,"result":"x"}' || return 1
        lr_expect "unavailable broken" "$subtype"
    done
    lr_raw refusal 0 "$LR_ENV_HEAD"',"stop_reason":"refusal","is_error":false,"result":"I cannot help with that."}' || return 1
    lr_expect "unavailable broken" "a refusal without an answer"
    lr_raw usagetext 0 "$LR_ENV_HEAD"',"is_error":false,"result":"You have hit your usage limit. Credit balance is too low. 429"}' || return 1
    lr_expect "unavailable broken" "usage-limit words written by the model, never a cause"
    lr_raw answer_rc 130 "$LR_ENV_HEAD"',"is_error":false,"result":"{}","structured_output":'"$LR_ANSWER_EMPTY"'}' || return 1
    lr_expect "unavailable broken" "an answer with exit 130"
    lr_raw answer_null 0 "$LR_ENV_HEAD"',"is_error":false,"result":"{}","structured_output":null}' || return 1
    lr_expect "unavailable broken" "structured_output null"
}

test_output_that_is_not_one_envelope_is_unavailable_broken() {
    local i
    local -a cases=(empty "" truncated "$LR_ENV_HEAD"',"is_error":false,"structured_output":{"findings":[' prose 'Here is my answer.'
        two "$LR_ENV_HEAD"',"is_error":false,"structured_output":'"$LR_ANSWER_EMPTY"'} {"type":"result"}' array '[1,2]'
        object "$LR_ANSWER_EMPTY" notype '{"is_error":false,"structured_output":'"$LR_ANSWER_EMPTY"'}')
    for ((i = 0; i < ${#cases[@]}; i += 2)); do
        lr_raw "${cases[i]}" 0 "${cases[i + 1]}" || return 1
        lr_expect "unavailable broken" "${cases[i]}"
    done
}

# ^ invariant duplicates are found on the raw bytes within one object; the same name in different objects is no duplicate
test_a_duplicate_key_in_the_envelope_or_the_answer_is_invalid_answer() {
    local mode bs="\\"
    for mode in duplicate-envelope duplicate-answer; do
        lr_chunk "$mode" || return 1
        lr_expect invalid-answer "$mode"
        assert_no_file "$LR_JOB/answer.json" "$mode wrote no answer"
    done
    printf '%s' '{"findings":[],"f'"$bs"'u0069ndings":[],"exceptions":[]}' >"$SANDBOX/escaped.json" || return 1
    lr_chunk answer "answer=$SANDBOX/escaped.json" || return 1
    lr_expect invalid-answer "a duplicate spelled with an escape"
    printf '%s' '{"findings":[{"file":"a","line":1,"rule":"host-name","value":"x"},{"file":"b","line":2,"rule":"host-name","value":"y"}],"exceptions":[]}' \
        >"$SANDBOX/two.json" || return 1
    lr_chunk answer "answer=$SANDBOX/two.json" || return 1
    lr_expect valid "the same keys in two array items"
}

test_the_duplicate_key_scan_handles_nesting_and_empty_containers() {
    local i
    local -a cases=('{"a":{"b":1},"c":{"b":2}}' 1 '[{"a":1},{"a":2}]' 1 '{"a":[{"x":1}],"a":[]}' 0 '{"a":{},"a":{}}' 0
        '{"a":{"b":1,"b":1}}' 0 '{"a":1,"b":{"a":1}}' 1 '{"a":[1,{"a":2}],"b":{"c":{"a":3}}}' 1 '{"a":1,"b":2,"a":3}' 0)
    for ((i = 0; i < ${#cases[@]}; i += 2)); do
        printf '%s' "${cases[i]}" >"$SANDBOX/dup.json" || return 1
        lr_lib - - llm_run_duplicate_keys "$SANDBOX/dup.json"
        assert_eq "$RC" "${cases[i + 1]}" "duplicate scan of ${cases[i]} (0 = duplicate, 1 = none)"
    done
}

# ^ invariant the published order; above 1 MiB with an answer object = invalid-answer, without one = unavailable with the envelope's cause
test_output_above_1_mib_is_invalid_answer_only_when_an_answer_object_exists() {
    local pad
    lr_chunk oversize || return 1
    lr_expect invalid-answer "oversize with an answer"
    pad="$(head -c "$LR_ABOVE_CAP_BYTES" /dev/zero | tr '\0' x)" || return 1
    lr_raw big_noanswer 0 "$LR_ENV_HEAD"',"is_error":false,"result":"'"$pad"'"}' || return 1
    lr_expect "unavailable broken" "oversize without an answer"
    lr_raw big_error 1 "$LR_ENV_HEAD"',"is_error":true,"api_error_status":500,"result":"'"$pad"'"}' || return 1
    lr_expect "unavailable provider-down" "oversize with an availability signal"
}

# ^ invariant a capture sink failing (write error, file-size limit, disk full) makes the output untrusted => hook-error, never an answer
test_a_failed_capture_write_is_a_hook_error_and_publishes_no_answer() {
    local dir="$SANDBOX/failhead" real entry path=""
    real="$(standin_real_path head)" || return 1
    for entry in "${GSG_ENV[@]}"; do
        if [[ $entry == PATH=* ]]; then path="${entry#PATH=}"; fi
    done
    [ -n "$path" ] && mkdir -p -- "$dir" || return 1
    printf '#!%s\n%q "$@"\nexit 1\n' "$TEST_RECORDED_BASH" "$real" >"$dir/head" && chmod 755 -- "$dir/head" || return 1
    set_env PATH="$dir:$path"
    lr_chunk clean || return 1
    lr_expect hook-error "a capture sink exiting 1 after copying everything"
    assert_no_file "$LR_JOB/answer.json" "no answer from an untrusted capture"
    [ -e "$LR_JOB/capture-failed" ] || fail "no capture-failed marker in the job"
}

# ^ invariant capture stops at the storage cap on both streams => a runaway CLI fills neither the disk nor jq's memory; at the cap = unavailable broken
test_output_reaching_the_storage_cap_is_unavailable_broken_and_the_capture_stays_at_the_cap() {
    local dir="$SANDBOX/yesbin" size
    lr_prepare && mkdir -p -- "$dir" && chmod 755 -- "$dir" || return 1
    printf '#!%s\nyes stderr-runaway >&2 &\nexec yes stdout-runaway\n' "$TEST_RECORDED_BASH" >"$dir/claude" && chmod 755 -- "$dir/claude" || return 1
    lr_run_bin "$dir/claude"
    lr_expect "unavailable broken" "a runaway producer"
    size="$(wc -c <"$LR_JOB/out")" || return 1
    assert_eq "${size//[[:space:]]/}" "$LR_STORE_CAP_BYTES" "stdout captured up to the cap, no further"
    size="$(wc -c <"$LR_JOB/err")" || return 1
    assert_eq "${size//[[:space:]]/}" "$LR_STORE_CAP_BYTES" "stderr captured up to the cap, no further"
}

run_file_tests
