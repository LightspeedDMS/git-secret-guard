# shellcheck shell=bash
# ^ invariant sourced after tests/support/lib.sh and tests/support/claude_standin.sh by the tests/audit files running the scan command

LLM_STATE=""

# ^ invariant links the sandbox share as the installed share under $SANDBOX/xdg-data, the XDG_DATA_HOME of every scan here
scan_share() {
    if [ ! -e "$SANDBOX/xdg-data/git-secret-guard" ]; then mkdir -p -- "$SANDBOX/xdg-data" && ln -s -- "$SHARE" "$SANDBOX/xdg-data/git-secret-guard" || return 1; fi
}

# ^ invariant runs the scan command of the checkout on $@ with the sandbox share as the installed share (XDG_DATA_HOME)
# ^ invariant without an installed claude stand-in it adds --no-llm (the sandbox seeds the LLM step off); with one the stand-in is first on PATH
scan_cli() {
    local -a llm=(--no-llm) path=()
    scan_share || return 1
    if [ -n "$CLAUDE_STANDIN_DIR" ]; then llm=() path=(PATH="$CLAUDE_STANDIN_DIR:$TEST_BASE_PATH"); fi
    run_cap env -i "${GSG_ENV[@]}" "${path[@]}" XDG_DATA_HOME="$SANDBOX/xdg-data" "${EXTRA_ENV[@]}" "$GSG_PROJECT/bin/git-secret-guard" scan "${llm[@]}" "$@"
}

# ^ security a failure line is fixed, never the value (see tests/support/lib.sh:no_leak); rc 1 = a payload the stand-in received holds $1
llm_no_leak() {
    if LC_ALL=C grep -qF -- "$1" "$CLAUDE_STANDIN_LOG"/*.stdin 2>/dev/null; then
        fail "llm leak: the forbidden value was sent to the LLM (not printed)"
        return 1
    fi
}

# ^ coupled lib/audit/llm_dispatch.sh:audit_llm_ckpt_open; prints the checkpoint file of $REPO, the state dir is shared by a file's tests
llm_ckpt_file() {
    local common sum
    common="$(gitx -C "$REPO" rev-parse --path-format=absolute --git-common-dir)" && sum="$(printf '%s' "$common" | sha256sum)" || return 1
    printf '%s\n' "$LLM_STATE/scan/${sum%% *}/chunks.jsonl"
}

# ^ invariant llm_on [notice] writes enabled=1 and the scan's notice record, or removes the record with $1 = notice; installs the stand-in
# ^ hazard a file's tests share one sandbox => the notice record of an earlier test stays unless removed here
llm_on() {
    LLM_STATE="$SANDBOX/home/.local/state/git-secret-guard"
    mkdir -p -- "$LLM_STATE/scan" && printf '%s\n' enabled=1 >"$LLM_STATE/llm-scan" || return 1
    if [ "${1:-}" = notice ]; then rm -f -- "$LLM_STATE/scan/notice" || return 1; else printf '1\n' >"$LLM_STATE/scan/notice" || return 1; fi
    claude_standin_install
}

# ^ invariant asserts OUT holds every field the SARIF 2.1.0 schema requires (sarifLog, run, tool, rule, result, invocation, notification, suppression)
# ^ invariant and no fingerprint key; each ruleIndex names its rule; a region starts at line 1 or later; see doc:docs/audit.md#sarif---format-sarif
sarif_shape() {
    local ok
    # shellcheck disable=SC2016 # a jq program, $r is jq's
    ok="$(printf '%s' "$OUT" | "$TEST_JQ" -c '.version == "2.1.0" and (.["$schema"] | type) == "string" and (.runs | length) == 1
        and (.runs[0] | . as $r | (.tool.driver.name == "git-secret-guard") and all(.tool.driver.rules[]; (.id | type) == "string")
            and all(.results[]; (.message.text | type) == "string" and $r.tool.driver.rules[.ruleIndex].id == .ruleId and (.locations | length) == 1)
            and all(.results[].suppressions[]?; .kind == "external" and (.justification | type) == "string")
            and all(.results[].locations[].physicalLocation.region? // empty; .startLine >= 1)
            and (.invocations | length) == 1 and (.invocations[0].executionSuccessful | type) == "boolean"
            and all(.invocations[0].toolExecutionNotifications[]; (.message.text | type) == "string"))
        and ([.. | objects | keys[] | select(. == "fingerprints" or . == "partialFingerprints")] | length) == 0')"
    assert_eq "$ok" true "the SARIF log has every field the 2.1.0 schema requires and no fingerprint"
}
