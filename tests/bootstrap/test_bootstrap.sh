#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2016
# ^ invariant bootstrap/install.sh against the stand-in origin of tests/bootstrap/bootstrap.sh; offline, nothing outside the sandbox
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/bootstrap/bootstrap.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/bootstrap.sh"

BS_SCRIPT="$GSG_PROJECT/bootstrap/install.sh"
# ^ coupled bootstrap/install.sh names its one function this and calls it on its last line
BS_ENTRY=gsg_bootstrap_install

# ^ why Windows skips the file, not a run there; install.sh is the Linux, macOS and WSL route, Windows has install.ps1 (not run by this suite)
if [ "$TEST_IS_WINDOWS" -eq 1 ]; then FILE_SKIP_REASON="install.sh is the route of Linux, macOS and WSL; Windows uses bootstrap/install.ps1"; fi

# ^ invariant v1.1.0 is the newest valid tag; v9.9.9 has another VERSION, v7.0.0 is not on main, v2.0 is no x.y.z name, a commit on main follows v1.1.0
bs_scene() {
    bs_release 1.1.0 || return 1
    gitx -C "$BS_SRC" tag v9.9.9 && gitx -C "$BS_SRC" tag v2.0 || return 1
    gitx -C "$BS_SRC" checkout -q -b side && bs_release 7.0.0 && gitx -C "$BS_SRC" checkout -q main || return 1
    printf 'later\n' >"$BS_SRC/later.txt" && gitx -C "$BS_SRC" add -A && gitx -C "$BS_SRC" commit -q --no-verify -m "untagged work" || return 1
    gitx -C "$BS_SRC" push -q origin main side --tags
}

# ^ why setsid -w, not a plain run; the runner may own a terminal and /dev/tty must not open for a run meant to have none
# ^ why the suite's own bash by its path, not a PATH lookup; a test may give the run a PATH without bash
bs_run() {
    local BS_ENV
    bs_env
    run_cap env -i "${BS_ENV[@]}" "$TEST_SETSID" -w "$BASH" "${1:-$BS_SCRIPT}" </dev/null
}

test_a_first_run_clones_the_newest_release_installs_with_auto_update_and_checks_the_result() {
    local cfg
    bs_setup && bs_scene || return 1
    cfg="$(cat -- "$SANDBOX/gitconfig")" || return 1
    bs_run
    assert_rc 0 "a clean first run"
    bs_assert_clone_at "$BS_CO" v1.1.0
    assert_no_file "$BS_CO/later.txt" "the untagged commit after the tag is not checked out"
    assert_eq "$(bs_log)" "$(printf '%s\n' 'run install --auto-update' 'version 1.1.0' 'stdin eof' 'hint set' 'run status' 'version 1.1.0' 'run doctor' 'version 1.1.0')" \
        "install --auto-update once, no other flag, then status and doctor, all from the tag"
    assert_eq "$(grep -cxF "git-secret-guard 1.1.0 is installed and scans every commit (clone: $BS_CO)" <<<"$OUT")" 1 "one plain success line"
    assert_not_contains "$OUT$ERR" "✅" "no icon when stdout is not a terminal"
    assert_not_contains "$OUT$ERR" "[1/6]" "no progress without a terminal"
    assert_not_contains "$OUT$ERR" "did not finish this run" "no note of an unfinished --auto-update run"
    assert_eq "$(cat -- "$SANDBOX/gitconfig")" "$cfg" "the script never edits git config"
}

# ^ invariant bs_finish_in_pty ENV... runs gsg_bs_finish of the script with a pty as stdout (util-linux script) and ENV; OUT has CR removed
bs_finish_in_pty() {
    local part="$SANDBOX/body.sh" dir="$SANDBOX/fin" last cmd
    last="$(tail -n 1 "$BS_SCRIPT")" && head -c $(($(wc -c <"$BS_SCRIPT") - ${#last} - 1)) "$BS_SCRIPT" >"$part" || return 1
    mkdir -p -- "$dir" "$SANDBOX/home/.local/bin" && printf '1.2.3\n' >"$dir/VERSION" || return 1
    printf -v cmd '%q ' env -i HOME="$SANDBOX/home" PATH="$SANDBOX/home/.local/bin:$TEST_BASE_PATH" "$@" "$BASH" -c \
        'source "$1" && GSG_BS_DIR="$2" && gsg_bs_finish' _ "$part" "$dir"
    run_cap "$TEST_TIMEOUT" 20 script -qec "$cmd" /dev/null </dev/null
    OUT="${OUT//$'\r'/}"
}

# ^ invariant the icon only in terminal mode (stdout a terminal, NO_COLOR empty, TERM set and not dumb, UTF-8 charset); plain output is byte-stable
# ^ coupled lib/core/common.sh ui_decide, the same rule without CLICOLOR_FORCE
test_the_success_mark_is_printed_only_in_terminal_mode() {
    local plain v
    case "$(script --version 2>&1)" in *util-linux*) ;; *) skip_test "needs the script command of util-linux for a pty" ;; esac
    bs_setup || return 1
    plain="git-secret-guard 1.2.3 is installed and scans every commit (clone: $SANDBOX/fin)"
    bs_finish_in_pty TERM=xterm LANG=C.UTF-8 || return 1
    assert_rc 0 "terminal mode"
    assert_eq "$OUT" "✅ $plain" "the mark at a terminal"
    for v in "TERM=xterm LANG=C.UTF-8 NO_COLOR=1" "TERM=dumb LANG=C.UTF-8" "TERM=xterm LANG=C" "LANG=C.UTF-8"; do
        # shellcheck disable=SC2086 # the words of v are separate assignments
        bs_finish_in_pty $v || return 1
        assert_rc 0 "$v"
        assert_eq "$OUT" "$plain" "$v: the plain line, no mark"
    done
}

# ^ why the script says did not finish, not refused or nothing was changed; install --auto-update can exit 1 after changes (a failed enable of the update job)
# ^ why status's auto-update line, not on or off from the script; a plain install keeps a recorded auto-update (lib/autoupdate/install_timer.sh)
test_a_refused_auto_update_is_followed_by_one_plain_install() {
    local first mine
    for first in '--auto-update needs your systemd user manager, and it cannot be reached; nothing was changed' \
        'could not enable com.lightspeeddms.git-secret-guard.update (launchctl exit 125); the hook is installed and scanning'; do
        bs_setup || return 1
        bs_plan "1|$first" 0
        bs_run
        assert_rc 0 "the plain install succeeded"
        assert_eq "$(grep '^run install' "$BS_LOG")" "$(printf '%s\n' 'run install --auto-update' 'run install')" "one failed run, then one plain install"
        assert_contains "$ERR" "$first" "install's own message is shown"
        assert_contains "$ERR" "install --auto-update did not finish (exit 1, see above); trying a plain install (no auto-update) once" "what the script knows"
        assert_contains "$ERR" "install --auto-update did not finish this run (see above); the auto-update line of status below shows whether auto-update is set up" \
            "status, not the script, says whether auto-update runs"
        mine="$(printf '%s\n' "$OUT$ERR" | grep -i 'installer:\|auto-update is off\|stays off')" || mine=""
        assert_not_contains "$mine" "nothing was changed" "the script claims no unchanged state"
        assert_not_contains "$mine" "refused" "the script claims no refusal"
        assert_not_contains "$mine" "auto-update is off" "the script claims no auto-update state"
        assert_not_contains "$mine" "stays off" "the script claims no auto-update state"
        assert_contains "$OUT" "is installed and scans every commit" "still a success"
    done
}

# ^ invariant the flag comes from install's hint file alone; the stand-in's refusal text never names it
# ^ why one run, not a plain retry; the plain install would refuse the same way and ask the git question a second time
test_a_refusal_that_records_a_flag_runs_install_once_and_prints_the_command_with_that_flag() {
    local flag
    for flag in --replace-hooks-path --upgrade-git; do
        bs_setup || return 1
        bs_plan "1|git-secret-guard: refused, nothing was changed|$flag" 0
        bs_run
        assert_rc 1 "$flag: refused"
        assert_eq "$(grep '^run install' "$BS_LOG")" "run install --auto-update" "$flag: install ran once, no plain retry"
        assert_contains "$ERR" "$BS_CO/bin/git-secret-guard install --auto-update $flag" "$flag: the exact follow-up command against the clone"
        assert_contains "$ERR" "$BS_SUPPORT" "$flag: the support channel"
        assert_not_contains "$ERR" "named above" "$flag: no flag left for the reader to pick"
        assert_not_contains "$(bs_log)" "run status" "$flag: no status after a failed install"
        assert_not_contains "$OUT$ERR" "is installed and scans every commit" "$flag: no success line"
    done
}

# ^ why the follow-up of the plain run has no --auto-update, not the command of the first run; it would refuse again for its own reason (WSL without systemd)
test_a_refusal_of_both_runs_prints_the_plain_follow_up_command_without_auto_update() {
    local cmd
    bs_setup || return 1
    cmd="$BS_CO/bin/git-secret-guard install"
    bs_plan "1|refused for an auto-update reason" "1|git-secret-guard: refused again|--replace-hooks-path"
    bs_run
    assert_rc 1 "refused twice"
    assert_eq "$(grep -c '^run install' "$BS_LOG")" 2 "exactly two install runs"
    assert_eq "$(grep -c '^hint set$' "$BS_LOG")" 2 "each run gets the hint file name and no file left over"
    assert_contains "$ERR" $'\n'"    $cmd --replace-hooks-path"$'\n' "the plain command with the flag the plain install recorded"
    assert_not_contains "$ERR" "$cmd --auto-update" "never the refused --auto-update"
    assert_contains "$ERR" "install stopped with exit 1 (the reason is above); once you have read it, run:" "says only that install stopped"
    assert_not_contains "$ERR" "stays off" "the script claims no auto-update state"
    bs_setup || return 1
    bs_plan "1|refused for another reason" "1|refused for another reason"
    bs_run
    assert_rc 1 "refused twice without a flag recorded"
    assert_contains "$ERR" $'\n'"    $cmd"$'\n' "the plain command without a flag"
    assert_not_contains "$ERR" "$cmd --auto-update" "never the refused --auto-update"
    assert_not_contains "$ERR" "--replace-hooks-path" "no flag install did not record"
    assert_not_contains "$ERR" "--upgrade-git" "no flag install did not record"
}

test_exit_3_stops_at_once_with_no_second_install() {
    bs_setup || return 1
    bs_plan '3|git upgrade handed off' 0
    bs_run
    assert_rc 3 "exit 3 is passed on"
    assert_eq "$(grep -c '^run install' "$BS_LOG")" 1 "no second install"
    assert_not_contains "$(bs_log)" "run status" "no status"
    assert_contains "$ERR" "finish the git upgrade" "says to finish the upgrade"
    assert_contains "$ERR" "run the one-line installer again" "and to run it again"
}

test_a_failing_status_fails_the_run_and_a_failing_doctor_only_warns() {
    bs_setup || return 1
    set_env BS_STATUS_RC=1
    bs_run
    assert_rc 1 "status failed"
    assert_not_contains "$(bs_log)" "run doctor" "no doctor after a failed status"
    assert_not_contains "$OUT$ERR" "is installed and scans every commit" "no success line"
    EXTRA_ENV=()
    bs_setup || return 1
    set_env BS_DOCTOR_RC=1
    bs_run
    assert_rc 0 "a doctor problem is a warning"
    assert_contains "$ERR" "warning" "the warning"
    assert_contains "$ERR" "$BS_SUMMARY" "with doctor's summary line"
    assert_contains "$OUT" "is installed and scans every commit" "the success line"
}

test_a_clone_one_release_behind_is_fast_forwarded_and_installed_again() {
    local before
    bs_setup || return 1
    bs_run
    assert_rc 0 "the first run"
    bs_assert_clone_at "$BS_CO" v1.0.0
    bs_release 1.1.0 && bs_publish || return 1
    printf 'untracked\n' >"$BS_CO/untracked.txt" || return 1
    before="$(gitx -C "$BS_CO" rev-parse HEAD)" || return 1
    : >"$BS_LOG" || return 1
    bs_run
    assert_rc 0 "the second run"
    bs_assert_clone_at "$BS_CO" v1.1.0
    assert_eq "$(gitx -C "$BS_CO" rev-parse HEAD^)" "$before" "a fast-forward from the old tag, no merge commit"
    assert_contains "$(bs_log)" "version 1.1.0" "install ran from the new tag"
    assert_file "$BS_CO/untracked.txt" "an untracked file is left alone"
}

test_a_clone_already_at_the_newest_release_installs_again_and_stays() {
    bs_setup || return 1
    bs_run && bs_run
    assert_rc 0 "the second run with nothing newer"
    bs_assert_clone_at "$BS_CO" v1.0.0
    assert_eq "$(grep -c '^run install' "$BS_LOG")" 2 "install ran on each run"
}

bs_snapshot() {
    (cd -- "$BS_CO" && find . -path ./.git/logs -prune -o -print | LC_ALL=C sort) || return 1
    if [ -d "$BS_CO/.git" ]; then gitx -C "$BS_CO" for-each-ref 2>&1 && gitx -C "$BS_CO" rev-parse HEAD 2>&1 && gitx -C "$BS_CO" config -l --local 2>&1; fi
}

# ^ invariant every refusal of the clone step comes before any change => the folder, its refs and files are as they were and install never ran
bs_assert_refused_unchanged() {
    local label="$1" snap="$2"
    assert_rc 1 "$label: refused"
    assert_contains "$ERR" "$BS_CO" "$label: the folder is named"
    assert_eq "$(bs_snapshot)" "$snap" "$label: nothing changed"
    assert_no_file "$BS_LOG" "$label: install never ran"
}

test_a_folder_that_is_not_a_clone_is_refused_before_any_change() {
    local snap
    bs_setup && mkdir -p -- "$BS_CO" && printf 'mine\n' >"$BS_CO/notes.txt" || return 1
    snap="$(bs_snapshot)" || return 1
    bs_run
    bs_assert_refused_unchanged "a folder with files" "$snap"
    rm -rf -- "$BS_CO" && printf 'a file\n' >"$BS_CO" || return 1
    bs_run
    assert_rc 1 "a file at the clone path"
    assert_contains "$ERR" "$BS_CO" "the file is named"
    assert_eq "$(cat -- "$BS_CO")" "a file" "the file is unchanged"
    assert_no_file "$BS_LOG" "install never ran"
}

test_a_clone_of_another_repository_is_refused_before_any_change() {
    local snap
    bs_setup || return 1
    gitx init -q --bare "$SANDBOX/other.git" && gitx clone -q "$BS_ORIGIN" "$SANDBOX/other-src" && gitx -C "$SANDBOX/other-src" push -q "$SANDBOX/other.git" main || return 1
    mkdir -p -- "${BS_CO%/*}" && gitx clone -q "file://$SANDBOX/other.git" "$BS_CO" || return 1
    snap="$(bs_snapshot)" || return 1
    bs_run
    bs_assert_refused_unchanged "a clone whose origin is another repository" "$snap"
    assert_contains "$ERR" "file://$SANDBOX/other.git" "the other origin is named"
}

test_a_clone_of_ours_that_update_would_skip_is_refused_before_any_change() {
    local snap
    bs_setup && bs_run || return 1
    bs_release 1.1.0 && bs_publish || return 1
    rm -f -- "$BS_LOG" || return 1
    printf 'edit\n' >>"$BS_CO/VERSION" || return 1
    snap="$(bs_snapshot)" || return 1
    bs_run
    bs_assert_refused_unchanged "a tracked file changed" "$snap"
    gitx -C "$BS_CO" checkout -q -- VERSION && gitx -C "$BS_CO" checkout -q -b topic || return 1
    snap="$(bs_snapshot)" || return 1
    bs_run
    bs_assert_refused_unchanged "not on main" "$snap"
    assert_contains "$ERR" "main" "the reason names main"
}

test_an_origin_without_a_valid_release_is_refused_and_nothing_runs() {
    bs_setup || return 1
    gitx -C "$BS_ORIGIN" tag -d v1.0.0 >/dev/null && gitx -C "$BS_ORIGIN" tag v1.0 main || return 1
    bs_run
    assert_rc 1 "no release tag"
    assert_contains "$ERR" "release" "the reason"
    assert_no_file "$BS_LOG" "install never ran"
    assert_no_file "$BS_CO" "the clone this run made is removed again"
    mkdir -p -- "$BS_CO" || return 1
    bs_run
    assert_rc 1 "no release tag, an empty folder at the clone path"
    assert_file "$BS_CO" "the empty folder found there stays"
    assert_empty "$(ls -A -- "$BS_CO")" "and is empty again, .git of the clone included"
    assert_no_file "$BS_LOG" "install never ran"
}

# ^ coupled lib/autoupdate/autoupdate.sh autoupdate_tags_sized; a VERSION blob of exactly X.Y.Z and one newline, nothing else
test_a_tag_whose_version_file_is_not_exactly_the_version_and_a_newline_is_no_release() {
    local body
    for body in '1.1.0' $'1.1.0\r\n' $'1.1.0\n\n' $'1.1.0 \n'; do
        bs_setup || return 1
        printf '%s' "$body" >"$BS_SRC/VERSION" || return 1
        gitx -C "$BS_SRC" add -A && gitx -C "$BS_SRC" commit -q --no-verify -m odd && gitx -C "$BS_SRC" tag -a v1.1.0 -m v1.1.0 && bs_publish || return 1
        bs_run
        assert_rc 0 "VERSION $(printf '%q' "$body"): the run goes on with the valid tag"
        bs_assert_clone_at "$BS_CO" v1.0.0
    done
}

# ^ invariant GIT_STOP names a git subcommand; for it the wrapper sends TERM to the script and fails, the real git runs every other one
bs_git_stopper() {
    mkdir -p -- "$SANDBOX/stopgit" || return 1
    printf '#!/bin/sh\nif [ "$1" = "$GIT_STOP" ] || [ "$3" = "$GIT_STOP" ]; then kill -TERM "$PPID"; exit 1; fi\nexec %q "$@"\n' "$GIT" >"$SANDBOX/stopgit/git" &&
        chmod 755 "$SANDBOX/stopgit/git"
}

test_a_signal_removes_a_clone_this_run_started_and_keeps_one_it_found() {
    bs_setup && bs_git_stopper || return 1
    set_env PATH="$SANDBOX/stopgit:$TEST_BASE_PATH" GIT_STOP=reset
    bs_run
    assert_rc 143 "TERM between the clone and its reset"
    assert_no_file "$BS_CO" "the half made clone is removed"
    mkdir -p -- "$BS_CO" || return 1
    bs_run
    assert_rc 143 "TERM, an empty folder at the clone path"
    assert_empty "$(ls -A -- "$BS_CO")" "the empty folder is emptied again"
    rmdir -- "$BS_CO" || return 1
    EXTRA_ENV=()
    bs_run
    assert_rc 0 "a full first run"
    bs_release 1.1.0 && bs_publish && rm -f -- "$BS_LOG" || return 1
    set_env PATH="$SANDBOX/stopgit:$TEST_BASE_PATH" GIT_STOP=merge
    bs_run
    assert_rc 143 "TERM during the update of a clone the run found"
    bs_assert_clone_at "$BS_CO" v1.0.0
    assert_no_file "$BS_LOG" "install never ran"
}

test_no_git_on_path_is_refused_with_a_reason() {
    bs_setup && mkdir -p -- "$SANDBOX/nogit" || return 1
    set_env PATH="$SANDBOX/nogit"
    bs_run
    assert_rc 1 "no git"
    assert_contains "$ERR" "git" "the reason names git"
    assert_no_file "$BS_CO" "nothing cloned"
}

test_the_clone_folder_can_be_moved_with_gsg_clone_dir() {
    bs_setup || return 1
    set_env GSG_CLONE_DIR="$SANDBOX/elsewhere/gsg"
    bs_run
    assert_rc 0 "a run with GSG_CLONE_DIR"
    bs_assert_clone_at "$SANDBOX/elsewhere/gsg" v1.0.0
    assert_no_file "$BS_CO" "the default folder is not used"
}

# ^ invariant every cut of the download runs nothing; the body is one function, called on the last line alone
test_a_cut_download_runs_nothing() {
    local size cut part="$SANDBOX/cut.sh" last
    bs_setup || return 1
    size="$(wc -c <"$BS_SCRIPT")" || return 1
    last="$(tail -n 1 "$BS_SCRIPT")" || return 1
    assert_eq "$last" "$BS_ENTRY" "the last line is the bare call of the one function"
    for cut in 1 10 20 30 40 50 60 70 80 90 99; do
        head -c $((size * cut / 100)) "$BS_SCRIPT" >"$part" || return 1
        bs_run "$part"
        assert_no_file "$BS_LOG" "cut at $cut%: install never ran"
        assert_no_file "$BS_CO" "cut at $cut%: nothing cloned"
    done
    head -c $((size - ${#last} - 1)) "$BS_SCRIPT" >"$part" || return 1
    bs_run "$part"
    assert_no_file "$BS_LOG" "all but the last line: install never ran"
    assert_no_file "$BS_CO" "all but the last line: nothing cloned"
}

# ^ invariant with curl | bash stdin is the script => install reads no byte of it, and a line after the call never runs
test_a_piped_run_gives_install_no_byte_of_the_script() {
    local BS_ENV
    bs_setup || return 1
    bs_env
    run_cap env -i "${BS_ENV[@]}" "$TEST_SETSID" -w "$BASH" -c '{ cat -- "$1"; printf "touch %q\n" "$2"; } | "$3"' _ "$BS_SCRIPT" "$SANDBOX/after-the-call" "$BASH" </dev/null
    assert_rc 0 "cat install.sh | bash"
    assert_contains "$(bs_log)" "stdin eof" "install's stdin is /dev/null without a terminal"
    assert_no_file "$SANDBOX/after-the-call" "a line after the call never ran"
    bs_assert_clone_at "$BS_CO" v1.0.0
}

test_the_hints_name_wsl_and_a_path_without_local_bin() {
    bs_setup || return 1
    bs_run
    assert_rc 0 "a run on plain Linux"
    assert_contains "$OUT$ERR" "$SANDBOX/home/.local/bin" "the PATH hint names the folder"
    assert_not_contains "$OUT$ERR" "WSL" "no WSL hint on plain Linux"
    printf '5.15.153.1-microsoft-standard-WSL2\n' >"$SANDBOX/wsl-kernel-real" || return 1
    set_env GSG_WSL_OSRELEASE="$SANDBOX/wsl-kernel-real" PATH="$SANDBOX/home/.local/bin:${GIT%/*}:$TEST_BASE_PATH"
    bs_run
    assert_rc 0 "a run on WSL"
    assert_contains "$OUT$ERR" "WSL" "the WSL hint"
    assert_contains "$OUT$ERR" "Windows" "install on Windows too"
    assert_not_contains "$OUT$ERR" "is not on your PATH" "no PATH hint when the folder is on PATH"
}

# ^ external util-linux script gives the command a terminal; BSD script on macOS takes other arguments, the test skips there
bs_have_pty_tool() { script --version 2>/dev/null | grep -q util-linux; }

test_at_a_terminal_progress_shows_and_install_reads_the_terminal_unless_quiet() {
    local BS_ENV cmd
    bs_have_pty_tool || skip_test "no util-linux script to give the run a terminal"
    bs_setup || return 1
    bs_env
    printf -v cmd '%q ' env -i "${BS_ENV[@]}" "$BASH" "$BS_SCRIPT"
    run_cap script -qec "$cmd" /dev/null </dev/null
    assert_rc 0 "a run at a terminal"
    assert_contains "$OUT" "[1/6]" "progress at a terminal"
    assert_contains "$OUT" "[6/6]" "the last step"
    assert_contains "$(bs_log)" "stdin tty" "install reads the terminal, as curl | bash needs for its questions"
    rm -f -- "$BS_LOG" || return 1
    printf -v cmd '%q ' env -i "${BS_ENV[@]}" GSG_QUIET=1 "$BASH" "$BS_SCRIPT"
    run_cap script -qec "$cmd" /dev/null </dev/null
    assert_rc 0 "a quiet run at a terminal"
    assert_not_contains "$OUT" "[1/6]" "GSG_QUIET=1 silences the progress"
    assert_contains "$(bs_log)" "stdin tty" "a quiet run still lets install ask"
    bs_setup && bs_plan "1|git-secret-guard: refused at a terminal|--replace-hooks-path" || return 1
    printf -v cmd '%q ' env -i "${BS_ENV[@]}" "$BASH" "$BS_SCRIPT"
    run_cap script -qec "$cmd" /dev/null </dev/null
    assert_rc 1 "a refusal at a terminal"
    assert_contains "$OUT" "$BS_CO/bin/git-secret-guard install --auto-update --replace-hooks-path" "the exact flag at a terminal too"
    assert_eq "$(grep -c '^run install' "$BS_LOG")" 1 "install ran once at a terminal"
}

# ^ external macOS /bin/bash is 3.2 and runs the script before install set up a newer bash => no construct of bash 4 may appear
test_the_script_uses_no_construct_newer_than_bash_3_2() {
    local hits BS_ENV
    hits="$(grep -n -E 'declare -A|local -A|mapfile|readarray|\$\{[A-Za-z_]+(,,|\^\^|,|\^)\}|\|&|&>>|local -n|declare -n|;;&|\$\{[A-Za-z_]+@[QEPAa]\}|coproc|wait -n' "$BS_SCRIPT")"
    assert_empty "$hits" "no bash 4 or later construct"
    if old_system_bash; then
        run_cap /bin/bash -n "$BS_SCRIPT"
        assert_rc 0 "/bin/bash 3.2 parses the script"
        bs_setup || return 1
        set_env PATH="${GIT%/*}:/usr/bin:/bin"
        bs_env
        run_cap env -i "${BS_ENV[@]}" /bin/bash "$BS_SCRIPT" </dev/null
        assert_rc 0 "/bin/bash 3.2 runs the script"
    fi
}

run_file_tests
