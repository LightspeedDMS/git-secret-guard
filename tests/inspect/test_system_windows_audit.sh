#!/usr/bin/env bash
# shellcheck disable=SC2016 # every wsu body is single-quoted on purpose; the child expands it
# ^ invariant #190 status --system, doctor --system and the plain views on Windows; the workers run as the current account under the seam, no task
# ^ why the real tasks elsewhere, not here; tests/platform/windows-system-e2e.sh runs them on a throwaway machine
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/lifecycle.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lifecycle.sh"
# shellcheck source=tests/support/windows_system.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/windows_system.sh"

WSA_SID=S-1-5-21-1-2-3

row() { printf '  %-8s %s' "$1" "$2"; }

# ^ invariant the helper's read-only list of this machine; every line keeps the shape, SYSTEM is there, the disabled Guest account has its mark
test_the_account_list_of_windows_joins_accounts_and_profiles() {
    wsu 'win_helper accounts || { echo "$REPLY"; exit 1; }
        for l in "${WIN_OUT[@]}"; do
            gsg_re "$l" "$WIN_ACCT_LINE_RE" WIN_ACCT_LINE_RE || { echo "a line of another shape"; exit 1; }
            case "${BASH_REMATCH[1]}" in
                S-1-5-18) echo "system [${BASH_REMATCH[4]}]" ;;
                S-1-5-21-*-501) echo "guest [${BASH_REMATCH[4]}] ${BASH_REMATCH[3]}" ;;
            esac
        done'
    assert_rc 0 "the list"
    assert_contains "$OUT" "system [service]"
    assert_contains "$OUT" "guest [disabled,no-profile] -"
}

# ^ invariant wsa_accounts writes etc/accounts; alice has no config, bob clears the message event, carol is disabled, dave never signed in, eve lost her folder
wsa_accounts() {
    local a="$TEST_SANDBOX_MIXED/a"
    mkdir -p -- "$SANDBOX/a/alice" "$SANDBOX/a/bob/AppData/Local/Programs/Git/cmd" "$SANDBOX/a/carol" || return 1
    : >"$SANDBOX/a/bob/AppData/Local/Programs/Git/cmd/git.exe" || return 1
    printf '[hook "git-secret-guard"]\n\tevent =\n\tevent = pre-commit\n' >"$SANDBOX/a/bob/.gitconfig" || return 1
    printf 'account\t%s\t%s\t%s\t%s\n' S-1-5-18 SYSTEM C:/none service "$WSA_SID-1001" alice "$a/alice" - "$WSA_SID-1002" bob "$a/bob" profile-unloaded \
        "$WSA_SID-1003" carol "$a/carol" disabled,profile-unloaded "$WSA_SID-1004" dave - no-profile "$WSA_SID-1005" eve "$a/eve" profile-unloaded >"$SANDBOX/m/etc/accounts"
}

# ^ perf one install for the audit, the status rows and the plain views
test_status_and_doctor_system_report_the_machine_and_every_account() {
    local v id share r
    wsu_fixtures && wsa_accounts && v="$(<"$SANDBOX/src/VERSION")" || return 1
    id="$v.1" share="$SANDBOX/m/Program Files/git-secret-guard/releases/$v.1/share"
    wsu "$WSU_LIFE"'system_install_run'
    assert_rc 0 "install"
    wsu_account_cli "$share/bin/git-secret-guard" || return 1
    wsu "$WSU_LIFE"'GSG_SYSTEM_MODE=1; system_audit_run 1'
    assert_rc 2 "an account which could not be checked => exit 2"
    for r in "account SYSTEM (SID S-1-5-18): privileged, machine baseline only [service]" "account alice (SID $WSA_SID-1001): complete, no gap" \
        "account bob (SID $WSA_SID-1002): known gap [profile-unloaded]" "/a/bob/AppData/Local/Programs/Git/cmd/git: a git in the account's own folders; not run" \
        "account carol (SID $WSA_SID-1003): incomplete [disabled, profile-unloaded]" \
        "the account is disabled; Windows starts nothing as it" "account dave (SID $WSA_SID-1004): complete, no gap [no-profile]" \
        "account eve (SID $WSA_SID-1005): incomplete [profile-unloaded]" "/a/eve does not exist" "generation $id: runs as an ordinary account" \
        "summary: 6 accounts: 2 complete without a gap, 1 with a known gap, 2 incomplete, 1 privileged; snapshot saved"; do
        assert_contains "$OUT" "$r" "audit: $r"
    done
    printf 'account\t%s-1006\tfrank\t-\tno-profile\n' "$WSA_SID" >>"$SANDBOX/m/etc/accounts" || return 1
    wsu "$WSU_LIFE"'GSG_SYSTEM_MODE=1; system_status_run'
    assert_rc 0 "status --system; account rows never change the exit status"
    for r in "ok|event pre-commit: effective" "ok|event commit-msg: effective" "ok|command: ours, generation $id" "info|installed: version $v, generation $id" \
        "ok|account alice (SID $WSA_SID-1001): complete, no gap (audit " "WARNING|account bob (SID $WSA_SID-1002): known gap (audit " \
        "WARNING|account frank (SID $WSA_SID-1006): unknown (not in the audit of "; do
        assert_contains "$OUT" "$(row "${r%%|*}" "${r#*|}")" "status: ${r#*|}"
    done
    assert_contains "$OUT" "Git for Windows: git "
    assert_contains "$OUT" "\\share\\bin\\git-secret-guard.cmd\""
    sed -i 's/^git_binding=[^ ]*/git_binding=1.0/' "$SANDBOX/m/ProgramData/git-secret-guard/state" || return 1
    wsu "$WSU_LIFE"'GSG_SYSTEM_MODE=1; system_status_run'
    assert_contains "$OUT" "$(row WARNING "Git for Windows: changed since the install (git 1.0 then, git ")"
    assert_contains "$OUT" "run install --system --git \""
    wsu "$WSU_LIFE"'paths_init && status_run'
    assert_contains "$OUT" "$(row ok "installed: system generation $id (no per-user install)")" "plain status"
    assert_contains "$OUT" "$(row ok "command: the system command wins (generation $id)")" "plain status"
}

test_a_worker_that_could_not_run_gives_its_reason() {
    mkdir -p -- "$SANDBOX/w" || return 1
    wsu 'SYS_AUDIT_WORK="$1" SYS_AUDIT_REPOS=0 SYS_AUDIT_CLI=/none SYS_ACCT_UID=(S-1-5-21-1-2-3-1001) SYS_ACCT_HOME=(/) SYS_ACCT_ROWS=() SYS_ACCT_WHY=()
        win_run_as() { REPLY="the Windows check helper failed: the account has no batch logon right"; return "$WIN_RUN_FAILED"; }
        sys_audit_launch 0 && sys_audit_collect 0; echo "${SYS_ACCT_RESULT[0]}: ${SYS_ACCT_WHY[0]}"' "$SANDBOX/w"
    assert_eq "$OUT" "incomplete: the account has no batch logon right; run doctor --account-report as this account" "the reason"
}

run_file_tests
