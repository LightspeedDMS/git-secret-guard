#!/usr/bin/env bash
# shellcheck source=tests/support/lib.sh disable=SC2016
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/lifecycle.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lifecycle.sh"
# shellcheck source=tests/support/gitup_windows.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/gitup_windows.sh"

# ^ coupled the safety nets of the Windows upgrade tests (path and never-start guards, certificate hygiene); a self-test of the harness gitup_windows.sh
# ^ invariant the entries at the root of the file system when this file was loaded (on Git Bash the Git for Windows install); the last test compares them
WU_ROOT_NAMES="$(wu_names /)"

wu_store_counts() {
    "$TEST_SYSTEM32/WindowsPowerShell/v1.0/powershell.exe" -NoProfile -Command '
        $s = "CN=GSG Test Signer"
        $n = 0
        foreach ($st in "My", "CA", "Root", "TrustedPublisher") { $n += @(Get-ChildItem "Cert:\CurrentUser\$st" | Where-Object { $_.Subject -eq $s }).Count }
        "certs=$n keys=" + @(Get-ChildItem "$env:APPDATA\Microsoft\Crypto\Keys" -Force).Count' | tr -d '\r'
}

test_building_the_signed_stand_in_leaves_no_certificate_and_no_key_behind() {
    wu_need_windows_runner
    wu_with_cert_lock stand_in_build_check
}

# ^ invariant runs under wu_with_cert_lock; no other test file writes the certificate store or the key directory during the counts and the cache move
stand_in_build_check() {
    local cache before after key
    wu_need_user_key_store || return 1
    cache="$(wu_standin_cache)" || return 1
    wu_build_standin_unlocked || return 1
    before="$(wu_store_counts)"
    mv -- "$cache" "$cache.aside" || return 1
    rm -f -- "$SANDBOX/standin/key.name" || return 1
    wu_build_standin_unlocked
    after="$(wu_store_counts)"
    rm -f -- "$cache.aside"/standin.exe "$cache.aside"/standin-unsigned.exe
    rmdir -- "$cache.aside"
    assert_file "$cache/standin.exe" "the stand-in was built again"
    key="$(<"$SANDBOX/standin/key.name")" || return 1
    [ -n "$key" ] || fail "the build recorded no file name for its own key" || return 1
    assert_eq "$(wu_key_files_named "$key")" 0 "the key file of the stand-in is gone; the Keys directory is shared with other processes, so it is not counted as a whole"
    assert_eq "${after%% keys=*}" "${before%% keys=*}" "the user's stores hold the same certificates as before"
    assert_contains "$before" "certs=0" "and none of ours"
}

test_the_certificate_lock_admits_one_holder_and_clears_a_dead_holders_lock() {
    local dead
    WU_CERT_LOCK="$SANDBOX/cert-lock"
    wu_with_cert_lock test -d "$WU_CERT_LOCK" || fail "the lock directory exists while the command runs" || return 1
    assert_no_file "$WU_CERT_LOCK" "the lock is released when the command ends"
    if wu_with_cert_lock false; then fail "the status of the command is passed on"; return 1; fi
    assert_no_file "$WU_CERT_LOCK" "and released when the command fails"
    mkdir -- "$WU_CERT_LOCK" && printf '%s\n' "$$" >"$WU_CERT_LOCK/pid" || return 1
    if WU_CERT_LOCK_WAIT=1 wu_with_cert_lock true; then fail "a live holder's lock was taken over"; return 1; fi
    assert_file "$WU_CERT_LOCK/pid" "a refused run leaves the live holder's lock alone"
    true &
    dead=$!
    wait "$dead"
    printf '%s\n' "$dead" >"$WU_CERT_LOCK/pid" || return 1
    wu_with_cert_lock true || fail "a dead holder's lock was not taken over" || return 1
    assert_no_file "$WU_CERT_LOCK" "taken over and released"
}

lock_owner_is_this_shell() { [ "$(cat -- "$WU_CERT_LOCK/pid")" = "$BASHPID" ]; }

test_the_certificate_lock_names_the_subshell_releases_on_exit_and_clears_a_pidless_lock() {
    local rc
    WU_CERT_LOCK="$SANDBOX/cert-lock"
    wu_with_cert_lock lock_owner_is_this_shell || fail "the owner is the subshell of the test (BASHPID), not the file shell" || return 1
    (wu_with_cert_lock exit 3)
    rc=$?
    assert_eq "$rc" 3 "a command that ends the subshell passes its status on"
    assert_no_file "$WU_CERT_LOCK" "and the lock is released by the exit trap"
    mkdir -- "$WU_CERT_LOCK" || return 1
    if WU_CERT_LOCK_WAIT=1 wu_with_cert_lock true; then fail "a young lock without a pid file was taken over"; return 1; fi
    touch -t 201001010000 -- "$WU_CERT_LOCK" || return 1
    wu_with_cert_lock true || fail "an old lock without a pid file was not taken over" || return 1
    assert_no_file "$WU_CERT_LOCK" "taken over and released"
}

probe_answers() { printf '%s\n' "$PROBE_ANSWER"; }
probe_fails() { return 3; }

# ^ invariant key_store_check_with PROBE runs wu_need_user_key_store in a subshell, a skip ends only the subshell, and prints rc and skip reason or none
key_store_check_with() {
    local rc reason="none"
    rm -f -- "$SANDBOX/.skip"
    (WU_DPAPI_PROBE="$1" wu_need_user_key_store 2>"$SANDBOX/key-store.err")
    rc=$?
    if [ -f "$SANDBOX/.skip" ]; then reason="$(<"$SANDBOX/.skip")"; rm -f -- "$SANDBOX/.skip"; fi
    printf '%s %s\n' "$rc" "$reason"
}

test_a_denied_user_dpapi_skips_the_test_with_the_key_based_ssh_reason() {
    PROBE_ANSWER="denied"
    assert_eq "$(key_store_check_with probe_answers)" \
        "0 user DPAPI unavailable in this logon session (key-based SSH); the signed stand-in cannot be built" "denied skips with that reason"
}

test_a_working_user_dpapi_lets_the_test_go_on() {
    PROBE_ANSWER=$'ok\r'
    assert_eq "$(key_store_check_with probe_answers)" "0 none" "ok (with a CR) returns 0 without a skip"
}

test_any_other_dpapi_answer_or_a_failing_probe_fails_and_never_skips() {
    local p out
    for p in "probe_answers|error 0x8007000E" "probe_answers|whatever" $'probe_answers|ok\nextra' "probe_answers|" probe_fails probe_does_not_exist; do
        PROBE_ANSWER="${p#*|}"
        [ "$PROBE_ANSWER" != "$p" ] || PROBE_ANSWER=""
        out="$(key_store_check_with "${p%%|*}")"
        case "$out" in
            "0 "*) fail "[$p] ended with rc 0 or a skip: [$out]"; return 1 ;;
            *" none") ;;
            *) fail "[$p] skipped: [$out]"; return 1 ;;
        esac
        assert_contains "$(<"$SANDBOX/key-store.err")" "user DPAPI" "[$p] says why on stderr"
    done
}

test_the_certificate_sweep_removes_what_an_aborted_build_leaves() {
    if [ "$TEST_IS_WINDOWS" -ne 1 ]; then skip_test "uses the Windows certificate stores"; fi
    wu_with_cert_lock sweep_check
}

# ^ invariant runs under wu_with_cert_lock; a build in another test file would show as a certificate or key in the first count
sweep_check() {
    local before="" planted="" after="" key="" key_path="" planted_key_files="" after_key_files="" rc=0
    before="$(wu_store_counts)" || rc=1
    key_path="$(cygpath -w "$SANDBOX/planted.key")" || rc=1
    if [ "$rc" -eq 0 ]; then wu_plant_signer_cert "$key_path" || rc=1; fi
    if [ "$rc" -eq 0 ]; then key="$(<"$SANDBOX/planted.key")" || rc=1; fi
    planted="$(wu_store_counts)" || rc=1
    if [ -n "$key" ]; then planted_key_files="$(wu_key_files_named "$key")" || rc=1; fi
    wu_sweep_signer_certs || rc=1
    after="$(wu_store_counts)" || rc=1
    if [ -n "$key" ]; then after_key_files="$(wu_key_files_named "$key")" || rc=1; fi
    "$TEST_SYSTEM32/WindowsPowerShell/v1.0/powershell.exe" -NoProfile -Command '
        foreach ($st in "My", "CA") { foreach ($x in @(Get-ChildItem "Cert:\CurrentUser\$st" | Where-Object { $_.Subject -eq "CN=GSG Test Signer" })) { Remove-Item -LiteralPath ("Cert:\CurrentUser\$st\" + $x.Thumbprint) -DeleteKey -Force } }' || rc=1
    if [ "$rc" -ne 0 ] || [ -z "$key" ] || [ -z "$before" ] || [ -z "$planted" ] || [ -z "$after" ]; then
        fail "a step of the sweep check failed or left an empty result (rc $rc, key [$key])"
        return 1
    fi
    assert_not_contains "$planted" "certs=0" "the planted certificate is in the stores"
    assert_eq "$planted_key_files" 1 "the planted key file is in the key directory before the sweep"
    assert_eq "$after_key_files" 0 "the sweep removed the planted key file"
    assert_eq "${after%% keys=*}" "${before%% keys=*}" "the sweep removed the planted certificates; the Keys directory is not counted as a whole"
}

test_the_tools_cache_check_wants_the_installer_named_by_the_lock_not_any_installer() {
    local d="$SANDBOX/cache-check" t
    if [ "$TEST_IS_WINDOWS" -ne 1 ]; then skip_test "the check lists the Windows tool set"; fi
    mkdir -p -- "$d" || return 1
    for t in jq trufflehog betterleaks; do printf '#!/bin/sh\n' >"$d/$t.exe" && chmod 755 "$d/$t.exe" || return 1; done
    : >"$d/Git-2.55.0.1-64-bit.exe"
    run_cap bash "$GSG_PROJECT/tests/fetch-test-tools.sh" --check "$d"
    assert_rc 3 "an older installer in the cache does not satisfy the pin"
    assert_contains "$OUT$ERR" "Git-2.56.0.4-64-bit.exe" "the missing pinned file is named"
    : >"$d/Git-2.56.0.4-64-bit.exe"
    run_cap bash "$GSG_PROJECT/tests/fetch-test-tools.sh" --check "$d"
    assert_rc 0 "the pinned name satisfies it"
}

test_the_start_path_denylist_accepts_the_runner_and_refuses_known_extra_ways_to_start_a_program() {
    local f="$SANDBOX/guard.ps1" line
    wu_runner_starts_only_through_the_shadowed_calls "$GSG_PROJECT/bin/gsg-gitup.ps1" || fail "the product runner passes its own guard"
    for line in 'Microsoft.PowerShell.Management\Start-Process @params' '[System.Diagnostics.Process]::Start($path)' '& $path /VERYSILENT' 'Invoke-Item $path' 'Start-Process -FilePath x'; do
        cp -- "$GSG_PROJECT/bin/gsg-gitup.ps1" "$f" || return 1
        printf '%s\n' "$line" >>"$f"
        if wu_runner_starts_only_through_the_shadowed_calls "$f"; then fail "the guard accepted an extra start path: $line"; fi
    done
}

test_the_shadow_wrapper_fails_closed_for_an_unknown_mode_and_for_a_never_start_test() {
    wu_need_windows_runner
    wu_prepare_handoff machine || return 1
    wu_runner_shadow bogus "$WU_STATE_HANDOFF"
    assert_rc 15 "an unknown mode ends in a start failure, not in a real start"
    assert_contains "$ERR" "unknown shadow mode bogus" "and names the mode"
    assert_eq "$(wu_installer_log)" "" "nothing ran"
    wu_prepare_handoff machine || return 1
    wu_shadow_script
    run_cap env -i "${GSG_ENV[@]}" "${EXTRA_ENV[@]}" GSG_TEST_NEVER_START=1 GSG_TEST_VERBLOG="$(cygpath -w "$WU_DIR/verbs.log")" GSG_TEST_RUNNER="$(cygpath -w "$WU_RT/bin/gsg-gitup.ps1")" \
        GSG_TEST_HANDOFF="$(cygpath -w "$WU_STATE_HANDOFF")" "$TEST_SYSTEM32/WindowsPowerShell/v1.0/powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "$(cygpath -w "$WU_DIR/shadow.ps1")" ok
    assert_rc 15 "mode ok under the never-start switch is refused inside the wrapper too"
    assert_eq "$(wu_installer_log)" "" "nothing ran"
}

test_a_broken_shadow_cannot_start_the_stand_in_when_execute_is_denied() {
    local inst pin standin_sha standin_size
    wu_need_windows_runner
    wu_prepare_handoff machine || return 1
    inst="$WU_HANDOFF_DIR/Git-2.56.0.4-64-bit.exe"
    standin_sha="$(sha256sum -- "$SANDBOX/standin/standin.exe" | cut -d' ' -f1)"
    standin_size="$(stat -c %s -- "$SANDBOX/standin/standin.exe")"
    pin="$(awk '$1 == "git-for-windows" && $3 == "windows_amd64" { print $4 }' "$GSG_PROJECT/tools.lock")"
    assert_eq "$(sha256sum -- "$inst" | cut -d' ' -f1)" "$standin_sha" "the file under test is the stand-in" || return 1
    assert_eq "$(stat -c %s -- "$inst")" "$standin_size" "with the size of the stand-in" || return 1
    [ "$standin_sha" != "$pin" ] || { fail "the stand-in must never be the real asset"; return 1; }
    [ "$standin_size" -lt 1000000 ] || { fail "the stand-in is far smaller than the real asset"; return 1; }
    wu_runner_broken "$WU_STATE_HANDOFF"
    assert_eq "$(wu_installer_log)" "/VERYSILENT /NORESTART /NOCANCEL /SP-" "without the deny a broken shadow lets the stand-in start, which is the danger"
    rm -f -- "$WU_DIR/standin/installer.log"
    wu_prepare_handoff machine || return 1
    wu_deny_execute "$inst" || return 1
    wu_runner_broken "$WU_STATE_HANDOFF"
    assert_rc 15 "with execute denied the start fails"
    assert_eq "$(wu_installer_log)" "" "and nothing started"
    wu_allow_execute "$inst"
}

test_the_path_helpers_refuse_an_empty_or_outside_path_and_create_nothing() {
    local before after
    before="$(wu_names /)"
    assert_contains " $before" " usr " "the root listing names the root's own entries, not UNC hosts"
    WU_DIR=""
    if wu_sandbox_path "$WU_DIR/top" 2>/dev/null; then fail "an empty WU_DIR gave an accepted path"; fi
    if wu_sandbox_path "/tmp/outside" 2>/dev/null; then fail "a path outside the sandbox was accepted"; fi
    if wu_sandbox_path "$SANDBOX/a/../../outside" 2>/dev/null; then fail "a .. path was accepted"; fi
    wu_sandbox_path "$SANDBOX/inside/x" || fail "a path in the sandbox was refused"
    if wu_mklink "$WU_DIR/greal" "$WU_DIR/top" 2>/dev/null; then fail "wu_mklink accepted empty paths"; fi
    after="$(wu_names /)"
    assert_eq "$after" "$before" "nothing was created at the root"
}

test_the_stray_file_check_sees_a_new_entry_in_a_directory() {
    local d="$SANDBOX/names" before
    wu_sandbox_path "$d" || return 1
    mkdir -p -- "$d" && : >"$d/a" || return 1
    before="$(wu_names "$d")"
    : >"$d/stray" || return 1
    [ "$(wu_names "$d")" != "$before" ] || fail "a new entry went unseen"
}

# ^ security the Windows user Path is never written by a test; every CLI run of the suite gets the stand-in PowerShell from the base environment (#72)
# ^ invariant runs on every host, the seam and the stand-in are plain bash and sh; only the TEST_IS_WINDOWS branch calling them is Windows-only
test_the_windows_seam_adds_the_stand_in_root_to_the_base_environment_and_builds_the_stand_in() {
    local ps="$SANDBOX/root/windows/System32/WindowsPowerShell/v1.0/powershell.exe" before after
    before="${#GSG_ENV[@]}"
    sandbox_winpath_seam || return 1
    after="${#GSG_ENV[@]}"
    assert_eq "$((after - before))" 1 "one entry joins the base environment"
    assert_eq "${GSG_ENV[$((after - 1))]}" "GSG_WINPATH_ROOT=$SANDBOX/root" "and it is the stand-in root of this sandbox"
    [ -x "$ps" ] || { fail "no executable stand-in at $ps"; return 1; }
    run_cap "$ps" -NoProfile -ExecutionPolicy Bypass -File "C:\\x\\gsg-path.ps1" plan 'C:\a'
    assert_rc 2 "the stand-in refuses every call"
    assert_contains "$ERR" "the PowerShell stand-in of the test suite changes nothing" "and says why"
    assert_eq "$(<"$SANDBOX/xdg/powershell.log")" '-NoProfile -ExecutionPolicy Bypass -File C:\x\gsg-path.ps1 plan C:\a' "and logs the arguments it was given"
}

test_the_sandbox_and_the_lifecycle_start_take_the_stand_in_from_the_one_place() {
    local create begin
    create="$(declare -f sandbox_create)" begin="$(declare -f lc_begin)"
    assert_contains "$create" "sandbox_winpath_seam" "sandbox_create builds the seam for every sandbox on Windows"
    assert_contains "$begin" "winpath_standin_create" "lc_begin builds the stand-in again after it clears the sandbox"
    assert_not_contains "$begin" "GSG_WINPATH_ROOT" "and LC_ENV takes the variable from the base environment, not from a line of its own"
}

test_zz_nothing_was_created_at_the_root_of_the_file_system() {
    assert_eq "$(wu_names /)" "$WU_ROOT_NAMES" "no test of this file created an entry at the root (on Git Bash the Git for Windows install)"
}

run_file_tests
