#!/usr/bin/env bash
# shellcheck disable=SC2016 # every wsu body is single-quoted on purpose; the child bash expands it
# shellcheck source=tests/support/lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lib.sh"
# shellcheck source=tests/support/lifecycle.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/lifecycle.sh"
# shellcheck source=tests/support/windows_system.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../support/windows_system.sh"

# ^ invariant #190 the updater of --system on Windows; its files, its checkout and its handover for real, the task itself only validated
# ^ external TASK_VALIDATE_ONLY; Windows judges the whole definition and registers nothing => safe on a machine of somebody else
# ^ invariant this test starts the real helper; it never loads WUT_TASKS, defined below for the tests after it
test_windows_accepts_the_task_definition_and_the_seam_never_changes_a_task() {
    wsu 'sys_machine_dirs || exit 1
        w="$SYS_VAR/update-task.cmd"
        echo x >"$w"
        if sys_wt_call write "$w" 5400; then echo "${WIN_OUT[*]}"; else echo "$REPLY"; fi
        if sys_wt_read; then echo "${SYS_WT[job]}"; else echo "$REPLY"; fi
        if sys_wt_call enable no; then echo ran; else echo "$REPLY"; fi
        if sys_wt_call delete; then echo ran; else echo "$REPLY"; fi'
    assert_eq "$OUT" "validated
absent
the Windows check helper failed: the test seam changes no task
the Windows check helper failed: the test seam changes no task" "each request to the real helper"
}

# ^ security WUT_TASKS replaces the one call into Task Scheduler; no test creates a task; see tests/platform/windows-system-e2e.sh, real tasks on a runner
# ^ coupled bin/gsg-system.ps1:Invoke-Job; the stand-in answers the same lines, FAIL names the request to refuse
WUT_TASKS='printf -v TAB "\t"
sys_wt_call() {
    local d="$GSG_SYSTEM_TEST_ROOT/task" n
    WIN_OUT=()
    if [ "$1" != read ]; then printf "%s\n" "${*:1:2}" >>"$d.log"; fi
    if [ "${FAIL:-}" = "$1" ]; then REPLY="injected failure of $1"; return 1; fi
    case "$1" in
        read)
            if [ ! -d "$d" ]; then WIN_OUT=("job${TAB}absent"); return 0; fi
            WIN_OUT=("job${TAB}present")
            for n in ours fault sha enabled running last next; do WIN_OUT+=("$n$TAB$(<"$d/$n")"); done
            ;;
        write)
            mkdir -p "$d" && echo yes >"$d/ours" && echo - >"$d/fault" && echo yes >"$d/enabled" && echo no >"$d/running" &&
                echo never >"$d/last" && echo "2030-01-01 10:00" >"$d/next" && printf "%064d\n" 7 >"$d/sha" || return 1
            WIN_OUT=(registered)
            ;;
        enable) echo "$2" >"$d/enabled" ;;
        wait) if [ "$(<"$d/running")" = yes ]; then WIN_OUT=(running); else WIN_OUT=(idle); fi ;;
        delete) rm -rf "$d" ;;
    esac
}
sys_machine_dirs && mkdir -p "$SYS_OPT/checkout" && sys_target_identity "$SYS_OPT/checkout" || exit 7
SYS_BASH=/usr/bin/bash SYS_TARGET="$GSG_SYSTEM_TEST_ROOT/etc/gitconfig" SYS_AU_ENROLLED=1 SYS_AU_ORIGIN=https://example.com/a SYS_AU_CHECKOUT="$SYS_OPT/checkout"
SYS_AU_IDENTITY="$REPLY" SYS_AU_TARGET_DIR="$GSG_SYSTEM_TEST_ROOT/etc" SYS_AU_JOB=pending
setup() {
    sys_job_probe write || { echo "probe: $REPLY"; return 1; }
    if [ "$SYS_AU_JOB" = pending ]; then SYS_AU_SHAS=("${SYS_JOB_SHAS[@]}"); fi
    sys_job_setup || { echo "setup: $REPLY"; return 1; }
}
'

test_the_updater_job_is_written_runs_the_live_generation_and_is_removed() {
    local w="$TEST_SANDBOX_MIXED/m/ProgramData/git-secret-guard" log rc=0
    wsu "$WUT_TASKS"'setup && sys_autoupdate_load && echo "$SYS_AU_JOB ${SYS_AU_SHAS[2]}"
        sys_job_same 0 && sys_job_same 1 && sys_job_owned remove && echo ours
        setup; echo "fresh $SYS_JOB_FRESH"
        g="$SYS_RELEASES/1.0.0.1/share/bin"
        mkdir -p "$g" && printf "%s\n%s\n" "$SYS_STATE_MAGIC" generation=1.0.0.1 >"$SYS_STATE" || exit 1
        printf "%s\n" "/usr/bin/uname -s >\"\${0%/*}/flavour\"; echo \"[\$*][\${GSG_MARK-unset}][\$PWD]\"; exit 5" >"$g/git-secret-guard"'
    assert_eq "$OUT" "enabled $(printf '%064d' 7)
ours
fresh 0" "the job"
    # ^ coupled bin/gsg-system.ps1:Get-JobArguments; the same argument text, started the way Task Scheduler starts an action
    GSG_MARK=1 wsu_ps 'param($w)
Remove-Item Env:MSYSTEM -ErrorAction SilentlyContinue
$words = "/d /q /s /c `"`"$w`"`""
$p = Start-Process -FilePath "$env:SystemRoot\System32\cmd.exe" -ArgumentList $words -Wait -PassThru -WindowStyle Hidden
exit $p.ExitCode' "$(cygpath -w "$w/update-task.cmd")" || rc=$?
    assert_eq "$rc" 5 "the status of the update reaches the task"
    assert_eq "$(<"$w/update.log")" "[update --system][unset][/]" "a clean environment, the private log"
    assert_contains "$(cat -- "$SANDBOX"/m/*/git-secret-guard/releases/1.0.0.1/share/bin/flavour 2>&1)" "MINGW64_NT-" "the task's bash sees Git for Windows without MSYSTEM"
    head -c 1100000 /dev/zero >"$w/update.log" || return 1
    run_cap env MSYS2_ARG_CONV_EXCL='*' "$TEST_SYSTEM32/cmd.exe" /c call "$(cygpath -w "$w/update-task.cmd")"
    assert_rc 5 "a run that moves the log"
    assert_no_file "$w/update.log" "a long log is moved after the run"
    wsu "$WUT_TASKS"'sys_autoupdate_load && sys_job_probe remove && sys_job_pause && sys_job_remove 0 || echo "$REPLY"
        for f in "${SYS_JOB_PATHS[@]}" "$SYS_AU_CHECKOUT" "$GSG_SYSTEM_TEST_ROOT/task"; do [ ! -e "$f" ] || echo "left $f"; done'
    assert_eq "$OUT" "" "nothing of the job is left"
    log="$(<"$SANDBOX/m/task.log")"
    assert_eq "${log##*write }" "$w/update-task.cmd
enable no
wait 90
wait 0
delete" "stopped before its files go"
}

# ^ invariant each row starts from a set-up job; a refusal leaves both files and the task
test_a_foreign_changed_or_running_task_is_never_touched() {
    local n=git-secret-guard-system-update
    local help="look at it with: schtasks /Query /TN $n /V /FO LIST; delete it with: schtasks /Delete /TN $n"
    wsu "$WUT_TASKS"'d="$GSG_SYSTEM_TEST_ROOT/task" w="$SYS_VAR/update-task.cmd"; setup || exit 1
        row() { echo "$1: $(sys_job_owned "$2" && echo ours || echo "$REPLY")"; }
        echo no >"$d/ours"; row foreign write; echo yes >"$d/ours"
        echo "it is writable by S-1-5-32-545" >"$d/fault"; row open write; echo - >"$d/fault"
        printf "%064d\n" 8 >"$d/sha"; row changed write; SYS_AU_JOB=pending; row unfinished write; SYS_AU_JOB=enabled; printf "%064d\n" 7 >"$d/sha"
        cp "$w" "$w.keep"; echo rem >>"$w"; row wrapper remove; echo echo >"$w"; row "no marker" remove; mv -f "$w.keep" "$w"
        echo yes >"$d/running"; sys_job_pause 2>&1; echo "paused $SYS_JOB_PAUSED enabled $(<"$d/enabled")"
        sys_job_remove 0 || echo "$REPLY"; echo no >"$d/running"
        FAIL=delete sys_job_remove 0 || echo "$REPLY"
        [ -f "$w" ] && [ -f "$SYS_OPT/update-action" ] && [ -d "$SYS_AU_CHECKOUT" ] && echo "files kept"'
    assert_eq "$(printf '%s\n' "$OUT" | sed "s#$SANDBOX/m/ProgramData/git-secret-guard#V#")" "foreign: the task git-secret-guard-system-update exists and was not created by git-secret-guard; $help
open: the task git-secret-guard-system-update is not protected: it is writable by S-1-5-32-545; $help
changed: the task git-secret-guard-system-update was changed after git-secret-guard created it
unfinished: ours
wrapper: V/update-task.cmd was changed after git-secret-guard wrote it
no marker: V/update-task.cmd exists and was not written by git-secret-guard
git-secret-guard: waiting for a running update of git-secret-guard-system-update (at most 90 seconds)
git-secret-guard: an update run of git-secret-guard-system-update is still running; run the command again when it has finished; nothing changed
paused 0 enabled yes
an update run of git-secret-guard-system-update is still running; run the command again when it has finished
injected failure of delete
files kept" "each state"
}

# ^ invariant the real enrolment build against a file origin of the sandbox (the seam); every row breaks one property of the finished checkout
test_the_checkout_of_the_updater_is_built_and_a_tampered_one_is_refused() {
    local o="$SANDBOX/origin" co="$SANDBOX/m/Program Files/git-secret-guard/checkout"
    local -a who=(-c user.name=t -c user.email=t@example.com)
    # ^ coupled the tests of one file share SANDBOX; an enrolled machine left by another one changes the enrolment
    rm -rf -- "${SANDBOX:?}/m" || return 1
    "$GIT" init -q -b main "$o" && printf '9.9.9\n' >"$o/VERSION" && "$GIT" -C "$o" add VERSION && "$GIT" -C "$o" "${who[@]}" commit -q -m one &&
        "$GIT" -C "$o" "${who[@]}" tag -a -m v9.9.9 v9.9.9 || return 1
    wsu 'sys_machine_dirs && mkdir "$SYS_VAR/stage" && GSG_STAGE="$SYS_VAR/stage" INSTALL_TIMEOUT_BIN=/usr/bin/timeout SYS_EXEC_ENV=/usr/bin/env || exit 1
        export GIT_CONFIG_SYSTEM="$GSG_SYSTEM_TEST_ROOT/etc/gitconfig"
        sys_git_select >/dev/null || exit 1
        SYS_ENROL=1 SYS_VERSION=9.9.9 SYS_ENROL_ORIGIN="$1" SYS_ENROL_TAG_OBJ="$2" SYS_TARGET="$GIT_CONFIG_SYSTEM"
        printf -v sha "%064d" 1; SYS_JOB_SHAS=("$sha" "$sha" "$sha")
        sys_enrol_build && sys_enrol_place 9.9.9.1 && sys_autoupdate_load && echo "$SYS_AU_JOB $(<"$SYS_AU_CHECKOUT/VERSION")"
        sys_checkout_trusted "$SYS_AU_CHECKOUT" "$1" "$SYS_AU_IDENTITY" && echo trusted || echo "$REPLY"
        sys_checkout_trusted "$SYS_AU_CHECKOUT" "$1" 1:1 || echo replaced' "file://$(cygpath -u "$o")" "$("$GIT" -C "$o" rev-parse v9.9.9)"
    assert_eq "$ERR" "" "no message"
    assert_eq "$OUT" "pending 9.9.9
trusted
replaced" "the enrolment"
    wut_row() {
        wsu 'sys_autoupdate_load || exit 1
            if sys_checkout_trusted "$SYS_AU_CHECKOUT" "$SYS_AU_ORIGIN" "$SYS_AU_IDENTITY"; then echo trusted; else echo "$REPLY"; fi'
        assert_contains "$OUT" "$1" "$2"
    }
    printf '\tsshCommand = x\n' >>"$co/.git/config" && wut_row "is outside the allowlist" "a foreign key"
    sed -i '$d' "$co/.git/config" && printf 'x\n' >"$co/.git/commondir" && wut_row "commondir exists" "a redirection file"
    rm -- "$co/.git/commondir" && wsu_icacls "$co/.git/objects/pack" /grant "$WSU_USERS:(OI)(CI)M" && wut_row "is writable by S-1-5-32-545" "an open object folder"
}

# ^ invariant the real sys_update_child; the export = an entry loading the libraries and asking twice to be let in; the second time the lock is its own
test_the_child_of_update_takes_the_lock_over_and_nobody_else_does() {
    {
        printf 'export PATH=/usr/bin; project=%q top=%q\n' "$GSG_PROJECT" "$TEST_SANDBOX_MIXED"
        printf '%s\n' 'export_root="${BASH_SOURCE[0]%/*/*}"; echo "args $*"; set -- "$project" "$top"' "$WSU_PRELUDE"
        printf '%s\n' 'GSG_ROOT="$export_root" SYS_LOCK_READLINK=/usr/bin/readlink SYS_LOCK_SLEEP=/usr/bin/sleep'
        printf '%s\n' 'if sys_update_letin 2>"$GSG_SYSTEM_TEST_ROOT/said"; then echo "in $GSG_UPDATE_SIGNED_TAG"; else echo out; fi' \
            'if sys_update_letin 2>/dev/null; then echo "in again"; else echo "out the second time"; fi'
    } >"$SANDBOX/entry" || return 1
    wsu 't="$SYS_VAR/work/tree"
        sys_machine_dirs && mkdir -p "$t/bin" "$t/hooks" "$t/lib" && cp "$1" "$t/bin/git-secret-guard" && echo 9.9.9 >"$t/VERSION" && echo x >"$t/tools.lock" || exit 1
        SYS_LOCK_READLINK=/usr/bin/readlink SYS_LOCK_SLEEP=/usr/bin/sleep SYS_EXEC_ENV=/usr/bin/env SYS_BASH=/usr/bin/bash TIMEOUT_BIN=/usr/bin/timeout
        AU_WORK="$SYS_VAR/work" AU_SIGNED=v9.9.9 AU_SIGNED_COMMIT="$(printf "%040d" 1)" AU_TIMED_OUT="" SU_AUTH=0
        sys_lock_take 0 || exit 1; own="$SYS_LOCK_ID"
        sys_update_child; echo "rc $?"; held="$(readlink "$SYS_LOCK")"; [ "$held" != "$own" ] && echo "handed over"
        rm -f "$SYS_LOCK"; SYS_LOCK_ID=""; sys_lock_take 0 || exit 1
        sys_update_digest() { printf -v REPLY "%064d" 1; }
        sys_update_child; cat "$GSG_SYSTEM_TEST_ROOT/said"
        if win_is_ancestor "${SYS_LOCK_ID%%:*}" "${SYS_LOCK_ID#*:}"; then echo ancestor; else echo "not its own child"; fi
        [ "$(readlink "$SYS_LOCK")" = "$SYS_LOCK_ID" ] && echo "lock kept"' "$TEST_SANDBOX_MIXED/entry"
    assert_eq "$(printf '%s\n' "$OUT" | sed 's/pid [0-9]*/pid N/')" "git-secret-guard: update --system: installing v9.9.9 from the checked tag (the child install takes the lock over)
args install --system
in v9.9.9
out the second time
rc 0
handed over
git-secret-guard: update --system: installing v9.9.9 from the checked tag (the child install takes the lock over)
args install --system
out
out the second time
git-secret-guard: not let in as the child of update --system (pid N): the export differs from the one update checked
not its own child
lock kept" "each caller"
}

test_the_job_rows_name_the_task_its_last_result_and_the_next_run() {
    wsu "$WUT_TASKS"'d="$GSG_SYSTEM_TEST_ROOT/task"; row() { sys_status_job_row "$1" 1; }
        rm -rf "$d"; row 0; setup || exit 1
        row 1; sys_status_identity_row; echo 0x00000001 >"$d/last"; row 0; echo no >"$d/enabled"; row 1; rm -rf "$d"; row 1; sys_status_identity_row
        sys_status_job_words; echo "$SYSST_LOG_HINT"'
    assert_contains "$OUT" "none (no task git-secret-guard-system-update is visible to this account)" "an ordinary account"
    assert_contains "$OUT" "task git-secret-guard-system-update, every hour; last result never, next run 2030-01-01 10:00" "a fresh task"
    assert_contains "$OUT" "ours (task, wrapper and action unchanged)" "its identity"
    assert_contains "$OUT" "last result 0x00000001" "a failed run"
    assert_contains "$OUT" "disabled (git-secret-guard-system-update); no update runs" "turned off by hand"
    assert_contains "$OUT" "missing (no task git-secret-guard-system-update); run install --system --auto-update" "deleted by hand"
    assert_contains "$OUT" "/update.log" "where the output goes"
}

run_file_tests
