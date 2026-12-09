#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/claude_standin.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/claude_standin.sh"

llm_hook_begin() {
    new_repo "llm-hook-$RANDOM" && claude_standin_install || return 1
    local state="$SANDBOX/home/.local/state/git-secret-guard"
    mkdir -p -- "$state" || return 1
    printf '%s\n' enabled=1 notice_rev=1 >"$state/llm-scan" || return 1
    set_env "PATH=$CLAUDE_STANDIN_DIR:$TEST_BASE_PATH"
}

llm_hook_installed() {
    # shellcheck source=tests/support/lifecycle.sh
    source "$GSG_PROJECT/tests/support/lifecycle.sh" || return 1
    fresh_install && claude_standin_install && new_repo "llm-installed-$RANDOM" || return 1
    set_env "PATH=$CLAUDE_STANDIN_DIR:$SANDBOX/pathbin:$TEST_BASE_PATH"
    set_env "XDG_STATE_HOME=$SANDBOX/xdg/state"
    set_env "XDG_DATA_HOME=$SANDBOX/xdg/data"
    local tool wrapper
    for tool in trufflehog betterleaks; do
        wrapper="$SANDBOX/installed-$tool"
        # shellcheck disable=SC2016 # the installed scanner wrapper expands its own arguments
        printf '#!%s\nif [ "${1:-}" = --version ]; then exec %q "$@"; fi\nexec %q "$@"\n' \
            "$TEST_RECORDED_BASH" "$LC_BIN/$tool$LC_EXE" "$STUBS_DIR/$tool" >"$wrapper" &&
            chmod 755 -- "$wrapper" &&
            printf '%s_BIN=%q\n' "${tool^^}" "$wrapper" >>"$LC_DATA/settings" || return 1
    done
}

test_a_fresh_install_shows_and_records_the_notice_before_sending() {
    llm_hook_installed && claude_standin_scenario clean && stage_file app.txt 'first row' || return 1
    rm -- "$LC_STATE/llm-scan" || return 1
    assert_no_file "$LC_STATE/llm-scan" "default-on install starts without settings"
    commit_cap first-use
    assert_rc 0 "first use"
    assert_contains "$ERR" 'git-secret-guard: new LLM check' "first use notice"
    assert_empty "$(ls -A -- "$CLAUDE_STANDIN_LOG")" "notice starts no CLI, including --version"
    assert_contains "$(<"$LC_STATE/llm-scan")" 'notice_rev=1' "notice revision is saved"
    assert_contains "$(<"$LC_STATE/llm-scan.last")" 'outcome=notice' "notice outcome is saved"
    stage_file app.txt 'later row' || return 1
    commit_cap after-notice
    assert_rc 0 "after the notice"
    assert_not_contains "$ERR" 'git-secret-guard: new LLM check' "notice is printed once"
    assert_eq "$(llm_hook_starts)" 1 "the next commit reaches the default-on step"
}

test_an_unclear_switch_passes_without_starting_the_engine() {
    local state="$SANDBOX/home/.local/state/git-secret-guard/llm-scan"
    llm_hook_begin && claude_standin_scenario clean || return 1
    rm -- "$state" && mkdir -- "$state" && stage_file app.txt unreadable || return 1
    commit_cap unreadable
    assert_rc 0 "unreadable settings"
    assert_contains "$ERR" 'WARNING: llm-scan settings unreadable or malformed; fix with git-secret-guard llm-scan enable or disable' "settings repair"
    rmdir -- "$state" && printf '%s\n' 'enabled=maybe' >"$state" && stage_file app.txt malformed || return 1
    commit_cap malformed
    assert_rc 0 "malformed settings"
    assert_contains "$ERR" 'WARNING: llm-scan settings unreadable or malformed; fix with git-secret-guard llm-scan enable or disable' "settings repair"
    printf '%s\n' enabled=1 notice_rev=1 >"$state" && gitx config --local gsg.llmScan maybe && stage_file app.txt optout || return 1
    commit_cap unclear-optout
    assert_rc 0 "non-boolean opt-out"
    assert_contains "$ERR" 'WARNING: cannot read git config --local gsg.llmScan as a boolean' "opt-out repair"
    assert_empty "$(ls -A -- "$CLAUDE_STANDIN_LOG")" "neither the probe nor a chunk ran"
}

# ^ order run the real disable after the hook reads the switch and before its notice claim acquires the lock
test_a_disable_between_the_settings_read_and_notice_claim_survives() {
    local state="$SANDBOX/home/.local/state/git-secret-guard/llm-scan" settings
    llm_hook_begin && claude_standin_scenario clean && stage_file app.txt 'notice race' &&
        printf '%s\n' enabled=1 >"$state" || return 1
    set_env "LLM_TEST_CLI=$GSG_PROJECT/bin/git-secret-guard"
    settings="$(cat <<'SH'
mkdir() {
    if [ "${FUNCNAME[1]:-}" = llm_lock_take ]; then
        "$BASH" "$LLM_TEST_CLI" llm-scan disable >/dev/null || return 1
    fi
    command mkdir "$@"
}
SH
)" && use_stubs "$settings" || return 1
    commit_cap notice-race
    assert_rc 0 "notice and disable"
    assert_contains "$(<"$state")" 'enabled=0' "notice claim preserves the concurrent disable"
    assert_contains "$(<"$state")" 'notice_rev=1' "notice claim persists its revision"
    assert_empty "$(ls -A -- "$CLAUDE_STANDIN_LOG")" "neither the probe nor a chunk ran"
}

# ^ invariant the stand-in envelope has no reset field; inject a C7 class line to exercise reset handling in the hook
test_three_commits_share_a_cooldown_and_enable_clears_it() {
    local reset until n cmd calls log="$SANDBOX/locator.calls" settings
    llm_hook_installed && claude_standin_scenario usage-limit && stage_file app.txt first || return 1
    printf -v reset '%(%s)T' -1
    reset=$((reset + 2400))
    printf -v until '%(%H:%M)T' "$reset"
    printf 'notice_rev=1\n' >"$LC_STATE/llm-scan" || return 1
    set_env "LLM_TEST_RESET=$reset"
    set_env "LLM_TEST_LOCATOR_LOG=$log"
    settings="$LC_DATA/settings"
    cat >>"$settings" <<'SH' || return 1
llm_cli_claude_classify() { printf 'unavailable quota %s\n' "$LLM_TEST_RESET"; }
git() {
    if [ "${FUNCNAME[1]:-}" = llm_scan_before_dispatch ]; then
        printf '%s\n' called >>"$LLM_TEST_LOCATOR_LOG" || return 1
    fi
    command git "$@"
}
SH
    commit_cap initial-quota
    assert_rc 0 "initial quota"
    assert_contains "$ERR" 'usage limit reached' "quota warning"
    assert_contains "$(<"$LC_STATE/llm-scan")" "cooldown.claude=$reset quota" "reported reset wins over the default"
    assert_eq "$(llm_hook_starts)" 1 "the first commit reaches the engine"
    calls="$(ls -A -- "$CLAUDE_STANDIN_LOG")"
    [ -s "$log" ] || return 1
    : >"$log" || return 1
    for n in second third; do
        stage_file app.txt "$n" || return 1
        commit_cap "$n"
        assert_rc 0 "cooling: $n"
        assert_contains "$ERR" "retrying after $until, or now with git-secret-guard llm-scan enable" "cooling: $n"
        assert_contains "$(<"$LC_STATE/llm-scan.last")" 'outcome=cooldown' "record: $n"
    done
    assert_empty "$(<"$log")" "cooldown skips CLI discovery"
    assert_eq "$(ls -A -- "$CLAUDE_STANDIN_LOG")" "$calls" "cooldown skips even the version probe"
    for cmd in status doctor; do
        gsg "$cmd"
        assert_rc 0 "$cmd during cooldown"
        assert_contains "$OUT" "llm-scan: claude skipped until $until" "$cmd cooldown line"
    done
    gsg llm-scan enable
    assert_rc 0 "enable clears cooldown"
    assert_not_contains "$(<"$LC_STATE/llm-scan")" 'cooldown.' "enable removed the cooldown key"
    set_env "LLM_TEST_RESET=$((reset + 90000))"
    local before after
    printf -v before '%(%s)T' -1
    stage_file app.txt fourth || return 1
    commit_cap after-enable
    assert_rc 0 "after enable"
    assert_eq "$(llm_hook_starts)" 2 "enable lets the engine restart"
    printf -v after '%(%s)T' -1
    llm_hook_assert_cooldown "$LC_STATE" quota 86400 "$before" "$after"
}

test_a_malformed_or_far_future_cooldown_does_not_prevent_dispatch() {
    local state="$SANDBOX/home/.local/state/git-secret-guard/llm-scan" now cooling
    llm_hook_begin || return 1
    printf -v now '%(%s)T' -1
    for cooling in malformed "$((now + 90000)) quota"; do
        printf '%s\n' enabled=1 notice_rev=1 "cooldown.claude=$cooling" >"$state" &&
            claude_standin_scenario clean && stage_file app.txt "$cooling" || return 1
        commit_cap invalid-cooldown
        assert_rc 0 "invalid cooldown"
        assert_not_contains "$ERR" 'WARNING:' "invalid cooldown is ignored silently"
        assert_eq "$(llm_hook_starts)" 1 "invalid cooldown permits dispatch"
    done
}

llm_hook_assert_cooldown() {
    local state="$1" cause="$2" seconds="$3" before="$4" after="$5" rows key until why extra
    rows="$(grep '^cooldown\.' "$state/llm-scan")" || { fail "$cause cooldown was not saved"; return 1; }
    if [[ $rows == *$'\n'* ]]; then fail "expected one cooldown entry"; return 1; fi
    IFS='= ' read -r key until why extra <<<"$rows"
    assert_eq "$key $why $extra" "cooldown.claude $cause " "only Claude receives the cooldown"
    if ! [[ $until =~ ^[0-9]+$ ]] || [ "$until" -lt "$((before + seconds))" ] || [ "$until" -gt "$((after + seconds))" ]; then
        fail "$cause cooldown should be $seconds seconds"
    fi
}

test_a_clean_commit_runs_the_cli_after_the_scanners() {
    llm_hook_begin && claude_standin_scenario clean && stage_file src/app.txt 'ordinary text' || return 1
    commit_cap clean
    assert_rc 0 clean
    claude_standin_one_log stdin >/dev/null || fail "the staged commit did not reach the stand-in"
    assert_not_contains "$ERR" 'WARNING: LLM check skipped' "clean answer"
}

# ^ invariant run the real hook without the harness locale override; verify the UTF-8 bytes reached the CLI
test_utf8_commit_locales_preserve_payload_bytes() {
    local entry lang charmap frame label exercised=0 row=$'caf\303\251'
    local -a git_env=() locale_env=() languages=(C.UTF-8 en_US.UTF-8)
    if [ "$TEST_IS_WINDOWS" -eq 1 ]; then languages=("" "${languages[@]}"); fi
    for entry in "${GSG_ENV[@]}"; do
        case "$entry" in LC_ALL=* | LANG=*) ;; *) git_env+=("$entry") ;; esac
    done
    llm_hook_begin || return 1
    for lang in "${languages[@]}"; do
        locale_env=()
        if [ -n "$lang" ]; then
            charmap="$(env -i "${git_env[@]}" "LANG=$lang" locale charmap 2>/dev/null)" || continue
            [ "$charmap" = UTF-8 ] || continue
            locale_env=("LANG=$lang")
        fi
        exercised=$((exercised + 1))
        label="${lang:-Git Bash default}"
        claude_standin_scenario clean && stage_file app.txt "$row $label" || return 1
        run_cap env -i "${git_env[@]}" "${EXTRA_ENV[@]}" "${locale_env[@]}" "$GIT" commit -qm "UTF-8 payload: $label"
        assert_rc 0 "$label"
        if frame="$(claude_standin_one_log stdin)"; then
            assert_contains "$(<"$frame")" "$row $label" "$label payload bytes"
        else
            fail "$label did not deliver a chunk to the stand-in"
        fi
    done
    if [ "$exercised" -eq 0 ]; then skip_test "neither C.UTF-8 nor en_US.UTF-8 is available"; fi
}

# ^ invariant advancing the shell clock during the primary wait exercises the deadline origin without a wall-clock delay
test_primary_scanner_time_does_not_consume_the_llm_deadline() {
    llm_hook_begin && claude_standin_scenario clean && stage_file src/app.txt 'ordinary text' || return 1
    local settings
    settings="$(cat <<'SH'
wait() {
    local rc=0
    builtin wait "$@" || rc=$?
    if [ "${FUNCNAME[1]:-}" = run_scanners ]; then SECONDS=$((SECONDS + 75)); fi
    return "$rc"
}
SH
)" && use_stubs "$settings" || return 1
    commit_cap slow-primary-scan
    assert_rc 0 "slow primary scan"
    claude_standin_one_log stdin >/dev/null || fail "the primary scan consumed the LLM deadline"
    assert_not_contains "$ERR" 'WARNING: LLM check skipped' "the LLM still has time to answer"
}

test_context_deadline_marks_all_unchecked_paths_as_withheld() {
    # shellcheck source=lib/scan/llm-payload.sh
    source "$SHARE/lib/scan/llm-payload.sh" || return 1
    # shellcheck source=lib/scan/llm-context.sh
    source "$SHARE/lib/scan/llm-context.sh" || return 1
    local LLM_SCAN_PAYLOAD="$SANDBOX/payload" LLM_SCAN_TIMEOUT=60 LLM_RUN_TICKS_PER_S=10
    local LLM_CONTEXT_TPID="$BASHPID" LLM_CONTEXT_BPID="$BASHPID"
    mkdir -- "$LLM_SCAN_PAYLOAD" && printf 'src/app.txt\t1\nsrc/app.txt\t2\nsrc/other.txt\t5\n' >"$LLM_SCAN_PAYLOAD/positions" || return 1
    llm_scan_time_left() { return 1; }
    llm_context_finish || return 1
    assert_eq "$(tr '\000' '\n' <"$LLM_SCAN_PAYLOAD/context.failed")" $'src/app.txt\nsrc/other.txt' "all unchecked context is withheld"
    [ ! -s "$LLM_SCAN_PAYLOAD/context.hits" ] || fail "the timed-out scanners supplied hits"
}

# ^ security a found marker without a row of the same scanner => its private report was lost; rc 1 makes llm_context_finish withhold all
test_a_context_found_marker_without_its_rows_fails_the_private_scope() {
    local payload="$SANDBOX/found-payload" out="$SANDBOX/found-context" root scanner
    mkdir -p -- "$payload/context/src" && printf 'src/app.txt\t1\n' >"$payload/positions" || return 1
    root="$payload/context"
    if [ "$TEST_IS_WINDOWS" -eq 1 ]; then root="$(cygpath -m "$root")" || return 1; fi
    for scanner in trufflehog betterleaks; do
        rm -rf -- "$out" && mkdir -- "$out" && : >"$out/trufflehog.errors" && : >"$out/betterleaks.errors" &&
            : >"$out/trufflehog.json" && printf '[]\n' >"$out/betterleaks.json" && : >"$out/$scanner.found" || return 1
        if [ "$scanner" = betterleaks ]; then
            printf '{"SourceMetadata":{"Data":{"Filesystem":{"file":"%s/src/app.txt","line":1}}}}\n' "$root" \
                >"$out/trufflehog.json" || return 1
        fi
        # shellcheck disable=SC2016 # the child bash expands its own arguments
        run_cap env -i "${GSG_ENV[@]}" PATH="${GIT%/*}:$TEST_BASE_PATH" bash -c '
            for lib in core/common core/proc scan/report scan/llm-payload scan/llm-context; do source "$1/lib/$lib.sh" || exit 2; done
            JQ_BIN=$2 LLM_SCAN_PAYLOAD=$3 LLM_CONTEXT_OUT=$4
            llm_context_collect' _ "$SHARE" "$TEST_JQ" "$payload" "$out"
        assert_rc 1 "$scanner: a found marker without its rows fails the private scope"
    done
}

test_credit_balance_400_passes_with_the_quota_warning_at_exit_zero() {
    local before after state="$SANDBOX/home/.local/state/git-secret-guard"
    llm_hook_begin && stage_file src/app.txt 'ordinary text' || return 1
    # ^ external reduced envelope from the captured T0 credit-balance HTTP 400; omit usage and other unrelated fields
    printf '%s\n' '{"type":"result","subtype":"success","is_error":true,"api_error_status":400,"api_error_type":"invalid_request_error","terminal_reason":"api_error","result":"Credit balance is too low"}' >"$SANDBOX/envelope" || return 1
    claude_standin_scenario raw exit=0 "stdout=$SANDBOX/envelope" || return 1
    printf -v before '%(%s)T' -1
    commit_cap quota
    printf -v after '%(%s)T' -1
    assert_rc 0 quota
    assert_contains "$ERR" 'WARNING: LLM check skipped (claude: usage limit reached)' "fixed quota warning"
    no_leak 'Credit balance is too low'
    llm_hook_assert_cooldown "$state" quota 1800 "$before" "$after"
}

test_answerless_model_text_cannot_start_a_quota_cooldown() {
    llm_hook_begin && stage_file src/app.txt 'ordinary text' || return 1
    printf '%s\n' '{"type":"result","subtype":"success","is_error":false,"result":"usage limit reached"}' >"$SANDBOX/envelope" || return 1
    claude_standin_scenario raw exit=0 "stdout=$SANDBOX/envelope" || return 1
    commit_cap prose
    assert_rc 0 prose
    assert_contains "$ERR" 'WARNING: LLM check skipped (claude: did not run correctly (exit 0))' "answerless success fails open"
    no_leak 'usage limit reached'
    assert_not_contains "$(<"$SANDBOX/home/.local/state/git-secret-guard/llm-scan")" 'cooldown.' "no cooldown was written"
}

llm_hook_base() {
    stage_file "$@" && gitx commit --no-verify -qm base
}

llm_hook_starts() {
    local -a logs=()
    local file
    for file in "$CLAUDE_STANDIN_LOG"/*.stdin; do
        if [ -f "$file" ]; then logs+=("$file"); fi
    done
    printf '%s' "${#logs[@]}"
}

test_scanner_failure_prevents_even_a_version_probe() {
    llm_hook_begin && claude_standin_scenario clean && stage_file app.txt hello || return 1
    set_env 'STUB_GL_FINDINGS=host-rule|app.txt|1'
    commit_cap scanner-block
    assert_rc 1 "the primary scanner blocks"
    assert_contains "$ERR" 'betterleaks' "primary diagnostic"
    local -a logs=("$CLAUDE_STANDIN_LOG"/*.log)
    [ ! -e "${logs[0]}" ] || fail "the hook started a version probe"
}

test_head_allow_is_validated_before_its_skips_and_before_lookup() {
    llm_hook_begin && claude_standin_scenario clean &&
        llm_hook_base .sensitive-info-allow '[skip]' 'docs/** # sample files' 'bad-entry' || return 1
    rm -rf -- "$CLAUDE_STANDIN_DIR" || return 1
    stage_file docs/example.txt added || return 1
    commit_cap allow-order
    assert_rc 1 "HEAD allow file blocks without an engine"
    assert_contains "$ERR" '.sensitive-info-allow line 3:' "bad line"
    assert_contains "$ERR" 'the LLM check did not run; commit blocked' "fixed allow diagnostic"
}

test_a_deletion_only_commit_does_not_read_a_bad_head_allow() {
    llm_hook_begin && claude_standin_scenario clean &&
        stage_file .sensitive-info-allow bad-entry && llm_hook_base app.txt old && gitx rm -q app.txt || return 1
    commit_cap deletion
    assert_rc 0 deletion
    assert_not_contains "$ERR" 'allow' "allow file was not read"
    assert_eq "$(llm_hook_starts)" 0 "nothing sent"
}

test_an_empty_new_file_has_a_citable_name_and_is_masked_on_a_finding() {
    local private_path
    private_path="$(new_marker).txt"
    llm_hook_begin && claude_standin_scenario findings && touch -- "$private_path" && gitx add -- "$private_path" || return 1
    commit_cap names
    assert_rc 1 "the name itself is citable"
    assert_contains "$ERR" 'new file 1:1  T1592' "masked name"
    no_leak "$private_path"
}

test_a_flagged_value_is_absent_from_the_report() {
    local value record="$SANDBOX/home/.local/state/git-secret-guard/llm-scan.last"
    value="$(new_marker)"
    llm_hook_begin && claude_standin_scenario findings && llm_hook_base app.txt old && stage_file app.txt "endpoint $value" || return 1
    commit_cap findings
    assert_rc 1 findings
    assert_contains "$ERR" 'app.txt:1  T1592 Gather Victim Host Information  hard-coded; move it to configuration' "catalogue report"
    assert_eq "$(printf '%s\n' "$ERR" | grep -c 'exceptions accepted, .* findings dropped')" 1 "one count line"
    no_leak "$value"
    assert_contains "$(<"$record")" 'outcome=findings' "findings outcome"
    assert_contains "$(<"$record")" 'findings=1' "findings count"
    assert_not_contains "$(<"$record")" "$value" "outcome record keeps the model value private"
    assert_not_contains "$(<"$record")" 'app.txt' "outcome record keeps the path private"
}

test_the_answer_contract_blocks_each_malformed_answer_object() {
    local mode
    llm_hook_begin || return 1
    for mode in duplicate-answer duplicate-envelope oversize bad-citation; do
        claude_standin_scenario "$mode" && stage_file app.txt 'ordinary content' || return 1
        commit_cap "$mode"
        assert_rc 1 "$mode rejected"
        assert_contains "$ERR" 'the LLM answer from claude broke its contract; commit blocked, retry or disable llm-scan' "$mode diagnostic"
        assert_not_contains "$ERR" 'failed inside' "validation is a contract failure"
    done
}

test_broken_and_logged_out_engines_pass_with_their_fixed_warnings() {
    local mode text
    llm_hook_begin || return 1
    for mode in not-logged-in error-exit is-error; do
        case "$mode" in
            not-logged-in) text='not logged in' ;;
            error-exit) text='did not run correctly (exit 1)' ;;
            is-error) text='did not run correctly (exit 0)' ;;
        esac
        claude_standin_scenario "$mode" && stage_file app.txt "$mode sample row" || return 1
        commit_cap "$mode"
        assert_rc 0 "$mode fails open"
        assert_contains "$ERR" "WARNING: LLM check skipped (claude: $text)" "$mode diagnostic"
        assert_eq "$(printf '%s\n' "$ERR" | grep -c '^git-secret-guard: WARNING:')" 1 "one warning"
    done
}

test_an_old_version_passes_without_dispatching_a_chunk() {
    llm_hook_begin && claude_standin_scenario clean version=2.1.335 && stage_file app.txt hello || return 1
    commit_cap version
    assert_rc 0 version
    assert_contains "$ERR" 'WARNING: LLM check skipped (claude: version 2.1.335 not supported)' "version diagnostic"
    assert_eq "$(llm_hook_starts)" 0 "version probe only"
}

test_an_unusable_jq_for_the_llm_step_passes_before_dispatch() {
    llm_hook_begin && claude_standin_scenario clean && stage_file app.txt hello || return 1
    local jq="$SANDBOX/jq-stage"
    # shellcheck disable=SC2016 # evaluated by the test's jq wrapper
    printf '#!%s\n[ "${1:-}" != -en ] || exit 1\nexec %q "$@"\n' "$TEST_RECORDED_BASH" "$TEST_JQ" >"$jq" &&
        chmod 755 "$jq" && write_settings "$STUBS_DIR/trufflehog" "$STUBS_DIR/betterleaks" "$jq" || return 1
    commit_cap local-jq
    assert_rc 0 "LLM jq probe fails open after the scanners pass"
    assert_contains "$ERR" 'WARNING: LLM check skipped (claude: local problem: jq)' "local diagnostic"
    assert_eq "$(llm_hook_starts)" 0 "no chunk was sent"
}

# ^ see test:test_a_changed_shipped_prompt_blocks_before_the_cli_runs and test:test_a_failure_checking_an_extracted_answer_blocks_the_commit
test_a_scratch_folder_failure_passes_with_the_local_warning() {
    local fn record="$SANDBOX/home/.local/state/git-secret-guard/llm-scan.last"
    llm_hook_begin && claude_standin_scenario clean || return 1
    for fn in llm_payload_collect llm_payload_context; do
        use_stubs "mkdir() { if [ \"\${FUNCNAME[1]:-}\" = $fn ]; then return 1; fi; command mkdir \"\$@\"; }" &&
            stage_file app.txt "$fn" || return 1
        commit_cap "$fn"
        assert_rc 0 "$fn: a scratch failure fails open"
        assert_contains "$ERR" 'WARNING: LLM check skipped (claude: local problem: scratch); not checked: this commit' "$fn: local"
        assert_not_contains "$ERR" 'failed inside' "$fn: not a hook error"
        assert_contains "$(<"$record")" $'outcome=unavailable\ncause=local' "$fn: record"
        assert_eq "$(llm_hook_starts)" 0 "$fn: no chunk was sent"
    done
    use_stubs '_llm_payload_extract() { return 1; }' && stage_file app.txt parse || return 1
    commit_cap parse
    assert_rc 1 "a payload defect still blocks"
    assert_contains "$ERR" 'the LLM check failed inside git-secret-guard (payload preparation)' "payload defect"
}

# ^ invariant only the private context scanner sees the injected scanner condition
llm_hook_context_case() {
    local setting="$1" scenario="$2" wrapper="$SANDBOX/context-betterleaks" secret
    secret="$(new_marker)"
    llm_hook_begin && claude_standin_scenario clean &&
        llm_hook_base app.txt 'introduction stays' "$secret" 'old row' 'end stays' &&
        stage_file app.txt 'introduction stays' "$secret" 'new row' 'end stays' || return 1
    # shellcheck disable=SC2016 # evaluated by the scanner wrapper
    printf '#!%s\nif [[ $PWD == */context ]]; then export %s=%q; fi\nexec %q "$@"\n' \
        "$TEST_RECORDED_BASH" "$setting" "$scenario" "$STUBS_DIR/betterleaks" >"$wrapper" &&
        chmod 755 "$wrapper" && write_settings "$STUBS_DIR/trufflehog" "$wrapper" "$TEST_JQ" || return 1
    commit_cap context
    assert_rc 0 "private scope cannot block"
    no_leak "$secret"
    local input
    input="$(claude_standin_one_log stdin)" || { fail "stand-in received no context block"; return 1; }
    no_leak 'unreadable context sample'
    assert_contains "$(<"$input")" '[withheld]' "flagged context is withheld"
    OUT="$(<"$input")"
    no_leak "$secret"
}

test_a_context_hit_withholds_the_line_and_keeps_clean_context() {
    llm_hook_context_case STUB_GL_FINDINGS 'fixture-rule|app.txt|2' || return 1
    assert_contains "$OUT" 'introduction stays' "clean context survives"
    assert_contains "$OUT" 'new row' "the added line remains"
    assert_not_contains "$OUT" 'old row' "removed rows stay local"
}

test_warning_about_skipped_context_withholds_the_file() {
    llm_hook_context_case STUB_GL_STDERR 'time WRN skipping unreadable context sample' || return 1
    assert_not_contains "$OUT" 'introduction stays' "the context failure withholds the whole file"
    assert_contains "$OUT" 'new row' "the added line remains"
}

test_repository_optout_and_switch_off_do_not_run_the_context_scope() {
    local state="$SANDBOX/home/.local/state/git-secret-guard" calls="$SANDBOX/scanner.calls"
    llm_hook_begin && claude_standin_scenario clean && gitx config --local gsg.llmScan false &&
        llm_hook_base app.txt old && stage_file app.txt new || return 1
    set_env "STUB_LOG=$calls"
    commit_cap opted-out
    assert_rc 0 opted-out
    assert_not_contains "$(<"$calls")" '/llm-payload/context' "opt-out keeps the primary scope"
    gitx config --local --unset gsg.llmScan && printf 'enabled=0\n' >"$state/llm-scan" && stage_file app.txt next || return 1
    commit_cap switched-off
    assert_rc 0 switched-off
    assert_not_contains "$(<"$calls")" '/llm-payload/context' "off keeps the primary scope"
    assert_eq "$(llm_hook_starts)" 0 "neither setting starts inference"
}

test_a_changed_shipped_prompt_blocks_before_the_cli_runs() {
    llm_hook_begin && claude_standin_scenario clean && stage_file app.txt hello || return 1
    local prompt="$SHARE/lib/scan/llm-prompt.md"
    cp -- "$prompt" "$SANDBOX/prompt.saved" && printf '\n' >>"$prompt" || return 1
    commit_cap edited-prompt
    mv -f -- "$SANDBOX/prompt.saved" "$prompt" || return 1
    assert_rc 1 "changed assets fail closed"
    assert_contains "$ERR" 'the LLM check failed inside git-secret-guard (shipped LLM assets)' "asset diagnostic"
    assert_eq "$(llm_hook_starts)" 0 "no data dispatched"
}


# ^ invariant more than 100 KiB per file makes each added row close a chunk; names use their own final chunk
llm_hook_large() {
    local count="$1" i
    for ((i = 1; i <= count; i++)); do
        awk 'BEGIN { for (i = 0; i < 11000; i++) printf "0123456789"; print " ordinary" }' >"file-$i.txt" || return 1
    done
    gitx add -- .
}

test_finished_chunks_report_sorted_findings_in_one_report() {
    llm_hook_begin && claude_standin_scenario findings && llm_hook_large 5 || return 1
    local names
    commit_cap large
    assert_rc 1 "chunk findings block"
    assert_eq "$(llm_hook_starts)" 6 "five rows and one names chunk"
    names="$(printf '%s\n' "$ERR" | awk '/T1592/ { sub(/  T1592.*/, ""); print }')"
    assert_eq "$names" $'new file 1:1\nnew file 1:1\nfile-2.txt:1\nfile-3.txt:1\nfile-4.txt:1\nfile-5.txt:1' "bytewise order, with the flagged name masked"
    assert_eq "$(printf '%s\n' "$ERR" | grep -c 'exceptions accepted, .* findings dropped')" 1 "one merged count line"
}

# ^ why platform-specific fixture deadlines, not one 10-second window; leave Darwin headroom for dispatch and cleanup under load
llm_hook_deadline_seconds() {
    case "$TEST_OS" in
        Darwin) printf '%s\n' 30 ;;
        *) printf '%s\n' 10 ;;
    esac
}

test_deadline_stops_four_jobs_and_names_work_that_never_started() {
    local state="$SANDBOX/home/.local/state/git-secret-guard" start deadline before after
    deadline="$(llm_hook_deadline_seconds)" || return 1
    llm_hook_begin && claude_standin_scenario clean delay=90 && llm_hook_large 5 || return 1
    printf '%s\n' enabled=1 notice_rev=1 "timeout=$deadline" >"$state/llm-scan" || return 1
    start="$SECONDS"
    printf -v before '%(%s)T' -1
    commit_cap deadline
    printf -v after '%(%s)T' -1
    assert_rc 0 "timeout fails open"
    assert_eq "$(llm_hook_starts)" 4 "only four chunks started before the deadline"
    assert_contains "$ERR" "WARNING: LLM check skipped (claude: no answer within $deadline s)" "timeout diagnostic"
    assert_contains "$ERR" 'new file 5' "the unfinished queue member was named even though its CLI never started"
    [ "$((SECONDS - start))" -le "$((deadline + 7))" ] || fail "deadline and cleanup exceeded their bound"
    llm_hook_assert_cooldown "$state" timeout 1800 "$before" "$after"
    llm_hook_no_children
}

llm_hook_no_children() {
    local file pid
    for file in "$CLAUDE_STANDIN_LOG"/*.stdin; do
        [ -f "$file" ] || continue
        pid="${file##*/}" pid="${pid%.stdin}"
        llm_hook_assert_pid_stopped "$pid"
    done
    assert_empty "$(find "$TEST_WORK_BASE" -maxdepth 1 -name 'git-secret-guard.*' 2>/dev/null)" "the hook work directory is gone"
}

# ^ invariant signal after four stand-ins save stdin; wait checks Git's status off Windows and the hook's status on Windows
llm_hook_signal() {
    local signal="$1" expected="$2" pid target='-' tries rc=0
    local -a launch=() command=()
    llm_hook_begin && claude_standin_scenario clean delay=90 && llm_hook_large 5 || return 1
    if [ "$TEST_IS_WINDOWS" -eq 1 ]; then
        command=("$TEST_RECORDED_BASH" "$SHARE/hooks/secret-scan")
        target=''
    else
        launch=("$TEST_SETSID")
        command=("$GIT" commit -qm signal)
    fi
    "${launch[@]}" env --default-signal=INT,HUP,TERM -i "${GSG_ENV[@]}" "${EXTRA_ENV[@]}"         "${command[@]}" >"$SANDBOX/.out" 2>"$SANDBOX/.err" &
    # shellcheck disable=SC2031 # pid of the job started in this shell
    pid=$!
    target+="$pid"
    for ((tries = 0; tries < 200; tries++)); do
        if [ "$(llm_hook_starts)" -ge 4 ]; then break; fi
        if ! kill -0 "$pid" 2>/dev/null; then break; fi
        sleep 0.1
    done
    assert_eq "$(llm_hook_starts)" 4 "signal was sent during four active jobs"
    if ! kill "-$signal" -- "$target" 2>/dev/null; then
        fail "the test could not signal its process group"
        kill -TERM -- "$pid" 2>/dev/null || return 1
    fi
    for ((tries = 0; tries < 200; tries++)); do
        if ! kill -0 "$pid" 2>/dev/null && ! compgen -G "$TEST_WORK_BASE/git-secret-guard.*" >/dev/null; then break; fi
        sleep 0.1
    done
    if kill -0 "$pid" 2>/dev/null; then
        fail "the commit did not end within the signal bound"
        kill -KILL -- "$target" 2>/dev/null || return 1
    fi
    wait "$pid" 2>/dev/null || rc=$?
    assert_eq "$rc" "$expected" "$signal exit status"
    llm_hook_no_children
}

test_ctrl_c_stops_and_reaps_all_four_llm_jobs() { llm_hook_signal INT 130; }
test_hup_stops_and_reaps_all_four_llm_jobs() { llm_hook_signal HUP 129; }
test_term_stops_and_reaps_all_four_llm_jobs() { llm_hook_signal TERM 143; }


test_a_failure_checking_an_extracted_answer_blocks_the_commit() {
    llm_hook_begin && claude_standin_scenario clean && stage_file app.txt hello || return 1
    local jq="$SANDBOX/jq-answer"
    # shellcheck disable=SC2016 # evaluated by the test's jq wrapper
    printf '#!%s\n[ "${1:-}" != -MRsj ] || exit 1\nexec %q "$@"\n' "$TEST_RECORDED_BASH" "$TEST_JQ" >"$jq" &&
        chmod 755 "$jq" && write_settings "$STUBS_DIR/trufflehog" "$STUBS_DIR/betterleaks" "$jq" || return 1
    commit_cap answer-check
    assert_rc 1 "a defect validating a returned answer fails closed"
    assert_contains "$ERR" 'the LLM check failed inside git-secret-guard (answer validation); commit blocked, run git-secret-guard doctor' "fixed hook error"
    assert_eq "$(llm_hook_starts)" 1 "the answer came from a dispatched chunk"
}

test_head_literal_allow_drops_a_candidate_without_sending_its_entry() {
    local value
    value="$(new_marker)"
    llm_hook_begin && claude_standin_scenario findings &&
        stage_file .sensitive-info-allow '[allow]' "T1592  app.txt  \"$value\"  # example fixture" && llm_hook_base app.txt old &&
        stage_file app.txt "endpoint $value" || return 1
    commit_cap allow
    assert_rc 0 "literal exception filters the verified candidate"
    local input
    input="$(claude_standin_one_log stdin)" || return 1
    assert_not_contains "$(<"$input")" 'example fixture' "literal entry is not sent"
    no_leak "$value"
}

test_a_staged_allow_entry_does_not_filter_the_same_commit() {
    local value
    value="$(new_marker)"
    llm_hook_begin && claude_standin_scenario findings && llm_hook_base app.txt old &&
        stage_file .sensitive-info-allow '[allow]' "T1592  app.txt  \"$value\"  # example fixture" &&
        stage_file app.txt "endpoint $value" || return 1
    commit_cap staged-allow
    assert_rc 1 "staged allow entry cannot mute its own commit"
    assert_contains "$ERR" 'app.txt:1  T1592' "the staged line is reported"
    no_leak "$value"
}

test_a_settings_location_filters_a_settings_only_rule() {
    llm_hook_begin && claude_standin_scenario findings &&
        llm_hook_base configs/app.yaml old && stage_file configs/app.yaml 'endpoint sample' || return 1
    commit_cap settings
    assert_rc 0 "settings-only candidate is allowed in settings"
    assert_not_contains "$ERR" 'T1592' "the allowed candidate is silent"
    assert_eq "$(llm_hook_starts)" 1 "the stand-in checked the commit"
}

test_the_hook_cli_receives_argv_and_environment_from_its_adapter() {
    local token log contents
    token="$(new_marker)"
    llm_hook_begin && claude_standin_scenario clean && stage_file app.txt 'chunk on stdin' || return 1
    set_env "CLAUDE_CODE_OAUTH_TOKEN=$token" 'ANTHROPIC_BASE_URL=https://example.invalid/cli'
    commit_cap isolated
    assert_rc 0 isolated
    log="$(claude_standin_one_log stdin)" || return 1
    contents="$(<"${log%.stdin}.log")"
    assert_contains "$contents" $'argv=--model\nargv=sonnet' "fixed model"
    assert_contains "$contents" $'argv=--effort\nargv=low' "fixed effort"
    assert_contains "$contents" 'env=CLAUDE_CODE_DISABLE_AUTO_MEMORY' "auto-memory control"
    assert_contains "$contents" 'secret=CLAUDE_CODE_OAUTH_TOKEN set' "the login is available"
    assert_not_contains "$contents" 'env=GIT_' "Git environment absent"
    assert_not_contains "$contents" 'env=ANTHROPIC_BASE_URL' "overrides stay out"
    assert_not_contains "$contents" 'chunk on stdin' "data never appears in arguments"
    no_leak "$token"
    OUT="$contents"
    no_leak "$token"
}


test_rate_limit_and_provider_unavailability_warn_once() {
    local mode reason cause before after state="$SANDBOX/home/.local/state/git-secret-guard"
    llm_hook_begin || return 1
    for mode in retry-429 provider-down network; do
        case "$mode" in
            retry-429) reason='rate limited'; cause=rate-limit ;;
            provider-down) reason='service unavailable'; cause=provider-down ;;
            network)
                reason='network unreachable'; cause=network
                use_stubs 'llm_cli_claude_classify() { printf "unavailable network\n"; }' || return 1
                mode=clean ;;
        esac
        printf '%s\n' enabled=1 notice_rev=1 >"$state/llm-scan" &&
            claude_standin_scenario "$mode" delay=0 && stage_file app.txt "sample $mode" || return 1
        printf -v before '%(%s)T' -1
        commit_cap "$mode"
        printf -v after '%(%s)T' -1
        assert_rc 0 "availability error fails open"
        assert_contains "$ERR" "WARNING: LLM check skipped (claude: $reason)" "fixed diagnostic"
        assert_eq "$(printf '%s\n' "$ERR" | grep -c '^git-secret-guard: WARNING:')" 1 "one warning"
        no_leak 'API Error'
        llm_hook_assert_cooldown "$state" "$cause" 300 "$before" "$after"
    done
}

test_a_finding_before_the_deadline_still_blocks() {
    local state="$SANDBOX/home/.local/state/git-secret-guard" real wrapper deadline
    deadline="$(llm_hook_deadline_seconds)" || return 1
    llm_hook_begin && claude_standin_scenario findings && llm_hook_large 5 || return 1
    wrapper="$CLAUDE_STANDIN_BIN"
    if [ "$TEST_IS_WINDOWS" -eq 1 ]; then wrapper="$CLAUDE_STANDIN_DIR/claude-standin.sh"; fi
    real="$wrapper.saved"

    # ^ invariant the first chunk uses the T8 finding fixture; the other chunks use the same stand-in under a HOME with the hanging fixture
    mkdir -p -- "$SANDBOX/delayed-home/.gsg-claude-standin" &&
        printf '%s\n' mode=clean delay=90 "log_dir=$CLAUDE_STANDIN_LOG" >"$SANDBOX/delayed-home/.gsg-claude-standin/scenario" &&
        mv -- "$wrapper" "$real" &&
        printf '%s\n' enabled=1 notice_rev=1 "timeout=$deadline" >"$state/llm-scan" || return 1
    {
        printf '#!%s\nrunner=%q\nstandin=%q\ndelayed=%q\n' "$TEST_RECORDED_BASH" "$TEST_RECORDED_BASH" "$real" "$SANDBOX/delayed-home"
        cat <<'SH'
if [ "${1:-}" = --version ]; then exec "$runner" "$standin" "$@"; fi
saved="$TMPDIR/standin-input"
cat >"$saved" || exit 1
if ! grep -q '^=== file-1.txt ' "$saved"; then HOME="$delayed"; export HOME; fi
exec "$runner" "$standin" "$@" <"$saved"
SH
    } >"$wrapper" && chmod 755 "$wrapper" || return 1
    commit_cap finding-before-deadline
    assert_rc 1 "a verified result still blocks"
    assert_contains "$ERR" 'new file 1:1  T1592' "finding survived deadline"
    assert_contains "$ERR" "WARNING: LLM check skipped (claude: no answer within $deadline s)" "remaining work is named"
    assert_contains "$ERR" 'new file 5' "unfinished name is masked"
    llm_hook_no_children
}


test_a_bare_rename_still_sends_the_new_name() {
    llm_hook_begin && claude_standin_scenario clean && llm_hook_base prior.txt same && gitx mv -- prior.txt after.txt || return 1
    commit_cap rename
    assert_rc 0 rename
    local input
    input="$(claude_standin_one_log stdin)" || return 1
    assert_contains "$(<"$input")" '=== :paths' "names section"
    assert_contains "$(<"$input")" 'after.txt' "new name"
    assert_not_contains "$(<"$input")" 'prior.txt' "replaced name stays local"
}

test_skips_leave_candidates_out_of_llm_blocks_but_in_the_scanner_input() {
    llm_hook_begin && claude_standin_scenario clean &&
        llm_hook_base .sensitive-info-allow '[skip]' 'docs/** # checked separately' &&
        stage_file docs/sample.txt 'manual material' && stage_file package-lock.json 'lock material' &&
        stage_file app.min.js 'minified material' && stage_file app.txt 'included material' || return 1
    set_env "STUB_RECORD=$SANDBOX/scan-input"
    commit_cap skips
    assert_rc 0 skips
    local input tool sample
    input="$(claude_standin_one_log stdin)" || return 1
    assert_contains "$(<"$input")" 'included material' "ordinary source is sent"
    for sample in 'manual material' 'lock material' 'minified material'; do
        assert_not_contains "$(<"$input")" "$sample" "LLM skip applied"
        for tool in trufflehog betterleaks; do
            assert_contains "$(<"$SANDBOX/scan-input.$tool")" "$sample" "the local scanner saw the material"
        done
    done
}

test_a_row_above_256_kb_is_named_and_not_dispatched() {
    llm_hook_begin && claude_standin_scenario clean && llm_hook_base big.txt before || return 1
    awk 'BEGIN { for (i = 0; i < 30000; i++) printf "0123456789"; print " end" }' >big.txt && gitx add -- big.txt || return 1
    commit_cap oversized-row
    assert_rc 0 "oversize row is unscanned"
    assert_contains "$ERR" 'not checked: big.txt:1' "the warning names the omitted line"
    assert_eq "$(llm_hook_starts)" 0 "the overlong row is never sent"
}

test_combined_merge_diff_sends_only_the_resolution_added_to_both_parents() {
    llm_hook_begin && claude_standin_scenario clean && llm_hook_base app.txt original &&
        gitx branch side && llm_hook_base app.txt first-parent && gitx switch -q side &&
        llm_hook_base app.txt second-parent && gitx switch -q main || return 1
    if gitx merge --no-commit side >"$SANDBOX/merge.log" 2>&1; then
        fail "fixture did not produce a conflict"
        return 1
    fi
    stage_file app.txt first-parent second-parent resolution || return 1
    commit_cap merge-resolution
    assert_rc 0 "record the merge with git commit"
    local input
    input="$(claude_standin_one_log stdin)" || return 1
    assert_contains "$(<"$input")" '+  resolution' "all-parent addition"
    assert_not_contains "$(<"$input")" 'first-parent' "first-parent row excluded"
    assert_not_contains "$(<"$input")" 'second-parent' "second-parent row excluded"
}

test_inline_exception_requires_the_marker_on_the_cited_row() {
    llm_hook_begin && claude_standin_scenario exception-accepted && llm_hook_base app.txt before &&
        stage_file app.txt 'endpoint example gsg:sensitive-ok explanatory fixture' || return 1
    commit_cap accepted
    assert_rc 0 "accepted claim has a marker"
    assert_eq "$(llm_hook_starts)" 1 "the stand-in checked the accepted claim"
    stage_file app.txt 'endpoint alternative' 'gsg:sensitive-ok reason applies to another row' || return 1
    commit_cap misplaced
    assert_rc 1 "accepted claim is restored when the marker is on a different row"
    assert_contains "$ERR" 'exception rejected' "the report explains the restored finding"
}


test_missing_and_refused_clis_warn_without_dispatch() {
    local state="$SANDBOX/home/.local/state/git-secret-guard" log="$SANDBOX/locator.calls" before after
    llm_hook_begin && claude_standin_scenario clean && stage_file app.txt hello || return 1
    # ^ security the fixture pins discovery to an unused binary name; no real install can be reached from this sandbox
    local descriptor='llm_cli_claude_describe() { LLM_CLI_DISPLAY=claude; LLM_CLI_NAMES=(claude-fixture-only); LLM_CLI_KNOWN_DIRS=(); }'
    # shellcheck disable=SC2016 # expanded by the hook's settings
    local probe='git() { if [ "${FUNCNAME[1]:-}" = llm_scan_before_dispatch ]; then printf x >>"$LLM_TEST_LOCATOR_LOG" || return 1; fi; command git "$@"; }'
    set_env "LLM_TEST_LOCATOR_LOG=$log"
    use_stubs "$descriptor"$'\n'"$probe" || return 1
    printf -v before '%(%s)T' -1
    commit_cap missing
    printf -v after '%(%s)T' -1
    assert_rc 0 missing
    assert_contains "$ERR" 'WARNING: LLM check skipped (claude: not found); not checked: this commit; shown again at most once a day; turn the check off with git-secret-guard llm-scan disable' "missing CLI diagnostic"
    llm_hook_assert_cooldown "$state" not-installed 86400 "$before" "$after"
    : >"$log" && stage_file app.txt cooling || return 1
    commit_cap cooling
    assert_rc 0 cooling
    assert_not_contains "$ERR" 'WARNING' "the not-installed warning shows at most once a day"
    assert_contains "$(<"$state/llm-scan.last")" $'outcome=cooldown\ncause=not-installed' "cooldown record"
    assert_empty "$(<"$log")" "the cooldown skips the locator"
    # ^ why reset the settings, not keep them; the not-installed cooldown (decision 2026-12-09) skips the locator => no refusal is reached
    printf '%s\n' enabled=1 notice_rev=1 >"$state/llm-scan" &&
        mkdir -- "$CLAUDE_STANDIN_DIR/claude-fixture-only" && stage_file app.txt again || return 1
    commit_cap refused
    assert_rc 0 refused
    assert_contains "$ERR" 'WARNING: LLM check skipped (claude: refused:' "unusable first candidate"
    assert_contains "$ERR" 'is not a regular executable file); not checked: this commit' "refusal diagnostic"
    assert_eq "$(llm_hook_starts)" 0 "there was no dispatch"
    # shellcheck disable=SC2016 # expanded by the hook's settings
    local saveless='mktemp() { if [ "${FUNCNAME[1]:-}" = llm_settings_write ]; then return 1; fi; command mktemp "$@"; }'
    printf '%s\n' enabled=1 notice_rev=1 >"$state/llm-scan" && rmdir -- "$CLAUDE_STANDIN_DIR/claude-fixture-only" &&
        use_stubs "$descriptor"$'\n'"$saveless" && stage_file app.txt unsaved || return 1
    commit_cap unsaved
    assert_rc 0 unsaved
    assert_contains "$ERR" 'WARNING: could not save the LLM cooldown' "the lost cooldown is reported"
    assert_contains "$ERR" 'not checked: this commit' "missing CLI diagnostic without a saved cooldown"
    assert_not_contains "$ERR" 'shown again at most once a day' "no once-a-day claim without a saved cooldown"
    assert_not_contains "$(<"$state/llm-scan")" 'cooldown.' "no cooldown was saved"
}

# ^ invariant insert a fixture before the T8 stand-in parses arguments; keep the normal CLI for all other invocations
llm_hook_wrap_standin() {
    local standin="$CLAUDE_STANDIN_BIN" wrapper="$SANDBOX/standin-wrapper"
    if [ "$TEST_IS_WINDOWS" -eq 1 ]; then standin="$CLAUDE_STANDIN_DIR/claude-standin.sh"; fi
    {
        head -n 1 "$standin" && cat && tail -n +2 "$standin"
    } >"$wrapper" && chmod 755 "$wrapper" && mv -f -- "$wrapper" "$standin"
}

test_a_job_finished_at_the_deadline_break_is_checked() {
    llm_hook_begin && claude_standin_scenario findings && llm_hook_base app.txt before &&
        stage_file app.txt 'endpoint example' || return 1
    set_env "LLM_TEST_SYNC=$SANDBOX/deadline-sync"
    # ^ invariant signal the fixture's CLI from the first scheduler sleep; the version probe passes through unchanged
    # ^ security the child sees only allow-listed variables => put the test rendezvous path into the fixture itself
    {
        printf 'sync=%q\n' "$SANDBOX/deadline-sync"
        cat <<'SH'
if [ "${1:-}" != --version ]; then
    for ((i=0; i<200; i++)); do
        if [ -f "$sync" ]; then break; fi
        sleep 0.1
    done
    [ -f "$sync" ] || exit 1
fi
SH
    } | llm_hook_wrap_standin || return 1
    local settings
    settings="$(cat <<'SH'
sleep() {
    if [ "${FUNCNAME[1]:-}" != llm_scan_schedule ]; then command sleep "$@"; return; fi
    : >"$LLM_TEST_SYNC" || return 1
    local tick
    for ((tick=0; tick<200; tick++)); do
        if [ -s "$LLM_SCAN_JOBS/job.1/status" ]; then
            SECONDS="$LLM_SCAN_DEADLINE"
            return 0
        fi
        command sleep 0.1
    done
    return 1
}
SH
)" && use_stubs "$settings" || return 1
    commit_cap deadline-edge
    assert_rc 1 "the completed finding blocks at the deadline break"
    assert_contains "$ERR" 'app.txt:1  T1592' "completion status was visible on the last tick"
    assert_not_contains "$ERR" 'LLM check skipped' "finished job is not timed out"
}

llm_hook_assert_pid_stopped() {
    local pid="$1" state
    if ! kill -0 "$pid" 2>/dev/null; then return 0; fi
    if [ "$TEST_IS_WINDOWS" -ne 1 ]; then
        state="$(ps -o stat= -p "$pid" 2>/dev/null)" || return 0
        if [[ $state == *Z* ]]; then return 0; fi
    fi
    fail "the signaled scan left a process running"
}

# ^ invariant marker holds worker or supervisor target and the active job PID; both are observed before TERM
llm_hook_interrupt_at() {
    local mode="$1" supervisor target child='' tries rc=0
    local ready="$SANDBOX/phase-ready-$mode"
    env --default-signal=TERM -i "${GSG_ENV[@]}" "${EXTRA_ENV[@]}" \
        "$TEST_RECORDED_BASH" "$SHARE/hooks/secret-scan" >"$SANDBOX/.out" 2>"$SANDBOX/.err" &
    # shellcheck disable=SC2031 # pid of the job started in this shell
    supervisor=$!
    for ((tries=0; tries<300; tries++)); do
        if [ -s "$ready" ] || ! kill -0 "$supervisor" 2>/dev/null; then break; fi
        sleep 0.1
    done
    target="$supervisor"
    if [ -s "$ready" ]; then
        if [ "$mode" = launch ]; then
            read -r target child <"$ready" || return 1
        else
            read -r child <"$ready" || return 1
        fi
    else
        fail "the hook never reached the $mode fixture"
    fi
    [[ $target =~ ^[1-9][0-9]*$ ]] || return 1
    if [[ $child =~ ^[1-9][0-9]*$ ]] && ! kill -0 "$child" 2>/dev/null; then
        fail "the $mode job exited before the signal"
    fi
    if ! kill -TERM "$target" 2>/dev/null; then
        fail "could not send TERM during $mode"
        kill -TERM "$supervisor" 2>/dev/null || :
    fi
    for ((tries=0; tries<200; tries++)); do
        if ! kill -0 "$supervisor" 2>/dev/null; then break; fi
        sleep 0.1
    done
    if kill -0 "$supervisor" 2>/dev/null; then
        fail "the interrupted hook exceeded the cleanup bound"
        kill -KILL "$supervisor" 2>/dev/null || :
    fi
    wait "$supervisor" 2>/dev/null || rc=$?
    assert_eq "$rc" 143 "hook exits for TERM"
    if [[ $child =~ ^[1-9][0-9]*$ ]]; then llm_hook_assert_pid_stopped "$child"; fi
    llm_hook_no_children
}

test_term_during_the_version_probe_cleans_before_writing_state() {
    llm_hook_begin && claude_standin_scenario clean && stage_file app.txt hello || return 1
    {
        printf 'ready=%q\n' "$SANDBOX/phase-ready-version"
        cat <<'SH'
if [ "${1:-}" = --version ]; then
    printf '%s\n' "$$" >"$ready" || exit 1
    for ((i=0; i<300; i++)); do sleep 0.1; done
    exit 1
fi
SH
    } | llm_hook_wrap_standin || return 1
    local settings
    settings="$(cat <<'SH'
mv() {
    if [[ ${!#} == */llm-scan.last ]]; then
        if [ -d "$work" ]; then
            builtin printf 'present\n' >"$LLM_TEST_ORDER"
        else
            builtin printf 'removed\n' >"$LLM_TEST_ORDER"
        fi
    fi
    command mv "$@"
}
SH
)" && use_stubs "$settings" || return 1
    set_env "LLM_TEST_ORDER=$SANDBOX/cleanup-order"
    llm_hook_interrupt_at version
    assert_eq "$(llm_hook_starts)" 0 "the version interruption prevents dispatch"
    if [ -f "$SANDBOX/cleanup-order" ]; then
        assert_eq "$(<"$SANDBOX/cleanup-order")" removed "work directory removed before the stopped outcome write"
    else
        fail "the stopped outcome never reached the state writer"
    fi
}

test_term_during_a_slow_launch_reaps_the_job_after_pid_handoff() {
    llm_hook_begin && claude_standin_scenario clean delay=90 && stage_file app.txt hello || return 1
    local settings
    settings="$(cat <<'SH'
printf() {
    if [[ ${1:-} == -v && ${2:-} == LLM_RUN_PID && ${FUNCNAME[2]:-} == llm_run_spawn && ${FUNCNAME[4]:-} == llm_scan_start_chunk ]]; then
        local tick
        builtin printf '%s %s\n' "$BASHPID" "$4" >"$LLM_TEST_READY" || return 1
        for ((tick=0; tick<100; tick++)); do
            if [ "$LLM_SCAN_LAUNCH_SIGNAL" != 0 ]; then break; fi
            command sleep 0.1
        done
    fi
    builtin printf "$@"
}
SH
)" && use_stubs "$settings" || return 1
    set_env "LLM_TEST_READY=$SANDBOX/phase-ready-launch"
    llm_hook_interrupt_at launch
}

run_file_tests
