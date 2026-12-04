#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2016
# ^ invariant bootstrap/install.ps1 in the Windows PowerShell of System32 against the stand-in origin of tests/bootstrap/bootstrap.sh; Windows only
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/bootstrap/bootstrap.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/bootstrap.sh"

BS_PS1="$GSG_PROJECT/bootstrap/install.ps1"

# ^ why Linux and macOS skip the file, not a run there; install.ps1 is the Windows route and needs Windows PowerShell and the .cmd of the stand-in
if [ "$TEST_IS_WINDOWS" -ne 1 ]; then FILE_SKIP_REASON="install.ps1 is the route of Windows; Linux, macOS and WSL use bootstrap/install.sh"; fi

# ^ invariant bs_winpath w|m VAR PATH sets VAR to cygpath -w or -m of PATH; a failed or empty conversion is a test failure naming PATH
bs_winpath() {
    local form="$1" var="$2" path="$3" got
    got="$(cygpath "-$form" "$path")" || got=""
    if [ -z "$got" ]; then
        fail "cygpath -$form [$path] did not convert"
        return 1
    fi
    printf -v "$var" '%s' "$got"
}

# ^ external native git and the .cmd get Windows paths; the origin is a plain path, a file:// URL of an MSYS path means nothing to them
bs_win_setup() {
    local url
    bs_setup || return 1
    bs_winpath m url "$BS_ORIGIN" || return 1
    BS_CO="$SANDBOX/winclone/git-secret-guard" BS_URL="$url"
    rm -rf -- "$SANDBOX/winclone"
}

# ^ invariant bs_ps file|iex runs install.ps1 as a file (RC is its exit code) or as text piped into Invoke-Expression in one session
# ^ invariant after iex the session prints LASTEXITCODE=<n>, HINT=<the variable after the run> and SESSION=alive, what irm | iex leaves the user with
# ^ security PowerShell's $HOME is the real profile => every run names the sandbox clone folder; an unresolved one stops the run before PowerShell starts
bs_ps() {
    local BS_ENV ps="$TEST_SYSTEM32/WindowsPowerShell/v1.0/powershell.exe" script co bash_w tmp_w home_w cmd_w
    mkdir -p -- "$SANDBOX/tmp" "$SANDBOX/home" || return 1
    bs_winpath w script "$BS_PS1" && bs_winpath w co "$BS_CO" && bs_winpath w bash_w "$BASH" || return 1
    bs_winpath w tmp_w "$SANDBOX/tmp" && bs_winpath w home_w "$SANDBOX/home" && bs_winpath w cmd_w "$TEST_SYSTEM32/cmd.exe" || return 1
    bs_env || return 1
    # ^ external env -i drops PATHEXT (git is not found), TMP, TEMP and USERPROFILE (GetTempPath falls back to the Windows folder, $HOME is empty) and ComSpec
    BS_ENV+=(GSG_CLONE_DIR="$co" BS_BASH="$bash_w" PATHEXT='.COM;.EXE;.BAT;.CMD' TMP="$tmp_w" TEMP="$tmp_w" USERPROFILE="$home_w"
        ComSpec="$cmd_w")
    case "$1" in
        file) run_cap env -i "${BS_ENV[@]}" "$ps" -NoProfile -ExecutionPolicy Bypass -File "$script" </dev/null ;;
        iex)
            run_cap env -i "${BS_ENV[@]}" BS_PS1_WIN="$script" "$ps" -NoProfile -ExecutionPolicy Bypass -Command \
                'Get-Content -Raw -LiteralPath $env:BS_PS1_WIN | Invoke-Expression; "LASTEXITCODE=$LASTEXITCODE"; "HINT=$env:GSG_INSTALL_HINT_FILE"; "SESSION=alive"' </dev/null
            ;;
        *)
            fail "bs_ps: unknown mode [$1]"
            return 1
            ;;
    esac
    # ^ external Windows PowerShell ends its lines with CRLF on a redirected stdout => OUT and ERR lose every CR before a test reads them
    OUT="${OUT//$'\r'/}" ERR="${ERR//$'\r'/}"
}

# ^ invariant install.ps1's temporary folder lies in the sandbox tmp (TMP) and is gone after the run; the stand-in wrote the hint path to BS_LOG.where
bs_assert_temp_in_sandbox() {
    local where="" tmp_m left
    bs_winpath m tmp_m "$SANDBOX/tmp" || return 1
    if [ -f "$BS_LOG.where" ]; then IFS= read -r where <"$BS_LOG.where" || :; fi
    where="${where%$'\r'}"
    case "$where" in
        "$tmp_m"/gsg-bootstrap.*/hint) ;;
        *) fail "the hint file lies in the sandbox tmp [$tmp_m]: got [$where]" ;;
    esac
    left="$(compgen -G "$SANDBOX/tmp/gsg-bootstrap.*")" || left=""
    assert_empty "$left" "no temporary folder of install.ps1 is left"
}

# ^ invariant bs_ps_mark [ENV...] loads install.ps1 without its last-line call and prints what Test-GsgMark says for a console and a redirected stdout
# ^ why the function with the redirect as an argument, not a captured run; a captured stdout is always redirected and hides the NO_COLOR branch
bs_ps_mark() {
    local ps="$TEST_SYSTEM32/WindowsPowerShell/v1.0/powershell.exe" script root
    bs_winpath w script "$BS_PS1" && bs_winpath w root "$(dirname "$TEST_SYSTEM32")" || return 1
    run_cap env -i SystemRoot="$root" PATH="$TEST_SYSTEM32" "$@" BS_PS1_WIN="$script" "$ps" -NoProfile -ExecutionPolicy Bypass -Command \
        '$b = Get-Content -Raw -LiteralPath $env:BS_PS1_WIN; $i = $b.LastIndexOf("Invoke-GsgBootstrap;"); if ($i -lt 0) { exit 9 }
         Invoke-Expression $b.Substring(0, $i); "console=$(Test-GsgMark $false) redirected=$(Test-GsgMark $true)"' </dev/null
    OUT="${OUT//$'\r'/}" ERR="${ERR//$'\r'/}"
}

# ^ coupled bootstrap/install.sh gsg_bs_terminal and lib/core/common.sh ui_decide; NO_COLOR set turns the mark off there too
test_the_ps1_mark_needs_a_console_and_an_empty_no_color() {
    bs_ps_mark || return 1
    assert_rc 0 "the body loads"
    assert_eq "$OUT" "console=True redirected=False" "the mark only at a console"
    bs_ps_mark NO_COLOR=1 || return 1
    assert_rc 0 "the body loads with NO_COLOR"
    assert_eq "$OUT" "console=False redirected=False" "NO_COLOR turns the mark off at a console too"
}

test_a_first_run_through_the_cmd_installs_with_auto_update_and_exits_0() {
    bs_win_setup || return 1
    bs_ps file || return 1
    assert_rc 0 "install.ps1 as a file"
    bs_assert_clone_at "$BS_CO" v1.0.0
    assert_eq "$(grep '^run ' "$BS_LOG")" "$(printf '%s\n' 'run install --auto-update' 'run status' 'run doctor')" "install --auto-update, status, doctor"
    assert_contains "$(bs_log)" "hint set" "install got the hint file name"
    assert_contains "$(bs_log)" "version 1.0.0" "the stand-in started by the .cmd finds the VERSION of its clone"
    bs_assert_temp_in_sandbox || return 1
    # ^ why no mark in captured output, not the console's; PowerShell 5.1 wrote U+2705 as ? there, and plain output is byte-stable
    assert_eq "$(grep -c '^git-secret-guard 1\.0\.0 is installed and scans every commit (clone: ' <<<"$OUT")" 1 "one plain success line"
    assert_not_contains "$OUT" "✅" "no icon when stdout is redirected"
    assert_not_contains "$OUT" "? git-secret-guard" "no icon the console code page turned into ?"
    assert_not_contains "$OUT" "did not finish this run" "no note of an unfinished --auto-update run"
    assert_not_contains "$OUT$ERR" "Join-Path" "PowerShell's HOME is the sandbox home, no Join-Path error"
    assert_not_contains "$OUT$ERR" "Cannot bind argument" "no parameter binding error"
    assert_not_contains "$OUT$ERR" "Not a directory" "no error of the stand-in"
}

test_a_refused_auto_update_is_followed_by_one_plain_install() {
    bs_win_setup && bs_plan '1|auto-update cannot be set up here' 0 || return 1
    bs_ps file || return 1
    assert_rc 0 "the plain install succeeded"
    assert_eq "$(grep '^run install' "$BS_LOG")" "$(printf '%s\n' 'run install --auto-update' 'run install')" "one refused run, one plain install"
    assert_contains "$OUT" "install --auto-update did not finish (exit 1, see above); trying a plain install (no auto-update) once" "what the script knows"
    assert_not_contains "$OUT" "nothing was changed" "no false claim that nothing was changed"
    assert_contains "$OUT" "install --auto-update did not finish this run (see above); the auto-update line of status below shows whether auto-update is set up" \
        "status, not the script, says whether auto-update runs"
    assert_not_contains "$OUT" "auto-update is off" "the script claims no auto-update state"
    assert_not_contains "$OUT" "stays off" "the script claims no auto-update state"
}

# ^ why the plain run's follow-up has no --auto-update, not the first run's command; --auto-update did not finish for its own reason
test_two_refusals_print_the_plain_follow_up_command_and_exit_1() {
    local said="install stopped with exit 1 (the reason is above); once you have read it, run:"
    bs_win_setup && bs_plan '1|refused' '1|refused' || return 1
    bs_ps file || return 1
    assert_rc 1 "refused twice"
    assert_eq "$(grep -c '^run install' "$BS_LOG")" 2 "two install runs"
    assert_contains "$OUT" "git-secret-guard.cmd\" install"$'\n' "the plain follow-up command against the clone"
    assert_not_contains "$OUT" "git-secret-guard.cmd\" install --auto-update" "never the refused --auto-update"
    assert_contains "$OUT" "$said" "says only that install stopped"
    assert_not_contains "$OUT" "stays off" "the script claims no auto-update state"
    assert_not_contains "$OUT" "--replace-hooks-path" "no flag install did not record"
    assert_not_contains "$(bs_log)" "run status" "no status"
    bs_win_setup && bs_plan '1|refused' '1|refused|--replace-hooks-path' || return 1
    bs_ps file || return 1
    assert_rc 1 "refused twice, the plain run recorded a flag"
    assert_contains "$OUT" "git-secret-guard.cmd\" install --replace-hooks-path"$'\n' "the plain command with the flag of the plain run"
    assert_not_contains "$OUT" "git-secret-guard.cmd\" install --auto-update" "never the refused --auto-update, with the flag too"
    assert_contains "$OUT" "$said" "says only that install stopped, with the flag too"
    assert_not_contains "$OUT" "stays off" "the script claims no auto-update state, with the flag too"
}

test_a_refusal_that_records_a_flag_runs_install_once_and_names_the_flag() {
    bs_win_setup && bs_plan '1|refused|--replace-hooks-path' 0 || return 1
    bs_ps file || return 1
    assert_rc 1 "refused"
    assert_eq "$(grep -c '^run install' "$BS_LOG")" 1 "no plain retry"
    assert_contains "$OUT" "git-secret-guard.cmd\" install --auto-update --replace-hooks-path"$'\n' "the exact follow-up command"
    assert_not_contains "$OUT" "auto-update stays off" "auto-update was not given up"
}

test_exit_3_stops_at_once() {
    bs_win_setup && bs_plan '3|handed off' 0 || return 1
    bs_ps file || return 1
    assert_rc 3 "exit 3 is passed on"
    assert_eq "$(grep -c '^run install' "$BS_LOG")" 1 "no second install"
    assert_contains "$OUT" "finish the git upgrade" "says to finish the upgrade"
}

# ^ invariant under iex the script never exits; the session survives with LASTEXITCODE as the result and no hint variable left behind
test_under_invoke_expression_the_session_survives_with_the_result_in_lastexitcode() {
    local plan want
    for plan in '0:0' '1|refused|--upgrade-git:1' '3|handed off:3'; do
        want="${plan##*:}"
        bs_win_setup && bs_plan "${plan%:*}" 0 || return 1
        bs_ps iex || return 1
        assert_rc 0 "[$plan] powershell itself ends normally"
        assert_contains $'\n'"$OUT"$'\n' $'\n'"LASTEXITCODE=$want"$'\n' "[$plan] the result"
        assert_contains $'\n'"$OUT"$'\n' $'\nSESSION=alive\n' "[$plan] the session goes on after the script"
        assert_contains $'\n'"$OUT"$'\n' $'\nHINT=\n' "[$plan] GSG_INSTALL_HINT_FILE is not left in the session"
    done
}

run_file_tests
