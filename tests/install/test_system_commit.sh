#!/usr/bin/env bash
# ^ invariant install --system of #87; commits of an account through the system stanza alone (no per-user install), the real pinned scanners
# ^ why the real scanners, not stand-ins; the sole proof of a published generation scanning and blocking (accepted exception, docs/agents.md)
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/system.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/system.sh"
# shellcheck source=tests/support/claude_standin.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/claude_standin.sh"

# ^ invariant sys_real_fixture TOOL writes the archive of the real pinned TOOL and its lock line to $LC_FIX/lock.TOOL
sys_real_fixture() {
    local tool="$1" ver=3.99.2 plat dir tar sha bsha
    if [ "$tool" = betterleaks ]; then ver=1.9.0; fi
    plat="$(lc_platform "$tool")" && dir="$LC_FIX/real/$tool" && mkdir -p -- "$dir" || return 1
    ln -s -- "$(if [ "$tool" = trufflehog ]; then printf '%s' "$REAL_TRUFFLEHOG"; else printf '%s' "$REAL_BETTERLEAKS"; fi)" "$dir/$tool" || return 1
    tar="$LC_FIX/$(lc_asset_name "$tool" "$ver" "$plat")"
    tar -h -I 'gzip -1' -cf "$tar" -C "$dir" "$tool" && sha="$(sha256sum <"$tar")" && bsha="$(sha256sum <"$dir/$tool")" || return 1
    printf '%s %s %s %s %s\n' "$tool" "$ver" "$plat" "${sha%% *}" "${bsha%% *}" >"$LC_FIX/lock.$tool"
}

# ^ invariant replaces the fixture archives and lock with archives of the real pinned binaries => install verifies them as a download
# ^ perf both archives at once => gzip -1 of 60 MB costs one archive of wall time; the lock lines are joined in a fixed order
sys_real_fixtures() {
    local tool pid rc=0
    local -a pids=()
    for tool in trufflehog betterleaks; do
        sys_real_fixture "$tool" &
        pids+=("$!")
    done
    for pid in "${pids[@]}"; do wait "$pid" || rc=1; done
    [ "$rc" -eq 0 ] && cat -- "$LC_FIX/lock.trufflehog" "$LC_FIX/lock.betterleaks" >"$LC_FIX/fixture.lock" && rm -f -- "$LC_FIX"/lock.*
}

sys_standin_starts() { (shopt -s nullglob && set -- "$CLAUDE_STANDIN_LOG"/*.stdin && printf '%s' "$#"); }

# ^ invariant D3 and D5 of #87; the account's global config switches commit-msg off; the caller plants the findings record the hook's recheck reads
# ^ why GIT_CONFIG_GLOBAL dropped, not kept; the generation's settings record no global config => its recheck acts only for an account without one
sys_commit_recheck_env() {
    local e
    local -a keep=()
    for e in "${GSG_ENV[@]}"; do case "$e" in GIT_CONFIG_GLOBAL=*) ;; *) keep+=("$e") ;; esac; done
    GSG_ENV=("${keep[@]}")
    set_env GSG_SYSTEM_TEST_ROOT="$SYS_ROOT"
    cp -- "$SANDBOX/gitconfig" "$SANDBOX/home/.gitconfig" && gitx config --global hook.commit-msg.enabled false
}

test_commits_through_the_system_stanza_scan_block_and_show_the_llm_notice_per_account() {
    local token
    [ -x "$REAL_TRUFFLEHOG" ] || skip_test "trufflehog not found at $REAL_TRUFFLEHOG"
    [ -x "$REAL_BETTERLEAKS" ] || skip_test "betterleaks not found at $REAL_BETTERLEAKS"
    sys_begin && sys_real_fixtures || return 1
    gsgsys install --system
    assert_rc 0 "install --system with the real scanners" || return 1
    set_env GIT_CONFIG_NOSYSTEM=0 GIT_CONFIG_SYSTEM="$SYS_TARGET"
    claude_standin_install && claude_standin_scenario clean && rm -f -- "$SANDBOX/home/.local/state/git-secret-guard/llm-scan" || return 1
    set_env "PATH=$CLAUDE_STANDIN_DIR:$TEST_BASE_PATH"

    new_repo clean && stage_file src/ok.txt "nothing secret" || return 1
    commit_cap clean
    assert_rc 0 "a clean first commit of a new account passes through the system stanza"
    assert_contains "$ERR" "trufflehog 3.99.2 at commit-msg): no findings" "TruffleHog is left to commit-msg"
    assert_eq "$(printf '%s\n' "$ERR" | grep -c 'no findings')" 1 "one pass line: the stanza runs once per event"
    assert_contains "$ERR" "git-secret-guard: new LLM check" "the notice is shown"
    assert_eq "$(sys_standin_starts)" 0 "the notice starts no CLI"
    assert_contains "$(<"$SANDBOX/home/.local/state/git-secret-guard/llm-scan")" "notice_rev=$(notice_rev_current)" "the account records the notice"
    assert_contains "$(<"$SANDBOX/home/.local/state/git-secret-guard/llm-scan.last")" "outcome=notice" "and its outcome"

    SYS_FINDINGS="$SANDBOX/home/.local/state/git-secret-guard/findings"
    sys_commit_recheck_env || return 1
    stage_file src/leak.txt "aws_access_key_id = $(fake_aws_key)" || return 1
    commit_cap leak
    assert_rc 1 "a staged credential blocks at pre-commit"
    assert_contains "$ERR" "src/leak.txt" "names the file"
    assert_not_contains "$ERR" "at commit-msg" "D3: TruffleHog is not left to the switched-off commit-msg"
    no_leak "$(fake_aws_key)"
    gitx rm -q --cached src/leak.txt && rm -f -- src/leak.txt && gitx config --global --unset hook.commit-msg.enabled || return 1
    printf 'git-secret-guard findings 1\ntime 2026-01-01T00:00:00Z\nmachine\tsample\n' >"$SYS_FINDINGS" || return 1

    token="$(fake_github_token)"
    stage_file src/ok.txt "still nothing secret" || return 1
    run_cap gitx commit -q -m "deploy with $token"
    assert_rc 1 "a credential in the message blocks at commit-msg"
    assert_contains "$ERR" "potential secret(s) in the commit message" "by a finding in the message"
    no_leak "$token"
    assert_not_contains "$ERR" "still open" "D5: the pre-commit pass rechecks; no reminder once coverage is effective"
    assert_eq "$({ cat -- "$SYS_FINDINGS" 2>/dev/null || :; } | grep -c "^machine"$'\t')" 0 "D5: the record keeps no open problem"
}

run_file_tests "$@"
